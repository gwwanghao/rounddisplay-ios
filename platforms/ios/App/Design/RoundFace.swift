import MotoNavigationCore
import SwiftUI

/// What the handlebar display is showing, reduced to the values the phone can
/// mirror faithfully. Used as the 3D model's screen texture and as the flat
/// mirror during a ride. Geometry is authored directly on the 466 px round
/// canvas of the 3.0「经典」design sheet (centre 233,233, heading-up), with the
/// rider anchored at design (233, 308).
struct RoundFace: Equatable {
    enum Lifecycle: Equatable {
        case phoneOffline, connecting, connected, ready, planning

        var title: String {
            switch self {
            case .phoneOffline: return "Waiting for phone"
            case .connecting: return "Connecting"
            case .connected: return "Connected"
            case .ready: return "Ready to ride"
            case .planning: return "Building route"
            }
        }

        var subtitle: String {
            switch self {
            case .phoneOffline: return "请打开手机应用"
            case .connecting: return "正在建立连接"
            case .connected: return "连接成功"
            case .ready: return "请在手机选择目的地"
            case .planning: return "正在规划路线"
            }
        }
    }

    enum RideStatus: Equatable { case navigating, rerouting, offline, arrived }

    enum RideSignal: Equatable {
        case none, red, green, yellow
    }

    struct Ride: Equatable {
        var status: RideStatus
        var maneuverSymbol: String?
        var distanceValue: String
        var distanceUnit: String
        /// 0…1000, quantised so texture updates stay rare.
        var progressPermille: Int
        /// Route window in canvas pixels.
        var route: [CGPoint]
        var traffic: String
        var speedLimitKPH: Int = 0
        /// Current speed in km/h, from the phone's location updates.
        var speedKPH: Int = 0
        /// Remaining ride time in seconds, shown as hours:minutes.
        var remainingDurationS: Int = 0
        /// Remaining ride distance in metres, from the shared core.
        var remainingDistanceM: Double = 0
        /// Whole-route length in metres, shown by the trip capsule.
        var totalDistanceM: Double = 0
        /// Current road name for the bottom label.
        var roadName: String = ""
        /// LaneTurn raw values (1 left, 3 straight, 5 right).
        var lanes: [Int] = []
        var recommendedLane: Int = -1
        /// Per-lane "drivable" flags mirroring the design's lit lane cells.
        /// Empty falls back to highlighting `recommendedLane`.
        var laneLit: [Bool] = []
        var signal: RideSignal = .none
        var signalCountdown: Int = 0
        /// Average-speed enforcement zone (in_zone). The zone card only shows
        /// while this is true.
        var zoneActive: Bool = false
        var zoneAverageKPH: Int = 0
        var zoneLimitKPH: Int = 0
        /// zone_progress, 0…1000.
        var zoneProgressPermille: Int = 0
        /// Fused map/IMU heading, used by the compass beside the traffic light.
        var headingDeg: Double = 0
        /// Real OSM geometry projected into canvas coordinates, so the map
        /// underlay can show the actual street network.
        var mapRoads: [RoundFaceMapRoad] = []
        var mapBuildings: [RoundFaceMapBuilding] = []
        /// Demo mirror only: 0…3 selects the four finalized design screens
        /// (S1 巡航直行 / S2 右转提示 / S3 红灯读秒 / S4 超速告警). -1 = live data.
        var demoState: Int = -1
    }

    enum Content: Equatable {
        case lifecycle(Lifecycle)
        case ride(Ride)
    }

    var content: Content

    static let canvas: CGFloat = 466
    /// Rider anchor: the current-position dart rides the route start at
    /// design (233, 308) on the classic sheet.
    static let vehicle = CGPoint(x: 233, y: 308)
    static let pixelsPerMeter: Double = 0.44 * 466 / 360
}

struct RoundFaceMapRoad: Equatable {
    let kind: String
    let name: String
    let points: [CGPoint]
}

struct RoundFaceMapBuilding: Equatable {
    let points: [CGPoint]
}

// MARK: - Deriving the face from app state

extension RoundFace {
    @MainActor
    static func current(for model: AppModel, overview: Bool = false) -> RoundFace {
        if model.isNavigationActive {
            let snapshot = model.navigation
            switch snapshot.stateName {
            case "navigating", "rerouting", "arrived":
                let riderOrigin = Self.riderOrigin(snapshot)
                var ride = ride(
                    from: snapshot,
                    fallbackRoadName: riderOrigin.flatMap {
                        model.surroundingMap.nearestRoadName(around: $0)
                    },
                    overview: overview
                )
                if model.isDemoActive {
                    applyDemoGuidance(to: &ride, snapshot: snapshot)
                }
                let scene = model.surroundingMap.currentScene
                if let scene {
                    ride.mapRoads = projectedRoads(scene, snapshot: snapshot,
                                                   overview: overview)
                    ride.mapBuildings = projectedBuildings(scene, snapshot: snapshot,
                                                           overview: overview)
                }
                return RoundFace(content: .ride(ride))
            default:
                return RoundFace(content: .lifecycle(.planning))
            }
        }
        switch model.device.connection {
        case .connected:
            return RoundFace(content: .lifecycle(model.deviceReady ? .ready : .connected))
        case .connecting:
            return RoundFace(content: .lifecycle(.connecting))
        case .idle, .scanning, .failed, .bluetoothUnavailable:
            return RoundFace(content: .lifecycle(.phoneOffline))
        }
    }

    private static func ride(from snapshot: MotoNavCoreSnapshot,
                             fallbackRoadName: String? = nil,
                             overview: Bool = false) -> Ride {
        let status: RideStatus
        switch snapshot.stateName {
        case "rerouting": status = .rerouting
        case "arrived": status = .arrived
        default: status = snapshot.networkName == "offline" ? .offline : .navigating
        }

        var symbol: String?
        var value = ""
        var unit = ""
        if status == .arrived {
            symbol = "flag.checkered"
        } else if snapshot.hasNextManeuver {
            symbol = maneuverSymbol(snapshot.maneuverTypeName)
            let meters = max(0, snapshot.distanceToManeuverM)
            if meters >= 1_000 {
                value = String(format: "%.1f", meters / 1_000)
                unit = "km"
            } else {
                value = "\(Int((meters / 5).rounded()) * 5)"
                unit = "m"
            }
        }

        let progress = snapshot.totalDistanceM > 0
            ? min(1, max(0, snapshot.routeProgressM / snapshot.totalDistanceM))
            : 0

        return Ride(
            status: status,
            maneuverSymbol: symbol,
            distanceValue: value,
            distanceUnit: unit,
            progressPermille: Int((progress * 1_000).rounded()),
            route: projectedRoute(snapshot, overview: overview),
            traffic: snapshot.trafficName,
            speedLimitKPH: Int(snapshot.speedLimitKPH),
            speedKPH: Int((snapshot.speedMPS * 3.6).rounded()),
            remainingDurationS: Int(snapshot.remainingDurationS),
            remainingDistanceM: max(0, snapshot.remainingDistanceM),
            totalDistanceM: max(0, snapshot.totalDistanceM),
            roadName: snapshot.roadName.isEmpty
                ? (fallbackRoadName ?? "")
                : snapshot.roadName,
            headingDeg: snapshot.headingDeg.isFinite ? snapshot.headingDeg : 0
        )
    }

    /// The rider's current GCJ-02 fix carried by the route view. Projecting the
    /// cached road network around this live origin keeps the round map moving
    /// every navigation tick instead of stepping once per map-scene refresh.
    private static func riderOrigin(_ snapshot: MotoNavCoreSnapshot) -> OfflineMapPointE6? {
        guard snapshot.hasRouteView else { return nil }
        let latitude = snapshot.routeViewOriginLatitudeDeg
        let longitude = snapshot.routeViewOriginLongitudeDeg
        guard latitude.isFinite, longitude.isFinite,
              (-85.0 ... 85.0).contains(latitude), (-180.0 ... 180.0).contains(longitude),
              abs(latitude) > 0.000_1, abs(longitude) > 0.000_1
        else { return nil }
        return OfflineMapPointE6(latitudeE6: Int32((latitude * 1_000_000).rounded()),
                                 longitudeE6: Int32((longitude * 1_000_000).rounded()))
    }

    /// Demo mirror: cycles the four finalized design screens of the classic
    /// sheet (S1 巡航直行 → S2 右转提示 → S3 红灯读秒 → S4 超速告警), 8 s each,
    /// so the in-app face matches `previews/s1.png … s4.png` one to one. The
    /// simulated ride / BLE demo data flow below this layer is untouched.
    private static func applyDemoGuidance(
        to ride: inout Ride,
        snapshot: MotoNavCoreSnapshot
    ) {
        guard ride.status == .navigating || ride.status == .rerouting else { return }
        let now = snapshot.nowMs
        let state = Int(now / 8_000) % 4
        ride.demoState = state
        // Lane strip is identical on all four design screens: five lanes
        // (left / 3× straight / right) with the middle three lit.
        ride.lanes = [1, 3, 3, 3, 5]
        ride.laneLit = [false, true, true, true, false]
        ride.zoneActive = true
        switch state {
        case 0: // S1 巡航直行 · 800 m · 45/60 · arc 234°
            ride.maneuverSymbol = "arrow.up"
            ride.distanceValue = "800"
            ride.distanceUnit = "m"
            ride.speedKPH = 45
            ride.speedLimitKPH = 60
            ride.signal = .none
            ride.signalCountdown = 0
            ride.zoneAverageKPH = 58
            ride.zoneLimitKPH = 60
            ride.zoneProgressPermille = 620
            ride.progressPermille = 975
        case 1: // S2 右转提示 · 300 m · 45/60 · arc 236°
            ride.maneuverSymbol = "arrow.turn.up.right"
            ride.distanceValue = "300"
            ride.distanceUnit = "m"
            ride.speedKPH = 45
            ride.speedLimitKPH = 60
            ride.signal = .none
            ride.signalCountdown = 0
            ride.zoneAverageKPH = 58
            ride.zoneLimitKPH = 60
            ride.zoneProgressPermille = 620
            ride.progressPermille = 983
        case 2: // S3 红灯读秒 · 526 m · 30/40 · disc counts 23 s down · arc 229°
            ride.maneuverSymbol = "arrow.up"
            ride.distanceValue = "526"
            ride.distanceUnit = "m"
            ride.speedKPH = 30
            ride.speedLimitKPH = 40
            ride.signal = .red
            ride.signalCountdown = max(1, 23 - Int((now % 8_000) / 1_000))
            ride.zoneAverageKPH = 58
            ride.zoneLimitKPH = 60
            ride.zoneProgressPermille = 620
            ride.progressPermille = 954
        default: // S4 超速告警 · 300 m · 68/60 red face · zone 62/60 all red · arc 240°
            ride.maneuverSymbol = "arrow.turn.up.right"
            ride.distanceValue = "300"
            ride.distanceUnit = "m"
            ride.speedKPH = 68
            ride.speedLimitKPH = 60
            ride.signal = .none
            ride.signalCountdown = 0
            ride.zoneAverageKPH = 62
            ride.zoneLimitKPH = 60
            ride.zoneProgressPermille = 800
            ride.progressPermille = 1_000
        }
    }

    private static func projectedRoute(_ snapshot: MotoNavCoreSnapshot,
                                       overview: Bool) -> [CGPoint] {
        guard snapshot.hasRouteView, snapshot.routeViewPoints.count >= 2 else { return [] }
        let originLatitude = snapshot.routeViewOriginLatitudeDeg
        let originLongitude = snapshot.routeViewOriginLongitudeDeg
        let metersPerDegree = Double.pi / 180 * 6_378_137.0
        let ppm = pixelsPerMeter * (overview ? 0.55 : 1)
        let longitudeScale = cos(originLatitude * .pi / 180) * metersPerDegree * ppm
        let latitudeScale = metersPerDegree * ppm
        let heading = (snapshot.headingDeg.isFinite ? snapshot.headingDeg : 0) * .pi / 180
        let sinHeading = sin(heading)
        let cosHeading = cos(heading)
        return snapshot.routeViewPoints.map { point in
            let east = (point.longitudeDeg - originLongitude) * longitudeScale
            let north = (point.latitudeDeg - originLatitude) * latitudeScale
            let right = east * cosHeading - north * sinHeading
            let forward = east * sinHeading + north * cosHeading
            // Whole pixels keep the face Equatable-stable between tiny GPS updates.
            return CGPoint(
                x: (vehicle.x + right).rounded(),
                y: (vehicle.y - forward).rounded()
            )
        }
    }

    private static func projectedRoads(
        _ scene: OfflineMapSceneWindow,
        snapshot: MotoNavCoreSnapshot,
        overview: Bool
    ) -> [RoundFaceMapRoad] {
        let project = sceneProjector(scene, snapshot: snapshot, overview: overview)
        return scene.roads.map { road in
            RoundFaceMapRoad(kind: road.roadClass,
                             name: road.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                             points: road.points.map(project))
        }
    }

    private static func projectedBuildings(
        _ scene: OfflineMapSceneWindow,
        snapshot: MotoNavCoreSnapshot,
        overview: Bool
    ) -> [RoundFaceMapBuilding] {
        let project = sceneProjector(scene, snapshot: snapshot, overview: overview)
        return scene.buildings.map { building in
            RoundFaceMapBuilding(points: building.points.map(project))
        }
    }

    private static func sceneProjector(
        _ scene: OfflineMapSceneWindow,
        snapshot: MotoNavCoreSnapshot,
        overview: Bool
    ) -> (OfflineMapPointE6) -> CGPoint {
        // The scene window is only refreshed when the rider has moved far
        // enough to need new coverage. Re-anchor it on the live fix so the
        // street network scrolls with each 5 Hz navigation snapshot.
        let anchor = riderOrigin(snapshot) ?? scene.origin
        let originLatitude = Double(anchor.latitudeE6) / 1_000_000
        let originLongitude = Double(anchor.longitudeE6) / 1_000_000
        let metersPerDegree = Double.pi / 180 * 6_378_137.0
        let ppm = pixelsPerMeter * (overview ? 0.55 : 1)
        let longitudeScale = cos(originLatitude * .pi / 180) * metersPerDegree * ppm
        let latitudeScale = metersPerDegree * ppm
        let heading = (snapshot.headingDeg.isFinite ? snapshot.headingDeg : 0) * .pi / 180
        let sinHeading = sin(heading)
        let cosHeading = cos(heading)
        return { point in
            let east = (Double(point.longitudeE6) / 1_000_000 - originLongitude) * longitudeScale
            let north = (Double(point.latitudeE6) / 1_000_000 - originLatitude) * latitudeScale
            let right = east * cosHeading - north * sinHeading
            let forward = east * sinHeading + north * cosHeading
            return CGPoint(
                x: (vehicle.x + right).rounded(),
                y: (vehicle.y - forward).rounded()
            )
        }
    }

    static func maneuverSymbol(_ typeName: String) -> String {
        switch ManeuverType(rawValue: typeName) ?? .unknown {
        case .slightLeft: return "arrow.up.left"
        case .left: return "arrow.turn.up.left"
        case .sharpLeft: return "arrow.turn.down.left"
        case .uTurnLeft: return "arrow.uturn.down"
        case .slightRight: return "arrow.up.right"
        case .right: return "arrow.turn.up.right"
        case .sharpRight: return "arrow.turn.down.right"
        case .uTurnRight: return "arrow.uturn.down"
        case .roundabout: return "arrow.triangle.turn.up.right.circle"
        case .exit: return "arrow.up.right"
        case .arrive: return "flag.checkered"
        case .continue, .unknown: return "arrow.up"
        }
    }
}

// MARK: - Drawing

/// The display drawn on a fixed 466 × 466 canvas, then scaled to fit.
struct RoundFaceView: View {
    let face: RoundFace
    /// When true the caller draws a real map behind this view; the canvas keeps
    /// only guidance overlays (arrow, distance, lanes, signals, speed).
    var realMap: Bool = false

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            RoundFaceCanvas(face: face, realMap: realMap)
                .scaleEffect(side / RoundFace.canvas, anchor: .center)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(Circle())
        .environment(\.colorScheme, .dark)
    }
}

// MARK: Classic palette (design sheet §2, single theme)

/// The one and only round-face theme:「经典」dark map-first minimal.
/// Hex values mirror the design sheet colour table exactly.
enum ClassicTheme {
    /// Radial background gradient stops (cx 50% cy 42% r 66%).
    static let bg0 = Color(red: 0x14 / 255, green: 0x17 / 255, blue: 0x1B / 255)
    static let bg1 = Color(red: 0x05 / 255, green: 0x07 / 255, blue: 0x0A / 255)
    /// Map street blocks.
    static let block = Color(red: 0x10 / 255, green: 0x13 / 255, blue: 0x17 / 255)
    /// Map POI highlight blocks.
    static let blockEdge = Color(red: 0x17 / 255, green: 0x1B / 255, blue: 0x20 / 255)
    /// Minor / major road strokes.
    static let road = Color(red: 0x27 / 255, green: 0x2B / 255, blue: 0x31 / 255)
    static let roadMajor = Color(red: 0x31 / 255, green: 0x36 / 255, blue: 0x3D / 255)
    /// Route, maneuver glyphs and primary text (white).
    static let route = Color(red: 0xF5 / 255, green: 0xF7 / 255, blue: 0xFA / 255)
    /// Travelled grey tail behind the position dart.
    static let routeTail = Color(red: 0x6B / 255, green: 0x71 / 255, blue: 0x78 / 255)
    /// Current-position dart fill / dark outline.
    static let arrow = Color(red: 0xC9 / 255, green: 0xCE / 255, blue: 0xD4 / 255)
    static let arrowEdge = Color(red: 0x05 / 255, green: 0x07 / 255, blue: 0x0A / 255)
    static let text = route
    /// Secondary text (unit "m").
    static let dim = Color(red: 0x8A / 255, green: 0x91 / 255, blue: 0x99 / 255)
    /// Dark red: signal disc red ring, overspeed speed face, zone bar.
    static let red = Color(red: 0xB3 / 255, green: 0x27 / 255, blue: 0x1F / 255)
    /// Signal disc yellow / green state rings.
    static let signalYellow = Color(red: 0xC7 / 255, green: 0x9A / 255, blue: 0x2A / 255)
    static let signalGreen = Color(red: 0x2F / 255, green: 0x8F / 255, blue: 0x57 / 255)
    /// Speed-limit ring.
    static let limitRing = Color(red: 0xA6 / 255, green: 0x2B / 255, blue: 0x22 / 255)
    static let limitBg = Color(red: 0xF4 / 255, green: 0xF6 / 255, blue: 0xF8 / 255)
    static let limitText = Color(red: 0x1A / 255, green: 0x1D / 255, blue: 0x21 / 255)
    /// Rim hairline ring.
    static let ring = Color.white.opacity(0.06)
    /// Unavailable lane glyph.
    static let laneOff = Color(red: 0x3A / 255, green: 0x40 / 255, blue: 0x46 / 255)
    /// Translucent white plate alphas.
    static let white08 = Color.white.opacity(0.08)
    static let white10 = Color.white.opacity(0.10)
    static let white12 = Color.white.opacity(0.12)
    static let white14 = Color.white.opacity(0.14)
    static let white16 = Color.white.opacity(0.16)
}

struct RoundFaceCanvas: View {
    let face: RoundFace
    var realMap: Bool = false

    static let black = Color(red: 0x05 / 255, green: 0x06 / 255, blue: 0x07 / 255)
    static let white = Color(red: 0xF3 / 255, green: 0xF4 / 255, blue: 0xEF / 255)
    static let soft = Color(red: 0xAE / 255, green: 0xB2 / 255, blue: 0xB0 / 255)
    static let green = Color(red: 0x69 / 255, green: 0xD4 / 255, blue: 0x94 / 255)

    var body: some View {
        ZStack {
            if !realMap {
                backgroundGradient
            }
            switch face.content {
            case let .lifecycle(lifecycle):
                lifecycleLayer(lifecycle)
            case let .ride(ride):
                if !realMap {
                    // Content clip circle r 231.5 (design sheet §3).
                    mapUnderlay(ride)
                        .frame(width: 463, height: 463)
                        .clipShape(Circle())
                }
                rideWidgets(ride)
            }
            // Outer 1 px rim ring, r 231.5.
            Circle()
                .stroke(ClassicTheme.ring, lineWidth: 1)
                .frame(width: 463, height: 463)
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
        .clipShape(Circle())
    }

    /// Background radial gradient #14171B → #05070A, cx 50% cy 42% r 66%.
    private var backgroundGradient: some View {
        RadialGradient(
            colors: [ClassicTheme.bg0, ClassicTheme.bg1],
            center: UnitPoint(x: 0.5, y: 0.42),
            startRadius: 0,
            endRadius: 0.66 * RoundFace.canvas
        )
    }

    // MARK: Lifecycle (no route yet)

    private func lifecycleLayer(_ lifecycle: RoundFace.Lifecycle) -> some View {
        // Match the physical 466 px face. The phone has no board-battery telemetry.
        ZStack {
            Text("roundDisplay")
                .font(.system(size: 15, weight: .regular))
                .tracking(0.3)
                .foregroundStyle(ClassicTheme.dim)
                .position(x: 233, y: 65)
            lifecycleSymbol(lifecycle)
                .frame(width: 194, height: 194)
                .position(x: 233, y: 194)
            Text(lifecycle.title)
                .font(.system(size: 28, weight: .regular))
                .tracking(0.6)
                .foregroundStyle(lifecycle == .connected ? ClassicTheme.route : ClassicTheme.text)
                .position(x: 233, y: 296)
            Text(lifecycle.subtitle)
                .font(.system(size: 16))
                .foregroundStyle(lifecycle == .connected ? ClassicTheme.route : ClassicTheme.dim)
                .position(x: 233, y: 339)
        }
    }

    private func lifecycleSymbol(_ lifecycle: RoundFace.Lifecycle) -> some View {
        Canvas { context, size in
            // The shared LVGL renderer measures its symbol in a 150-unit square.
            context.scaleBy(x: size.width / 150, y: size.height / 150)
            let graphite = Color(red: 0x30 / 255, green: 0x35 / 255, blue: 0x39 / 255)
            func disc(_ x: CGFloat, _ y: CGFloat, _ diameter: CGFloat, _ color: Color) {
                let rect = CGRect(x: x - diameter / 2, y: y - diameter / 2,
                                  width: diameter, height: diameter)
                context.fill(Path(ellipseIn: rect), with: .color(color))
            }
            func line(_ points: [CGPoint], _ color: Color, width: CGFloat) {
                var path = Path()
                path.addLines(points)
                context.stroke(path, with: .color(color),
                               style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            switch lifecycle {
            case .phoneOffline, .connecting:
                disc(31, 74, 54, Self.soft)
                disc(31, 74, 50, graphite)
                disc(31, 74, 43, Self.black)
                line([CGPoint(x: 23, y: 82), CGPoint(x: 31, y: 62),
                      CGPoint(x: 39, y: 82), CGPoint(x: 31, y: 78), CGPoint(x: 23, y: 82)],
                     Self.white, width: 2)
                let phone = CGRect(x: 103, y: 41, width: 34, height: 65)
                context.stroke(Path(roundedRect: phone, cornerRadius: 6),
                               with: .color(Self.white), lineWidth: 2)
                line([CGPoint(x: 117, y: 46), CGPoint(x: 123, y: 46)], Self.soft, width: 2)
                line([CGPoint(x: 115, y: 101), CGPoint(x: 125, y: 101)], Self.soft, width: 2)
                let ice = Color(red: 0xB8 / 255, green: 0xED / 255, blue: 0xF5 / 255)
                for i in 0..<3 {
                    let opacity = lifecycle == .connecting ? 0.4 + 0.26 * Double(i) : 0.78
                    disc(CGFloat(68 + 11 * i), 74, 3, ice.opacity(opacity))
                }
            case .connected:
                let halo = CGRect(x: 6.5, y: 4.5, width: 137, height: 137)
                context.stroke(Path(ellipseIn: halo), with: .color(Self.green.opacity(0.5)), lineWidth: 3)
                disc(75, 73, 92, Self.green)
                line([CGPoint(x: 53, y: 74), CGPoint(x: 69, y: 89), CGPoint(x: 99, y: 55)],
                     Self.black, width: 9)
            case .ready, .planning:
                let route = [CGPoint(x: 34, y: 113), CGPoint(x: 50, y: 91),
                             CGPoint(x: 80, y: 98), CGPoint(x: 111, y: 48)]
                line(route, graphite, width: 12)
                line(route, Self.white, width: 5)
                if lifecycle == .ready {
                    disc(34, 113, 25, Self.white.opacity(0.74))
                }
                disc(34, 113, 16, Self.white)
                let end = CGRect(x: 100.5, y: 37.5, width: 21, height: 21)
                context.stroke(Path(ellipseIn: end), with: .color(Self.white), lineWidth: 5)
                disc(111, 48, 7, Self.white)
            }
        }
    }

    // MARK: Map underlay

    /// Static decorative street grid (design sheet §3 / gen.js `mapBg`, seed 1:
    /// rotate -7°, skew 26 / -14, majors v[1,4] h[2]) used by the demo mirror
    /// and whenever no projected OSM scene is available.
    private var staticMap: some View {
        Canvas { context, _ in
            var ctx = context
            ctx.translateBy(x: 233, y: 233)
            ctx.rotate(by: .degrees(-7))
            ctx.translateBy(x: -233, y: -233)
            let v: [CGFloat] = [70, 140, 210, 280, 350, 420]
            let h: [CGFloat] = [64, 134, 204, 274, 344, 414]
            for i in 0 ..< v.count - 1 {
                for j in 0 ..< h.count - 1 {
                    let rect = CGRect(x: v[i] + 5, y: h[j] + 5,
                                      width: v[i + 1] - v[i] - 10,
                                      height: h[j + 1] - h[j] - 10)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 4),
                             with: .color(ClassicTheme.block))
                }
            }
            let vMajor: [Int] = [1, 4]
            let hMajor: [Int] = [2]
            for i in v.indices {
                var path = Path()
                path.move(to: CGPoint(x: v[i], y: -40))
                path.addLine(to: CGPoint(x: v[i] + 26, y: 506))
                let major = vMajor.contains(i)
                ctx.stroke(path, with: .color(major ? ClassicTheme.roadMajor : ClassicTheme.road),
                           style: StrokeStyle(lineWidth: major ? 9 : 4))
            }
            for j in h.indices {
                var path = Path()
                path.move(to: CGPoint(x: -40, y: h[j]))
                path.addLine(to: CGPoint(x: 506, y: h[j] - 14))
                let major = hMajor.contains(j)
                ctx.stroke(path, with: .color(major ? ClassicTheme.roadMajor : ClassicTheme.road),
                           style: StrokeStyle(lineWidth: major ? 9 : 4))
            }
            let pois: [CGRect] = [
                CGRect(x: 86, y: 80, width: 40, height: 40),
                CGRect(x: 226, y: 150, width: 40, height: 40),
                CGRect(x: 296, y: 290, width: 40, height: 40),
                CGRect(x: 156, y: 360, width: 40, height: 40),
            ]
            for poi in pois {
                ctx.fill(Path(roundedRect: poi, cornerRadius: 3),
                         with: .color(ClassicTheme.blockEdge))
            }
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    @ViewBuilder
    private func mapUnderlay(_ ride: RoundFace.Ride) -> some View {
        if ride.demoState >= 0 || ride.mapRoads.isEmpty {
            staticMap
        } else {
            liveMap(ride)
        }
    }

    /// Real projected OSM geometry recoloured into the classic palette.
    private func liveMap(_ ride: RoundFace.Ride) -> some View {
        ZStack {
            if !ride.mapBuildings.isEmpty {
                Path { path in
                    for building in ride.mapBuildings where building.points.count >= 3 {
                        guard let first = building.points.first else { continue }
                        path.move(to: first)
                        for point in building.points.dropFirst() {
                            path.addLine(to: point)
                        }
                        path.closeSubpath()
                    }
                }
                .fill(ClassicTheme.block)
                .frame(width: RoundFace.canvas, height: RoundFace.canvas)
            }
            ForEach(Array(ride.mapRoads.enumerated()), id: \.offset) { _, road in
                Path { path in
                    guard let first = road.points.first else { return }
                    path.move(to: first)
                    for point in road.points.dropFirst() {
                        path.addLine(to: point)
                    }
                }
                .stroke(
                    isMajorRoad(road.kind) ? ClassicTheme.roadMajor : ClassicTheme.road,
                    style: StrokeStyle(
                        lineWidth: isMajorRoad(road.kind) ? 9 : 4,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
            }
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    private func isMajorRoad(_ kind: String) -> Bool {
        switch kind {
        case "motorway", "motorway_link", "trunk", "trunk_link",
             "primary", "primary_link":
            return true
        default:
            return false
        }
    }

    // MARK: Ride widgets (centres per design sheet §4, 466 grid)

    private func rideWidgets(_ ride: RoundFace.Ride) -> some View {
        ZStack {
            routeLayer(ride)
            if !ride.lanes.isEmpty {
                laneStrip(ride)
            }
            distanceRow(ride)
            progressArc(ride)
            if ride.signal != .none {
                signalDisc(ride)
            }
            if ride.status == .navigating || ride.status == .rerouting {
                speedDisc(ride)
            }
            cameraIcon
            if ride.speedLimitKPH > 0 {
                limitDisc(ride)
            }
            if ride.zoneActive {
                zoneCard(ride)
            }
            if ride.status == .arrived {
                Text("已到达目的地")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(ClassicTheme.text)
                    .fixedSize()
                    .position(x: 233, y: 150)
            }
            if ride.status == .rerouting || ride.status == .offline {
                Text(ride.status == .rerouting ? "重新规划中" : "信号弱 · 离线")
                    .font(.system(size: 17, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(ClassicTheme.text)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(ClassicTheme.white08))
                    .position(x: 233, y: 330)
            }
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    private func isSpeeding(_ ride: RoundFace.Ride) -> Bool {
        ride.speedLimitKPH > 0 && ride.speedKPH > ride.speedLimitKPH
    }

    // MARK: Route, travelled tail and position dart

    /// Demo states reuse the finalized design paths (gen.js S1…S4); live rides
    /// stroke the projected polyline instead.
    private func routePath(_ ride: RoundFace.Ride) -> Path {
        var path = Path()
        if ride.demoState >= 0 {
            switch ride.demoState {
            case 0: // S1 `M233 308 V196`
                path.move(to: CGPoint(x: 233, y: 308))
                path.addLine(to: CGPoint(x: 233, y: 196))
            case 2: // S3 `M233 308 V252`
                path.move(to: CGPoint(x: 233, y: 308))
                path.addLine(to: CGPoint(x: 233, y: 252))
            case 3: // S4 elbow, horizontal arm stops before the limit disc
                addRightElbow(to: 356, in: &path)
            default: // S2 `M233 308 V300 Q233 266 267 266 H414`
                addRightElbow(to: 414, in: &path)
            }
            return path
        }
        guard ride.route.count >= 2 else { return path }
        path.addLines(ride.route)
        return path
    }

    private func addRightElbow(to endX: CGFloat, in path: inout Path) {
        path.move(to: CGPoint(x: 233, y: 308))
        path.addLine(to: CGPoint(x: 233, y: 300))
        path.addQuadCurve(to: CGPoint(x: 267, y: 266),
                          control: CGPoint(x: 233, y: 266))
        path.addLine(to: CGPoint(x: endX, y: 266))
    }

    @ViewBuilder
    private func routeLayer(_ ride: RoundFace.Ride) -> some View {
        let path = routePath(ride)
        if !path.isEmpty {
            // Route: 10 px white at 80% opacity, round caps and rounded elbows.
            path.stroke(ClassicTheme.route.opacity(0.8),
                        style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
        }
        // Travelled grey tail: 7 px, ay+14 … ay+26 below the dart.
        Path { tail in
            tail.move(to: CGPoint(x: RoundFace.vehicle.x, y: RoundFace.vehicle.y + 14))
            tail.addLine(to: CGPoint(x: RoundFace.vehicle.x, y: RoundFace.vehicle.y + 26))
        }
        .stroke(ClassicTheme.routeTail,
                style: StrokeStyle(lineWidth: 7, lineCap: .round))
        positionDart
    }

    /// Current-position dart (gen.js `wRoute` cur path), 26×30 rounded dart in
    /// two passes: 7 px dark outline under, 2.5 px body over.
    private var positionDart: some View {
        Canvas { context, _ in
            let ax = RoundFace.vehicle.x
            let ay = RoundFace.vehicle.y
            var dart = Path()
            dart.move(to: CGPoint(x: ax, y: ay - 19))
            dart.addCurve(to: CGPoint(x: ax + 13, y: ay + 11),
                          control1: CGPoint(x: ax + 4, y: ay - 12),
                          control2: CGPoint(x: ax + 10, y: ay + 2))
            dart.addCurve(to: CGPoint(x: ax, y: ay + 5.5),
                          control1: CGPoint(x: ax + 8, y: ay + 9),
                          control2: CGPoint(x: ax + 3, y: ay + 6.5))
            dart.addCurve(to: CGPoint(x: ax - 13, y: ay + 11),
                          control1: CGPoint(x: ax - 3, y: ay + 6.5),
                          control2: CGPoint(x: ax - 8, y: ay + 9))
            dart.addCurve(to: CGPoint(x: ax, y: ay - 19),
                          control1: CGPoint(x: ax - 10, y: ay + 2),
                          control2: CGPoint(x: ax - 4, y: ay - 12))
            dart.closeSubpath()
            context.fill(dart, with: .color(ClassicTheme.arrowEdge))
            context.stroke(dart, with: .color(ClassicTheme.arrowEdge),
                           style: StrokeStyle(lineWidth: 7, lineJoin: .round))
            context.fill(dart, with: .color(ClassicTheme.arrow))
            context.stroke(dart, with: .color(ClassicTheme.arrow),
                           style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    // MARK: Lane strip, centre (233, 84)

    private func laneStrip(_ ride: RoundFace.Ride) -> some View {
        Canvas { context, _ in
            let lanes = Array(ride.lanes.prefix(5))
            guard !lanes.isEmpty else { return }
            let startX = 233 - CGFloat(lanes.count - 1) * 48 / 2
            for (index, turn) in lanes.enumerated() {
                let cx = startX + CGFloat(index) * 48
                let lit = laneLit(ride, index: index)
                if lit {
                    let cell = CGRect(x: cx - 20, y: 84 - 20, width: 40, height: 40)
                    context.fill(Path(roundedRect: cell, cornerRadius: 12),
                                 with: .color(ClassicTheme.white08))
                }
                drawLaneGlyph(laneKind(turn), cx: cx, cy: 84, on: lit, in: &context)
            }
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    private func laneLit(_ ride: RoundFace.Ride, index: Int) -> Bool {
        if ride.laneLit.indices.contains(index) { return ride.laneLit[index] }
        return index == ride.recommendedLane
    }

    private enum ManeuverKind: Hashable {
        case straight, left, right, slightLeft, slightRight, arrive
    }

    private func laneKind(_ turn: Int) -> ManeuverKind {
        switch turn {
        case 1: return .left
        case 2: return .slightLeft
        case 4: return .slightRight
        case 5: return .right
        default: return .straight
        }
    }

    private func maneuverKind(_ symbol: String?) -> ManeuverKind {
        switch symbol {
        case "arrow.up.left": return .slightLeft
        case "arrow.up.right": return .slightRight
        case "arrow.turn.up.left", "arrow.turn.down.left",
             "arrow.uturn.down": return .left
        case "arrow.turn.up.right", "arrow.turn.down.right",
             "arrow.triangle.turn.up.right.circle": return .right
        case "flag.checkered": return .arrive
        default: return .straight
        }
    }

    /// The classic sheet only draws straight / left / right glyphs.
    private func normalized(_ kind: ManeuverKind) -> ManeuverKind {
        switch kind {
        case .slightLeft: return .left
        case .slightRight: return .right
        case .arrive: return .straight
        default: return kind
        }
    }

    /// Lane glyph shapes from gen.js `laneGlyph`: stroke 6, round caps.
    private func drawLaneGlyph(_ kind: ManeuverKind, cx: CGFloat, cy: CGFloat,
                               on: Bool, in context: inout GraphicsContext) {
        let color = on ? ClassicTheme.text : ClassicTheme.laneOff
        let style = StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
        switch normalized(kind) {
        case .straight:
            var shaft = Path()
            shaft.move(to: CGPoint(x: cx, y: cy + 13))
            shaft.addLine(to: CGPoint(x: cx, y: cy - 9))
            context.stroke(shaft, with: .color(color), style: style)
            var head = Path()
            head.move(to: CGPoint(x: cx - 8, y: cy - 1))
            head.addLine(to: CGPoint(x: cx, y: cy - 12))
            head.addLine(to: CGPoint(x: cx + 8, y: cy - 1))
            context.stroke(head, with: .color(color), style: style)
        case .left, .right:
            let dir: CGFloat = kind == .left ? -1 : 1
            var shaft = Path()
            shaft.move(to: CGPoint(x: cx - 10 * dir, y: cy + 13))
            shaft.addLine(to: CGPoint(x: cx - 10 * dir, y: cy + 1))
            shaft.addQuadCurve(to: CGPoint(x: cx - 3 * dir, y: cy - 6),
                               control: CGPoint(x: cx - 10 * dir, y: cy - 6))
            shaft.addLine(to: CGPoint(x: cx + 10 * dir, y: cy - 6))
            context.stroke(shaft, with: .color(color), style: style)
            var head = Path()
            head.move(to: CGPoint(x: cx + 4 * dir, y: cy - 12))
            head.addLine(to: CGPoint(x: cx + 12 * dir, y: cy - 6))
            head.addLine(to: CGPoint(x: cx + 4 * dir, y: cy))
            context.stroke(head, with: .color(color), style: style)
        default:
            break
        }
    }

    // MARK: Maneuver + distance row, centre (233, 158)

    /// Icon ×1.28 (≈69 high, 6.5 px design stroke) + 95 px digits + 26 px unit,
    /// the whole group centred on 233 with the gen.js `wDistance` width
    /// algorithm (wi 44/55, dw 50, uw 22, g1 10, g2 4); icon and digits share
    /// the row midline 152, baseline 188.
    @ViewBuilder
    private func distanceRow(_ ride: RoundFace.Ride) -> some View {
        if ride.status != .arrived,
           let symbol = ride.maneuverSymbol,
           !ride.distanceValue.isEmpty {
            let kind = normalized(maneuverKind(symbol))
            let iconWidth: CGFloat = kind == .straight ? 44 : 55
            let digitWidth: CGFloat = 50
            let unitWidth: CGFloat = 22
            let gapIcon: CGFloat = 10
            let gapUnit: CGFloat = 4
            let numberWidth = CGFloat(ride.distanceValue.count) * digitWidth
            let total = iconWidth + gapIcon + numberWidth + gapUnit + unitWidth
            let x0 = 233 - total / 2
            let iconX = x0 + iconWidth / 2
            let numberX = x0 + iconWidth + gapIcon
            let unitX = numberX + numberWidth + gapUnit
            ZStack {
                maneuverIcon(kind)
                    .frame(width: iconWidth, height: 76)
                    .position(x: iconX, y: 152)
                Text(ride.distanceValue)
                    .font(.system(size: 95, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(ClassicTheme.text)
                    .fixedSize()
                    // SVG baseline y = 188; SwiftUI centres on the frame.
                    // Digit cap ≈ 0.7 em → half cap = 33.25.
                    .position(x: numberX + numberWidth / 2, y: 188 - 33.25)
                Text(ride.distanceUnit)
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(ClassicTheme.dim)
                    .fixedSize()
                    .position(x: unitX + unitWidth / 2, y: 188 - 9.1)
            }
        }
    }

    /// Maneuver glyph from gen.js `maneuverGlyph`, scaled ×1.28, stroke 6.5/1.28.
    private func maneuverIcon(_ kind: ManeuverKind) -> some View {
        Canvas { context, size in
            var ctx = context
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.scaleBy(x: 1.28, y: 1.28)
            let style = StrokeStyle(lineWidth: 6.5 / 1.28, lineCap: .round,
                                    lineJoin: .round)
            switch kind {
            case .straight:
                var shaft = Path()
                shaft.move(to: CGPoint(x: 0, y: 26))
                shaft.addLine(to: CGPoint(x: 0, y: -20))
                ctx.stroke(shaft, with: .color(ClassicTheme.route), style: style)
                var head = Path()
                head.move(to: CGPoint(x: -14, y: -5))
                head.addLine(to: CGPoint(x: 0, y: -23))
                head.addLine(to: CGPoint(x: 14, y: -5))
                ctx.stroke(head, with: .color(ClassicTheme.route), style: style)
            case .left, .right:
                let dir: CGFloat = kind == .left ? -1 : 1
                var shaft = Path()
                shaft.move(to: CGPoint(x: -15 * dir, y: 26))
                shaft.addLine(to: CGPoint(x: -15 * dir, y: 2))
                shaft.addQuadCurve(to: CGPoint(x: -4 * dir, y: -10),
                                   control: CGPoint(x: -15 * dir, y: -10))
                shaft.addLine(to: CGPoint(x: 18 * dir, y: -10))
                ctx.stroke(shaft, with: .color(ClassicTheme.route), style: style)
                var head = Path()
                head.move(to: CGPoint(x: 8 * dir, y: -22))
                head.addLine(to: CGPoint(x: 22 * dir, y: -10))
                head.addLine(to: CGPoint(x: 8 * dir, y: 2))
                ctx.stroke(head, with: .color(ClassicTheme.route), style: style)
            default:
                break
            }
        }
    }

    // MARK: Rim progress arc, r 224 · 240°

    /// 5 px round-cap arc hugging the rim: 240° ring (start 30° lower-right,
    /// counter-clockwise through the top to −210°, 120° gap centred on the
    /// bottom). A flat 18% white track is laid first, then the solid segment
    /// sweeps 30° → 30° − 240°·p (the four design screens land on
    /// 234/236/229/240°).
    @ViewBuilder
    private func progressArc(_ ride: RoundFace.Ride) -> some View {
        let progress = CGFloat(min(1_000, max(0, ride.progressPermille))) / 1_000
        Canvas { context, _ in
            let radius: CGFloat = 224
            let start: CGFloat = 30
            let span: CGFloat = 240
            var track = Path()
            var trackFirst = true
            var degrees = start
            while degrees > start - span {
                appendArcPoint(&track, degrees: degrees, radius: radius,
                               first: &trackFirst)
                degrees -= 2
            }
            appendArcPoint(&track, degrees: start - span, radius: radius,
                           first: &trackFirst)
            context.stroke(track, with: .color(.white.opacity(0.18)),
                           style: StrokeStyle(lineWidth: 5, lineCap: .round))

            let endAngle = start - span * progress
            if endAngle < start - 0.5 {
                var solid = Path()
                var solidFirst = true
                var solidDegrees = start
                while solidDegrees > endAngle {
                    appendArcPoint(&solid, degrees: solidDegrees, radius: radius,
                                   first: &solidFirst)
                    solidDegrees -= 2
                }
                appendArcPoint(&solid, degrees: endAngle, radius: radius,
                               first: &solidFirst)
                context.stroke(solid, with: .color(ClassicTheme.route),
                               style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    private func appendArcPoint(_ path: inout Path, degrees: CGFloat,
                                radius: CGFloat, first: inout Bool) {
        let radians = degrees * .pi / 180
        let point = CGPoint(x: 233 + radius * cos(radians),
                            y: 233 + radius * sin(radians))
        if first {
            path.move(to: point)
            first = false
        } else {
            path.addLine(to: point)
        }
    }

    // MARK: Signal disc, (72, 178)

    /// ⌀60 translucent black face rgba(8,10,12,0.42) + r28×4 thin state ring
    /// (red #B3271F / yellow #C79A2A / green #2F8F57) + 26 px white countdown
    /// on baseline cy+9.5. Only drawn while signal != 0.
    private func signalDisc(_ ride: RoundFace.Ride) -> some View {
        let ringColor: Color
        switch ride.signal {
        case .yellow: ringColor = ClassicTheme.signalYellow
        case .green: ringColor = ClassicTheme.signalGreen
        default: ringColor = ClassicTheme.red
        }
        return ZStack {
            Circle()
                .fill(Color(red: 8 / 255, green: 10 / 255, blue: 12 / 255)
                    .opacity(0.42))
                .frame(width: 60, height: 60)
            Circle()
                .stroke(ringColor, lineWidth: 4)
                .frame(width: 56, height: 56)
            if ride.signalCountdown > 0 {
                Text("\(ride.signalCountdown)")
                    .font(.system(size: 26, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    // Baseline cy+9.5, digit cap ≈ 9.1 → centre ≈ disc centre.
                    .position(x: 30, y: 30.4)
            }
        }
        .frame(width: 60, height: 60)
        .position(x: 72, y: 178)
    }

    /// Speed disc at (62, 268): ⌀60 face 10% white (10% dark red over the
    /// average), r26×6 ring at 16% white, 28 px white digits, no halo. Same
    /// size and rim as the limit sign.
    private func speedDisc(_ ride: RoundFace.Ride) -> some View {
        ZStack {
            Circle()
                .fill(isSpeeding(ride)
                    ? ClassicTheme.red.opacity(0.10)
                    : ClassicTheme.white10)
                .frame(width: 60, height: 60)
            Circle()
                .stroke(.white.opacity(0.16), lineWidth: 6)
                .frame(width: 52, height: 52)
            Text("\(ride.speedKPH)")
                .font(.system(size: 28, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(ClassicTheme.text)
        }
        .position(x: 62, y: 268)
    }

    /// Speed camera (电子眼) at (330, 228): solid white CCTV bullet-cam
    /// silhouette, mirrored horizontally (gen.js `wCam`).
    private var cameraIcon: some View {
        Canvas { context, _ in
            var base = context
            base.translateBy(x: 330, y: 228)
            base.scaleBy(x: -1, y: 1)
            var tilted = base
            tilted.rotate(by: .degrees(30))
            tilted.scaleBy(x: 1.15, y: 1.15)
            tilted.fill(Path(roundedRect: CGRect(x: -14, y: -8, width: 28, height: 13),
                             cornerRadius: 2),
                        with: .color(ClassicTheme.text))
            tilted.fill(Path(roundedRect: CGRect(x: -14, y: 8, width: 18, height: 5),
                             cornerRadius: 2),
                        with: .color(ClassicTheme.text))
            var post = base
            post.scaleBy(x: 1.15, y: 1.15)
            post.fill(Path(roundedRect: CGRect(x: -17, y: 1, width: 5, height: 13),
                           cornerRadius: 1.5),
                      with: .color(ClassicTheme.text))
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    /// Speed-limit disc at (404, 268): ⌀60 white face + 6 px dark-red ring +
    /// 26 px bold digits. Overspeed adds no halo (design rule: overspeed shows
    /// only as the speed disc's red face).
    private func limitDisc(_ ride: RoundFace.Ride) -> some View {
        ZStack {
            Circle()
                .fill(ClassicTheme.limitBg)
                .frame(width: 60, height: 60)
            Circle()
                .stroke(ClassicTheme.limitRing, lineWidth: 6)
                .frame(width: 52, height: 52)
            Text("\(ride.speedLimitKPH)")
                .font(.system(size: 26, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(ClassicTheme.limitText)
        }
        .position(x: 404, y: 268)
    }

    // MARK: Zone speed card, centre (233, 398)

    /// 200×54 rx16 plate (8% fill + 14% rim); "均速 NN · 限速 NN" with 19 px
    /// labels and 24 px semibold digits on one baseline (text line centred on
    /// design baseline cy+3), progress bar 160×4 at cy+15. Over-average turns
    /// the average and the whole bar dark red.
    private func zoneCard(_ ride: RoundFace.Ride) -> some View {
        let averageOver = ride.zoneLimitKPH > 0
            && ride.zoneAverageKPH > ride.zoneLimitKPH
        let progress = CGFloat(min(1_000, max(0, ride.zoneProgressPermille))) / 1_000
        let barColor = averageOver ? ClassicTheme.red : ClassicTheme.route
        return ZStack {
            RoundedRectangle(cornerRadius: 16).fill(ClassicTheme.white08)
            RoundedRectangle(cornerRadius: 16).strokeBorder(ClassicTheme.white14, lineWidth: 1)
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text("均速 ")
                    .font(.system(size: 19))
                    .foregroundStyle(ClassicTheme.text)
                Text("\(ride.zoneAverageKPH)")
                    .font(.system(size: 24, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(averageOver ? ClassicTheme.red : ClassicTheme.text)
                Text(" · 限速 ")
                    .font(.system(size: 19))
                    .foregroundStyle(ClassicTheme.text)
                Text("\(ride.zoneLimitKPH)")
                    .font(.system(size: 24, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(ClassicTheme.text)
            }
            .lineLimit(1)
            .fixedSize()
            .position(x: 100, y: 23.4)
            ZStack(alignment: .leading) {
                Capsule().fill(ClassicTheme.white12)
                Capsule()
                    .fill(barColor)
                    .frame(width: max(4, 160 * progress))
            }
            .frame(width: 160, height: 4)
            .position(x: 100, y: 44)
        }
        .frame(width: 200, height: 54)
        .position(x: 233, y: 398)
    }
}
