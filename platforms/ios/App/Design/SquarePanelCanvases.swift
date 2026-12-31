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

/// 弹层当前调的那一项。nil = 列表态。
enum SquareSettingsPopup: String, Equatable {
    case brightness, volume
    var title: String { self == .brightness ? "屏幕亮度" : "提示音量" }
}

/// 设置页数据。设备侧由 `mosaico_settings` 组件持有同样的字段，这里镜像一份
/// 给「固件模拟」用。卫星数是 iOS 拿不到的量，只在模拟里作为预制值出现。
struct SquareSettingsFace: Equatable {
    var clockText = "10:24"
    var versionText = "v1.2.0"
    var brightness = 70
    var volume = 40
    var bluetoothOn = true
    var bluetoothName = "MOTO-X · 已连接"
    var locationOn = true
    var satellites = 14
    var signalText = "信号良好"
    var units = "km/h"
    var popup: SquareSettingsPopup?
    /// 弹层里正在拖的那一项的百分比；nil 时按 popup 对应的行值取。
    var popupValue: Int?

    var popupPercent: Int {
        popupValue ?? (popup == .volume ? volume : brightness)
    }
}

/// 设置页画布：三组五项 + 亮度/音量大横条弹层。纯函数式——弹层开合、开关
/// 翻转都由调用方改 `SquareSettingsFace` 后重画，画布自己不管手势。
struct SquareSettingsCanvas: View {
    let face: SquareSettingsFace

    // 数值出处：settings.html 的 .screen/.topbar/.list/.row/.popup 与交接文档
    // 「一屏布局」表（顶栏 54、列表 left/right 16、行高 56、卡片 448 r18、
    // 弹层 360×156、大横条 312×44）。
    static let listWidth: CGFloat = 448
    static let firstLabelTop: CGFloat = 60
    static let labelBlock: CGFloat = 26
    static let rowHeight: CGFloat = 56
    static let groupGap: CGFloat = 12

    var body: some View {
        ZStack {
            backdrop
            topBar
            VStack(alignment: .leading, spacing: Self.groupGap) {
                group(label: "显示与提示") {
                    sliderRow(.sun, name: "屏幕亮度", percent: face.brightness)
                    sliderRow(.speaker, name: "提示音量", percent: face.volume, separator: true)
                }
                group(label: "连接") {
                    switchRow(.bluetooth, name: "蓝牙",
                              subtitle: face.bluetoothName, on: face.bluetoothOn, dot: false)
                    switchRow(.pin, name: "定位服务",
                              subtitle: "\(face.satellites) 颗卫星 · \(face.signalText)",
                              on: face.locationOn, dot: face.locationOn, separator: true)
                }
                group(label: "通用") {
                    valueRow(.gauge, name: "单位制", value: face.units)
                }
            }
            .frame(width: Self.listWidth, alignment: .leading)
            .position(x: 240, y: Self.firstLabelTop + totalListHeight / 2)
            if let popup = face.popup {
                popupLayer(popup)
            }
        }
        .frame(width: SquarePaint.side, height: SquarePaint.side)
        .clipShape(RoundedRectangle(cornerRadius: SquarePaint.corner, style: .continuous))
    }

    /// 整列高度：三个标签块 + 三张卡（卡高 = 行数×56 + 上下 1px 描边）+ 两处间距。
    static func listHeight(rowsPerGroup: [Int]) -> CGFloat {
        CGFloat(rowsPerGroup.count) * labelBlock
            + CGFloat(rowsPerGroup.reduce(0) { $0 + $1 }) * rowHeight
            + CGFloat(rowsPerGroup.count * 2)
            + CGFloat(max(0, rowsPerGroup.count - 1)) * groupGap
    }

    private var totalListHeight: CGFloat { Self.listHeight(rowsPerGroup: [2, 2, 1]) }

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
            Text(face.versionText)
                .font(SquarePaint.numeral(11))
                .tracking(0.5)
                .foregroundColor(SquarePaint.color(0xC4DAEA, 0.55))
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

    /// 行外壳：图标砖 + 文案 + 右侧内容。分隔线走稿内 `.row + .row::before`：
    /// 只有非首行有，贴在行顶，左起 62（= 14 内边距 + 36 图标砖 + 12 间距）、右止 14。
    private func row<Trailing: View>(icon: SquareSettingsIcon, name: String, subtitle: String?,
                                     separator: Bool = false,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            brick(icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 15))
                    .tracking(0.5)
                    .foregroundColor(SquarePaint.color(0xEDF5FB))
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .tracking(0.3)
                        .foregroundColor(SquarePaint.color(0xB4CEE0, 0.5))
                        .lineLimit(1)
                }
            }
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

    /// 亮度/音量行：右侧只有百分比 + 箭头（细滑杆在屏上划不准，稿里改成点行弹层）。
    private func sliderRow(_ icon: SquareSettingsIcon, name: String, percent: Int,
                           separator: Bool = false) -> some View {
        row(icon: icon, name: name, subtitle: nil, separator: separator) {
            Text("\(percent)%")
                .font(SquarePaint.numeral(13))
                .tracking(0.5)
                .foregroundColor(SquarePaint.color(0xC4DAEA, 0.75))
                .fixedSize()
            Chevron()
                .frame(width: 8, height: 8)
                .padding(.leading, 8)
        }
    }

    /// 单位制行：右侧是文本而不是百分比。
    private func valueRow(_ icon: SquareSettingsIcon, name: String, value: String) -> some View {
        row(icon: icon, name: name, subtitle: nil) {
            Text(value)
                .font(SquarePaint.numeral(13))
                .tracking(0.5)
                .foregroundColor(SquarePaint.color(0xC4DAEA, 0.75))
                .fixedSize()
            Chevron()
                .frame(width: 8, height: 8)
                .padding(.leading, 8)
        }
    }

    private func switchRow(_ icon: SquareSettingsIcon, name: String, subtitle: String,
                           on: Bool, dot: Bool, separator: Bool = false) -> some View {
        row(icon: icon, name: name, subtitle: subtitle, separator: separator) {
            if dot {
                Circle()
                    .fill(SquarePaint.color(0x5AD07E))
                    .frame(width: 7, height: 7)
                    .shadow(color: SquarePaint.color(0x5AD07E, 0.8), radius: 4)
                    .padding(.trailing, 8)
            }
            SquareSettingsSwitch(on: on)
        }
    }

    // MARK: 弹层

    private func popupLayer(_ popup: SquareSettingsPopup) -> some View {
        let percent = max(0, min(100, face.popupPercent))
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
                    Text("\(percent)%")
                        .font(SquarePaint.numeral(30).weight(.bold))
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
                        .frame(width: barWidth * CGFloat(percent) / 100)
                        .shadow(color: SquarePaint.color(0x5FB2E8, 0.55), radius: 8)
                    // 稿内 .p-knob：32 白芯 + 4px 深色外圈（box-shadow spread），圆心在 pct% 处，
                    // 不做边界钳制，和 CSS 的 left:pct% + translate(-50%) 一致。
                    ZStack {
                        Circle().fill(SquarePaint.color(0x0A0E12, 0.92))
                        Circle().fill(Color.white).frame(width: 32, height: 32)
                    }
                    .frame(width: 40, height: 40)
                    .shadow(color: SquarePaint.color(0x5FB2E8, 0.8), radius: 9)
                    .offset(x: barWidth * CGFloat(percent) / 100 - 20)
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

/// 设置页的五个图标。稿内是 24 网格的 SVG 线性图标（stroke 1.9、圆角端点），
/// 交接文档说明固件侧同样用 lv_draw_* 手绘，所以这里保持同一套路径数据。
enum SquareSettingsIcon: String, CaseIterable, View {
    case sun, speaker, bluetooth, pin, gauge

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 24
            var layer = context
            layer.scaleBy(x: scale, y: scale)
            let style = StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)
            let ink = GraphicsContext.Shading.color(SquarePaint.color(0x74B7E2))
            switch self {
            case .sun:
                layer.stroke(Path(ellipseIn: CGRect(x: 8, y: 8, width: 8, height: 8)),
                             with: ink, style: style)
                for ray in Self.sunRays {
                    var path = Path()
                    path.move(to: ray.0)
                    path.addLine(to: ray.1)
                    layer.stroke(path, with: ink, style: style)
                }
            case .speaker:
                var horn = Path()
                horn.move(to: CGPoint(x: 4, y: 9))
                for point in [CGPoint(x: 4, y: 15), CGPoint(x: 8, y: 15), CGPoint(x: 13, y: 19),
                              CGPoint(x: 13, y: 5), CGPoint(x: 8, y: 9)] {
                    horn.addLine(to: point)
                }
                horn.closeSubpath()
                layer.stroke(horn, with: ink, style: style)
                layer.stroke(Self.wave(center: CGPoint(x: 12.95, y: 12), radius: 5, halfDeg: 44.43),
                             with: ink, style: style)
                layer.stroke(Self.wave(center: CGPoint(x: 12.98, y: 12), radius: 8.5, halfDeg: 44.71),
                             with: ink, style: style)
            case .bluetooth:
                var mark = Path()
                mark.move(to: CGPoint(x: 7, y: 7))
                for point in [CGPoint(x: 17, y: 17), CGPoint(x: 12, y: 21), CGPoint(x: 12, y: 3),
                              CGPoint(x: 17, y: 7), CGPoint(x: 7, y: 17)] {
                    mark.addLine(to: point)
                }
                layer.stroke(mark, with: ink, style: style)
            case .pin:
                // M12 2a8 8 0 0 1 8 8 c0 5 -8 12 -8 12 S4 15 4 10 a8 8 0 0 1 8-8z
                // 三段分开描（圆角端点接得上），省掉 Path.addArc 的方向歧义。
                layer.stroke(SquarePaint.arc(8, from: 0, to: 90,
                                             center: CGPoint(x: 12, y: 10)),
                             with: ink, style: style)
                var tip = Path()
                tip.move(to: CGPoint(x: 20, y: 10))
                tip.addCurve(to: CGPoint(x: 12, y: 22),
                             control1: CGPoint(x: 20, y: 15), control2: CGPoint(x: 12, y: 22))
                tip.addCurve(to: CGPoint(x: 4, y: 10),
                             control1: CGPoint(x: 12, y: 22), control2: CGPoint(x: 4, y: 15))
                layer.stroke(tip, with: ink, style: style)
                layer.stroke(SquarePaint.arc(8, from: 270, to: 360,
                                             center: CGPoint(x: 12, y: 10)),
                             with: ink, style: style)
                layer.stroke(Path(ellipseIn: CGRect(x: 9, y: 7, width: 6, height: 6)),
                             with: ink, style: style)
            case .gauge:
                // M4 16a8 8 0 0 1 16 0 → 圆心 (12,16)、r8 的上半圆
                layer.stroke(SquarePaint.arc(8, from: -90, to: 90,
                                             center: CGPoint(x: 12, y: 16)),
                             with: ink, style: style)
                var needle = Path()
                needle.move(to: CGPoint(x: 12, y: 16))
                needle.addLine(to: CGPoint(x: 16.5, y: 11))
                layer.stroke(needle, with: ink, style: style)
                layer.stroke(Path(ellipseIn: CGRect(x: 10.4, y: 14.4, width: 3.2, height: 3.2)),
                             with: ink, style: style)
            }
        }
    }

    /// 稿内 8 条光芒线。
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

    /// 声波：以 (center, radius) 为圆心、跨 ±halfDeg 的弧（稿内 `a r r 0 0 1` 的解，
    /// 半角 = asin(半弦/r)）。按点采样，同 SquarePaint.arc 的做法。
    private static func wave(center: CGPoint, radius: CGFloat, halfDeg: Double) -> Path {
        var path = Path()
        let steps = 12
        for index in 0 ... steps {
            let deg = -halfDeg + 2 * halfDeg * Double(index) / Double(steps)
            let a = deg * Double.pi / 180
            let point = CGPoint(x: center.x + radius * CGFloat(cos(a)),
                                y: center.y + radius * CGFloat(sin(a)))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

// MARK: - 页面派发

/// 方屏上能画出来的页面。导航页直接复用现有的 `RoundFace`，
/// 其余五页（车速/音乐/姿态/等待导航/设置）用上面按设计稿实现的画布。
enum SquarePanelFace: Equatable {
    case navigation(RoundFace)
    case speed(SquareSpeedFace)
    case music(SquareMusicFace)
    case attitude(SquareAttitudeFace)
    case waiting(SquareWaitingFace)
    case settings(SquareSettingsFace)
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
