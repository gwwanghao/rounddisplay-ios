import Foundation
import MotoNavigationCore

enum AmapDirectError: LocalizedError {
    case missingKey
    case invalidEndpoint
    case invalidResponse
    case api(code: String, message: String)

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "请先在设置中填写高德 Web 服务 Key"
        case .invalidEndpoint:
            return "高德服务地址无效"
        case .invalidResponse:
            return "高德服务返回了无法识别的数据"
        case let .api(code, message):
            switch code {
            case "10001", "10003", "10005":
                return "高德 Key 无效或权限不足（\(code)）"
            case "10029":
                return "高德 Key 的日调用额度已用完（\(code)）"
            default:
                break
            }
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "高德服务暂时不可用（\(code)）" : "\(text)（\(code)）"
        }
    }
}

/// Plans routes directly against AMap's REST API. The app only needs a Web
/// service key; no self-hosted gateway is involved.
final class AmapDirectRouteProvider: NavigationRouteProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var apiKey: String
    private var travelMode: NavigationTravelMode = .driving
    private let session: URLSession
    private let decoder = JSONDecoder()

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.session = session
    }

    func updateKey(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        apiKey = key
    }

    /// Applies to every later route request, including reroutes raised by
    /// NavCore while navigation is already running.
    func updateTravelMode(_ mode: NavigationTravelMode) {
        lock.lock()
        defer { lock.unlock() }
        travelMode = mode
    }

    private var currentKey: String {
        lock.lock()
        defer { lock.unlock() }
        return apiKey
    }

    private var currentMode: NavigationTravelMode {
        lock.lock()
        defer { lock.unlock() }
        return travelMode
    }

    func route(for request: RouteRequest) async throws -> RouteEnvelope {
        let payload = try await fetchRoutePayload(for: request)
        guard let path = payload.route?.paths?.first else {
            throw AmapDirectError.api(code: "NO_ROUTE", message: "高德没有返回可用路线")
        }
        let route = try Self.transform(
            path: path,
            generatedAtMs: UInt64(Date().timeIntervalSince1970 * 1_000)
        )
        return RouteEnvelope(requestID: request.requestID, route: route)
    }

    /// Returns up to three alternatives from one AMap request: strategy 32 for
    /// driving, alternative_route 3 for walking and bicycling.
    func routeOptions(for request: RouteRequest) async throws -> [RoutePlan] {
        let payload = try await fetchRoutePayload(for: request)
        guard let paths = payload.route?.paths, !paths.isEmpty else {
            throw AmapDirectError.api(code: "NO_ROUTE", message: "高德没有返回可用路线")
        }
        let generatedAtMs = UInt64(Date().timeIntervalSince1970 * 1_000)
        var seen = Set<String>()
        var routes: [RoutePlan] = []
        for path in paths.prefix(3) {
            guard let route = try? Self.transform(path: path, generatedAtMs: generatedAtMs),
                  route.polyline.count >= 2,
                  route.totalDistanceM > 0,
                  route.totalDurationS > 0,
                  seen.insert(route.routeID).inserted
            else { continue }
            routes.append(route)
        }
        guard !routes.isEmpty else {
            throw AmapDirectError.api(code: "NO_ROUTE", message: "高德没有返回可用路线")
        }
        return routes
    }

    private func fetchRoutePayload(for request: RouteRequest) async throws -> AmapRoutePayload {
        let key = currentKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AmapDirectError.missingKey }
        let mode = currentMode

        let origin = ChinaCoordinateTransform.wgs84ToGCJ02(request.origin)
        let destination = ChinaCoordinateTransform.wgs84ToGCJ02(request.destination)
        var components = URLComponents(string: "https://restapi.amap.com/v5/direction/\(mode.rawValue)")
        var items = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "origin", value: Self.format(origin)),
            URLQueryItem(name: "destination", value: Self.format(destination)),
        ]
        if mode == .driving {
            items.append(URLQueryItem(name: "strategy", value: "32"))
            items.append(URLQueryItem(name: "show_fields", value: "cost,polyline,navi,tmcs"))
        } else {
            // Walking and bicycling have no strategy field and no live traffic;
            // the multi-route knob is alternative_route.
            items.append(URLQueryItem(name: "alternative_route", value: "3"))
            items.append(URLQueryItem(name: "show_fields", value: "cost,polyline,navi"))
        }
        if mode != .bicycling, let poiID = request.destinationPOIID, !poiID.isEmpty {
            items.append(URLQueryItem(name: "destination_id", value: poiID))
        }
        components?.queryItems = items
        guard let url = components?.url, url.scheme == "https" else {
            throw AmapDirectError.invalidEndpoint
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.timeoutInterval = 15
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw AmapDirectError.invalidResponse
        }
        let payload = try decoder.decode(AmapRoutePayload.self, from: data)
        try payload.checkStatus(fallbackMessage: "高德路线规划失败")
        return payload
    }

    private static func format(_ point: GCJ02Point) -> String {
        String(format: "%.6f,%.6f", point.longitudeDeg, point.latitudeDeg)
    }

    // MARK: Response transform

    private static func transform(
        path: AmapRoutePayload.Path,
        generatedAtMs: UInt64
    ) throws -> RoutePlan {
        let steps = path.steps ?? []
        guard steps.count <= 512 else { throw AmapDirectError.invalidResponse }

        var polyline: [GCJ02Point] = []
        var maneuvers: [RouteManeuver] = []
        var traffic: [TrafficSegment] = []
        var routeOffsetM = 0.0
        var missingStepGeometry = false

        for (index, step) in steps.enumerated() {
            let stepDistanceM = max(0, Double(step.stepDistance ?? "") ?? 0)
            let stepPoints = stepGeometry(step, stepDistanceM: stepDistanceM)
            if stepDistanceM > 0, stepPoints.count < 2 { missingStepGeometry = true }
            appendPolyline(&polyline, stepPoints)

            let action = step.navi?.action ?? ""
            let assistantAction = step.navi?.assistantAction ?? ""
            maneuvers.append(
                RouteManeuver(
                    id: UInt32(index + 1),
                    type: maneuverType(action: action, assistantAction: assistantAction),
                    routeOffsetM: (routeOffsetM + stepDistanceM).rounded(to: 2),
                    roadName: compact(step.roadName, maximum: 96),
                    instruction: compact(step.instruction, maximum: 256),
                    roundaboutExit: roundaboutExit("\(action) \(assistantAction)")
                )
            )

            var tmcOffsetM = routeOffsetM
            for tmc in step.tmcs ?? [] {
                let distanceM = max(0, Double(tmc.distance ?? "") ?? 0)
                let endOffsetM = tmcOffsetM + distanceM
                appendTraffic(
                    &traffic,
                    start: tmcOffsetM,
                    end: endOffsetM,
                    level: trafficLevel(tmc.status ?? "")
                )
                tmcOffsetM = endOffsetM
            }
            routeOffsetM += stepDistanceM
        }

        if missingStepGeometry || polyline.count < 2 {
            let complete = parsePolyline(path.polyline ?? "")
            if complete.count >= 2 {
                polyline = complete
            } else if missingStepGeometry {
                throw AmapDirectError.invalidResponse
            }
        }
        guard polyline.count >= 2 else { throw AmapDirectError.invalidResponse }
        guard polyline.count <= 8_192, traffic.count <= 2_048 else {
            throw AmapDirectError.invalidResponse
        }

        let totalDistanceM = max(0, Double(path.distance ?? "") ?? routeOffsetM)
        let stepDurationS = steps.reduce(0.0) { $0 + max(0, Double($1.cost?.duration ?? "") ?? 0) }
        let durationCandidate = Double(path.cost?.duration ?? "") ?? (stepDurationS > 0
            ? stepDurationS
            : Double(path.duration ?? "") ?? 0)
        let totalDurationS = max(0, Int(durationCandidate.rounded()))

        return RoutePlan(
            routeID: routeIdentifier(path: path, polyline: polyline,
                                     totalDistanceM: totalDistanceM, totalDurationS: totalDurationS),
            provider: "amap",
            coordinateSystem: "GCJ-02",
            generatedAtMs: generatedAtMs,
            totalDistanceM: totalDistanceM.rounded(to: 2),
            totalDurationS: totalDurationS,
            polyline: polyline,
            maneuvers: maneuvers,
            traffic: traffic
        )
    }

    private static func routeIdentifier(
        path: AmapRoutePayload.Path,
        polyline: [GCJ02Point],
        totalDistanceM: Double,
        totalDurationS: Int
    ) -> String {
        let providerID = compact(path.pathID ?? path.id, maximum: 80)
        if !providerID.isEmpty {
            return compact("amap-\(providerID)", maximum: 96)
        }
        let first = polyline.first ?? GCJ02Point(longitudeDeg: 0, latitudeDeg: 0)
        let last = polyline.last ?? first
        return "amap-\(Int(totalDistanceM.rounded()))-\(totalDurationS)-\(polyline.count)-"
            + String(format: "%.5f-%.5f-%.5f-%.5f",
                     first.longitudeDeg, first.latitudeDeg, last.longitudeDeg, last.latitudeDeg)
    }

    private static func stepGeometry(
        _ step: AmapRoutePayload.Step,
        stepDistanceM: Double
    ) -> [GCJ02Point] {
        let polyline = parsePolyline(step.polyline ?? "")
        if polyline.count >= 2 || stepDistanceM == 0 { return polyline }

        // Some responses omit step geometry but still include it in every TMC.
        // Recover only when coverage is complete; partial fragments would draw
        // a straight line or truncate the route.
        let tmcs = step.tmcs ?? []
        var recovered: [GCJ02Point] = []
        var coveredDistanceM = 0.0
        for tmc in tmcs {
            let distanceM = max(0, Double(tmc.distance ?? "") ?? 0)
            if distanceM == 0 { continue }
            let points = parsePolyline(tmc.polyline ?? "")
            if points.count < 2 { return [] }
            appendPolyline(&recovered, points)
            coveredDistanceM += distanceM
        }
        return coveredDistanceM + 1 >= stepDistanceM ? recovered : []
    }

    private static func parsePolyline(_ value: String) -> [GCJ02Point] {
        guard !value.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        var points: [GCJ02Point] = []
        for encoded in value.split(separator: ";") {
            let parts = encoded.split(separator: ",")
            guard parts.count == 2,
                  let longitude = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                  let latitude = Double(parts[1].trimmingCharacters(in: .whitespaces)),
                  longitude.isFinite, latitude.isFinite,
                  (-180 ... 180).contains(longitude),
                  (-90 ... 90).contains(latitude)
            else { return [] }
            points.append(
                GCJ02Point(
                    longitudeDeg: (longitude * 10_000_000).rounded() / 10_000_000,
                    latitudeDeg: (latitude * 10_000_000).rounded() / 10_000_000
                )
            )
        }
        return points
    }

    private static func appendPolyline(_ target: inout [GCJ02Point], _ points: [GCJ02Point]) {
        for point in points where target.last != point {
            target.append(point)
        }
    }

    private static func appendTraffic(
        _ target: inout [TrafficSegment],
        start: Double,
        end: Double,
        level: TrafficLevel
    ) {
        guard end > start else { return }
        let start = start.rounded(to: 2)
        let end = end.rounded(to: 2)
        if let previous = target.last,
           previous.level == level,
           abs(previous.endOffsetM - start) < 0.01
        {
            target[target.count - 1] = TrafficSegment(
                startOffsetM: previous.startOffsetM,
                endOffsetM: end,
                level: level
            )
            return
        }
        target.append(TrafficSegment(startOffsetM: start, endOffsetM: end, level: level))
    }

    private static func maneuverType(action: String, assistantAction: String) -> ManeuverType {
        let primary = compact(action, maximum: 96)
        let assistant = compact(assistantAction, maximum: 96)
        let combined = "\(primary) \(assistant)"

        if combined.contains("到达目的地") || assistant.contains("到达") || assistant.contains("目的地") {
            return .arrive
        }
        if combined.contains("驶出环岛") || combined.contains("离开环岛") || combined.contains("出环岛") {
            return .exit
        }
        if combined.contains("环岛") { return .roundabout }
        if combined.contains("右后方") || combined.contains("右转掉头") || combined.contains("向右掉头") {
            return .uTurnRight
        }
        if combined.contains("左后方") || combined.contains("掉头") { return .uTurnLeft }
        if combined.contains("右前方") || combined.contains("稍向右") || combined.contains("靠右") {
            return .slightRight
        }
        if combined.contains("左前方") || combined.contains("稍向左") || combined.contains("靠左") {
            return .slightLeft
        }
        if combined.contains("急向右") || combined.contains("大幅右转") { return .sharpRight }
        if combined.contains("急向左") || combined.contains("大幅左转") { return .sharpLeft }
        if combined.contains("右转") { return .right }
        if combined.contains("左转") { return .left }
        if combined.contains("直行") || combined.contains("沿") ||
            combined.contains("前行") || combined.contains("继续")
        {
            return .continue
        }
        return .unknown
    }

    private static func trafficLevel(_ status: String) -> TrafficLevel {
        let value = compact(status, maximum: 32).lowercased()
        if value.contains("严重拥堵") || value == "blocked" || value == "severe" {
            return .severe
        }
        if value.contains("拥堵") || value == "congested" { return .congested }
        if value.contains("缓行") || value == "slow" { return .slow }
        if value.contains("畅通") || value == "smooth" || value == "free" { return .freeFlow }
        return .unknown
    }

    private static func roundaboutExit(_ text: String) -> Int {
        guard let range = text.range(of: "第\\s*(\\d{1,2})\\s*个?出口", options: .regularExpression)
        else { return 0 }
        let digits = text[range].filter(\.isNumber)
        return min(32, Int(digits).map { max(0, $0) } ?? 0)
    }

    private static func compact(_ value: String?, maximum: Int) -> String {
        let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return String(text.prefix(maximum))
    }
}

private extension Double {
    func rounded(to digits: Int) -> Double {
        let scale = Foundation.pow(10, Double(digits))
        return (self * scale).rounded() / scale
    }
}

// MARK: - AMap payload

struct AmapRoutePayload: Decodable {
    let status: String?
    let info: String?
    let infocode: String?
    let route: Route?

    struct Route: Decodable {
        let paths: [Path]?
    }

    struct Path: Decodable {
        let distance: String?
        let duration: String?
        let polyline: String?
        let steps: [Step]?
        let cost: Cost?
        let pathID: String?
        let id: String?

        enum CodingKeys: String, CodingKey {
            case distance, duration, polyline, steps, cost, id
            case pathID = "path_id"
        }
    }

    struct Step: Decodable {
        let instruction: String?
        let roadName: String?
        let stepDistance: String?
        let polyline: String?
        let cost: Cost?
        let navi: Navi?
        let tmcs: [Tmc]?

        enum CodingKeys: String, CodingKey {
            case instruction, polyline, cost, navi, tmcs
            case roadName = "road_name"
            case stepDistance = "step_distance"
        }
    }

    struct Navi: Decodable {
        let action: String?
        let assistantAction: String?

        enum CodingKeys: String, CodingKey {
            case action
            case assistantAction = "assistant_action"
        }
    }

    struct Cost: Decodable {
        let duration: String?
    }

    struct Tmc: Decodable {
        let distance: String?
        let status: String?
        let polyline: String?

        enum CodingKeys: String, CodingKey {
            case distance, status, polyline
            case distanceAlt = "tmc_distance"
            case statusAlt = "tmc_status"
            case polylineAlt = "tmc_polyline"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let primaryDistance = try container.decodeIfPresent(String.self, forKey: .distance)
            let alternateDistance = try container.decodeIfPresent(String.self, forKey: .distanceAlt)
            distance = primaryDistance ?? alternateDistance

            let primaryStatus = try container.decodeIfPresent(String.self, forKey: .status)
            let alternateStatus = try container.decodeIfPresent(String.self, forKey: .statusAlt)
            status = primaryStatus ?? alternateStatus

            let primaryPolyline = try container.decodeIfPresent(String.self, forKey: .polyline)
            let alternatePolyline = try container.decodeIfPresent(String.self, forKey: .polylineAlt)
            polyline = primaryPolyline ?? alternatePolyline
        }
    }

    func checkStatus(fallbackMessage: String) throws {
        guard status == "1" else {
            throw AmapDirectError.api(
                code: infocode ?? "UNKNOWN",
                message: info ?? fallbackMessage
            )
        }
    }
}
