import CoreLocation
import Foundation
import MapKit

enum RouteBuilder {
    static func roadRoute(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D,
        mode: TravelMode
    ) async throws -> [CLLocationCoordinate2D] {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = mode.mkTransportType
        request.requestsAlternateRoutes = false

        let directions = MKDirections(request: request)
        let response = try await directions.calculate()
        guard let route = response.routes.first else {
            throw NSError(domain: "Locus", code: 1, userInfo: [NSLocalizedDescriptionKey: "No route found"])
        }
        return sample(polyline: route.polyline, every: 12)
    }

    static func sample(polyline: MKPolyline, every meters: CLLocationDistance) -> [CLLocationCoordinate2D] {
        var coords = [CLLocationCoordinate2D](repeating: .init(), count: polyline.pointCount)
        polyline.getCoordinates(&coords, range: NSRange(location: 0, length: polyline.pointCount))
        return sample(coordinates: coords, every: meters)
    }

    static func sample(coordinates: [CLLocationCoordinate2D], every meters: CLLocationDistance) -> [CLLocationCoordinate2D] {
        guard coordinates.count > 1 else { return coordinates }
        var sampled = [coordinates[0]]
        for (a, b) in zip(coordinates, coordinates.dropFirst()) {
            let dist = CLLocation(latitude: a.latitude, longitude: a.longitude)
                .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
            let steps = max(1, Int(ceil(dist / meters)))
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                sampled.append(CLLocationCoordinate2D(
                    latitude: a.latitude + (b.latitude - a.latitude) * t,
                    longitude: a.longitude + (b.longitude - a.longitude) * t
                ))
            }
        }
        return sampled
    }
}

enum GPXCodec {
    static func parse(_ url: URL) throws -> [CLLocationCoordinate2D] {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 20 * 1_024 * 1_024
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else {
            throw NSError(domain: "CatLoc", code: 5, userInfo: [NSLocalizedDescriptionKey: L("GPX 文件超过 20 MB。")])
        }
        let parser = XMLParser(data: data)
        let reader = GPXReader()
        parser.delegate = reader
        parser.shouldProcessNamespaces = true
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), reader.isGPX else {
            throw NSError(domain: "CatLoc", code: 2, userInfo: [NSLocalizedDescriptionKey: L("GPX 文件格式无效。")])
        }
        let coordinates = reader.track.isEmpty ? reader.waypoints : reader.track
        guard !coordinates.isEmpty else {
            throw NSError(domain: "CatLoc", code: 3, userInfo: [NSLocalizedDescriptionKey: L("GPX 文件没有有效的坐标。")])
        }
        return coordinates
    }

    static func export(_ coordinates: [CLLocationCoordinate2D], name: String = L("CatLoc 路线")) -> String {
        let title = name.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        var body = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="CatLoc" xmlns="http://www.topografix.com/GPX/1/1">
          <trk>
            <name>\(title)</name>
            <trkseg>

        """
        for c in coordinates {
            body += String(format: "      <trkpt lat=\"%.6f\" lon=\"%.6f\"></trkpt>\n", c.latitude, c.longitude)
        }
        body += """
            </trkseg>
          </trk>
        </gpx>
        """
        return body
    }
}

private final class GPXReader: NSObject, XMLParserDelegate {
    private(set) var isGPX = false
    private(set) var track: [CLLocationCoordinate2D] = []
    private(set) var waypoints: [CLLocationCoordinate2D] = []
    private var hasRoot = false

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        if !hasRoot {
            hasRoot = true
            isGPX = elementName == "gpx"
            if !isGPX { parser.abortParsing() }
            return
        }
        guard ["trkpt", "rtept", "wpt"].contains(elementName),
              let lat = attributes["lat"].flatMap(Double.init),
              let lon = attributes["lon"].flatMap(Double.init) else { return }
        let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        guard CLLocationCoordinate2DIsValid(coordinate) else { return }
        if elementName == "wpt" {
            waypoints.append(coordinate)
        } else {
            track.append(coordinate)
        }
    }
}
