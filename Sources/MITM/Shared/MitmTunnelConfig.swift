import Foundation

enum MitmTunnelConfiguration {
    static let ifaceIPKey = "TunnelIfaceIP"
    static let peerIPKey = "TunnelPeerIP"
    static let defaultIfaceIP = "10.7.1.1/32"
    static let defaultPeerIP = "10.7.0.1/32"

    static let mitmEnabledKey = "WlocMitmEnabled"
    static let targetKey = "WlocTarget"
    static let proxyPort: UInt16 = 19090
    static let adminPort: UInt16 = 19091
    static let proxyHosts = ["gs-loc.apple.com", "gs-loc-cn.apple.com"]

    static let logTailCommand = "__wloc_log__"
    static let logClearCommand = "__wloc_log_clear__"

    static func encodeTarget(_ target: MitmTarget) -> String {
        guard let data = try? JSONEncoder().encode(target) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func encodeTargetData(_ target: MitmTarget) -> Data? {
        try? JSONEncoder().encode(target)
    }

    static func decodeTarget(_ text: String?) -> MitmTarget? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(MitmTarget.self, from: data)
    }

    static func decodeTarget(_ data: Data) -> MitmTarget? {
        try? JSONDecoder().decode(MitmTarget.self, from: data)
    }
}

struct MitmTarget: Codable, Equatable, Sendable {
    var latitude: Double
    var longitude: Double
    var horizontalAccuracy: Double = 5
    var verticalAccuracy: Double = 5
    var altitude: Double = 10

    init(latitude: Double, longitude: Double, horizontalAccuracy: Double = 5, verticalAccuracy: Double = 5, altitude: Double = 10) {
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.verticalAccuracy = verticalAccuracy
        self.altitude = altitude
    }
}
