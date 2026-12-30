import Foundation
import MotoNavigationCore

/// 演示路线是可重试的模拟流程，但「几何体装不上」属于硬错误：以前这里静默
/// return，位置源就一直等在起点，看起来像演示卡在原地不动，界面上也没有任何提示。
enum DemoNavigationError: LocalizedError {
    case unusableGeometry

    var errorDescription: String? {
        switch self {
        case .unusableGeometry:
            return "演示路线几何不可用：算路结果太短，离线兜底也接不上，请停止后重新开始演示"
        }
    }
}

private struct DemoDrivePath: Sendable {
    let points: [WGS84Point]
    let cumulativeDistancesM: [Double]

    init?(points: [WGS84Point]) {
        guard points.count >= 2 else { return nil }
        self.points = points
        var cumulative = Array(repeating: 0.0, count: points.count)
        for index in 1 ..< points.count {
            cumulative[index] = cumulative[index - 1] + Self.distance(
                from: points[index - 1],
                to: points[index]
            )
        }
        guard let distance = cumulative.last, distance > 1 else { return nil }
        cumulativeDistancesM = cumulative
    }

    var distanceM: Double { cumulativeDistancesM.last ?? 0 }

    func point(at offsetM: Double) -> WGS84Point {
        let offset = max(0, min(offsetM, distanceM))
        guard let upperIndex = cumulativeDistancesM.firstIndex(where: { $0 > offset }) else {
            return points[points.count - 1]
        }
        guard upperIndex > 0 else { return points[0] }
        let lowerIndex = upperIndex - 1
        let segmentDistance = cumulativeDistancesM[upperIndex] -
            cumulativeDistancesM[lowerIndex]
        let fraction = segmentDistance > 0
            ? (offset - cumulativeDistancesM[lowerIndex]) / segmentDistance
            : 0
        let start = points[lowerIndex]
        let end = points[upperIndex]
        return WGS84Point(
            longitudeDeg: start.longitudeDeg +
                (end.longitudeDeg - start.longitudeDeg) * fraction,
            latitudeDeg: start.latitudeDeg +
                (end.latitudeDeg - start.latitudeDeg) * fraction
        )
    }

    private static func distance(from start: WGS84Point, to end: WGS84Point) -> Double {
        let earthRadiusM = 6_371_000.0
        let latitude = (start.latitudeDeg + end.latitudeDeg) * 0.5 * .pi / 180
        let northM = (end.latitudeDeg - start.latitudeDeg) * .pi / 180 * earthRadiusM
        let eastM = (end.longitudeDeg - start.longitudeDeg) * .pi / 180 *
            cos(latitude) * earthRadiusM
        return hypot(eastM, northM)
    }
}

/// Couples the demo route provider to the simulated GNSS source. The source
/// emits only the initial D-building fix until the provider has returned a
/// route, then follows that exact returned polyline by travelled metres.
@MainActor
final class DemoNavigationSession {
    fileprivate private(set) var drivePath: DemoDrivePath?
    fileprivate private(set) var routeRevision = 0

    /// 装填模拟路径，返回 false 表示这份几何体没法骑（点太少或长度不足）。
    /// 同一份几何体重复送达（路况刷新会带回一模一样的 polyline）不递增 revision，
    /// 否则位置源会把骑手拽回起点，进度看起来在倒退。
    func install(route: RoutePlan) -> Bool {
        let points = route.polyline.map(ChinaCoordinateTransform.gcj02ToWGS84)
        guard let path = DemoDrivePath(points: points) else { return false }
        if let existing = drivePath, Self.sameGeometry(existing.points, points) { return true }
        drivePath = path
        routeRevision &+= 1
        return true
    }

    private static func sameGeometry(_ lhs: [WGS84Point], _ rhs: [WGS84Point]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) where abs(a.latitudeDeg - b.latitudeDeg) > 1e-6
            || abs(a.longitudeDeg - b.longitudeDeg) > 1e-6 { return false }
        return true
    }
}

@MainActor
final class DemoNavigationLocationSource: NavigationLocationSource {
    private static let frameRateHz = 25.0
    private static let frameIntervalSeconds = 1.0 / frameRateHz
    /// Demo cruise speed in km/h, adjustable live from the ride screen.
    var speedKPH: Double
    private var speedMps: Double { max(0, speedKPH) / 3.6 }
    private let session: DemoNavigationSession
    /// 演示起点：骑手的真实定位；一次定位都没有时退回标注好的西安起点。
    private let origin: WGS84Point?
    private var task: Task<Void, Never>?

    init(session: DemoNavigationSession, speedKPH: Double = 60, origin: WGS84Point? = nil) {
        self.session = session
        self.speedKPH = max(0, speedKPH)
        self.origin = origin
    }

    func start(
        onFix: @escaping @MainActor (NavigationFix) -> Void,
        onFailure _: @escaping @MainActor (String) -> Void
    ) throws {
        stop()

        // This first real POI coordinate triggers the route request. Movement
        // deliberately waits for DemoNavigationRouteProvider to install the
        // returned geometry, preventing a hand-drawn path from diverging from
        // what the display is rendering.
        Self.emit(
            point: origin ?? XianDemoFixture.requestedOriginWGS84,
            heading: 0,
            speedMps: 0,
            onFix: onFix
        )

        task = Task { @MainActor [weak self] in
            guard let self else { return }
            let session = self.session
            var observedRevision = session.routeRevision
            // Accumulate travelled metres instead of deriving them from the
            // elapsed time, so changing speed never teleports the rider.
            var travelledM = 0.0
            var lastTickAt = ProcessInfo.processInfo.systemUptime
            var nextFrameAt = lastTickAt
            while !Task.isCancelled {
                guard let path = session.drivePath else {
                    try? await Task.sleep(for: .milliseconds(40))
                    continue
                }

                if observedRevision != session.routeRevision {
                    observedRevision = session.routeRevision
                    travelledM = 0
                    lastTickAt = ProcessInfo.processInfo.systemUptime
                    nextFrameAt = lastTickAt
                }

                let now = ProcessInfo.processInfo.systemUptime
                let deltaSeconds = min(max(now - lastTickAt, 0), 0.5)
                lastTickAt = now
                travelledM = min(path.distanceM,
                                 travelledM + self.speedMps * deltaSeconds)
                let tangentHalfWindowM = 11.0
                let point = path.point(at: travelledM)
                let heading = Self.bearing(
                    from: path.point(at: travelledM - tangentHalfWindowM),
                    to: path.point(at: travelledM + tangentHalfWindowM)
                )
                let isFinal = travelledM >= path.distanceM
                Self.emit(
                    point: point,
                    heading: heading,
                    speedMps: isFinal ? 0 : self.speedMps,
                    onFix: onFix
                )
                if isFinal {
                    // Shared NavCore confirms arrival using consecutive fixes.
                    try? await Task.sleep(for: .milliseconds(40))
                    if !Task.isCancelled {
                        Self.emit(
                            point: point,
                            heading: heading,
                            speedMps: 0,
                            onFix: onFix
                        )
                    }
                    return
                }

                nextFrameAt += Self.frameIntervalSeconds
                let delay = nextFrameAt - ProcessInfo.processInfo.systemUptime
                if delay > 0 {
                    try? await Task.sleep(for: .seconds(delay))
                } else {
                    nextFrameAt = ProcessInfo.processInfo.systemUptime
                    await Task.yield()
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private static func emit(
        point: WGS84Point,
        heading: Double,
        speedMps: Double,
        onFix: @escaping @MainActor (NavigationFix) -> Void
    ) {
        onFix(
            NavigationFix(
                coordinate: point,
                horizontalAccuracyM: 3.5,
                speedMps: speedMps,
                courseDeg: heading,
                timestamp: Date()
            )
        )
    }

    private static func bearing(from start: WGS84Point, to end: WGS84Point) -> Double {
        let latitudeA = start.latitudeDeg * .pi / 180
        let latitudeB = end.latitudeDeg * .pi / 180
        let longitudeDelta = (end.longitudeDeg - start.longitudeDeg) * .pi / 180
        let y = sin(longitudeDelta) * cos(latitudeB)
        let x = cos(latitudeA) * sin(latitudeB) -
            sin(latitudeA) * cos(latitudeB) * cos(longitudeDelta)
        return (atan2(y, x) * 180 / .pi + 360)
            .truncatingRemainder(dividingBy: 360)
    }
}

/// Uses the live AMap provider for every demo route request. If the test
/// phone has no network, it falls back to the checked-in OSM/ODbL route so the
/// hardware demo remains usable without persisting an AMap response in source.
final class DemoNavigationRouteProvider: NavigationRouteProviding, @unchecked Sendable {
    private let liveProvider: AmapDirectRouteProvider
    private let session: DemoNavigationSession

    init(liveProvider: AmapDirectRouteProvider, session: DemoNavigationSession) {
        self.liveProvider = liveProvider
        self.session = session
    }

    func route(for request: RouteRequest) async throws -> RouteEnvelope {
        // 路况刷新会带着同一个 routeID 再进来一次，这种请求不能重装几何体；
        // 首次算路和偏航重算才需要装填。
        let shouldInstall = request.previousRouteID == nil || request.isReroute
        let liveRoute: RoutePlan?
        do {
            let envelope = try await liveProvider.route(for: request)
            liveRoute = Self.withStableDemoIdentity(
                envelope.route,
                rerouted: request.isReroute,
                provider: "amap-gateway-demo-live"
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            liveRoute = nil
        }
        // 高德失败，或返回的几何体短到没法骑，才用离线兜底，让演示在没网的
        // 车机上照样能跑。
        var routes: [RoutePlan] = []
        if let liveRoute { routes.append(liveRoute) }
        routes.append(Self.fallbackRoute(
            rerouted: request.isReroute,
            generatedAtMs: UInt64(Date().timeIntervalSince1970 * 1_000),
            anchoredAt: request.origin
        ))
        guard shouldInstall else {
            return RouteEnvelope(requestID: request.requestID, route: routes[0])
        }
        for route in routes {
            if await session.install(route: route) {
                return RouteEnvelope(requestID: request.requestID, route: route)
            }
        }
        throw DemoNavigationError.unusableGeometry
    }

    private static func withStableDemoIdentity(
        _ route: RoutePlan,
        rerouted: Bool,
        provider: String
    ) -> RoutePlan {
        RoutePlan(
            routeID: rerouted ? XianDemoFixture.reroutedRouteID : XianDemoFixture.routeID,
            provider: provider,
            coordinateSystem: route.coordinateSystem,
            generatedAtMs: route.generatedAtMs,
            totalDistanceM: route.totalDistanceM,
            totalDurationS: route.totalDurationS,
            speedLimitKPH: 50,
            polyline: route.polyline,
            maneuvers: route.maneuvers,
            traffic: route.traffic
        )
    }

    #if DEBUG
    /// The checked-in OSM route, for offline UI screenshots only.
    static func designFixtureRoute() -> RoutePlan {
        fallbackRoute(rerouted: false, generatedAtMs: 0,
                      anchoredAt: XianDemoFixture.requestedOriginWGS84)
    }
    #endif

    private static func fallbackRoute(rerouted: Bool, generatedAtMs: UInt64,
                                      anchoredAt origin: WGS84Point) -> RoutePlan {
        // 兜底形状是标注好的西安真实路网。整条折线先按骑手位置平移，再还原成
        // GCJ-02：骑手在西安时位移接近 0，不在西安时也不会装出一条千里之外的
        // 路径，方屏的地图缓存和模拟位置因此始终对得上。
        let shiftLongitude = origin.longitudeDeg - XianDemoFixture.requestedOriginWGS84.longitudeDeg
        let shiftLatitude = origin.latitudeDeg - XianDemoFixture.requestedOriginWGS84.latitudeDeg
        let polyline = XianDemoFixture.routeWGS84.map {
            ChinaCoordinateTransform.wgs84ToGCJ02(WGS84Point(
                longitudeDeg: $0.longitudeDeg + shiftLongitude,
                latitudeDeg: $0.latitudeDeg + shiftLatitude
            ))
        }
        let cumulative = cumulativeDistances(points: polyline)
        let totalDistanceM = cumulative.last ?? 0
        let maneuvers = XianDemoFixture.maneuvers.map { fixture in
            RouteManeuver(
                id: fixture.id,
                type: fixture.type,
                routeOffsetM: cumulative[fixture.routePointIndex],
                roadName: fixture.roadName,
                instruction: fixture.instruction
            )
        }
        return RoutePlan(
            routeID: rerouted ? XianDemoFixture.reroutedRouteID : XianDemoFixture.routeID,
            provider: "openstreetmap-demo-fallback",
            generatedAtMs: generatedAtMs,
            totalDistanceM: totalDistanceM,
            totalDurationS: XianDemoFixture.fallbackDurationS,
            speedLimitKPH: 50,
            polyline: polyline,
            maneuvers: maneuvers,
            traffic: []
        )
    }

    private static func cumulativeDistances(points: [GCJ02Point]) -> [Double] {
        var output = Array(repeating: 0.0, count: points.count)
        guard points.count > 1 else { return output }
        for index in 1 ..< points.count {
            output[index] = output[index - 1] + distance(
                from: points[index - 1],
                to: points[index]
            )
        }
        return output
    }

    private static func distance(from start: GCJ02Point, to end: GCJ02Point) -> Double {
        let earthRadiusM = 6_371_000.0
        let latitude = (start.latitudeDeg + end.latitudeDeg) * 0.5 * .pi / 180
        let northM = (end.latitudeDeg - start.latitudeDeg) * .pi / 180 * earthRadiusM
        let eastM = (end.longitudeDeg - start.longitudeDeg) * .pi / 180 *
            cos(latitude) * earthRadiusM
        return hypot(eastM, northM)
    }
}

enum ChinaCoordinateTransform {
    private static let earthAxisM = 6_378_245.0
    private static let eccentricitySquared = 0.006693421622965943

    static func gcj02ToWGS84(_ point: GCJ02Point) -> WGS84Point {
        var minimumLongitude = point.longitudeDeg - 0.02
        var maximumLongitude = point.longitudeDeg + 0.02
        var minimumLatitude = point.latitudeDeg - 0.02
        var maximumLatitude = point.latitudeDeg + 0.02
        var candidate = WGS84Point(
            longitudeDeg: point.longitudeDeg,
            latitudeDeg: point.latitudeDeg
        )

        for _ in 0 ..< 32 {
            candidate = WGS84Point(
                longitudeDeg: (minimumLongitude + maximumLongitude) * 0.5,
                latitudeDeg: (minimumLatitude + maximumLatitude) * 0.5
            )
            let projected = wgs84ToGCJ02(candidate)
            if projected.longitudeDeg < point.longitudeDeg {
                minimumLongitude = candidate.longitudeDeg
            } else {
                maximumLongitude = candidate.longitudeDeg
            }
            if projected.latitudeDeg < point.latitudeDeg {
                minimumLatitude = candidate.latitudeDeg
            } else {
                maximumLatitude = candidate.latitudeDeg
            }
        }
        return candidate
    }

    static func wgs84ToGCJ02(_ point: WGS84Point) -> GCJ02Point {
        if point.longitudeDeg < 72.004 || point.longitudeDeg > 137.8347 ||
            point.latitudeDeg < 0.8293 || point.latitudeDeg > 55.8271
        {
            return GCJ02Point(
                longitudeDeg: point.longitudeDeg,
                latitudeDeg: point.latitudeDeg
            )
        }

        let longitudeOffset = point.longitudeDeg - 105
        let latitudeOffset = point.latitudeDeg - 35
        var latitudeDelta = transformLatitude(longitudeOffset, latitudeOffset)
        var longitudeDelta = transformLongitude(longitudeOffset, latitudeOffset)
        let radianLatitude = point.latitudeDeg / 180 * .pi
        var magic = sin(radianLatitude)
        magic = 1 - eccentricitySquared * magic * magic
        let squareRootMagic = sqrt(magic)
        latitudeDelta = latitudeDelta * 180 /
            ((earthAxisM * (1 - eccentricitySquared) /
                (magic * squareRootMagic)) * .pi)
        longitudeDelta = longitudeDelta * 180 /
            ((earthAxisM / squareRootMagic) * cos(radianLatitude) * .pi)
        return GCJ02Point(
            longitudeDeg: point.longitudeDeg + longitudeDelta,
            latitudeDeg: point.latitudeDeg + latitudeDelta
        )
    }

    private static func transformLatitude(_ longitude: Double, _ latitude: Double) -> Double {
        var result = -100 + 2 * longitude + 3 * latitude +
            0.2 * latitude * latitude + 0.1 * longitude * latitude +
            0.2 * sqrt(abs(longitude))
        result += (20 * sin(6 * longitude * .pi) +
            20 * sin(2 * longitude * .pi)) * 2 / 3
        result += (20 * sin(latitude * .pi) +
            40 * sin(latitude / 3 * .pi)) * 2 / 3
        result += (160 * sin(latitude / 12 * .pi) +
            320 * sin(latitude * .pi / 30)) * 2 / 3
        return result
    }

    private static func transformLongitude(_ longitude: Double, _ latitude: Double) -> Double {
        var result = 300 + longitude + 2 * latitude +
            0.1 * longitude * longitude + 0.1 * longitude * latitude +
            0.1 * sqrt(abs(longitude))
        result += (20 * sin(6 * longitude * .pi) +
            20 * sin(2 * longitude * .pi)) * 2 / 3
        result += (20 * sin(longitude * .pi) +
            40 * sin(longitude / 3 * .pi)) * 2 / 3
        result += (150 * sin(longitude / 12 * .pi) +
            300 * sin(longitude / 30 * .pi)) * 2 / 3
        return result
    }
}
