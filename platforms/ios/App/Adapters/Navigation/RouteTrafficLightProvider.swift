import Foundation
import MotoNavigationCore

struct RouteTrafficLight: Identifiable, Equatable, Sendable {
    let id: String
    let location: WGS84Point
}

/// AMap's driving response only exposes a red-light count, not positions, so
/// signal locations come from OpenStreetMap's `highway=traffic_signals` nodes.
/// The lookup is best-effort and never blocks route planning.
final class RouteTrafficLightProvider: @unchecked Sendable {
    private static let maximumSpanDegrees = 0.30
    private static let maximumDistanceM = 35.0
    private static let maximumLights = 120
    private static let endpoints = [
        "https://overpass.kumi.systems/api/interpreter",
        "https://overpass.osm.jp/api/interpreter",
        "https://overpass-api.de/api/interpreter",
    ]

    private let session: URLSession
    private let lock = NSLock()
    private var cache: [String: [RouteTrafficLight]] = [:]

    init(session: URLSession = .shared) {
        self.session = session
    }

    func routeKey(_ route: [GCJ02Point]) -> String {
        guard let first = route.first, let last = route.last else { return "-" }
        return "\(route.count)-\(first.latitudeDeg)-\(first.longitudeDeg)-"
            + "\(last.latitudeDeg)-\(last.longitudeDeg)"
    }

    func cached(for key: String) -> [RouteTrafficLight]? {
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    func fetch(route: [GCJ02Point]) async -> [RouteTrafficLight] {
        let key = routeKey(route)
        if let cached = cached(for: key) { return cached }

        let coordinates = route.map {
            ChinaCoordinateTransform.gcj02ToWGS84($0)
        }
        guard coordinates.count >= 2,
              let first = coordinates.first
        else { return [] }

        var minLatitude = first.latitudeDeg
        var maxLatitude = first.latitudeDeg
        var minLongitude = first.longitudeDeg
        var maxLongitude = first.longitudeDeg
        for point in coordinates.dropFirst() {
            minLatitude = min(minLatitude, point.latitudeDeg)
            maxLatitude = max(maxLatitude, point.latitudeDeg)
            minLongitude = min(minLongitude, point.longitudeDeg)
            maxLongitude = max(maxLongitude, point.longitudeDeg)
        }
        guard maxLatitude - minLatitude <= Self.maximumSpanDegrees,
              maxLongitude - minLongitude <= Self.maximumSpanDegrees
        else { return [] }

        let padding = 0.002
        let query = """
        [out:json][timeout:10];\
        node["highway"="traffic_signals"](\
        \(minLatitude - padding),\(minLongitude - padding),\
        \(maxLatitude + padding),\(maxLongitude + padding));\
        out body;
        """

        for endpoint in Self.endpoints {
            guard let lights = await request(query, endpoint: endpoint, route: coordinates),
                  !lights.isEmpty
            else { continue }
            lock.lock()
            cache[key] = lights
            lock.unlock()
            return lights
        }
        return []
    }

    private func request(
        _ query: String,
        endpoint: String,
        route: [WGS84Point]
    ) async -> [RouteTrafficLight]? {
        guard let url = URL(string: endpoint) else { return nil }
        var components = URLComponents()
        components.queryItems = [URLQueryItem(name: "data", value: query)]
        guard let body = components.percentEncodedQuery?.data(using: .utf8) else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/x-www-form-urlencoded; charset=utf-8",
                         forHTTPHeaderField: "Content-Type")
        request.setValue("moto-gps/1.0 (route traffic lights)",
                         forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200 ..< 300).contains(http.statusCode)
            else { return nil }
            return Self.parse(data, route: route)
        } catch {
            return nil
        }
    }

    private static func parse(_ data: Data, route: [WGS84Point]) -> [RouteTrafficLight] {
        guard let payload = try? JSONDecoder().decode(OverpassResponse.self, from: data)
        else { return [] }
        var found: [(index: Int, light: RouteTrafficLight)] = []
        var seen = Set<String>()
        for element in payload.elements ?? [] {
            guard element.type == "node",
                  let latitude = element.lat,
                  let longitude = element.lon,
                  latitude.isFinite, longitude.isFinite
            else { continue }
            guard let nearest = nearestRouteIndex(
                latitude: latitude, longitude: longitude, route: route
            ), nearest.distanceM <= maximumDistanceM else { continue }

            let identifier = String(format: "%.6f,%.6f", latitude, longitude)
            guard seen.insert(identifier).inserted else { continue }
            found.append((
                nearest.index,
                RouteTrafficLight(
                    id: identifier,
                    location: WGS84Point(longitudeDeg: longitude, latitudeDeg: latitude)
                )
            ))
        }
        found.sort { $0.index < $1.index }
        return found.prefix(maximumLights).map(\.light)
    }

    private static func nearestRouteIndex(
        latitude: Double,
        longitude: Double,
        route: [WGS84Point]
    ) -> (index: Int, distanceM: Double)? {
        // Local equirectangular projection is accurate enough at the tens of
        // metres scale used for snapping a signal to the road.
        let latitudeScale = 111_320.0
        let longitudeScale = 111_320.0 * cos(latitude * .pi / 180)
        var best: (index: Int, distanceM: Double)?
        for (index, point) in route.enumerated() {
            let dx = (point.longitudeDeg - longitude) * longitudeScale
            let dy = (point.latitudeDeg - latitude) * latitudeScale
            let distance = sqrt(dx * dx + dy * dy)
            if distance < (best?.distanceM ?? .greatestFiniteMagnitude) {
                best = (index, distance)
            }
        }
        return best
    }
}

private struct OverpassResponse: Decodable {
    let elements: [Element]?

    struct Element: Decodable {
        let type: String?
        let id: Int64?
        let lat: Double?
        let lon: Double?
    }
}
