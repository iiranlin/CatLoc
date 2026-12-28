import Darwin
import Foundation
import NetworkExtension

enum TunnelKind: String, CaseIterable, Identifiable {
    case external, builtIn

    var id: Self { self }
    var title: String { self == .builtIn ? L("内置隧道") : L("外置隧道") }
}

@MainActor
final class TunnelController: ObservableObject {
    @Published private(set) var kind = TunnelController.savedKind
    @Published private(set) var address = TunnelConfig.targetIP
    @Published private(set) var internalStatus: NEVPNStatus = .invalid
    @Published private(set) var externalRoute = false
    @Published private(set) var isBusy = false
    @Published var message: String?

    private var manager: NETunnelProviderManager?
    private static var savedKind: TunnelKind {
        let defaults = UserDefaults.standard
        if let value = defaults.string(forKey: "catloc.tunnelKind"), let kind = TunnelKind(rawValue: value) {
            return kind
        }
        return .builtIn
    }

    private var providerIdentifier: String {
        (Bundle.main.bundleIdentifier ?? "dev.catloc.ios") + ".CatLocTunnel"
    }

    var isConnected: Bool {
        kind == .builtIn ? internalStatus == .connected : externalRoute
    }

    var title: String {
        #if targetEnvironment(simulator)
        return L("模拟器不支持隧道")
        #else
        if isBusy { return L("正在配置隧道") }
        switch kind {
        case .builtIn:
            switch internalStatus {
            case .connecting: return L("内置隧道连接中")
            case .reasserting: return L("内置隧道重连中")
            case .disconnecting: return L("内置隧道断开中")
            default: return isConnected ? L("内置隧道已连接") : L("内置隧道未连接")
            }
        case .external:
            return externalRoute ? L("外置隧道路由可用") : L("未检测到外置隧道")
        }
        #endif
    }

    var canEditAddress: Bool {
        !isBusy && [.invalid, .disconnected].contains(internalStatus)
    }

    func setKind(_ selected: TunnelKind) {
        guard !isBusy, selected != kind else { return }
        if selected == .external {
            manager?.connection.stopVPNTunnel()
        }
        kind = selected
        UserDefaults.standard.set(selected.rawValue, forKey: "catloc.tunnelKind")
        refreshStatus()
    }

    @discardableResult
    func saveAddress(_ input: String) -> Bool {
        guard canEditAddress else {
            message = L("请先断开内置隧道，再修改回环地址。")
            return false
        }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = value.hasSuffix("/32") ? String(value.dropLast(3)) : value
        var parsed = in_addr()
        guard host.withCString({ inet_pton(AF_INET, $0, &parsed) }) == 1 else {
            message = L("请输入有效的 IPv4 地址，例如 10.7.0.1。")
            return false
        }
        TunnelConfig.setTargetIP(host)
        address = host
        refreshStatus()
        return true
    }

    func loadStatus() async {
        guard !isBusy else { return }
        #if !targetEnvironment(simulator)
        if let managers = try? await NETunnelProviderManager.loadAllFromPreferences(), !isBusy {
            manager = managers.first(where: owns)
        }
        #endif
        refreshStatus()
    }

    func refreshStatus() {
        internalStatus = manager?.connection.status ?? .invalid
        #if !targetEnvironment(simulator)
        let internalTunnelActive = ![NEVPNStatus.invalid, .disconnected].contains(internalStatus)
        externalRoute = !internalTunnelActive && ExternalTunnelRoute.isConnected
        #endif
    }

    func toggle() async {
        guard !isBusy else { return }
        guard kind == .builtIn else { return }
        #if targetEnvironment(simulator)
        message = L("内置隧道需要带有网络扩展签名权限的真实 iPhone。")
        #else
        if let connection = manager?.connection, ![NEVPNStatus.invalid, .disconnected].contains(connection.status) {
            connection.stopVPNTunnel()
            refreshStatus()
            return
        }

        isBusy = true
        defer {
            isBusy = false
            refreshStatus()
        }
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            let saved = managers.first(where: owns) ?? NETunnelProviderManager()
            if [NEVPNStatus.connected, .connecting, .reasserting].contains(saved.connection.status) {
                manager = saved
                return
            }
            let configuration = NETunnelProviderProtocol()
            configuration.providerBundleIdentifier = providerIdentifier
            configuration.serverAddress = address
            configuration.providerConfiguration = [
                "TunnelIfaceIP": "10.7.1.1/32",
                "TunnelPeerIP": address + "/32"
            ]
            saved.protocolConfiguration = configuration
            saved.localizedDescription = L("CatLoc 本机隧道")
            saved.isEnabled = true
            try await saved.saveToPreferences()
            try await saved.loadFromPreferences()
            manager = saved
            try saved.connection.startVPNTunnel()
        } catch {
            message = String(format: L("内置隧道启动失败：%@"), error.localizedDescription)
        }
        #endif
    }

    private func owns(_ candidate: NETunnelProviderManager) -> Bool {
        (candidate.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerIdentifier
    }
}
