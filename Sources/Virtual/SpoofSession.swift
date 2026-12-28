import CoreLocation
import Foundation
import MapKit
import NetworkExtension
import UIKit
import UserNotifications

enum TravelMode: String, CaseIterable, Codable, Identifiable {
    case walk, run, cycle, drive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: return L("步行")
        case .run: return L("跑步")
        case .cycle: return L("骑行")
        case .drive: return L("驾车")
        }
    }

    var icon: String {
        switch self {
        case .walk: return "figure.walk"
        case .run: return "figure.run"
        case .cycle: return "bicycle"
        case .drive: return "car.fill"
        }
    }

    /// Base meters per second before natural variation.
    var baseSpeed: CLLocationSpeed {
        switch self {
        case .walk: return 1.4
        case .run: return 3.3
        case .cycle: return 6.5
        case .drive: return 13.4
        }
    }

    var mkTransportType: MKDirectionsTransportType {
        switch self {
        case .walk, .run: return .walking
        case .cycle, .drive: return .automobile
        }
    }
}

enum SpoofStatus: Equatable {
    case idle
    case connecting
    case active
    case reconnecting
    case dropped(String)

    var label: String {
        switch self {
        case .idle: return L("待开始")
        case .connecting: return L("正在连接")
        case .active: return L("定位运行中")
        case .reconnecting: return L("正在重连")
        case .dropped: return L("连接中断")
        }
    }

    var isDropped: Bool {
        if case .dropped = self { return true }
        return false
    }
}

@MainActor
final class SpoofSession: ObservableObject {
    static let shared = SpoofSession()
    @Published var status: SpoofStatus = .idle {
        didSet {
            guard status != oldValue else { return }
            switch status {
            case .idle:
                if oldValue != .connecting {
                    recordEvent("停止定位")
                }
            case .connecting:
                recordEvent("正在连接")
            case .active:
                recordEvent(oldValue == .reconnecting ? "已恢复定位" : "虚拟定位已启动")
            case .reconnecting:
                recordEvent("正在重连")
            case .dropped:
                break
            }
        }
    }
    @Published private(set) var events: [ProtocolEvent] = []
    @Published var pin: CLLocationCoordinate2D?
    @Published var simulated: CLLocationCoordinate2D?
    @Published var travelMode: TravelMode = .walk
    @Published var lastError: String? {
        didSet {
            if let lastError, lastError != oldValue {
                recordEvent("虚拟定位失败", detail: lastError, isError: true)
            }
        }
    }
    @Published var isBusy = false
    @Published var joystickActive = false

    @Published var favorites: [SavedPlace] = []
    @Published var recents: [SavedPlace] = []
    @Published private(set) var savedRoutes: [SavedRoute] = []

    private var resendTimer: Timer?
    private var healthTimer: Timer?
    private var joystickTimer: Timer?
    private var routeTask: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var joystickVector: CGVector = .zero
    private let locationKeeper = BackgroundKeepAlive()

    private let favoritesKey = "locus.favorites"
    private let recentsKey = "locus.recents"
    private let savedRoutesKey = "catloc.savedRoutes"

    init() {
        favorites = SavedPlace.load(key: favoritesKey)
        recents = SavedPlace.load(key: recentsKey)
        if let data = UserDefaults.standard.data(forKey: savedRoutesKey) {
            savedRoutes = (try? JSONDecoder().decode([SavedRoute].self, from: data))?.filter(\.isValid) ?? []
        }
    }

    private func recordEvent(_ name: String, detail: String = "", isError: Bool = false) {
        events.append(ProtocolEvent(name: name, detail: detail, isError: isError))
        if events.count > 3 {
            events.removeFirst(events.count - 3)
        }
    }

    var isSpoofing: Bool {
        if case .active = status { return true }
        if case .reconnecting = status { return true }
        return false
    }

    func teleport(to coordinate: CLLocationCoordinate2D?, pairing: PairingStore, tunnel: TunnelController) {
        guard requireSetup(pairing: pairing, tunnel: tunnel) else { return }
        guard let coordinate else {
            lastError = L("请先在地图选点或输入坐标。")
            return
        }
        pin = coordinate
        apply(coordinate, pairing: pairing, markRecent: true)
    }

    var hasActiveWork: Bool {
        isBusy || isSpoofing || simulated != nil || joystickActive || routeTask != nil
    }

    @discardableResult
    func stop() -> Bool {
        routeTask?.cancel()
        routeTask = nil
        stopJoystick()
        stopResend()
        stopHealth()
        isBusy = true
        let result: Result<Void, LocationEngineError> = LocationEngine.isSessionActive ? LocationEngine.clear() : .success(())
        isBusy = false
        switch result {
        case .success:
            simulated = nil
            status = .idle
            endBackground()
            // Keep location updates running so the map puck / locate button
            // can return to the real GPS fix (not the leftover pin).
            locationKeeper.start()
            return true
        case .failure(let error):
            lastError = error.localizedDescription
            simulated = nil
            status = .dropped(error.localizedDescription)
            endBackground()
            postDropNotification(error.localizedDescription)
            return false
        }
    }

    /// Best-known real device coordinate (not the teleport pin).
    var realCoordinate: CLLocationCoordinate2D? {
        locationKeeper.lastKnownCoordinate
    }

    /// Start lightweight GPS updates for the map puck / locate button.
    func startLocationUpdates() {
        locationKeeper.start()
    }

    func startJoystick(pairing: PairingStore, tunnel: TunnelController) {
        guard requireSetup(pairing: pairing, tunnel: tunnel) else { return }
        let start = simulated ?? pin ?? locationKeeper.lastKnownCoordinate
        guard let start else {
            lastError = L("请先在地图选点或开始定位，再启用摇杆。")
            return
        }
        if simulated == nil {
            apply(start, pairing: pairing, markRecent: false)
            guard simulated != nil else { return }
        }
        joystickActive = true
        joystickTimer?.invalidate()
        joystickTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tickJoystick(pairing: pairing)
            }
        }
    }

    func updateJoystick(vector: CGVector) {
        joystickVector = vector
    }

    func stopJoystick() {
        joystickActive = false
        joystickVector = .zero
        joystickTimer?.invalidate()
        joystickTimer = nil
    }

    func followRoute(_ coordinates: [CLLocationCoordinate2D], pairing: PairingStore, tunnel: TunnelController) {
        guard requireSetup(pairing: pairing, tunnel: tunnel) else { return }
        guard coordinates.count >= 2 else { return }
        routeTask?.cancel()
        stopJoystick()
        let mode = travelMode
        routeTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { self.routeTask = nil }
            }
            var previous = coordinates[0]
            await MainActor.run {
                self.apply(previous, pairing: pairing, markRecent: true)
            }
            guard self.simulated != nil else { return }
            for next in coordinates.dropFirst() {
                if Task.isCancelled { break }
                let distance = CLLocation(latitude: previous.latitude, longitude: previous.longitude)
                    .distance(from: CLLocation(latitude: next.latitude, longitude: next.longitude))
                var speed = mode.baseSpeed * Double.random(in: 0.88...1.12)
                speed = max(0.8, speed)
                let stepMeters: CLLocationDistance = min(12, max(4, speed * 0.5))
                let steps = max(1, Int(ceil(distance / stepMeters)))
                for i in 1...steps {
                    if Task.isCancelled { break }
                    let t = Double(i) / Double(steps)
                    let coord = CLLocationCoordinate2D(
                        latitude: previous.latitude + (next.latitude - previous.latitude) * t,
                        longitude: previous.longitude + (next.longitude - previous.longitude) * t
                    )
                    let delay = stepMeters / speed
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        self.apply(coord, pairing: pairing, markRecent: false)
                    }
                }
                previous = next
            }
        }
    }

    func addFavorite(name: String, coordinate: CLLocationCoordinate2D, altitude: Double? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var place = SavedPlace(
            name: trimmed.isEmpty ? Self.coordinateLabel(coordinate) : trimmed,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            altitude: altitude
        )
        // Don't let a generic star overwrite a named favorite for the same spot.
        if let existing = favorites.first(where: { $0.id == place.id }) {
            if Self.isGenericFavoriteName(place.name), !Self.isGenericFavoriteName(existing.name) { return }
            place.group = existing.group
            place.note = existing.note
            place.altitude = place.altitude ?? existing.altitude
        }
        favorites.removeAll { $0.id == place.id }
        favorites.insert(place, at: 0)
        SavedPlace.save(favorites, key: favoritesKey)
    }

    func updateFavorite(_ updated: SavedPlace, replacing id: SavedPlace.ID) -> Bool {
        guard let index = favorites.firstIndex(where: { $0.id == id }),
              !favorites.contains(where: { $0.id != id && $0.id == updated.id }) else { return false }
        favorites[index] = updated
        SavedPlace.save(favorites, key: favoritesKey)
        return true
    }

    func removeFavorite(_ place: SavedPlace) {
        favorites.removeAll { $0.id == place.id }
        SavedPlace.save(favorites, key: favoritesKey)
    }

    func removeRecent(_ place: SavedPlace) {
        recents.removeAll { $0.id == place.id }
        SavedPlace.save(recents, key: recentsKey)
    }

    func saveRoute(
        name: String, coordinates: [CLLocationCoordinate2D], options: AccessoryRouteOptions,
        travelMode: TravelMode, paceSeconds: Int?
    ) {
        let route = SavedRoute(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            points: coordinates.map { SavedRoute.Point(latitude: $0.latitude, longitude: $0.longitude) },
            options: options,
            travelMode: travelMode,
            paceSeconds: paceSeconds
        )
        guard route.isValid, !savedRoutes.contains(where: { $0.hasSameContent(as: route) }) else { return }
        savedRoutes.insert(route, at: 0)
        persistRoutes()
    }

    func removeRoute(_ route: SavedRoute) {
        savedRoutes.removeAll { $0.id == route.id }
        persistRoutes()
    }

    func importLocationBackup(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 20 * 1_024 * 1_024
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit,
              let backup = try? JSONDecoder().decode(LocationBackup.self, from: data), backup.isValid else {
            throw NSError(domain: "CatLoc", code: 4, userInfo: [NSLocalizedDescriptionKey: L("收藏与路线备份无效，或超过 20 MB。")])
        }
        var favoriteIDs = Set(favorites.map(\.id))
        for place in backup.favorites where favoriteIDs.insert(place.id).inserted {
            favorites.append(place)
        }
        var routeIDs = Set(savedRoutes.map(\.id))
        for route in backup.routes where routeIDs.insert(route.id).inserted {
            if !savedRoutes.contains(where: { $0.hasSameContent(as: route) }) {
                savedRoutes.append(route)
            }
        }
        SavedPlace.save(favorites, key: favoritesKey)
        persistRoutes()
    }

    private func persistRoutes() {
        if let data = try? JSONEncoder().encode(savedRoutes) {
            UserDefaults.standard.set(data, forKey: savedRoutesKey)
        }
    }

    /// Best display name for starring the current pin (search title, matching recent, etc.).
    func suggestedFavoriteName(for coordinate: CLLocationCoordinate2D, fallback: String? = nil) -> String {
        if let fallback, !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let favorite = favorites.first(where: { $0.id == SavedPlace(name: "", latitude: coordinate.latitude, longitude: coordinate.longitude).id }),
           !Self.isGenericFavoriteName(favorite.name) {
            return favorite.name
        }
        if let recent = recents.first(where: {
            abs($0.latitude - coordinate.latitude) < 0.00015 && abs($0.longitude - coordinate.longitude) < 0.00015
        }), !Self.isGenericFavoriteName(recent.name) {
            return recent.name
        }
        return Self.coordinateLabel(coordinate)
    }

    private static func coordinateLabel(_ coordinate: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude)
    }

    private static func isGenericFavoriteName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "Favorite" { return true }
        // Coordinate-looking labels from older teleports.
        let parts = trimmed.split(separator: ",")
        if parts.count == 2,
           Double(parts[0].trimmingCharacters(in: .whitespaces)) != nil,
           Double(parts[1].trimmingCharacters(in: .whitespaces)) != nil {
            return true
        }
        return false
    }

    private func requireSetup(pairing: PairingStore, tunnel: TunnelController) -> Bool {

        tunnel.refreshStatus()
        guard tunnel.isConnected else {
            if tunnel.kind == .external {
                lastError = L("请在外置隧道工具中连接本机回环，并确认右上角设置中的回环地址与外置隧道一致。")
            } else if tunnel.isBusy || ![NEVPNStatus.invalid, .disconnected].contains(tunnel.internalStatus) {
                lastError = L("内置隧道正在切换连接状态，请稍后再试。")
            } else {
                lastError = L("请在右上角设置中点击「连接内置隧道」。")
            }
            return false
        }

        guard pairing.hasPairingFile else {
            if #available(iOS 27.0, *) {
                lastError = L("请在右上角设置中点击「本机配对」，根据提示完成配对。")
            } else {
                lastError = L("请在右上角设置中点击「导入配对文件」。配对文件通过电脑端获取。")
            }
            return false
        }
        return true
    }

    private func apply(_ coordinate: CLLocationCoordinate2D, pairing: PairingStore, markRecent: Bool) {
        if status == .idle || status.isDropped {
            status = .connecting
        }
        isBusy = true
        let result = LocationEngine.set(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            pairingPath: pairing.pairingPath,
            deviceIP: TunnelConfig.targetIP
        )
        isBusy = false
        switch result {
        case .success:
            simulated = coordinate
            pin = coordinate
            status = .active
            lastError = nil
            beginBackground()
            locationKeeper.start()
            startResend(pairing: pairing)
            startHealth(pairing: pairing)
            if markRecent {
                pushRecent(coordinate)
            }
        case .failure(let error):
            lastError = error.localizedDescription
            if simulated != nil {
                status = .dropped(error.localizedDescription)
                postDropNotification(error.localizedDescription)
            } else {
                status = .idle
            }
        }
    }

    private func tickJoystick(pairing: PairingStore) {
        guard joystickActive, let current = simulated else { return }
        let magnitude = hypot(joystickVector.dx, joystickVector.dy)
        guard magnitude > 0.08 else { return }
        let nx = joystickVector.dx / magnitude
        let ny = -joystickVector.dy / magnitude
        let speed = travelMode.baseSpeed * min(1.0, magnitude) * Double.random(in: 0.9...1.1)
        let dt = 0.25
        let meters = speed * dt
        let next = offset(coordinate: current, eastMeters: nx * meters, northMeters: ny * meters)
        apply(next, pairing: pairing, markRecent: false)
    }

    private func startResend(pairing: PairingStore) {
        resendTimer?.invalidate()
        resendTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let sim = self.simulated else { return }
                _ = LocationEngine.set(
                    latitude: sim.latitude,
                    longitude: sim.longitude,
                    pairingPath: pairing.pairingPath,
                    deviceIP: TunnelConfig.targetIP
                )
            }
        }
    }

    private func stopResend() {
        resendTimer?.invalidate()
        resendTimer = nil
    }

    private func startHealth(pairing: PairingStore) {
        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let sim = self.simulated else { return }
                if case .dropped = self.status {
                    self.status = .reconnecting
                    self.apply(sim, pairing: pairing, markRecent: false)
                } else if !LocationEngine.isSessionActive, self.isSpoofing {
                    self.status = .reconnecting
                    self.apply(sim, pairing: pairing, markRecent: false)
                }
            }
        }
    }

    private func stopHealth() {
        healthTimer?.invalidate()
        healthTimer = nil
    }

    private func pushRecent(_ coordinate: CLLocationCoordinate2D) {
        pushNamedRecent(
            name: Self.coordinateLabel(coordinate),
            coordinate: coordinate
        )
    }

    func pushNamedRecent(name: String, coordinate: CLLocationCoordinate2D, altitude: Double? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let place = SavedPlace(
            name: trimmed.isEmpty ? Self.coordinateLabel(coordinate) : trimmed,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            altitude: altitude
        )
        recents.removeAll {
            abs($0.latitude - place.latitude) < 0.00015 && abs($0.longitude - place.longitude) < 0.00015
        }
        recents.insert(place, at: 0)
        if recents.count > 30 { recents = Array(recents.prefix(30)) }
        SavedPlace.save(recents, key: recentsKey)
    }

    private func beginBackground() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            self?.endBackground()
        }
    }

    private func endBackground() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func postDropNotification(_ message: String) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let content = UNMutableNotificationContent()
        content.title = L("Locus spoof dropped")
        content.body = message
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func offset(coordinate: CLLocationCoordinate2D, eastMeters: Double, northMeters: Double) -> CLLocationCoordinate2D {
        let earth = 6378137.0
        let dLat = northMeters / earth * (180 / .pi)
        let dLon = eastMeters / (earth * cos(coordinate.latitude * .pi / 180)) * (180 / .pi)
        return CLLocationCoordinate2D(latitude: coordinate.latitude + dLat, longitude: coordinate.longitude + dLon)
    }
}
