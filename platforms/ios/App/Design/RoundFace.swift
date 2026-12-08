import MotoNavigationCore
import SwiftUI

/// The fixed 466 × 466 face shared by the phone mirror and the DeviceStage texture.
/// `navStyle` is encoded as theme << 2 | layout, exactly as on the round display.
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

    enum NavigationTheme: Int, CaseIterable, Identifiable {
        case nightVoyage, morningMist, obsidianNight, neonVice

        var id: Int { rawValue }
        var title: String {
            switch self {
            case .nightVoyage: return "夜航"
            case .morningMist: return "晨雾"
            case .obsidianNight: return "玄夜"
            case .neonVice: return "霓虹街区"
            }
        }
    }

    enum NavigationLayout: Int, CaseIterable, Identifiable {
        case minimal, splitMap, hudArc, informationGrid

        var id: Int { rawValue }
        var title: String {
            switch self {
            case .minimal: return "01 夜航极简"
            case .splitMap: return "02 地图分屏"
            case .hudArc: return "03 HUD 光弧"
            case .informationGrid: return "04 栅格信息"
            }
        }
    }

    enum RideStatus: Equatable { case navigating, rerouting, offline, arrived }
    enum RideSignal: Equatable { case none, red, green, yellow }

    /// Rendering support only. No current route/BLE source populates this yet;
    /// the zero-value keeps zone UI hidden rather than inventing live telemetry.
    struct SpeedZone: Equatable {
        var inZone = false
        var remainingM: Double = 0
        var progress = 0.0
        var averageKPH = 0
        var limitKPH = 0
    }

    struct Ride: Equatable {
        var status: RideStatus
        var maneuverSymbol: String?
        var distanceValue: String
        var distanceUnit: String
        var progressPermille: Int
        var route: [CGPoint]
        var traffic: String
        var speedLimitKPH = 0
        var speedKPH = 0
        var remainingDurationS = 0
        var remainingDistanceM = 0.0
        var roadName = ""
        var instructionText = ""
        var lanes: [Int] = []
        var recommendedLane = -1
        var signal: RideSignal = .none
        var signalCountdown = 0
        var headingDeg = 0.0
        var mapRoads: [RoundFaceMapRoad] = []
        var mapBuildings: [RoundFaceMapBuilding] = []
        var speedZone = SpeedZone()

        var isSpeeding: Bool {
            speedLimitKPH > 0 && speedKPH > speedLimitKPH
        }
    }

    enum Content: Equatable {
        case lifecycle(Lifecycle)
        case ride(Ride)
    }

    var content: Content
    var navStyle = 0

    var navigationTheme: NavigationTheme {
        NavigationTheme(rawValue: (navStyle >> 2) & 3)!
    }
    var navigationLayout: NavigationLayout {
        NavigationLayout(rawValue: navStyle & 3)!
    }

    static func style(theme: NavigationTheme, layout: NavigationLayout) -> Int {
        (theme.rawValue << 2) | layout.rawValue
    }

    static let canvas: CGFloat = 466
    static let vehicle = CGPoint(x: 233, y: 242 * 466 / 360)
    static let pixelsPerMeter: Double = 0.44 * 466 / 360

    /// Deterministic sample data is restricted to settings thumbnails.
    static func preview(style: Int) -> RoundFace {
        let ride = Ride(
            status: .navigating,
            maneuverSymbol: "arrow.up",
            distanceValue: "300",
            distanceUnit: "m",
            progressPermille: 420,
            route: [
                vehicle,
                CGPoint(x: 238, y: 270),
                CGPoint(x: 246, y: 220),
                CGPoint(x: 238, y: 155),
                CGPoint(x: 233, y: 88),
            ],
            traffic: "free_flow",
            speedLimitKPH: 60,
            speedKPH: 45,
            remainingDurationS: 720,
            remainingDistanceM: 4_200,
            roadName: "科技路",
            instructionText: "科技路 · 直行",
            lanes: [1, 3, 5],
            recommendedLane: 1,
            signal: .red,
            signalCountdown: 23
        )
        return RoundFace(content: .ride(ride), navStyle: style)
    }
}

struct RoundFaceMapRoad: Equatable {
    let kind: String
    let name: String
    let points: [CGPoint]
}

struct RoundFaceMapBuilding: Equatable {
    let points: [CGPoint]
}

// MARK: - App state

extension RoundFace {
    @MainActor
    static func current(for model: AppModel) -> RoundFace {
        if model.isNavigationActive {
            let snapshot = model.navigation
            switch snapshot.stateName {
            case "navigating", "rerouting", "arrived":
                let riderOrigin = riderOrigin(snapshot)
                var ride = ride(
                    from: snapshot,
                    fallbackRoadName: riderOrigin.flatMap {
                        model.surroundingMap.nearestRoadName(around: $0)
                    }
                )
                if model.isDemoActive {
                    applyDemoGuidance(to: &ride, snapshot: snapshot)
                }
                if let scene = model.surroundingMap.currentScene {
                    ride.mapRoads = projectedRoads(scene, snapshot: snapshot)
                    ride.mapBuildings = projectedBuildings(scene, snapshot: snapshot)
                }
                return RoundFace(content: .ride(ride), navStyle: model.displayNavStyle)
            default:
                return RoundFace(content: .lifecycle(.planning), navStyle: model.displayNavStyle)
            }
        }
        switch model.device.connection {
        case .connected:
            return RoundFace(
                content: .lifecycle(model.deviceReady ? .ready : .connected),
                navStyle: model.displayNavStyle
            )
        case .connecting:
            return RoundFace(content: .lifecycle(.connecting), navStyle: model.displayNavStyle)
        case .idle, .scanning, .failed, .bluetoothUnavailable:
            return RoundFace(content: .lifecycle(.phoneOffline), navStyle: model.displayNavStyle)
        }
    }

    private static func ride(
        from snapshot: MotoNavCoreSnapshot,
        fallbackRoadName: String? = nil
    ) -> Ride {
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
            route: projectedRoute(snapshot),
            traffic: snapshot.trafficName,
            speedLimitKPH: Int(snapshot.speedLimitKPH),
            speedKPH: Int((snapshot.speedMPS * 3.6).rounded()),
            remainingDurationS: Int(snapshot.remainingDurationS),
            remainingDistanceM: max(0, snapshot.remainingDistanceM),
            roadName: snapshot.roadName.isEmpty ? (fallbackRoadName ?? "") : snapshot.roadName,
            instructionText: snapshot.instructionText,
            headingDeg: snapshot.headingDeg.isFinite ? snapshot.headingDeg : 0
        )
    }

    private static func riderOrigin(_ snapshot: MotoNavCoreSnapshot) -> OfflineMapPointE6? {
        guard snapshot.hasRouteView else { return nil }
        let latitude = snapshot.routeViewOriginLatitudeDeg
        let longitude = snapshot.routeViewOriginLongitudeDeg
        guard latitude.isFinite, longitude.isFinite,
              (-85.0 ... 85.0).contains(latitude), (-180.0 ... 180.0).contains(longitude),
              abs(latitude) > 0.000_1, abs(longitude) > 0.000_1
        else { return nil }
        return OfflineMapPointE6(
            latitudeE6: Int32((latitude * 1_000_000).rounded()),
            longitudeE6: Int32((longitude * 1_000_000).rounded())
        )
    }

    private static func applyDemoGuidance(to ride: inout Ride, snapshot: MotoNavCoreSnapshot) {
        guard ride.status == .navigating || ride.status == .rerouting else { return }
        ride.lanes = [1, 2, 3, 4, 5]
        let type = snapshot.maneuverTypeName
        if type.contains("left") || type.contains("uturn") {
            ride.recommendedLane = 0
        } else if type.contains("right") {
            ride.recommendedLane = 4
        } else {
            ride.recommendedLane = 2
        }
        guard snapshot.hasNextManeuver, snapshot.distanceToManeuverM <= 160 else { return }
        let phase = Int(snapshot.nowMs % 14_000)
        let red = phase < 8_000
        let half = red ? phase : phase - 8_000
        ride.signal = red ? .red : .green
        ride.signalCountdown = max(1, (8_000 - half + 999) / 1_000)
    }

    private static func projectedRoute(_ snapshot: MotoNavCoreSnapshot) -> [CGPoint] {
        guard snapshot.hasRouteView, snapshot.routeViewPoints.count >= 2 else { return [] }
        let project = projector(
            originLatitude: snapshot.routeViewOriginLatitudeDeg,
            originLongitude: snapshot.routeViewOriginLongitudeDeg,
            headingDeg: snapshot.headingDeg
        )
        return snapshot.routeViewPoints.map {
            project($0.longitudeDeg, $0.latitudeDeg)
        }
    }

    private static func projectedRoads(
        _ scene: OfflineMapSceneWindow,
        snapshot: MotoNavCoreSnapshot
    ) -> [RoundFaceMapRoad] {
        let anchor = riderOrigin(snapshot) ?? scene.origin
        let project = projector(
            originLatitude: Double(anchor.latitudeE6) / 1_000_000,
            originLongitude: Double(anchor.longitudeE6) / 1_000_000,
            headingDeg: snapshot.headingDeg
        )
        return scene.roads.map { road in
            RoundFaceMapRoad(
                kind: road.roadClass,
                name: road.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                points: road.points.map {
                    project(Double($0.longitudeE6) / 1_000_000, Double($0.latitudeE6) / 1_000_000)
                }
            )
        }
    }

    private static func projectedBuildings(
        _ scene: OfflineMapSceneWindow,
        snapshot: MotoNavCoreSnapshot
    ) -> [RoundFaceMapBuilding] {
        let anchor = riderOrigin(snapshot) ?? scene.origin
        let project = projector(
            originLatitude: Double(anchor.latitudeE6) / 1_000_000,
            originLongitude: Double(anchor.longitudeE6) / 1_000_000,
            headingDeg: snapshot.headingDeg
        )
        return scene.buildings.map { building in
            RoundFaceMapBuilding(points: building.points.map {
                project(Double($0.longitudeE6) / 1_000_000, Double($0.latitudeE6) / 1_000_000)
            })
        }
    }

    private static func projector(
        originLatitude: Double,
        originLongitude: Double,
        headingDeg: Double
    ) -> (Double, Double) -> CGPoint {
        let metersPerDegree = Double.pi / 180 * 6_378_137.0
        let longitudeScale = cos(originLatitude * .pi / 180) * metersPerDegree * pixelsPerMeter
        let latitudeScale = metersPerDegree * pixelsPerMeter
        let heading = (headingDeg.isFinite ? headingDeg : 0) * .pi / 180
        let sinHeading = sin(heading)
        let cosHeading = cos(heading)
        return { longitude, latitude in
            let east = (longitude - originLongitude) * longitudeScale
            let north = (latitude - originLatitude) * latitudeScale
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

// MARK: - Scaling

struct RoundFaceView: View {
    let face: RoundFace

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            RoundFaceCanvas(face: face)
                .scaleEffect(side / RoundFace.canvas, anchor: .center)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(Circle())
        .environment(\.colorScheme, face.navigationTheme == .morningMist ? .light : .dark)
    }
}

// MARK: - Palette

private func faceColor(_ hex: UInt32, opacity: Double = 1) -> Color {
    Color(
        red: Double((hex >> 16) & 0xFF) / 255,
        green: Double((hex >> 8) & 0xFF) / 255,
        blue: Double(hex & 0xFF) / 255
    ).opacity(opacity)
}

fileprivate struct RoundFacePalette {
    let center: Color
    let edge: Color
    let mapSurface: Color
    let road: Color
    let roadDetail: Color
    let route: Color
    let routeCasing: Color
    let ink: Color
    let secondary: Color
    let inactiveLane: Color
    let card: Color
    let cardBorder: Color
    let divider: Color
    let detail: Color
    let clock: Color
    let isLight: Bool

    var speedRed: Color { faceColor(isLight ? 0xE03131 : 0xFF453A) }
    var limitRed: Color { faceColor(isLight ? 0xE03131 : 0xFF3B30) }

    init(theme: RoundFace.NavigationTheme) {
        switch theme {
        case .nightVoyage, .obsidianNight:
            center = theme == .obsidianNight ? .black : faceColor(0x14202B)
            edge = theme == .obsidianNight ? .black : faceColor(0x05080C)
            mapSurface = theme == .obsidianNight ? .black : faceColor(0x0C141C)
            road = faceColor(0x172230)
            roadDetail = faceColor(0x22303E)
            route = faceColor(0x2FE3A0)
            routeCasing = faceColor(0x143D30)
            ink = faceColor(0xF7FAFC)
            secondary = faceColor(0x77828F)
            inactiveLane = faceColor(0x46525F)
            card = .white.opacity(0.06)
            cardBorder = .white.opacity(0.09)
            divider = .white.opacity(0.08)
            detail = route
            clock = faceColor(0x8B97A6)
            isLight = false
        case .morningMist:
            center = .white
            edge = faceColor(0xE9EEF5)
            mapSurface = faceColor(0xFBFDFF)
            road = faceColor(0xDCE4EE)
            roadDetail = faceColor(0xC7D2DF)
            route = faceColor(0x0E9E6C)
            routeCasing = .white
            ink = faceColor(0x17212C)
            secondary = faceColor(0x7A8694)
            inactiveLane = faceColor(0xA9B4C2)
            card = .white.opacity(0.95)
            cardBorder = faceColor(0xE3E9F1)
            divider = faceColor(0xE8EDF3)
            detail = route
            clock = faceColor(0x6E7A8B)
            isLight = true
        case .neonVice:
            center = faceColor(0x1C0E30)
            edge = faceColor(0x060109)
            mapSurface = faceColor(0x120821)
            road = faceColor(0x241436)
            roadDetail = faceColor(0x33204A)
            route = faceColor(0xFF3D9A)
            routeCasing = faceColor(0x4A1233)
            ink = faceColor(0xF7FAFC)
            secondary = faceColor(0xA79BB8)
            inactiveLane = faceColor(0x6A5680)
            card = faceColor(0xFF3D9A, opacity: 0.12)
            cardBorder = faceColor(0xFF3D9A, opacity: 0.24)
            divider = faceColor(0xFF3D9A, opacity: 0.14)
            detail = faceColor(0x2BE4FF)
            clock = faceColor(0xFFD23F)
            isLight = false
        }
    }
}

// MARK: - Face and layouts

struct RoundFaceCanvas: View {
    let face: RoundFace

    private var palette: RoundFacePalette {
        RoundFacePalette(theme: face.navigationTheme)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            background
            switch face.content {
            case let .lifecycle(lifecycle):
                lifecycleLayer(lifecycle)
            case let .ride(ride):
                switch face.navigationLayout {
                case .minimal: minimalLayout(ride)
                case .splitMap: splitMapLayout(ride)
                case .hudArc: hudLayout(ride)
                case .informationGrid: gridLayout(ride)
                }
            }
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
        .clipShape(Circle())
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
    }

    @ViewBuilder private var background: some View {
        if face.navigationTheme == .obsidianNight {
            Circle().fill(.black)
        } else {
            Circle().fill(
                RadialGradient(
                    colors: [palette.center, palette.edge],
                    center: UnitPoint(x: 0.5, y: 0.38),
                    startRadius: 8,
                    endRadius: 350
                )
            )
        }
    }

    // MARK: Lifecycle

    private func lifecycleLayer(_ lifecycle: RoundFace.Lifecycle) -> some View {
        ZStack(alignment: .topLeading) {
            Text("roundDisplay")
                .font(.system(size: 15))
                .tracking(0.3)
                .foregroundStyle(palette.secondary)
                .position(x: 233, y: 65)
            RoundFaceLifecycleGlyph(lifecycle: lifecycle, palette: palette)
                .frame(width: 194, height: 194)
                .position(x: 233, y: 194)
            Text(lifecycle.title)
                .font(.system(size: 28))
                .tracking(0.6)
                .foregroundStyle(lifecycle == .connected ? palette.route : palette.ink)
                .position(x: 233, y: 296)
            Text(lifecycle.subtitle)
                .font(.system(size: 16))
                .foregroundStyle(lifecycle == .connected ? palette.route : palette.secondary)
                .position(x: 233, y: 339)
        }
    }

    // MARK: 01 夜航极简

    private func minimalLayout(_ ride: RoundFace.Ride) -> some View {
        ZStack(alignment: .topLeading) {
            map(ride)
            laneStrip(ride, width: 170, height: 56, iconSize: 42, center: CGPoint(x: 233, y: 102))
            compass(ride, center: CGPoint(x: 372, y: 146))
            remainingPill(ride, center: CGPoint(x: 233, y: 162))
            signalPill(ride, size: CGSize(width: 118, height: 40), center: CGPoint(x: 207, y: 216))
            speedLimit(ride, radius: 34, center: CGPoint(x: 96, y: 236))
            if ride.maneuverSymbol != nil {
                arrow(ride, size: 64, center: CGPoint(x: 290, y: 216))
                distance(ride, size: 19, width: 112, center: CGPoint(x: 208, y: 257), alignment: .trailing)
            }
            roadLabel(ride, leading: 350, y: 298)
            Group {
                speedNumber(ride, size: 84, center: CGPoint(x: 233, y: 326))
                speedUnit(center: CGPoint(x: 233, y: 383), size: 15)
                if ride.isSpeeding {
                    warningLabel(center: CGPoint(x: 96, y: ride.speedZone.inZone ? 276 : 293))
                }
                if ride.speedZone.inZone {
                    zoneCard(ride, center: CGPoint(x: 97, y: ride.isSpeeding ? 324 : 300))
                }
                rideStatus(ride, center: CGPoint(x: 233, y: 420))
            }
        }
    }

    // MARK: 02 地图分屏

    private func splitMapLayout(_ ride: RoundFace.Ride) -> some View {
        ZStack(alignment: .topLeading) {
            map(ride)
            card(width: 186, height: 68, radius: 24, center: CGPoint(x: 233, y: 84))
            if ride.maneuverSymbol != nil {
                arrow(ride, size: 48, center: CGPoint(x: 170, y: 84))
                distance(ride, size: 22, width: 112, center: CGPoint(x: 256, y: 78), alignment: .leading)
                Text(guidanceSubtitle(ride))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 116, alignment: .leading)
                    .position(x: 258, y: 101)
            }
            compass(ride, center: CGPoint(x: 372, y: 150))
            signalPill(ride, size: CGSize(width: 120, height: 44), center: CGPoint(x: 124, y: 202))
            roadLabel(ride, leading: 247, y: 194)
            card(width: 294, height: 128, radius: 28, center: CGPoint(x: 233, y: 328))
            Group {
                laneStrip(
                    ride, width: 176, height: 40, iconSize: 25,
                    center: CGPoint(x: 233, y: 292), showsBackground: false
                )
                divider(width: 250, center: CGPoint(x: 233, y: 316))
                divider(width: 56, center: CGPoint(x: 187, y: 354), vertical: true)
                divider(width: 56, center: CGPoint(x: 288, y: 354), vertical: true)
                speedNumber(ride, size: 46, center: CGPoint(x: 140, y: 349))
                speedUnit(center: CGPoint(x: 140, y: 379), size: 11)
                speedLimit(ride, radius: 23, center: CGPoint(x: 326, y: 352))
                if ride.speedZone.inZone {
                    compactZone(ride, width: 88, center: CGPoint(x: 233, y: 354))
                } else {
                    remainingColumn(ride, center: CGPoint(x: 233, y: 352), valueSize: 17)
                }
                if ride.isSpeeding {
                    warningLabel(center: CGPoint(x: 326, y: 296), compact: true)
                }
                rideStatus(ride, center: CGPoint(x: 233, y: 422))
            }
        }
    }

    // MARK: 03 HUD 光弧

    private func hudLayout(_ ride: RoundFace.Ride) -> some View {
        ZStack(alignment: .topLeading) {
            map(ride)
            Circle()
                .stroke(palette.roadDetail, style: StrokeStyle(lineWidth: 3, dash: [3, 54.1]))
                .frame(width: 436, height: 436)
                .position(x: 233, y: 233)
            ArcShape(startDegrees: 230, sweepDegrees: 80)
                .stroke(palette.route.opacity(0.30), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 440, height: 440)
                .position(x: 233, y: 233)
            ArcShape(startDegrees: 230, sweepDegrees: 80 * Double(ride.progressPermille) / 1_000)
                .stroke(palette.route.opacity(0.8), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 440, height: 440)
                .position(x: 233, y: 233)
            compass(ride, center: CGPoint(x: 98, y: 94))
            if ride.maneuverSymbol != nil {
                arrow(ride, size: 56, center: CGPoint(x: 233, y: 82))
                distance(ride, size: 20, width: 100, center: CGPoint(x: 313, y: 83), alignment: .leading)
            }
            laneStrip(
                ride, width: 112, height: 48, iconSize: 32,
                center: CGPoint(x: 233, y: 121), showsBackground: false,
                recommendationUnderline: true
            )
            if ride.speedZone.inZone {
                compactZone(ride, width: 96, center: CGPoint(x: 353, y: 168), showsCard: true)
            } else {
                remainingPill(ride, center: CGPoint(x: 353, y: 166), expanded: true)
            }
            Group {
                speedLimit(ride, radius: 33, center: CGPoint(x: 94, y: 244))
                signalPill(ride, size: CGSize(width: 118, height: 40), center: CGPoint(x: 111, y: 312))
                roadLabel(ride, leading: 340, y: 260)
                speedNumber(ride, size: 78, center: CGPoint(x: 233, y: 313))
                speedUnit(center: CGPoint(x: 233, y: 374), size: 14)
                if ride.isSpeeding {
                    warningLabel(center: CGPoint(x: 283, y: 366), compact: true)
                }
                rideStatus(ride, center: CGPoint(x: 233, y: 416))
            }
        }
    }

    // MARK: 04 栅格信息

    private func gridLayout(_ ride: RoundFace.Ride) -> some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .fill(palette.mapSurface)
                .frame(width: 192, height: 192)
                .position(x: 233, y: 226)
            map(ride)
            Circle()
                .stroke(palette.cardBorder, lineWidth: 2)
                .frame(width: 192, height: 192)
                .position(x: 233, y: 226)
            laneStrip(ride, width: 210, height: 48, iconSize: 40, center: CGPoint(x: 233, y: 86))
            compass(ride, center: CGPoint(x: 74, y: 84))
            if ride.maneuverSymbol != nil {
                arrow(ride, size: 60, center: CGPoint(x: 76, y: 237))
                distance(ride, size: 17, width: 106, center: CGPoint(x: 76, y: 274), alignment: .center)
            }
            signalPill(ride, size: CGSize(width: 110, height: 40), center: CGPoint(x: 395, y: 188))
            Group {
                divider(width: 62, center: CGPoint(x: 180, y: 361), vertical: true)
                divider(width: 62, center: CGPoint(x: 286, y: 361), vertical: true)
                Text("限速")
                    .font(.system(size: 10))
                    .tracking(1)
                    .foregroundStyle(palette.secondary)
                    .position(x: 121, y: 334)
                speedLimit(ride, radius: 21, center: CGPoint(x: 121, y: 364))
                Text(ride.isSpeeding ? "超速" : "车速")
                    .font(.system(size: 10, weight: ride.isSpeeding ? .semibold : .regular))
                    .tracking(1)
                    .foregroundStyle(ride.isSpeeding ? palette.speedRed : palette.secondary)
                    .position(x: 233, y: 334)
                speedNumber(ride, size: 42, center: CGPoint(x: 233, y: 360))
                speedUnit(center: CGPoint(x: 233, y: 390), size: 10)
                if ride.speedZone.inZone {
                    compactZone(ride, width: 92, center: CGPoint(x: 345, y: 360))
                } else {
                    remainingColumn(ride, center: CGPoint(x: 345, y: 358), valueSize: 19)
                }
                rideStatus(ride, center: CGPoint(x: 233, y: 423))
            }
        }
    }

    private func map(_ ride: RoundFace.Ride) -> some View {
        RoundFaceMapView(
            ride: ride,
            layout: face.navigationLayout,
            palette: palette
        )
    }

    // MARK: Shared widgets

    private func card(
        width: CGFloat,
        height: CGFloat,
        radius: CGFloat,
        center: CGPoint
    ) -> some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(palette.card)
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(palette.cardBorder, lineWidth: 1))
            .frame(width: width, height: height)
            .shadow(color: palette.isLight ? .black.opacity(0.07) : .clear, radius: 8, y: 5)
            .position(center)
    }

    private func divider(width: CGFloat, center: CGPoint, vertical: Bool = false) -> some View {
        Capsule()
            .fill(palette.divider)
            .frame(width: vertical ? 1 : width, height: vertical ? width : 1)
            .position(center)
    }

    private func laneStrip(
        _ ride: RoundFace.Ride,
        width: CGFloat,
        height: CGFloat,
        iconSize: CGFloat,
        center: CGPoint,
        showsBackground: Bool = true,
        recommendationUnderline: Bool = false
    ) -> some View {
        let lanes = Array(ride.lanes.prefix(5))
        let spacing = lanes.count > 1
            ? max(4, (width - CGFloat(lanes.count) * iconSize - 24) / CGFloat(lanes.count - 1))
            : 0
        return HStack(spacing: spacing) {
            ForEach(Array(lanes.enumerated()), id: \.offset) { index, turn in
                VStack(spacing: 2) {
                    RoundFaceArrow(
                        symbol: laneSymbol(turn),
                        color: index == ride.recommendedLane ? palette.route : palette.inactiveLane,
                        strokeWidth: 6
                    )
                    .frame(width: iconSize, height: iconSize)
                    if recommendationUnderline {
                        Capsule()
                            .fill(index == ride.recommendedLane ? palette.route : .clear)
                            .frame(width: iconSize * 0.85, height: 3)
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .background {
            if showsBackground {
                RoundedRectangle(cornerRadius: height / 2)
                    .fill(palette.card)
                    .overlay(
                        RoundedRectangle(cornerRadius: height / 2)
                            .stroke(palette.cardBorder, lineWidth: 1)
                    )
            }
        }
        .position(center)
        .accessibilityHidden(true)
    }

    private func laneSymbol(_ turn: Int) -> String {
        switch turn {
        case 1: return "arrow.turn.up.left"
        case 2: return "arrow.up.left"
        case 4: return "arrow.up.right"
        case 5: return "arrow.turn.up.right"
        default: return "arrow.up"
        }
    }

    private func arrow(_ ride: RoundFace.Ride, size: CGFloat, center: CGPoint) -> some View {
        RoundFaceArrow(symbol: ride.maneuverSymbol, color: palette.route, strokeWidth: 10)
            .frame(width: size, height: size)
            .shadow(color: palette.isLight ? .clear : palette.route.opacity(0.30), radius: 7)
            .position(center)
    }

    private func distance(
        _ ride: RoundFace.Ride,
        size: CGFloat,
        width: CGFloat,
        center: CGPoint,
        alignment: Alignment
    ) -> some View {
        Text(distanceText(ride))
            .font(.system(size: size, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(palette.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: width, alignment: alignment)
            .position(center)
    }

    private func distanceText(_ ride: RoundFace.Ride) -> String {
        if ride.status == .arrived { return "已到达" }
        guard !ride.distanceValue.isEmpty else { return "" }
        return "\(ride.distanceValue) \(ride.distanceUnit)"
    }

    private func guidanceSubtitle(_ ride: RoundFace.Ride) -> String {
        if !ride.instructionText.isEmpty { return ride.instructionText }
        let direction: String
        switch ride.maneuverSymbol {
        case "arrow.turn.up.left", "arrow.turn.down.left", "arrow.up.left": direction = "左转"
        case "arrow.turn.up.right", "arrow.turn.down.right", "arrow.up.right": direction = "右转"
        case "arrow.uturn.down": direction = "掉头"
        case "flag.checkered": direction = "到达"
        default: direction = "直行"
        }
        return ride.roadName.isEmpty ? direction : "\(ride.roadName) · \(direction)"
    }

    private func roadLabel(_ ride: RoundFace.Ride, leading: CGFloat, y: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Circle().fill(palette.detail).frame(width: 5, height: 5).position(x: leading, y: y - 2)
            Text(ride.roadName.isEmpty ? "导航中" : ride.roadName)
                .font(.system(size: 12))
                .tracking(0.5)
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(width: 92, alignment: .leading)
                .position(x: leading + 54, y: y)
        }
    }

    private func compass(_ ride: RoundFace.Ride, center: CGPoint) -> some View {
        ZStack {
            Circle().fill(palette.card)
            Circle().stroke(palette.cardBorder, lineWidth: 1)
            Text("N")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.detail)
            Path { path in
                path.move(to: CGPoint(x: 0, y: -8))
                path.addLine(to: CGPoint(x: 3, y: 5))
                path.addLine(to: CGPoint(x: 0, y: 2))
                path.addLine(to: CGPoint(x: -3, y: 5))
                path.closeSubpath()
            }
            .fill(palette.detail.opacity(0.45))
            .rotationEffect(.degrees(-ride.headingDeg))
            .offset(y: 11)
        }
        .frame(width: 26, height: 26)
        .position(center)
    }

    private func remainingPill(
        _ ride: RoundFace.Ride,
        center: CGPoint,
        expanded: Bool = false
    ) -> some View {
        HStack(spacing: expanded ? 4 : 8) {
            if !expanded {
                Image(systemName: "clock")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.clock)
            }
            VStack(spacing: 2) {
                if expanded {
                    Text("剩余").font(.system(size: 10)).foregroundStyle(palette.secondary)
                }
                Text(remainingText(ride))
                    .font(.system(size: expanded ? 15 : 13, weight: expanded ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(width: expanded ? 90 : 122, height: expanded ? 52 : 32)
        .background {
            RoundedRectangle(cornerRadius: expanded ? 16 : 16)
                .fill(palette.card)
                .overlay(
                    RoundedRectangle(cornerRadius: expanded ? 16 : 16)
                        .stroke(palette.cardBorder, lineWidth: palette.isLight ? 1 : 0)
                )
        }
        .position(center)
    }

    private func remainingColumn(
        _ ride: RoundFace.Ride,
        center: CGPoint,
        valueSize: CGFloat
    ) -> some View {
        VStack(spacing: 8) {
            Text("剩余").font(.system(size: 10)).tracking(1).foregroundStyle(palette.secondary)
            Text(remainingText(ride))
                .font(.system(size: valueSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(width: 94)
        .position(center)
    }

    private func remainingText(_ ride: RoundFace.Ride) -> String {
        guard ride.remainingDurationS > 0 else { return "--" }
        let minutes = max(1, (ride.remainingDurationS + 30) / 60)
        if minutes >= 60 {
            return String(format: "%d时%02d分", minutes / 60, minutes % 60)
        }
        return "\(minutes) 分钟"
    }

    private func signalPill(
        _ ride: RoundFace.Ride,
        size: CGSize,
        center: CGPoint
    ) -> some View {
        Group {
            if ride.signal != .none {
                HStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Circle().fill(lampColor(.red, active: ride.signal)).frame(width: 10, height: 10)
                        Circle().fill(lampColor(.yellow, active: ride.signal)).frame(width: 10, height: 10)
                        Circle().fill(lampColor(.green, active: ride.signal)).frame(width: 10, height: 10)
                    }
                    Text(ride.signalCountdown > 0 ? "\(ride.signalCountdown)s" : "—")
                        .font(.system(size: 16, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.ink)
                }
                .frame(width: size.width, height: size.height)
                .background {
                    Capsule().fill(palette.card)
                        .overlay(Capsule().stroke(palette.cardBorder, lineWidth: palette.isLight ? 1 : 0))
                }
                .position(center)
            }
        }
    }

    private func lampColor(_ lamp: RoundFace.RideSignal, active: RoundFace.RideSignal) -> Color {
        let isActive = lamp == active
        if palette.isLight && !isActive { return faceColor(0xD5DCE5) }
        switch lamp {
        case .red: return faceColor(isActive ? 0xFF453A : 0x542B2B)
        case .yellow: return faceColor(isActive ? 0xFFD23F : 0x5C4A21)
        case .green: return faceColor(isActive ? 0x2FE3A0 : 0x1E3A2E)
        case .none: return .clear
        }
    }

    private func speedLimit(
        _ ride: RoundFace.Ride,
        radius: CGFloat,
        center: CGPoint
    ) -> some View {
        Group {
            if ride.speedLimitKPH > 0 {
                ZStack {
                    if ride.isSpeeding {
                        Circle()
                            .stroke(palette.speedRed.opacity(palette.isLight ? 0.18 : 0.22), lineWidth: 7)
                            .frame(width: (radius + 8) * 2, height: (radius + 8) * 2)
                    }
                    Circle().fill(.white)
                    Circle().stroke(palette.limitRed, lineWidth: max(5, radius * 0.235))
                    Text("\(ride.speedLimitKPH)")
                        .font(.system(size: radius * 0.88, weight: .bold))
                        .monospacedDigit()
                        .minimumScaleFactor(0.65)
                        .foregroundStyle(faceColor(0x101418))
                }
                .frame(width: radius * 2, height: radius * 2)
                .position(center)
            }
        }
    }

    private func speedNumber(_ ride: RoundFace.Ride, size: CGFloat, center: CGPoint) -> some View {
        Text("\(ride.speedKPH)")
            .font(.system(size: size, weight: .semibold))
            .monospacedDigit()
            .tracking(0.5)
            .foregroundStyle(ride.isSpeeding ? palette.speedRed : palette.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .position(center)
    }

    private func speedUnit(center: CGPoint, size: CGFloat) -> some View {
        Text("km/h")
            .font(.system(size: size))
            .tracking(size / 6)
            .foregroundStyle(palette.secondary)
            .position(center)
    }

    private func warningLabel(center: CGPoint, compact: Bool = false) -> some View {
        Text("超速")
            .font(.system(size: compact ? 10 : 11, weight: .semibold))
            .tracking(compact ? 1 : 1.5)
            .foregroundStyle(palette.speedRed)
            .frame(width: compact ? 44 : 48, height: compact ? 20 : 22)
            .background {
                Capsule().fill(palette.speedRed.opacity(0.16))
                    .overlay(Capsule().stroke(palette.speedRed.opacity(0.40), lineWidth: 1))
            }
            .position(center)
    }

    private func zoneCard(_ ride: RoundFace.Ride, center: CGPoint) -> some View {
        compactZone(ride, width: 128, center: center, showsCard: true, large: true)
    }

    private func compactZone(
        _ ride: RoundFace.Ride,
        width: CGFloat,
        center: CGPoint,
        showsCard: Bool = false,
        large: Bool = false
    ) -> some View {
        let zone = ride.speedZone
        let limit = zone.limitKPH > 0 ? zone.limitKPH : ride.speedLimitKPH
        let averageOver = limit > 0 && zone.averageKPH > limit
        return VStack(spacing: large ? 5 : 4) {
            HStack {
                Text("区间测速")
                Spacer(minLength: 2)
                Text("剩 \(zoneDistance(zone.remainingM))")
            }
            .font(.system(size: large ? 10 : 9))
            .foregroundStyle(palette.secondary)
            HStack(spacing: 3) {
                Text("\(zone.averageKPH)")
                    .font(.system(size: large ? 16 : 14, weight: .semibold))
                    .foregroundStyle(averageOver ? palette.speedRed : palette.ink)
                Text("/ \(limit > 0 ? String(limit) : "—")")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondary)
            }
            zoneProgress(width: width - (large ? 24 : 8), progress: zone.progress)
        }
        .monospacedDigit()
        .frame(width: width, height: large ? 58 : 54)
        .padding(.horizontal, showsCard && large ? 7 : 0)
        .background {
            if showsCard {
                RoundedRectangle(cornerRadius: 16)
                    .fill(palette.card)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(palette.cardBorder, lineWidth: 1))
            }
        }
        .position(center)
    }

    private func zoneDistance(_ meters: Double) -> String {
        if meters >= 1_000 { return String(format: "%.1f km", meters / 1_000) }
        return "\(max(0, Int(meters.rounded()))) m"
    }

    private func zoneProgress(width: CGFloat, progress: Double) -> some View {
        let fraction = min(1, max(0, progress))
        return ZStack(alignment: .leading) {
            Capsule().fill(palette.divider)
            Capsule().fill(palette.route).frame(width: width * fraction)
        }
        .frame(width: width, height: 3)
    }

    private func rideStatus(_ ride: RoundFace.Ride, center: CGPoint) -> some View {
        Group {
            if ride.status == .rerouting || ride.status == .offline || ride.status == .arrived {
                Text(ride.status == .rerouting ? "重新规划" : ride.status == .offline ? "离线导航" : "已到达")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1)
                    .foregroundStyle(ride.status == .arrived ? palette.route : palette.clock)
                    .position(center)
            }
        }
    }
}

// MARK: - Map rendering

private struct RoundFaceMapClip: Shape {
    let layout: RoundFace.NavigationLayout

    func path(in rect: CGRect) -> Path {
        if layout == .informationGrid {
            return Path(ellipseIn: CGRect(x: 137, y: 130, width: 192, height: 192))
        }
        return Path(ellipseIn: rect)
    }
}

private struct RoundFaceMapView: View {
    let ride: RoundFace.Ride
    let layout: RoundFace.NavigationLayout
    let palette: RoundFacePalette

    var body: some View {
        Canvas { context, _ in
            if ride.mapRoads.isEmpty {
                decorativeRoads(in: &context)
            } else {
                for building in ride.mapBuildings where building.points.count >= 3 {
                    let path = mappedPath(building.points, close: true)
                    context.fill(path, with: .color(palette.road.opacity(0.45)))
                }
                for road in ride.mapRoads where road.points.count >= 2 {
                    context.stroke(
                        mappedPath(road.points),
                        with: .color(palette.road),
                        style: StrokeStyle(
                            lineWidth: roadWidth(road.kind), lineCap: .round, lineJoin: .round
                        )
                    )
                }
            }
            if ride.route.count >= 2 {
                let route = mappedPath(ride.route)
                let widths = routeWidths
                context.stroke(
                    route, with: .color(palette.route.opacity(0.14)),
                    style: StrokeStyle(lineWidth: widths.outer + 10, lineCap: .round, lineJoin: .round)
                )
                context.stroke(
                    route, with: .color(palette.routeCasing),
                    style: StrokeStyle(lineWidth: widths.outer, lineCap: .round, lineJoin: .round)
                )
                context.stroke(
                    route, with: .color(palette.route),
                    style: StrokeStyle(lineWidth: widths.inner, lineCap: .round, lineJoin: .round)
                )
            }
            drawRider(in: &context)
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
        .clipShape(RoundFaceMapClip(layout: layout))
        .allowsHitTesting(false)
    }

    private var routeWidths: (outer: CGFloat, inner: CGFloat) {
        switch layout {
        case .minimal: return (22, 9)
        case .splitMap: return (18, 8)
        case .hudArc: return (26, 10)
        case .informationGrid: return (14, 6)
        }
    }

    private func mapPoint(_ point: CGPoint) -> CGPoint {
        let base = RoundFace.vehicle
        switch layout {
        case .minimal:
            return CGPoint(x: point.x + 85, y: point.y + 133)
        case .splitMap:
            return CGPoint(x: point.x, y: point.y - 51)
        case .hudArc:
            return CGPoint(x: point.x + 97, y: point.y + 157)
        case .informationGrid:
            let center = CGPoint(x: 233, y: 233)
            return CGPoint(
                x: center.x + (point.x - base.x) * 0.55,
                y: center.y + (point.y - base.y) * 0.55 + 33
            )
        }
    }

    private func mappedPath(_ points: [CGPoint], close: Bool = false) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: mapPoint(first))
        for point in points.dropFirst() { path.addLine(to: mapPoint(point)) }
        if close { path.closeSubpath() }
        return path
    }

    private func roadWidth(_ kind: String) -> CGFloat {
        let base: CGFloat = layout == .informationGrid ? 3 : 5
        switch kind {
        case "motorway", "motorway_link", "trunk", "trunk_link": return base * 2
        case "primary", "primary_link": return base * 1.6
        case "secondary", "secondary_link": return base * 1.3
        default: return base
        }
    }

    private func drawRider(in context: inout GraphicsContext) {
        let point = mapPoint(RoundFace.vehicle)
        let radius: CGFloat = layout == .informationGrid ? 6 : 9
        let outer = Path(ellipseIn: CGRect(
            x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2
        ))
        context.fill(outer, with: .color(palette.mapSurface))
        context.stroke(outer, with: .color(palette.route), lineWidth: layout == .informationGrid ? 3 : 5)
        if layout == .splitMap {
            context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(palette.route))
        }
    }

    private func decorativeRoads(in context: inout GraphicsContext) {
        let lines: [[CGPoint]]
        switch layout {
        case .minimal:
            lines = [
                [CGPoint(x: -20, y: 318), CGPoint(x: 150, y: 294), CGPoint(x: 320, y: 262), CGPoint(x: 486, y: 214)],
                [CGPoint(x: 74, y: -20), CGPoint(x: 96, y: 130), CGPoint(x: 88, y: 330), CGPoint(x: 52, y: 486)],
                [CGPoint(x: 330, y: -30), CGPoint(x: 346, y: 120), CGPoint(x: 330, y: 330), CGPoint(x: 306, y: 500)],
                [CGPoint(x: -20, y: 150), CGPoint(x: 486, y: 118)],
                [CGPoint(x: -20, y: 412), CGPoint(x: 486, y: 372)],
            ]
        case .splitMap:
            lines = [
                [CGPoint(x: 73, y: -20), CGPoint(x: 73, y: 486)],
                [CGPoint(x: 153, y: -20), CGPoint(x: 153, y: 486)],
                [CGPoint(x: 233, y: -20), CGPoint(x: 233, y: 486)],
                [CGPoint(x: 313, y: -20), CGPoint(x: 313, y: 486)],
                [CGPoint(x: 393, y: -20), CGPoint(x: 393, y: 486)],
                [CGPoint(x: -20, y: 96), CGPoint(x: 486, y: 96)],
                [CGPoint(x: -20, y: 176), CGPoint(x: 486, y: 176)],
                [CGPoint(x: -20, y: 256), CGPoint(x: 486, y: 256)],
                [CGPoint(x: -20, y: 430), CGPoint(x: 486, y: 60)],
            ]
        case .hudArc:
            lines = [
                [CGPoint(x: -10, y: 380), CGPoint(x: 120, y: 340), CGPoint(x: 320, y: 320), CGPoint(x: 476, y: 300)],
                [CGPoint(x: 60, y: 130), CGPoint(x: 180, y: 152), CGPoint(x: 300, y: 140), CGPoint(x: 420, y: 106)],
                [CGPoint(x: 120, y: -10), CGPoint(x: 160, y: 120), CGPoint(x: 150, y: 330), CGPoint(x: 130, y: 476)],
                [CGPoint(x: 350, y: -10), CGPoint(x: 330, y: 140), CGPoint(x: 340, y: 340), CGPoint(x: 360, y: 476)],
                [CGPoint(x: -10, y: 210), CGPoint(x: 476, y: 186)],
            ]
        case .informationGrid:
            lines = [
                [CGPoint(x: 190, y: 128), CGPoint(x: 190, y: 324)],
                [CGPoint(x: 233, y: 128), CGPoint(x: 233, y: 324)],
                [CGPoint(x: 276, y: 128), CGPoint(x: 276, y: 324)],
                [CGPoint(x: 135, y: 178), CGPoint(x: 331, y: 178)],
                [CGPoint(x: 135, y: 274), CGPoint(x: 331, y: 274)],
                [CGPoint(x: 137, y: 302), CGPoint(x: 329, y: 146)],
            ]
        }
        for (index, line) in lines.enumerated() {
            var path = Path()
            path.addLines(line)
            context.stroke(
                path, with: .color(palette.road),
                style: StrokeStyle(
                    lineWidth: index < 3 ? (layout == .informationGrid ? 7 : 10) : 6,
                    lineCap: .round, lineJoin: .round
                )
            )
        }
    }
}

// MARK: - Vector glyphs

private struct RoundFaceArrow: View {
    let symbol: String?
    let color: Color
    let strokeWidth: CGFloat

    var body: some View {
        if symbol == "flag.checkered" {
            Image(systemName: "flag.checkered")
                .resizable()
                .scaledToFit()
                .foregroundStyle(color)
        } else {
            Canvas { context, size in
                let scale = size.width / 64
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: x * scale, y: y * scale)
                }
                func stroke(_ path: Path) {
                    context.stroke(
                        path, with: .color(color),
                        style: StrokeStyle(
                            lineWidth: strokeWidth * scale, lineCap: .round, lineJoin: .round
                        )
                    )
                }
                var shaft = Path()
                var head = Path()
                switch symbol {
                case "arrow.turn.up.left", "arrow.turn.down.left":
                    shaft.move(to: point(41, 57))
                    shaft.addLine(to: point(41, 36))
                    shaft.addQuadCurve(to: point(30, 25), control: point(41, 25))
                    shaft.addLine(to: point(18, 25))
                    head.move(to: point(30, 13))
                    head.addLine(to: point(18, 25))
                    head.addLine(to: point(30, 37))
                case "arrow.turn.up.right", "arrow.turn.down.right", "arrow.triangle.turn.up.right.circle":
                    shaft.move(to: point(23, 57))
                    shaft.addLine(to: point(23, 36))
                    shaft.addQuadCurve(to: point(34, 25), control: point(23, 25))
                    shaft.addLine(to: point(46, 25))
                    head.move(to: point(34, 13))
                    head.addLine(to: point(46, 25))
                    head.addLine(to: point(34, 37))
                case "arrow.uturn.down":
                    shaft.move(to: point(44, 57))
                    shaft.addLine(to: point(44, 30))
                    shaft.addQuadCurve(to: point(28, 14), control: point(44, 14))
                    shaft.addQuadCurve(to: point(12, 30), control: point(12, 14))
                    shaft.addLine(to: point(12, 35))
                    head.move(to: point(6.5, 29.5))
                    head.addLine(to: point(16, 39))
                    head.addLine(to: point(25.5, 29.5))
                case "arrow.up.left":
                    shaft.move(to: point(40.9, 55))
                    shaft.addLine(to: point(22.7, 16.1))
                    head.move(to: point(17.3, 32.9))
                    head.addLine(to: point(22.7, 16.1))
                    head.addLine(to: point(39.1, 22.8))
                case "arrow.up.right":
                    shaft.move(to: point(23.1, 55))
                    shaft.addLine(to: point(41.3, 16.1))
                    head.move(to: point(46.7, 32.9))
                    head.addLine(to: point(41.3, 16.1))
                    head.addLine(to: point(24.9, 22.8))
                default:
                    shaft.move(to: point(32, 57))
                    shaft.addLine(to: point(32, 16))
                    head.move(to: point(19, 29))
                    head.addLine(to: point(32, 15))
                    head.addLine(to: point(45, 29))
                }
                stroke(shaft)
                stroke(head)
            }
        }
    }
}

private struct RoundFaceLifecycleGlyph: View {
    let lifecycle: RoundFace.Lifecycle
    let palette: RoundFacePalette

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 150, y: size.height / 150)
            func disc(_ x: CGFloat, _ y: CGFloat, _ diameter: CGFloat, _ color: Color) {
                context.fill(Path(ellipseIn: CGRect(
                    x: x - diameter / 2, y: y - diameter / 2, width: diameter, height: diameter
                )), with: .color(color))
            }
            func line(_ points: [CGPoint], _ color: Color, width: CGFloat) {
                var path = Path()
                path.addLines(points)
                context.stroke(path, with: .color(color), style: StrokeStyle(
                    lineWidth: width, lineCap: .round, lineJoin: .round
                ))
            }
            switch lifecycle {
            case .phoneOffline, .connecting:
                disc(31, 74, 54, palette.secondary)
                disc(31, 74, 48, palette.mapSurface)
                line([CGPoint(x: 23, y: 82), CGPoint(x: 31, y: 62), CGPoint(x: 39, y: 82),
                      CGPoint(x: 31, y: 78), CGPoint(x: 23, y: 82)], palette.ink, width: 2)
                context.stroke(Path(roundedRect: CGRect(x: 103, y: 41, width: 34, height: 65), cornerRadius: 6),
                               with: .color(palette.ink), lineWidth: 2)
                for index in 0 ..< 3 {
                    disc(CGFloat(68 + 11 * index), 74, 3,
                         palette.detail.opacity(lifecycle == .connecting ? 0.4 + 0.26 * Double(index) : 0.78))
                }
            case .connected:
                context.stroke(Path(ellipseIn: CGRect(x: 6.5, y: 4.5, width: 137, height: 137)),
                               with: .color(palette.route.opacity(0.5)), lineWidth: 3)
                disc(75, 73, 92, palette.route)
                line([CGPoint(x: 53, y: 74), CGPoint(x: 69, y: 89), CGPoint(x: 99, y: 55)],
                     palette.mapSurface, width: 9)
            case .ready, .planning:
                let route = [CGPoint(x: 34, y: 113), CGPoint(x: 50, y: 91),
                             CGPoint(x: 80, y: 98), CGPoint(x: 111, y: 48)]
                line(route, palette.roadDetail, width: 12)
                line(route, palette.ink, width: 5)
                disc(34, 113, 16, palette.ink)
                context.stroke(Path(ellipseIn: CGRect(x: 100.5, y: 37.5, width: 21, height: 21)),
                               with: .color(palette.ink), lineWidth: 5)
                disc(111, 48, 7, palette.ink)
            }
        }
    }
}

struct ArcShape: Shape {
    var startDegrees: Double
    var sweepDegrees: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(
            center: CGPoint(x: rect.midX, y: rect.midY),
            radius: min(rect.width, rect.height) / 2,
            startAngle: .degrees(startDegrees),
            endAngle: .degrees(startDegrees + sweepDegrees),
            clockwise: sweepDegrees < 0
        )
        return path
    }
}
