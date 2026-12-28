import Foundation
@preconcurrency import NetworkExtension

@MainActor
final class MitmTunnelController: ObservableObject {
    enum Status: Equatable {
        case unavailable
        case notConfigured
        case disconnected
        case connecting
        case connected
        case disconnecting
        case failed(String)
    }

    static let shared = MitmTunnelController()

    private static let ifaceKey = "catloc.mitm.interfaceAddress"
    private static let peerKey = "catloc.mitm.peerAddress"

    @Published private(set) var status: Status
    @Published private(set) var interfaceAddress: String
    @Published private(set) var peerAddress: String
    @Published private(set) var mitmMode = false
    @Published private(set) var isBusy = false
    @Published var message: String?

    private var manager: NETunnelProviderManager?
    private var ownedBySession = false
    private var statusObserver: NSObjectProtocol?

    nonisolated static var isBundled: Bool {
        bundledProviderIdentifier != nil
    }

    nonisolated private static var bundledProviderIdentifier: String? {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let contents = try? FileManager.default.contentsOfDirectory(
                  at: plugins,
                  includingPropertiesForKeys: nil
              ) else { return nil }

        return contents
            .first { $0.lastPathComponent.hasPrefix("CatLocTunnel") }
            .flatMap(Bundle.init(url:))?
            .bundleIdentifier
    }

    init() {
        let defaults = UserDefaults.standard
        self.interfaceAddress = defaults.string(forKey: Self.ifaceKey) ?? MitmTunnelConfiguration.defaultIfaceIP
        self.peerAddress = defaults.string(forKey: Self.peerKey) ?? MitmTunnelConfiguration.defaultPeerIP
        self.status = Self.isBundled ? .notConfigured : .unavailable
    }

    deinit {
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
        }
    }

    var isConnected: Bool {
        status == .connected
    }

    var title: String {
        #if targetEnvironment(simulator)
        return L("模拟器不支持 MITM 隧道")
        #else
        if isBusy { return L("正在配置 MITM 隧道") }
        switch status {
        case .unavailable: return L("安装包未包含隧道扩展")
        case .notConfigured: return L("MITM 隧道未配置")
        case .disconnected: return L("MITM 隧道未连接")
        case .connecting: return L("MITM 隧道连接中")
        case .connected: return L("MITM 隧道已连接")
        case .disconnecting: return L("MITM 隧道断开中")
        case .failed(let reason): return reason
        }
        #endif
    }

    func prepare() async {
        guard Self.isBundled else {
            status = .unavailable
            return
        }
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            let matching = managers.filter { candidate in
                let proto = candidate.protocolConfiguration as? NETunnelProviderProtocol
                return proto?.providerBundleIdentifier == Self.bundledProviderIdentifier
            }
            let kept: NETunnelProviderManager?
            if matching.count > 1 {
                let active = matching.first { candidate in
                    switch candidate.connection.status {
                    case .connected, .connecting, .reasserting, .disconnecting: return true
                    default: return false
                    }
                }
                kept = active ?? matching.first
                for candidate in matching where candidate !== kept {
                    switch candidate.connection.status {
                    case .connected, .connecting, .reasserting:
                        candidate.connection.stopVPNTunnel()
                    default:
                        break
                    }
                    try? await candidate.removeFromPreferences()
                }
            } else {
                kept = matching.first
            }
            manager = kept
            observeStatus(of: kept)
            status = kept.map { Self.status(from: $0.connection.status) } ?? .notConfigured
        } catch {
            status = .failed(Self.message(for: error))
        }
    }

    func startMitm(target: MitmTarget) async -> Bool {
        guard Self.isBundled else {
            status = .unavailable
            message = L("当前安装包不包含 CatLocTunnel 扩展，无法启动 MITM 代理。")
            return false
        }
        if manager == nil { await prepare() }
        await settleExistingTunnelIfNeeded()
        if status == .disconnecting {
            message = L("VPN 正在断开，请稍候片刻后重试。")
            return false
        }

        ownedBySession = true
        mitmMode = true
        isBusy = true
        status = .connecting
        do {
            let manager = try await installedManager(target: target)
            try manager.connection.startVPNTunnel(options: [
                MitmTunnelConfiguration.ifaceIPKey: interfaceAddress as NSString,
                MitmTunnelConfiguration.peerIPKey: peerAddress as NSString,
                MitmTunnelConfiguration.mitmEnabledKey: "1" as NSString,
                MitmTunnelConfiguration.targetKey: MitmTunnelConfiguration.encodeTarget(target) as NSString
            ])
        } catch {
            mitmMode = false
            ownedBySession = false
            isBusy = false
            status = .failed(Self.message(for: error))
            message = statusTitle
            return false
        }

        let ok = await waitUntilConnected()
        isBusy = false
        if ok {
            updateTarget(target)
            return true
        }
        if status == .connecting || status == .disconnecting {
            manager?.connection.stopVPNTunnel()
            await waitUntilDisconnected()
        }
        mitmMode = false
        ownedBySession = false
        return false
    }

    private var statusTitle: String {
        switch status {
        case .failed(let reason): return reason
        default: return title
        }
    }

    func updateTarget(_ target: MitmTarget, onSuccess: (@MainActor @Sendable () -> Void)? = nil) {
        guard let url = URL(string: "http://127.0.0.1:\(MitmTunnelConfiguration.adminPort)/target"),
              let data = MitmTunnelConfiguration.encodeTargetData(target) else { return }
        var request = URLRequest(url: url, timeoutInterval: 1.5)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        Self.adminSession.dataTask(with: request) { _, response, error in
            guard let onSuccess, error == nil,
                  let response = response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode) else { return }
            Task { @MainActor in onSuccess() }
        }.resume()
    }

    func fetchLog(completion: @escaping (String) -> Void) {
        guard let url = URL(string: "http://127.0.0.1:\(MitmTunnelConfiguration.adminPort)/log") else {
            completion(L("MITM 隧道未运行，暂无日志。"))
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        Self.adminSession.dataTask(with: request) { data, _, error in
            let text: String
            if let data {
                text = String(decoding: data, as: UTF8.self)
            } else {
                text = String(format: L("无法连接 MITM 管理接口（%@）"), error?.localizedDescription ?? L("未知错误"))
            }
            DispatchQueue.main.async { completion(text) }
        }.resume()
    }

    func clearLog() {
        guard let url = URL(string: "http://127.0.0.1:\(MitmTunnelConfiguration.adminPort)/log/clear") else { return }
        var request = URLRequest(url: url, timeoutInterval: 1.5)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        Self.adminSession.dataTask(with: request).resume()
    }

    func stop() {
        ownedBySession = false
        mitmMode = false
        guard let manager else { return }
        switch manager.connection.status {
        case .disconnected:
            status = .disconnected
        case .invalid:
            status = .notConfigured
        default:
            status = .disconnecting
            manager.connection.stopVPNTunnel()
        }
    }

    func stopIfStartedForSession() {
        guard ownedBySession else { return }
        stop()
    }

    private static let adminSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    private func waitUntilDisconnected() async {
        for _ in 0..<60 {
            if let manager { status = Self.status(from: manager.connection.status) }
            switch status {
            case .disconnected, .notConfigured, .failed: return
            default: try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func settleExistingTunnelIfNeeded() async {
        guard let manager else { return }
        switch manager.connection.status {
        case .connected, .connecting, .reasserting:
            status = .disconnecting
            manager.connection.stopVPNTunnel()
            await waitUntilDisconnected()
        case .disconnecting:
            status = .disconnecting
            await waitUntilDisconnected()
        default:
            status = Self.status(from: manager.connection.status)
        }
    }

    func waitUntilConnected() async -> Bool {
        var disconnectedPolls = 0
        for _ in 0..<40 {
            if let manager { status = Self.status(from: manager.connection.status) }
            switch status {
            case .connected:
                return true
            case .failed, .unavailable, .notConfigured:
                return false
            case .disconnected:
                disconnectedPolls += 1
                if disconnectedPolls >= 4 { return false }
                try? await Task.sleep(for: .milliseconds(250))
            case .connecting, .disconnecting:
                disconnectedPolls = 0
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        if let manager { status = Self.status(from: manager.connection.status) }
        return status == .connected
    }

    private func installedManager(target: MitmTarget) async throws -> NETunnelProviderManager {
        let manager = manager ?? NETunnelProviderManager()
        let proto = (manager.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Self.bundledProviderIdentifier
        proto.serverAddress = peerAddress.components(separatedBy: "/").first ?? peerAddress
        proto.providerConfiguration = [
            MitmTunnelConfiguration.ifaceIPKey: interfaceAddress,
            MitmTunnelConfiguration.peerIPKey: peerAddress,
            MitmTunnelConfiguration.mitmEnabledKey: "1",
            MitmTunnelConfiguration.targetKey: MitmTunnelConfiguration.encodeTarget(target)
        ]
        manager.protocolConfiguration = proto
        manager.localizedDescription = L("CatLoc MITM 隧道")
        manager.isEnabled = true
        try await manager.saveToPreferences()
        try await manager.loadFromPreferences()
        self.manager = manager
        observeStatus(of: manager)
        return manager
    }

    private func observeStatus(of manager: NETunnelProviderManager?) {
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
            self.statusObserver = nil
        }
        guard let manager else { return }
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: manager.connection,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let manager = self.manager else { return }
                self.status = Self.status(from: manager.connection.status)
            }
        }
    }

    private nonisolated static func status(from vpn: NEVPNStatus) -> Status {
        switch vpn {
        case .invalid: return .notConfigured
        case .disconnected: return .disconnected
        case .connecting, .reasserting: return .connecting
        case .connected: return .connected
        case .disconnecting: return .disconnecting
        @unknown default: return .disconnected
        }
    }

    private static func message(for error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NEVPNErrorDomain,
           NEVPNError.Code(rawValue: nsError.code) == .configurationInvalid {
            return L("系统拒绝了隧道配置。多数情况是签名证书缺少 Network Extension 权限——免费开发者证书无法启用该权限，需要用付费或企业证书重新签名。")
        }
        return error.localizedDescription
    }
}
