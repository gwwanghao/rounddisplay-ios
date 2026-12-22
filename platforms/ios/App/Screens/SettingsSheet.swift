import PhotosUI
import SwiftUI
import UIKit

/// The former settings sheet, now embedded on the home screen as cards.
/// Reboot lives in the home top bar;「我的圆屏」is reached from the status pill.
struct HomeSettingsCards: View {
    @ObservedObject var model: AppModel
    let present: (MotoSheet) -> Void

    /// 主题卡片 + 右上角「设置」入口：点卡片切换主题，点齿轮进入该主题的
    /// 背景与逐项配色设置页。
    private func themeCard<Preview: View>(title: String, theme: Int,
                                          isSelected: Bool,
                                          @ViewBuilder preview: () -> Preview)
        -> some View {
        ThemeOptionCard(title: title, isSelected: isSelected) { preview() }
            .onTapGesture { model.setDisplayTheme(theme) }
            .overlay(alignment: .topTrailing) {
                NavigationLink {
                    ThemeSettingsView(model: model, focusTheme: theme)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "gearshape.fill")
                        Text("设置")
                    }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.regularMaterial))
                    .foregroundStyle(Moto.ink)
                }
                .buttonStyle(.plain)
                .padding(6)
            }
    }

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
                    TimeSettingsView(model: model)
                } label: {
                    entryRow("车速页时间", systemImage: "clock",
                             value: model.timeSettings.format == 1 ? "12 小时制" : "24 小时制")
                }
                .accessibilityIdentifier("time-settings")
                NavigationLink {
                    BootLogoView(model: model)
                } label: {
                    entryRow("开机画面", systemImage: "power")
                }
                .accessibilityIdentifier("boot-logo-settings")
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
                    // 三档导航主题，线值与固件 moto_nav_style_t 一致：
                    // 0 = 墨黑、20 = MotoNav、24 = monav。主题设置入口挂在
                    // 主题卡片右上角，点击进入该主题的背景与逐项配色设置。
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8),
                                  GridItem(.flexible(), spacing: 8)],
                        spacing: 8
                    ) {
                        themeCard(title: "墨黑", theme: 0,
                                  isSelected: model.displayTheme == 0) {
                            ClassicFacePreview(theme: .ink, side: 54)
                        }
                        .accessibilityIdentifier("home-theme-ink")
                        themeCard(title: "MotoNav", theme: 20,
                                  isSelected: model.displayTheme == 20) {
                            MotoNavFacePreview(side: 54)
                        }
                        .accessibilityIdentifier("home-theme-motonav")
                        themeCard(title: "monav", theme: 24,
                                  isSelected: model.displayTheme == 24) {
                            MonavFacePreview(side: 54)
                        }
                        .accessibilityIdentifier("home-theme-monav")
                    }
                    Text("三张卡片对应固件三种导航主题：墨黑（0）、MotoNav（20）、monav（24），导航数据与固件共用同一套，差别只在配色与版式。点卡片右上角「设置」可自定义该主题的背景与配色。")
                        .font(.footnote)
                        .foregroundStyle(Moto.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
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
        return "\(model.displayThemeName) · \(visible.count + 1) 页"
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

// MARK: - MotoNav / monav 主题缩略预览

/// MotoNav（固件 nav_style 20）缩略预览：黑底 + 品红路线 + 深色转向箭头卡 +
/// 大号距离数字。视觉取值只取原版：
/// - 品红 #F649C5（C_PINK 系）与橙 #FF7A1A（C_ORANGE）取自
///   01-MotoNav-1.75C/firmware/MotoNav.ino:2061 / MotoNav.ino:298；
/// - 版式（下方直行 → 路口右转、右侧箭头卡 + 距离、深灰路网）取自
///   01-MotoNav-1.75C/assets/mockups/nav-sim.png 与 assets/map-styles/theme_0.png。
struct MotoNavFacePreview: View {
    var side: CGFloat = 54

    var body: some View {
        ZStack {
            Circle().fill(Color(hexRGB: 0x07080A))
            Canvas { context, size in
                let s = min(size.width, size.height)
                func stroke(_ points: [(CGFloat, CGFloat)], width: CGFloat, hex: Int) {
                    var path = Path()
                    path.addLines(points.map { CGPoint(x: $0.0 * s, y: $0.1 * s) })
                    context.stroke(path, with: .color(Color(hexRGB: hex)),
                                   style: StrokeStyle(lineWidth: width * s,
                                                      lineCap: .round, lineJoin: .round))
                }
                // 底图：深灰路网，只做地图样式的暗示。
                stroke([(0.02, 0.32), (0.98, 0.22)], width: 0.05, hex: 0x171B20)
                stroke([(0.14, -0.05), (0.22, 1.05)], width: 0.045, hex: 0x171B20)
                stroke([(0.86, -0.05), (0.78, 1.05)], width: 0.04, hex: 0x141821)
                stroke([(-0.05, 0.74), (1.05, 0.66)], width: 0.04, hex: 0x141821)
                // 品红路线：下方直行，路口右转驶向箭头卡。
                stroke([(0.50, 1.05), (0.50, 0.56), (0.55, 0.44), (0.66, 0.37)],
                       width: 0.075, hex: 0xF649C5)
                // 转向箭头卡：深色底 + 橙色描边（原版临近转向时箭头转橙）。
                let chip = CGRect(x: 0.58 * s, y: 0.40 * s,
                                  width: 0.34 * s, height: 0.29 * s)
                let chipPath = Path(roundedRect: chip, cornerRadius: 0.08 * s)
                context.fill(chipPath, with: .color(Color(hexRGB: 0x0D1014)))
                context.stroke(chipPath, with: .color(Color(hexRGB: 0xFF7A1A)),
                               style: StrokeStyle(lineWidth: max(0.8, 0.022 * s)))
            }
            Image(systemName: "arrow.turn.up.right")
                .font(.system(size: side * 0.20, weight: .bold))
                .foregroundStyle(.white)
                .position(x: side * 0.75, y: side * 0.545)
            HStack(alignment: .firstTextBaseline, spacing: side * 0.015) {
                Text("240")
                    .font(.system(size: side * 0.22, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                Text("m")
                    .font(.system(size: side * 0.10, weight: .semibold))
            }
            .foregroundStyle(.white)
            .position(x: side * 0.26, y: side * 0.75)
        }
        .frame(width: side, height: side)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Moto.hairline, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// monav（固件 nav_style 24）缩略预览：黑底 + 270° 速度环（绿 #33D173）+
/// 中心大号速度数字 + 底部转向药丸卡（面 #151517 / 边 #242428 /
/// 蓝色圆盘 #0A84FF 箭头）。取值出处：02-monav-display/screens/12-turn.png
/// （速度环、速度数字、药丸卡）与 27-map-camera.png（同一套环与卡片）。
struct MonavFacePreview: View {
    var side: CGFloat = 54

    var body: some View {
        ZStack {
            Circle().fill(.black)
            Canvas { context, size in
                let s = min(size.width, size.height)
                let center = CGPoint(x: s * 0.5, y: s * 0.46)
                let radius = s * 0.41
                func arc(from start: CGFloat, sweep: CGFloat) -> Path {
                    var path = Path()
                    let steps = 120
                    for index in 0...steps {
                        let degrees = start + sweep * CGFloat(index) / CGFloat(steps)
                        let radians = degrees * .pi / 180
                        let point = CGPoint(x: center.x + radius * cos(radians),
                                            y: center.y + radius * sin(radians))
                        if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    return path
                }
                // 270° 速度环：低亮底轨 + 绿色已走段。
                context.stroke(arc(from: 135, sweep: 270),
                               with: .color(Color(hexRGB: 0x242428)),
                               style: StrokeStyle(lineWidth: s * 0.055, lineCap: .round))
                context.stroke(arc(from: 135, sweep: 122),
                               with: .color(Color(hexRGB: 0x33D173)),
                               style: StrokeStyle(lineWidth: s * 0.055, lineCap: .round))
                // 底部转向药丸卡：面 #151517 / 边 #242428。
                let card = CGRect(x: s * 0.15, y: s * 0.66,
                                  width: s * 0.70, height: s * 0.185)
                let pill = Path(roundedRect: card, cornerRadius: card.height / 2)
                context.fill(pill, with: .color(Color(hexRGB: 0x151517)))
                context.stroke(pill, with: .color(Color(hexRGB: 0x242428)),
                               style: StrokeStyle(lineWidth: max(0.8, s * 0.010)))
                // 蓝色圆盘（#0A84FF）：转向箭头底片。
                let discSide = card.height * 0.68
                let disc = CGRect(x: card.minX + card.height * 0.16,
                                  y: card.midY - discSide / 2,
                                  width: discSide, height: discSide)
                context.fill(Path(ellipseIn: disc), with: .color(Color(hexRGB: 0x0A84FF)))
            }
            HStack(alignment: .firstTextBaseline, spacing: side * 0.015) {
                Text("46")
                    .font(.system(size: side * 0.30, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                Text("km/h")
                    .font(.system(size: side * 0.075, weight: .semibold))
                    .foregroundStyle(Color(hexRGB: 0x8A9099))
            }
            .foregroundStyle(.white)
            .position(x: side * 0.48, y: side * 0.45)
            // 药丸卡内蓝色圆盘中心：0.15 + 0.185 × 0.16 + 0.185 × 0.68 / 2 ≈ 0.243。
            Image(systemName: "arrow.turn.down.left")
                .font(.system(size: side * 0.085, weight: .bold))
                .foregroundStyle(.white)
                .position(x: side * 0.243, y: side * 0.752)
            HStack(alignment: .firstTextBaseline, spacing: side * 0.012) {
                Text("300")
                    .font(.system(size: side * 0.105, weight: .bold))
                    .monospacedDigit()
                Text("m")
                    .font(.system(size: side * 0.06, weight: .semibold))
                    .foregroundStyle(Color(hexRGB: 0x9A9AA0))
            }
            .foregroundStyle(.white)
            .position(x: side * 0.53, y: side * 0.752)
        }
        .frame(width: side, height: side)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Moto.hairline, lineWidth: 1))
        .accessibilityHidden(true)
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
    // v2 扩展：0 = 跟随固件默认。粗细按像素，缩放按百分比。
    var progressArcPx = 0
    var progressBorderPx = 0
    var progressBorder = 0
    var maneuverSize = 0
    var remainSize = 0
    // v3 扩展：车速页时间显示。0 = 跟随固件默认。
    var timeFormat = 0  // 0 = 24 小时制；1 = 12 小时制
    var timeSize = 0    // 字号缩放百分比 50..200
    var timeColor = 0   // 0xRRGGBB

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
        value.progressArcPx = 0
        value.progressBorderPx = 0
        value.progressBorder = 0
        value.maneuverSize = 0
        value.remainSize = 0
        value.timeFormat = 0
        value.timeSize = 0
        value.timeColor = 0
        return value
    }
}

/// 车速页时间设置（12-20 起为系统级，不属于任何单个主题）。
struct TimeSettings: Equatable {
    var format = 0   // 0 = 24 小时制；1 = 12 小时制
    var size = 0     // 字号缩放百分比 50..200（0 = 默认 100）
    var color = 0    // 0xRRGGBB（0 = 跟随默认亮灰）
}

enum TimeSettingsStore {
    private static let key = "rounddisplay.TimeSettings"

    static func load() -> TimeSettings {
        guard let raw = UserDefaults.standard.dictionary(forKey: key) else {
            return TimeSettings()
        }
        var value = TimeSettings()
        value.format = raw["format"] as? Int ?? 0
        value.size = raw["size"] as? Int ?? 0
        value.color = raw["color"] as? Int ?? 0
        return value
    }

    static func save(_ value: TimeSettings) {
        UserDefaults.standard.set([
            "format": value.format,
            "size": value.size,
            "color": value.color,
        ], forKey: key)
    }
}

enum ThemeStyleStore {
    static let themes = ThemeBackgroundStore.themes

    /// 关闭「跟随主题配色」时的初始值＝固件当前主题的实际色，避免一打开
    /// 调色盘画面就整体变色。
    static func defaultValues(for theme: Int) -> ThemeStyleValues {
        var value = ThemeStyleValues()
        value.followTheme = false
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
        value.progressArcPx = raw["arcPx"] as? Int ?? 0
        value.progressBorderPx = raw["arcBorderPx"] as? Int ?? 0
        value.progressBorder = raw["arcBorder"] as? Int ?? 0
        value.maneuverSize = raw["maneuverSize"] as? Int ?? 0
        value.remainSize = raw["remainSize"] as? Int ?? 0
        value.timeFormat = raw["timeFormat"] as? Int ?? 0
        value.timeSize = raw["timeSize"] as? Int ?? 0
        value.timeColor = raw["timeColor"] as? Int ?? 0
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
            "arcPx": value.progressArcPx,
            "arcBorderPx": value.progressBorderPx,
            "arcBorder": value.progressBorder,
            "maneuverSize": value.maneuverSize,
            "remainSize": value.remainSize,
            "timeFormat": value.timeFormat,
            "timeSize": value.timeSize,
            "timeColor": value.timeColor,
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
    /// 当前可选主题：只剩墨黑一个调色盘槽位（MotoNav 20 / monav 24 的背景槽位
    /// 固件未启用，3D 夜槽位已随主题删除）。
    static let themes = [0]

    static func title(for theme: Int) -> String {
        switch theme {
        case 20: return "MotoNav"
        case 24: return "monav"
        default: return "墨黑"
        }
    }

    static func defaultColor(for theme: Int) -> Int {
        0x050607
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
/// focusTheme 非 nil 时为单主题模式（主题卡片右上角的「设置」入口）。
struct ThemeSettingsView: View {
    @ObservedObject var model: AppModel
    var focusTheme: Int? = nil
    @State private var isPhotoPickerPresented = false
    @State private var pendingTheme = 0
    @State private var photoItem: PhotosPickerItem?

    private var settingsThemes: [Int] {
        if let focusTheme { return [focusTheme] }
        return ThemeBackgroundStore.themes
    }

    var body: some View {
        List {
            Section {
                ForEach(settingsThemes, id: \.self) { theme in
                    themeContent(theme)
                }
            } header: {
                Text("按主题设置")
            } footer: {
                Text("背景三选一：默认、纯色调色盘或一张照片（等比裁成 466 × 466）。每项都可单独设置：进度弧（颜色/粗细/边框）、路名、路径、路网、转向箭头（颜色/大小）、剩余米数（颜色/大小）、当前位置标记与当前车速。设为默认即跟随固件主题。")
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
            paletteRows(theme, style)
            markerRows(theme, style)
            arcRows(theme, style)
            maneuverRows(theme, style)
            speedRows(theme, style)
        }
        .padding(.vertical, 4)
    }

    /// 进度弧：颜色、弧身粗细、描边线宽与描边颜色（0 = 跟随固件默认）。
    private func arcRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            colorRow("进度弧颜色", theme: theme, hex: style.progressArc) { hex in
                model.updateThemeStyle(theme: theme) { $0.progressArc = hex }
            }
            pxRow("进度弧粗细", theme: theme,
                  value: style.progressArcPx, defaultText: "默认",
                  range: 0 ... 20) { value in
                model.updateThemeStyle(theme: theme) { $0.progressArcPx = value }
            }
            pxRow("进度弧边框粗细", theme: theme,
                  value: style.progressBorderPx, defaultText: "默认",
                  range: 0 ... 10) { value in
                model.updateThemeStyle(theme: theme) { $0.progressBorderPx = value }
            }
            colorRow("进度弧边框颜色", theme: theme, hex: style.progressBorder) { hex in
                model.updateThemeStyle(theme: theme) { $0.progressBorder = hex }
            }
        }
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
            pxRow("当前位置边框粗细", theme: theme,
                  value: style.positionBorderPx, defaultText: "默认",
                  range: 0 ... 8) { value in
                model.updateThemeStyle(theme: theme) { $0.positionBorderPx = value }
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
                pxRow("车速边框粗细", theme: theme,
                      value: style.speedBorderPx, defaultText: "默认",
                      range: 1 ... 8) { value in
                    model.updateThemeStyle(theme: theme) { $0.speedBorderPx = value }
                }
            }
        }
    }

    /// 12-20 时间设置移出主题设置，成为系统级配置（见 TimeSettingsView）。
    private func maneuverRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            sizeRow("转向箭头大小", theme: theme,
                    value: style.maneuverSize) { value in
                model.updateThemeStyle(theme: theme) { $0.maneuverSize = value }
            }
            sizeRow("剩余米数大小", theme: theme,
                    value: style.remainSize) { value in
                model.updateThemeStyle(theme: theme) { $0.remainSize = value }
            }
        }
    }

    /// 像素类设置行：0 显示为「默认」，其余显示像素值。
    private func pxRow(_ title: String, theme: Int, value: Int,
                       defaultText: String, range: ClosedRange<Int>,
                       set: @escaping (Int) -> Void) -> some View {
        Stepper(value: Binding(
            get: { value },
            set: { set($0) }
        ), in: range) {
            Text("\(title) \(value == 0 ? defaultText : "\(value) px")")
                .font(.subheadline)
        }
    }

    /// 百分比缩放行：0 显示为「默认」，其余显示百分数。
    private func sizeRow(_ title: String, theme: Int, value: Int,
                         set: @escaping (Int) -> Void) -> some View {
        Stepper(value: Binding(
            get: { value == 0 ? 100 : value },
            set: { newValue in set(newValue == 100 ? 0 : newValue) }
        ), in: 50 ... 200, step: 10) {
            Text("\(title) \(value == 0 ? "默认" : "\(value)%")")
                .font(.subheadline)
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

    private func modeBinding(_ theme: Int) -> Binding<ThemeBackgroundMode> {
        Binding(
            get: { model.themeBackgroundOptions[theme]?.mode ?? .system },
            set: { model.setThemeBackgroundMode(theme: theme, mode: $0) }
        )
    }
}

