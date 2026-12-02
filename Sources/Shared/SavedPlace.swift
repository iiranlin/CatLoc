import CoreLocation
import Foundation

struct SavedPlace: Identifiable, Codable, Equatable {
    var id: String { "\(latitude),\(longitude)" }
    var name: String
    var latitude: Double
    var longitude: Double
    var altitude: Double? = nil
    var group: String? = nil
    var note: String? = nil

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    static func load(key: String) -> [SavedPlace] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([SavedPlace].self, from: data) else {
            return []
        }
        return decoded
    }

    static func save(_ places: [SavedPlace], key: String) {
        if let data = try? JSONEncoder().encode(places) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct SavedRoute: Identifiable, Codable, Equatable {
    struct Point: Codable, Equatable {
        let latitude: Double
        let longitude: Double

        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }

    var id = UUID()
    var name: String
    var points: [Point]
    var options: AccessoryRouteOptions
    var travelMode: TravelMode? = nil
    var paceSeconds: Int? = nil

    var coordinates: [CLLocationCoordinate2D] { points.map(\.coordinate) }
    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && points.count >= 2
            && points.allSatisfy { CLLocationCoordinate2DIsValid($0.coordinate) } && options.isValid
            && (paceSeconds.map { (30...3_600).contains($0) } ?? true)
    }

    func hasSameContent(as other: Self) -> Bool {
        name == other.name && points == other.points && options == other.options
            && travelMode == other.travelMode && paceSeconds == other.paceSeconds
    }
}

struct LocationBackup: Codable {
    var schema = "catloc.locations"
    var version = 1
    var favorites: [SavedPlace]
    var routes: [SavedRoute]

    var isValid: Bool {
        schema == "catloc.locations" && version == 1
            && favorites.allSatisfy { CLLocationCoordinate2DIsValid($0.coordinate) }
            && routes.allSatisfy(\.isValid)
    }
}
