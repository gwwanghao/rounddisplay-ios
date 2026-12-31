import SwiftUI

/// MotoNav（固件 nav_style 20）方屏预览。
///
/// 12-24 用户要求「手机端演示/开始导航时的模拟画面要和设备实际页面完全一致」。
/// 这个视图逐项照搬固件 `shared/nav_ui/src/nav_theme_motonav.cpp` 与
/// `moto_nav_ui.cpp` 的几何与配色常量（480×480 画布，kCx = 240），不再用早先那套
/// 示意性的手绘缩略图：
///
///   · 边缘环  12-30 六轮按用户要求整圈删除（含贴屏缘超速红圈 r237.5），本视图已无圆弧；
///             进度统一改成贴屏幕边的直条，与墨黑主题同一套 FaceProgressBar 几何
///             （行程条绿 0x21DD42 / 已走灰 0x5A5C5A）
///   · 边条数  12-30 七轮：五轮加的「路口倒计时第二直条」删掉，本主题与墨黑一样只剩
///             一条行程条；近档橙 0xFF7D18 仍用在转向卡箭头上
///   · 车标    12-30 七轮补上当前位置游标（深灰 0x333333 描边 + 纯白三角，固件
///             draw_vehicle_marker 同形状同尺寸），落点 = 路线投影原点
///   · 车速    kSpeedY 32、48 号粗体，仅显示数字；有测速牌时整体左移 40px
///   · 测速牌  圆心 (kCx+52, 60)，黑底 r31 / 红环 r29 / 白面 r23
///   · 车道条  kLaneY 90（无测速牌）/ 100（有），七轮起高 38、最大宽 300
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
        // 当前位置游标的落点 = 地图投影锚点，不是路线折线的第一个点。
        // RoundFace.projectedRoute 把 route_view_origin（= 骑手位置）投到
        // RoundFace.vehicle(theme)；本主题 usesStreetLayout 为 false，所以是 (240, 316)，
        // 墨黑那侧的 positionDart 画的也是 (240, FaceMetrics.ink.vehicleY) = (240, 316)。
        static let riderY: CGFloat = 316
        // 12-30 四轮：车道块整块上移（与墨黑同一诉求），并按墨黑的 60px 间距比例
        // 放宽单格上限，五车道不再挤在 210 里。
        // 12-30 五轮：这版一度也跟墨黑同步再上移 12（90 → 78 / 100 → 88），核查后
        // 撤回：测速牌圆心 62、外环 r31 → 底边 93，车道底板画在它之上，88 会把红环
        // 下缘盖掉 5 px；无牌档 78 又只比 48 号车速字的墨迹底（约 74）留 4 px。用户
        // 这轮只要求墨黑上移，墨彩维持四轮定稿的 90 / 100（红环底 93 与底板顶 100
        // 之间还有 7 px 空档）。
        // 12-30 七轮：整块加高加宽。单格上限的公式 46·laneH/32 会随 laneH 自动从
        // 46 抬到 54.6，所以这里只动 laneH 与总宽两个数（箭头字号 = laneH·0.62 同理）。
        static let laneY: CGFloat = 90
        static let laneYWithCam: CGFloat = 100
        static let laneH: CGFloat = 38
        static let laneMaxW: CGFloat = 300
        static let roadY: CGFloat = 344
        // 方屏时代这个值被圆边压着反复上移（404→388→368→392）。方屏底部是平的，
        // 卡片只要避开 44px 圆角即可，因此直接按 480 栅格重新落位：392 × 480/466。
        static let tripY: CGFloat = 404
        static let badgeGap: CGFloat = 14
        static let badgeLift: CGFloat = 40
        static let stageNearM: Double = 100
    }

    // MARK: 固件配色（夜间样式 1 = kMotonavThemesNight[1]）

    private enum C {
        static let block = 0x211839
        static let road = 0x634D8C
        static let route = 0xF649C5
        static let route2 = 0x520839
        static let hud = 0x6BEBFF
        static let tripLeft = 0x21DD42
        static let tripDone = 0x5A5C5A
        static let orange = 0xFF7D18
        // 当前位置游标的深灰外框，固件 draw_vehicle_marker 里的 0x333333。
        static let markerEdge = 0x333333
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
    private var tripShown: Double {
        min(1, max(0, Double(ride.progressPermille) / 1000))
    }
    private var overSpeed: Bool {
        hasCam && ride.speedKPH > ride.speedLimitKPH
    }

    var body: some View {
        ZStack {
            mapLayer
            positionMarker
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
                // 12-31（十五轮）：横的那两条示意路改成跟着 `mapScrollPx` 下滚。
                // 原来是 4 条写死的线，演示页的路径动起来了、底图却仍是静止的，
                // 看着还是「画面不会动」。纵向两条与行进方向平行，按地图常识不滚。
                // 横向周期取原两条的间距 155px，上下各多画一条，滚起来不露空白。
                let step: CGFloat = 155
                let phase = ride.mapScrollPx.truncatingRemainder(dividingBy: step)
                var hint: [[CGPoint]] = (-1 ... 2).map { k in
                    let dy = CGFloat(k) * step + phase
                    return [CGPoint(x: 0, y: 155 + dy), CGPoint(x: 480, y: 124 + dy)]
                }
                hint.append([CGPoint(x: 124, y: 0), CGPoint(x: 155, y: 480)])
                hint.append([CGPoint(x: 350, y: 0), CGPoint(x: 320, y: 480)])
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

    // MARK: 进度直条（七轮起墨彩也只剩一条，与墨黑同轨）
    //
    // 12-30 起行程进度不再是环——方屏四条边是直的，进度改成贴边的直线条；五轮按用户要求
    // 把路口倒计时也改成第二条直条（贴行程条对边），六轮按用户要求把最后留下的那圈贴屏缘
    // 超速红圈整块删掉（连同 strokeArc 助手，本视图已无任何圆弧描边）。七轮按用户反馈
    // 「怎么左右都有条了」把第二条倒计时条整个删掉：墨黑主题本来就只有一条（RoundFace
    // 只在 1611 行画行程条），倒计时仍由转向卡的数字与近档橙色表达。六轮那次删的是画在
    // Canvas 上的整圈描边，不是任何进度语义：超速状态仍由车速数字变红体现，测速牌本身的
    // 黑底/红环/白面三块圆片照旧，固件对应物是 nav_theme_motonav.cpp 的 draw_edge_ring
    // ——那是 466 圆屏那一代的设计，480 方屏分支（shared/nav_ui）本来就没有边缘环，
    // nav_style 20 落到 navigation_layout 的 case 0，进度只有贴边直条，所以设备端无需改动。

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

    /// 当前位置游标（12-30 七轮补）。固件导航页有 ui.nav_marker —— 26×29 的对象按
    /// ui.map_angle 旋转、由 draw_vehicle_marker 画「深灰 0x333333 描边三角 + 纯白芯三角」，
    /// 落点在车头锚点（480 方屏分支 kClassicRiderX/Y 233,308）。本视图此前只画了地图四层
    /// （底色 / 建筑 / 路网 / 路线），没有这枚车标，所以演示页看不到当前位置。
    /// 这里不需要再转角度：projectedRoute 已经把整条路线按 heading 旋转过，路线里的
    /// 「上」就是车头方向。落点取投影锚点 (240, 316) 而不是 route 的第一个点 ——
    /// nav_core.cpp 的 kBehindRiderM = 55 让折线从骑手后方 55 m 起画（按 0.587 px/m
    /// 折到屏上就是偏低约 32 px），锚点才是骑手自己。没有路线时整枚隐藏，
    /// 不凭空多出一个箭头 —— 固件那边同样是路线点不足 2 个就把 nav_marker 置 HIDDEN
    /// （固件 moto_nav_ui.cpp 的 update_route_geometry()：count < 2 就 add_flag HIDDEN，
///  末尾 if(!classic_root) 才 remove_flag —— 经典 HUD 顶着的时候这枚仍然藏着。
///  按函数名引用，不钉行号，免得固件那边插几行注释就对不上。）
    /// 尺寸照固件 layout 0 档：half px(10)、tip = half + 4、tail 5，外框各 +2。
    private var positionMarker: some View {
        guard ride.route.count >= 2 else { return AnyView(EmptyView()) }
        return AnyView(
            Canvas { context, _ in
                let p = CGPoint(x: K.cx, y: K.riderY)
                func tri(_ half: CGFloat, _ tip: CGFloat, _ tail: CGFloat, _ hex: Int) {
                    var path = Path()
                    path.move(to: CGPoint(x: p.x, y: p.y - tip))
                    path.addLine(to: CGPoint(x: p.x - half, y: p.y + tail))
                    path.addLine(to: CGPoint(x: p.x + half, y: p.y + tail))
                    path.closeSubpath()
                    context.fill(path, with: .color(col(hex)))
                    context.stroke(path, with: .color(col(hex)),
                                   style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }
                tri(12, 16, 7, C.markerEdge)
                tri(10, 14, 5, C.white)
            }
            .frame(width: K.canvas, height: K.canvas)
        )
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
