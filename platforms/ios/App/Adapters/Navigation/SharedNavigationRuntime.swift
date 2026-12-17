import Foundation
import MotoNavigationCore

/// Executes platform effects around the authoritative shared C++ NavApp/NavCore.
/// It contains no route matching, maneuver progression, reroute or traffic policy.
@MainActor
final class SharedNavigationRuntime {
    /// Below this speed a GNSS receiver's course is noise, so the display falls
    /// back to the phone compass; above it the compass must not override travel
    /// direction because the mount orientation is unrelated to where we ride.
    static let kCourseTrustedSpeedMPS: Double = 2.0

    var onSnapshot: ((MotoNavCoreSnapshot) -> Void)?
    var onFailure: ((String) -> Void)?
    /// Latest standalone GNSS fix, available even before NavCore has built a
    /// route view. Phone maps use it to always show the rider arrow.
    var onFix: ((WGS84Point) -> Void)?
    private(set) var latestFix: WGS84Point?

    private let bridge = MotoNavCoreBridge()
    private let locationSource: any NavigationLocationSource
    private let routeProvider: any NavigationRouteProviding
    private var networkTasks: [UInt32: Task<Void, Never>] = [:]
    private var tickTask: Task<Void, Never>?
    private var predictionTask: Task<Void, Never>?
    private var predictionBase: NavigationFix?
    private var predictionDistanceM: Double = 0
    private var lastPredictionAt: Date?
    private var lastAcceptedFixAt: Date?
    /// The demo source already emits 25 Hz fixes; dead reckoning is only for
    /// the roughly 1 Hz stream a real GNSS receiver provides.
    private var highFrequencySource = false
    /// Compass heading of the phone. Only trusted while the rider is stopped:
    /// on a handlebar mount the phone top points at the rider, so the compass is
    /// roughly 180° away from the direction of travel while moving.
    private var deviceHeadingDeg: Double?
    private var lastFixSpeedMPS: Double = 0
    private var activeRoute: ActiveRoute?
    private var destinationPOIID: String?

    /// The accepted route may change after a reroute. Offline downloads must
    /// follow this geometry instead of the original route-preview candidate.
    var activeRoutePolyline: [GCJ02Point] { activeRoute?.plan.polyline ?? [] }

    private struct ActiveRoute {
        let plan: RoutePlan
        let origin: WGS84Point
        let destination: WGS84Point
        let destinationPOIID: String?
    }

    init(
        locationSource: any NavigationLocationSource,
        routeProvider: any NavigationRouteProviding
    ) {
        self.locationSource = locationSource
        self.routeProvider = routeProvider
    }

    @discardableResult
    func start(destination: WGS84Point, destinationPOIID: String? = nil) -> Bool {
        stop()
        self.destinationPOIID = destinationPOIID
        latestFix = nil
        publish(bridge.reset())
        publish(bridge.setNetworkStateName("online"))
        publish(
            bridge.beginNavigation(
                toLongitude: destination.longitudeDeg,
                latitude: destination.latitudeDeg
            )
        )

        do {
            try locationSource.start(
                onFix: { [weak self] fix in self?.accept(fix) },
                onFailure: { [weak self] message in self?.onFailure?(message) }
            )
        } catch {
            onFailure?(error.localizedDescription)
            self.destinationPOIID = nil
            publish(bridge.cancelNavigation())
            return false
        }

        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.publish(self.bridge.tick(atMs: Self.nowMs()))
            }
        }
        return true
    }

    func stop() {
        locationSource.stop()
        tickTask?.cancel()
        tickTask = nil
        predictionTask?.cancel()
        predictionTask = nil
        predictionBase = nil
        lastPredictionAt = nil
        lastAcceptedFixAt = nil
        highFrequencySource = false
        networkTasks.values.forEach { $0.cancel() }
        networkTasks.removeAll()
        activeRoute = nil
        destinationPOIID = nil
        latestFix = nil
        lastFixSpeedMPS = 0
        publish(bridge.cancelNavigation())
    }

    /// Commits an ESP32 page selection through the same shared NavCore that
    /// produces subsequent BLE snapshots, so the phone cannot switch it back.
    @discardableResult
    func selectDisplayPage(rawValue: UInt8) -> Bool {
        let name: String
        switch rawValue {
        case 0: name = "navigation"
        case 1: name = "speed"
        case 2: name = "compass"
        case 3: name = "music"
        default: return false
        }
        publish(bridge.selectDisplayPageName(name))
        return bridge.snapshot.displayPageName == name
    }

    private func accept(_ fix: NavigationFix) {
        let interval = lastAcceptedFixAt.map {
            fix.timestamp.timeIntervalSince($0)
        } ?? .infinity
        if interval.isFinite {
            if interval < 0.25 {
                highFrequencySource = true
            } else if interval > 0.6 {
                highFrequencySource = false
            }
        }
        lastAcceptedFixAt = fix.timestamp
        lastFixSpeedMPS = max(0, fix.speedMps ?? 0)
        predictionBase = fix
        predictionDistanceM = 0
        lastPredictionAt = fix.timestamp
        latestFix = fix.coordinate
        onFix?(fix.coordinate)
        pushFix(fix)
        startPredictionIfNeeded()
    }

    private func pushFix(_ fix: NavigationFix) {
        // 行进方向优先用 GNSS course：圆屏显示的是「往哪走」，不是「手机朝向哪」。
        // 静止时 course 是随机噪声，才退回罗盘，让停车看地图也能跟着转头。
        let useCourse = lastFixSpeedMPS >= Self.kCourseTrustedSpeedMPS
        let headingDeg = useCourse
            ? (fix.courseDeg ?? deviceHeadingDeg ?? .nan)
            : (deviceHeadingDeg ?? fix.courseDeg ?? .nan)
        let commands = bridge.pushFixLongitude(
            fix.coordinate.longitudeDeg,
            latitude: fix.coordinate.latitudeDeg,
            accuracyM: fix.horizontalAccuracyM,
            speedMPS: fix.speedMps ?? 0,
            headingDeg: headingDeg,
            timestampMs: UInt64(max(0, fix.timestamp.timeIntervalSince1970 * 1_000))
        )
        publish(commands)
    }

    /// Real GNSS fixes arrive about once per second, which makes the route,
    /// road network and remaining metres jump several metres at a time. Fill
    /// the gaps with a short dead-reckoning step so the display renders at the
    /// same 5 Hz cadence as the demo. Every real fix resets the prediction.
    private func startPredictionIfNeeded() {
        guard predictionTask == nil else { return }
        predictionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }
                let state = self.bridge.snapshot.stateName
                guard state == "navigating" || state == "rerouting",
                      !self.highFrequencySource,
                      let base = self.predictionBase,
                      let speed = base.speedMps, speed >= 2, speed <= 60,
                      let course = base.courseDeg, course.isFinite
                else { continue }
                let now = Date()
                let age = now.timeIntervalSince(base.timestamp)
                guard age > 0.15, age <= 1.4 else { continue }
                let step = min(max(now.timeIntervalSince(
                    self.lastPredictionAt ?? base.timestamp), 0), 0.35)
                guard step > 0.02 else { continue }
                self.predictionDistanceM += speed * step
                self.lastPredictionAt = now
                let coordinate = Self.offset(base.coordinate,
                                             metres: self.predictionDistanceM,
                                             courseDeg: course)
                self.pushFix(NavigationFix(
                    coordinate: coordinate,
                    altitudeM: base.altitudeM,
                    horizontalAccuracyM: max(base.horizontalAccuracyM, 15),
                    speedMps: speed,
                    courseDeg: course,
                    timestamp: now
                ))
            }
            self?.predictionTask = nil
        }
    }

    private static func offset(_ point: WGS84Point, metres: Double,
                               courseDeg: Double) -> WGS84Point {
        let radians = courseDeg * .pi / 180
        let latitude = point.latitudeDeg + (metres * cos(radians)) / 111_195.0
        let longitudeScale = 111_195.0 * max(0.2, cos(point.latitudeDeg * .pi / 180))
        let longitude = point.longitudeDeg + (metres * sin(radians)) / longitudeScale
        return WGS84Point(longitudeDeg: longitude, latitudeDeg: latitude)
    }

    func setDeviceHeading(_ headingDeg: Double?) {
        self.deviceHeadingDeg = headingDeg
        guard let headingDeg, headingDeg.isFinite else { return }
        let state = bridge.snapshot.stateName
        guard state == "navigating" || state == "rerouting" else { return }
        // NavCore 里这条通道会直接盖掉定位帧算出的朝向。骑行中每帧已经用 GNSS
        // course 钉死了行进方向，罗盘再插进来会让圆屏来回甩，所以只在停车时接管。
        guard lastFixSpeedMPS < Self.kCourseTrustedSpeedMPS else { return }
        publish(bridge.setDeviceHeadingDeg(headingDeg))
    }

    private func publish(_ commands: [MotoNavCoreCommand]) {
        onSnapshot?(bridge.snapshot)
        execute(commands)
    }

    private func execute(_ commands: [MotoNavCoreCommand]) {
        for command in commands {
            guard networkTasks[command.requestID] == nil else { continue }
            switch command.typeName {
            case "request_route":
                let request = RouteRequest(
                    requestID: command.requestID,
                    origin: WGS84Point(
                        longitudeDeg: command.originLongitudeDeg,
                        latitudeDeg: command.originLatitudeDeg
                    ),
                    destination: WGS84Point(
                        longitudeDeg: command.destinationLongitudeDeg,
                        latitudeDeg: command.destinationLatitudeDeg
                    ),
                    isReroute: command.reroute,
                    previousRouteID: bridge.snapshot.routeID.isEmpty
                        ? nil
                        : bridge.snapshot.routeID,
                    destinationPOIID: destinationPOIID
                )
                runRouteRequest(request)

            case "request_traffic":
                // A traffic segment offset is measured from the beginning of
                // the complete route. Refresh with that route's original
                // endpoints, never with the rider's current position.
                guard let activeRoute,
                      activeRoute.plan.routeID == command.routeID
                else {
                    publish(
                        bridge.rejectTrafficRequestID(
                            command.requestID,
                            receivedAtMs: Self.nowMs()
                        )
                    )
                    continue
                }
                let request = RouteRequest(
                    requestID: command.requestID,
                    origin: activeRoute.origin,
                    destination: activeRoute.destination,
                    previousRouteID: activeRoute.plan.routeID,
                    destinationPOIID: activeRoute.destinationPOIID
                )
                runTrafficRequest(request, baseline: activeRoute)

            default:
                continue
            }
        }
    }

    private func runRouteRequest(_ request: RouteRequest) {
        networkTasks[request.requestID] = Task { @MainActor [weak self, routeProvider] in
            defer {
                // Swift 5.7 loses actor isolation inside `defer`.
                Task { @MainActor [weak self] in
                    self?.networkTasks[request.requestID] = nil
                }
            }
            do {
                let envelope = try await routeProvider.route(for: request)
                guard !Task.isCancelled, envelope.requestID == request.requestID else { return }
                guard let self else { return }
                let previousGeneration = self.bridge.snapshot.routeGeneration
                let commands = self.bridge.acceptRoute(
                    Self.bridgeRoute(envelope.route),
                    requestID: request.requestID,
                    receivedAtMs: Self.nowMs()
                )
                if self.bridge.snapshot.routeGeneration != previousGeneration,
                   self.bridge.snapshot.routeID == envelope.route.routeID
                {
                    self.activeRoute = ActiveRoute(
                        plan: envelope.route,
                        origin: request.origin,
                        destination: request.destination,
                        destinationPOIID: request.destinationPOIID
                    )
                }
                self.publish(commands)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.publish(
                    self?.bridge.rejectRouteRequestID(
                        request.requestID,
                        retryable: true,
                        receivedAtMs: Self.nowMs()
                    ) ?? []
                )
                self?.onFailure?(error.localizedDescription)
            }
        }
    }

    private func runTrafficRequest(_ request: RouteRequest, baseline: ActiveRoute) {
        networkTasks[request.requestID] = Task { @MainActor [weak self, routeProvider] in
            defer {
                // Swift 5.7 loses actor isolation inside `defer`.
                Task { @MainActor [weak self] in
                    self?.networkTasks[request.requestID] = nil
                }
            }
            do {
                let envelope = try await routeProvider.route(for: request)
                guard !Task.isCancelled,
                      envelope.requestID == request.requestID,
                      let self
                else { return }

                // AMap can choose a different route during a refresh. Its
                // traffic offsets are unsafe for the currently displayed route
                // unless the complete GCJ-02 polyline still matches exactly.
                guard self.activeRoute?.plan.routeID == baseline.plan.routeID,
                      TrafficRefreshPolicy.sharesCompleteRouteBaseline(
                          current: baseline.plan,
                          refreshed: envelope.route
                      )
                else {
                    self.publish(
                        self.bridge.rejectTrafficRequestID(
                            request.requestID,
                            receivedAtMs: Self.nowMs()
                        )
                    )
                    return
                }

                let snapshot = self.bridge.snapshot
                let remainingDurationS = TrafficRefreshPolicy.remainingDurationSeconds(
                    refreshedCompleteDurationS: envelope.route.totalDurationS,
                    remainingDistanceM: snapshot.remainingDistanceM,
                    completeDistanceM: snapshot.totalDistanceM
                )
                self.publish(
                    self.bridge.acceptTraffic(
                        forRouteID: baseline.plan.routeID,
                        segments: Self.bridgeTraffic(envelope.route.traffic),
                        remainingDurationS: remainingDurationS,
                        requestID: request.requestID,
                        observedAtMs: Self.nowMs()
                    )
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.publish(
                    self?.bridge.rejectTrafficRequestID(
                        request.requestID,
                        receivedAtMs: Self.nowMs()
                    ) ?? []
                )
            }
        }
    }

    private static func bridgeRoute(_ route: RoutePlan) -> MotoNavRouteValue {
        let value = MotoNavRouteValue()
        value.routeID = route.routeID
        value.totalDistanceM = route.totalDistanceM
        value.totalDurationS = UInt32(clamping: route.totalDurationS)
        value.speedLimitKPH = route.speedLimitKPH ?? 0
        value.generatedAtMs = route.generatedAtMs
        value.polyline = route.polyline.map { point in
            let result = MotoNavPointValue()
            result.longitudeDeg = point.longitudeDeg
            result.latitudeDeg = point.latitudeDeg
            return result
        }
        value.maneuvers = route.maneuvers.map { maneuver in
            let result = MotoNavManeuverValue()
            result.identifier = maneuver.id
            result.typeName = maneuver.type.rawValue
            result.routeOffsetM = maneuver.routeOffsetM
            result.roadName = maneuver.roadName
            result.instructionText = maneuver.instruction
            result.roundaboutExit = UInt8(clamping: maneuver.roundaboutExit)
            return result
        }
        value.traffic = bridgeTraffic(route.traffic)
        return value
    }

    private static func bridgeTraffic(_ traffic: [TrafficSegment]) -> [MotoNavTrafficValue] {
        traffic.map { segment in
            let result = MotoNavTrafficValue()
            result.startOffsetM = segment.startOffsetM
            result.endOffsetM = segment.endOffsetM
            result.levelName = segment.level.rawValue
            return result
        }
    }

    private static func nowMs() -> UInt64 {
        UInt64(Date().timeIntervalSince1970 * 1_000)
    }
}
