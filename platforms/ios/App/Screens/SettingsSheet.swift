import PhotosUI
import SwiftUI
import UIKit

/// The former settings sheet, now embedded on the home screen as cards.
/// Reboot lives in the home top bar;「我的圆屏」is reached from the status pill.
struct HomeSettingsCards: View {
    @ObservedObject var model: AppModel
    let present: (MotoSheet) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                MotoSectionHeader("圆屏")
                NavigationLink {
                    HomePagesSettingsView(model: model)
                } label: {
                    entryRow("首页设置", systemImage: "square.stack", value: pagesSummary)
                }
                .accessibilityIdentifier("display-page-settings")
                NavigationLink {
                    SpeedSettingsView(model: model)
                } label: {
                    entryRow("车速设置", systemImage: "speedometer",
                             value: "\(model.speedShowThreshold) km/h")
                }
                .accessibilityIdentifier("speed-settings")
                NavigationLink {
                    BootLogoView(model: model)
                } label: {
                    entryRow("开机画面", systemImage: "power")
                }
                .accessibilityIdentifier("boot-logo-settings")
                NavigationLink {
                    ChannelSettingsView(model: model)
                } label: {
                    entryRow("通道设置", systemImage: "arrow.triangle.2.circlepath",
                             value: model.wifiMirrorEnabled ? "Wi-Fi" : "蓝牙")
                }
                .accessibilityIdentifier("transport-channel-settings")
                NavigationLink {
                    BrightnessSettingsView(model: model)
                } label: {
                    entryRow("亮度调节", systemImage: "sun.max", value: "\(model.displayBrightness)%")
                }
                .accessibilityIdentifier("display-brightness-settings")
                VStack(alignment: .leading, spacing: 10) {
                    Text("圆屏主题")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Moto.inkSecondary)
                        .padding(.horizontal, 6)
                    // 四张独立主题整合为两组日夜主题对。
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)
                        ],
                        spacing: 10
                    ) {
                        ThemeOptionCard(
                            title: "经典夜-白",
                            isSelected: model.displayThemePair == 0
                        ) {
                            ZStack {
                                ClassicFacePreview(theme: .ink, side: 54)
                                    .offset(x: -8, y: -4)
                                ClassicFacePreview(theme: .street, side: 54)
                                    .offset(x: 8, y: 4)
                            }
                        }
                        .onTapGesture { model.setDisplayThemePair(0) }
                        .accessibilityIdentifier("home-theme-classic-pair")
                        ThemeOptionCard(
                            title: "3D夜-白",
                            isSelected: model.displayThemePair == 1
                        ) {
                            ZStack {
                                Tile3DFacePreview(side: 54)
                                    .offset(x: -8, y: -4)
                                Tile3DFacePreview(side: 54, day: true)
                                    .offset(x: 8, y: 4)
                            }
                        }
                        .onTapGesture { model.setDisplayThemePair(1) }
                        .accessibilityIdentifier("home-theme-tile3d-pair")
                    }
                    Toggle("按时段自动切换夜 / 白", isOn: Binding(
                        get: { model.themeAutoSwitchEnabled },
                        set: { model.setThemeAutoSwitchEnabled($0) }
                    ))
                    .accessibilityIdentifier("theme-auto-switch")
                    if model.themeAutoSwitchEnabled {
                        DatePicker(
                            "夜间开始",
                            selection: Binding(
                                get: {
                                    Calendar.current.date(
                                        bySettingHour: model.nightStartMinutes / 60,
                                        minute: model.nightStartMinutes % 60,
                                        second: 0, of: Date()
                                    ) ?? Date()
                                },
                                set: { date in
                                    let parts = Calendar.current.dateComponents(
                                        [.hour, .minute], from: date
                                    )
                                    model.setNightStartMinutes(
                                        (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                                    )
                                }
                            ),
                            displayedComponents: .hourAndMinute
                        )
                        DatePicker(
                            "白天开始",
                            selection: Binding(
                                get: {
                                    Calendar.current.date(
                                        bySettingHour: model.nightEndMinutes / 60,
                                        minute: model.nightEndMinutes % 60,
                                        second: 0, of: Date()
                                    ) ?? Date()
                                },
                                set: { date in
                                    let parts = Calendar.current.dateComponents(
                                        [.hour, .minute], from: date
                                    )
                                    model.setNightEndMinutes(
                                        (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                                    )
                                }
                            ),
                            displayedComponents: .hourAndMinute
                        )
                        Text("每天 \(timeText(model.nightStartMinutes)) 至 \(timeText(model.nightEndMinutes)) 使用夜景，其余时间使用白景；当前为\(model.displayThemeIsNight ? "夜" : "白")景。")
                            .font(.footnote)
                            .foregroundStyle(Moto.inkSecondary)
                    } else {
                        Picker("手动显示", selection: Binding(
                            get: { model.displayThemeIsNight },
                            set: { model.setDisplayThemeNight($0) }
                        )) {
                            Text("夜").tag(true)
                            Text("白").tag(false)
                        }
                        .pickerStyle(.segmented)
                    }
                    Text("每组主题共用同一套布局与几何，只切换夜/白色板。3D 夜使用纯黑背景；自动切换由手机按时间执行，连接圆屏后立即同步。")
                        .font(.footnote)
                        .foregroundStyle(Moto.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                    Divider()
                    NavigationLink {
                        ThemeSettingsView(model: model)
                    } label: {
                        HStack(spacing: 14) {
                            MotoRowIcon(systemImage: "paintpalette")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("主题设置")
                                    .foregroundStyle(Moto.ink)
                                Text("每个主题单独设置背景与配色")
                                    .font(.caption)
                                    .foregroundStyle(Moto.inkSecondary)
                            }
                            Spacer(minLength: 8)
                            Text(model.themeBackgroundsSummary)
                                .font(.subheadline)
                                .foregroundStyle(Moto.inkSecondary)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(Moto.inkTertiary)
                        }
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("theme-background-settings")
                }
                .padding(16)
                .motoCard()
            }

            VStack(alignment: .leading, spacing: 10) {
                MotoSectionHeader("地图与导航")
                VStack(alignment: .leading, spacing: 10) {
                    Text("导航方式")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Moto.inkSecondary)
                        .padding(.horizontal, 6)
                    HStack(spacing: 10) {
                        ForEach(NavigationTravelMode.allCases) { mode in
                            TravelModeChip(mode: mode, isSelected: model.travelMode == mode) {
                                model.setTravelMode(mode)
                            }
                        }
                    }
                    Text(model.isNavigationActive
                        ? "高德按所选方式算路。导航中修改会在下一次重新算路时生效。"
                        : "高德按所选方式算路：驾车含实时路况，步行与骑行按对应速度估算时间。")
                        .font(.footnote)
                        .foregroundStyle(Moto.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }
                .padding(16)
                .motoCard()
                entryButton("离线地图", systemImage: "arrow.down.to.line") {
                    present(.maps)
                }
                .accessibilityIdentifier("map-downloads-button")
                entryButton("演示导航", systemImage: "play.circle") {
                    model.startDemoNavigation()
                }
                .disabled(model.isNavigationActive)
                .accessibilityIdentifier("demo-navigation-button")
                NavigationLink {
                    GatewaySettingsForm(model: model)
                } label: {
                    entryRow("高德 Key", systemImage: "key", value: model.amapKeyDisplayName)
                }
                .accessibilityIdentifier("amap-key-settings-button")
            }

            VStack(alignment: .leading, spacing: 10) {
                MotoSectionHeader("联动")
                NavigationLink {
                    LinkageSettingsView(model: model)
                } label: {
                    entryRow("联动设置", systemImage: "link")
                }
                .accessibilityIdentifier("linkage-settings")
            }

            VStack(alignment: .leading, spacing: 10) {
                MotoSectionHeader("隐私")
                NavigationLink {
                    DataUseContent()
                } label: {
                    entryRow("隐私与数据", systemImage: "hand.raised")
                }
                .accessibilityIdentifier("privacy-data-button")
                entryButtonWithAccessory("定位与蓝牙权限", systemImage: "location") {
                    openSystemSettings()
                } accessory: {
                    Text(model.searchLocationStatusText)
                        .font(.subheadline)
                        .foregroundStyle(Moto.inkSecondary)
                    Image(systemName: "arrow.up.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Moto.inkTertiary)
                }
            }
        }
    }

    private var pagesSummary: String {
        let visible = model.displayPages.order.filter { !model.displayPages.hidden.contains($0) }
        return "\(model.displayThemePairName) · \(visible.count + 1) 页"
    }

    private func timeText(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    private func entryRow(_ title: String, systemImage: String, value: String? = nil) -> some View {
        HStack(spacing: 14) {
            MotoRowIcon(systemImage: systemImage)
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(Moto.ink)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(Moto.inkSecondary)
                    .lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Moto.inkTertiary)
        }
        .padding(16)
        .motoCard()
        .contentShape(RoundedRectangle(cornerRadius: Moto.cardRadius, style: .continuous))
    }

    private func entryButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            entryRow(title, systemImage: systemImage)
        }
        .buttonStyle(MotoPressableStyle())
    }

    private func entryButtonWithAccessory<Accessory: View>(
        _ title: String,
        systemImage: String,
        action: @escaping () -> Void,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                MotoRowIcon(systemImage: systemImage)
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Moto.ink)
                Spacer(minLength: 8)
                accessory()
            }
            .padding(16)
            .motoCard()
            .contentShape(RoundedRectangle(cornerRadius: Moto.cardRadius, style: .continuous))
        }
        .buttonStyle(MotoPressableStyle())
    }
}

/// The app icon, drawn live so it always matches the shipped mark.
struct MotoAppGlyph: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(white: 0.13), Color(white: 0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                MotoMarkShape()
                    .fill(Color(red: 0.953, green: 0.957, blue: 0.937))
                    .frame(width: side * 0.66, height: side * 0.66)
            }
            .frame(width: side, height: side)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// 主题选择卡：圆屏实时预览 + 名称，选中态描边高亮。
struct ThemeOptionCard<Preview: View>: View {
    let title: String
    let isSelected: Bool
    @ViewBuilder let preview: Preview

    var body: some View {
        VStack(spacing: 8) {
            preview
                .frame(width: 76, height: 76)
            Text(title)
                .font(.caption2.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Moto.ink : Moto.inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isSelected ? Moto.raised : Color.clear)
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Moto.ink, lineWidth: 1.5)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 3D 夜（17）与 3D 日（18）主题缩略图：同一套 45° 透视路网，仅切换日夜配色。
struct Tile3DFacePreview: View {
    var side: CGFloat = 76
    var day: Bool = false

    private static let nightSky = Color.black
    private static let nightGround = Color.black
    private static let nightMajor = rgb(0x3C4959)
    private static let nightMinor = rgb(0x333F4C)
    private static let nightRoof = rgb(0x242E39)
    private static let nightWall = rgb(0x141C24)
    private static let nightRoute = rgb(0x1F5BB0)
    private static let nightEdge = rgb(0x0F2E58)

    private static let daySky = rgb(0xD8E7F6)
    private static let dayNearHorizon = rgb(0xEEF5FC)
    private static let dayHorizon = rgb(0xC9D4E2)
    private static let dayGround = rgb(0xFFFFFF)
    private static let dayMajor = rgb(0xFAFAFA)
    private static let dayMinor = rgb(0xFAFAFA)
    private static let dayRoof = rgb(0xE8E8E8)
    private static let dayWall = rgb(0xC8C8C8)
    private static let dayRoute = rgb(0x1A73E8)
    private static let dayEdge = rgb(0x0B4C97)
    private static let contactShadow = rgb(0x141C24)

    private var groundColor: Color { day ? Self.dayGround : Self.nightGround }
    private var majorColor: Color { day ? Self.dayMajor : Self.nightMajor }
    private var minorColor: Color { day ? Self.dayMinor : Self.nightMinor }
    private var roofColor: Color { day ? Self.dayRoof : Self.nightRoof }
    private var wallColor: Color { day ? Self.dayWall : Self.nightWall }
    private var routeColor: Color { day ? Self.dayRoute : Self.nightRoute }
    private var edgeColor: Color { day ? Self.dayEdge : Self.nightEdge }

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let horizon = CGFloat(0)  // 地平线在屏外，缩略图顶部同样铺满地面
            let skyRect = CGRect(x: 0, y: 0, width: w, height: horizon)
            context.fill(Path(skyRect), with: .color(day ? Self.daySky : Self.nightSky))
            if day {
                let gradientHeight = h * 26 / 466
                let gradientRect = CGRect(x: 0, y: horizon - gradientHeight,
                                          width: w, height: gradientHeight)
                context.fill(
                    Path(gradientRect),
                    with: .linearGradient(
                        Gradient(colors: [Self.daySky, Self.dayNearHorizon]),
                        startPoint: CGPoint(x: w * 0.5, y: gradientRect.minY),
                        endPoint: CGPoint(x: w * 0.5, y: gradientRect.maxY)
                    )
                )
            }
            context.fill(
                Path(CGRect(x: 0, y: horizon, width: w, height: h - horizon)),
                with: .color(groundColor)
            )
            context.fill(
                Path(CGRect(x: 0, y: horizon, width: w, height: max(1, h / 466))),
                with: .color(day ? Self.dayHorizon : Self.nightMinor.opacity(0.30))
            )

            // 次级道路与主干道都向 45° 俯角下的屏外地平线收窄。
            var minorRoad = Path()
            minorRoad.move(to: CGPoint(x: -w * 0.04, y: h * 0.61))
            minorRoad.addLine(to: CGPoint(x: w * 0.455, y: horizon + h * 0.035))
            minorRoad.addLine(to: CGPoint(x: w * 0.50, y: horizon + h * 0.055))
            minorRoad.addLine(to: CGPoint(x: w * 0.16, y: h * 0.75))
            minorRoad.closeSubpath()
            context.fill(minorRoad, with: .color(minorColor))

            var majorRoad = Path()
            majorRoad.move(to: CGPoint(x: w * 0.10, y: h))
            majorRoad.addLine(to: CGPoint(x: w * 0.455, y: horizon + h * 0.045))
            majorRoad.addLine(to: CGPoint(x: w * 0.50, y: horizon + h * 0.045))
            majorRoad.addLine(to: CGPoint(x: w * 0.72, y: h))
            majorRoad.closeSubpath()
            context.fill(majorRoad, with: .color(majorColor))

            let depthScale = sin(45 * CGFloat.pi / 180)
            let buildings: [(x: CGFloat, y: CGFloat, width: CGFloat, depth: CGFloat, height: CGFloat)] = [
                (0.07, 0.60, 0.20, 0.15, 0.18),
                (0.69, 0.65, 0.19, 0.13, 0.15),
                (0.19, 0.45, 0.12, 0.09, 0.10)
            ]
            for building in buildings {
                let frontLeft = CGPoint(x: w * building.x, y: h * building.y)
                let frontRight = CGPoint(x: w * (building.x + building.width), y: h * building.y)
                let depthX = w * building.depth * 0.48
                let depthY = h * building.depth * depthScale
                let backLeft = CGPoint(x: frontLeft.x + depthX, y: frontLeft.y - depthY)
                let backRight = CGPoint(x: frontRight.x + depthX, y: frontRight.y - depthY)
                let rise = h * building.height

                var footprint = Path()
                footprint.move(to: frontLeft)
                footprint.addLine(to: frontRight)
                footprint.addLine(to: backRight)
                footprint.addLine(to: backLeft)
                footprint.closeSubpath()
                if day {
                    var shadowContext = context
                    shadowContext.translateBy(x: w * 6 / 76, y: h * 4 / 76)
                    shadowContext.fill(footprint, with: .color(Self.contactShadow.opacity(0.08)))
                }

                var frontWall = Path()
                frontWall.move(to: frontLeft)
                frontWall.addLine(to: frontRight)
                frontWall.addLine(to: CGPoint(x: frontRight.x, y: frontRight.y - rise))
                frontWall.addLine(to: CGPoint(x: frontLeft.x, y: frontLeft.y - rise))
                frontWall.closeSubpath()
                context.fill(frontWall, with: .color(wallColor))

                var sideWall = Path()
                sideWall.move(to: frontRight)
                sideWall.addLine(to: backRight)
                sideWall.addLine(to: CGPoint(x: backRight.x, y: backRight.y - rise))
                sideWall.addLine(to: CGPoint(x: frontRight.x, y: frontRight.y - rise))
                sideWall.closeSubpath()
                context.fill(sideWall, with: .color(wallColor))

                var roof = Path()
                roof.move(to: CGPoint(x: frontLeft.x, y: frontLeft.y - rise))
                roof.addLine(to: CGPoint(x: frontRight.x, y: frontRight.y - rise))
                roof.addLine(to: CGPoint(x: backRight.x, y: backRight.y - rise))
                roof.addLine(to: CGPoint(x: backLeft.x, y: backLeft.y - rise))
                roof.closeSubpath()
                context.fill(roof, with: .color(roofColor))
            }

            // 路线最后绘制：15:9 的描边/线身比例，不透明度为 1。
            var route = Path()
            route.move(to: CGPoint(x: w * 0.54, y: h * 1.02))
            route.addCurve(
                to: CGPoint(x: w * 0.478, y: horizon + h * 0.055),
                control1: CGPoint(x: w * 0.50, y: h * 0.67),
                control2: CGPoint(x: w * 0.43, y: h * 0.43)
            )
            context.stroke(
                route,
                with: .color(edgeColor),
                style: StrokeStyle(lineWidth: side * 0.075, lineCap: .round, lineJoin: .round)
            )
            context.stroke(
                route,
                with: .color(routeColor),
                style: StrokeStyle(lineWidth: side * 0.043, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: side, height: side)
        .clipShape(Circle())
    }

    private static func rgb(_ value: Int) -> Color {
        Color(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }
}

/// 导航方式选择：图标 + 名称，选中态填充描边，与主题选择卡同一套观感。
struct TravelModeChip: View {    let mode: NavigationTravelMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: mode.symbolName)
                    .font(.system(size: 18, weight: .semibold))
                Text(mode.title)
                    .font(.footnote.weight(isSelected ? .semibold : .regular))
            }
            .foregroundStyle(isSelected ? Moto.ink : Moto.inkSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? Moto.raised : Color.clear)
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Moto.ink, lineWidth: 1.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(MotoPressableStyle())
        .accessibilityIdentifier("travel-mode-\(mode.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - 主题设置：背景 + 调色盘

/// 单个主题的配色覆盖。颜色 0 表示跟随固件主题默认值；followTheme 打开时
/// 一次性把全部颜色清零，等效「一键恢复默认」。
struct ThemeStyleValues: Equatable {
    var followTheme = true
    var progressArc = 0
    var roadName = 0
    var route = 0
    var roadNet = 0
    var maneuver = 0
    var remainDistance = 0
    var positionMarker = 0
    var positionBorder = 0
    var positionBorderPx = 0
    var speed = 0
    var speedBorder = 0
    var speedBorderPx = 0
    var speedBorderEnabled = false

    /// 全部清零：固件按主题默认色渲染。
    var cleared: ThemeStyleValues {
        var value = self
        value.followTheme = true
        value.progressArc = 0
        value.roadName = 0
        value.route = 0
        value.roadNet = 0
        value.maneuver = 0
        value.remainDistance = 0
        value.positionMarker = 0
        value.positionBorder = 0
        value.positionBorderPx = 0
        value.speed = 0
        value.speedBorder = 0
        value.speedBorderPx = 0
        value.speedBorderEnabled = false
        return value
    }
}

enum ThemeStyleStore {
    static let themes = ThemeBackgroundStore.themes

    /// 关闭「跟随主题配色」时的初始值＝固件当前主题的实际色，避免一打开
    /// 调色盘画面就整体变色。
    static func defaultValues(for theme: Int) -> ThemeStyleValues {
        var value = ThemeStyleValues()
        value.followTheme = false
        if theme == 1 {
            value.progressArc = 0xC8_5D10
            value.roadName = 0x000000
            value.route = 0xC8_5D10
            value.roadNet = 0x46_3A63
            value.maneuver = 0xC8_5D10
            value.remainDistance = 0xC8_5D10
            value.positionMarker = 0xFFFFFF
            value.positionBorder = 0x24_1E38
            value.speed = 0x1E_93B4
            value.speedBorder = 0x24_1E38
        } else {
            value.progressArc = 0xF5_F7FA
            value.roadName = 0xF5_F7FA
            value.route = 0xF5_F7FA
            value.roadNet = 0x27_2B31
            value.maneuver = 0xFFFFFF
            value.remainDistance = 0xF5_F7FA
            value.positionMarker = 0xFFFFFF
            value.positionBorder = 0xFFFFFF
            value.speed = 0xF2_F5F8
            value.speedBorder = 0xFFFFFF
        }
        return value
    }

    private static func key(_ theme: Int) -> String { "rounddisplay.ThemeStyle\(theme)" }

    static func loadOptions() -> [Int: ThemeStyleValues] {
        var result: [Int: ThemeStyleValues] = [:]
        for theme in themes {
            result[theme] = load(theme: theme) ?? ThemeStyleValues()
        }
        return result
    }

    static func load(theme: Int) -> ThemeStyleValues? {
        guard let raw = UserDefaults.standard.dictionary(forKey: key(theme)) else {
            return nil
        }
        var value = ThemeStyleValues()
        value.followTheme = raw["follow"] as? Bool ?? true
        value.progressArc = raw["arc"] as? Int ?? 0
        value.roadName = raw["roadName"] as? Int ?? 0
        value.route = raw["route"] as? Int ?? 0
        value.roadNet = raw["roadNet"] as? Int ?? 0
        value.maneuver = raw["maneuver"] as? Int ?? 0
        value.remainDistance = raw["remain"] as? Int ?? 0
        value.positionMarker = raw["marker"] as? Int ?? 0
        value.positionBorder = raw["markerBorder"] as? Int ?? 0
        value.positionBorderPx = raw["markerBorderPx"] as? Int ?? 0
        value.speed = raw["speed"] as? Int ?? 0
        value.speedBorder = raw["speedBorder"] as? Int ?? 0
        value.speedBorderPx = raw["speedBorderPx"] as? Int ?? 0
        value.speedBorderEnabled = raw["speedBorderOn"] as? Bool ?? false
        return value
    }

    static func save(_ value: ThemeStyleValues, theme: Int) {
        UserDefaults.standard.set([
            "follow": value.followTheme,
            "arc": value.progressArc,
            "roadName": value.roadName,
            "route": value.route,
            "roadNet": value.roadNet,
            "maneuver": value.maneuver,
            "remain": value.remainDistance,
            "marker": value.positionMarker,
            "markerBorder": value.positionBorder,
            "markerBorderPx": value.positionBorderPx,
            "speed": value.speed,
            "speedBorder": value.speedBorder,
            "speedBorderPx": value.speedBorderPx,
            "speedBorderOn": value.speedBorderEnabled,
        ], forKey: key(theme))
    }
}

// MARK: - 圆屏主题背景

/// 每个圆屏主题独立选择：默认 / 纯色 / 照片（二选一）。
enum ThemeBackgroundMode: Int, CaseIterable, Identifiable, Hashable {
    case system = 0
    case color = 1
    case photo = 2

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .system: return "默认"
        case .color: return "纯色"
        case .photo: return "照片"
        }
    }
}

struct ThemeBackgroundOption: Equatable {
    var mode: ThemeBackgroundMode = .system
    var colorHex: Int = 0x101418
}

/// 主题背景配置的本地存储。照片保存为 466×466 小端 RGB565，与固件协议一致。
enum ThemeBackgroundStore {
    static let side = 466
    static let photoBytes = side * side * 2
    /// 固件主题索引：0 墨黑，1 经典浅白（2 为已下线的 GTA）。
    static let themes = [0, 1]

    static func title(for theme: Int) -> String {
        theme == 1 ? "经典白" : "经典夜"
    }

    static func defaultColor(for theme: Int) -> Int {
        theme == 1 ? 0xF6F5F1 : 0x050607
    }

    private static var root: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first else {
            return nil
        }
        let url = base.appendingPathComponent("ThemeBackgrounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func rgbURL(_ theme: Int) -> URL? {
        root?.appendingPathComponent("theme\(theme).rgb565")
    }

    private static func previewURL(_ theme: Int) -> URL? {
        root?.appendingPathComponent("theme\(theme)-preview.jpg")
    }

    private static func key(_ theme: Int) -> String { "rounddisplay.ThemeBackground\(theme)" }

    static func loadOptions() -> [Int: ThemeBackgroundOption] {
        var result: [Int: ThemeBackgroundOption] = [:]
        for theme in themes {
            let raw = UserDefaults.standard.dictionary(forKey: key(theme))
            let mode = ThemeBackgroundMode(rawValue: raw?["mode"] as? Int ?? 0) ?? .system
            let color = raw?["color"] as? Int ?? defaultColor(for: theme)
            result[theme] = ThemeBackgroundOption(mode: mode, colorHex: color)
        }
        return result
    }

    static func loadPreviews() -> [Int: UIImage] {
        var result: [Int: UIImage] = [:]
        for theme in themes {
            if let preview = preview(theme) { result[theme] = preview }
        }
        return result
    }

    static func saveOption(_ option: ThemeBackgroundOption, theme: Int) {
        UserDefaults.standard.set(
            ["mode": option.mode.rawValue, "color": option.colorHex],
            forKey: key(theme)
        )
    }

    static func photo(_ theme: Int) -> Data? {
        guard let url = rgbURL(theme) else { return nil }
        return try? Data(contentsOf: url)
    }

    static func preview(_ theme: Int) -> UIImage? {
        guard let url = previewURL(theme) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    static func savePhoto(_ data: Data, preview: UIImage, theme: Int) {
        guard data.count == photoBytes else { return }
        if let url = rgbURL(theme) {
            try? data.write(to: url, options: .atomic)
        }
        if let jpeg = preview.jpegData(compressionQuality: 0.9),
           let url = previewURL(theme) {
            try? jpeg.write(to: url, options: .atomic)
        }
    }

    static func clearPhoto(theme: Int) {
        if let url = rgbURL(theme) { try? FileManager.default.removeItem(at: url) }
        if let url = previewURL(theme) { try? FileManager.default.removeItem(at: url) }
    }

    /// 等比填满并居中裁成 466×466，再转小端 RGB565。
    static func rgb565(from image: UIImage) -> Data? {
        guard let cgImage = image.cgImage else { return nil }
        let dimension = side
        var rgba = [UInt8](repeating: 0, count: dimension * dimension * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              rgba.withUnsafeMutableBytes({
                  guard let base = $0.baseAddress else { return false }
                  let context = CGContext(data: base,
                                          width: dimension,
                                          height: dimension,
                                          bitsPerComponent: 8,
                                          bytesPerRow: dimension * 4,
                                          space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                  guard let context else { return false }
                  context.interpolationQuality = .medium
                  let scale = max(CGFloat(dimension) / CGFloat(cgImage.width),
                                  CGFloat(dimension) / CGFloat(cgImage.height))
                  let width = CGFloat(cgImage.width) * scale
                  let height = CGFloat(cgImage.height) * scale
                  context.draw(cgImage, in: CGRect(x: (CGFloat(dimension) - width) / 2,
                                                   y: (CGFloat(dimension) - height) / 2,
                                                   width: width, height: height))
                  return true
              }) else { return nil }
        var data = Data(count: dimension * dimension * 2)
        data.withUnsafeMutableBytes { output in
            guard let destination = output.bindMemory(to: UInt16.self).baseAddress else { return }
            for index in 0 ..< (dimension * dimension) {
                let r = UInt16(rgba[index * 4]) >> 3
                let g = UInt16(rgba[index * 4 + 1]) >> 2
                let b = UInt16(rgba[index * 4 + 2]) >> 3
                destination[index] = (r << 11) | (g << 5) | b
            }
        }
        return data
    }
}

/// 主题设置：每个主题单独设置背景（默认 / 纯色 / 照片）与调色盘参数，
/// 并支持一键恢复默认。保存后立即经蓝牙下发到固件（固件落 NVS，重启仍在）。
struct ThemeSettingsView: View {
    @ObservedObject var model: AppModel
    @State private var isPhotoPickerPresented = false
    @State private var pendingTheme = 0
    @State private var photoItem: PhotosPickerItem?

    var body: some View {
        List {
            Section {
                ForEach(ThemeBackgroundStore.themes, id: \.self) { theme in
                    themeContent(theme)
                }
            } header: {
                Text("按主题设置")
            } footer: {
                Text("背景三选一：默认、纯色调色盘或一张照片（等比裁成 466 × 466）。配色影响该主题的导航页：进度弧、路名、路径、路网、转向箭头、剩余米数、当前位置标记和当前车速。")
            }

            Section {
                Button {
                    model.syncThemeBackgrounds(force: true)
                    model.syncThemeStyles(force: true)
                } label: {
                    HStack {
                        Text("同步到圆屏")
                        Spacer()
                        if model.isSyncingThemeBackground || model.isSyncingThemeStyle {
                            ProgressView()
                        }
                    }
                }
                .disabled(!model.deviceReady || !model.device.supportsThemeBackground ||
                          model.isSyncingThemeBackground)
                if let error = model.themeBackgroundSyncError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Moto.critical)
                }
            } footer: {
                if !model.deviceReady {
                    Text("连接圆屏后会自动同步，也可以在这里手动重推。")
                } else if !model.device.supportsThemeBackground {
                    Text("当前固件不支持自定义主题，请先更新固件。")
                } else {
                    Text("每个主题的照片约 434 KB，上传时会与导航数据分时传输；配色参数很小，保存即生效。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("主题设置")
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(isPresented: $isPhotoPickerPresented,
                      selection: $photoItem,
                      matching: .images)
        .onChange(of: photoItem) { item in
            guard let item else { return }
            let theme = pendingTheme
            photoItem = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data) else { return }
                model.setThemeBackgroundPhoto(theme: theme, image: image)
            }
        }
    }

    @ViewBuilder
    private func themeContent(_ theme: Int) -> some View {
        let option = model.themeBackgroundOptions[theme]
            ?? ThemeBackgroundOption(mode: .system,
                                     colorHex: ThemeBackgroundStore.defaultColor(for: theme))
        let style = model.themeStyleOptions[theme] ?? ThemeStyleValues()
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(ThemeBackgroundStore.title(for: theme))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Moto.ink)
                Spacer()
                Button("恢复默认") {
                    model.resetThemeStyle(theme: theme)
                }
                .font(.footnote)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("theme-style-reset-\(theme)")
            }
            Picker("背景", selection: modeBinding(theme)) {
                ForEach(ThemeBackgroundMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            if option.mode == .color {
                ColorPicker("背景颜色", selection: Binding(
                    get: { Color(hexRGB: option.colorHex) },
                    set: { model.setThemeBackgroundColor(theme: theme, hex: $0.rgbHex ?? 0x101418) }
                ), supportsOpacity: false)
            } else if option.mode == .photo {
                HStack(spacing: 12) {
                    if let preview = model.themeBackgroundPreviews[theme] {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(Moto.inkSecondary)
                            .frame(width: 64, height: 64)
                    }
                    Button("选择照片") {
                        pendingTheme = theme
                        isPhotoPickerPresented = true
                    }
                    .buttonStyle(.bordered)
                }
            }

            Divider()
            Toggle("跟随主题配色", isOn: followBinding(theme))
                .font(.subheadline.weight(.semibold))
            if !style.followTheme {
                paletteRows(theme, style)
                markerRows(theme, style)
                speedRows(theme, style)
            }
        }
        .padding(.vertical, 4)
    }

    /// 基础配色：进度弧 / 路名 / 路径 / 路网 / 转向箭头 / 剩余米数。
    private func paletteRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            colorRow("进度弧颜色", theme: theme, hex: style.progressArc) { hex in
                model.updateThemeStyle(theme: theme) { $0.progressArc = hex }
            }
            colorRow("路名颜色", theme: theme, hex: style.roadName) { hex in
                model.updateThemeStyle(theme: theme) { $0.roadName = hex }
            }
            colorRow("路径颜色", theme: theme, hex: style.route) { hex in
                model.updateThemeStyle(theme: theme) { $0.route = hex }
            }
            colorRow("路网颜色", theme: theme, hex: style.roadNet) { hex in
                model.updateThemeStyle(theme: theme) { $0.roadNet = hex }
            }
            colorRow("转向箭头颜色", theme: theme, hex: style.maneuver) { hex in
                model.updateThemeStyle(theme: theme) { $0.maneuver = hex }
            }
            colorRow("剩余米数颜色", theme: theme, hex: style.remainDistance) { hex in
                model.updateThemeStyle(theme: theme) { $0.remainDistance = hex }
            }
        }
    }

    /// 当前位置标记：箭头颜色、边框颜色与边框粗细。
    private func markerRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            colorRow("当前位置箭头颜色", theme: theme, hex: style.positionMarker) { hex in
                model.updateThemeStyle(theme: theme) { $0.positionMarker = hex }
            }
            colorRow("当前位置边框颜色", theme: theme, hex: style.positionBorder) { hex in
                model.updateThemeStyle(theme: theme) { $0.positionBorder = hex }
            }
            Stepper(value: Binding(
                get: { model.themeStyleOptions[theme]?.positionBorderPx ?? 0 },
                set: { value in
                    model.updateThemeStyle(theme: theme) { $0.positionBorderPx = value }
                }
            ), in: 0 ... 8) {
                Text("当前位置边框 \(style.positionBorderPx) px")
                    .font(.subheadline)
            }
        }
    }

    /// 当前车速：文字颜色、边框开关、边框粗细与颜色。
    private func speedRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            colorRow("当前车速颜色", theme: theme, hex: style.speed) { hex in
                model.updateThemeStyle(theme: theme) { $0.speed = hex }
            }
            Toggle("车速显示边框", isOn: Binding(
                get: { model.themeStyleOptions[theme]?.speedBorderEnabled ?? false },
                set: { value in
                    model.updateThemeStyle(theme: theme) { $0.speedBorderEnabled = value }
                }
            ))
            .font(.subheadline)
            if style.speedBorderEnabled {
                colorRow("车速边框颜色", theme: theme, hex: style.speedBorder) { hex in
                    model.updateThemeStyle(theme: theme) { $0.speedBorder = hex }
                }
                Stepper(value: Binding(
                    get: { model.themeStyleOptions[theme]?.speedBorderPx ?? 1 },
                    set: { value in
                        model.updateThemeStyle(theme: theme) { $0.speedBorderPx = value }
                    }
                ), in: 1 ... 8) {
                    Text("车速边框 \(style.speedBorderPx) px")
                        .font(.subheadline)
                }
            }
        }
    }

    private func colorRow(_ title: String, theme: Int, hex: Int,
                          set: @escaping (Int) -> Void) -> some View {
        ColorPicker(title, selection: Binding(
            get: { Color(hexRGB: hex == 0 ? ThemeStyleStore.defaultValues(for: theme).route : hex) },
            set: { set($0.rgbHex ?? 0) }
        ), supportsOpacity: false)
        .font(.subheadline)
    }

    private func followBinding(_ theme: Int) -> Binding<Bool> {
        Binding(
            get: { model.themeStyleOptions[theme]?.followTheme ?? true },
            set: { on in model.setThemeStyleFollowTheme(theme: theme, on) }
        )
    }

    private func modeBinding(_ theme: Int) -> Binding<ThemeBackgroundMode> {
        Binding(
            get: { model.themeBackgroundOptions[theme]?.mode ?? .system },
            set: { model.setThemeBackgroundMode(theme: theme, mode: $0) }
        )
    }
}

