import SwiftUI

/// MotoNav（固件 nav_style 20）方屏预览。
///
/// 12-24 用户要求「手机端演示/开始导航时的模拟画面要和设备实际页面完全一致」。
/// 这个视图逐项照搬固件 `shared/nav_ui/src/nav_theme_motonav.cpp` 与
/// `moto_nav_ui.cpp` 的几何与配色常量（480×480 画布，kCx = 240），不再用早先那套
/// 示意性的手绘缩略图：
///
///   · 边缘环  kRingMid 229（贴 480 方屏屏缘内缩 4）、行程环 4px（绿 0x21DD42 整圈 + 已走灰 0x5A5C5A）、
///             倒计时环 10/14px（黄 0xF6C618 / 近档橙 0xFF7D18）、底轨 0x292829 10px
///   · 车速    kSpeedY 32、48 号粗体，仅显示数字；有测速牌时整体左移 40px
///   · 测速牌  圆心 (kCx+52, 60)，黑底 r27 / 红环 r25 / 白面 r19
///   · 车道条  kLaneY 100（无测速牌）/ 114（有），高 30，最大宽 210
///   · 转向卡  arrow 84×60（近档）/ 60×50（远档），整组上移 kBadgeLift 40
///   · 路名    kRoadY 334，tint 0xDDDDDD
///   · 行程行  kTripY 404（方屏底部不再被圆边裁切），内边距 10/7，32 号字，尾部红绿灯灯箱 16×32
///   · 地图    夜间样式 1：底 0x211839、路网 0x634D8C、路线内芯 0xF649C5 /
///             描边 0x520839、HUD 主色 0x6BEBFF
struct MotoNavFaceCanvas: View {
    let ride: RoundFace.Ride
    /// 手机端「主题设置 → 进度条」的参数（12-30：行程进度从边缘环改成直线条）。
    /// 没设过的项留空值，由 `FaceProgressBar` 回落到本主题的绿/灰。
    var arc = RoundFace.ArcStyle()
    /// 底部剩余米数字体描边宽度与颜色（主题设置 v6，0 = 固件默认 2px 黑）。
    var outlinePx: CGFloat = 2
    var outlineColor: Int = 0x000000
    /// 地图显示开关（v7 建筑显影 + v8 极简地图），与固件同语义。
    var buildingsVisible: Bool = true
    var mapMinimal: Bool = false

    // MARK: 固件几何常量（与 nav_theme_motonav.cpp 逐值对应）

    private enum K {
        static let canvas: CGFloat = 480
        static let cx: CGFloat = 240
        static let speedY: CGFloat = 33
        static let speedShiftWhenCam: CGFloat = -40
        static let camX: CGFloat = K.cx + 52
        static let camY: CGFloat = 62
        static let camRingR: CGFloat = 31
        static let camRedR: CGFloat = 29
        static let camWhiteR: CGFloat = 23
        // 12-30 四轮：车道块整块上移（与墨黑同一诉求），并按墨黑的 60px 间距比例
        // 放宽单格上限，五车道不再挤在 210 里。
        static let laneY: CGFloat = 90
        static let laneYWithCam: CGFloat = 100
        static let laneH: CGFloat = 30
        static let laneMaxW: CGFloat = 260
        static let roadY: CGFloat = 344
        // 方屏时代这个值被圆边压着反复上移（404→388→368→392）。方屏底部是平的，
        // 卡片只要避开 44px 圆角即可，因此直接按 480 栅格重新落位：392 × 480/466。
        static let tripY: CGFloat = 404
        static let badgeGap: CGFloat = 14
        static let badgeLift: CGFloat = 40
        // 240 − 环身半宽 7 − 贴屏内缩 4：最宽的近档环也不碰屏缘。
        static let ringMid: CGFloat = 229
        static let ringTrackW: CGFloat = 10
        static let ringProgFarW: CGFloat = 10
        static let ringProgNearW: CGFloat = 14
        static let stageNearM: Double = 100
        static let stageFarM: Double = 500
    }

    // MARK: 固件配色（夜间样式 1 = kMotonavThemesNight[1]）

    private enum C {
        static let block = 0x211839
        static let road = 0x634D8C
        static let route = 0xF649C5
        static let route2 = 0x520839
        static let hud = 0x6BEBFF
        static let track = 0x292829
        static let tripLeft = 0x21DD42
        static let tripDone = 0x5A5C5A
        static let yellow = 0xF6C618
        static let orange = 0xFF7D18
        static let red = 0xFF0000
        static let over = 0xFF8284
        static let roadTint = 0xDDDDDD
        static let dim = 0x6B6B6B
        static let white = 0xFFFFFF
        static let black = 0x000000
    }

    private func col(_ hex: Int, _ opacity: Double = 1) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
              .opacity(opacity)
    }

    // MARK: 派生量

    private var hasCam: Bool { ride.speedLimitKPH > 0 }
    private var distanceM: Double {
        Double(ride.distanceValue) ?? 0
    }
    private var near: Bool { distanceM <= K.stageNearM && distanceM > 0 }
    private var countOn: Bool {
        ride.maneuverSymbol != nil && distanceM > 0 && distanceM <= K.stageFarM
    }
    /// 倒计时环比例 = (STAGE_FAR_M - 距离) / STAGE_FAR_M（固件 updateRingTarget）。
    private var countShown: Double {
        guard countOn else { return 0 }
        return min(1, max(0, (K.stageFarM - distanceM) / K.stageFarM))
    }
    private var tripShown: Double {
        min(1, max(0, Double(ride.progressPermille) / 1000))
    }
    private var overSpeed: Bool {
        hasCam && ride.speedKPH > ride.speedLimitKPH
    }

    var body: some View {
        ZStack {
            mapLayer
            ringLayer
            progressBar
            hudLayer
        }
        .frame(width: K.canvas, height: K.canvas)
        .clipShape(RoundedRectangle(cornerRadius: RoundFace.corner, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    // MARK: 地图（底色 + 路网 + 路线 + 车头箭头）

    /// 极简地图的走廊判定：点是否落在路线两侧 30px 带内（与固件
    /// minimal_band_hit 同语义，没有路线时退化成屏幕中心附近）。
    private func corridorHit(_ p: CGPoint) -> Bool {
        guard ride.route.count >= 2 else {
            return hypot(p.x - K.cx, p.y - K.cx) <= 30
        }
        for i in 1..<ride.route.count {
            let a = ride.route[i - 1]
            let b = ride.route[i]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            var t = len2 > 0.0001 ? ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2 : 0
            t = min(1, max(0, t))
            let px = a.x + dx * t - p.x
            let py = a.y + dy * t - p.y
            if px * px + py * py <= 30 * 30 { return true }
        }
        return false
    }

    private var mapLayer: some View {
        Canvas { context, _ in
            context.fill(Path(CGRect(x: 0, y: 0, width: K.canvas, height: K.canvas)),
                         with: .color(col(C.block)))

            // 建筑物：固件以地面色与底色混合填充（140/255），这里按同比例叠加。
            // 极简地图下固件整层不画建筑。
            if buildingsVisible && !mapMinimal {
                for building in ride.mapBuildings where building.points.count >= 3 {
                    var path = Path()
                    path.addLines(building.points.map { CGPoint(x: $0.x, y: $0.y) })
                    path.closeSubpath()
                    context.fill(path, with: .color(col(0x3B2A5C, 0.55)))
                }
            }

            // 路网：取固件下发的投影路网；演示/预览没有真实路网时画几条示意，
            // 线宽与颜色仍按固件 night 样式 1（road 0x634D8C）。
            for road in ride.mapRoads {
                guard road.points.count >= 2 else { continue }
                let major = road.kind == "major" || road.kind == "trunk"
                if mapMinimal {
                    // 极简地图：逐段裁剪，只画贴到路线走廊（±30px）的那一段，
                    // 与固件 minimal_pair_hit 同语义，穿过去的路只剩路口一截短桩。
                    var stubs: [Path] = []
                    for i in 1..<road.points.count {
                        let a = road.points[i - 1]
                        let b = road.points[i]
                        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                        guard corridorHit(a) || corridorHit(b) || corridorHit(mid)
                        else { continue }
                        var path = Path()
                        path.addLines([a, b])
                        stubs.append(path)
                    }
                    for path in stubs {
                        context.stroke(path, with: .color(col(C.road)),
                                       style: StrokeStyle(lineWidth: major ? 12 : 6,
                                                          lineCap: .round,
                                                          lineJoin: .round))
                    }
                    continue
                }
                var path = Path()
                path.addLines(road.points.map { CGPoint(x: $0.x, y: $0.y) })
                // 固件 MotoNav：主干道 12px、次干 6px（nav_road_major_px /
                // nav_road_minor_px），所有路同一个颜色 C_ROADM。
                context.stroke(path, with: .color(col(C.road)),
                               style: StrokeStyle(lineWidth: major ? 12 : 6,
                                                  lineCap: .round, lineJoin: .round))
            }
            if ride.mapRoads.isEmpty {
                let hint: [[CGPoint]] = [
                    [CGPoint(x: 0, y: 155), CGPoint(x: 480, y: 124)],
                    [CGPoint(x: 124, y: 0), CGPoint(x: 155, y: 480)],
                    [CGPoint(x: 350, y: 0), CGPoint(x: 320, y: 480)],
                    [CGPoint(x: 0, y: 310), CGPoint(x: 480, y: 289)],
                ]
                for line in hint {
                    var path = Path()
                    path.addLines(line)
                    context.stroke(path, with: .color(col(C.road)),
                                   style: StrokeStyle(lineWidth: 8,
                                                      lineCap: .round, lineJoin: .round))
                }
            }

            // 路线：描边 16px（route2）+ 内芯 10px（route），与固件 nav_route_width /
            // nav_route_shadow_width 一致。
            if ride.route.count >= 2 {
                var path = Path()
                path.addLines(ride.route.map { CGPoint(x: $0.x, y: $0.y) })
                context.stroke(path, with: .color(col(C.route2)),
                               style: StrokeStyle(lineWidth: 16,
                                                  lineCap: .round, lineJoin: .round))
                context.stroke(path, with: .color(col(C.route)),
                               style: StrokeStyle(lineWidth: 10,
                                                  lineCap: .round, lineJoin: .round))
            }
        }
    }

    // MARK: 边缘环（固件 draw_edge_ring）与行程进度条
    //
    // 倒计时环在方屏上仍走正圆：固件用的是圆弧图元，直译过来就是内切圆，四角留黑
    // 是预期结果，不要改成沿面板轮廓的圆角矩形（那需要固件侧新增按周长参数化的描边）。
    // 行程进度 12-30 起不再是环——方屏四条边是直的，进度改成贴边的直线条。

    private var ringLayer: some View {
        Canvas { context, _ in
            // 12-30：行程进度改走 `progressBar`（直线条），这里只剩路口倒计时环。
            // 倒计时环（drawRingProgress）：近路口 14px 橙、否则 10px 黄，两端圆头。
            if countOn && countShown > 0.002 {
                let width = near ? K.ringProgNearW : K.ringProgFarW
                let ink = near ? col(C.orange) : col(C.yellow)
                strokeArc(&context, r: K.ringMid, width: width,
                          from: 0, to: CGFloat(countShown * 360),
                          color: ink, rounded: true)
                // v5：端点圆点，跟着倒计时环头部走（12 点为 0、顺时针）。
                let rad: Double = (countShown * 360 - 90) * Double.pi / 180
                let dx = CGFloat(cos(rad))
                let dy = CGFloat(sin(rad))
                let dot = CGRect(x: K.cx + K.ringMid * dx - 6,
                                 y: K.cx + K.ringMid * dy - 6,
                                 width: 12, height: 12)
                context.fill(Path(ellipseIn: dot), with: .color(ink))
            } else if !countOn {
                // drawRingTrack：整圈底轨 10px（直行且无行程时不画）。
                strokeArc(&context, r: K.ringMid, width: K.ringTrackW,
                          from: 0, to: 360, color: col(C.track), rounded: false)
            }
            // 超速红圈贴屏缘：237.5 + 半宽 2.5 = 240。
            if overSpeed {
                strokeArc(&context, r: 237.5, width: 5, from: 0, to: 360,
                          color: col(C.red), rounded: false)
            }
        }
    }

    /// 固件 emit_ring_arc：12 点为 0、顺时针增长。SwiftUI 的 0° 在 3 点钟方向，
    /// 所以这里统一减 90。
    private func strokeArc(_ context: inout GraphicsContext, r: CGFloat, width: CGFloat,
                           from: CGFloat, to: CGFloat, color: Color, rounded: Bool) {
        guard to > from else { return }
        let rect = CGRect(x: K.cx - r, y: K.cx - r, width: r * 2, height: r * 2)
        var path = Path()
        path.addArc(center: CGPoint(x: K.cx, y: K.cx), radius: r,
                    startAngle: .degrees(from - 90), endAngle: .degrees(to - 90),
                    clockwise: false)
        context.stroke(path, with: .color(color),
                       style: StrokeStyle(lineWidth: width,
                                          lineCap: rounded ? .round : .butt))
        _ = rect
    }

    /// 行程进度直线条：几何与墨黑主题共用 `FaceProgressBar`（和固件同一条规则）。
    /// 配色沿用本主题的两档——12-30 起条身 = *已走*（绿）、底槽 = 剩余（灰），
    /// 与原行程环「绿 = 没走的」正好互换，这样进度条才符合「填满」的直觉。
    /// 手机端设过进度条颜色 / 边框颜色时以设置为准（每个主题各存一份）。
    private var progressBar: some View {
        FaceProgressBar(style: arc,
                        progress: CGFloat(tripShown),
                        fallbackSolid: C.tripLeft,
                        fallbackTrack: C.tripDone,
                        defaultMargin: 22)
    }

    // MARK: HUD（车速 / 测速牌 / 车道 / 转向卡 / 路名 / 行程行）

    private var hudLayer: some View {
        ZStack {
            speedReadout
            if hasCam { limitDisc }
            laneStrip
            maneuverBadge
            roadName
            tripRow
        }
    }

    private var speedReadout: some View {
        let shift = hasCam ? K.speedShiftWhenCam : 0
        return Text("\(max(0, ride.speedKPH))")
            .font(.system(size: 48, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(overSpeed ? col(C.red) : col(C.hud))
            .frame(width: 200, alignment: .center)
            .position(x: K.cx + shift, y: K.speedY + 24)
    }

    private var limitDisc: some View {
        ZStack {
            Circle().fill(col(C.black)).frame(width: K.camRingR * 2, height: K.camRingR * 2)
            Circle().fill(col(0xE62021)).frame(width: K.camRedR * 2, height: K.camRedR * 2)
            Circle().fill(col(C.white)).frame(width: K.camWhiteR * 2, height: K.camWhiteR * 2)
            Text("\(ride.speedLimitKPH)")
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .foregroundStyle(col(C.black))
        }
        .position(x: K.camX, y: K.camY)
    }

    private var laneStrip: some View {
        let lanes = ride.lanes
        guard !lanes.isEmpty else { return AnyView(EmptyView()) }
        let laneW = min(46 * K.laneH / 32, K.laneMaxW / CGFloat(lanes.count))
        let total = laneW * CGFloat(lanes.count)
        let y = hasCam ? K.laneYWithCam : K.laneY
        return AnyView(
            HStack(spacing: 0) {
                ForEach(Array(lanes.enumerated()), id: \.offset) { index, turn in
                    let lit = index < ride.laneLit.count ? ride.laneLit[index] : false
                    Image(systemName: laneSymbol(turn))
                        .font(.system(size: K.laneH * 0.62, weight: .bold))
                        .foregroundStyle(lit ? col(C.white) : col(C.dim))
                        .frame(width: laneW, height: K.laneH)
                }
            }
            .frame(width: total, height: K.laneH)
            .background(RoundedRectangle(cornerRadius: 6).fill(col(C.black, 0.72)))
            .position(x: K.cx, y: y + K.laneH / 2)
        )
    }

    private func laneSymbol(_ turn: Int) -> String {
        switch turn {
        case 1: return "arrow.up"
        case 2: return "arrow.turn.up.left"
        case 3: return "arrow.turn.up.right"
        case 4: return "arrow.uturn.left"
        case 5: return "arrow.uturn.right"
        default: return "arrow.up"
        }
    }

    /// 固件 motonav_hud_update 的整组居中布局：箭头框 + 间距 10 + 数字，整组上移 40。
    private var maneuverBadge: some View {
        let tripAvailable = ride.remainingDistanceM > 0
        let up: CGFloat = tripAvailable ? 24 : 0
        let arrowW: CGFloat = near ? 84 : 60
        let arrowH: CGFloat = near ? 60 : 50
        let numW: CGFloat = max(60, CGFloat(ride.distanceValue.count) * 30 + 34)
        let groupLeft = K.cx - (arrowW + K.badgeGap + numW) * 0.5
        let badgeTop = (near ? 354 : 379 - up) - K.badgeLift
        return ZStack {
            Image(systemName: ride.maneuverSymbol ?? "arrow.up")
                .font(.system(size: arrowH * 0.78, weight: .bold))
                .foregroundStyle(near ? col(C.orange) : col(C.white))
                .frame(width: arrowW, height: arrowH)
                .position(x: groupLeft + arrowW * 0.5, y: badgeTop + arrowH * 0.5)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(ride.distanceValue)
                    .font(.system(size: 48, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                Text(ride.distanceUnit)
                    .font(.system(size: 18, weight: .semibold))
            }
            .foregroundStyle(col(C.white))
            .modifier(OutlineStroke(px: outlinePx, color: col(outlineColor)))
            .frame(width: numW, alignment: .leading)
            .position(x: groupLeft + arrowW + K.badgeGap + numW * 0.5,
                      y: badgeTop + arrowH * 0.5)
        }
    }

    private var roadName: some View {
        Text(ride.roadName.isEmpty ? " " : ride.roadName)
            .font(.system(size: 24, weight: .medium))
            .foregroundStyle(col(C.roadTint, 0.87))
            .lineLimit(1)
            .frame(width: 320, alignment: .center)
            .position(x: K.cx, y: K.roadY + 14)
    }

    /// 行程行：容器顶部 kTripY - 9，内边距左右 10 / 上下 9，32 号字，
    /// 行尾是灯箱 16×32 + 灯数。
    private var tripRow: some View {
        let remain = ride.remainingDistanceM
        // 与固件 nav_theme_motonav.cpp 的 remain 格式一致（无空格）。
        let text = remain >= 1000
            ? String(format: "%.1fkm", remain / 1000)
            : "\(Int(remain))m"
        return HStack(spacing: K.badgeGap) {
            Text(text)
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(col(C.white))
            if ride.signal != .none {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill(col(0x210404))
                        .frame(width: 16, height: 32)
                    VStack(spacing: 0) {
                        Circle().fill(col(0xFF0000)).frame(width: 8, height: 8)
                        Circle().fill(col(0xFFB400)).frame(width: 8, height: 8)
                        Circle().fill(col(0x00FF3C)).frame(width: 8, height: 8)
                    }
                    .frame(height: 28)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 12).fill(col(C.black, 0.70)))
        // 固件容器顶部 = kTripY - kTripBackdropPadY，卡片高约 54 → 取中心落位。
        .position(x: K.cx, y: K.tripY + 19)
    }
}

/// 文字描边：用 8 个零模糊偏移阴影模拟描边（与固件 LVGL text_outline_stroke 同观感）。
private struct OutlineStroke: ViewModifier {
    let px: CGFloat
    let color: Color

    func body(content: Content) -> some View {
        let o = max(0.5, px)
        return content
            .shadow(color: color, radius: 0, x: o, y: 0)
            .shadow(color: color, radius: 0, x: -o, y: 0)
            .shadow(color: color, radius: 0, x: 0, y: o)
            .shadow(color: color, radius: 0, x: 0, y: -o)
            .shadow(color: color, radius: 0, x: o * 0.7, y: o * 0.7)
            .shadow(color: color, radius: 0, x: -o * 0.7, y: o * 0.7)
            .shadow(color: color, radius: 0, x: o * 0.7, y: -o * 0.7)
            .shadow(color: color, radius: 0, x: -o * 0.7, y: -o * 0.7)
    }
}
