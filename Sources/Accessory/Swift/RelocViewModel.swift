import CoreLocation
import Foundation
import MapKit
import SwiftUI

@MainActor
public final class RelocViewModel: ObservableObject {
    static let shared = RelocViewModel()
    public let store = CredentialStore()
    public let coreLocation = LiveCoreLocationMonitor()
    private let keepAlive = AccessoryKeepAlive()
    private let geocoder = CLGeocoder()

    // MARK: - Accessory Settings
    @Published public var intervalSeconds: Double {
        didSet { store.intervalSeconds = intervalSeconds }
    }
    @Published public var durationSeconds: Double {
        didSet { store.durationSeconds = durationSeconds }
    }
    @Published public var gcj02CorrectionEnabled: Bool {
        didSet { store.gcj02CorrectionEnabled = gcj02CorrectionEnabled }
    }
    @Published public var backgroundKeepAliveEnabled: Bool {
        didSet {
            guard backgroundKeepAliveEnabled != oldValue else { return }
            store.backgroundKeepAliveEnabled = backgroundKeepAliveEnabled
            if snapshot.isRunning {
                if backgroundKeepAliveEnabled {
                    keepAlive.start(useSilentAudio: false)
                } else {
                    keepAlive.stop()
                }
            }
        }
    }
    @Published public var microJitterEnabled: Bool {
        didSet {
            store.microJitterEnabled = microJitterEnabled
            if snapshot.isRunning {
                if microJitterEnabled {
                    startJitterTimer()
                } else {
                    stopJitterTimer()
                    pushLocationToSession()
                }
            }
        }
    }
    @Published public var appearanceMode: AppAppearanceMode {
        didSet { store.appearanceMode = appearanceMode }
    }
    @Published public var mapStyle: MapDisplayStyle {
        didSet { store.mapStyle = mapStyle }
    }

    // MARK: - Target & Selected Location (WGS-84)
    /// The location currently being sent to the iPhone (or ready to send).
    @Published public var targetLocation: TargetLocation {
        didSet {
            store.lastTargetLocation = targetLocation
            pushLocationToSession()
        }
    }
    /// Candidate pin dropped on the map while a session is already active (allows browsing before tapping "更新到此位置").
    @Published public var pendingLocation: TargetLocation?
    @Published public var selectedPlaceName: String = L("选中位置")
    @Published public var selectedPlaceAddress: String = ""
    @Published var travelMode: TravelMode = .walk {
        didSet { customPaceSeconds = nil }
    }
    @Published var customPaceSeconds: Int?
    @Published private(set) var joystickActive = false
    @Published private(set) var cruiseLocked = false
    @Published private(set) var routeDistance: Double?
    @Published private(set) var movingLocation: TargetLocation?

    // MARK: - Location history and recovery
    @Published public var interruptedSession: InterruptedSessionRecord?
    var onLocationUsed: ((String, TargetLocation) -> Void)?

    // MARK: - Device Pairing & Verification State
    @Published public var pairingStatus: PairingStatus
    @Published public var isVerifyingConnection = false
    @Published public var deviceConnectionStatus = L("本机直连 · 尚未检测")

    // MARK: - Session & Diagnostics
    @Published public var snapshot = SessionSnapshot()
    @Published public var events: [ProtocolEvent] = []
    @Published public var alertMessage: String? {
        didSet {
            if let alertMessage, alertMessage != oldValue {
                appendEvent(ProtocolEvent(name: "operation_failed", detail: alertMessage, isError: true))
            }
        }
    }

    private var mfiSigner: RLMFiSigner?
    private var session: AccessoryLocationSession?
    private var jitterTimer: Timer?
    private var sessionID: UUID?
    private(set) var sessionStartedAt: Date?
    private var motionTask: Task<Void, Never>?
    private var routePlayback: AccessoryRoutePlayback?
    private var joystickVector = CGVector.zero
    private var lastJoystickHeading: CGVector?
    private var motionStartedAt = Date.distantPast
    private var awaitingMotionFix = false

    var currentTarget: TargetLocation { movingLocation ?? targetLocation }
    var motionSpeed: Double {
        if let customPaceSeconds { return 1_000 / Double(customPaceSeconds) }
        return travelMode.baseSpeed
    }
    var motionPaceText: String {
        let seconds = Int((1_000 / motionSpeed).rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }


    public init() {
        self.intervalSeconds = store.intervalSeconds
        self.durationSeconds = store.durationSeconds
        self.gcj02CorrectionEnabled = store.gcj02CorrectionEnabled
        self.backgroundKeepAliveEnabled = store.backgroundKeepAliveEnabled
        self.microJitterEnabled = store.microJitterEnabled
        self.appearanceMode = store.appearanceMode
        self.mapStyle = store.mapStyle
        self.targetLocation = store.lastTargetLocation
        self.interruptedSession = store.loadInterruptedSession()

        self.mfiSigner = store.loadBundledMFiSigner()

        let (_, pairStat) = store.loadPairing()
        self.pairingStatus = pairStat

        self.keepAlive.onDiagnostic = { [weak self] event, details in
            guard let self else { return }
            var payload = details
            payload["event"] = event
            let detailText: String
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
               let str = String(data: data, encoding: .utf8) {
                detailText = str
            } else {
                detailText = "{\"event\":\"\(event)\"}"
            }
            self.appendEvent(ProtocolEvent(name: event, detail: detailText))
        }

        reverseGeocode(wgsLocation: targetLocation)
    }

    // MARK: - Coordinate Mapping Helpers

    public func toMapCoordinate(_ wgs: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        if gcj02CorrectionEnabled {
            return CoordinateTransform.wgs84ToGCJ02(lat: wgs.latitude, lon: wgs.longitude)
        }
        return wgs
    }

    public func fromMapCoordinate(_ mapCoord: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        if gcj02CorrectionEnabled {
            return CoordinateTransform.gcj02ToWGS84(lat: mapCoord.latitude, lon: mapCoord.longitude)
        }
        return mapCoord
    }

    public var activeMapCoordinate: CLLocationCoordinate2D {
        toMapCoordinate(currentTarget.coordinate)
    }

    public var pendingMapCoordinate: CLLocationCoordinate2D? {
        guard let pending = pendingLocation else { return nil }
        return toMapCoordinate(CLLocationCoordinate2D(latitude: pending.latitude, longitude: pending.longitude))
    }

    /// Coordinate currently highlighted in the bottom card (pending selection if browsing, else active target).
    public var inspectedLocation: TargetLocation {
        pendingLocation ?? targetLocation
    }

    public func selectLocationFromMap(_ mapCoord: CLLocationCoordinate2D, name: String? = nil, address: String? = nil) {
        let wgs = fromMapCoordinate(mapCoord)
        selectWGSLocation(
            TargetLocation(latitude: wgs.latitude, longitude: wgs.longitude, altitude: inspectedLocation.altitude),
            name: name,
            address: address
        )
    }

    public func selectWGSLocation(_ wgsLoc: TargetLocation, name: String? = nil, address: String? = nil) {
        if snapshot.isRunning {
            // Keep active reported location unchanged until user taps "更新到此位置".
            pendingLocation = wgsLoc
        } else {
            pendingLocation = nil
            targetLocation = wgsLoc
        }

        if let name, !name.isEmpty {
            selectedPlaceName = name
            selectedPlaceAddress = address ?? String(format: "%.5f, %.5f", wgsLoc.latitude, wgsLoc.longitude)
        } else {
            selectedPlaceName = String(format: "%.5f, %.5f", wgsLoc.latitude, wgsLoc.longitude)
            selectedPlaceAddress = L("正在解析地名…")
            reverseGeocode(wgsLocation: wgsLoc)
        }
    }

    public func clearPendingSelection() {
        pendingLocation = nil
        reverseGeocode(wgsLocation: targetLocation)
    }

    public func applyPendingLocationUpdate() {
        guard let pending = pendingLocation else { return }
        stopMotion()
        targetLocation = pending
        pendingLocation = nil
        onLocationUsed?(selectedPlaceName, targetLocation)
        persistRecoveryRecord()
    }

    private func reverseGeocode(wgsLocation: TargetLocation) {
        geocoder.cancelGeocode()
        let displayCoord = toMapCoordinate(CLLocationCoordinate2D(latitude: wgsLocation.latitude, longitude: wgsLocation.longitude))
        let clLoc = CLLocation(latitude: displayCoord.latitude, longitude: displayCoord.longitude)
        geocoder.reverseGeocodeLocation(clLoc) { [weak self] placemarks, _ in
            Task { @MainActor in
                guard let self, let pm = placemarks?.first else { return }
                let title = pm.name ?? pm.locality ?? pm.administrativeArea ?? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)
                let parts = [pm.administrativeArea, pm.locality, pm.subLocality, pm.thoroughfare, pm.subThoroughfare]
                    .compactMap { $0 }
                    .reduce(into: [String]()) { acc, item in
                        if !acc.contains(item) { acc.append(item) }
                    }
                self.selectedPlaceName = title
                self.selectedPlaceAddress = parts.isEmpty
                    ? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)
                    : parts.joined(separator: " ")
            }
        }
    }

    // MARK: - Optional Stationary Micro-Jitter

    private func startJitterTimer() {
        stopJitterTimer()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.microJitterEnabled, self.snapshot.isRunning else { return }
                self.pushLocationToSession()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        jitterTimer = timer
    }

    private func stopJitterTimer() {
        jitterTimer?.invalidate()
        jitterTimer = nil
    }

    private func pushLocationToSession() {
        let outgoing = microJitterEnabled
            && currentTarget.speedKnots == 0
            ? CoordinateTransform.applyMicroJitter(to: currentTarget)
            : currentTarget
        session?.locationBox.set(outgoing)
    }

    // MARK: - Accessory motion

    func startJoystick(at location: TargetLocation?) {
        let origin = (snapshot.isRunning ? currentTarget : location)
            ?? coreLocation.freshSample().map {
                TargetLocation(latitude: $0.latitude, longitude: $0.longitude, altitude: $0.altitude)
            }
        guard let origin else {
            alertMessage = L("请先在地图选点或开始定位，再启用摇杆。")
            return
        }
        guard prepareMotion(at: origin, label: L("摇杆起点")) else { return }
        joystickActive = true
        startMotionTicks()
    }

    func updateJoystick(_ vector: CGVector) {
        guard joystickActive, vector != .zero || !cruiseLocked else { return }
        joystickVector = vector
        if hypot(vector.dx, vector.dy) > 0.08 { lastJoystickHeading = vector }
    }

    func toggleCruise() {
        guard joystickActive else { return }
        if cruiseLocked {
            cruiseLocked = false
            joystickVector = .zero
        } else if hypot(joystickVector.dx, joystickVector.dy) > 0.08 {
            cruiseLocked = true
        } else if let lastJoystickHeading {
            joystickVector = lastJoystickHeading
            cruiseLocked = true
        } else {
            alertMessage = L("请先推动摇杆，再锁定航向。")
        }
    }

    func followRoute(_ coordinates: [CLLocationCoordinate2D], options: AccessoryRouteOptions) {
        guard let route = AccessoryRoutePlayback(coordinates, options: options) else {
            alertMessage = L("路线需要至少两个不同的有效坐标。")
            return
        }
        let coordinate = route.coordinate
        let origin = TargetLocation(latitude: coordinate.latitude, longitude: coordinate.longitude, altitude: currentTarget.altitude)
        guard prepareMotion(at: origin, label: L("路线起点")) else { return }
        routePlayback = route
        routeDistance = 0
        startMotionTicks()
    }

    func restoreRoutePace(_ route: SavedRoute) {
        if let mode = route.travelMode { travelMode = mode }
        customPaceSeconds = route.paceSeconds
    }

    private func prepareMotion(at location: TargetLocation, label: String) -> Bool {
        guard !snapshot.isRunning || snapshot.mode == .send else {
            alertMessage = L("请先结束外设协议检测。")
            return false
        }
        stopMotion()
        var origin = location
        origin.speedKnots = 0
        if snapshot.isRunning {
            pendingLocation = nil
            targetLocation = origin
            selectedPlaceName = label
            persistRecoveryRecord()
        } else {
            selectWGSLocation(origin, name: label)
            start(mode: .send)
        }
        guard snapshot.isRunning else { return false }
        motionStartedAt = .now
        awaitingMotionFix = true
        return true
    }

    private func startMotionTicks() {
        motionTask = Task { [weak self] in
            let clock = ContinuousClock()
            var previous = clock.now
            while !Task.isCancelled {
                do { try await clock.sleep(for: .milliseconds(250)) } catch { return }
                let now = clock.now
                let duration = previous.duration(to: now).components
                let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
                previous = now
                guard let self else { return }
                self.stepMotion(seconds: min(seconds, 1))
            }
        }
    }

    private func stepMotion(seconds: Double) {
        guard snapshot.isRunning else {
            clearMotion()
            return
        }
        let current = currentTarget
        guard snapshot.lastError == nil, !snapshot.activeSentences.isEmpty,
              let fix = coreLocation.freshSample(since: motionStartedAt),
              fix.isProducedByAccessory == true else {
            awaitingMotionFix = true
            parkMotion()
            return
        }
        if awaitingMotionFix {
            let actual = CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude)
            guard MotionGeometry.distance(actual, current.coordinate) <= 50 else { return }
            awaitingMotionFix = false
        }

        let destination: CLLocationCoordinate2D
        let speed: Double
        let bearing: Double
        if var route = routePlayback {
            route.advance(meters: motionSpeed * seconds)
            routePlayback = route
            routeDistance = route.traveled
            destination = route.coordinate
            speed = route.completed ? 0 : motionSpeed
            bearing = MotionGeometry.bearing(from: current.coordinate, to: destination)
        } else {
            let magnitude = hypot(joystickVector.dx, joystickVector.dy)
            guard magnitude > 0.08 else {
                parkMotion()
                return
            }
            speed = motionSpeed * (cruiseLocked ? 1 : min(1, magnitude))
            bearing = (atan2(joystickVector.dx, -joystickVector.dy) * 180 / .pi + 360)
                .truncatingRemainder(dividingBy: 360)
            destination = MotionGeometry.move(current.coordinate, bearing: bearing, meters: speed * seconds)
        }
        movingLocation = TargetLocation(
            latitude: destination.latitude, longitude: destination.longitude, altitude: current.altitude,
            speedKnots: speed / 0.514444, courseDegrees: bearing
        )
        if routePlayback?.completed == true {
            stopMotion()
            appendEvent(ProtocolEvent(name: "route_completed", detail: "路线播放已结束，当前位置已保留"))
        } else {
            pushLocationToSession()
        }
    }

    private func parkMotion() {
        guard var location = movingLocation, location.speedKnots > 0 else { return }
        location.speedKnots = 0
        movingLocation = location
        pushLocationToSession()
    }

    func stopMotion() {
        let location = movingLocation
        clearMotion()
        guard var location, snapshot.isRunning else { return }
        location.speedKnots = 0
        targetLocation = location
        persistRecoveryRecord()
    }

    private func clearMotion() {
        motionTask?.cancel()
        motionTask = nil
        routePlayback = nil
        if routeDistance != nil { routeDistance = nil }
        if movingLocation != nil { movingLocation = nil }
        if joystickActive { joystickActive = false }
        if cruiseLocked { cruiseLocked = false }
        joystickVector = .zero
        lastJoystickHeading = nil
    }

    // MARK: - Interrupted Session Recovery

    public func resumeInterruptedSession() {
        guard let record = interruptedSession else { return }
        interruptedSession = nil
        store.saveInterruptedSession(nil)

        targetLocation = TargetLocation(latitude: record.latitude, longitude: record.longitude, altitude: record.altitude)
        selectedPlaceName = record.placeName
        pendingLocation = nil
        start(mode: .send)
    }

    public func dismissInterruptedSession() {
        interruptedSession = nil
        store.saveInterruptedSession(nil)
    }

    private func persistRecoveryRecord() {
        let rec = InterruptedSessionRecord(
            placeName: selectedPlaceName,
            latitude: targetLocation.latitude,
            longitude: targetLocation.longitude,
            altitude: targetLocation.altitude
        )
        store.saveInterruptedSession(rec)
    }

    // MARK: - Developer Pairing for Virtual Mode

    func startDevicePairing(onRemotePairing: @escaping (Data) throws -> Void) {
        guard !snapshot.isRunning, !isVerifyingConnection else { return }
        DevicePairingCoordinator.shared.start { [weak self] rawRecord, hostIRK, udid in
            guard let self else { throw CancellationError() }
            let saved = try self.store.saveOnDevicePairedIdentity(rawRecord, hostIRK: hostIRK, udid: udid)
            self.reloadPairing()
            if case .remotePairing(let normalized, _) = saved {
                try onRemotePairing(normalized)
            }
        }
    }

    func importDiscoveredPairing() -> Data? {
        guard !snapshot.isRunning, !DevicePairingCoordinator.shared.isRunning,
              case .remotePairing(let data, _)? = store.loadPairing().0 ?? store.importDiscoveredPairingInDocuments() else {
            return nil
        }
        reloadPairing()
        return data
    }

    public func testConnection() {
        guard !isVerifyingConnection, !snapshot.isRunning else { return }
        #if targetEnvironment(simulator)
        alertMessage = L("本机外设检测需要在真实 iPhone 上运行。")
        #else
        isVerifyingConnection = true
        deviceConnectionStatus = L("正在检测本机外设端点…")
        Task {
            defer { isVerifyingConnection = false }
            do {
                try await AccessoryLocationSession.verifyConnection()
                deviceConnectionStatus = L("本机外设端点可用")
                appendEvent(ProtocolEvent(name: "virtual_accessory_verified", detail: "本机外设 iAP2 握手成功"))
            } catch {
                deviceConnectionStatus = error.localizedDescription
                appendEvent(ProtocolEvent(name: "virtual_accessory_check_failed", detail: error.localizedDescription, isError: true))
                alertMessage = error.localizedDescription
            }
        }
        #endif
    }

    // MARK: - Location Injection Session

    public func start(mode: SessionMode) {
        guard !snapshot.isRunning else { return }
        guard !DevicePairingCoordinator.shared.isRunning, !isVerifyingConnection else {
            alertMessage = L("请先结束配对或设备连接检测，再开始定位。")
            return
        }
        #if targetEnvironment(simulator)
        alertMessage = L("外设定位需要在真实 iPhone 上运行。")
        #else
        guard let mfiSigner else {
            alertMessage = L("未找到有效的 MFi 证书及私钥，请检查本地构建资源。")
            return
        }

        if let pending = pendingLocation {
            targetLocation = pending
            pendingLocation = nil
        }

        if mode == .send {
            onLocationUsed?(selectedPlaceName, targetLocation)
            persistRecoveryRecord()
        }
        if microJitterEnabled {
            startJitterTimer()
        }

        let config = SessionConfiguration(
            mode: mode,
            intervalSeconds: intervalSeconds,
            durationSeconds: mode == .probe ? max(20.0, durationSeconds) : durationSeconds
        )

        if backgroundKeepAliveEnabled { keepAlive.start(useSilentAudio: false) }

        let id = UUID()
        sessionID = id
        sessionStartedAt = .now
        snapshot = SessionSnapshot()
        snapshot.isRunning = true
        snapshot.mode = mode
        appendEvent(ProtocolEvent(name: "session_started", detail: mode == .probe ? "开始检测外设" : "开始外设定位"))
        let newSession = AccessoryLocationSession(
            initialLocation: targetLocation,
            onEvent: { [weak self] event in
                Task { @MainActor in
                    guard let self, self.sessionID == id else { return }
                    self.appendEvent(event)
                }
            },
            onSnapshot: { [weak self] snap in
                Task { @MainActor in
                    guard let self, self.sessionID == id else { return }
                    self.snapshot = snap
                    if !snap.isRunning {
                        self.clearMotion()
                        self.sessionStartedAt = nil
                        self.stopJitterTimer()
                        self.keepAlive.stop()
                    }
                }
            },
            onSubscriptionRestarted: { [weak self] in
                Task { @MainActor in
                    guard let self, self.sessionID == id else { return }
                    self.keepAlive.refreshAfterLocationToggle()
                }
            }
        )
        self.session = newSession
        newSession.start(configuration: config, mfiSigner: mfiSigner)
        #endif
    }

    public func stopAndRestore() {
        if snapshot.isRunning {
            appendEvent(ProtocolEvent(name: "stopped", detail: "停止外设定位"))
        }
        stopJitterTimer()
        clearMotion()
        sessionID = nil
        sessionStartedAt = nil
        session?.stop()
        session = nil
        snapshot.isRunning = false
        keepAlive.stop()
        store.saveInterruptedSession(nil)
        interruptedSession = nil
    }

    // MARK: - Pairing & Places Management

    public func reloadPairing() {
        let (_, pairStat) = store.loadPairing()
        self.pairingStatus = pairStat
    }

    public func removePairingFile() {
        store.removePairingFile()
        reloadPairing()
    }

    private func appendEvent(_ event: ProtocolEvent) {
        events.append(event)
        if events.count > 500 {
            events.removeFirst(events.count - 500)
        }
    }

    public func clearLogs() {
        events.removeAll()
    }

    public func exportedLogsText() -> String {
        let formatter = ISO8601DateFormatter()
        return events.map { "[\(formatter.string(from: $0.timestamp))] \($0.detail)" }.joined(separator: "\n")
    }
}
