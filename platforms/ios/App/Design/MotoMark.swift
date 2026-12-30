import SwiftUI

/// The Glimpse mark as a resolution-independent shape.
struct MotoMarkShape: Shape {
    enum Part { case all, ring, route }
    var part: Part = .all

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if part == .all || part == .ring {
            path.addPath(Path(MotoMarkGeometry.path(MotoMarkGeometry.ringOutline(), in: rect)))
        }
        if part == .all || part == .route {
            path.addPath(Path(MotoMarkGeometry.path(MotoMarkGeometry.routeOutline(), in: rect)))
        }
        return path
    }
}

struct MotoMark: View {
    var color: Color = Moto.ink

    var body: some View {
        MotoMarkShape()
            .fill(color, style: FillStyle(eoFill: false))
            .aspectRatio(1, contentMode: .fit)
            .accessibilityHidden(true)
    }
}

/// Mark + "小方屏" wordmark.
struct MotoLockup: View {
    var height: CGFloat = 22
    var color: Color = Moto.ink

    var body: some View {
        HStack(spacing: height * 0.38) {
            MotoMark(color: color)
                .frame(width: height, height: height)
            Text("小方屏")
                .font(.system(size: height * 0.78, weight: .bold))
                .tracking(-height * 0.015)
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("小方屏")
        .accessibilityAddTraits(.isHeader)
    }
}
