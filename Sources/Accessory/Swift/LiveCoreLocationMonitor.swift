import CoreLocation
import Foundation

public struct LiveLocationTelemetry: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let altitude: Double
    public let horizontalAccuracy: Double
    public let isSimulatedBySoftware: Bool?
    public let isProducedByAccessory: Bool?
    public let timestamp: Date
}

/// Streams the system-reported location source for both modes.
@MainActor
public final class LiveCoreLocationMonitor: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published public private(set) var latest: LiveLocationTelemetry?
    @Published public private(set) var isMonitoring = false
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined

    private let manager = CLLocationManager()

    public override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = manager.authorizationStatus
    }

    public func requestAndStart() {
        authorizationStatus = manager.authorizationStatus
        if authorizationStatus == .notDetermined && !isMonitoring {
            manager.requestAlwaysAuthorization()
        }
        manager.startUpdatingLocation()
        if !isMonitoring { isMonitoring = true }
    }

    func setBackgroundUpdates(_ enabled: Bool) {
        manager.allowsBackgroundLocationUpdates = enabled
    }

    public func stop() {
        manager.stopUpdatingLocation()
        isMonitoring = false
    }

    func pulseForAccessoryLock(requestSingleFix: Bool = false) {
        authorizationStatus = manager.authorizationStatus
        manager.stopUpdatingLocation()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.isMonitoring else { return }
            self.manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            self.manager.startUpdatingLocation()
            if requestSingleFix {
                self.manager.requestLocation()
            }
        }
    }

    func freshSample(at now: Date = .now, since earliest: Date = .distantPast) -> LiveLocationTelemetry? {
        guard authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse,
              let latest, latest.timestamp >= earliest,
              now.timeIntervalSince(latest.timestamp) <= 15 else { return nil }
        return latest
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            let previous = authorizationStatus
            authorizationStatus = self.manager.authorizationStatus
            switch authorizationStatus {
            case .denied, .restricted:
                latest = nil
            case .authorizedAlways, .authorizedWhenInUse:
                if isMonitoring && previous != authorizationStatus {
                    self.manager.startUpdatingLocation()
                }
            default:
                break
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last(where: { $0.horizontalAccuracy >= 0 }) else { return }
        let snap = LiveLocationTelemetry(
            latitude: loc.coordinate.latitude,
            longitude: loc.coordinate.longitude,
            altitude: loc.altitude,
            horizontalAccuracy: loc.horizontalAccuracy,
            isSimulatedBySoftware: loc.sourceInformation?.isSimulatedBySoftware,
            isProducedByAccessory: loc.sourceInformation?.isProducedByAccessory,
            timestamp: loc.timestamp
        )
        Task { @MainActor in
            guard isMonitoring,
                  authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse else { return }
            if let latest, latest.timestamp > snap.timestamp { return }
            latest = snap
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Ignore transient CoreLocation failures.
    }
}
