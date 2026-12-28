import CoreLocation
import NetworkExtension
import SwiftUI

enum LocationMode: String, CaseIterable, Identifiable {
    case virtual, accessory, mitm
    static let storageKey = "catloc.locationMode"

    static var allCases: [Self] {
        #if CATLOC_DIRECT_ACCESSORY
        [.accessory, .virtual, .mitm]
        #else
        [.virtual, .mitm]
        #endif
    }

    var id: Self { self }
    var title: String {
        switch self {
        case .virtual: return L("虚拟")
        case .accessory: return L("外设")
        case .mitm: return "MITM"
        }
    }
    var icon: String {
        switch self {
        case .virtual: return "location.fill"
        case .accessory: return "antenna.radiowaves.left.and.right"
        case .mitm: return "shield.lefthalf.filled"
        }
    }
    var accent: Color {
        switch self {
        case .virtual: return LocusTheme.accent
        case .accessory: return RelocTheme.accent
        case .mitm: return LocusTheme.accentSecondary
        }
    }
}

struct MapFocus {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
}

@main
struct CatLocApp: App {
    @StateObject private var virtual = SpoofSession.shared
    @StateObject private var accessory = RelocViewModel.shared
    @StateObject private var pairing = PairingStore()
    @StateObject private var tunnel = TunnelController()
    @StateObject private var mitm = MitmSessionCoordinator.shared

    var body: some Scene {
        WindowGroup {
            CatLocRoot()
                .environmentObject(virtual)
                .environmentObject(accessory)
                .environmentObject(pairing)
                .environmentObject(tunnel)
                .environmentObject(mitm)
                .preferredColorScheme(accessory.appearanceMode.colorScheme)
        }
    }
}

struct CatLocRoot: View {
    @EnvironmentObject private var virtual: SpoofSession
    @EnvironmentObject private var accessory: RelocViewModel
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var tunnel: TunnelController
    @EnvironmentObject private var mitm: MitmSessionCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var devicePairing = DevicePairingCoordinator.shared
    @AppStorage(LocationMode.storageKey) private var storedMode = LocationMode.virtual
    @AppStorage("catloc.hasSeenProjectNotice") private var hasSeenProjectNotice = false

    private var mode: LocationMode {
        get { LocationMode.allCases.contains(storedMode) ? storedMode : .virtual }
        nonmutating set { storedMode = newValue }
    }
    @StateObject private var feedback = CatLocFeedback()
    @State private var sheet: Sheet?
    @State private var selection: SavedPlace?
    @State private var focus: MapFocus?
    @State private var routeToLoad: SavedRoute?
    @State private var importedGPX: URL?

    private enum Sheet: String, Identifiable {
        case projectNotice, settings, places, coordinates
        var id: Self { self }
    }

    private var hasActiveLocation: Bool {
        virtual.hasActiveWork || accessory.snapshot.isRunning || mitm.hasActiveWork
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if hasSeenProjectNotice {
                ZStack(alignment: .bottom) {
                    MapHomeView(
                        mode: mode,
                        selection: $selection,
                        routeToLoad: $routeToLoad,
                        importedGPX: $importedGPX,
                        focus: focus,
                        openCoordinates: { sheet = .coordinates }
                    )
                    .overlay(alignment: .top) {
                        if mode == .accessory, let interrupted = accessory.interruptedSession,
                           !accessory.snapshot.isRunning {
                            recoveryCard(interrupted)
                        }
                    }

                    LocationControls(
                        mode: mode,
                        selection: selection,
                        monitor: mode == .mitm ? mitm.monitor : accessory.coreLocation,
                        openPlaces: { sheet = .places },
                        stopAccessory: confirmStopAccessory
                    )
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }
            } else {
                Color(uiColor: .systemGroupedBackground)
            }
        }
        .tint(mode.accent)
        .environmentObject(feedback)
        .sheet(item: $sheet) { item in
            sheetContent(item)
                .catLocAlert(feedback)
                .environmentObject(feedback)
        }
        .catLocAlert(feedback, enabled: sheet == nil)
        .onChange(of: virtual.lastError) { _, message in
            if let message {
                feedback.show(message)
                virtual.lastError = nil
            }
        }
        .onChange(of: accessory.alertMessage) { _, message in
            if let message {
                feedback.show(message)
                accessory.alertMessage = nil
            }
        }
        .onChange(of: accessory.snapshot) { previous, current in
            if let message = current.lastError, !current.isRunning, mode == .accessory,
               previous.isRunning || previous.lastError != current.lastError {
                feedback.show(message)
            }
        }
        .onChange(of: tunnel.message) { _, message in
            if let message {
                feedback.show(message)
                tunnel.message = nil
            }
        }
        .onChange(of: mitm.message) { _, message in
            if let message {
                feedback.show(message)
                mitm.message = nil
            }
        }
        .alert(mitm.successAlertTitle ?? "", isPresented: Binding(
            get: { mitm.successAlertTitle != nil },
            set: { if !$0 { mitm.successAlertTitle = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("定位尚未验证。")
        }
        .onOpenURL(perform: openURL)
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
            tunnel.refreshStatus()
        }
        .onChange(of: virtual.hasActiveWork || (accessory.snapshot.isRunning && accessory.backgroundKeepAliveEnabled), initial: true) { _, isActive in
            accessory.coreLocation.setBackgroundUpdates(isActive)
        }
        .task(id: hasSeenProjectNotice ? scenePhase : nil) {
            guard hasSeenProjectNotice, scenePhase == .active else { return }
            guard !Task.isCancelled else { return }
            accessory.coreLocation.requestAndStart()
            if mode == .mitm { await mitm.tunnel.prepare() }
            await tunnel.loadStatus()
            if mode == .virtual { importDiscoveredPairing() }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(2))
                    tunnel.refreshStatus()
                } catch {
                    break
                }
            }
        }
        .onAppear {
            if !hasSeenProjectNotice, sheet == nil { sheet = .projectNotice }
            accessory.onLocationUsed = { [weak virtual] name, location in
                virtual?.pushNamedRecent(name: name, coordinate: location.coordinate, altitude: location.altitude)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("CatLoc")
                    .font(.system(.title2, design: .rounded, weight: .bold))

                Spacer()

                Button {
                    sheet = .projectNotice
                } label: {
                    Label("关于", systemImage: "info.circle")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(.quaternary, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    sheet = .settings
                } label: {
                    Label("设置", systemImage: "gearshape.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(.quaternary, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ModeSwitch(selection: mode, select: requestMode)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .background(.background)
    }

    @ViewBuilder
    private func sheetContent(_ item: Sheet) -> some View {
        switch item {
        case .projectNotice:
            projectNotice
        case .settings:
            CatLocSettings(
                mode: mode,
                selectMode: requestMode,
                saveAddress: tunnel.saveAddress,
                importData: importPairingData,
                canChangeConnection: !hasActiveLocation && !devicePairing.isRunning && !accessory.isVerifyingConnection
            )
        case .places:
            CatLocPlaces(select: { place in
                selectLocation(place.coordinate, name: place.name, altitude: place.altitude)
                sheet = nil
            }, selectRoute: { route in
                routeToLoad = route
                sheet = nil
            })
        case .coordinates:
            CoordinatesSheet(mode: mode, initial: selection.map {
                TargetLocation(latitude: $0.latitude, longitude: $0.longitude, altitude: $0.altitude ?? 10)
            }) { coordinate, altitude in
                selectLocation(coordinate, altitude: altitude)
                sheet = nil
            }
        }
    }

    private var projectNotice: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("CatLoc 使用说明")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("CatLoc 完全免费。维护 TestFlight 公测不易，欢迎到 GitHub 点个 Star 支持项目。")
                Text("如果你是付费购买的，请立即联系卖家申请退款。")
                Text("本项目仅供个人软件测试，禁止用于任何违规用途。")
                Link(destination: URL(string: "https://github.com/iiranlin/CatLoc")!) {
                    Label("github.com/iiranlin/CatLoc", systemImage: "arrow.up.right")
                        .font(.callout.weight(.semibold))
                }
                .accessibilityLabel("打开 GitHub 上的 CatLoc 项目")
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                sheet = nil
                hasSeenProjectNotice = true
            } label: {
                Text("我知道了")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: 520)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled()
    }

    private func requestMode(_ target: LocationMode) {
        guard target != mode else { return }
        guard !devicePairing.isRunning else {
            feedback.show(L("请先完成或取消本机配对，再切换模式。"))
            return
        }
        if hasActiveLocation {
            feedback.confirm(
                title: String(format: L("切换到%@"), target.title),
                message: L("切换会停止当前定位。虚拟模式需要配对与隧道，外设模式使用本机直连。"),
                button: L("停止并切换")
            ) {
                guard !virtual.hasActiveWork || virtual.stop() else { return }
                if accessory.snapshot.isRunning { accessory.stopAndRestore() }
                if mitm.hasActiveWork { mitm.stop() }
                switchMode(target)
            }
        } else {
            switchMode(target)
        }
    }

    private func switchMode(_ target: LocationMode) {
        mode = target
        if target == .virtual { importDiscoveredPairing() }
        if target == .mitm { Task { await mitm.tunnel.prepare() } }
    }

    private func confirmStopAccessory() {
        feedback.confirm(title: L("停止外设定位"), message: L("停止外设会话后，系统将恢复使用真实位置。"), button: L("停止定位")) {
            accessory.stopAndRestore()
        }
    }

    private func selectLocation(_ coordinate: CLLocationCoordinate2D, name: String? = nil, altitude: Double? = nil) {
        selection = SavedPlace(name: name ?? "", latitude: coordinate.latitude, longitude: coordinate.longitude, altitude: altitude)
        focus = MapFocus(coordinate: accessory.toMapCoordinate(coordinate))
    }

    private func importDiscoveredPairing() {
        guard !pairing.hasPairingFile,
              !hasActiveLocation, !accessory.isVerifyingConnection,
              let remotePairing = accessory.importDiscoveredPairing() else { return }
        do {
            try pairing.installRemotePairing(remotePairing)
        } catch {
            feedback.show(String(format: L("无法为虚拟模式保存配对记录：%@"), error.localizedDescription))
        }
    }

    private func importPairingData(_ data: Data) throws {
        guard !hasActiveLocation, !devicePairing.isRunning, !accessory.isVerifyingConnection else {
            throw CatLocImportError.deviceBusy
        }
        let (normalized, saved) = try CredentialStore.validatePairingData(data)
        guard case .remotePairing = saved else {
            throw PairingImportError.invalidFormat(L("虚拟模式需要 RPPairing 文件。"))
        }
        try pairing.installRemotePairing(normalized)
        _ = try accessory.store.importPairingData(normalized)
        accessory.reloadPairing()
        feedback.show(L("虚拟模式的远程配对文件已导入。"))
    }

    private func openURL(_ url: URL) {
        #if CATLOC_DIRECT_ACCESSORY
        if let command = AccessoryShortcutCommand(url: url) {
            Task {
                do { try await command.run() } catch { feedback.show(error.localizedDescription) }
            }
            return
        }
        #endif
        if let scheme = url.scheme, scheme == "catloc" {
            tunnel.refreshStatus()
            return
        }
        switch url.pathExtension.lowercased() {
        case "gpx":
            importedGPX = url
        case "rppairing", "plist", "mobiledevicepairing", "mobiledevicepair", "mobilepair":
            do {
                try importPairingData(pairing.readPairingFile(url))
            } catch {
                feedback.show(String(format: L("导入配对文件失败：%@"), error.localizedDescription))
            }
        default:
            break
        }
    }

    private func recoveryCard(_ record: InterruptedSessionRecord) -> some View {
        HStack(spacing: 10) {
            Label(record.placeName, systemImage: "arrow.counterclockwise")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("恢复") {
                accessory.resumeInterruptedSession()
            }
            .buttonStyle(.borderedProminent)
            .tint(mode.accent)
            Button("忽略") {
                accessory.dismissInterruptedSession()
            }
            .buttonStyle(.bordered)
        }
        .padding(10)
        .locusGlass(.regular, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 14)
        .padding(.top, 102)
    }
}

struct ModeSwitch: View {
    let selection: LocationMode
    let select: (LocationMode) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(LocationMode.allCases) { mode in
                let selected = mode == selection
                Button {
                    select(mode)
                } label: {
                    Label(mode.title, systemImage: mode.icon)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? .white : .primary)
                        .background {
                            if selected {
                                Capsule().fill(mode == .virtual ? LocusTheme.ink : (mode == .mitm ? LocusTheme.accentSecondary : RelocTheme.accentDeep))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.quaternary, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("定位模式")
    }
}

struct CatLocImportError: LocalizedError {
    static let deviceBusy = CatLocImportError()
    var errorDescription: String? { L("请先结束当前的定位、配对或连接检测，再导入配对文件。") }
}
