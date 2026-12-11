import MotoNavigationCore
import SwiftUI
import UIKit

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
    /// 圆屏导航主题：墨黑（0）/ 暗金（16），与固件连线的 style 数值一致。
    var theme: FaceTheme = .ink

    static let canvas: CGFloat = 466
    /// Rider anchor: the current-position dart rides the route start
    /// (墨黑 y=308 · 暗金 y=326) on the classic sheets.
    static func vehicle(_ theme: FaceTheme) -> CGPoint {
        CGPoint(x: 233, y: theme == .gold ? 318 : 308)
    }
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
        let theme = FaceTheme(rawValue: model.displayTheme) ?? .ink
        if model.isNavigationActive {
            let snapshot = model.navigation
            switch snapshot.stateName {
            case "navigating", "rerouting", "arrived":
                let riderOrigin = Self.riderOrigin(snapshot)
                var ride = ride(
                    from: snapshot,
                    theme: theme,
                    fallbackRoadName: riderOrigin.flatMap {
                        model.surroundingMap.nearestRoadName(around: $0)
                    },
                    overview: overview
                )
                if model.isDemoActive {
                    applyDemoGuidance(to: &ride, snapshot: snapshot)
                    applyDemoZone(to: &ride, model: model)
                    // 暗金 S2 是左转提示，演示图标跟随路线改变。
                    if theme == .gold, ride.demoState == 1 {
                        ride.maneuverSymbol = "arrow.turn.up.left"
                    }
                }
                let scene = model.surroundingMap.currentScene
                if let scene {
                    ride.mapRoads = projectedRoads(scene, snapshot: snapshot,
                                                   overview: overview,
                                                   anchor: vehicle(theme))
                    ride.mapBuildings = projectedBuildings(scene, snapshot: snapshot,
                                                           overview: overview,
                                                           anchor: vehicle(theme))
                }
                return RoundFace(content: .ride(ride), theme: theme)
            default:
                return RoundFace(content: .lifecycle(.planning), theme: theme)
            }
        }
        switch model.device.connection {
        case .connected:
            return RoundFace(content: .lifecycle(model.deviceReady ? .ready : .connected),
                             theme: theme)
        case .connecting:
            return RoundFace(content: .lifecycle(.connecting), theme: theme)
        case .idle, .scanning, .failed, .bluetoothUnavailable:
            return RoundFace(content: .lifecycle(.phoneOffline), theme: theme)
        }
    }

    private static func ride(from snapshot: MotoNavCoreSnapshot,
                             theme: FaceTheme,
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
            route: projectedRoute(snapshot, overview: overview, anchor: vehicle(theme)),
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

    /// Overrides the demo's built-in average-speed zone with the values the
    /// rider set on the demo navigation screen. Averaging still comes from the
    /// demo states, so lowering the limit visibly turns the card red.
    @MainActor
    private static func applyDemoZone(to ride: inout Ride, model: AppModel) {
        ride.zoneActive = model.demoZoneEnabled
        guard model.demoZoneEnabled else { return }
        ride.zoneLimitKPH = Int(model.demoZoneLimitKPH.rounded())
        let total = max(1, model.demoZoneDistanceM)
        let remaining = min(max(0, model.demoZoneRemainingM), total)
        ride.zoneProgressPermille = Int(((total - remaining) / total * 1_000).rounded())
    }

    private static func projectedRoute(_ snapshot: MotoNavCoreSnapshot,
                                       overview: Bool,
                                       anchor: CGPoint) -> [CGPoint] {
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
                x: (anchor.x + right).rounded(),
                y: (anchor.y - forward).rounded()
            )
        }
    }

    private static func projectedRoads(
        _ scene: OfflineMapSceneWindow,
        snapshot: MotoNavCoreSnapshot,
        overview: Bool,
        anchor: CGPoint
    ) -> [RoundFaceMapRoad] {
        let project = sceneProjector(scene, snapshot: snapshot, overview: overview,
                                     anchor: anchor)
        return scene.roads.map { road in
            RoundFaceMapRoad(kind: road.roadClass,
                             name: road.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                             points: road.points.map(project))
        }
    }

    private static func projectedBuildings(
        _ scene: OfflineMapSceneWindow,
        snapshot: MotoNavCoreSnapshot,
        overview: Bool,
        anchor: CGPoint
    ) -> [RoundFaceMapBuilding] {
        let project = sceneProjector(scene, snapshot: snapshot, overview: overview,
                                     anchor: anchor)
        return scene.buildings.map { building in
            RoundFaceMapBuilding(points: building.points.map(project))
        }
    }

    private static func sceneProjector(
        _ scene: OfflineMapSceneWindow,
        snapshot: MotoNavCoreSnapshot,
        overview: Bool,
        anchor: CGPoint
    ) -> (OfflineMapPointE6) -> CGPoint {
        // The scene window is only refreshed when the rider has moved far
        // enough to need new coverage. Re-anchor it on the live fix so the
        // street network scrolls with each 5 Hz navigation snapshot.
        let fix = riderOrigin(snapshot) ?? scene.origin
        let originLatitude = Double(fix.latitudeE6) / 1_000_000
        let originLongitude = Double(fix.longitudeE6) / 1_000_000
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
                x: (anchor.x + right).rounded(),
                y: (anchor.y - forward).rounded()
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

// MARK: Themes (design sheets §2: 墨黑 / 暗金)

/// Two round-face themes mirroring the firmware: 墨黑 (wire style 0) and
/// 暗金 (wire style 16).
enum FaceTheme: Int, CaseIterable, Identifiable {
    case ink = 0
    case gold = 16

    var id: Int { rawValue }
    var title: String { self == .ink ? "经典-墨黑" : "暗金" }
    var shortTitle: String { self == .ink ? "墨黑" : "暗金" }
    var palette: FacePalette { self == .ink ? .ink : .gold }
    var metrics: FaceMetrics { self == .ink ? .ink : .gold }
}

/// Per-theme layout table (design units, 466 canvas).
struct FaceMetrics {
    let distanceBaseline: CGFloat
    let glyphCenterY: CGFloat
    let laneY: CGFloat
    let laneSpacing: CGFloat
    let laneCells: Bool
    let laneGlyphScale: CGFloat
    let laneGlyphStroke: CGFloat
    let signalY: CGFloat
    let discY: CGFloat
    let camera: CGPoint
    let zoneY: CGFloat
    let vehicleY: CGFloat
    let routeWidth: CGFloat
    let routeShadowWidth: CGFloat
    let routeShadowOffsetY: CGFloat

    static let ink = FaceMetrics(
        distanceBaseline: 193, glyphCenterY: 149,
        laneY: 84, laneSpacing: 48, laneCells: true,
        laneGlyphScale: 1, laneGlyphStroke: 6,
        signalY: 178, discY: 268, camera: CGPoint(x: 330, y: 240),
        zoneY: 398, vehicleY: 308,
        routeWidth: 10, routeShadowWidth: 0, routeShadowOffsetY: 0
    )
    static let gold = FaceMetrics(
        distanceBaseline: 118, glyphCenterY: 102,
        laneY: 203, laneSpacing: 56, laneCells: true,
        laneGlyphScale: 1.2, laneGlyphStroke: 4.5,
        signalY: 282, discY: 380, camera: CGPoint(x: 330, y: 292),
        zoneY: 400, vehicleY: 318,
        routeWidth: 8, routeShadowWidth: 18, routeShadowOffsetY: 0
    )
}

/// Colour table for both design sheets; hex values mirror gen.js exactly.
struct FacePalette {
    let bg0: Color
    let bg1: Color
    let bgCenter: UnitPoint
    let bgRadius: CGFloat
    let block: Color
    let blockEdge: Color
    let road: Color
    let roadMajor: Color
    let route: Color
    let routeOpacity: Double
    let routeShadow: Color?
    let routeTail: Color
    let arrow: Color
    let arrowEdge: Color
    let text: Color
    let dim: Color
    let red: Color
    let signalYellow: Color
    let signalGreen: Color
    let green: Color
    let limitRing: Color
    let limitBg: Color
    let limitText: Color
    let ring: Color
    let laneOff: Color
    let signalFace: Color
    let chipFill: Color
    let barTrack: Color
    let speedFace: Color
    let speedRing: Color
    let arcTrack: Color
    let arcSolid: Color
    let arcDot: Color?
    let zoneFill: Color
    let zoneEdge: Color
    let zoneDivider: Color
    let cardFill: Color
    let bezel: Color?

    static let ink = FacePalette(
        bg0: .black, bg1: .black,
        bgCenter: UnitPoint(x: 0.5, y: 0.42), bgRadius: 0.66,
        block: Color(red: 0x10 / 255, green: 0x13 / 255, blue: 0x17 / 255),
        blockEdge: Color(red: 0x17 / 255, green: 0x1B / 255, blue: 0x20 / 255),
        road: Color(red: 0x27 / 255, green: 0x2B / 255, blue: 0x31 / 255),
        roadMajor: Color(red: 0x31 / 255, green: 0x36 / 255, blue: 0x3D / 255),
        route: Color(red: 0xF5 / 255, green: 0xF7 / 255, blue: 0xFA / 255),
        routeOpacity: 0.80,
        routeShadow: nil,
        routeTail: Color(red: 0x6B / 255, green: 0x71 / 255, blue: 0x78 / 255),
        arrow: Color(red: 0xC9 / 255, green: 0xCE / 255, blue: 0xD4 / 255),
        arrowEdge: Color(red: 0x05 / 255, green: 0x07 / 255, blue: 0x0A / 255),
        text: Color(red: 0xF5 / 255, green: 0xF7 / 255, blue: 0xFA / 255),
        dim: Color(red: 0x8A / 255, green: 0x91 / 255, blue: 0x99 / 255),
        red: Color(red: 0xB3 / 255, green: 0x27 / 255, blue: 0x1F / 255),
        signalYellow: Color(red: 0xC7 / 255, green: 0x9A / 255, blue: 0x2A / 255),
        signalGreen: Color(red: 0x2F / 255, green: 0x8F / 255, blue: 0x57 / 255),
        green: Color(red: 0x3B / 255, green: 0xA9 / 255, blue: 0x6E / 255),
        limitRing: Color(red: 0xA6 / 255, green: 0x2B / 255, blue: 0x22 / 255),
        limitBg: Color(red: 0xF4 / 255, green: 0xF6 / 255, blue: 0xF8 / 255),
        limitText: Color(red: 0x1A / 255, green: 0x1D / 255, blue: 0x21 / 255),
        ring: Color.white.opacity(0.06),
        laneOff: Color(red: 0x3A / 255, green: 0x40 / 255, blue: 0x46 / 255),
        signalFace: Color(red: 8 / 255, green: 10 / 255, blue: 12 / 255).opacity(0.42),
        chipFill: Color.white.opacity(0.08),
        barTrack: Color.white.opacity(0.12),
        speedFace: Color.white.opacity(0.10),
        speedRing: Color.white.opacity(0.16),
        arcTrack: Color.white.opacity(0.18),
        arcSolid: Color(red: 0xF5 / 255, green: 0xF7 / 255, blue: 0xFA / 255),
        arcDot: nil,
        zoneFill: Color.white.opacity(0.08),
        zoneEdge: Color.white.opacity(0.14),
        zoneDivider: Color.white.opacity(0.20),
        cardFill: Color.white.opacity(0.08),
        bezel: nil
    )

    static let gold = FacePalette(
        bg0: Color(red: 0x0E / 255, green: 0x10 / 255, blue: 0x12 / 255),
        bg1: Color(red: 0x0E / 255, green: 0x10 / 255, blue: 0x12 / 255),
        bgCenter: UnitPoint(x: 0.5, y: 0.42), bgRadius: 0.70,
        block: Color(red: 0x17 / 255, green: 0x19 / 255, blue: 0x1C / 255),
        blockEdge: Color(red: 0x20 / 255, green: 0x23 / 255, blue: 0x28 / 255),
        road: Color(red: 0x1F / 255, green: 0x23 / 255, blue: 0x28 / 255),
        roadMajor: Color(red: 0x26 / 255, green: 0x2B / 255, blue: 0x30 / 255),
        route: Color(red: 0xC2 / 255, green: 0xA0 / 255, blue: 0x5C / 255),
        routeOpacity: 0.92,
        routeShadow: Color(red: 0xC2 / 255, green: 0xA0 / 255, blue: 0x5C / 255).opacity(0.14),
        routeTail: Color(red: 0x8B / 255, green: 0x90 / 255, blue: 0x8C / 255),
        arrow: Color(red: 0xEC / 255, green: 0xED / 255, blue: 0xE9 / 255),
        arrowEdge: Color(red: 0x0E / 255, green: 0x10 / 255, blue: 0x12 / 255),
        text: Color(red: 0xEC / 255, green: 0xED / 255, blue: 0xE9 / 255),
        dim: Color(red: 0x8B / 255, green: 0x90 / 255, blue: 0x8C / 255),
        red: Color(red: 0xB2 / 255, green: 0x54 / 255, blue: 0x4C / 255),
        signalYellow: Color(red: 0xC7 / 255, green: 0x9A / 255, blue: 0x2A / 255),
        signalGreen: Color(red: 0x2F / 255, green: 0x8F / 255, blue: 0x57 / 255),
        green: Color(red: 0x3B / 255, green: 0xA9 / 255, blue: 0x6E / 255),
        limitRing: Color(red: 0xC2 / 255, green: 0xA0 / 255, blue: 0x5C / 255),
        limitBg: Color(red: 0x17 / 255, green: 0x19 / 255, blue: 0x1C / 255),
        limitText: Color(red: 0xEC / 255, green: 0xED / 255, blue: 0xE9 / 255),
        ring: Color.white.opacity(0.06),
        laneOff: Color(red: 0xEC / 255, green: 0xED / 255, blue: 0xE9 / 255).opacity(0.18),
        signalFace: Color(red: 0x17 / 255, green: 0x19 / 255, blue: 0x1C / 255).opacity(0.88),
        chipFill: Color(red: 0x17 / 255, green: 0x19 / 255, blue: 0x1C / 255).opacity(0.72),
        barTrack: Color.white.opacity(0.12),
        speedFace: Color(red: 0x17 / 255, green: 0x19 / 255, blue: 0x1C / 255),
        speedRing: Color(red: 0xC2 / 255, green: 0xA0 / 255, blue: 0x5C / 255).opacity(0.30),
        arcTrack: Color.white.opacity(0.08),
        arcSolid: Color(red: 0xC2 / 255, green: 0xA0 / 255, blue: 0x5C / 255),
        arcDot: nil,
        zoneFill: Color(red: 0x17 / 255, green: 0x19 / 255, blue: 0x1C / 255),
        zoneEdge: Color.white.opacity(0.08),
        zoneDivider: Color.white.opacity(0.16),
        cardFill: Color(red: 0x17 / 255, green: 0x19 / 255, blue: 0x1C / 255),
        bezel: nil
    )
}

struct RoundFaceCanvas: View {
    let face: RoundFace
    var realMap: Bool = false

    static let black = Color(red: 0x05 / 255, green: 0x06 / 255, blue: 0x07 / 255)
    static let white = Color(red: 0xF3 / 255, green: 0xF4 / 255, blue: 0xEF / 255)
    static let soft = Color(red: 0xAE / 255, green: 0xB2 / 255, blue: 0xB0 / 255)
    static let green = Color(red: 0x69 / 255, green: 0xD4 / 255, blue: 0x94 / 255)

    private var theme: FaceTheme { face.theme }
    private var P: FacePalette { theme.palette }
    private var M: FaceMetrics { theme.metrics }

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
            // 暗金 bezel: r 214 hairline (#D6DDDC 2 px).
            if let bezel = P.bezel {
                Circle()
                    .stroke(bezel, lineWidth: 2)
                    .frame(width: 428, height: 428)
            }
            // Outer 1 px rim ring, r 231.5.
            Circle()
                .stroke(P.ring, lineWidth: 1)
                .frame(width: 463, height: 463)
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
        .clipShape(Circle())
    }

    /// 墨黑纯黑；暗金使用固件同款 #0E1012 底色和 30 px 点阵。
    @ViewBuilder
    private var backgroundGradient: some View {
        if theme == .ink {
            Color.black
        } else {
            Canvas { context, _ in
                for y in stride(from: CGFloat(15), to: RoundFace.canvas, by: 30) {
                    for x in stride(from: CGFloat(15), to: RoundFace.canvas, by: 30) {
                        let dot = CGRect(x: x - 1, y: y - 1, width: 2, height: 2)
                        context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(0.045)))
                    }
                }
            }
            .frame(width: RoundFace.canvas, height: RoundFace.canvas)
            .background(P.bg0)
        }
    }

    // MARK: Lifecycle (no route yet)

    private func lifecycleLayer(_ lifecycle: RoundFace.Lifecycle) -> some View {
        // Match the physical 466 px face. The phone has no board-battery telemetry.
        ZStack {
            Text("roundDisplay")
                .font(.system(size: 15, weight: .regular))
                .tracking(0.3)
                .foregroundStyle(P.dim)
                .position(x: 233, y: 65)
            lifecycleSymbol(lifecycle)
                .frame(width: 194, height: 194)
                .position(x: 233, y: 194)
            Text(lifecycle.title)
                .font(.system(size: 28, weight: .regular))
                .tracking(0.6)
                .foregroundStyle(lifecycle == .connected ? P.route : P.text)
                .position(x: 233, y: 296)
            Text(lifecycle.subtitle)
                .font(.system(size: 16))
                .foregroundStyle(lifecycle == .connected ? P.route : P.dim)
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

    /// 墨黑 decorative street grid (gen.js `mapBg`, seed 1: rotate -7°, skew
    /// 26 / -14, majors v[1,4] h[2]); 暗金 keeps only two clean roads.
    private var staticMap: some View {
        Canvas { context, _ in
            var ctx = context
            if theme == .gold {
                var h = Path()
                h.move(to: CGPoint(x: 16, y: 224))
                h.addLine(to: CGPoint(x: 450, y: 224))
                ctx.stroke(h, with: .color(P.roadMajor),
                           style: StrokeStyle(lineWidth: 6, lineCap: .round))
                var d = Path()
                d.move(to: CGPoint(x: 40, y: 340))
                d.addLine(to: CGPoint(x: 170, y: 150))
                ctx.stroke(d, with: .color(P.road),
                           style: StrokeStyle(lineWidth: 4, lineCap: .round))
                return
            }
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
                             with: .color(P.block))
                }
            }
            let vMajor: [Int] = [1, 4]
            let hMajor: [Int] = [2]
            for i in v.indices {
                var path = Path()
                path.move(to: CGPoint(x: v[i], y: -40))
                path.addLine(to: CGPoint(x: v[i] + 26, y: 506))
                let major = vMajor.contains(i)
                ctx.stroke(path, with: .color(major ? P.roadMajor : P.road),
                           style: StrokeStyle(lineWidth: major ? 9 : 4))
            }
            for j in h.indices {
                var path = Path()
                path.move(to: CGPoint(x: -40, y: h[j]))
                path.addLine(to: CGPoint(x: 506, y: h[j] - 14))
                let major = hMajor.contains(j)
                ctx.stroke(path, with: .color(major ? P.roadMajor : P.road),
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
                         with: .color(P.blockEdge))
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

    /// Real projected OSM geometry recoloured into the active palette; 暗金
    /// keeps roads only (design sheet shows no blocks or captions).
    private func liveMap(_ ride: RoundFace.Ride) -> some View {
        ZStack {
            if theme == .ink, !ride.mapBuildings.isEmpty {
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
                .fill(P.block)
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
                    isMajorRoad(road.kind) ? P.roadMajor : P.road,
                    style: StrokeStyle(
                        lineWidth: isMajorRoad(road.kind) ? 9 : 4,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
            }
            if theme == .ink {
                ForEach(Array(roadNameLabels(ride).enumerated()), id: \.offset) { _, label in
                    Text(label.name)
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(.white.opacity(0.60))
                        .lineLimit(1)
                        .fixedSize()
                        .position(x: label.point.x, y: label.point.y - 18)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    /// 60% white street captions, mirroring the round display's map labels:
    /// up to three deduplicated names near the rider, major roads first.
    private func roadNameLabels(_ ride: RoundFace.Ride) -> [(name: String, point: CGPoint)] {
        let ordered = ride.mapRoads.sorted {
            isMajorRoad($0.kind) && !isMajorRoad($1.kind)
        }
        var picked: [(name: String, point: CGPoint)] = []
        for road in ordered {
            let name = road.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, road.points.count >= 2 else { continue }
            guard !picked.contains(where: { $0.name == name }) else { continue }
            var anchor = road.points[0]
            var bestDistance = CGFloat.greatestFiniteMagnitude
            for point in road.points {
                let dx = point.x - 233
                let dy = point.y - 233
                let distance = dx * dx + dy * dy
                if distance < bestDistance {
                    bestDistance = distance
                    anchor = point
                }
            }
            guard bestDistance < 150 * 150, anchor.y > 66, anchor.y < 300 else { continue }
            if picked.contains(where: {
                hypot($0.point.x - anchor.x, $0.point.y - anchor.y) < 80
            }) { continue }
            picked.append((name, anchor))
            if picked.count == 3 { break }
        }
        return picked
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
            rideBaseWidgets(ride)
            rideStatusOverlay(ride)
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    @ViewBuilder
    private func rideBaseWidgets(_ ride: RoundFace.Ride) -> some View {
        if theme == .gold {
            goldRideBaseWidgets(ride)
        } else {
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
        }
    }

    /// 暗金与固件 classic_screen 同版布局：顶部指令卡、车道胶囊、
    /// 左侧信号盘，以及底部车速 / 限速两张深色卡片。
    @ViewBuilder
    private func goldRideBaseWidgets(_ ride: RoundFace.Ride) -> some View {
        routeLayer(ride)
        if !ride.lanes.isEmpty {
            laneStrip(ride)
        }
        if ride.status != .arrived {
            goldInstructionCard(ride)
        }
        if ride.signal != .none {
            goldSignalDisc(ride)
        }
        if ride.status == .navigating || ride.status == .rerouting {
            goldSpeedCard(ride)
        }
        if ride.speedLimitKPH > 0 {
            goldLimitCard(ride)
        }
    }

    private func goldInstructionCard(_ ride: RoundFace.Ride) -> some View {
        let kind = normalized(maneuverKind(ride.maneuverSymbol))
        let digitFont = UIFont.systemFont(ofSize: 82, weight: .medium, width: .condensed)
        return ZStack {
            RoundedRectangle(cornerRadius: 32).fill(P.cardFill)
            RoundedRectangle(cornerRadius: 32).strokeBorder(P.zoneEdge, lineWidth: 1)
            Circle()
                .fill(P.route)
                .frame(width: 10, height: 10)
                .position(x: 271, y: 28)
            HStack(spacing: 10) {
                maneuverIcon(kind)
                    .frame(width: 58, height: 72)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .lastTextBaseline, spacing: 7) {
                        Text(ride.distanceValue.isEmpty ? "—" : ride.distanceValue)
                            .font(Font(digitFont))
                            .foregroundStyle(P.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.58)
                        Text(ride.distanceUnit)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(P.dim)
                    }
                    Text(ride.roadName)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(P.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
        }
        .frame(width: 300, height: 132)
        .position(x: 233, y: 106)
    }

    private func goldSignalDisc(_ ride: RoundFace.Ride) -> some View {
        let ringColor: Color
        let caption: String
        switch ride.signal {
        case .green:
            ringColor = P.signalGreen
            caption = "绿灯"
        case .yellow:
            ringColor = P.signalYellow
            caption = "黄灯"
        default:
            ringColor = P.red
            caption = "红灯"
        }
        return ZStack {
            ZStack {
                Circle().fill(P.signalFace)
                Circle().strokeBorder(P.zoneEdge, lineWidth: 1)
                Circle()
                    .stroke(ringColor, lineWidth: 7)
                    .frame(width: 48, height: 48)
                if ride.signalCountdown > 0 {
                    Text("\(ride.signalCountdown)")
                        .font(.system(size: 24, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(P.text)
                }
            }
            .frame(width: 60, height: 60)
            .position(x: 86, y: 282)
            Text(caption)
                .font(.system(size: 13, weight: .medium))
                .tracking(2)
                .foregroundStyle(P.dim)
                .position(x: 86, y: 328)
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    private func goldSpeedCard(_ ride: RoundFace.Ride) -> some View {
        HStack(spacing: 12) {
            Text("车速")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(P.dim)
            Text("\(ride.speedKPH)")
                .font(.system(size: 28, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isSpeeding(ride) ? P.red : P.text)
        }
        .frame(width: 140, height: 56)
        .background(RoundedRectangle(cornerRadius: 20).fill(P.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(P.zoneEdge, lineWidth: 1))
        .position(x: 153, y: 380)
    }

    private func goldLimitCard(_ ride: RoundFace.Ride) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .stroke(isSpeeding(ride) ? P.red : P.limitRing, lineWidth: 4)
                    .frame(width: 34, height: 34)
                Text("\(ride.speedLimitKPH)")
                    .font(.system(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(isSpeeding(ride) ? P.red : P.text)
            }
            Text("限速")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(P.dim)
        }
        .frame(width: 140, height: 56)
        .background(RoundedRectangle(cornerRadius: 20).fill(P.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(P.zoneEdge, lineWidth: 1))
        .position(x: 313, y: 380)
    }

    @ViewBuilder
    private func rideStatusOverlay(_ ride: RoundFace.Ride) -> some View {
        if ride.status == .arrived {
            Text("已到达目的地")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(P.text)
                .fixedSize()
                .position(x: 233, y: 150)
        }
        if ride.status == .rerouting || ride.status == .offline {
            Text(ride.status == .rerouting ? "重新规划中" : "信号弱 · 离线")
                .font(.system(size: 17, weight: .bold))
                .tracking(1)
                .foregroundStyle(P.text)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(Capsule().fill(P.chipFill))
                .position(x: 233, y: 330)
        }
    }

    private func isSpeeding(_ ride: RoundFace.Ride) -> Bool {
        ride.speedLimitKPH > 0 && ride.speedKPH > ride.speedLimitKPH
    }

    // MARK: Route, travelled tail and position dart

    /// Demo states reuse the finalized design paths (gen.js S1…S4, per theme);
    /// live rides stroke the projected polyline instead.
    private func routePath(_ ride: RoundFace.Ride) -> Path {
        var path = Path()
        if ride.demoState >= 0 {
            switch ride.demoState {
            case 0: // S1 straight
                path.move(to: CGPoint(x: 233, y: M.vehicleY))
                path.addLine(to: CGPoint(x: 233, y: theme == .gold ? 224 : 196))
            case 2: // S3 straight
                path.move(to: CGPoint(x: 233, y: M.vehicleY))
                path.addLine(to: CGPoint(x: 233, y: 252))
            case 3: // S4 right elbow
                addRightElbow(to: theme == .gold ? 368 : 356, in: &path)
            default: // S2
                if theme == .gold {
                    addLeftElbow(to: 112, in: &path)
                } else {
                    addRightElbow(to: 356, in: &path)
                }
            }
            return path
        }
        guard ride.route.count >= 2 else { return path }
        path.addLines(ride.route)
        return path
    }

    private func addRightElbow(to endX: CGFloat, in path: inout Path) {
        let ay = M.vehicleY
        let cornerY = ay - (theme == .gold ? 80 : 42)
        let dropY = ay - (theme == .gold ? 46 : 8)
        path.move(to: CGPoint(x: 233, y: ay))
        path.addLine(to: CGPoint(x: 233, y: dropY))
        path.addQuadCurve(to: CGPoint(x: 267, y: cornerY),
                          control: CGPoint(x: 233, y: cornerY))
        path.addLine(to: CGPoint(x: endX, y: cornerY))
    }

    private func addLeftElbow(to endX: CGFloat, in path: inout Path) {
        let ay = M.vehicleY
        path.move(to: CGPoint(x: 233, y: ay))
        path.addLine(to: CGPoint(x: 233, y: ay - 46))
        path.addQuadCurve(to: CGPoint(x: 199, y: ay - 80),
                          control: CGPoint(x: 233, y: ay - 80))
        path.addLine(to: CGPoint(x: endX, y: ay - 80))
    }

    @ViewBuilder
    private func routeLayer(_ ride: RoundFace.Ride) -> some View {
        let path = routePath(ride)
        if !path.isEmpty {
            if theme == .gold, let shadow = P.routeShadow {
                path.offsetBy(dx: 0, dy: M.routeShadowOffsetY)
                    .stroke(shadow,
                            style: StrokeStyle(lineWidth: M.routeShadowWidth,
                                               lineCap: .round, lineJoin: .round))
            }
            // 墨黑 10 px white at 80%; 暗金 9 px teal.
            path.stroke(P.route.opacity(P.routeOpacity),
                        style: StrokeStyle(lineWidth: M.routeWidth,
                                           lineCap: .round, lineJoin: .round))
        }
        if theme == .ink {
            // Travelled grey tail: 7 px, ay+14 … ay+26 below the dart.
            Path { tail in
                tail.move(to: CGPoint(x: 233, y: M.vehicleY + 14))
                tail.addLine(to: CGPoint(x: 233, y: M.vehicleY + 26))
            }
            .stroke(P.routeTail,
                    style: StrokeStyle(lineWidth: 7, lineCap: .round))
            positionDart
        } else {
            positionCursor
        }
    }

    /// 墨黑 current-position dart (gen.js `wRoute` cur path), 26×30 rounded
    /// dart in two passes: 7 px dark outline under, 2.5 px body over.
    private var positionDart: some View {
        Canvas { context, _ in
            let ax = 233.0
            let ay = M.vehicleY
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
            context.fill(dart, with: .color(P.arrowEdge))
            context.stroke(dart, with: .color(P.arrowEdge),
                           style: StrokeStyle(lineWidth: 7, lineJoin: .round))
            context.fill(dart, with: .color(P.arrow))
            context.stroke(dart, with: .color(P.arrow),
                           style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    /// 暗金 cursor (gen.js `wCursor`): 24×30 kite, #17242C, 3 px stroke.
    private var positionCursor: some View {
        Canvas { context, _ in
            let ax = 233.0
            let ay = M.vehicleY
            var cursor = Path()
            cursor.move(to: CGPoint(x: ax, y: ay - 17))
            cursor.addLine(to: CGPoint(x: ax + 12, y: ay + 13))
            cursor.addLine(to: CGPoint(x: ax, y: ay + 6))
            cursor.addLine(to: CGPoint(x: ax - 12, y: ay + 13))
            cursor.closeSubpath()
            context.fill(cursor, with: .color(P.arrow))
            context.stroke(cursor, with: .color(P.arrow),
                           style: StrokeStyle(lineWidth: 3, lineJoin: .round))
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    // MARK: Lane strip (墨黑 centre 233,84 · 暗金 233,196)

    private func laneStrip(_ ride: RoundFace.Ride) -> some View {
        Canvas { context, _ in
            let lanes = Array(ride.lanes.prefix(5))
            guard !lanes.isEmpty else { return }
            let startX = 233 - CGFloat(lanes.count - 1) * M.laneSpacing / 2
            for (index, turn) in lanes.enumerated() {
                let cx = startX + CGFloat(index) * M.laneSpacing
                let lit = laneLit(ride, index: index)
                if M.laneCells, lit {
                    let gold = theme == .gold
                    let cell = CGRect(x: cx - (gold ? 18 : 20),
                                      y: M.laneY - (gold ? 17 : 20),
                                      width: gold ? 36 : 40,
                                      height: gold ? 34 : 40)
                    context.fill(Path(roundedRect: cell, cornerRadius: gold ? 11 : 12),
                                 with: .color(P.chipFill))
                }
                drawLaneGlyph(laneKind(turn), cx: cx, cy: M.laneY, on: lit, in: &context)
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

    /// Lane glyph shapes from gen.js `laneGlyph`: 墨黑 stroke 6 with lit cells;
    /// 暗金 ×1.2 scale, stroke 4.5, teal / #C3CCCC, no cells.
    private func drawLaneGlyph(_ kind: ManeuverKind, cx: CGFloat, cy: CGFloat,
                               on: Bool, in context: inout GraphicsContext) {
        let color = on ? (theme == .gold ? P.text : P.route) : P.laneOff
        if theme == .gold {
            var ctx = context
            ctx.translateBy(x: cx, y: cy)
            ctx.scaleBy(x: 1.2, y: 1.2)
            let style = StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round)
            switch normalized(kind) {
            case .straight:
                var shaft = Path()
                shaft.move(to: CGPoint(x: 0, y: 11))
                shaft.addLine(to: CGPoint(x: 0, y: -7))
                ctx.stroke(shaft, with: .color(color), style: style)
                var head = Path()
                head.move(to: CGPoint(x: -5, y: -3))
                head.addLine(to: CGPoint(x: 0, y: -11))
                head.addLine(to: CGPoint(x: 5, y: -3))
                ctx.stroke(head, with: .color(color), style: style)
            case .left, .right:
                ctx.scaleBy(x: kind == .left ? 1 : -1, y: 1)
                var shaft = Path()
                shaft.move(to: CGPoint(x: 4, y: 11))
                shaft.addLine(to: CGPoint(x: 4, y: 1))
                shaft.addQuadCurve(to: CGPoint(x: -2, y: -5),
                                   control: CGPoint(x: 4, y: -5))
                shaft.addLine(to: CGPoint(x: -4, y: -5))
                ctx.stroke(shaft, with: .color(color), style: style)
                var head = Path()
                head.move(to: CGPoint(x: -3, y: -9))
                head.addLine(to: CGPoint(x: -10, y: -5))
                head.addLine(to: CGPoint(x: -3, y: -1))
                ctx.stroke(head, with: .color(color), style: style)
            default:
                break
            }
            return
        }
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

    // MARK: Maneuver + distance row (v4.0: 122 px condensed digits)

    /// Group centred on 233 at gen.js `wDistance` (wi 34/54 ×1.15, dw 48/char,
    /// uw 24, g1 14, g2 3); digit glyph height 88 matches the arrow; baseline
    /// 193 (墨黑) / 157 (暗金), glyph centre 149 / 113.
    @ViewBuilder
    private func distanceRow(_ ride: RoundFace.Ride) -> some View {
        if ride.status != .arrived,
           let symbol = ride.maneuverSymbol,
           !ride.distanceValue.isEmpty {
            let kind = normalized(maneuverKind(symbol))
            let sc: CGFloat = 1.15
            let iconWidth: CGFloat = (kind == .straight ? 34 : 54) * sc
            let digitWidth: CGFloat = 48
            let unitWidth: CGFloat = 24
            let gapIcon: CGFloat = 14
            let gapUnit: CGFloat = 3
            let numberWidth = CGFloat(ride.distanceValue.count) * digitWidth
            let total = iconWidth + gapIcon + numberWidth + gapUnit + unitWidth
            let x0 = 233 - total / 2
            let iconX = x0 + iconWidth / 2
            let numX = x0 + iconWidth + gapIcon
            let unitX = numX + numberWidth + gapUnit

            // Bahnschrift is unavailable on iOS; the system condensed face is
            // the sanctioned stand-in and is width-fitted to 48 px per digit.
            let digitFont = UIFont.systemFont(ofSize: 122, weight: .medium,
                                              width: .condensed)
            let natural = max(1, Self.textWidth(ride.distanceValue, font: digitFont))
            let unitFont = UIFont.systemFont(ofSize: 30, weight: .semibold)
            let unitTextWidth = Self.textWidth(ride.distanceUnit, font: unitFont)

            ZStack {
                maneuverIcon(kind)
                    .frame(width: iconWidth, height: 76)
                    .position(x: iconX, y: M.glyphCenterY)
                Text(ride.distanceValue)
                    .font(Font(digitFont))
                    .foregroundStyle(P.text)
                    .fixedSize()
                    .scaleEffect(x: numberWidth / natural, y: 1, anchor: .leading)
                    .position(x: numX + natural / 2, y: M.glyphCenterY)
                Text(ride.distanceUnit)
                    .font(Font(unitFont))
                    .foregroundStyle(P.dim)
                    .fixedSize()
                    .position(x: unitX + unitTextWidth / 2,
                              y: M.distanceBaseline - 10.5)
            }
        }
    }

    private static func textWidth(_ text: String, font: UIFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// Maneuver glyph from gen.js `maneuverGlyph` (shared by both themes):
    /// ×1.15, 13 px visual stroke, turn glyphs shifted −20·dir.
    private func maneuverIcon(_ kind: ManeuverKind) -> some View {
        Canvas { context, size in
            var ctx = context
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.scaleBy(x: 1.15, y: 1.15)
            let style = StrokeStyle(lineWidth: 13 / 1.15, lineCap: .round,
                                    lineJoin: .round)
            switch kind {
            case .straight:
                var shaft = Path()
                shaft.move(to: CGPoint(x: 0, y: 34))
                shaft.addLine(to: CGPoint(x: 0, y: -24))
                ctx.stroke(shaft, with: .color(P.route), style: style)
                var head = Path()
                head.move(to: CGPoint(x: -16, y: -6))
                head.addLine(to: CGPoint(x: 0, y: -30))
                head.addLine(to: CGPoint(x: 16, y: -6))
                ctx.stroke(head, with: .color(P.route), style: style)
            case .left, .right:
                let dir: CGFloat = kind == .left ? -1 : 1
                var turn = ctx
                turn.translateBy(x: -20 * dir, y: 0)
                var shaft = Path()
                shaft.move(to: CGPoint(x: 0, y: 34))
                shaft.addLine(to: CGPoint(x: 0, y: -6))
                shaft.addQuadCurve(to: CGPoint(x: 12 * dir, y: -18),
                                   control: CGPoint(x: 0, y: -18))
                shaft.addLine(to: CGPoint(x: 34 * dir, y: -18))
                turn.stroke(shaft, with: .color(P.route), style: style)
                var head = Path()
                head.move(to: CGPoint(x: 22 * dir, y: -32))
                head.addLine(to: CGPoint(x: 40 * dir, y: -18))
                head.addLine(to: CGPoint(x: 22 * dir, y: -4))
                turn.stroke(head, with: .color(P.route), style: style)
            default:
                break
            }
        }
    }

    // MARK: Rim progress arc, r 224 · 240° · 5 px

    /// 5 px round-cap arc hugging the rim: 240° ring (start 150° lower-left,
    /// clockwise through the top to 30° lower-right, 120° gap centred on the
    /// bottom). Track 18% white (墨黑) / 22% teal (暗金); the solid segment
    /// sweeps clockwise 150° → 150° + 240°·p. 暗金 adds the r 5.5 red cap dot.
    @ViewBuilder
    private func progressArc(_ ride: RoundFace.Ride) -> some View {
        let progress = CGFloat(min(1_000, max(0, ride.progressPermille))) / 1_000
        Canvas { context, _ in
            let radius: CGFloat = 224
            let start: CGFloat = 150
            let span: CGFloat = 240
            var track = Path()
            var trackFirst = true
            var degrees = start
            while degrees < start + span {
                appendArcPoint(&track, degrees: degrees, radius: radius,
                               first: &trackFirst)
                degrees += 2
            }
            appendArcPoint(&track, degrees: start + span, radius: radius,
                           first: &trackFirst)
            context.stroke(track, with: .color(P.arcTrack),
                           style: StrokeStyle(lineWidth: 5, lineCap: .round))

            let endAngle = start + span * progress
            if endAngle > start + 0.5 {
                var solid = Path()
                var solidFirst = true
                var solidDegrees = start
                while solidDegrees < endAngle {
                    appendArcPoint(&solid, degrees: solidDegrees, radius: radius,
                                   first: &solidFirst)
                    solidDegrees += 2
                }
                appendArcPoint(&solid, degrees: endAngle, radius: radius,
                               first: &solidFirst)
                context.stroke(solid, with: .color(P.arcSolid),
                               style: StrokeStyle(lineWidth: 5, lineCap: .round))
                if let dot = P.arcDot {
                    let radians = endAngle * .pi / 180
                    let center = CGPoint(x: 233 + radius * cos(radians),
                                         y: 233 + radius * sin(radians))
                    let rect = CGRect(x: center.x - 5.5, y: center.y - 5.5,
                                      width: 11, height: 11)
                    context.fill(Path(ellipseIn: rect), with: .color(dot))
                }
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

    // MARK: Signal disc (墨黑 72,178 · 暗金 72,210)

    /// ⌀60 translucent black face (42% / 21%) + 8 px state ring (red #B3271F /
    /// yellow #C79A2A / green #2F8F57) + 26 px white countdown on baseline
    /// cy+9.5. Only drawn while signal != 0.
    private func signalDisc(_ ride: RoundFace.Ride) -> some View {
        let ringColor: Color
        switch ride.signal {
        case .yellow: ringColor = P.signalYellow
        case .green: ringColor = P.signalGreen
        default: ringColor = P.red
        }
        return ZStack {
            Circle()
                .fill(P.signalFace)
                .frame(width: 60, height: 60)
            Circle()
                .stroke(ringColor, lineWidth: 8)
                .frame(width: 52, height: 52)
            if ride.signalCountdown > 0 {
                Text("\(ride.signalCountdown)")
                    .font(.system(size: 26, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .position(x: 30, y: 30.4)
            }
        }
        .frame(width: 60, height: 60)
        .position(x: 72, y: M.signalY)
    }

    /// Speed disc at (62, discY): ⌀60 face + r26×6 ring + 28 px digits.
    /// 墨黑 face 10% white, ring 16% white, over = 10% red face / 30% red ring;
    /// 暗金 face 62% white, ring 14% ink, over turns digits and ring red.
    private func speedDisc(_ ride: RoundFace.Ride) -> some View {
        let speeding = isSpeeding(ride)
        let digitColor: Color
        if theme == .gold {
            digitColor = speeding ? P.red : P.text
        } else {
            digitColor = P.text
        }
        return ZStack {
            Circle()
                .fill(speeding ? P.red.opacity(0.10) : P.speedFace)
                .frame(width: 60, height: 60)
            Circle()
                .stroke(speeding ? P.red.opacity(0.30) : P.speedRing, lineWidth: 6)
                .frame(width: 52, height: 52)
            Text("\(ride.speedKPH)")
                .font(.system(size: 28, weight: theme == .gold ? .semibold : .medium))
                .monospacedDigit()
                .foregroundStyle(digitColor)
        }
        .position(x: 62, y: M.discY)
    }

    /// Speed camera (电子眼) at gen.js `wCam` centre (330,240 / 330,292): solid
    /// CCTV bullet-cam silhouette, mirrored horizontally.
    private var cameraIcon: some View {
        Canvas { context, _ in
            var base = context
            base.translateBy(x: M.camera.x, y: M.camera.y)
            base.scaleBy(x: -1, y: 1)
            var tilted = base
            tilted.rotate(by: .degrees(30))
            tilted.scaleBy(x: 1.15, y: 1.15)
            tilted.fill(Path(roundedRect: CGRect(x: -14, y: -8, width: 28, height: 13),
                             cornerRadius: 2),
                        with: .color(P.text))
            tilted.fill(Path(roundedRect: CGRect(x: -14, y: 8, width: 18, height: 5),
                             cornerRadius: 2),
                        with: .color(P.text))
            var post = base
            post.scaleBy(x: 1.15, y: 1.15)
            post.fill(Path(roundedRect: CGRect(x: -17, y: 1, width: 5, height: 13),
                           cornerRadius: 1.5),
                      with: .color(P.text))
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
    }

    /// Speed-limit disc at (404, discY): ⌀60 face + 6 px dark-red ring +
    /// 26 px bold digits. 暗金 adds the 1 px cardEdge outline (gen.js `wLimit2`).
    private func limitDisc(_ ride: RoundFace.Ride) -> some View {
        ZStack {
            Circle()
                .fill(P.limitBg)
                .frame(width: 60, height: 60)
            if theme == .gold {
                Circle()
                    .stroke(P.zoneEdge, lineWidth: 1)
                    .frame(width: 60, height: 60)
            }
            Circle()
                .stroke(P.limitRing, lineWidth: 6)
                .frame(width: 52, height: 52)
            Text("\(ride.speedLimitKPH)")
                .font(.system(size: 26, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(P.limitText)
        }
        .position(x: 404, y: M.discY)
    }

    // MARK: Zone speed card (墨黑 233,398 · 暗金 233,400) · 240×64 rx18

    /// "均速 NN" + divider + "限速 NN" with 22 px labels and 28 px semibold
    /// digits on one baseline (cy+2, digits +3); progress bar 192×5 at cy+18.
    /// The limit number always keeps the primary ink; the average and bar go
    /// red when over the zone limit.
    private func zoneCard(_ ride: RoundFace.Ride) -> some View {
        let averageOver = ride.zoneLimitKPH > 0
            && ride.zoneAverageKPH > ride.zoneLimitKPH
        let progress = CGFloat(min(1_000, max(0, ride.zoneProgressPermille))) / 1_000
        let avgColor = averageOver ? P.red : P.green
        let labelFont = UIFont.systemFont(ofSize: 22)
        let digitFont = UIFont.systemFont(ofSize: 28, weight: .semibold)
        let avgText = "\(ride.zoneAverageKPH)"
        let limitText = "\(ride.zoneLimitKPH)"
        let labelLeft = Self.textWidth("均速 ", font: labelFont)
        let avgWidth = Self.textWidth(avgText, font: digitFont)
        let labelRight = Self.textWidth("限速 ", font: labelFont)
        let limitWidth = Self.textWidth(limitText, font: digitFont)
        return ZStack {
            RoundedRectangle(cornerRadius: 18).fill(P.zoneFill)
            RoundedRectangle(cornerRadius: 18).strokeBorder(P.zoneEdge, lineWidth: 1)
            Group {
                Text("均速 ")
                    .font(Font(labelFont))
                    .foregroundStyle(P.text)
                    .position(x: 102 - avgWidth - labelLeft / 2, y: 26.3)
                Text(avgText)
                    .font(Font(digitFont))
                    .foregroundStyle(avgColor)
                    .position(x: 102 - avgWidth / 2, y: 27.2)
                RoundedRectangle(cornerRadius: 1)
                    .fill(P.zoneDivider)
                    .frame(width: 2, height: 21)
                    .position(x: 120, y: 27.5)
                Text("限速 ")
                    .font(Font(labelFont))
                    .foregroundStyle(P.text)
                    .position(x: 138 + labelRight / 2, y: 26.3)
                Text(limitText)
                    .font(Font(digitFont))
                    .foregroundStyle(P.text)
                    .position(x: 138 + labelRight + limitWidth / 2, y: 27.2)
            }
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2.5).fill(P.barTrack)
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(averageOver ? P.red : P.green)
                    .frame(width: max(5, 192 * progress))
            }
            .frame(width: 192, height: 5)
            .position(x: 120, y: 52.5)
        }
        .frame(width: 240, height: 64)
        .position(x: 233, y: M.zoneY)
    }
}

// MARK: - Speed page (车速 · 墨黑 / 暗金)

/// The 车速 pages from 车速-墨黑 / 车速-暗金 gen.js: two rotating arc layers
/// (outer 16 s clockwise, inner 10 s counter-clockwise) over a tick ring, the
/// lamp block (加速蓝灯 + 距绿), and 196 px condensed speed digits. The value
/// itself comes from the display's own gyro/accelerometer fusion; the phone
/// preview only mirrors it.
struct SpeedFaceView: View {
    var theme: FaceTheme = .ink
    var speedKPH: Int = 45
    /// 距绿 value in g, e.g. -0.03; nil keeps the design mock.
    var gapG: Double? = nil

    private var gold: Bool { theme == .gold }

    private var dialTeal: Color { gold ? hex(0xC2A05C) : hex(0x2F6078) }
    private var dialGreen: Color { gold ? hex(0x3BA96E) : hex(0x3A6B40) }
    private var dialRed: Color { gold ? hex(0xB2544C) : hex(0xC2453C) }
    private var dialInk: Color { gold ? hex(0xECEDE9) : hex(0xF2F5F8) }
    private var dialAmber: Color { gold ? hex(0xC2A05C) : hex(0xD99A42) }
    private var midArc: Color {
        gold ? hex(0xECEDE9).opacity(0.85) : hex(0xF2F5F8).opacity(0.85)
    }
    private var lowArc: Color {
        gold ? hex(0x8B908C).opacity(0.75) : hex(0xF2F5F8).opacity(0.75)
    }
    private var trackRing: Color { Color.white.opacity(0.06) }
    private var tickInk: Color { Color.white.opacity(0.15) }
    private var lampFace: Color { Color.white.opacity(0.05) }
    private var lampDoring: Color {
        gold ? hex(0xC2A05C).opacity(0.65) : hex(0x2F6078).opacity(0.65)
    }

    private func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255,
              green: Double((v >> 8) & 0xFF) / 255,
              blue: Double(v & 0xFF) / 255)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, _ in
                drawBackground(context)
                drawTicks(context)
                drawRims(context, t: t)
                drawLamp(context)
                drawSpeed(context)
            }
        }
        .frame(width: 466, height: 466)
        .clipShape(Circle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("车速页")
        .accessibilityValue("\(speedKPH) 公里每小时")
    }

    // MARK: Layers

    private func drawBackground(_ context: GraphicsContext) {
        let rect = CGRect(x: 0, y: 0, width: 466, height: 466)
        if gold {
            context.fill(Path(ellipseIn: rect), with: .radialGradient(
                Gradient(colors: [hex(0x17191C), hex(0x0E1012)]),
                center: CGPoint(x: 233, y: 177),
                startRadius: 0, endRadius: 0.70 * 466))
            context.fill(Path(ellipseIn: rect), with: .radialGradient(
                Gradient(colors: [hex(0xC2A05C).opacity(0.06),
                                  hex(0xC2A05C).opacity(0)]),
                center: CGPoint(x: 0.38 * 466, y: 0.30 * 466),
                startRadius: 0, endRadius: 0.62 * 466))
        } else {
            // 墨黑纯黑底，无渐变、无光晕。
            context.fill(Path(ellipseIn: rect), with: .color(.black))
        }
    }

    private func drawTicks(_ context: GraphicsContext) {
        for a in stride(from: 0, to: 360, by: 10) {
            let major = a % 30 == 0
            let r0: CGFloat = major ? 196 : 199
            let p0 = polar(r0, CGFloat(a))
            let p1 = polar(206, CGFloat(a))
            var path = Path()
            path.move(to: p0)
            path.addLine(to: p1)
            context.stroke(path,
                           with: .color(tickInk.opacity(major ? 1 : 0.55)),
                           style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
    }

    private func drawRims(_ context: GraphicsContext, t: TimeInterval) {
        // Outer layer: 16 s per revolution, clockwise.
        var outer = context
        outer.translateBy(x: 233, y: 233)
        outer.rotate(by: .degrees(t.truncatingRemainder(dividingBy: 16) / 16 * 360))
        outer.translateBy(x: -233, y: -233)
        outer.stroke(circlePath(212),
                     with: .color(trackRing),
                     style: StrokeStyle(lineWidth: 7))
        strokeArc(outer, r: 212, from: 266, to: 48, color: dialTeal, width: 7)
        strokeArc(outer, r: 212, from: 56, to: 86, color: midArc, width: 7)
        strokeArc(outer, r: 212, from: 94, to: 124, color: dialRed, width: 7)
        strokeArc(outer, r: 212, from: 132, to: 150, color: dialTeal, width: 7)
        strokeArc(outer, r: 212, from: 192, to: 248, color: dialGreen, width: 7)
        let dot = polar(212, 266)
        outer.fill(Path(ellipseIn: CGRect(x: dot.x - 6, y: dot.y - 6,
                                          width: 12, height: 12)),
                   with: .color(gold ? .white : hex(0xF2F5F8)))
        let halo = CGRect(x: dot.x - 10, y: dot.y - 10, width: 20, height: 20)
        outer.stroke(Path(ellipseIn: halo),
                     with: .color(lampDoring),
                     style: StrokeStyle(lineWidth: 2))

        // Inner layer: 10 s per revolution, counter-clockwise.
        var inner = context
        inner.translateBy(x: 233, y: 233)
        inner.rotate(by: .degrees(-t.truncatingRemainder(dividingBy: 10) / 10 * 360))
        inner.translateBy(x: -233, y: -233)
        strokeArc(inner, r: 188, from: 295, to: 25, color: dialTeal, width: 5)
        strokeArc(inner, r: 188, from: 105, to: 140, color: dialGreen, width: 5)
        strokeArc(inner, r: 188, from: 200, to: 245, color: lowArc, width: 5)
    }

    private func drawLamp(_ context: GraphicsContext) {
        func disc(_ x: CGFloat, _ y: CGFloat, _ d: CGFloat, _ color: Color) {
            context.fill(Path(ellipseIn: CGRect(x: x - d / 2, y: y - d / 2,
                                                width: d, height: d)),
                         with: .color(color))
        }
        func ring(_ x: CGFloat, _ y: CGFloat, _ d: CGFloat, _ color: Color,
                  _ width: CGFloat) {
            context.stroke(Path(ellipseIn: CGRect(x: x - d / 2, y: y - d / 2,
                                                  width: d, height: d)),
                           with: .color(color),
                           style: StrokeStyle(lineWidth: width))
        }
        disc(178, 99, 30, lampFace)
        ring(178, 99, 29, dialTeal.opacity(0.80), 3)
        ring(178, 99, 19, dialTeal.opacity(0.40), 2)
        disc(178, 99, 10, dialGreen)

        context.draw(Text("加速蓝灯")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(dialTeal),
                     at: CGPoint(x: 200, y: 88), anchor: .leading)
        let gapText: String
        if let gapG {
            gapText = String(format: "距绿 %+.2fG", gapG)
        } else {
            gapText = "距绿 -0.03G"
        }
        context.draw(Text(gapText)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(dialAmber),
                     at: CGPoint(x: 200, y: 112.8), anchor: .leading)
    }

    private func drawSpeed(_ context: GraphicsContext) {
        let digitFont = UIFont.systemFont(ofSize: 196, weight: .bold,
                                          width: .condensed)
        context.draw(Text("\(speedKPH)")
                        .font(Font(digitFont))
                        .foregroundColor(dialInk),
                     at: CGPoint(x: 233, y: 255.4), anchor: .center)
        context.draw(Text("KM/H")
                        .font(.system(size: 17, weight: .semibold))
                        .tracking(5)
                        .foregroundColor(dialInk),
                     at: CGPoint(x: 236, y: 356), anchor: .center)

        context.stroke(circlePath(231.5),
                       with: .color(Color.white.opacity(0.06)),
                       style: StrokeStyle(lineWidth: 1))
    }

    // MARK: Geometry

    private func polar(_ r: CGFloat, _ deg: CGFloat) -> CGPoint {
        let a = deg * .pi / 180
        return CGPoint(x: 233 + r * cos(a), y: 233 + r * sin(a))
    }

    private func circlePath(_ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: 233 - r, y: 233 - r,
                               width: 2 * r, height: 2 * r))
    }

    private func strokeArc(_ context: GraphicsContext, r: CGFloat,
                           from a0: CGFloat, to a1: CGFloat,
                           color: Color, width: CGFloat) {
        var ctx = context
        let span = (a1 - a0).truncatingRemainder(dividingBy: 360)
        let total = span >= 0 ? span : span + 360
        var path = Path()
        var a: CGFloat = 0
        while a < total {
            let p = polar(r, a0 + a)
            if a == 0 { path.move(to: p) } else { path.addLine(to: p) }
            a += 2
        }
        path.addLine(to: polar(r, a0 + total))
        ctx.stroke(path, with: .color(color),
                   style: StrokeStyle(lineWidth: width,
                                      lineCap: .round, lineJoin: .round))
    }
}
