#if CATLOC_DIRECT_ACCESSORY
import AppIntents
import CoreLocation
import Foundation

enum AccessoryShortcutCommand {
    case coordinate(SavedPlace)
    case favorite(String)
    case route(String)
    case stop
    case invalid

    @MainActor
    func run() async throws {
        let accessory = RelocViewModel.shared
        if case .stop = self {
            if accessory.snapshot.isRunning { accessory.stopAndRestore() }
            return
        }
        if case .invalid = self { throw AccessoryShortcutError.invalidInput }

        guard !SpoofSession.shared.hasActiveWork, !DevicePairingCoordinator.shared.isRunning,
              !accessory.isVerifyingConnection,
              !accessory.snapshot.isRunning || accessory.snapshot.mode == .send else {
            throw AccessoryShortcutError.busy
        }

        accessory.alertMessage = nil
        switch self {
        case .coordinate(let place):
            try start(place, using: accessory)
        case .favorite(let name):
            guard let place = SpoofSession.shared.favorites.first(where: { $0.id == name || $0.name == name }) else {
                throw AccessoryShortcutError.itemNotFound
            }
            try start(place, using: accessory)
        case .route(let name):
            guard let route = SpoofSession.shared.savedRoutes.first(where: { $0.id.uuidString == name || $0.name == name }) else {
                throw AccessoryShortcutError.itemNotFound
            }
            accessory.restoreRoutePace(route)
            accessory.followRoute(route.coordinates, options: route.options)
        case .stop, .invalid:
            return
        }
        if let message = accessory.alertMessage { throw AccessoryShortcutError.unavailable(message) }
        guard accessory.snapshot.isRunning else { throw AccessoryShortcutError.unavailable(L("外设会话未启动。")) }
        UserDefaults.standard.set(LocationMode.accessory.rawValue, forKey: LocationMode.storageKey)
    }

    @MainActor
    private func start(_ place: SavedPlace, using accessory: RelocViewModel) throws {
        guard CLLocationCoordinate2DIsValid(place.coordinate), place.altitude?.isFinite != false else {
            throw AccessoryShortcutError.invalidInput
        }
        let target = TargetLocation(latitude: place.latitude, longitude: place.longitude,
                                    altitude: place.altitude ?? accessory.currentTarget.altitude)
        accessory.selectWGSLocation(target, name: place.name)
        if accessory.snapshot.isRunning {
            accessory.applyPendingLocationUpdate()
        } else {
            accessory.start(mode: .send)
        }
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "catloc", let action = url.host?.lowercased() else { return nil }
        let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let name = values.first(where: { $0.name == "name" })?.value
        switch action {
        case "stop":
            self = .stop
        case "start":
            guard let latitude = values.first(where: { $0.name == "lat" })?.value.flatMap(Double.init),
                  let longitude = values.first(where: { $0.name == "lon" })?.value.flatMap(Double.init) else {
                self = .invalid
                return
            }
            let altitude = values.first(where: { $0.name == "alt" })?.value
            guard altitude == nil || altitude.flatMap(Double.init)?.isFinite == true else {
                self = .invalid
                return
            }
            self = .coordinate(SavedPlace(name: name ?? "", latitude: latitude, longitude: longitude,
                                          altitude: altitude.flatMap(Double.init)))
        case "favorite":
            self = name.map(Self.favorite) ?? .invalid
        case "route":
            self = name.map(Self.route) ?? .invalid
        default:
            return nil
        }
    }
}

private enum AccessoryShortcutError: LocalizedError {
    case invalidInput, busy, itemNotFound, unavailable(String)

    var errorDescription: String? {
        switch self {
        case .invalidInput: return L("请提供有效的坐标或收藏名称。")
        case .busy: return L("请先结束虚拟定位、外设检测或设备配对。")
        case .itemNotFound: return L("未找到指定的收藏地点或路线。")
        case .unavailable(let message): return message
        }
    }
}

struct StartAccessoryCoordinateIntent: AppIntent {
    static let title: LocalizedStringResource = "指定外设定位坐标"
    static let openAppWhenRun = true
    @Parameter(title: "纬度") var latitude: Double
    @Parameter(title: "经度") var longitude: Double
    @Parameter(title: "海拔（米）") var altitude: Double?

    func perform() async throws -> some IntentResult {
        try await AccessoryShortcutCommand.coordinate(
            SavedPlace(name: "", latitude: latitude, longitude: longitude, altitude: altitude)
        ).run()
        return .result()
    }
}

struct StartAccessoryFavoriteIntent: AppIntent {
    static let title: LocalizedStringResource = "开始收藏地点外设定位"
    static let openAppWhenRun = true
    @Parameter(title: "收藏地点名称") var name: String

    func perform() async throws -> some IntentResult {
        try await AccessoryShortcutCommand.favorite(name).run()
        return .result()
    }
}

struct StartAccessoryRouteIntent: AppIntent {
    static let title: LocalizedStringResource = "播放收藏路线"
    static let openAppWhenRun = true
    @Parameter(title: "收藏路线名称") var name: String

    func perform() async throws -> some IntentResult {
        try await AccessoryShortcutCommand.route(name).run()
        return .result()
    }
}

struct StopAccessoryLocationIntent: AppIntent {
    static let title: LocalizedStringResource = "停止外设定位"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        try await AccessoryShortcutCommand.stop.run()
        return .result()
    }
}

struct CatLocShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartAccessoryCoordinateIntent(), phrases: ["用\(.applicationName)指定位置"],
                    shortTitle: "指定坐标", systemImageName: "location")
        AppShortcut(intent: StartAccessoryFavoriteIntent(), phrases: ["用\(.applicationName)定位到收藏地点"],
                    shortTitle: "收藏定位", systemImageName: "star")
        AppShortcut(intent: StartAccessoryRouteIntent(), phrases: ["用\(.applicationName)播放收藏路线"],
                    shortTitle: "播放路线", systemImageName: "road.lanes")
        AppShortcut(intent: StopAccessoryLocationIntent(), phrases: ["停止\(.applicationName)外设定位"],
                    shortTitle: "停止定位", systemImageName: "stop.circle")
    }
}
#endif
