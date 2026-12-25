import Foundation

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
