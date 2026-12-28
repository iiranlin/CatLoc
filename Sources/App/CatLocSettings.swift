import SwiftUI
import UIKit

struct CatLocSettings: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var virtual: SpoofSession
    @EnvironmentObject private var accessory: RelocViewModel
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var tunnel: TunnelController
    @EnvironmentObject private var mitm: MitmSessionCoordinator
    @EnvironmentObject private var feedback: CatLocFeedback
    @ObservedObject private var devicePairing = DevicePairingCoordinator.shared
    @ObservedObject private var floatingGuide = PairingPiPPresenter.shared

    let mode: LocationMode
    let selectMode: (LocationMode) -> Void
    let saveAddress: (String) -> Bool
    let importData: (Data) throws -> Void
    let canChangeConnection: Bool

    @State private var showPicker = false
    @State private var address = ""
    @State private var showAdvanced = false

    var body: some View {
        NavigationStack {
            Form {
                Section("基础配置") {
                    ModeSwitch(selection: mode, select: selectMode)
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                }
                if mode == .virtual {
                    tunnelSection
                    pairingSection
                } else if mode == .mitm {
                    mitmSection
                } else {
                    accessorySection
                    Section {
                        Toggle("后台保活", isOn: $accessory.backgroundKeepAliveEnabled)
                    } footer: {
                        Text("开启后，外设定位运行期间使用系统的后台定位能力。关闭后，外设定位可在前台继续使用，切到后台可能中断。")
                    }
                }
                Section("外观") {
                    Picker("应用主题", selection: $accessory.appearanceMode) {
                        ForEach(AppAppearanceMode.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { address = tunnel.address }
            .sheet(isPresented: $showPicker) {
                PairingDocumentPicker(
                    onPick: { url in
                        showPicker = false
                        performImport { try pairing.readPairingFile(url) }
                    },
                    onCancel: { showPicker = false }
                )
                .ignoresSafeArea()
            }
        }
    }

    private var tunnelSection: some View {
        Section {
            Picker("隧道来源", selection: Binding(get: { tunnel.kind }, set: tunnel.setKind)) {
                ForEach(TunnelKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .disabled(!canChangeConnection || tunnel.isBusy)

            LabeledContent {
                Text(tunnel.title)
                    .foregroundStyle(tunnel.isConnected ? .green : .secondary)
            } label: {
                Label("连接状态", systemImage: "network")
            }

            TextField("回环 IPv4 地址", text: $address)
                .keyboardType(.decimalPad)
                .textContentType(.none)
                .autocorrectionDisabled()
                .disabled(!canChangeConnection || !tunnel.canEditAddress)
            if address != tunnel.address {
                Button("保存回环地址") {
                    if saveAddress(address) { address = tunnel.address }
                }
                .disabled(!canChangeConnection || !tunnel.canEditAddress)
            }

            if tunnel.kind == .builtIn {
                Button {
                    Task { await tunnel.toggle() }
                } label: {
                    Label(tunnelActionTitle, systemImage: "lock.shield")
                }
                .disabled(!canChangeConnection || tunnel.isBusy)
            }
        } header: {
            Text("本机隧道")
        } footer: {
            Text(tunnel.kind == .external
                 ? L("请在 Shadowrocket 或其他支持本机回环的代理中启用隧道，回环地址需与上方一致。")
                 : L("首次连接时请允许 iOS 添加 VPN 配置。隧道只处理配置的本机回环地址。"))
        }
    }

    private var tunnelActionTitle: String {
        return [.invalid, .disconnected].contains(tunnel.internalStatus) ? L("连接内置隧道") : L("断开内置隧道")
    }

    private var mitmSection: some View {
        Section {
            LabeledContent {
                Text(mitm.tunnel.title)
                    .foregroundStyle(mitm.tunnel.isConnected ? .green : .secondary)
            } label: {
                Label("隧道状态", systemImage: "network")
            }
            LabeledContent {
                Text(MitmCompatibility.isVulnerable ? L("系统版本可尝试") : L("系统已修复"))
                    .foregroundStyle(MitmCompatibility.isVulnerable ? .green : .red)
            } label: {
                Label("兼容性", systemImage: "checkmark.shield")
            }
            LabeledContent {
                Text("127.0.0.1:\(MitmTunnelConfiguration.proxyPort)")
                    .font(.caption.monospacedDigit())
            } label: {
                Label("代理端口", systemImage: "number")
            }
            Button {
                Task { await mitm.tunnel.prepare() }
            } label: {
                Label("刷新 MITM 隧道状态", systemImage: "arrow.clockwise")
            }
            .disabled(mitm.hasActiveWork || mitm.tunnel.isBusy)
        } header: {
            Text("MITM 本机代理")
        } footer: {
            Text("MITM 模式通过 CatLocTunnel 扩展将 gs-loc 请求代理到扩展内 Go 服务，需要真机、Network Extension 权限，并会占用当前 VPN。")
        }
    }

    private var pairingSection: some View {
        Section {
            LabeledContent("虚拟", value: pairing.hasPairingFile ? L("远程配对已保存") : L("尚未配对"))

            if devicePairing.isRunning || devicePairing.error != nil {
                pairingGuide
            } else if #available(iOS 27.0, *) {
                Button {
                    accessory.startDevicePairing(onRemotePairing: pairing.installRemotePairing)
                } label: {
                    Label("本机配对 · 画中画引导", systemImage: "pip")
                }
                .disabled(!canChangeConnection)
            }

            Button {
                showPicker = true
            } label: {
                Label("导入配对文件", systemImage: "square.and.arrow.down")
            }
            .disabled(!canChangeConnection)

            Button {
                performImport(pairing.readPairingFromClipboard)
            } label: {
                Label("从剪贴板导入", systemImage: "document.on.clipboard")
            }
            .disabled(!canChangeConnection)

            if pairing.hasPairingFile || accessory.pairingStatus.isLoaded {
                Button("移除配对记录", role: .destructive) {
                    feedback.confirm(title: L("移除配对记录"), message: L("移除后需要重新配对或导入文件才能使用定位。"), button: L("移除")) {
                        do {
                            try pairing.removePairing()
                            accessory.removePairingFile()
                        } catch {
                            feedback.show(error.localizedDescription)
                        }
                    }
                }
                .disabled(!canChangeConnection)
            }
        } header: {
            Text("设备配对")
        } footer: {
            if #available(iOS 27.0, *) {
                Text("开始配对后，前往「设置 → 隐私与安全性 → 开发者模式」，使用悬浮窗显示的 6 位配对码。")
            } else {
                Text("请导入已有配对文件。RPPairing 可供两种模式使用。")
            }
        }
    }

    private var pairingGuide: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(devicePairing.status, systemImage: devicePairing.error == nil ? "iphone.radiowaves.left.and.right" : "exclamationmark.circle")
                .font(.subheadline.weight(.semibold))
            if let pin = devicePairing.pin {
                Text(pin)
                    .font(.system(.title, design: .monospaced, weight: .bold))
                    .textSelection(.enabled)
            }
            if devicePairing.isRunning {
                HStack {
                    if floatingGuide.isSupported {
                        Button(floatingGuide.isActive ? L("隐藏悬浮窗") : L("打开悬浮窗")) {
                            devicePairing.toggleFloatingGuide()
                        }
                    }
                    Spacer()
                    Button("取消配对", role: .destructive) {
                        devicePairing.cancel()
                    }
                }
                .buttonStyle(.borderless)
            } else if #available(iOS 27.0, *) {
                Button("重新配对") {
                    accessory.startDevicePairing(onRemotePairing: pairing.installRemotePairing)
                }
                .disabled(!canChangeConnection)
            }
        }
        .padding(.vertical, 4)
    }

    private var accessorySection: some View {
        Section("外设定位") {
            LabeledContent("设备服务", value: accessory.deviceConnectionStatus)
            Button("检测本机外设端点") {
                accessory.testConnection()
            }
            .disabled(!canChangeConnection)

            Button("检测外设协议") {
                accessory.start(mode: .probe)
            }
            .disabled(!canChangeConnection)

            Toggle("GCJ-02 地图纠偏", isOn: $accessory.gcj02CorrectionEnabled)
            Toggle("GPS 自然微漂移", isOn: $accessory.microJitterEnabled)

            DisclosureGroup("高级选项", isExpanded: $showAdvanced) {
                Stepper(value: $accessory.intervalSeconds, in: 1...10, step: 0.5) {
                    Text(String(format: L("发送间隔 · %.1f 秒"), accessory.intervalSeconds))
                }
                Picker("会话时长", selection: $accessory.durationSeconds) {
                    Text("持续运行").tag(0.0)
                    ForEach([60.0, 180.0, 600.0, 1800.0], id: \.self) { seconds in
                        Text("\(Int(seconds)) 秒").tag(seconds)
                    }
                }
            }
            .disabled(accessory.snapshot.isRunning)
        }
    }

    private func performImport(_ read: () throws -> Data) {
        do {
            try importData(read())
        } catch {
            feedback.show(String(format: L("导入配对文件失败：%@"), error.localizedDescription))
        }
    }
}
