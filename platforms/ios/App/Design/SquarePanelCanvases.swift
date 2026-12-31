import SwiftUI
import UIKit

/// 方屏「非导航页」的手机侧画布：车速、音乐、车辆姿态、等待页。
///
/// 三份设计稿（桌面 乐鑫-车速设计 / 乐鑫-音乐页面设计 / 乐鑫-车辆姿态设计）是
/// HTML+SVG 定稿，这里按稿内数值逐条搬到 480×480 栅格上，用于首页「固件模拟」
/// 里的镜像预览。数值出处写在每一段注释里，改动必须同步设备侧
/// （`shared/nav_ui`）与设计稿，不要只改一头。
///
/// 12-31 八轮（需求 3、4）：新建。画布是纯函数式的——所有动画量由调用方
/// 通过 `clock`（秒）注入，画布内部不起定时器，避免多页同时刷新。

// MARK: - 共用绘制工具

enum SquarePaint {
    static let side: CGFloat = 480
    /// 面板真实圆角（与 RoundFace.corner 同档）。设计稿各自的 stage 圆角
    /// （车速/音乐 26、姿态 22）是网页截图用的，装到真屏上应按玻璃圆角裁。
    static let corner: CGFloat = 44
    /// 两份表盘设计稿的圆心都在 y=238，不是 240（车速与姿态同款）。
    static let dialCenter = CGPoint(x: 240, y: 238)
    static let dialRadius: CGFloat = 206

    static func color(_ hex: Int, _ opacity: Double = 1) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
            .opacity(opacity)
    }

    /// 设计稿的角度约定：0° 指 12 点，顺时针为正，等于 SVG 里的 `deg - 90`。
    static func point(_ radius: CGFloat, deg: Double, center: CGPoint = SquarePaint.dialCenter) -> CGPoint {
        let a = (deg - 90) * Double.pi / 180
        return CGPoint(x: center.x + radius * CGFloat(cos(a)),
                       y: center.y + radius * CGFloat(sin(a)))
    }

    /// 圆弧。`Path.addArc` 的 clockwise 参数在 y 向下的坐标里极易写反
    /// （同一个坑见 MotoMarkGeometry.routeCenterline 的注释），这里按 1.5°
    /// 采样成折线：方向没有歧义，12px 线宽下看不出棱角。
    static func arc(_ radius: CGFloat, from: Double, to: Double,
                    center: CGPoint = SquarePaint.dialCenter) -> Path {
        var path = Path()
        let span = to - from
        let steps = max(2, Int(abs(span) / 1.5))
        for index in 0 ... steps {
            let deg = from + span * Double(index) / Double(steps)
            let p = point(radius, deg: deg, center: center)
            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }

    /// CSS `linear-gradient(θdeg, …)` 的起止点：0deg 朝上、90deg 朝右，
    /// 渐变线长度 = |w·sinθ| + |h·cosθ|。
    static func linearEndpoints(_ angleDeg: Double, size: CGSize) -> (CGPoint, CGPoint) {
        let t = angleDeg * Double.pi / 180
        let dx = CGFloat(sin(t))
        let dy = -CGFloat(cos(t))
        let length = abs(size.width * dx) + abs(size.height * dy)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        return (CGPoint(x: center.x - dx * length / 2, y: center.y - dy * length / 2),
                CGPoint(x: center.x + dx * length / 2, y: center.y + dy * length / 2))
    }

    /// CSS `radial-gradient(rx ry at cx cy, …)`：先把单位圆拉伸成椭圆再填色，
    /// 省掉 GraphicsContext 没有椭圆径向渐变的问题。
    static func ellipseGradient(_ context: inout GraphicsContext, center: CGPoint,
                                rx: CGFloat, ry: CGFloat, stops: [Gradient.Stop]) {
        var layer = context
        layer.translateBy(x: center.x, y: center.y)
        layer.scaleBy(x: rx, y: ry)
        let rect = CGRect(x: -1, y: -1, width: 2, height: 2)
        layer.fill(Path(ellipseIn: rect),
                   with: .radialGradient(Gradient(stops: stops),
                                         center: .zero, startRadius: 0, endRadius: 1))
    }

    /// 设计稿里的 3px 点阵噪声（opacity .055、mix-blend-mode overlay）。
    /// 逐点画要两万次填充，这里烘一张 48×48 的图平铺。
    static let noiseTile: UIImage = {
        let size = 48
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { ctx in
            UIColor.clear.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            UIColor(white: 1, alpha: 1).setFill()
            for y in 0 ..< size / 3 {
                for x in 0 ..< size / 3 {
                    // CSS: radial-gradient(rgba(255,255,255,.9) .5px, transparent .6px)
                    let rect = CGRect(x: CGFloat(x * 3) + 1.2, y: CGFloat(y * 3) + 1.2,
                                      width: 0.6, height: 0.6)
                    ctx.cgContext.fillEllipse(in: rect)
                }
            }
        }
    }()

    /// 设计稿的数字字体栈是 `"Bahnschrift","DIN Alternate",sans-serif`，
    /// iOS 自带 DIN Alternate（只有 Bold 一档），拿不到时自动回落到系统字体。
    static func numeral(_ size: CGFloat) -> Font { .custom("DIN Alternate", size: size) }
}

// MARK: - 车速页（speed_cluster_aggressive.html）

/// 车速页数据。设计稿里转速/挡位/驾驶模式都是从车速推出来的，所以这三项
/// 允许为空，空着就按稿内公式现算；接了 OBD（0x2F）之后由真实值覆盖。
struct SquareSpeedFace: Equatable {
    static let maxValue: Double = 240
    static let hotValue: Double = 150
    static let redlineValue: Double = 195
    static let startDeg: Double = -135
    static let sweepDeg: Double = 270

    var speedKPH: Double = 0
    var rpm: Int?
    var gear: String?
    var mode: String?
    var clockText = "10:24"
    var tempText = "23°C"
    var coolantC: Int?
    var batteryV: Double?

    var rpmText: String {
        String((rpm ?? Int((speedKPH * 37.2 / 10).rounded()) * 10))
    }

    var gearText: String { gear ?? (speedKPH < 1 ? "P" : "D") }

    /// 稿内 render()：≥195 TRACK、≥150 SPORT、>90 NORMAL，其余 ECO。
    var modeText: String {
        mode ?? (speedKPH >= Self.redlineValue ? "TRACK"
            : speedKPH >= Self.hotValue ? "SPORT"
            : speedKPH > 90 ? "NORMAL" : "ECO")
    }

    var isHot: Bool { speedKPH >= Self.hotValue }
    var isAlarm: Bool { speedKPH >= Self.redlineValue }
    /// 0…1，进度弧与指针共用。
    var fraction: Double { min(1, max(0, speedKPH / Self.maxValue)) }

    /// 左角显示水温，右角显示电压；没有 OBD 时留空（设备侧同理）。
    var leftCorner: (String, String, String)? {
        guard let coolantC else { return nil }
        return ("水温", "\(coolantC)", "°C")
    }

    var rightCorner: (String, String, String)? {
        guard let batteryV else { return nil }
        return ("电压", String(format: "%.1f", batteryV), "V")
    }
}

/// 车速页：底图 + 表盘走 Canvas，大字走视图层（渐变字与负字距 Canvas 做不到）。
struct SquareSpeedCanvas: View {
    let face: SquareSpeedFace

    var body: some View {
        ZStack {
            SquareSpeedPlate(face: face)
            SquareSpeedTopBar(face: face)
            SquareSpeedReadout(face: face)
            SquareTachReadout(face: face)
            SquareSpeedCorners(face: face)
            SquareSpeedRim(alarm: face.isAlarm)
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .clipShape(RoundedRectangle(cornerRadius: SquarePaint.corner, style: .continuous))
    }
}

/// 激烈驾驶版的底子：深黑 + 底部红热 + 左上橙光 + 右下深红，再叠点阵噪声。
private struct SquareSpeedPlate: View {
    let face: SquareSpeedFace

    var body: some View {
        Canvas { context, size in
            // linear-gradient(165deg,#0B0709 0%,#070507 52%,#040305 100%)
            let ends = SquarePaint.linearEndpoints(165, size: size)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(stops: [
                    .init(color: SquarePaint.color(0x0B0709), location: 0),
                    .init(color: SquarePaint.color(0x070507), location: 0.52),
                    .init(color: SquarePaint.color(0x040305), location: 1),
                ]),
                startPoint: ends.0, endPoint: ends.1))
            // radial-gradient(120% 82% at 50% 116%, rgba(255,36,32,.34) → 62% 透明)
            SquarePaint.ellipseGradient(&context,
                                        center: CGPoint(x: size.width * 0.5, y: size.height * 1.16),
                                        rx: size.width * 1.2, ry: size.height * 0.82,
                                        stops: [.init(color: Color.red.opacity(0.34), location: 0),
                                                .init(color: Color.red.opacity(0), location: 0.62)])
            SquarePaint.ellipseGradient(&context,
                                        center: CGPoint(x: size.width * 0.06, y: size.height * 0.04),
                                        rx: size.width * 0.7, ry: size.height * 0.6,
                                        stops: [.init(color: SquarePaint.color(0xFF6800, 0.20), location: 0),
                                                .init(color: SquarePaint.color(0xFF6800, 0), location: 0.58)])
            SquarePaint.ellipseGradient(&context,
                                        center: CGPoint(x: size.width * 0.96, y: size.height * 0.88),
                                        rx: size.width * 0.6, ry: size.height * 0.5,
                                        stops: [.init(color: SquarePaint.color(0xDC0028, 0.20), location: 0),
                                                .init(color: SquarePaint.color(0xDC0028, 0), location: 0.62)])
            drawCluster(&context)
        }
        .overlay(
            Image(uiImage: SquarePaint.noiseTile)
                .resizable(resizingMode: .tile)
                .opacity(0.055)
                .blendMode(.overlay)
                .allowsHitTesting(false)
        )
    }

    /// 表盘：轨道、红区、进度弧、刻度、数字、端点光点。
    private func drawCluster(_ context: inout GraphicsContext) {
        let r = SquarePaint.dialRadius
        let center = SquarePaint.dialCenter
        let start = SquareSpeedFace.startDeg
        let sweep = SquareSpeedFace.sweepDeg
        let maxV = SquareSpeedFace.maxValue
        let redline = SquareSpeedFace.redlineValue

        // 刻度：i=0..12、v=i*20，跳过 0 与 240；每 3 格一档主刻度。
        for index in 0 ... 12 {
            let value = Double(index * 20)
            if value == 0 || value == maxV { continue }
            let deg = start + sweep * (value / maxV)
            let major = index % 3 == 0
            let outer = SquarePaint.point(r - 15, deg: deg, center: center)
            let inner = SquarePaint.point(r - (major ? 30 : 23), deg: deg, center: center)
            var tick = Path()
            tick.move(to: outer)
            tick.addLine(to: inner)
            context.stroke(tick,
                           with: .color(major ? Color(red: 1, green: 140 / 255, blue: 110 / 255).opacity(0.60)
                                               : Color(red: 1, green: 110 / 255, blue: 90 / 255).opacity(0.24)),
                           style: StrokeStyle(lineWidth: major ? 2.4 : 1.2, lineCap: .round))
            guard major else { continue }
            let label = SquarePaint.point(r - 48, deg: deg, center: center)
            context.draw(
                Text("\(Int(value))")
                    .font(SquarePaint.numeral(11))
                    .foregroundColor(value >= redline
                                     ? Color(red: 1, green: 60 / 255, blue: 60 / 255).opacity(0.95)
                                     : Color(red: 1, green: 165 / 255, blue: 140 / 255).opacity(0.46)),
                at: CGPoint(x: label.x, y: label.y + 4)
            )
        }

        // 轨道 rgba(255,90,70,.10)，整圈画一遍。
        context.stroke(SquarePaint.arc(r, from: start, to: start + sweep, center: center),
                       with: .color(Color(red: 1, green: 90 / 255, blue: 70 / 255).opacity(0.10)),
                       style: StrokeStyle(lineWidth: 12, lineCap: .round))

        // 红区 #FF2A2E→#FF0018：稿内 opacity .55 + feGaussianBlur(9)，
        // 所以先叠一层模糊的同色弧当辉光，再画实弧。
        let dangerStart = start + sweep * (redline / maxV)
        let dangerEnds = SquarePaint.arc(r, from: dangerStart, to: start + sweep, center: center)
        let dangerShading = GraphicsContext.Shading.linearGradient(
            Gradient(stops: [.init(color: SquarePaint.color(0xFF2A2E), location: 0),
                             .init(color: SquarePaint.color(0xFF0018), location: 1)]),
            startPoint: CGPoint(x: center.x - r, y: center.y), endPoint: CGPoint(x: center.x + r, y: center.y))
        var dangerGlow = context
        dangerGlow.addFilter(.blur(radius: 9))
        dangerGlow.opacity = 0.55
        dangerGlow.stroke(dangerEnds, with: dangerShading,
                          style: StrokeStyle(lineWidth: 12, lineCap: .round))
        context.opacity = 0.55
        context.stroke(dangerEnds, with: dangerShading,
                       style: StrokeStyle(lineWidth: 12, lineCap: .round))
        context.opacity = 1

        let f = face.fraction
        if f > 0.0001 {
            let prog = SquarePaint.arc(r, from: start, to: start + sweep * f, center: center)
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(stops: [.init(color: SquarePaint.color(0xFF3D2E), location: 0),
                                 .init(color: SquarePaint.color(0xFF7A18), location: 0.42),
                                 .init(color: SquarePaint.color(0xFFC300), location: 0.78),
                                 .init(color: SquarePaint.color(0xFFF0B8), location: 1)]),
                // SVG gSpeed：x1=0 y1=1 → x2=1 y2=0，即从左下扫到右上。
                startPoint: CGPoint(x: center.x - r, y: center.y + r),
                endPoint: CGPoint(x: center.x + r, y: center.y - r))
            var glow = context
            glow.addFilter(.blur(radius: 9))
            glow.stroke(prog, with: shading, style: StrokeStyle(lineWidth: 12, lineCap: .round))
            context.stroke(prog, with: shading, style: StrokeStyle(lineWidth: 12, lineCap: .round))

            // 端点：r15 的径向光晕 + r5 的实心点。
            let tip = SquarePaint.point(r, deg: start + sweep * f, center: center)
            var halo = context
            halo.translateBy(x: tip.x, y: tip.y)
            halo.scaleBy(x: 15, y: 15)
            halo.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                      with: .radialGradient(
                          Gradient(stops: [.init(color: SquarePaint.color(0xFFF8EC, 1), location: 0),
                                           .init(color: SquarePaint.color(0xFFD8A8, 0.52), location: 0.38),
                                           .init(color: SquarePaint.color(0xFF8A3C, 0.16), location: 0.72),
                                           .init(color: SquarePaint.color(0xFF6A18, 0), location: 1)]),
                          center: .zero, startRadius: 0, endRadius: 1))
            context.fill(Path(ellipseIn: CGRect(x: tip.x - 5, y: tip.y - 5, width: 10, height: 10)),
                         with: .color(SquarePaint.color(0xFFFCF4)))
        }
    }
}

/// 顶栏：时间 / 挡位块+模式 / 天气。top:20，左右各 26，行高取挡位块的 26。
private struct SquareSpeedTopBar: View {
    let face: SquareSpeedFace

    var body: some View {
        ZStack {
            Text(face.clockText)
                .font(SquarePaint.numeral(19))
                .tracking(0.5)
                .foregroundColor(Color(red: 1, green: 220 / 255, blue: 210 / 255).opacity(0.80))
                .frame(width: 200, alignment: .leading)
                .position(x: 126, y: 33)
            HStack(spacing: 7) {
                Text(face.gearText)
                    .font(SquarePaint.numeral(14))
                    .foregroundColor(SquarePaint.color(0xFFF3EF))
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LinearGradient(colors: face.isAlarm
                                                 ? [SquarePaint.color(0xFF3A46), SquarePaint.color(0xB00615)]
                                                 : [SquarePaint.color(0xFF5A3C), SquarePaint.color(0xD0091C)],
                                                 startPoint: .top, endPoint: .bottom))
                    )
                    .shadow(color: SquarePaint.color(face.isAlarm ? 0xFF1428 : 0xFF1E28,
                                                    face.isAlarm ? 0.85 : 0.65), radius: 10)
                Text(face.modeText)
                    .font(.system(size: 10.5, weight: .regular))
                    .tracking(2)
                    .foregroundColor(Color(red: 1, green: 236 / 255, blue: 228 / 255).opacity(0.88))
            }
            .position(x: 240, y: 33)
            // 稿内 weather = 16px 太阳图标 + 19px 温度，右边界距屏边 26。
            HStack(spacing: 7) {
                Image(systemName: "sun.max")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(Color(red: 1, green: 170 / 255, blue: 150 / 255).opacity(0.50))
                    .frame(width: 13, height: 13)
                Text(face.tempText)
                    .font(SquarePaint.numeral(19))
                    .foregroundColor(Color(red: 1, green: 190 / 255, blue: 170 / 255).opacity(0.62))
            }
            .frame(width: 200, alignment: .trailing)
            .position(x: 354, y: 33)
        }
        .allowsHitTesting(false)
    }
}

/// 142px 车速大字 + KM/H。speed-wrap: top 167、line-height .92。
private struct SquareSpeedReadout: View {
    let face: SquareSpeedFace

    var body: some View {
        ZStack {
            Text("\(Int(face.speedKPH.rounded()))")
                .font(SquarePaint.numeral(142))
                .kerning(-4)
                .foregroundColor(face.isAlarm ? SquarePaint.color(0xFF2E36) : .white)
                .shadow(color: SquarePaint.color(0xFF4620, face.isAlarm ? 0.75 : 0.45), radius: 23)
                .shadow(color: SquarePaint.color(0xFF7828, face.isAlarm ? 0.55 : 0.30), radius: 9)
                .shadow(color: .black.opacity(0.70), radius: 14, x: 0, y: 6)
                .position(x: 240, y: 232)
            Text("KM / H")
                .font(.system(size: 14, weight: .regular))
                .tracking(4)
                .foregroundColor(Color(red: 1, green: 140 / 255, blue: 110 / 255).opacity(0.5))
                .position(x: 240, y: 313)
        }
    }
}

/// 331px 处的转速行：28px 渐变字 + 13.5px 的 RPM 后缀。
private struct SquareTachReadout: View {
    let face: SquareSpeedFace

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(face.rpmText)
                .font(SquarePaint.numeral(28))
                .tracking(1.2)
                .foregroundStyle(LinearGradient(
                    colors: [SquarePaint.color(0xFF3D2E), SquarePaint.color(0xFF7A18),
                             SquarePaint.color(0xFFC300), SquarePaint.color(0xFFF0B8)],
                    startPoint: .leading, endPoint: .trailing))
                .shadow(color: SquarePaint.color(0xFF461A, face.isHot ? 0.60 : 0.45), radius: 10)
            Text("RPM")
                .font(.system(size: 13.5, weight: .semibold))
                .tracking(2.8)
                .foregroundStyle(LinearGradient(
                    colors: [SquarePaint.color(0xFF3D2E), SquarePaint.color(0xFF7A18),
                             SquarePaint.color(0xFFC300), SquarePaint.color(0xFFF0B8)],
                    startPoint: .leading, endPoint: .trailing))
        }
        .position(x: 240, y: 345)
    }
}

/// 底部左右两角：水温 / 电压。bottom 28，左右 22，宽 92，居中。
private struct SquareSpeedCorners: View {
    let face: SquareSpeedFace

    var body: some View {
        ZStack {
            corner(face.leftCorner, x: 68)
            corner(face.rightCorner, x: 412)
        }
    }

    private func corner(_ data: (String, String, String)?, x: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text(data?.0 ?? "--")
                .font(.system(size: 9, weight: .regular))
                .tracking(1.6)
                .foregroundColor(Color(red: 1, green: 150 / 255, blue: 130 / 255).opacity(0.42))
            (Text(data?.1 ?? "--")
                .font(SquarePaint.numeral(19))
                .foregroundColor(.white)
             + Text(data.map { "\($0.2)" } ?? "")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(Color(red: 1, green: 170 / 255, blue: 150 / 255).opacity(0.55)))
                .padding(.top, 3)
                .shadow(color: SquarePaint.color(0xFF5028, 0.35), radius: 8)
            LinearGradient(colors: [SquarePaint.color(0xFF3D2E), SquarePaint.color(0xFFC300)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: 22, height: 2)
                .clipShape(Capsule())
                .padding(.top, 7)
        }
        .frame(width: 92)
        .position(x: x, y: 431)
    }
}

/// 内压暗角 + 红色边缘轮廓；≥195 时按稿内 alarmRim 1.1s 呼吸。
private struct SquareSpeedRim: View {
    let alarm: Bool

    var body: some View {
        // .animation(minimumInterval:paused:) 的 paused: 是 iOS 17 才有的，
        // 这里用分支把「不呼吸就不计时」做掉。
        Group {
            if alarm {
                TimelineView(.animation(minimumInterval: 1 / 24)) { proxy in
                    rim(0.5 - 0.5 * cos(proxy.date.timeIntervalSinceReferenceDate / 1.1 * 2 * Double.pi))
                }
            } else {
                rim(0)
            }
        }
        .allowsHitTesting(false)
    }

    private func rim(_ phase: Double) -> some View {
        let lit = SquarePaint.color(0xFF1418, 0.16 + 0.18 * phase)
        return ZStack {
            Rectangle().fill(RadialGradient(
                stops: [Gradient.Stop(color: .black.opacity(0), location: 0.62),
                        Gradient.Stop(color: lit, location: 1)],
                center: .center, startRadius: 60, endRadius: 300))
            Rectangle().fill(RadialGradient(
                stops: [Gradient.Stop(color: .black.opacity(0), location: 0.86),
                        Gradient.Stop(color: .black.opacity(0.92), location: 1)],
                center: .center, startRadius: 60, endRadius: 300))
        }
    }
}

// MARK: - 音乐页（lyrics_float_v10_anim.html）

/// 悬浮歌词页数据。槽位表、时间轴和长句平移全部照搬稿内 JS。
struct SquareMusicFace: Equatable {
    /// 稿内默认 7 句（《起风了》），第 4 句是长句。
    static let defaultLines = [
        "这一路上走走停停",
        "顺着少年漂流的痕迹",
        "我曾难自拔于世界之大",
        "我曾难自拔于世界之大也沉溺于其中梦话",
        "也沉溺于其中梦话",
        "不得真假 不做挣扎",
        "我仍感叹于世界之大",
    ]
    static let longIndex = 3
    static let phaseOne = 2600.0
    static let transition = 600.0
    static let phaseThree = 3200.0
    static let transitionTwo = 600.0
    static var cycle: Double { phaseOne + transition + phaseThree + transitionTwo }

    var lines: [String] = SquareMusicFace.defaultLines
    var longIndex = SquareMusicFace.longIndex
    var title = "起风了"
    var artist = "买辣椒也用券"
    /// 页内时间轴位置（秒），由调用方喂；取模在画布里做。
    var clock: Double = 0

    /// 槽位样式表（稿内 S 表），-1 与 5 是进出场虚位。
    struct Slot {
        var x: Double
        var y: Double
        var size: Double
        var o: Double
        var b: Double
        var weight: Int
    }

    static let slots: [Int: Slot] = [
        -1: Slot(x: 110, y: -34, size: 21, o: 0, b: 1.7, weight: 600),
        0: Slot(x: 90, y: 26, size: 21, o: 0.20, b: 1.7, weight: 600),
        1: Slot(x: 48, y: 82, size: 28, o: 0.52, b: 0.30, weight: 700),
        2: Slot(x: -35, y: 168, size: 44, o: 1, b: 0, weight: 800),
        3: Slot(x: 98, y: 250, size: 29, o: 0.58, b: 0.22, weight: 700),
        4: Slot(x: 58, y: 314, size: 21, o: 0.22, b: 1.7, weight: 600),
        5: Slot(x: 96, y: 382, size: 21, o: 0, b: 1.7, weight: 600),
    ]
}

/// 时间轴上某一刻的墙状态：每句的槽位、当前句、演唱进度。
struct SquareLyricTimeline: Equatable {
    var slots: [Double]
    var current: Int
    var fill: Double

    /// 稿内 timeline(t)：P1 静止 → TR 平移 → P3 静止（新句进来）→ TR2 回移。
    static func at(_ seconds: Double, lineCount: Int) -> SquareLyricTimeline {
        let p1 = SquareMusicFace.phaseOne
        let tr = SquareMusicFace.transition
        let p3 = SquareMusicFace.phaseThree
        let tr2 = SquareMusicFace.transitionTwo
        let cycle = p1 + tr + p3 + tr2
        let t = (seconds * 1000).truncatingRemainder(dividingBy: cycle)
        func ease(_ p: Double) -> Double {
            p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
        }
        var shifted = 0.0
        if t < p1 {
            shifted = 0
            return SquareLyricTimeline(slots: (0 ..< lineCount).map { Double($0) },
                                       current: 2, fill: t / p1)
        }
        if t < p1 + tr {
            shifted = ease((t - p1) / tr)
        } else if t < p1 + tr + p3 {
            return SquareLyricTimeline(slots: (0 ..< lineCount).map { Double($0) - 1 },
                                       current: 3, fill: (t - p1 - tr) / p3)
        } else {
            shifted = ease((t - p1 - tr - p3) / tr2)
        }
        let offset = t < p1 + tr ? -shifted : shifted
        return SquareLyricTimeline(slots: (0 ..< lineCount).map { Double($0) + offset },
                                   current: t < p1 + tr ? 3 : 2, fill: 0)
    }

    /// 稿内 styleAt(s)：相邻两槽线性插值，z 只给最靠近当前槽的那几句。
    static func style(at slot: Double) -> (x: Double, y: Double, size: Double,
                                           opacity: Double, blur: Double, weight: Int, z: Double) {
        let s = min(5, max(-1, slot))
        let lo = Int(min(4, max(-1, floor(s))))
        let hi = Int(min(5, max(-1, lo + 1)))
        let p = s - Double(lo)
        guard let a = SquareMusicFace.slots[lo], let b = SquareMusicFace.slots[hi] else {
            return (x: 0, y: 0, size: 21, opacity: 0, blur: 1.7, weight: 600, z: 0)
        }
        func lerp(_ x: Double, _ y: Double) -> Double { x + (y - x) * p }
        return (x: lerp(a.x, b.x), y: lerp(a.y, b.y), size: lerp(a.size, b.size),
                opacity: lerp(a.o, b.o), blur: lerp(a.b, b.b),
                weight: s < 1.5 ? 600 : 700,
                z: 92 * min(1, max(0, 1 - abs(s - 2))))
    }
}

/// 音乐页：落日背景 + 3D 歌词墙 + 底部曲名。
struct SquareLyricsCanvas: View {
    let face: SquareMusicFace

    var body: some View {
        let timeline = SquareLyricTimeline.at(face.clock, lineCount: face.lines.count)
        ZStack {
            SquareSunsetBackdrop(blur: 31)
            SquareLyricsScrim()
            SquareLyricsWall(face: face, timeline: timeline)
            SquareLyricsCaption(face: face)
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .clipShape(RoundedRectangle(cornerRadius: SquarePaint.corner, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
}

/// 稿内的落日海面：天空渐变、太阳、山脊、海面、倒影、小船。
/// 整块按 CSS `filter: blur(26/31px)` 糊掉当封面底。
struct SquareSunsetBackdrop: View {
    var blur: CGFloat = 31

    var body: some View {
        ZStack {
            sky
            sun
            hills
            sea
            reflection
            boat
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        // inset:-10% → 528×528 居中，再模糊，边缘不会糊进画面里。
        .scaleEffect(1.2)
        .blur(radius: blur)
        .brightness(-0.08)
        .allowsHitTesting(false)
    }

    private var sky: some View {
        let stops: [Gradient.Stop] = [
            .init(color: SquarePaint.color(0xFFE0AE), location: 0),
            .init(color: SquarePaint.color(0xFBAE77), location: 0.26 / 0.66),
            .init(color: SquarePaint.color(0xEE7E6B), location: 0.52 / 0.66),
            .init(color: SquarePaint.color(0xB0556F), location: 0.76 / 0.66),
            .init(color: SquarePaint.color(0x5C3B72), location: 1),
        ]
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(width: 480, height: 317)   // height:66%
            .position(x: 240, y: 158.5)
    }

    private var sun: some View {
        Circle().fill(RadialGradient(
            stops: [.init(color: SquarePaint.color(0xFFF7DE), location: 0),
                    .init(color: SquarePaint.color(0xFFD79A), location: 0.44),
                    .init(color: SquarePaint.color(0xFFD79A, 0), location: 0.72)],
            center: .center, startRadius: 0, endRadius: 52))
            .frame(width: 104, height: 104)
            .opacity(0.85)
            // left:50% 且没有位移 → 左边贴中线，圆心在 292。
            .position(x: 240 + 52, y: 48 + 52)
    }

    private var hills: some View {
        // Path 的构造闭包只有 (inout Path) -> () 一个参数，画幅尺寸按稿内的
        // 518.4 × 86.4 直接算，不能像 Canvas 那样从闭包里拿 size。
        let w: CGFloat = 518.4
        let h: CGFloat = 86.4
        let pts: [(CGFloat, CGFloat)] = [
            (0, 0.62), (0.12, 0.40), (0.24, 0.56), (0.36, 0.30), (0.49, 0.50),
            (0.62, 0.34), (0.74, 0.52), (0.86, 0.38), (1, 0.58), (1, 1), (0, 1),
        ]
        var shape = Path()
        // Path 的布局尺寸 = 包围盒，先沿 x=0 顶到 (0,0) 把它撑成 518.4 × 86.4，
        // 这条竖边零面积，形状不变。
        shape.move(to: CGPoint(x: 0, y: 0))
        for item in pts {
            shape.addLine(to: CGPoint(x: item.0 * w, y: item.1 * h))
        }
        shape.closeSubpath()
        return shape
            .fill(LinearGradient(colors: [
                Color(red: 58 / 255, green: 32 / 255, blue: 62 / 255).opacity(0.9),
                Color(red: 38 / 255, green: 20 / 255, blue: 44 / 255).opacity(0.98),
            ], startPoint: .top, endPoint: .bottom))
            .frame(width: w, height: h)         // left/right:-4%，height:18%
            .position(x: 240, y: 278.4 + 43.2)
    }

    private var sea: some View {
        LinearGradient(stops: [
            .init(color: SquarePaint.color(0x43305C), location: 0),
            .init(color: SquarePaint.color(0x241A3F), location: 0.42),
            .init(color: SquarePaint.color(0x100B22), location: 1),
        ], startPoint: .top, endPoint: .bottom)
            .frame(width: 480, height: 134.4)  // top:72% → 底部
            .position(x: 240, y: 345.6 + 67.2)
    }

    /// 水面反光：repeating-linear-gradient 的横条纹 + 椭圆遮罩
    /// （radial-gradient(ellipse at 50% 12%, #000 18%, transparent 74%)）。
    /// Canvas 没有 alpha 遮罩，所以把遮罩折算成每条条纹自身的透明度。
    private var reflection: some View {
        Canvas { context, size in
            let focus = CGPoint(x: size.width / 2, y: size.height * 0.12)
            let rx = size.width * 1.41
            let ry = size.height * 1.41
            var y = 0.0
            while y < size.height {
                let center = CGPoint(x: size.width / 2, y: y + 1.5)
                let dx = (center.x - focus.x) / rx
                let dy = (center.y - focus.y) / ry
                let d = Double(sqrt(dx * dx + dy * dy))
                let alpha = min(1, max(0, (0.74 - d) / (0.74 - 0.18))) * 0.5
                if alpha > 0.001 {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 3)),
                                 with: .color(SquarePaint.color(0xFFC488, alpha)))
                }
                y += 11
            }
        }
        .frame(width: 110, height: 153.6)
        .position(x: 240, y: 350.4 + 76.8)
    }

    private var boat: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(SquarePaint.color(0x160E22))
            .frame(width: 52, height: 9)
            .position(x: 225.6 + 26, y: 333.6 + 4.5)
    }
}

/// 压在背景上的三层遮罩，把歌词衬出来。
private struct SquareLyricsScrim: View {
    var body: some View {
        Canvas { context, size in
            SquarePaint.ellipseGradient(&context,
                                        center: CGPoint(x: size.width * 0.32, y: size.height * 0.5),
                                        rx: size.width * 0.64, ry: size.height * 0.7,
                                        stops: [.init(color: Color(red: 5 / 255, green: 3 / 255, blue: 10 / 255).opacity(0.44), location: 0),
                                                .init(color: Color(red: 5 / 255, green: 3 / 255, blue: 10 / 255).opacity(0.20), location: 0.44),
                                                .init(color: Color(red: 5 / 255, green: 3 / 255, blue: 10 / 255).opacity(0), location: 0.70)])
            SquarePaint.ellipseGradient(&context, center: CGPoint(x: size.width / 2, y: size.height / 2),
                                        rx: size.width * 0.72, ry: size.height * 0.72,
                                        stops: [.init(color: .black.opacity(0), location: 0.22),
                                                .init(color: Color(red: 3 / 255, green: 2 / 255, blue: 6 / 255).opacity(0.58), location: 1)])
            let ends = SquarePaint.linearEndpoints(180, size: size)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color(red: 6 / 255, green: 4 / 255, blue: 12 / 255).opacity(0.42), location: 0),
                    .init(color: Color(red: 6 / 255, green: 4 / 255, blue: 12 / 255).opacity(0.06), location: 0.26),
                    .init(color: Color(red: 6 / 255, green: 4 / 255, blue: 12 / 255).opacity(0.22), location: 0.60),
                    .init(color: Color(red: 4 / 255, green: 3 / 255, blue: 9 / 255).opacity(0.90), location: 1),
                ]), startPoint: ends.0, endPoint: ends.1))
        }
        .allowsHitTesting(false)
    }
}

/// 3D 歌词墙。perspective:340 / origin 36% 44%，墙整体
/// translate3d(46,-6,-20) rotateY(-24) rotateX(7) rotateZ(-2)，当前句反向转回正面。
private struct SquareLyricsWall: View {
    let face: SquareMusicFace
    let timeline: SquareLyricTimeline

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(face.lines.enumerated()), id: \.offset) { index, line in
                lineView(index: index, line: line)
            }
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side, alignment: .topLeading)
        .offset(x: 46, y: -6)
        .rotation3DEffect(.degrees(-24), axis: (x: 0, y: 1, z: 0), perspective: 1.41)
        .rotation3DEffect(.degrees(7), axis: (x: 1, y: 0, z: 0), perspective: 1.41)
        .rotation3DEffect(.degrees(-2), axis: (x: 0, y: 0, z: 1))
        .mask(edgeFade)
        .allowsHitTesting(false)
    }

    /// 长句在场时两侧做 34px 文字级渐隐（稿内 .maskwrap.long）。
    private var edgeFade: some View {
        let stops: [Gradient.Stop] = timeline.current == face.longIndex
            ? [.init(color: .clear, location: 0), .init(color: .black, location: 34 / 480),
               .init(color: .black, location: 1 - 34 / 480), .init(color: .clear, location: 1)]
            : [.init(color: .black, location: 0), .init(color: .black, location: 1)]
        return LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
    }

    @ViewBuilder
    private func lineView(index: Int, line: String) -> some View {
        let slot = index < timeline.slots.count ? timeline.slots[index] : 9
        let style = SquareLyricTimeline.style(at: slot)
        let isCurrent = abs(slot - 2) < 0.02
        let pan = (index == face.longIndex && isCurrent)
            ? 40 - 260 * min(1, max(0, timeline.fill)) : 0
        let near = min(1, max(0, 1 - abs(slot - 2)))
        // 稿内 bob = sin(t/900)*1.2（毫秒）。
        let bob = sin(face.clock * 1000 / 900) * 1.2
        SquareKaraokeLine(text: line, size: style.size, weight: style.weight,
                          blur: style.blur, gradient: isCurrent ? karaokeFill : nil,
                          glow: isCurrent)
            .frame(width: 480, height: style.size * 1.36, alignment: .leading)
            .offset(x: style.x + pan, y: style.y + bob)
            .rotation3DEffect(.degrees(24 * near), axis: (x: 0, y: 1, z: 0),
                              anchor: .leading, perspective: 1.41)
            .rotation3DEffect(.degrees(-7 * near), axis: (x: 1, y: 0, z: 0),
                              anchor: .leading, perspective: 1.41)
            .opacity(min(1, max(0, style.opacity)))
            .zIndex(isCurrent ? 9 : 1)
    }

    /// 已唱到的白、没唱到的淡白，切分点随 fill 走（稿内 karaoke 渐变）。
    private var karaokeFill: LinearGradient {
        let split = min(1, max(0, timeline.fill)) * 100
        let before = max(split - 0.6, 0) / 100
        let after = min(split + 1.8, 100) / 100
        return LinearGradient(stops: [
            .init(color: .white, location: 0),
            .init(color: SquarePaint.color(0xFFFAF1), location: before),
            .init(color: .white.opacity(0.96), location: split / 100),
            .init(color: .white.opacity(0.30), location: after),
            .init(color: .white.opacity(0.30), location: 1),
        ], startPoint: .leading, endPoint: .trailing)
    }
}

/// 单句歌词：字号按槽位、字重 600/700/800，未唱到的部分降透明度。
private struct SquareKaraokeLine: View {
    let text: String
    let size: Double
    let weight: Int
    let blur: Double
    var gradient: LinearGradient?
    var glow: Bool

    var body: some View {
        Group {
            if let gradient {
                Text(text).foregroundStyle(gradient)
            } else {
                Text(text).foregroundColor(.white)
            }
        }
        .font(.system(size: CGFloat(size), weight: swiftWeight(weight)))
        .tracking(size > 34 ? 0.4 : 0.3)
        .lineLimit(1)
        .blur(radius: CGFloat(blur))
        .shadow(color: SquarePaint.color(0xFFB870, glow ? 0.42 : 0.0), radius: glow ? 12 : 0)
        .shadow(color: .black.opacity(glow ? 0.72 : 0.45), radius: glow ? 12 : 6,
                x: 0, y: glow ? 14 : 6)
    }

    private func swiftWeight(_ value: Int) -> Font.Weight {
        switch value {
        case ..<650: return .semibold
        case ..<760: return .bold
        default: return .heavy
        }
    }
}

/// 底部曲名/歌手，bottom:28。
private struct SquareLyricsCaption: View {
    let face: SquareMusicFace

    var body: some View {
        HStack(spacing: 7) {
            Text(face.title)
                .font(.system(size: 12.5, weight: .semibold))
                .tracking(0.8)
                .foregroundColor(.white.opacity(0.66))
            Text("—")
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.26))
            Text(face.artist)
                .font(.system(size: 11.5, weight: .regular))
                .tracking(0.6)
                .foregroundColor(.white.opacity(0.42))
        }
        .lineLimit(1)
        .position(x: 240, y: 480 - 28 - 9)
    }
}

// MARK: - 车辆姿态页（attitude_altitude.html）

/// 姿态页数据：滚转/俯仰按度、海拔按米、升降速率按 m/min。
struct SquareAttitudeFace: Equatable {
    static let maxRoll: Double = 60
    static let maxPitch: Double = 20
    static let maxVsi: Double = 30
    /// 稿内 pitch=4.6° 对应 translate(0,30) → 6.52 px/°。
    static let pixelsPerDegree: Double = 6.52
    /// 稿内 +12.6 → 上移 10px → 0.794 px/(m/min)。
    static let pixelsPerVsi: Double = 0.794

    var rollDeg: Double = 0
    var pitchDeg: Double = 0
    var altitudeM: Int = 0
    var vsiMPerMin: Double = 0
    /// iOS 拿不到在轨卫星数，稿内「GPS 14」这里改成按定位精度显示 ±米，
    /// 信号条按精度分 4 档；没有定位时精度为 nil、读数显示 --。
    var accuracyM: Double?
    var hasFix = false
    var clockText = "10:24"

    var clampedRoll: Double { min(Self.maxRoll, max(-Self.maxRoll, rollDeg)) }
    var clampedPitch: Double { min(Self.maxPitch, max(-Self.maxPitch, pitchDeg)) }
    var clampedVsi: Double { min(Self.maxVsi, max(-Self.maxVsi, vsiMPerMin)) }

    var gnssText: String {
        guard hasFix, let accuracyM else { return "GPS --" }
        return "GPS ±\(Int(accuracyM.rounded()))m"
    }

    /// 精度分档：≤5m 满格，≤10m 三格，≤20m 两格，有定位一格，无定位零格。
    var signalBars: Int {
        guard hasFix, let accuracyM else { return 0 }
        if accuracyM <= 5 { return 4 }
        if accuracyM <= 10 { return 3 }
        if accuracyM <= 20 { return 2 }
        return 1
    }
}

/// 姿态页：航空配色（EFIS）——地平仪 + 顶部滚转填充弧 + 中央升降速率 + 右侧海拔。
struct SquareAttitudeCanvas: View {
    let face: SquareAttitudeFace

    var body: some View {
        ZStack {
            SquareAttitudePlate()
            SquareAttitudeDial(face: face)
            SquareAttitudeTopBar(face: face)
            SquareAltitudeReadout(face: face)
            SquareVsiReadout(face: face)
            SquareAttitudeCorners(face: face)
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .clipShape(RoundedRectangle(cornerRadius: SquarePaint.corner, style: .continuous))
    }
}

/// 深蓝夜色底 + 点阵噪声。
private struct SquareAttitudePlate: View {
    var body: some View {
        Canvas { context, size in
            let ends = SquarePaint.linearEndpoints(168, size: size)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(stops: [
                    .init(color: SquarePaint.color(0x0D1319), location: 0),
                    .init(color: SquarePaint.color(0x090D12), location: 0.58),
                    .init(color: SquarePaint.color(0x06090C), location: 1),
                ]), startPoint: ends.0, endPoint: ends.1))
            SquarePaint.ellipseGradient(&context,
                                        center: CGPoint(x: size.width * 0.5, y: size.height * 1.16),
                                        rx: size.width * 1.2, ry: size.height * 0.82,
                                        stops: [.init(color: SquarePaint.color(0x2074B6, 0.18), location: 0),
                                                .init(color: SquarePaint.color(0x2074B6, 0), location: 0.62)])
            SquarePaint.ellipseGradient(&context,
                                        center: CGPoint(x: size.width * 0.04, y: size.height * 0.02),
                                        rx: size.width * 0.7, ry: size.height * 0.6,
                                        stops: [.init(color: SquarePaint.color(0x4A98D2, 0.11), location: 0),
                                                .init(color: SquarePaint.color(0x4A98D2, 0), location: 0.58)])
            context.stroke(Path(ellipseIn: CGRect(x: 240 - 206, y: 238 - 206,
                                                  width: 412, height: 412)),
                           with: .color(Color(red: 180 / 255, green: 206 / 255, blue: 226 / 255).opacity(0.09)),
                           lineWidth: 10)
        }
        .overlay(
            Image(uiImage: SquarePaint.noiseTile)
                .resizable(resizingMode: .tile)
                .opacity(0.035)
                .blendMode(.overlay)
                .allowsHitTesting(false)
        )
    }
}

/// 主表盘：滚转弧 + 天地旋转块 + 滚转刻度 + 圆周羽化。
private struct SquareAttitudeDial: View {
    let face: SquareAttitudeFace

    var body: some View {
        Canvas { context, _ in
            drawHorizon(&context)
            drawFeather(&context)
            drawRollTrack(&context)
            drawRollTicks(&context)
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .allowsHitTesting(false)
    }

    /// 顶部 ±60° 滚转弧：底轨（两端淡出）→ 暗槽 → 底轨 → 填充段。
    private func drawRollTrack(_ context: inout GraphicsContext) {
        let r = SquarePaint.dialRadius
        let track = SquarePaint.arc(r, from: -60, to: 60)
        let trackShading = GraphicsContext.Shading.linearGradient(
            Gradient(stops: [
                .init(color: SquarePaint.color(0x9FB6C8, 0.10), location: 0),
                .init(color: SquarePaint.color(0xC9DCEA, 0.30), location: 0.16),
                .init(color: SquarePaint.color(0xEAF3FA, 0.42), location: 0.5),
                .init(color: SquarePaint.color(0xC9DCEA, 0.30), location: 0.84),
                .init(color: SquarePaint.color(0x9FB6C8, 0.10), location: 1),
            ]),
            startPoint: CGPoint(x: 61.6, y: 135), endPoint: CGPoint(x: 418.4, y: 135))
        context.stroke(track, with: trackShading, style: StrokeStyle(lineWidth: 12, lineCap: .round))
        context.opacity = 0.5
        context.stroke(track, with: .color(Color(red: 3 / 255, green: 6 / 255, blue: 10 / 255).opacity(0.45)),
                       style: StrokeStyle(lineWidth: 14, lineCap: .round))
        context.opacity = 1
        context.stroke(track, with: trackShading, style: StrokeStyle(lineWidth: 12, lineCap: .round))

        let roll = face.clampedRoll
        if abs(roll) > 0.05 {
            let fill = SquarePaint.arc(r, from: 0, to: roll)
            let end = SquarePaint.point(r, deg: roll)
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(stops: [.init(color: SquarePaint.color(0xFFE08A), location: 0),
                                 .init(color: SquarePaint.color(0xFFB000), location: 0.45),
                                 .init(color: SquarePaint.color(0xFF7A00), location: 1)]),
                startPoint: CGPoint(x: 240, y: 32), endPoint: end)
            var glow = context
            glow.addFilter(.blur(radius: 3.4))
            glow.stroke(fill, with: shading, style: StrokeStyle(lineWidth: 13, lineCap: .round))
            context.stroke(fill, with: shading, style: StrokeStyle(lineWidth: 11, lineCap: .round))
            context.stroke(fill, with: .color(SquarePaint.color(0xFFF0C4, 0.55)),
                           style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
        }
        // 0° 基准分隔线
        var datum = Path()
        datum.move(to: CGPoint(x: 240, y: 26))
        datum.addLine(to: CGPoint(x: 240, y: 38))
        context.stroke(datum, with: .color(Color(red: 4 / 255, green: 9 / 255, blue: 14 / 255).opacity(0.55)),
                       lineWidth: 1.4)
        drawRollPointer(&context, roll: roll)
    }

    /// 端点：沿 13° 射线的径向刻线（r194→218）+ 菱形指针（±9.6 径向 / ±5.6 切向）。
    private func drawRollPointer(_ context: inout GraphicsContext, roll: Double) {
        let outer = SquarePaint.point(218, deg: roll)
        let inner = SquarePaint.point(194, deg: roll)
        var tick = Path()
        tick.move(to: outer)
        tick.addLine(to: inner)
        context.stroke(tick, with: .color(SquarePaint.color(0xFFD98A)),
                       style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
        let tip = SquarePaint.point(211.5, deg: roll)
        let radial: CGFloat = 9.64
        let tangent: CGFloat = 5.64
        let a = (roll - 90) * Double.pi / 180
        let ux = CGFloat(cos(a)), uy = CGFloat(sin(a))       // 径向单位向量
        let vx = -uy, vy = ux                                // 切向单位向量
        var diamond = Path()
        diamond.move(to: CGPoint(x: tip.x + ux * radial, y: tip.y + uy * radial))
        diamond.addLine(to: CGPoint(x: tip.x + vx * tangent, y: tip.y + vy * tangent))
        diamond.addLine(to: CGPoint(x: tip.x - ux * radial, y: tip.y - uy * radial))
        diamond.addLine(to: CGPoint(x: tip.x + vx * -tangent, y: tip.y + vy * -tangent))
        diamond.closeSubpath()
        context.fill(diamond, with: .color(SquarePaint.color(0xFFD98A)))
        context.stroke(diamond, with: .color(SquarePaint.color(0x7A4A00)), lineWidth: 1)
    }

    /// 天地块：整块按 -roll 绕 (240,238) 旋转、按 pitch 平移，clip 在 r196 圆内。
    private func drawHorizon(_ context: inout GraphicsContext) {
        var layer = context
        layer.clip(to: Path(ellipseIn: CGRect(x: 240 - 196, y: 238 - 196, width: 392, height: 392)))
        // 稿内 transform="rotate(-13 240 238) translate(0 30)"：滚转取反是仪表惯例
        //（右倾时地平线在屏幕上逆时针转），俯仰正值把地平线往下推。
        // GraphicsContext.rotate 的锚点是坐标原点，所以要先把圆心搬到原点再转。
        layer.translateBy(x: 240, y: 238)
        layer.rotate(by: .degrees(-face.clampedRoll))
        layer.translateBy(x: -240, y: -238)
        layer.translateBy(x: 0, y: CGFloat(face.clampedPitch * SquareAttitudeFace.pixelsPerDegree))
        let sky = CGRect(x: -60, y: -200, width: 600, height: 438)
        layer.fill(Path(sky), with: .linearGradient(
            Gradient(stops: [.init(color: SquarePaint.color(0x0C4076), location: 0),
                             .init(color: SquarePaint.color(0x1E6FB4), location: 0.52),
                             .init(color: SquarePaint.color(0x4098DE), location: 1)]),
            startPoint: CGPoint(x: 240, y: -200), endPoint: CGPoint(x: 240, y: 238)))
        let ground = CGRect(x: -60, y: 238, width: 600, height: 300)
        layer.fill(Path(ground), with: .linearGradient(
            Gradient(stops: [.init(color: SquarePaint.color(0xAD7739), location: 0),
                             .init(color: SquarePaint.color(0x7E5426), location: 0.45),
                             .init(color: SquarePaint.color(0x472A11), location: 1)]),
            startPoint: CGPoint(x: 240, y: 238), endPoint: CGPoint(x: 240, y: 538)))
        // 地平线上下 16px 的柔光带（稿内 hzh1，opacity .30）。
        layer.opacity = 0.30
        layer.fill(Path(CGRect(x: -60, y: 230, width: 600, height: 16)), with: .linearGradient(
            Gradient(stops: [.init(color: .white.opacity(0), location: 0),
                             .init(color: .white, location: 0.5),
                             .init(color: .white.opacity(0), location: 1)]),
            startPoint: CGPoint(x: 240, y: 230), endPoint: CGPoint(x: 240, y: 246)))
        layer.opacity = 1
        var horizon = Path()
        horizon.move(to: CGPoint(x: -60, y: 238))
        horizon.addLine(to: CGPoint(x: 540, y: 238))
        layer.stroke(horizon, with: .color(.white), lineWidth: 2.4)
        drawPitchLadder(&layer)
    }

    /// 俯仰梯：10° 整数档主刻度（长 60、1.5px、白 88%），5° 档副刻度
    ///（长 36、1.2px、白 62%），数字靠左 x=188。
    private func drawPitchLadder(_ context: inout GraphicsContext) {
        for degree in stride(from: -30.0, through: 30.0, by: 5) {
            guard abs(degree) > 0.01 else { continue }
            let y = 238 + degree * SquareAttitudeFace.pixelsPerDegree
            let major = Int(degree) % 10 == 0
            let half: CGFloat = major ? 30 : 18
            var line = Path()
            line.move(to: CGPoint(x: 224 - half, y: y))
            line.addLine(to: CGPoint(x: 224 + half, y: y))
            context.stroke(line,
                           with: .color(.white.opacity(major ? 0.88 : 0.62)),
                           style: StrokeStyle(lineWidth: major ? 1.5 : 1.2, lineCap: .round))
            guard major else { continue }
            context.draw(
                Text("\(Int(abs(degree)))")
                    .font(SquarePaint.numeral(10))
                    .foregroundColor(.white.opacity(0.86)),
                at: CGPoint(x: 183, y: y + 4)
            )
        }
    }

    /// 滚转刻度：每 15° 一档，30° 整数档加长加粗，贴在弧内侧 r180/185→192。
    private func drawRollTicks(_ context: inout GraphicsContext) {
        let ticks: [(Double, Bool)] = [(-60, true), (-45, false), (-30, true), (-15, false),
                                       (0, true), (15, false), (30, true), (45, false), (60, true)]
        for (deg, major) in ticks {
            var line = Path()
            line.move(to: SquarePaint.point(192, deg: deg))
            line.addLine(to: SquarePaint.point(major ? 180 : 185, deg: deg))
            context.stroke(line, with: .color(Color(red: 240 / 255, green: 248 / 255, blue: 255).opacity(0.70)),
                           style: StrokeStyle(lineWidth: major ? 2.4 : 1.4, lineCap: .round))
        }
    }

    /// 圆周羽化：把天地色块在 r196 边缘融掉，避免硬切。
    private func drawFeather(_ context: inout GraphicsContext) {
        context.fill(Path(ellipseIn: CGRect(x: 240 - 196, y: 238 - 196, width: 392, height: 392)),
                     with: .radialGradient(
                         Gradient(stops: [.init(color: .black.opacity(0), location: 0),
                                          .init(color: .black.opacity(0), location: 0.86),
                                          .init(color: .black.opacity(0.55), location: 1)]),
                         center: CGPoint(x: 240, y: 238), startRadius: 0, endRadius: 196))
    }
}

/// 顶栏：时间 + GNSS 信号条（稿内 left/right:22、top:16）。
private struct SquareAttitudeTopBar: View {
    let face: SquareAttitudeFace

    var body: some View {
        ZStack {
            Text(face.clockText)
                .font(SquarePaint.numeral(18))
                .foregroundColor(Color(red: 222 / 255, green: 234 / 255, blue: 243 / 255).opacity(0.86))
                .frame(width: 200, alignment: .leading)
                .position(x: 122, y: 27)
            HStack(spacing: 6) {
                bars
                Text(face.gnssText)
                    .font(SquarePaint.numeral(11))
                    .tracking(1)
                    .foregroundColor(Color(red: 196 / 255, green: 218 / 255, blue: 234 / 255).opacity(0.62))
            }
            .frame(width: 200, alignment: .trailing)
            .position(x: 358, y: 27)
        }
        .allowsHitTesting(false)
    }

    private var bars: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0 ..< 4, id: \.self) { index in
                let lit = index < face.signalBars
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(lit
                          ? LinearGradient(colors: [SquarePaint.color(0xA9DCF7), SquarePaint.color(0x3E90C9)],
                                           startPoint: .top, endPoint: .bottom)
                          : LinearGradient(colors: [Color(red: 150 / 255, green: 182 / 255, blue: 206 / 255).opacity(0.30)],
                                           startPoint: .top, endPoint: .bottom))
                    .frame(width: 2.5, height: [4, 6, 8.5, 11][index])
            }
        }
    }
}

/// 海拔：圆心右侧 (356,196)，40px 数字 + 15px 单位，半透明让地平线透出来。
private struct SquareAltitudeReadout: View {
    let face: SquareAttitudeFace

    var body: some View {
        // 稿内 -webkit-text-stroke:1.2px rgba(4,9,14,.46)，用细黑投影近似。
        // Text 的 + 只接受 Text，投影必须加在拼接之后。
        (Text(face.hasFix ? "\(face.altitudeM)" : "--")
            .font(SquarePaint.numeral(40))
            .foregroundColor(.white.opacity(0.94))
         + Text("M")
            .font(SquarePaint.numeral(15))
            .foregroundColor(Color(red: 200 / 255, green: 226 / 255, blue: 244 / 255).opacity(0.68)))
            .shadow(color: Color(red: 4 / 255, green: 9 / 255, blue: 14 / 255).opacity(0.46), radius: 0.8)
            .position(x: 356, y: 196)
            .allowsHitTesting(false)
    }
}

/// 中央升降速率表：竖向轨道 + 零线 + 橙色箭头 + 数值。
private struct SquareVsiReadout: View {
    let face: SquareAttitudeFace

    /// 稿内 .vsi 盒子：中心 (240,172)、96×96，即左上角 (192,124)。
    private let origin = CGPoint(x: 192, y: 124)

    var body: some View {
        // 整张画布按 480 栅格画，指针满偏时会越出 96 的盒子；只在本地
        // 坐标系里平移，避免被 Canvas 边界裁掉。
        Canvas { context, _ in
            var layer = context
            layer.translateBy(x: origin.x, y: origin.y)
            func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> Path {
                var path = Path()
                path.move(to: CGPoint(x: x1, y: y1))
                path.addLine(to: CGPoint(x: x2, y: y2))
                return path
            }
            let pale = Color(red: 240 / 255, green: 248 / 255, blue: 255)
            layer.stroke(line(48, 14, 48, 82), with: .color(pale.opacity(0.26)),
                         style: StrokeStyle(lineWidth: 2, lineCap: .round))
            layer.stroke(line(40, 16, 56, 16), with: .color(pale.opacity(0.34)),
                         style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            layer.stroke(line(42, 80, 54, 80), with: .color(pale.opacity(0.24)),
                         style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            layer.stroke(line(36, 48, 60, 48), with: .color(.white.opacity(0.55)),
                         style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            // 上升为正 → 箭头往上偏，偏移 = vsi × 0.794 px（稿内 +12.6 → −10px）。
            var arrow = layer
            arrow.translateBy(x: 0, y: CGFloat(-face.clampedVsi * SquareAttitudeFace.pixelsPerVsi))
            arrow.stroke(line(48, 48, 48, 30), with: .color(SquarePaint.color(0xFFB000)),
                         style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            arrow.fill(Path { path in
                path.move(to: CGPoint(x: 48, y: 20))
                path.addLine(to: CGPoint(x: 41, y: 32))
                path.addLine(to: CGPoint(x: 55, y: 32))
                path.closeSubpath()
            }, with: .color(SquarePaint.color(0xFFB000)))
            layer.draw(
                Text(String(format: "%+.1f", face.vsiMPerMin))
                    .font(SquarePaint.numeral(15))
                    .tracking(0.4)
                    .foregroundColor(SquarePaint.color(0xFFC454)),
                at: CGPoint(x: 48, y: 93)
            )
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .allowsHitTesting(false)
    }
}

/// 底部两角：ROLL / PITCH 读数。
private struct SquareAttitudeCorners: View {
    let face: SquareAttitudeFace

    var body: some View {
        ZStack {
            column(label: "ROLL 侧倾", value: face.rollDeg, alignment: .leading, x: 122)
            column(label: "PITCH 俯仰", value: face.pitchDeg, alignment: .trailing, x: 358)
        }
    }

    private func column(label: String, value: Double, alignment: HorizontalAlignment, x: CGFloat) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(label)
                .font(.system(size: 8, weight: .regular))
                .tracking(1.9)
                .foregroundColor(Color(red: 180 / 255, green: 206 / 255, blue: 224 / 255).opacity(0.42))
            (Text(String(format: "%+.1f", value))
                .font(SquarePaint.numeral(26))
                .foregroundColor(SquarePaint.color(0xF0F7FC))
             + Text("°")
                .font(SquarePaint.numeral(12))
                .foregroundColor(Color(red: 198 / 255, green: 220 / 255, blue: 236 / 255).opacity(0.60)))
                .shadow(color: SquarePaint.color(0x78BEF0, 0.30), radius: 8)
        }
        // 稿内 bottom:16 且左右各 22，用等宽盒子把边缘对齐到 22/458。
        .frame(width: 200, alignment: alignment == .leading ? .leading : .trailing)
        .position(x: x, y: 444)
    }
}

// MARK: - 等待页（lyrics_waiting.html 改版）

/// 等待页数据。设备侧在「导航页已开但还没收到导航数据」时显示这份。
struct SquareWaitingFace: Equatable {
    var title = "等待导航连接"
    var hint = "请在手机上发起导航"
    /// 动画相位（秒），由调用方喂。
    var clock: Double = 0
}

/// 等待页：落日背景 + 三层呼吸同心环 + 逐字波动标题。
struct SquareWaitingCanvas: View {
    let face: SquareWaitingFace

    var body: some View {
        ZStack {
            SquareSunsetBackdrop(blur: 26)
            SquareWaitingScrim()
            Circle().fill(RadialGradient(
                stops: [.init(color: SquarePaint.color(0x78C8FF, 0.16), location: 0),
                        .init(color: SquarePaint.color(0x78C8FF, 0.06), location: 0.42),
                        .init(color: SquarePaint.color(0x78C8FF, 0), location: 0.70)],
                center: .center, startRadius: 0, endRadius: 150))
                .frame(width: 300, height: 300)
                .position(x: 240, y: 240)
            rings
            VStack(spacing: 14) {
                title
                Text(face.hint)
                    .font(.system(size: 12.5, weight: .regular))
                    .tracking(1.2)
                    .foregroundColor(.white.opacity(0.46))
                    .shadow(color: Color(red: 6 / 255, green: 12 / 255, blue: 26 / 255).opacity(0.9),
                            radius: 6, y: 1)
            }
            .position(x: 240, y: 240)
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .clipShape(RoundedRectangle(cornerRadius: SquarePaint.corner, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    /// 196/306/416 三层环，3.6s 一轮、依次延后 0/0.6/1.2s，缩放 .96↔1.04。
    private var rings: some View {
        ZStack {
            ForEach(0 ..< 3, id: \.self) { index in
                let diameter: [CGFloat] = [196, 306, 416]
                let alphas: [Double] = [0.22, 0.14, 0.09]
                let delay: [Double] = [0, 0.6, 1.2]
                let phase = breath(phase: (face.clock - delay[index]) / 3.6)
                Circle()
                    .stroke(Color(red: 150 / 255, green: 225 / 255, blue: 255).opacity(alphas[index]),
                            lineWidth: 1)
                    .frame(width: diameter[index] * CGFloat(0.96 + 0.08 * phase),
                           height: diameter[index] * CGFloat(0.96 + 0.08 * phase))
                    .opacity(0.35 + 0.65 * phase)
            }
        }
        .position(x: 240, y: 240)
        .allowsHitTesting(false)
    }

    /// breath 关键帧：0%→.35/.96，50%→1/1.04，100%→.35/.96，取 0…1 的正弦包络。
    private func breath(phase: Double) -> Double {
        let p = phase - (phase).rounded(.down)
        return 0.5 - 0.5 * cos(p * 2 * Double.pi)
    }

    /// 每个字独立上下波动，1.7s 一轮、相邻字延后 0.16s（稿内 :nth-child 延迟）。
    private var title: some View {
        HStack(spacing: 0) {
            ForEach(Array(face.title.enumerated()), id: \.offset) { index, char in
                let wave = waveValue(phase: (face.clock + Double(index) * 0.16) / 1.7)
                Text(String(char))
                    .font(.system(size: 32, weight: .bold))
                    .tracking(3)
                    .foregroundColor(.white.opacity(0.92 + 0.08 * wave))
                    .offset(y: -7 * wave)
                    .scaleEffect(1 + 0.03 * wave)
            }
        }
        .shadow(color: Color(red: 10 / 255, green: 20 / 255, blue: 40 / 255).opacity(0.85), radius: 11, y: 2)
        .shadow(color: SquarePaint.color(0x78C8FF, 0.25), radius: 20)
    }

    /// wave 关键帧：45% 处到顶（-7px、scale 1.03、opacity 1）。
    private func waveValue(phase: Double) -> Double {
        let p = phase - (phase).rounded(.down)
        if p < 0.45 { return easeInOut(p / 0.45) }
        return easeInOut(1 - (p - 0.45) / 0.55)
    }

    private func easeInOut(_ p: Double) -> Double {
        p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
    }
}

/// 等待页的遮罩（稿内 .scrim 三段）。
private struct SquareWaitingScrim: View {
    var body: some View {
        Canvas { context, size in
            SquarePaint.ellipseGradient(&context, center: CGPoint(x: size.width / 2, y: size.height / 2),
                                        rx: size.width * 0.72, ry: size.height * 0.72,
                                        stops: [.init(color: Color(red: 4 / 255, green: 8 / 255, blue: 18 / 255).opacity(0.50), location: 0),
                                                .init(color: Color(red: 4 / 255, green: 8 / 255, blue: 18 / 255).opacity(0.26), location: 0.40),
                                                .init(color: Color(red: 4 / 255, green: 8 / 255, blue: 18 / 255).opacity(0), location: 0.70)])
            SquarePaint.ellipseGradient(&context, center: CGPoint(x: size.width / 2, y: size.height / 2),
                                        rx: size.width * 0.72, ry: size.height * 0.72,
                                        stops: [.init(color: .black.opacity(0), location: 0.30),
                                                .init(color: Color(red: 3 / 255, green: 2 / 255, blue: 8 / 255).opacity(0.62), location: 1)])
            let ends = SquarePaint.linearEndpoints(180, size: size)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color(red: 4 / 255, green: 8 / 255, blue: 18 / 255).opacity(0.40), location: 0),
                    .init(color: Color(red: 4 / 255, green: 8 / 255, blue: 18 / 255).opacity(0.06), location: 0.30),
                    .init(color: Color(red: 3 / 255, green: 5 / 255, blue: 12 / 255).opacity(0.86), location: 1),
                ]), startPoint: ends.0, endPoint: ends.1))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 设置页（settings.html，12-31 十轮需求）

/// 弹层当前调的那一项。nil = 列表态。区间与固件 `settings_popup_open` 一致：
/// 亮度 5~100（%）、弹窗停留 1~30（秒），两者都走「点行弹大横条」这条路径。
enum SquareSettingsPopup: String, Equatable {
    case brightness, noticeHold

    var title: String { self == .brightness ? "屏幕亮度" : "弹窗停留" }
    var range: ClosedRange<Int> { self == .brightness ? 5 ... 100 : 1 ... 30 }

    /// 行尾与弹层右上角那段文案，与固件 `settings_slider_text` 逐字一致。
    func text(_ amount: Int) -> String {
        self == .brightness ? "\(amount)%" : "\(amount) 秒"
    }

    /// 横条填充比例：按各自区间折算，不是简单百分比。
    func fraction(_ amount: Int) -> CGFloat {
        let lo = CGFloat(range.lowerBound)
        let hi = CGFloat(range.upperBound)
        return max(0, min(1, (CGFloat(amount) - lo) / (hi - lo)))
    }
}

/// 设置页数据：固件 `create_settings_page` 那九行一一对应（三组 4/3/2）。
/// 设备侧的值来自 BLE 下发与本地持久化，这里镜像同样一组字段给「固件模拟」用；
/// 文案与 `settings_value_text` 保持一致，改一边记得同步另一边。
struct SquareSettingsFace: Equatable {
    var clockText = "10:24"
    /// 顶栏右上角是真实连接态，不是稿面那个假的 v1.2.0。
    var phoneLinked = true
    // 显示与提示
    var brightness = 70
    var noticeSeconds = 5
    var themeText = "经典夜"
    var bootLogoText = "品牌"
    // 导航与地图（行尾开关）
    var amapMirrorOn = false
    var buildingsOn = true
    var mapMinimalOn = false
    // 系统
    var vehicleConnected = false
    var rebootText = "点击重启"
    var popup: SquareSettingsPopup?
    /// 列表已经滚掉的那一段高度（px），0 = 停在顶部。画布按这个值裁着画，
    /// 谁在动它由调用方决定：固件侧是 LVGL 自己滚，手机端「固件模拟」由脚本滚。
    var listScroll: CGFloat = 0

    var vehicleText: String { vehicleConnected ? "已连接" : "未连接" }
    var linkText: String { phoneLinked ? "手机已连" : "手机未连" }

    /// 弹层里的数值就是那一行的当前值——调用方拖横条时直接改行值，这里不再另存一份。
    func popupAmount(_ popup: SquareSettingsPopup) -> Int {
        popup == .brightness ? brightness : noticeSeconds
    }
}

/// 设置页画布：三组九项 + 亮度/停留时间大横条弹层。纯函数式——弹层开合、开关
/// 翻转都由调用方改 `SquareSettingsFace` 后重画，画布自己不管手势。
struct SquareSettingsCanvas: View {
    let face: SquareSettingsFace

    // 数值出处：settings.html 的 .screen/.topbar/.list/.glabel/.card/.row/.popup
    // 与固件同名常量（列表 left/right 16 → 448 宽、列表顶 58、标签块 18 =
    // 10px 字 + 6px 下内边距、组间距 10、行高 56、卡片 r18、弹层 360×156、
    // 大横条 312×44）。九行总高 598 > 可视 408，所以列表纵向滚动，和固件那侧的
    // LVGL 滚动同一处理。
    static let listWidth: CGFloat = 448
    static let listTop: CGFloat = 58
    static let labelBlock: CGFloat = 18
    static let rowHeight: CGFloat = 56
    static let groupGap: CGFloat = 10
    /// 可视区高度：480 − 列表顶 58 − 稿面 .list 下边距 14。
    static let listViewport: CGFloat = SquarePaint.side - 58 - 14
    /// 列表真实高度：9 行 ×56 + 三张卡上下描边 1px ×2 ×3 + 三个组标签 ×18
    /// + 两个组间距 ×10 + 底部留白 14 = 598。
    static let listContentHeight: CGFloat = 9 * rowHeight + 6 + 3 * labelBlock + 2 * groupGap + 14
    /// 滚到底时 `listScroll` 该到的值 = 598 − 408 = 190。
    static var scrollLimit: CGFloat { listContentHeight - listViewport }

    var body: some View {
        ZStack {
            backdrop
            topBar
            list
                .frame(width: Self.listWidth, height: Self.listViewport, alignment: .top)
                .clipped()
                .position(x: 240, y: Self.listTop + Self.listViewport / 2)
            if let popup = face.popup {
                popupLayer(popup)
            }
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .clipShape(RoundedRectangle(cornerRadius: SquarePaint.corner, style: .continuous))
    }

    /// 十四轮-3：这一段原来是 `ScrollView`。固件模拟页的屏内画面是整屏喂给
    /// `ImageRenderer` 做一次离屏快照的（`SquarePanelNative` 注释里那套），ScrollView
    /// 在这种单趟渲染里没有第二趟布局，内容根本画不出来——用户看到的「设置页面看不到
    /// 设置项」就是这条。九项本来也只靠"滚"多看两三项，改成裁剪 + 位移之后滚动量由
    /// `listScroll` 给，实时预览（`SquarePanelView`）和快照走的是同一条路径。
    private var list: some View {
        VStack(alignment: .leading, spacing: Self.groupGap) {
            group(label: "显示与提示") {
                amountRow(.sun, name: "亮度显示", amount: "\(face.brightness)%")
                amountRow(.clock, name: "消息弹窗停留",
                          amount: "\(face.noticeSeconds) 秒", separator: true)
                valueRow(.theme, name: "主题选择", value: face.themeText, separator: true)
                valueRow(.image, name: "开机画面", value: face.bootLogoText, separator: true)
            }
            group(label: "导航与地图") {
                switchRow(.nav, name: "高德导航投屏", on: face.amapMirrorOn)
                switchRow(.buildings, name: "导航建筑显影", on: face.buildingsOn,
                          separator: true)
                switchRow(.map, name: "极简地图", on: face.mapMinimalOn, separator: true)
            }
            group(label: "系统") {
                valueRow(.car, name: "车辆信息", value: face.vehicleText,
                         valueColor: face.vehicleConnected
                             ? SquarePaint.color(0x5AD07E, 0.75) : nil,
                         separator: false)
                valueRow(.power, name: "重启", value: face.rebootText, separator: true)
            }
        }
        .padding(.bottom, 14)
        .frame(width: Self.listWidth, alignment: .leading)
        .offset(y: -min(max(0, face.listScroll), Self.scrollLimit))
    }

    /// 稿内 .screen 的底：168° 三段竖向渐变 + 左上/底部两层径向光晕。
    private var backdrop: some View {
        Canvas { context, size in
            let ends = SquarePaint.linearEndpoints(168, size: size)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(stops: [
                    .init(color: SquarePaint.color(0x0D1319), location: 0),
                    .init(color: SquarePaint.color(0x0A0E12), location: 0.55),
                    .init(color: SquarePaint.color(0x06090C), location: 1),
                ]), startPoint: ends.0, endPoint: ends.1))
            SquarePaint.ellipseGradient(&context,
                                        center: CGPoint(x: size.width * 0.18, y: 0),
                                        rx: size.width * 1.2, ry: size.height * 0.8,
                                        stops: [.init(color: SquarePaint.color(0x4A98D2, 0.14), location: 0),
                                                .init(color: SquarePaint.color(0x4A98D2, 0), location: 0.55)])
            SquarePaint.ellipseGradient(&context,
                                        center: CGPoint(x: size.width * 0.50, y: size.height * 1.12),
                                        rx: size.width * 1.1, ry: size.height * 0.7,
                                        stops: [.init(color: SquarePaint.color(0x2074B6, 0.16), location: 0),
                                                .init(color: SquarePaint.color(0x2074B6, 0), location: 0.60)])
        }
        .allowsHitTesting(false)
    }

    // MARK: 顶栏

    private var topBar: some View {
        ZStack {
            Text(face.clockText)
                .font(SquarePaint.numeral(18))
                .tracking(0.5)
                .foregroundColor(SquarePaint.color(0xDEEAF3, 0.86))
                .frame(width: 140, alignment: .leading)
                .position(x: 22 + 70, y: 27)
            Text("设 置")
                .font(.system(size: 20, weight: .semibold))
                .tracking(3)
                .foregroundColor(SquarePaint.color(0xF0F7FC))
                .position(x: 240, y: 27)
            Text(face.linkText)
                .font(.system(size: 11, weight: .medium))
                .tracking(0.5)
                .foregroundColor(face.phoneLinked
                    ? SquarePaint.color(0x5AD07E, 0.8)
                    : SquarePaint.color(0xB4CEE0, 0.55))
                .frame(width: 140, alignment: .trailing)
                .position(x: 458 - 70, y: 27)
        }
        .frame(height: 54)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: 分组卡片

    private func group<Content: View>(label: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .font(.system(size: 10))
                .tracking(2.4)
                .foregroundColor(SquarePaint.color(0xB4CEE0, 0.42))
                .padding(.horizontal, 6)
                .frame(height: Self.labelBlock - 6, alignment: .bottom)
                .padding(.bottom, 6)
            VStack(spacing: 0) { content() }
                // 稿内 .group 是 border-box：上下各 1px 描边算进卡高，行从描边内侧开始。
                .padding(.vertical, 1)
                .background(
                    LinearGradient(colors: [SquarePaint.color(0x11171D, 0.92),
                                            SquarePaint.color(0x0D1217, 0.92)],
                                   startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(SquarePaint.color(0xB4CEDC, 0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .frame(width: Self.listWidth, alignment: .leading)
    }

    /// 行外壳：图标砖 + 名称 + 右侧内容。分隔线走稿内 `.row + .row::before`：
    /// 只有非首行有，贴在行顶，左起 62（= 14 内边距 + 36 图标砖 + 12 间距）、右止 14。
    /// 稿面开关行另有一行副标题，固件那三项没有对应的可显示数据，这里也不编造。
    private func row<Trailing: View>(icon: SquareSettingsIcon, name: String,
                                     separator: Bool = false,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            brick(icon)
            Text(name)
                .font(.system(size: 15))
                .tracking(0.5)
                .foregroundColor(SquarePaint.color(0xEDF5FB))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, 14)
        .frame(height: Self.rowHeight)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            if separator {
                Rectangle()
                    .fill(SquarePaint.color(0xB4CEDC, 0.06))
                    .frame(height: 1)
                    .padding(.leading, 62)
                    .padding(.trailing, 14)
            }
        }
    }

    /// 图标砖：36×36 r12，稿面 .ic（淡蓝渐变底 + #74B7E2 18% 描边），里面 18×18 手绘图。
    private func brick(_ icon: SquareSettingsIcon) -> some View {
        icon.frame(width: 18, height: 18)
            .frame(width: 36, height: 36)
            .background(
                LinearGradient(colors: [SquarePaint.color(0x3E90C9, 0.22),
                                        SquarePaint.color(0x3E90C9, 0.06)],
                               startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(SquarePaint.color(0x74B7E2, 0.18), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var chevron: some View {
        Chevron()
            .frame(width: 8, height: 8)
            .padding(.leading, 8)
    }

    /// 亮度/停留时间行：右侧只有数值文案 + 箭头（细滑杆在屏上划不准，稿里改成点行弹层）。
    /// DIN Alternate 没有汉字，「5 秒」里的「秒」由系统字库兜底。
    private func amountRow(_ icon: SquareSettingsIcon, name: String, amount: String,
                           separator: Bool = false) -> some View {
        row(icon: icon, name: name, separator: separator) {
            Text(amount)
                .font(SquarePaint.numeral(13))
                .tracking(0.5)
                .foregroundColor(SquarePaint.color(0xC4DAEA, 0.75))
                .fixedSize()
            chevron
        }
    }

    /// 非开关、非弹层行：右侧是选项文案 + 箭头。车辆信息连上盒子时换稿面那颗信号绿，
    /// 与固件 `settings_value_color` 同一规则。
    private func valueRow(_ icon: SquareSettingsIcon, name: String, value: String,
                          valueColor: Color? = nil, separator: Bool = false) -> some View {
        row(icon: icon, name: name, separator: separator) {
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .tracking(0.5)
                .foregroundColor(valueColor ?? SquarePaint.color(0xC4DAEA, 0.75))
                .fixedSize()
            chevron
        }
    }

    /// 三个布尔项走行尾开关（固件同理：lv_switch 与整行点击共用同一个写入点）。
    private func switchRow(_ icon: SquareSettingsIcon, name: String, on: Bool,
                           separator: Bool = false) -> some View {
        row(icon: icon, name: name, separator: separator) {
            SquareSettingsSwitch(on: on)
        }
    }

    // MARK: 弹层

    private func popupLayer(_ popup: SquareSettingsPopup) -> some View {
        let amount = max(popup.range.lowerBound,
                         min(popup.range.upperBound, face.popupAmount(popup)))
        let ratio = popup.fraction(amount)
        let cardWidth: CGFloat = 360
        let barWidth: CGFloat = 312
        return ZStack {
            Color.black.opacity(0.55)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .lastTextBaseline) {
                    Text(popup.title)
                        .font(.system(size: 16))
                        .tracking(1.5)
                        .foregroundColor(SquarePaint.color(0xEDF5FB))
                    Spacer(minLength: 8)
                    // 「5 秒」里有汉字，DIN 没有 CJK 字形，停留时间整段改用系统粗体，
                    // 与固件那边按内容切字库（montserrat_28 / moto_font_cjk_28b）同一做法。
                    Text(popup.text(amount))
                        .font(popup == .brightness
                              ? SquarePaint.numeral(30).weight(.bold)
                              : .system(size: 27, weight: .bold))
                        .foregroundColor(.white)
                        .shadow(color: SquarePaint.color(0x5FB2E8, 0.45), radius: 9)
                }
                .frame(height: 36)
                .padding(.bottom, 24)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(SquarePaint.color(0xB4CEDC, 0.16))
                        .overlay(Capsule().fill(Color.black.opacity(0.12)))
                    Capsule()
                        .fill(LinearGradient(colors: [SquarePaint.color(0x2E6FA3),
                                                      SquarePaint.color(0x5FB2E8)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: barWidth * ratio)
                        .shadow(color: SquarePaint.color(0x5FB2E8, 0.55), radius: 8)
                    // 稿内 .p-knob：32 白芯 + 4px 深色外圈（box-shadow spread），圆心在比例处，
                    // 不做边界钳制，和 CSS 的 left:pct% + translate(-50%) 一致。
                    ZStack {
                        Circle().fill(SquarePaint.color(0x0A0E12, 0.92))
                        Circle().fill(Color.white).frame(width: 32, height: 32)
                    }
                    .frame(width: 40, height: 40)
                    .shadow(color: SquarePaint.color(0x5FB2E8, 0.8), radius: 9)
                    .offset(x: barWidth * ratio - 20)
                }
                .frame(width: barWidth, height: 44)
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 30)
            .frame(width: cardWidth)
            .background(
                LinearGradient(colors: [SquarePaint.color(0x151C23, 0.97),
                                        SquarePaint.color(0x0D1217, 0.97)],
                               startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(SquarePaint.color(0xB4CEDC, 0.14), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .shadow(color: Color.black.opacity(0.6), radius: 30, y: 12)
        }
    }
}

/// 稿内 .chev：8×8 的右向双描边箭头（border-right + border-top 各 2px，转 45°）。
private struct Chevron: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: size.width * 0.15, y: 0))
            path.addLine(to: CGPoint(x: size.width, y: size.height * 0.5))
            path.addLine(to: CGPoint(x: size.width * 0.15, y: size.height))
            context.stroke(path, with: .color(SquarePaint.color(0xC4DAEA, 0.45)),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }
}

/// 稿内 .sw：46×26 胶囊开关。
private struct SquareSettingsSwitch: View {
    let on: Bool

    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule()
                .fill(on
                      ? AnyShapeStyle(LinearGradient(
                          colors: [SquarePaint.color(0x3E90C9), SquarePaint.color(0x5FB2E8)],
                          startPoint: .topLeading, endPoint: .bottomTrailing))
                      : AnyShapeStyle(SquarePaint.color(0xB4CEDC, 0.14)))
                .overlay(Capsule().stroke(
                    SquarePaint.color(on ? 0x74B7E2 : 0xB4CEDC, on ? 0.55 : 0.14),
                    lineWidth: 1))
                .shadow(color: on ? SquarePaint.color(0x3E90C9, 0.45) : .clear, radius: 5)
            Circle()
                .fill(on ? Color.white : SquarePaint.color(0xDCE7EF))
                .frame(width: 20, height: 20)
                .shadow(color: Color.black.opacity(0.4), radius: 2, y: 1)
                .padding(2)
        }
        .frame(width: 46, height: 26)
    }
}

/// 设置页的九个图标，与固件 `kSettingsStyle` 的九个 `kIcon*` 一一对应。稿面 SVG 只给
/// 了太阳那颗（24 网格、stroke 1.9、圆角端点），另外八种是固件 `settings_icon_draw`
/// 里按同一套笔画手绘的，这里逐条搬同一批坐标，两端看到的形状一致。
enum SquareSettingsIcon: String, CaseIterable, View {
    case sun, clock, theme, image, nav, buildings, map, car, power

    var body: some View {
        Canvas { context, size in
            var layer = context
            layer.scaleBy(x: size.width / 24, y: size.height / 24)
            let ink = GraphicsContext.Shading.color(SquarePaint.color(0x74B7E2))
            let style = StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)

            func line(_ ax: CGFloat, _ ay: CGFloat, _ bx: CGFloat, _ by: CGFloat) {
                var path = Path()
                path.move(to: CGPoint(x: ax, y: ay))
                path.addLine(to: CGPoint(x: bx, y: by))
                layer.stroke(path, with: ink, style: style)
            }
            func poly(_ points: [CGPoint], closed: Bool = false) {
                guard points.count > 1 else { return }
                var path = Path()
                path.move(to: points[0])
                for point in points.dropFirst() { path.addLine(to: point) }
                if closed { path.closeSubpath() }
                layer.stroke(path, with: ink, style: style)
            }
            func ring(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) {
                layer.stroke(Path(ellipseIn: CGRect(x: cx - r, y: cy - r,
                                                    width: r * 2, height: r * 2)),
                             with: ink, style: style)
            }
            func dot(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) {
                layer.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r,
                                                  width: r * 2, height: r * 2)), with: ink)
            }
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
                layer.stroke(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                                  cornerRadius: r), with: ink, style: style)
            }

            switch self {
            case .sun:
                ring(12, 12, 4)
                for ray in Self.sunRays { poly([ray.0, ray.1]) }
            case .clock:
                ring(12, 12, 8)
                line(12, 12, 12, 6.5)
                line(12, 12, 16, 12)
            case .theme:
                // 外圈 + 左半实心。实心半圆同固件那样用「半径 r/2、线宽 r」的粗弧近似。
                ring(12, 12, 8)
                layer.stroke(SquarePaint.arc(4, from: 180, to: 360, center: CGPoint(x: 12, y: 12)),
                             with: ink, style: StrokeStyle(lineWidth: 8))
            case .image:
                box(4, 6, 16, 12, 2)
                dot(8.5, 10.5, 1.6)
                poly([CGPoint(x: 6, y: 16), CGPoint(x: 11, y: 11),
                      CGPoint(x: 15, y: 15), CGPoint(x: 18, y: 12)])
            case .nav:
                poly([CGPoint(x: 12, y: 4), CGPoint(x: 19, y: 20), CGPoint(x: 12, y: 16),
                      CGPoint(x: 5, y: 20)], closed: true)
            case .buildings:
                line(4, 20, 20, 20)
                box(5, 10, 6, 10, 1)
                box(13, 6, 6, 14, 1)
                line(7.5, 13, 9, 13)
                line(7.5, 16.5, 9, 16.5)
                line(15, 10, 17, 10)
                line(15, 14, 17, 14)
            case .map:
                line(9, 4, 9, 20)
                line(15, 4, 15, 20)
                line(4, 9, 20, 9)
                line(4, 15, 20, 15)
            case .car:
                poly([CGPoint(x: 4, y: 15), CGPoint(x: 6, y: 11), CGPoint(x: 12, y: 9.5),
                      CGPoint(x: 17, y: 11), CGPoint(x: 20, y: 12.5), CGPoint(x: 20, y: 15)])
                line(4, 15, 4, 16.5)
                line(4, 16.5, 6.5, 16.5)
                line(10, 16.5, 14.5, 16.5)
                line(18, 16.5, 20, 16.5)
                ring(8, 16.5, 2)
                ring(16.5, 16.5, 2)
            case .power:
                // 缺口朝上的圆 + 中间竖柄。固件那侧是 LVGL 角 290°→250°（顺时针），
                // 换算成 SquarePaint 的「0° 指 12 点」就是 +90°，即 380°→700°。
                layer.stroke(SquarePaint.arc(7, from: 380, to: 700, center: CGPoint(x: 12, y: 13)),
                             with: ink, style: style)
                line(12, 4.5, 12, 13)
            }
        }
    }

    /// 稿内 8 条光芒线（半径 7→9，端点圆角）。
    private static let sunRays: [(CGPoint, CGPoint)] = [
        (CGPoint(x: 12, y: 3), CGPoint(x: 12, y: 5)),
        (CGPoint(x: 12, y: 19), CGPoint(x: 12, y: 21)),
        (CGPoint(x: 3, y: 12), CGPoint(x: 5, y: 12)),
        (CGPoint(x: 19, y: 12), CGPoint(x: 21, y: 12)),
        (CGPoint(x: 5.6, y: 5.6), CGPoint(x: 7, y: 7)),
        (CGPoint(x: 17, y: 17), CGPoint(x: 18.4, y: 18.4)),
        (CGPoint(x: 18.4, y: 5.6), CGPoint(x: 17, y: 7)),
        (CGPoint(x: 7, y: 17), CGPoint(x: 5.6, y: 18.4)),
    ]
}

// MARK: - 消息通知（notification.html，12-31 十二轮-6 需求）

/// 只圆下两个角。`UnevenRoundedRectangle` 要 iOS 17，侧载包卡在 16.0，
/// 和 `TopRoundedRectangle`（RoutePreviewScreen）同一个理由手写 Path。
struct BottomRoundedRectangle: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - radius, y: rect.maxY),
            control: CGPoint(x: rect.maxX, y: rect.maxY - radius)
        )
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - radius),
            control: CGPoint(x: rect.minX, y: rect.maxY - radius)
        )
        path.closeSubpath()
        return path
    }
}

/// 稿子里四类通知的品牌图标。真机上这块砖是手机经 0x1C 推过来的 48×48 应用
/// 图标，模拟侧没有那条管线，用系统符号顶位（形状对得上就够了）。
enum SquareNoticeGlyph: String, CaseIterable {
    case chat, phone, nav, sms

    var systemName: String {
        switch self {
        case .chat: return "message.fill"
        case .phone: return "phone.fill"
        case .nav: return "location.fill"
        case .sms: return "text.bubble.fill"
        }
    }
}

/// 一条通知。`detail` 而不是 `body`：`body` 会和 View.body 撞名。
struct SquareNoticeItem: Equatable, Identifiable {
    var app: String
    var time: String
    var title: String
    var detail: String
    var tint: Int
    var glyph: SquareNoticeGlyph

    var id: String { "\(app)·\(title)" }
}

struct SquareNotificationFace: Equatable {
    /// 稿子的两个态：下拉汇总（整页糊掉）/ 到达瞬间（页面仍可读）。
    enum Mode: String, CaseIterable, Equatable {
        case sheet, banner

        var title: String { self == .sheet ? "下拉汇总" : "到达瞬间" }
    }

    var mode: Mode = .sheet
    var items: [SquareNoticeItem] = SquareNotificationFace.demo
    /// 到达横幅底部那根剩余停留时长条的占比（0…1），稿子停在 0.72。
    var hold: Double = 0.72

    var countText: String {
        items.isEmpty ? "暂无新通知" : "\(items.count) 条新消息"
    }

    static let demo: [SquareNoticeItem] = [
        SquareNoticeItem(app: "微信 · 张伟", time: "2分钟前",
                         title: "晚上聚餐改到 7 点",
                         detail: "记得过来啊，老地方见，别迟到～",
                         tint: 0x07C160, glyph: .chat),
        SquareNoticeItem(app: "来电 · 李娜", time: "5分钟前",
                         title: "未接来电",
                         detail: "呼入 2 次 · 手机",
                         tint: 0x30B14E, glyph: .phone),
        SquareNoticeItem(app: "导航 · MotoNav", time: "刚刚",
                         title: "前方 3 公里事故多发路段",
                         detail: "注意减速慢行，当前路况：拥堵",
                         tint: 0x3E90C9, glyph: .nav),
        SquareNoticeItem(app: "短信 · 10690", time: "12分钟前",
                         title: "【银行】您尾号 6688 账户变动",
                         detail: "您于今日 14:02 支出 ¥ 128.00",
                         tint: 0x5E7CE2, glyph: .sms),
    ]
}

/// 通知画布。数值全部取自 notification.html 的 .scrim/.sheet/.ncard/.banner
/// 规则块（面板 480×372 下圆角 28、卡片 448×84 r16 间距 94、横幅 448×120 r20），
/// 与固件端 moto_nav_ui 的通知版面对应。纯函数式，手势由调用方管。
struct SquareNotificationCanvas: View {
    let face: SquareNotificationFace

    // 稿面几何（480 栅格）
    static let panelHeight: CGFloat = 372
    static let panelRadius: CGFloat = 28
    static let cardLeft: CGFloat = 16
    static let cardWidth: CGFloat = 448
    static let cardHeight: CGFloat = 84
    /// 四张卡的槽位，第四张只露出上半截，暗示列表还能往下拉。
    static let cardTops: [CGFloat] = [56, 150, 244, 338]
    static let bannerLeft: CGFloat = 16
    static let bannerTop: CGFloat = 14
    static let bannerWidth: CGFloat = 448
    static let bannerHeight: CGFloat = 120

    private var panelShape: BottomRoundedRectangle {
        BottomRoundedRectangle(radius: Self.panelRadius)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch face.mode {
            case .sheet: sheetState
            case .banner: bannerState
            }
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .clipShape(RoundedRectangle(cornerRadius: SquarePaint.corner, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    // MARK: 下拉汇总态

    private var sheetState: some View {
        ZStack(alignment: .topLeading) {
            // .scrim：整页糊 16px 再压 rgba(6,9,12,.42)
            underlay(blur: 16)
            Rectangle().fill(SquarePaint.color(0x06090C, 0.42))
            // .sheet：面板 own 那层再糊 24px + saturate，垫 66% 深色
            underlay(blur: 24)
                .frame(height: Self.panelHeight, alignment: .topLeading)
                .clipShape(panelShape)
            panelShape.fill(SquarePaint.color(0x0E1319, 0.66))
                .frame(height: Self.panelHeight, alignment: .topLeading)
                .shadow(color: SquarePaint.color(0x000000, 0.55), radius: 28, y: 24)
            // BottomRoundedRectangle 不是 InsettableShape，描边只能压在路径上
            // （1px 的内外偏差在 480 栅格里看不出来）。
            panelShape.stroke(SquarePaint.color(0xB4CEE2, 0.10), lineWidth: 1)
                .frame(height: Self.panelHeight, alignment: .topLeading)
            panelContent
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side, alignment: .topLeading)
    }

    private var panelContent: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(SquarePaint.color(0xDCEBF7, 0.28))
                .frame(width: 44, height: 4)
                .position(x: 240, y: 12)
            header
            if face.items.isEmpty {
                Text("暂无新通知")
                    .font(.system(size: 13))
                    .tracking(1.5)
                    .foregroundColor(SquarePaint.color(0xB4CEE0, 0.40))
                    .frame(width: SquarePaint.side, height: Self.panelHeight,
                           alignment: .center)
            } else {
                ForEach(Array(face.items.prefix(Self.cardTops.count).enumerated()),
                        id: \.element.id) { index, item in
                    card(item, top: Self.cardTops[index])
                }
            }
            // .sfade：底部渐隐，暗示可继续下拉
            LinearGradient(colors: [SquarePaint.color(0x0E1319, 0),
                                   SquarePaint.color(0x0E1319, 0.92)],
                           startPoint: .top, endPoint: .bottom)
                .frame(width: SquarePaint.side, height: 44)
                .frame(height: Self.panelHeight, alignment: .bottom)
        }
        .frame(width: SquarePaint.side, height: Self.panelHeight, alignment: .topLeading)
        .clipShape(panelShape)
    }

    private var header: some View {
        ZStack {
            HStack(spacing: 8) {
                Text("通 知")
                    .font(.system(size: 16, weight: .semibold))
                    .tracking(2.5)
                    .foregroundColor(SquarePaint.color(0xEDF5FB))
                Text(face.countText)
                    .font(.system(size: 11))
                    .tracking(1)
                    .foregroundColor(SquarePaint.color(0xB4CEE0, 0.45))
                Spacer(minLength: 0)
            }
            if !face.items.isEmpty {
                Text("全部清除")
                    .font(.system(size: 11))
                    .tracking(1)
                    .foregroundColor(SquarePaint.color(0x5FB2E8, 0.90))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(width: 440, height: 22, alignment: .leading)
        .position(x: 240, y: 39)   // .shead：top 28、left/right 20
    }

    private func card(_ item: SquareNoticeItem, top: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(SquarePaint.color(0xB4CEE2, 0.06))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(SquarePaint.color(0xB4CEE2, 0.09), lineWidth: 1))
            brick(item, left: 14, top: 12, side: 28, radius: 8, symbol: 15)
            line(item.app, left: 50, top: 17, width: 300, size: 11,
                 color: SquarePaint.color(0xC4DAEA, 0.75), tracking: 0.5)
            line(item.time, left: 14, top: 17, width: 420, size: 10,
                 color: SquarePaint.color(0xB4CEE0, 0.42), tracking: 0, trailing: true)
            line(item.title, left: 14, top: 46, width: 420, size: 14,
                 color: SquarePaint.color(0xFFFFFF), weight: .semibold, tracking: 0.5)
            line(item.detail, left: 14, top: 66, width: 420, size: 12,
                 color: SquarePaint.color(0xC4DAEA, 0.60), tracking: 0)
        }
        .frame(width: Self.cardWidth, height: Self.cardHeight, alignment: .topLeading)
        .padding(.leading, Self.cardLeft)
        .padding(.top, top)
        .frame(width: SquarePaint.side, height: SquarePaint.side, alignment: .topLeading)
    }

    // MARK: 到达瞬间态

    private var bannerState: some View {
        ZStack(alignment: .topLeading) {
            // 这一态页面保持可读，只在顶部压一层 175px 渐隐黑纱
            underlay(blur: 2)
            LinearGradient(colors: [SquarePaint.color(0x000000, 0.34),
                                    SquarePaint.color(0x000000, 0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(width: SquarePaint.side, height: 175)
            banner
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side, alignment: .topLeading)
    }

    private var banner: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return ZStack(alignment: .topLeading) {
            underlay(blur: 20)
                .frame(width: Self.bannerWidth, height: Self.bannerHeight,
                       alignment: .topLeading)
                .clipShape(shape)
            shape.fill(SquarePaint.color(0x0E1319, 0.70))
            shape.strokeBorder(SquarePaint.color(0xB4CEE2, 0.12), lineWidth: 1)
            bannerContent
        }
        .frame(width: Self.bannerWidth, height: Self.bannerHeight, alignment: .topLeading)
        .clipShape(shape)
        .shadow(color: SquarePaint.color(0x000000, 0.55), radius: 22, y: 18)
        .padding(.leading, Self.bannerLeft)
        .padding(.top, Self.bannerTop)
        .frame(width: SquarePaint.side, height: SquarePaint.side, alignment: .topLeading)
    }

    private var bannerContent: some View {
        let latest = face.items.first ?? SquareNotificationFace.demo[0]
        let barWidth = CGFloat(max(0.0, min(1.0, face.hold))) * Self.bannerWidth
        return ZStack(alignment: .topLeading) {
            brick(latest, left: 16, top: 16, side: 36, radius: 10, symbol: 19)
            line(latest.app, left: 64, top: 23, width: 250, size: 11,
                 color: SquarePaint.color(0xC4DAEA, 0.80), tracking: 0.5)
            line("刚刚", left: 16, top: 23, width: 416, size: 10,
                 color: SquarePaint.color(0xB4CEE0, 0.45), tracking: 0, trailing: true)
            line(latest.title, left: 16, top: 58, width: 416, size: 15,
                 color: SquarePaint.color(0xFFFFFF), weight: .semibold, tracking: 0)
            line(latest.detail, left: 16, top: 84, width: 416, size: 13,
                 color: SquarePaint.color(0xC4DAEA, 0.62), tracking: 0)
            line("上滑关闭 · 点按查看全部", left: 16, top: 100, width: 416, size: 9,
                 color: SquarePaint.color(0xB4CEE0, 0.35), tracking: 1, trailing: true)
            // .bbar：剩余停留时长，越久越短；带外发光
            LinearGradient(colors: [SquarePaint.color(0x2E6FA3), SquarePaint.color(0x5FB2E8)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: barWidth, height: 3)
                .shadow(color: SquarePaint.color(0x5FB2E8, 0.70), radius: 4)
                .frame(width: Self.bannerWidth, height: Self.bannerHeight,
                       alignment: .bottomLeading)
        }
        .frame(width: Self.bannerWidth, height: Self.bannerHeight, alignment: .topLeading)
    }

    // MARK: 小件

    /// 品牌色方砖 + 白色图标。真机上是手机推来的应用图标，颜色取不到时按 kind 给。
    private func brick(_ item: SquareNoticeItem, left: CGFloat, top: CGFloat,
                       side: CGFloat, radius: CGFloat, symbol: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(SquarePaint.color(item.tint))
            Image(systemName: item.glyph.systemName)
                .font(.system(size: symbol, weight: .semibold))
                .foregroundColor(.white)
        }
        .frame(width: side, height: side)
        .position(x: left + side / 2, y: top + side / 2)
    }

    /// 单行文字：按 CSS 的 left/top（文本框左上角）落位，超出截断补省略号。
    private func line(_ text: String, left: CGFloat, top: CGFloat, width: CGFloat,
                      size: CGFloat, color: Color,
                      weight: Font.Weight = .regular, tracking: CGFloat,
                      trailing: Bool = false) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight))
            .tracking(tracking)
            .foregroundColor(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: width, alignment: trailing ? .trailing : .leading)
            .position(x: left + width / 2, y: top + size * 0.62)
    }

    /// 稿子的底层是一张真实页面截图（天气页预览）。这里画一张同色系的抽象页面
    /// 顶替：顶栏 + 大卡 + 两行，整块按调用方给的半径糊掉当 backdrop-filter。
    private func underlay(blur: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                let ends = SquarePaint.linearEndpoints(168, size: size)
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                    Gradient(stops: [
                        .init(color: SquarePaint.color(0x0D1319), location: 0),
                        .init(color: SquarePaint.color(0x0A0E12), location: 0.55),
                        .init(color: SquarePaint.color(0x06090C), location: 1),
                    ]), startPoint: ends.0, endPoint: ends.1))
                SquarePaint.ellipseGradient(&context,
                                            center: CGPoint(x: size.width * 0.20, y: size.height * 0.10),
                                            rx: size.width * 1.1, ry: size.height * 0.7,
                                            stops: [.init(color: SquarePaint.color(0x4A98D2, 0.20), location: 0),
                                                    .init(color: SquarePaint.color(0x4A98D2, 0), location: 0.60)])
            }
            Text("10:24")
                .font(SquarePaint.numeral(18))
                .foregroundColor(SquarePaint.color(0xDEEAF3, 0.86))
                .position(x: 92, y: 27)
            Text("天 气")
                .font(.system(size: 20, weight: .semibold))
                .tracking(3)
                .foregroundColor(SquarePaint.color(0xF0F7FC))
                .position(x: 240, y: 27)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(SquarePaint.color(0xB4CEE2, 0.08))
                .frame(width: 448, height: 196)
                .position(x: 240, y: 160)
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(SquarePaint.color(0xB4CEE2, 0.06))
                .frame(width: 448, height: 96)
                .position(x: 240, y: 320)
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(SquarePaint.color(0xB4CEE2, 0.05))
                .frame(width: 448, height: 72)
                .position(x: 240, y: 440)
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .scaleEffect(1.1)
        .blur(radius: blur)
        .allowsHitTesting(false)
    }
}

// MARK: - 天气页（weather.html，12-31 十一轮-1 需求）

/// 方屏画布的单行文字定位：按稿面 CSS 的 `left`/`top`（文本框左上角）落位。
/// 纵向取 `top + size * 0.62` —— normal 行高约是字号的 1.2 倍，行框中心落在
/// 0.6 处；flex 垂直居中的行（顶栏、逐时行）直接给 `centerY`。超宽截断补省略号。
private func squareText(_ text: String, left: CGFloat, top: CGFloat? = nil,
                        centerY: CGFloat? = nil, width: CGFloat, size: CGFloat,
                        color: Color, weight: Font.Weight = .regular,
                        tracking: CGFloat = 0, alignment: Alignment = .leading,
                        numeral: Bool = false) -> some View {
    let anchor = centerY ?? (top ?? 0) + size * 0.62
    return Text(text)
        .font(numeral ? SquarePaint.numeral(size) : .system(size: size, weight: weight))
        .tracking(tracking)
        .foregroundColor(color)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(width: width, alignment: alignment)
        .position(x: left + width / 2, y: anchor)
}

/// 24 网格手绘天气图标，数值与固件 `weather_page.cpp` 的 wx_sun / wx_cloud /
/// wx_raindrops / wx_snowflakes / wx_bolt 同一套（云 = 1 段底线 + 4 段弧，
/// 把稿子 SVG 的贝塞尔按弦长解成等价圆弧；太阳 = 半透填充圆 + 8 道射线）。
/// 天气码也与 BLE 0x26 / `weather_cond_t` 对齐：0 未知 / 1 晴 / 2 多云 / 3 阴 /
/// 4 雨 / 5 雪 / 6 雷。`stroke` 是屏幕上的绝对线宽（pt），不随方框缩放——
/// 和固件「大框 4px、小框 2px（折算到 466 画布约 1.5）」同一做法。
struct SquareWeatherGlyph: View {
    let cond: Int
    var stroke: CGFloat = 1.6

    private static let inkSun = 0xFFB000
    private static let inkCloud = 0xA9DCF7
    private static let inkRain = 0x5FB2E8
    private static let inkSnow = 0xE8EEF5
    private static let inkBolt = 0xFFD54A

    var body: some View {
        Canvas { context, size in
            let k = min(size.width, size.height) / 24
            guard k > 0 else { return }
            let ox = (size.width - 24 * k) / 2
            let oy = (size.height - 24 * k) / 2
            let style = StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round)

            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: ox + x * k, y: oy + y * k)
            }
            func segment(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat,
                         _ color: Int, _ opacity: Double = 1) {
                var path = Path()
                path.move(to: at(x1, y1))
                path.addLine(to: at(x2, y2))
                context.stroke(path, with: .color(SquarePaint.color(color, opacity)),
                               style: style)
            }
            /// 角度沿用 SVG/LVGL 约定：0° 指 3 点、顺时针为正（y 轴向下）。按 2°
            /// 采样成折线，省掉 `addArc` 在 y 向下坐标系里的方向歧义。
            func arc(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ from: Double,
                     _ to: Double, _ color: Int) {
                var path = Path()
                let steps = max(2, Int((to - from) / 2.0))
                for index in 0 ... steps {
                    let a = (from + (to - from) * Double(index) / Double(steps)) * .pi / 180
                    let p = at(cx + r * CGFloat(cos(a)), cy + r * CGFloat(sin(a)))
                    if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(SquarePaint.color(color)), style: style)
            }
            func dot(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ color: Int,
                     _ opacity: Double = 1) {
                let center = at(cx, cy)
                context.fill(Path(ellipseIn: CGRect(x: center.x - r * k, y: center.y - r * k,
                                                    width: r * 2 * k, height: r * 2 * k)),
                             with: .color(SquarePaint.color(color, opacity)))
            }
            func sun(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat,
                     _ rIn: CGFloat, _ rOut: CGFloat) {
                dot(cx, cy, r, Self.inkSun, 0.20)
                for index in 0 ..< 8 {
                    let a = Double(index) * 45.0 * .pi / 180
                    let s = CGFloat(sin(a)), c = CGFloat(cos(a))
                    segment(cx + rIn * s, cy - rIn * c, cx + rOut * s, cy - rOut * c,
                            Self.inkSun)
                }
            }
            func cloud() {
                segment(6, 17, 17, 17, Self.inkCloud)
                arc(17.25, 13, 4, 274, 359, Self.inkCloud)
                arc(17.25, 13, 4, 0, 94, Self.inkCloud)
                arc(11.95, 11.27, 6, 187, 338, Self.inkCloud)
                arc(7.3, 13.75, 3.5, 112, 248, Self.inkCloud)
            }

            switch cond {
            case 1:
                sun(12, 12, 4.5, 6.5, 9.5)
            case 2:
                sun(17.5, 6.5, 2.8, 4.4, 6.4)   // 太阳在云后，叠压顺序同稿子
                cloud()
            case 3:
                cloud()
            case 4:
                cloud()
                segment(9, 18, 8, 21, Self.inkRain)
                segment(13, 18, 12, 21, Self.inkRain)
                segment(17, 18, 16, 21, Self.inkRain)
            case 5:
                cloud()
                dot(9, 19.5, 0.75, Self.inkSnow)
                dot(13, 21.0, 0.75, Self.inkSnow)
                dot(17, 19.5, 0.75, Self.inkSnow)
            case 6:
                cloud()
                segment(13.4, 17.4, 10.8, 20.2, Self.inkBolt)
                segment(10.8, 20.2, 13.2, 20.2, Self.inkBolt)
                segment(13.2, 20.2, 10.6, 23.0, Self.inkBolt)
            default:
                break   // WEATHER_UNKNOWN：与固件一样不画图标
            }
        }
    }
}

/// 逐日预报的一行。0x26 里没有多日字段，`daily` 只在手机侧由高德预报填，
/// 用来检查这一屏的排版（设备端当前只有「今天」一行）。
struct SquareWeatherDay: Equatable {
    var label = ""
    var cond = 0
    var lowC = 0
    var highC = 0
}

/// 逐时弹层的一格。`rain` 是降水概率 0…100，稿子把 0% 压到 30% 透明度；
/// 逐时同样是手机侧插出来的（高德 v3 不给逐小时），不下发方屏。
struct SquareWeatherHour: Equatable {
    var label = ""
    var cond = 0
    var tempC = 0
    var rain = 0
}

struct SquareWeatherFace: Equatable {
    var clockText = "10:24"
    var city = "北京"
    var cond = 2
    var condition = "多云转晴"
    var tempC = 26
    var feelsC = 28
    var highC = 30
    var lowC = 19
    var days = SquareWeatherFace.demoDays
    var hours = SquareWeatherFace.demoHours
    /// 稿面的第二层：点大卡弹逐时、点任意处返回。
    var hourlyOpen = false
    /// 逐时列表里「当前这一小时」的下标，稿子高亮首格。
    var nowIndex = 0

    var tempText: String { "\(tempC)°" }
    var subText: String { "体感 \(feelsC)° · 最高 \(highC)° / 最低 \(lowC)°" }

    /// 天气码的中文档位名。0x26 只带码不带原文，稿子那句「多云转晴」是手机侧
    /// 从高德原文里来的，下发不到方屏，所以实况数据只能用档位名顶位。
    static func conditionName(_ cond: Int) -> String {
        switch cond {
        case 1: return "晴"
        case 2: return "多云"
        case 3: return "阴"
        case 4: return "雨"
        case 5: return "雪"
        case 6: return "雷阵雨"
        default: return "暂无天气数据"
        }
    }

    /// 温度区间条的映射域：稿子四行共用同一把尺子（17°~30°），取整组最低/最高。
    var barLow: Int { min(lowC, days.map(\.lowC).min() ?? lowC) }
    var barHigh: Int { max(highC, days.map(\.highC).max() ?? highC) }

    /// 某一行区间条在 228pt 轨道上的起点与长度（480 栅格 pt）。
    func barFrame(of day: SquareWeatherDay) -> (x: CGFloat, width: CGFloat) {
        let low = CGFloat(barLow)
        let high = CGFloat(barHigh)
        guard high > low else { return (SquareWeatherCanvas.barLeft,
                                        SquareWeatherCanvas.barWidth) }
        let start = max(0, (CGFloat(day.lowC) - low) / (high - low))
        let end = min(1, (CGFloat(day.highC) - low) / (high - low))
        return (SquareWeatherCanvas.barLeft + start * SquareWeatherCanvas.barWidth,
                max(SquareWeatherCanvas.barHeight,
                    (end - start) * SquareWeatherCanvas.barWidth))
    }

    static let demoDays: [SquareWeatherDay] = [
        SquareWeatherDay(label: "今天", cond: 2, lowC: 19, highC: 30),
        SquareWeatherDay(label: "明天", cond: 1, lowC: 20, highC: 28),
        SquareWeatherDay(label: "周四", cond: 4, lowC: 18, highC: 24),
        SquareWeatherDay(label: "周五", cond: 3, lowC: 17, highC: 22),
    ]

    static let demoHours: [SquareWeatherHour] = [
        SquareWeatherHour(label: "14时", cond: 1, tempC: 26, rain: 0),
        SquareWeatherHour(label: "15时", cond: 2, tempC: 27, rain: 0),
        SquareWeatherHour(label: "16时", cond: 2, tempC: 27, rain: 0),
        SquareWeatherHour(label: "17时", cond: 3, tempC: 25, rain: 0),
        SquareWeatherHour(label: "18时", cond: 4, tempC: 23, rain: 40),
        SquareWeatherHour(label: "19时", cond: 4, tempC: 21, rain: 30),
        SquareWeatherHour(label: "20时", cond: 3, tempC: 20, rain: 0),
        SquareWeatherHour(label: "21时", cond: 3, tempC: 19, rain: 0),
    ]
}

/// 天气画布。数值全部取自 weather.html 的 .topbar/.card/.hero/.daily/.hp 规则块
/// （卡片 448×196 与 448×170 都是 r20、四行各 42 高、逐时弹层 384×384 r24），
/// 与固件端 `weather_page.cpp` 的详情层对应。纯函数式，手势由调用方管。
struct SquareWeatherCanvas: View {
    let face: SquareWeatherFace

    // 稿面几何（480 栅格）
    static let cardLeft: CGFloat = 16
    static let cardWidth: CGFloat = 448
    static let heroTop: CGFloat = 62
    static let heroHeight: CGFloat = 196
    static let labelTop: CGFloat = 272
    static let dailyTop: CGFloat = 294
    static let dailyHeight: CGFloat = 170
    static let rowHeight: CGFloat = 42
    static let barLeft: CGFloat = 148
    static let barWidth: CGFloat = 228
    static let barHeight: CGFloat = 6
    static let popupSide: CGFloat = 384
    static let popupPadding: CGFloat = 18
    static let hourRowHeight: CGFloat = 38
    /// .htitle（padding-top 20 + 15px 行）+ .hlist 的 8px 上边距。
    static let hourRowsTop: CGFloat = 46
    static let hourRowCount = 8

    var body: some View {
        ZStack(alignment: .topLeading) {
            if face.hourlyOpen {
                // .mask：整页先糊 6px，再压 rgba(0,0,0,.55)
                detailLayer.blur(radius: 6)
                SquarePaint.color(0x000000, 0.55)
                    .frame(width: SquarePaint.side, height: SquarePaint.side)
                hourlyPopup
            } else {
                detailLayer
            }
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .clipShape(RoundedRectangle(cornerRadius: SquarePaint.corner, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    // MARK: 详情层

    private var detailLayer: some View {
        ZStack(alignment: .topLeading) {
            backdrop
            topbar
            hero
            squareText("四日预报", left: 22, top: Self.labelTop, width: 200, size: 10,
                       color: SquarePaint.color(0xB4CEE2, 0.42), tracking: 2.4)
            daily
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side, alignment: .topLeading)
    }

    private var backdrop: some View {
        Canvas { context, size in
            let ends = SquarePaint.linearEndpoints(168, size: size)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(stops: [
                    .init(color: SquarePaint.color(0x0D1319), location: 0),
                    .init(color: SquarePaint.color(0x0A0E12), location: 0.55),
                    .init(color: SquarePaint.color(0x06090C), location: 1),
                ]), startPoint: ends.0, endPoint: ends.1))
            // radial-gradient(120% 80% at 18% 0%, rgba(74,152,210,.14), transparent 55%)
            SquarePaint.ellipseGradient(&context,
                                        center: CGPoint(x: size.width * 0.18, y: 0),
                                        rx: size.width * 1.2, ry: size.height * 0.8,
                                        stops: [.init(color: SquarePaint.color(0x4A98D2, 0.14), location: 0),
                                                .init(color: SquarePaint.color(0x4A98D2, 0), location: 0.55)])
            // radial-gradient(110% 70% at 50% 112%, rgba(32,116,182,.16), transparent 60%)
            SquarePaint.ellipseGradient(&context,
                                        center: CGPoint(x: size.width * 0.5, y: size.height * 1.12),
                                        rx: size.width * 1.1, ry: size.height * 0.7,
                                        stops: [.init(color: SquarePaint.color(0x2074B6, 0.16), location: 0),
                                                .init(color: SquarePaint.color(0x2074B6, 0), location: 0.60)])
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
    }

    private var topbar: some View {
        ZStack {
            squareText(face.clockText, left: 22, centerY: 27, width: 70, size: 18,
                       color: SquarePaint.color(0xDEEAF3, 0.86),
                       tracking: 0.5, numeral: true)
            squareText("天 气", left: 0, centerY: 27, width: SquarePaint.side, size: 20,
                       color: SquarePaint.color(0xF0F7FC),
                       weight: .semibold, tracking: 3, alignment: .center)
            squareText(face.city, left: 0, centerY: 27, width: SquarePaint.side - 22,
                       size: 11, color: SquarePaint.color(0xC4DAEA, 0.55),
                       tracking: 0.5, alignment: .trailing)
        }
        .frame(width: SquarePaint.side, height: 54, alignment: .topLeading)
    }

    /// `.card` 规则块：r20、纵向 .92→.92 深灰渐变、1px 淡边、0 6 24 黑阴影。
    private func cardBackground(height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(LinearGradient(colors: [SquarePaint.color(0x11171D, 0.92),
                                          SquarePaint.color(0x0D1217, 0.92)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(SquarePaint.color(0xB4CEE2, 0.08), lineWidth: 1))
            .shadow(color: SquarePaint.color(0x000000, 0.35), radius: 12, y: 6)
            .frame(width: Self.cardWidth, height: height)
    }

    private var hero: some View {
        ZStack(alignment: .topLeading) {
            cardBackground(height: Self.heroHeight)
            squareText(face.tempText, left: 28, top: 10, width: 250, size: 88,
                       color: SquarePaint.color(0xFFFFFF), weight: .bold, tracking: -3,
                       numeral: true)
                .shadow(color: SquarePaint.color(0x5FB2E8, 0.35), radius: 16)
            squareText(face.condition, left: 32, top: 128, width: 250, size: 19,
                       color: SquarePaint.color(0xEDF5FB), tracking: 3)
            squareText(face.subText, left: 32, top: 164, width: 300, size: 13,
                       color: SquarePaint.color(0xC4DAEA, 0.72), tracking: 0.5)
            SquareWeatherGlyph(cond: face.cond, stroke: 4)
                .frame(width: 118, height: 118)
                .position(x: Self.cardWidth - 26 - 59, y: 38 + 59)
        }
        .frame(width: Self.cardWidth, height: Self.heroHeight, alignment: .topLeading)
        .padding(.leading, Self.cardLeft)
        .padding(.top, Self.heroTop)
        .frame(width: SquarePaint.side, height: SquarePaint.side, alignment: .topLeading)
    }

    /// 稿面固定四行；数据不足就按同一天距排下来的真实天数，其余留白。
    private var rows: [SquareWeatherDay] { Array(face.days.prefix(4)) }

    private var daily: some View {
        ZStack(alignment: .topLeading) {
            cardBackground(height: Self.dailyHeight)
            ForEach(Array(rows.enumerated()), id: \.offset) { index, day in
                dailyRow(day, index: index)
            }
        }
        .frame(width: Self.cardWidth, height: Self.dailyHeight, alignment: .topLeading)
        .padding(.leading, Self.cardLeft)
        .padding(.top, Self.dailyTop)
        .frame(width: SquarePaint.side, height: SquarePaint.side, alignment: .topLeading)
    }

    private func dailyRow(_ day: SquareWeatherDay, index: Int) -> some View {
        let bar = face.barFrame(of: day)
        return ZStack(alignment: .topLeading) {
            if index > 0 {
                LinearGradient(colors: [SquarePaint.color(0xB4CEE2, 0.08),
                                        SquarePaint.color(0xB4CEE2, 0.02)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: Self.cardWidth - 74 - 16, height: 1)
                    .position(x: 74 + (Self.cardWidth - 74 - 16) / 2, y: 0.5)
            }
            squareText(day.label, left: 18, top: 13, width: 52, size: 14,
                       color: SquarePaint.color(0xEDF5FB), tracking: 1)
            SquareWeatherGlyph(cond: day.cond, stroke: 1.5)
                .frame(width: 20, height: 20)
                .position(x: 86, y: 21)
            squareText("\(day.lowC)°", left: 106, top: 14, width: 30, size: 13,
                       color: SquarePaint.color(0xC4DAEA, 0.55), alignment: .trailing,
                       numeral: true)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(SquarePaint.color(0xB4CEE2, 0.14))
                .frame(width: Self.barWidth, height: Self.barHeight)
                .position(x: Self.barLeft + Self.barWidth / 2, y: 22)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(LinearGradient(colors: [SquarePaint.color(0x2E6FA3),
                                              SquarePaint.color(0x5FB2E8)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: bar.width, height: Self.barHeight)
                .shadow(color: SquarePaint.color(0x5FB2E8, 0.5), radius: 4)
                .position(x: bar.x + bar.width / 2, y: 22)
            squareText("\(day.highC)°", left: 388, top: 14, width: 44, size: 14,
                       color: SquarePaint.color(0xFFFFFF), weight: .bold, numeral: true)
        }
        .frame(width: Self.cardWidth, height: Self.rowHeight, alignment: .topLeading)
        .padding(.top, CGFloat(index) * Self.rowHeight)
        .frame(width: Self.cardWidth, height: Self.dailyHeight, alignment: .topLeading)
    }

    // MARK: 逐时弹层

    private var hourlyPopup: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let side = Self.popupSide
        return ZStack(alignment: .topLeading) {
            shape.fill(LinearGradient(colors: [SquarePaint.color(0x151C23, 0.97),
                                               SquarePaint.color(0x0D1217, 0.97)],
                                      startPoint: .top, endPoint: .bottom))
                .shadow(color: SquarePaint.color(0x000000, 0.60), radius: 30, y: 24)
            shape.stroke(SquarePaint.color(0xB4CEE2, 0.14), lineWidth: 1)
            popupContent
        }
        .frame(width: side, height: side, alignment: .topLeading)
        .position(x: SquarePaint.side / 2, y: SquarePaint.side / 2)
    }

    private var popupContent: some View {
        let listWidth = Self.popupSide - 2 * Self.popupPadding
        let shown = Array(face.hours.prefix(Self.hourRowCount))
        return ZStack(alignment: .topLeading) {
            squareText("逐 时 预 报", left: Self.popupPadding, top: 20, width: listWidth,
                       size: 15, color: SquarePaint.color(0xEDF5FB), tracking: 3,
                       alignment: .center)
            ForEach(Array(shown.enumerated()), id: \.offset) { index, hour in
                hourRow(hour, index: index, now: index == face.nowIndex, width: listWidth)
            }
            squareText("点击任意处返回", left: 0, centerY: Self.popupSide - 20,
                       width: Self.popupSide, size: 10,
                       color: SquarePaint.color(0xB4CEE0, 0.32),
                       tracking: 2, alignment: .center)
        }
        .frame(width: Self.popupSide, height: Self.popupSide, alignment: .topLeading)
    }

    private func hourRow(_ hour: SquareWeatherHour, index: Int, now: Bool,
                         width: CGFloat) -> some View {
        let top = Self.hourRowsTop + CGFloat(index) * Self.hourRowHeight
        let mid = Self.hourRowHeight / 2
        // .hrow.now + .hrow::before：紧跟高亮行后面那条分隔线两端各缩 8px
        let inset: CGFloat = index == face.nowIndex + 1 ? 8 : 0
        return ZStack(alignment: .topLeading) {
            if now {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(SquarePaint.color(0x3E90C9, 0.16))
                    .frame(width: width, height: Self.hourRowHeight)
                    .position(x: width / 2, y: mid)
            }
            if index > 0 {
                LinearGradient(colors: [SquarePaint.color(0xB4CEE2, 0.08),
                                        SquarePaint.color(0xB4CEE2, 0.02)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: width - 2 * inset, height: 1)
                    .position(x: width / 2, y: 0.5)
            }
            squareText(hour.label, left: 0, centerY: mid, width: 56, size: 13,
                       color: now ? SquarePaint.color(0x9FD4F5)
                                  : SquarePaint.color(0xC4DAEA, 0.75),
                       tracking: 0.5, numeral: true)
            SquareWeatherGlyph(cond: hour.cond, stroke: 1.6)
                .frame(width: 22, height: 22)
                .position(x: 70, y: mid)
            squareText("\(hour.rain)%", left: 248, centerY: mid, width: 46, size: 11,
                       color: SquarePaint.color(0x5FB2E8, hour.rain == 0 ? 0.30 : 0.85),
                       alignment: .trailing, numeral: true)
            squareText("\(hour.tempC)°", left: 294, centerY: mid, width: 54, size: 15,
                       color: SquarePaint.color(0xFFFFFF), weight: .semibold,
                       alignment: .trailing, numeral: true)
        }
        .frame(width: width, height: Self.hourRowHeight, alignment: .topLeading)
        .padding(.leading, Self.popupPadding)
        .padding(.top, top)
        .frame(width: Self.popupSide, height: Self.popupSide, alignment: .topLeading)
    }
}

// MARK: - 页面派发

/// 方屏上能画出来的页面。导航页直接复用现有的 `RoundFace`，
/// 其余七页（车速/音乐/姿态/等待导航/设置/通知/天气）用上面按设计稿实现的画布。
enum SquarePanelFace: Equatable {
    case navigation(RoundFace)
    case speed(SquareSpeedFace)
    case music(SquareMusicFace)
    case attitude(SquareAttitudeFace)
    case waiting(SquareWaitingFace)
    case settings(SquareSettingsFace)
    case notifications(SquareNotificationFace)
    case weather(SquareWeatherFace)
}

/// 480 原生栅格、不缩放的方屏画面。给 SceneKit 外壳当屏内快照用：
/// `SquarePanelView` 是 GeometryReader，ImageRenderer 在离屏宿主里量不到尺寸，
/// 缩放量算成 0 会画出一张空图（和 RoundFaceView 同一个坑）。
struct SquarePanelNative: View {
    let face: SquarePanelFace

    var body: some View {
        ZStack {
            switch face {
            case let .navigation(round):
                RoundFaceNative(face: round)
            case let .speed(speed):
                SquareSpeedCanvas(face: speed)
            case let .music(music):
                SquareLyricsCanvas(face: music)
            case let .attitude(attitude):
                SquareAttitudeCanvas(face: attitude)
            case let .waiting(waiting):
                SquareWaitingCanvas(face: waiting)
            case let .settings(settings):
                SquareSettingsCanvas(face: settings)
            case let .notifications(notices):
                SquareNotificationCanvas(face: notices)
            case let .weather(weather):
                SquareWeatherCanvas(face: weather)
            }
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .clipShape(RoundedRectangle(cornerRadius: SquarePaint.corner, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
}

/// 把任意一页按 480 栅格等比缩放到给定尺寸，和 RoundFaceView 同一套做法。
struct SquarePanelView: View {
    let face: SquarePanelFace

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            SquarePanelNative(face: face)
                .scaleEffect(side / SquarePaint.side, anchor: .center)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
