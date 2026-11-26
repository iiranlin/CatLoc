import CoreLocation
import NetworkExtension
import SwiftUI

enum LocationMode: String, CaseIterable, Identifiable {
    case virtual, accessory

    var id: Self { self }
    var title: String { self == .virtual ? "虚拟定位" : "外设" }
    var icon: String { self == .virtual ? "location.fill" : "antenna.radiowaves.left.and.right" }
    var accent: Color { self == .virtual ? LocusTheme.accent : RelocTheme.accent }
}

struct MapFocus {
    let id = UUID()
    let coordinate: CLLocationCoordinate2D
}

@main
struct CatLocApp: App {
    @StateObject private var virtual = SpoofSession()
    @StateObject private var accessory = RelocViewModel()
    @StateObject private var pairing = PairingStore()
    @StateObject private var tunnel = TunnelController()

    var body: some Scene {
        WindowGroup {
            CatLocRoot()
                .environmentObject(virtual)
                .environmentObject(accessory)
                .environmentObject(pairing)
                .environmentObject(tunnel)
                .preferredColorScheme(accessory.appearanceMode.colorScheme)
        }
    }
}

struct CatLocRoot: View {
    @EnvironmentObject private var virtual: SpoofSession
    @EnvironmentObject private var accessory: RelocViewModel
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var tunnel: TunnelController
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var devicePairing = DevicePairingCoordinator.shared
    @AppStorage("catloc.locationMode") private var mode = LocationMode.virtual
    @StateObject private var feedback = CatLocFeedback()
    @State private var sheet: Sheet?
    @State private var focus: MapFocus?
    @State private var pendingGPX: URL?

    private enum Sheet: String, Identifiable {
        case settings, places, coordinates, diagnostics
        var id: Self { self }
    }

    private var hasActiveLocation: Bool {
        virtual.hasActiveWork || accessory.snapshot.isRunning
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .bottom) {
                MapHomeView(
                    mode: mode,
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
                    openPlaces: { sheet = .places },
                    openDiagnostics: { sheet = .diagnostics },
                    openSettings: { sheet = .settings },
                    stopAccessory: confirmStopAccessory
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
        }
        .tint(mode.accent)
        .environmentObject(feedback)
        .sheet(item: $sheet) { item in
            sheetContent(item)
                .catLocAlert(feedback)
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
        .onOpenURL(perform: openURL)
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
            tunnel.refreshStatus()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await tunnel.loadStatus()
            if mode == .accessory { importDiscoveredPairing() }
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
            if accessory.host != tunnel.address { accessory.host = tunnel.address }
            accessory.onLocationUsed = { [weak virtual] name, location in
                virtual?.pushNamedRecent(name: name, coordinate: location.coordinate, altitude: location.altitude)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "location.viewfinder")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(mode.accent)
                    .frame(width: 40, height: 40)
                    .background(mode.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))

                Text("CatLoc")
                    .font(.system(.title2, design: .rounded, weight: .bold))

                Spacer()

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
        case .settings:
            CatLocSettings(
                mode: mode,
                selectMode: requestMode,
                saveAddress: saveAddress,
                importData: importPairingData,
                canChangeConnection: !hasActiveLocation && !devicePairing.isRunning && !accessory.isVerifyingConnection
            )
        case .places:
            CatLocPlaces { place in
                selectLocation(place.coordinate, name: place.name, altitude: place.altitude)
                sheet = nil
            }
        case .coordinates:
            CoordinatesSheet(mode: mode, initial: mode == .accessory ? accessory.inspectedLocation : virtual.pin.map {
                TargetLocation(latitude: $0.latitude, longitude: $0.longitude, altitude: 10)
            }) { coordinate, altitude in
                selectLocation(coordinate, altitude: altitude)
                sheet = nil
            }
        case .diagnostics:
            ProtocolLogsView(viewModel: accessory)
        }
    }

    private func requestMode(_ target: LocationMode) {
        guard target != mode else { return }
        guard !devicePairing.isRunning else {
            feedback.show("请先完成或取消本机配对，再切换模式。")
            return
        }
        if hasActiveLocation {
            feedback.confirm(
                title: "切换到\(target.title)",
                message: "切换会停止当前定位。隧道连接保留，可在新模式中继续使用。",
                button: "停止并切换"
            ) {
                guard !virtual.hasActiveWork || virtual.stop() else { return }
                if accessory.snapshot.isRunning { accessory.stopAndRestore() }
                switchMode(target)
            }
        } else {
            switchMode(target)
        }
    }

    private func switchMode(_ target: LocationMode) {
        mode = target
        if target == .virtual, let file = pendingGPX {
            pendingGPX = nil
            NotificationCenter.default.post(name: .catLocImportGPX, object: file)
        }
        if target == .accessory { importDiscoveredPairing() }
    }

    private func confirmStopAccessory() {
        feedback.confirm(title: "停止外设定位", message: "停止外设会话后，系统将恢复使用真实位置。", button: "停止定位") {
            accessory.stopAndRestore()
        }
    }

    private func selectLocation(_ coordinate: CLLocationCoordinate2D, name: String? = nil, altitude: Double? = nil) {
        if mode == .accessory {
            accessory.selectWGSLocation(
                TargetLocation(latitude: coordinate.latitude, longitude: coordinate.longitude, altitude: altitude ?? accessory.inspectedLocation.altitude),
                name: name
            )
        } else {
            virtual.pin = coordinate
        }
        focus = MapFocus(coordinate: mode == .accessory ? accessory.toMapCoordinate(coordinate) : coordinate)
    }

    private func saveAddress(_ input: String) -> Bool {
        guard tunnel.saveAddress(input) else { return false }
        if accessory.host != tunnel.address { accessory.host = tunnel.address }
        return true
    }

    private func importDiscoveredPairing() {
        guard !hasActiveLocation, !accessory.isVerifyingConnection,
              let remotePairing = accessory.importDiscoveredPairing() else { return }
        do {
            try pairing.installRemotePairing(remotePairing)
        } catch {
            feedback.show("无法为虚拟定位保存配对记录：\(error.localizedDescription)")
        }
    }

    private func importPairingData(_ data: Data) throws {
        guard !hasActiveLocation, !devicePairing.isRunning, !accessory.isVerifyingConnection else {
            throw CatLocImportError.deviceBusy
        }
        let (normalized, saved) = try CredentialStore.validatePairingData(data)
        _ = try accessory.store.importPairingData(normalized)
        accessory.reloadPairing()
        accessory.invalidateDeviceConnection()
        if case .remotePairing = saved {
            try pairing.installRemotePairing(normalized)
            feedback.show("远程配对文件已导入，两种模式均可使用。")
        } else {
            feedback.show("外设配对文件已导入。虚拟定位使用 RPPairing 记录。")
        }
    }

    private func openURL(_ url: URL) {
        if url.scheme == "catloc" {
            tunnel.refreshStatus()
            return
        }
        switch url.pathExtension.lowercased() {
        case "gpx":
            if mode == .virtual {
                NotificationCenter.default.post(name: .catLocImportGPX, object: url)
            } else {
                pendingGPX = url
                requestMode(.virtual)
            }
        case "rppairing", "plist", "mobiledevicepairing", "mobiledevicepair", "mobilepair":
            do {
                try importPairingData(pairing.readPairingFile(url))
            } catch {
                feedback.show("导入配对文件失败：\(error.localizedDescription)")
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
                            if selected { Capsule().fill(mode == .virtual ? LocusTheme.ink : RelocTheme.accentDeep) }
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
    var errorDescription: String? { "请先结束当前的定位、配对或连接检测，再导入配对文件。" }
}

extension Notification.Name {
    static let catLocImportGPX = Notification.Name("catloc.importGPX")
}
