import CoreLocation
import Foundation

enum AccessoryRouteLoop: String, CaseIterable, Codable, Identifiable {
    case once, roundTrip, circuit

    var id: Self { self }

    var title: String {
        switch self {
        case .once: return L("单次")
        case .roundTrip: return L("折返")
        case .circuit: return L("闭合循环")
        }
    }
}

struct AccessoryRouteOptions: Codable, Equatable {
    var loop: AccessoryRouteLoop = .once
    var startFraction = 0.0
    var distanceLimitKM = 0.0
    var lapLimit = 0

    var isValid: Bool {
        (0...1).contains(startFraction) && (0...100).contains(distanceLimitKM) && (0...100).contains(lapLimit)
    }
}

struct AccessoryRoutePlayback {
    private struct Point {
        let coordinate: CLLocationCoordinate2D
        let distance: Double
    }

    private let points: [Point]
    private let options: AccessoryRouteOptions
    private let startDistance: Double
    private(set) var traveled = 0.0
    private(set) var completed = false

    private var length: Double { points[points.count - 1].distance }
    private var lapLength: Double { options.loop == .roundTrip ? length * 2 : length }
    private var direction: Double {
        options.loop == .roundTrip && phase >= length ? -1 : 1
    }
    private var phase: Double {
        let distance = startDistance + traveled
        return options.loop == .once ? min(distance, length) : distance.truncatingRemainder(dividingBy: lapLength)
    }

    var coordinate: CLLocationCoordinate2D {
        let distance = direction < 0 ? lapLength - phase : phase
        var lower = 0
        var upper = points.count - 1
        while upper - lower > 1 {
            let middle = (lower + upper) / 2
            if points[middle].distance <= distance {
                lower = middle
            } else {
                upper = middle
            }
        }
        let a = points[lower]
        let b = points[upper]
        let fraction = (distance - a.distance) / (b.distance - a.distance)
        return CLLocationCoordinate2D(
            latitude: a.coordinate.latitude + (b.coordinate.latitude - a.coordinate.latitude) * fraction,
            longitude: MotionGeometry.wrapLongitude(a.coordinate.longitude
                + MotionGeometry.wrapLongitude(b.coordinate.longitude - a.coordinate.longitude) * fraction)
        )
    }

    init?(_ coordinates: [CLLocationCoordinate2D], options: AccessoryRouteOptions) {
        guard options.isValid, let first = coordinates.first,
              coordinates.allSatisfy(CLLocationCoordinate2DIsValid) else { return nil }
        var points = [Point(coordinate: first, distance: 0)]
        let end = options.loop == .circuit ? [first] : []
        for coordinate in coordinates.dropFirst() + end {
            guard let previous = points.last else { break }
            let length = MotionGeometry.distance(previous.coordinate, coordinate)
            if length > 0.05 {
                points.append(Point(coordinate: coordinate, distance: previous.distance + length))
            }
        }
        guard points.count > 1, let last = points.last else { return nil }
        self.points = points
        self.options = options
        startDistance = min(1, max(0, options.startFraction)) * last.distance
    }

    mutating func advance(meters: Double) {
        var limit = options.distanceLimitKM > 0 ? options.distanceLimitKM * 1_000 : .infinity
        if options.loop == .once {
            limit = min(limit, length - startDistance)
        } else if options.lapLimit > 0 {
            limit = min(limit, Double(options.lapLimit) * lapLength - startDistance)
        }
        traveled = min(limit, traveled + meters)
        completed = traveled >= limit
    }
}

enum MotionGeometry {
    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let radians = Double.pi / 180
        let lat = a.latitude * radians
        let nextLat = b.latitude * radians
        let delta = wrapLongitude(b.longitude - a.longitude) * radians
        let y = sin(delta) * cos(nextLat)
        let x = cos(lat) * sin(nextLat) - sin(lat) * cos(nextLat) * cos(delta)
        return (atan2(y, x) / radians + 360).truncatingRemainder(dividingBy: 360)
    }

    static func move(_ coordinate: CLLocationCoordinate2D, bearing: Double, meters: Double) -> CLLocationCoordinate2D {
        let radians = Double.pi / 180
        let lat = coordinate.latitude * radians
        let angle = bearing * radians
        let arc = meters / 6_371_008.8
        let nextLat = asin(min(1, max(-1, sin(lat) * cos(arc) + cos(lat) * sin(arc) * cos(angle))))
        let delta = atan2(sin(angle) * sin(arc) * cos(lat), cos(arc) - sin(lat) * sin(nextLat))
        return CLLocationCoordinate2D(
            latitude: nextLat / radians,
            longitude: wrapLongitude(coordinate.longitude + delta / radians)
        )
    }

    static func wrapLongitude(_ longitude: Double) -> Double {
        (longitude + 540).truncatingRemainder(dividingBy: 360) - 180
    }
}
