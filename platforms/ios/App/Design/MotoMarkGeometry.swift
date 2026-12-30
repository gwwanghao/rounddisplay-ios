import CoreGraphics
import Foundation

/// 小方屏标志的唯一几何来源：App 内的 `MotoMark` 与图标脚本共用。
///
/// 标志 = 一圈圆角方框（480 × 480 方屏本体）+ 一条两端带空心圆点的折返路线。
/// 数值全部取自设计稿 `square-mini-mark.svg`：512 viewBox 里方框 44…468、
/// rx 104、描边 26；路线组 `translate(107.2 107.2) scale(12.4)`，24 格空间里
/// 描边 2、肘部半径 3.5、端点圆半径 2。设计盒仍是 100 × 100，y 向下。
enum MotoMarkGeometry {
    static let designSize: CGFloat = 100
    static let center = CGPoint(x: 50, y: 50)

    /// 512 viewBox → 100 设计盒。
    private static let u: CGFloat = 100.0 / 512.0
    /// 设计稿路线组的 24 格空间 → 100 设计盒（scale(12.4) 后再按 `u` 折算）。
    private static let g: CGFloat = 12.4 * u
    /// 四分之一圆弧的贝塞尔控制点距离系数（Hermite 近似常量）。
    private static let kappa: CGFloat = 0.552284749831

    static let ringRadius: CGFloat = 212 * u
    static let ringCorner: CGFloat = 104 * u
    static let ringStrokeWidth: CGFloat = 26 * u
    static let routeStrokeWidth: CGFloat = 2 * g
    static let elbowRadius: CGFloat = 3.5 * g
    static let dotRadius: CGFloat = 2 * g

    private static let right = CGVector(dx: 1, dy: 0)
    private static let left = CGVector(dx: -1, dy: 0)
    private static let up = CGVector(dx: 0, dy: -1)
    private static let down = CGVector(dx: 0, dy: 1)

    /// 设计稿 24 格坐标 → 100 设计盒：先 scale(12.4)，再平移 107.2，最后折算。
    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: (107.2 + 12.4 * x) * u, y: (107.2 + 12.4 * y) * u)
    }

    /// 方屏边框的中心线（按 `ringStrokeWidth` 描边，圆角连接）。
    /// 手搓圆角矩形：只用 `addArc(tangent1End:)`，Xcode 14.2 那套 SDK 上零风险。
    static func ringCenterline() -> CGPath {
        let x0 = center.x - ringRadius
        let y0 = center.y - ringRadius
        let x1 = center.x + ringRadius
        let y1 = center.y + ringRadius
        let r = ringCorner
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x0 + r, y: y0))
        path.addLine(to: CGPoint(x: x1 - r, y: y0))
        path.addArc(tangent1End: CGPoint(x: x1, y: y0),
                    tangent2End: CGPoint(x: x1, y: y0 + r), radius: r)
        path.addLine(to: CGPoint(x: x1, y: y1 - r))
        path.addArc(tangent1End: CGPoint(x: x1, y: y1),
                    tangent2End: CGPoint(x: x1 - r, y: y1), radius: r)
        path.addLine(to: CGPoint(x: x0 + r, y: y1))
        path.addArc(tangent1End: CGPoint(x: x0, y: y1),
                    tangent2End: CGPoint(x: x0, y: y1 - r), radius: r)
        path.addLine(to: CGPoint(x: x0, y: y0 + r))
        path.addArc(tangent1End: CGPoint(x: x0, y: y0),
                    tangent2End: CGPoint(x: x0 + r, y: y0), radius: r)
        path.closeSubpath()
        return path
    }

    /// 折返路线的中心线：下横向右 → 右侧半圆上翻 → 中横向左 → 左侧半圆上翻 → 上横向右。
    /// 半圆用两段四分之一贝塞尔拼：`addArc(center:)` 的方向参数在 y 向下的坐标里
    /// 极易写反，这里直接给切线，SDK 与编译器都没有歧义。
    static func routeCenterline() -> CGPath {
        var path = CGMutablePath()
        path.move(to: p(11, 19))
        path.addLine(to: p(16.5, 19))
        addQuarter(&path, from: p(16.5, 19), fromTangent: right,
                   to: p(20, 15.5), toTangent: up, radius: elbowRadius)
        addQuarter(&path, from: p(20, 15.5), fromTangent: up,
                   to: p(16.5, 12), toTangent: left, radius: elbowRadius)
        path.addLine(to: p(8.5, 12))
        addQuarter(&path, from: p(8.5, 12), fromTangent: left,
                   to: p(5, 8.5), toTangent: up, radius: elbowRadius)
        addQuarter(&path, from: p(5, 8.5), fromTangent: up,
                   to: p(8.5, 5), toTangent: right, radius: elbowRadius)
        path.addLine(to: p(13, 5))
        return path
    }

    /// 路线两端的空心圆点：中心线圆，描边后即设计稿里的圆环。
    static func dotsCenterline() -> CGPath {
        var path = CGMutablePath()
        addDot(&path, at: p(5, 19), radius: dotRadius)
        addDot(&path, at: p(20, 5), radius: dotRadius)
        return path
    }

    static func ringOutline() -> CGPath {
        ringCenterline().copy(strokingWithWidth: ringStrokeWidth, lineCap: .round,
                              lineJoin: .round, miterLimit: 4)
    }

    static func routeOutline() -> CGPath {
        let path = CGMutablePath()
        path.addPath(routeCenterline().copy(strokingWithWidth: routeStrokeWidth,
                                            lineCap: .round, lineJoin: .round, miterLimit: 4))
        path.addPath(dotsCenterline().copy(strokingWithWidth: routeStrokeWidth,
                                           lineCap: .round, lineJoin: .round, miterLimit: 4))
        return path
    }

    /// 单段四分之一圆弧：`fromTangent` 是起点单位切线，`toTangent` 是终点单位切线。
    private static func addQuarter(_ path: inout CGMutablePath, from: CGPoint,
                                   fromTangent: CGVector, to: CGPoint,
                                   toTangent: CGVector, radius: CGFloat) {
        let k = radius * kappa
        path.addCurve(
            to: to,
            control1: CGPoint(x: from.x + fromTangent.dx * k, y: from.y + fromTangent.dy * k),
            control2: CGPoint(x: to.x - toTangent.dx * k, y: to.y - toTangent.dy * k))
    }

    private static func addDot(_ path: inout CGMutablePath, at c: CGPoint, radius: CGFloat) {
        let rightPoint = CGPoint(x: c.x + radius, y: c.y)
        path.move(to: rightPoint)
        let bottom = CGPoint(x: c.x, y: c.y + radius)
        let leftPoint = CGPoint(x: c.x - radius, y: c.y)
        let top = CGPoint(x: c.x, y: c.y - radius)
        addQuarter(&path, from: rightPoint, fromTangent: up.reversed,
                   to: bottom, toTangent: left, radius: radius)
        addQuarter(&path, from: bottom, fromTangent: left,
                   to: leftPoint, toTangent: up, radius: radius)
        addQuarter(&path, from: leftPoint, fromTangent: up,
                   to: top, toTangent: right, radius: radius)
        addQuarter(&path, from: top, fromTangent: right,
                   to: rightPoint, toTangent: down, radius: radius)
        path.closeSubpath()
    }

    /// 变换：把 100 设计盒等比塞进 `rect`。
    static func transform(into rect: CGRect) -> CGAffineTransform {
        let scale = min(rect.width, rect.height) / designSize
        let dx = rect.midX - designSize * scale / 2
        let dy = rect.midY - designSize * scale / 2
        return CGAffineTransform(translationX: dx, y: dy).scaledBy(x: scale, y: scale)
    }

    static func path(_ source: CGPath, in rect: CGRect) -> CGPath {
        var transform = transform(into: rect)
        return source.copy(using: &transform) ?? source
    }
}

private extension CGVector {
    /// 设计盒 y 向下，`up` 的反向即向下。
    var down: CGVector { CGVector(dx: 0, dy: 1) }
    var reversed: CGVector { CGVector(dx: -dx, dy: -dy) }
}
