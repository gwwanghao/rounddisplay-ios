import PhotosUI
import SwiftUI
import UIKit

/// 首页设置区。整合后这里只留 5 行：4 个一级菜单 + 演示导航按钮。
/// 原来摊在外面的 12 个入口按分类下沉到各自的二级页，行样式、分组内
/// 文案与 accessibilityIdentifier 一律沿用改造前的值。
struct HomeSettingsCards: View {
    @ObservedObject var model: AppModel
    let present: (MotoSheet) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                SquareDisplaySettingsView(model: model)
            } label: {
                settingsEntryRow("方屏显示", systemImage: "circle.circle", value: squareSummary)
            }
            .accessibilityIdentifier("square-display-settings")
            NavigationLink {
                NavigationSettingsView(model: model)
            } label: {
                settingsEntryRow("导航", systemImage: "arrow.turn.up.right", value: navigationSummary)
            }
            .accessibilityIdentifier("navigation-settings")
            NavigationLink {
                VehicleLinkageSettingsView(model: model)
            } label: {
                settingsEntryRow("车辆与联动", systemImage: "car.side", value: vehicleSummary)
            }
            .accessibilityIdentifier("vehicle-linkage-settings")
            NavigationLink {
                SystemServicesSettingsView(model: model)
            } label: {
                settingsEntryRow("系统服务", systemImage: "gearshape")
            }
            .accessibilityIdentifier("system-services-settings")
            settingsEntryButton("演示导航", systemImage: "play.circle") {
                model.startDemoNavigation()
            }
            .disabled(model.isNavigationActive)
            .accessibilityIdentifier("demo-navigation-button")
        }
    }

    /// 一级菜单行尾摘要：把「点进去才知道现状」改成一眼可见。
    private var squareSummary: String {
        let visible = model.displayPages.order.filter { !model.displayPages.hidden.contains($0) }
        return "\(model.displayThemeName) · \(visible.count + 1) 页"
    }

    private var navigationSummary: String {
        let timeFormat = model.timeSettings.format == 1 ? "12 小时制" : "24 小时制"
        return "\(model.speedShowThreshold) km/h · \(timeFormat)"
    }

    private var vehicleSummary: String {
        settingsVehicleSummary(model)
    }
}

// MARK: - 一级菜单的二级页

/// 方屏本身：页面、开机画面、亮度、主题与自定义图标。
struct SquareDisplaySettingsView: View {
    @ObservedObject var model: AppModel

    /// 主题文本卡 + 右侧「设置」入口：点卡片切换主题，点设置进入该主题的
    /// 背景与逐项配色设置页。
    private func themeCard(title: String, theme: Int, isSelected: Bool) -> some View {
        ThemeOptionCard(title: title, isSelected: isSelected)
            .onTapGesture { model.setDisplayTheme(theme) }
            .overlay(alignment: .trailing) {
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
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                NavigationLink {
                    HomePagesSettingsView(model: model)
                } label: {
                    settingsEntryRow("首页设置", systemImage: "square.stack", value: pagesSummary)
                }
                .accessibilityIdentifier("display-page-settings")
                NavigationLink {
                    BootLogoView(model: model)
                } label: {
                    settingsEntryRow("开机画面", systemImage: "power")
                }
                .accessibilityIdentifier("boot-logo-settings")
                NavigationLink {
                    BrightnessSettingsView(model: model)
                } label: {
                    settingsEntryRow("亮度调节", systemImage: "sun.max", value: "\(model.displayBrightness)%")
                }
                .accessibilityIdentifier("display-brightness-settings")
                VStack(alignment: .leading, spacing: 10) {
                    Text("方屏主题")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Moto.inkSecondary)
                        .padding(.horizontal, 6)
                    // 两档导航主题，线值与固件 moto_nav_style_t 一致：
                    // 0 = 墨黑、20 = MotoNav。主题设置入口挂在
                    // 主题文本卡右侧，点击进入该主题的背景与逐项配色设置。
                    // 12-25（需求 3）：改成一卡一行。两列时卡片只有半个屏宽，右侧
                    // 「设置」胶囊会把主题名挤成截断的样子，一行一个才看得清。
                    VStack(spacing: 8) {
                        themeCard(title: "墨黑", theme: 0,
                                  isSelected: model.displayTheme == 0)
                        .accessibilityIdentifier("home-theme-ink")
                        themeCard(title: "墨彩", theme: 20,
                                  isSelected: model.displayTheme == 20)
                        .accessibilityIdentifier("home-theme-motonav")
                    }
                }
                .padding(16)
                .motoCard()
                NavigationLink {
                    CustomIconSettingsView(model: model)
                } label: {
                    settingsEntryRow("自定义系统图标", systemImage: "square.grid.2x2",
                                     value: "\(uploadedIconCount)/5")
                }
                .accessibilityIdentifier("custom-icon-settings")
            }
            .padding(.horizontal, Moto.gutter)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .motoCanvas()
        .navigationTitle("方屏显示")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var pagesSummary: String {
        let visible = model.displayPages.order.filter { !model.displayPages.hidden.contains($0) }
        return "\(model.displayThemeName) · \(visible.count + 1) 页"
    }

    /// 选中那一组已放好的入口图标数，显示在「自定义系统图标」行尾。
    private var uploadedIconCount: Int {
        (0 ..< CustomAssetStore.iconSlotCount)
            .filter { CustomAssetStore.hasIcon(group: CustomAssetStore.selectedGroup,
                                               slot: $0) }
            .count
    }
}

/// 算路与方屏导航显示：导航方式、车速、车速页时间与地图。
struct NavigationSettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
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
                    Text("导航中修改在下一次算路时生效。")
                        .font(.footnote)
                        .foregroundStyle(Moto.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }
                .padding(16)
                .motoCard()
                MotoSectionHeader("导航显示")
                NavigationLink {
                    SpeedSettingsView(model: model)
                } label: {
                    settingsEntryRow("车速设置", systemImage: "speedometer",
                                     value: "\(model.speedShowThreshold) km/h")
                }
                .accessibilityIdentifier("speed-settings")
                NavigationLink {
                    TimeSettingsView(model: model)
                } label: {
                    settingsEntryRow("车速页时间", systemImage: "clock",
                                     value: model.timeSettings.format == 1 ? "12 小时制" : "24 小时制")
                }
                .accessibilityIdentifier("time-settings")
                NavigationLink {
                    MapDisplaySettingsView(model: model)
                } label: {
                    settingsEntryRow("导航地图", systemImage: "map", value: mapDisplaySummary)
                }
                .accessibilityIdentifier("map-display-settings")
            }
            .padding(.horizontal, Moto.gutter)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .motoCanvas()
        .navigationTitle("导航")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var mapDisplaySummary: String {
        let style = model.themeStyleOptions[model.displayTheme] ?? ThemeStyleValues()
        let building = style.buildingsMode == 2 ? "无建筑" : "含建筑"
        return style.mapMinimal ? "\(building) · 极简地图" : building
    }
}

/// 车与手机、方屏之间的关系：车型与 OBD、歌词、联动。
struct VehicleLinkageSettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                NavigationLink {
                    VehicleInfoView(model: model)
                } label: {
                    settingsEntryRow("车辆信息", systemImage: "car.side", value: vehicleSummary)
                }
                .accessibilityIdentifier("vehicle-info-button")
                NavigationLink {
                    MusicSettingsView(model: model)
                } label: {
                    settingsEntryRow("音乐设置", systemImage: "music.note",
                                     value: model.lyricStyle.summaryText)
                }
                .accessibilityIdentifier("music-settings")
                NavigationLink {
                    LinkageSettingsView(model: model)
                } label: {
                    settingsEntryRow("联动设置", systemImage: "link")
                }
                .accessibilityIdentifier("linkage-settings")
            }
            .padding(.horizontal, Moto.gutter)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .motoCanvas()
        .navigationTitle("车辆与联动")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var vehicleSummary: String {
        settingsVehicleSummary(model)
    }
}

/// 数据源与系统权限。离线地图下载与「隐私与数据」已按要求删除。
struct SystemServicesSettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                NavigationLink {
                    GatewaySettingsForm(model: model)
                } label: {
                    settingsEntryRow("高德 Key", systemImage: "key", value: model.amapKeyDisplayName)
                }
                .accessibilityIdentifier("amap-key-settings-button")
                settingsEntryButtonWithAccessory("定位与蓝牙权限", systemImage: "location") {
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
            .padding(.horizontal, Moto.gutter)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .motoCanvas()
        .navigationTitle("系统服务")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 设置行

/// 车辆信息行尾：已连上就显示车型，没连上就显示 OBD 状态。
@MainActor
private func settingsVehicleSummary(_ model: AppModel) -> String {
    guard model.obd.status.isReady else { return "未连接" }
    let profile = model.vehicleProfile
    return profile.isEmpty ? "OBD 已连接" : profile.displayName
}

private func settingsEntryRow(_ title: String, systemImage: String, value: String? = nil) -> some View {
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

private func settingsEntryButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        settingsEntryRow(title, systemImage: systemImage)
    }
    .buttonStyle(MotoPressableStyle())
}

private func settingsEntryButtonWithAccessory<Accessory: View>(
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
                    .frame(width: side * 0.60, height: side * 0.60)
            }
            .frame(width: side, height: side)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// 主题选择卡：紧凑文本与选中态描边高亮，不显示方屏缩略图。
struct ThemeOptionCard: View {
    let title: String
    let isSelected: Bool

    var body: some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Moto.ink : Moto.inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 52)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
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
    // v4 扩展：进度条方位 + MotoNav 字号/元素显隐。
    var progressArcPos = 0   // 0 默认 / 1 上 / 2 下 / 3 左 / 4 右
    var progressDir = 0      // 0 由少变满 / 1 由满变少
    var speedSize = 0        // 车速字号缩放 50..200（0 = 默认）
    var roadNameSize = 0     // 路名字号缩放 50..200（0 = 默认）
    var hideMask = 0         // bit0 车速 bit1 路名 bit2 转向箭头 bit3 剩余里程与红绿灯
                             // bit4 车道条 bit5 边缘环 bit6 测速牌
    // v5 扩展：进度条距屏幕边缘、MotoNav 地图配色。12-30 四轮起端点圆点已从进度条
    // 上去掉，协议字段保留但恒发 0。
    var arcMarginPx = 0      // 弧距屏幕边缘 0..40，0 = 固件默认
    var mapBlock = 0         // MotoNav 地图底色
    var mapPark = 0          // MotoNav 绿地
    var mapWater = 0         // MotoNav 水面
    var routeShadow = 0      // 路径描边色
    // v6 扩展：MotoNav 底部剩余米数字体描边（与车头箭头边框同语义）。
    var remainBorderPx = 0   // 描边宽度 0..12，0 = 固件默认 2px
    var remainBorder = 0     // 0xRRGGBB，0 = 固件默认黑
    // v7 扩展：建筑物显隐（0/1 显示建筑，2 隐藏）。12-25（需求 20）之后
    // 「路网范围」「支路网范围」不再暴露，下发时恒为完整路网 + 支路 100%。
    var buildingsMode = 0
    // v8 扩展：极简地图——只画路线与沿途路口交叉带，其余地图要素全关。
    var mapMinimal = false
}

/// 车速页时间设置（12-20 起为系统级，不属于任何单个主题）。
struct TimeSettings: Equatable {
    var format = 0   // 0 = 24 小时制；1 = 12 小时制
    var size = 0     // 字号缩放百分比 50..200（0 = 默认 100）
    var color = 0    // 0xRRGGBB（0 = 跟随默认亮灰）
}

enum TimeSettingsStore {
    private static let key = "squaredisplay.TimeSettings"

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
    /// 可配置样式（调色盘/字号/显隐）的主题：墨黑(0) 与 MotoNav(20)。
    static let themes = [0, 20]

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

    private static func key(_ theme: Int) -> String { "squaredisplay.ThemeStyle\(theme)" }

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
        value.progressArcPos = raw["arcPos"] as? Int ?? 0
        value.progressDir = raw["progressDir"] as? Int ?? 0
        value.speedSize = raw["speedSize"] as? Int ?? 0
        value.roadNameSize = raw["roadNameSize"] as? Int ?? 0
        value.hideMask = raw["hideMask"] as? Int ?? 0
        value.arcMarginPx = raw["arcMarginPx"] as? Int ?? 0
        value.mapBlock = raw["mapBlock"] as? Int ?? 0
        value.mapPark = raw["mapPark"] as? Int ?? 0
        value.mapWater = raw["mapWater"] as? Int ?? 0
        value.routeShadow = raw["routeShadow"] as? Int ?? 0
        value.remainBorderPx = raw["remainBorderPx"] as? Int ?? 0
        value.remainBorder = raw["remainBorder"] as? Int ?? 0
        value.buildingsMode = raw["buildingsMode"] as? Int ?? 0
        value.mapMinimal = raw["mapMinimal"] as? Bool ?? false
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
            "arcPos": value.progressArcPos,
            "progressDir": value.progressDir,
            "speedSize": value.speedSize,
            "roadNameSize": value.roadNameSize,
            "hideMask": value.hideMask,
            "arcMarginPx": value.arcMarginPx,
            "mapBlock": value.mapBlock,
            "mapPark": value.mapPark,
            "mapWater": value.mapWater,
            "routeShadow": value.routeShadow,
            "remainBorderPx": value.remainBorderPx,
            "remainBorder": value.remainBorder,
            "buildingsMode": value.buildingsMode,
            "mapMinimal": value.mapMinimal,
        ], forKey: key(theme))
    }
}

// MARK: - 方屏主题背景

/// 每个方屏主题独立选择：默认 / 纯色 / 照片（二选一）。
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
    /// 现役固件的画布边长;随固件 480 迁移一起改（见 BLEBootImageError.expectedBytes）。
    static let side = 466
    static let photoBytes = side * side * 2
    /// 支持自定义背景的主题：只有墨黑（MotoNav 自带地图底图，不需要背景图）。
    static let themes = [0]

    static func title(for theme: Int) -> String {
        switch theme {
        case 20: return "墨彩"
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

    private static func key(_ theme: Int) -> String { "squaredisplay.ThemeBackground\(theme)" }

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

/// 12-25（需求 3）主题调节项分类。以前二十多项平铺在一页里，找一个「进度弧
/// 粗细」要划过整页，ColorPicker 一多还会把列表拉得比屏幕长好几屏。现在按类
/// 收进二级页，主列表一行一个分类。
enum ThemeSettingGroup: String, CaseIterable, Identifiable {
    case background
    case colors
    case marker
    case arc
    case maneuver
    case speed
    case visibility
    case motonav

    var id: String { rawValue }

    var title: String {
        switch self {
        case .background: return "背景"
        case .colors: return "地图与文字配色"
        case .marker: return "当前位置标记"
        case .arc: return "进度条"
        case .maneuver: return "转向箭头与剩余里程"
        case .speed: return "车速与字号"
        case .visibility: return "元素显隐"
        case .motonav: return "墨彩地图配色"
        }
    }

    var systemImage: String {
        switch self {
        case .background: return "photo"
        case .colors: return "paintpalette"
        case .marker: return "location.north.circle"
        case .arc: return "capsule.portrait"
        case .maneuver: return "arrow.turn.up.right"
        case .speed: return "speedometer"
        case .visibility: return "eye"
        case .motonav: return "map"
        }
    }

    var footer: String {
        switch self {
        case .background:
            return "背景三选一：默认、纯色调色盘或一张照片（等比裁成 466 × 466）。照片约 434 KB，只在点「确认并推送」后才上传。"
        case .colors:
            return "颜色留白（0）＝该项跟随固件主题原色；手动选色后固件才用自定义值。改完回上一页点「确认并推送」。"
        case .marker:
            return "自车位置箭头：填充色、边框色与边框粗细。边框粗细 0＝默认。"
        case .arc:
            return "方屏进度是一条贴边的直线条：条身表示已完成里程，位置默认贴右缘。上下左右、距屏幕边缘、粗细与配色都可调，0 / 留白＝跟随固件默认。"
        case .maneuver:
            return "转向图标与剩余里程数字的大小（百分比缩放，100%＝默认）以及剩余里程的文字描边。"
        case .speed:
            return "顶部车速与路名的字号、颜色，以及车速文字是否带底色边框。"
        case .visibility:
            return "关掉元素只是不画，导航数据照常播报；被隐藏的元素即使已连接也不会占用画面。"
        case .motonav:
            return "墨彩自带的城市底图配色：陆地面、绿地、水面与路径描边。改完回上一页点「确认并推送」。"
        }
    }
}

/// 主题设置一级页：每个主题一组分类入口（需求 2/3）。页内所有调节都以草稿
/// 方式写本地，只有底部「确认并推送」才会经蓝牙下发到方屏。
struct ThemeSettingsView: View {
    @ObservedObject var model: AppModel
    var focusTheme: Int? = nil

    private var settingsThemes: [Int] {
        if let focusTheme { return [focusTheme] }
        return ThemeStyleStore.themes
    }

    /// 分类是否对该主题有意义：只有墨黑支持自定义底图（MotoNav 自带地图底图），
    /// 只有 MotoNav 有城市底图配色。
    private func groups(for theme: Int) -> [ThemeSettingGroup] {
        ThemeSettingGroup.allCases.filter { group in
            switch group {
            case .background: return ThemeBackgroundStore.themes.contains(theme)
            case .motonav: return theme == 20
            default: return true
            }
        }
    }

    var body: some View {
        List {
            ForEach(settingsThemes, id: \.self) { theme in
                Section {
                    ForEach(groups(for: theme)) { group in
                        NavigationLink {
                            ThemeStyleRowsView(model: model, theme: theme, group: group)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: group.systemImage)
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundStyle(Moto.inkSecondary)
                                    .frame(width: 24)
                                Text(group.title)
                                Spacer()
                                if let value = summary(for: group, theme: theme) {
                                    Text(value)
                                        .font(.footnote)
                                        .foregroundStyle(Moto.inkSecondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("theme-group-\(theme)-\(group.rawValue)")
                    }
                    Button("恢复默认") {
                        model.resetThemeStyle(theme: theme, draft: true)
                    }
                    .font(.footnote)
                    .accessibilityIdentifier("theme-style-reset-\(theme)")
                } header: {
                    Text(ThemeBackgroundStore.title(for: theme))
                } footer: {
                    Text("调完点底部「确认并推送」才写入方屏。")
                }
            }

            Section {
                Button {
                    model.commitThemeEdits(force: true)
                } label: {
                    HStack {
                        Text("确认并推送")
                            .fontWeight(.semibold)
                        Spacer()
                        if model.isSyncingThemeBackground || model.isSyncingThemeStyle {
                            ProgressView()
                        }
                    }
                }
                .disabled(!model.deviceReady || !model.device.supportsThemeBackground ||
                          model.isSyncingThemeBackground)
                .accessibilityIdentifier("theme-commit")
                if let error = model.themeBackgroundSyncError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Moto.critical)
                }
            } footer: {
                if !model.deviceReady {
                    Text("未连接方屏：改动已经保存在手机里，连上后回到这里确认即可推送。")
                } else if !model.device.supportsThemeBackground {
                    Text("当前固件不支持自定义主题，请先更新固件。")
                } else if model.hasPendingThemeEdits {
                    Text("有未推送的修改——现在方屏上还是上一次确认的画面。")
                        .foregroundStyle(Moto.critical)
                }
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("主题设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 分类行右侧的一句话摘要，省掉「为看一眼当前值进出一趟」。
    private func summary(for group: ThemeSettingGroup, theme: Int) -> String? {
        switch group {
        case .background:
            return (model.themeBackgroundOptions[theme]?.mode ?? .system).title
        case .visibility:
            let style = model.themeStyleOptions[theme] ?? ThemeStyleValues()
            let hidden = (0 ..< 8).filter { (style.hideMask & (1 << $0)) != 0 }.count
            return hidden == 0 ? nil : "已隐藏 \(hidden) 项"
        default:
            return nil
        }
    }
}

/// 主题设置的二级页：一个分类一屏（需求 3）。全部调节都以 `draft: true`
/// 写入 AppModel，只有主题设置一级页底部的「确认并推送」才下发到方屏。
struct ThemeStyleRowsView: View {
    @ObservedObject var model: AppModel
    let theme: Int
    let group: ThemeSettingGroup
    @State private var isPhotoPickerPresented = false
    @State private var photoItem: PhotosPickerItem?

    private var style: ThemeStyleValues {
        model.themeStyleOptions[theme] ?? ThemeStyleValues()
    }

    private var option: ThemeBackgroundOption {
        model.themeBackgroundOptions[theme]
            ?? ThemeBackgroundOption(mode: .system,
                                     colorHex: ThemeBackgroundStore.defaultColor(for: theme))
    }

    var body: some View {
        List {
            Section {
                rows
            } header: {
                Text(group.title)
            } footer: {
                Text(group.footer)
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(isPresented: $isPhotoPickerPresented,
                      selection: $photoItem,
                      matching: .images)
        .onChange(of: photoItem) { item in
            guard let item else { return }
            photoItem = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data) else { return }
                model.setThemeBackgroundPhoto(theme: theme, image: image, draft: true)
            }
        }
    }

    // 八个分类各返回 AnyView：SwiftUI 的 switch 会展开成逐层嵌套的
    // _ConditionalContent，分支一多编译器就报 expression too complex。
    private var rows: AnyView {
        switch group {
        case .background: return AnyView(backgroundRows)
        case .colors: return AnyView(paletteRows(theme, style))
        case .marker: return AnyView(markerRows(theme, style))
        case .arc: return AnyView(arcRows(theme, style))
        case .maneuver: return AnyView(maneuverRows(theme, style))
        case .speed: return AnyView(speedRows(theme, style))
        case .visibility: return AnyView(elementVisibilityRows(theme, style))
        case .motonav: return AnyView(motonavRows(theme, style))
        }
    }

    @ViewBuilder
    private var backgroundRows: some View {
        Picker("背景", selection: Binding(
            get: { option.mode },
            set: { model.setThemeBackgroundMode(theme: theme, mode: $0, draft: true) }
        )) {
            ForEach(ThemeBackgroundMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        if option.mode == .color {
            ColorPicker("背景颜色", selection: Binding(
                get: { Color(hexRGB: option.colorHex) },
                set: { model.setThemeBackgroundColor(theme: theme,
                                                     hex: $0.rgbHex ?? 0x101418,
                                                     draft: true) }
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
                    isPhotoPickerPresented = true
                }
                .buttonStyle(.bordered)
            }
        }
    }

    /// 基础配色：进度条 / 路名 / 路径 / 路网 / 转向箭头 / 剩余米数。
    private func paletteRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            colorRow("进度条颜色", theme: theme, hex: style.progressArc) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.progressArc = hex }
            }
            colorRow("路名颜色", theme: theme, hex: style.roadName) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.roadName = hex }
            }
            colorRow("路径描边颜色", theme: theme, hex: style.routeShadow) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.routeShadow = hex }
            }
            colorRow("路径颜色", theme: theme, hex: style.route) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.route = hex }
            }
            colorRow("路网颜色", theme: theme, hex: style.roadNet) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.roadNet = hex }
            }
            colorRow("转向箭头颜色", theme: theme, hex: style.maneuver) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.maneuver = hex }
            }
            colorRow("剩余米数颜色", theme: theme, hex: style.remainDistance) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.remainDistance = hex }
            }
        }
    }

    /// 当前位置标记：箭头颜色、边框颜色与边框粗细。
    private func markerRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            colorRow("当前位置箭头颜色", theme: theme, hex: style.positionMarker) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.positionMarker = hex }
            }
            colorRow("当前位置边框颜色", theme: theme, hex: style.positionBorder) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.positionBorder = hex }
            }
            pxRow("当前位置边框粗细", theme: theme,
                  value: style.positionBorderPx, defaultText: "默认",
                  range: 0 ... 8) { value in
                model.updateThemeStyle(theme: theme, draft: true) { $0.positionBorderPx = value }
            }
        }
    }

    /// 进度条：位置、距屏幕边缘、条身粗细、边框粗细与三档配色。
    /// 12-30：方屏进度改成贴边直线条，MotoNav 也吃同一套参数（原来位置选择器只对
    /// 墨黑开放），所以这里不再按 theme 分支。0 / 留白 = 跟随固件默认。
    private func arcRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            Picker("进度条位置", selection: Binding(
                get: { style.progressArcPos },
                set: { value in
                    model.updateThemeStyle(theme: theme, draft: true) { $0.progressArcPos = value }
                }
            )) {
                Text("默认右").tag(0)
                Text("上").tag(1)
                Text("下").tag(2)
                Text("左").tag(3)
                Text("右").tag(4)
            }
            .pickerStyle(.segmented)
            .font(.caption)
            // 12-30 四轮：进度条可选「由少变满」（实心段＝已完成）或
            // 「由满变少」（整条打底，实心段＝剩余里程）。
            // 12-30 五轮：两档的实心段都锚在填充端（竖条贴底、横条贴左），由满变少
            // 是让自由端（竖条顶端 / 横条右端）往回收，符合「从上面开始减少」。
            Picker("进度条方向", selection: Binding(
                get: { style.progressDir },
                set: { value in
                    model.updateThemeStyle(theme: theme, draft: true) { $0.progressDir = value }
                }
            )) {
                Text("由少变满").tag(0)
                Text("由满变少").tag(1)
            }
            .pickerStyle(.segmented)
            .font(.caption)
            pxRow("距屏幕边缘", theme: theme, value: style.arcMarginPx, range: 0 ... 40) { value in
                model.updateThemeStyle(theme: theme, draft: true) { $0.arcMarginPx = value }
            }
            pxRow("进度条粗细", theme: theme,
                  value: style.progressArcPx, defaultText: "默认",
                  range: 0 ... 20) { value in
                model.updateThemeStyle(theme: theme, draft: true) { $0.progressArcPx = value }
            }
            colorRow("进度条颜色", theme: theme, hex: style.progressArc) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.progressArc = hex }
            }
            pxRow("进度条边框粗细", theme: theme,
                  value: style.progressBorderPx, defaultText: "默认",
                  range: 0 ... 10) { value in
                model.updateThemeStyle(theme: theme, draft: true) { $0.progressBorderPx = value }
            }
            colorRow("进度条边框颜色", theme: theme, hex: style.progressBorder) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.progressBorder = hex }
            }
        }
    }

    /// 转向箭头与剩余里程：大小（百分比缩放）与剩余里程的文字描边。
    private func maneuverRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            sizeRow("转向箭头大小", theme: theme,
                    value: style.maneuverSize) { value in
                model.updateThemeStyle(theme: theme, draft: true) { $0.maneuverSize = value }
            }
            sizeRow("剩余米数大小", theme: theme,
                    value: style.remainSize) { value in
                model.updateThemeStyle(theme: theme, draft: true) { $0.remainSize = value }
            }
            pxRow("剩余米数边框粗细", theme: theme,
                  value: style.remainBorderPx, defaultText: "默认",
                  range: 0 ... 12) { value in
                model.updateThemeStyle(theme: theme, draft: true) { $0.remainBorderPx = value }
            }
            colorRow("剩余米数边框颜色", theme: theme, hex: style.remainBorder) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.remainBorder = hex }
            }
        }
    }

    /// 车速与字号：顶部车速/路名字号、车速颜色与车速边框。
    private func speedRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            sizeRow("车速字号", theme: theme, value: style.speedSize) { value in
                model.updateThemeStyle(theme: theme, draft: true) { $0.speedSize = value }
            }
            sizeRow("路名字号", theme: theme, value: style.roadNameSize) { value in
                model.updateThemeStyle(theme: theme, draft: true) { $0.roadNameSize = value }
            }
            colorRow("当前车速颜色", theme: theme, hex: style.speed) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.speed = hex }
            }
            Toggle("车速显示边框", isOn: Binding(
                get: { style.speedBorderEnabled },
                set: { value in
                    model.updateThemeStyle(theme: theme, draft: true) { $0.speedBorderEnabled = value }
                }
            ))
            .font(.subheadline)
            if style.speedBorderEnabled {
                colorRow("车速边框颜色", theme: theme, hex: style.speedBorder) { hex in
                    model.updateThemeStyle(theme: theme, draft: true) { $0.speedBorder = hex }
                }
                pxRow("车速边框粗细", theme: theme,
                      value: style.speedBorderPx, defaultText: "默认",
                      range: 1 ... 8) { value in
                    model.updateThemeStyle(theme: theme, draft: true) { $0.speedBorderPx = value }
                }
            }
        }
    }

    /// 各导航元素的显示开关（hide_mask 位）。关掉只是不画，数据照常播报。
    private func elementVisibilityRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            hideToggle("显示顶部车速", bit: 0, theme: theme, style: style)
            hideToggle("显示路名", bit: 1, theme: theme, style: style)
            hideToggle("显示转向箭头", bit: 2, theme: theme, style: style)
            hideToggle("显示剩余里程与红绿灯", bit: 3, theme: theme, style: style)
            hideToggle("显示车道条", bit: 4, theme: theme, style: style)
            hideToggle("显示进度条", bit: 5, theme: theme, style: style)
            hideToggle("显示测速牌", bit: 6, theme: theme, style: style)
            if theme == 20 {
                hideToggle("显示电量", bit: 7, theme: theme, style: style)
            }
        }
    }

    private func hideToggle(_ title: String, bit: Int, theme: Int,
                            style: ThemeStyleValues) -> some View {
        let mask = style.hideMask
        return Toggle(title, isOn: Binding(
            get: { (mask & (1 << bit)) == 0 },
            set: { shown in
                let flag = 1 << bit
                model.updateThemeStyle(theme: theme, draft: true) {
                    if shown { $0.hideMask &= ~flag } else { $0.hideMask |= flag }
                }
            }
        ))
        .font(.subheadline)
    }

    /// MotoNav 专属的城市底图配色。
    private func motonavRows(_ theme: Int, _ style: ThemeStyleValues) -> some View {
        VStack(spacing: 8) {
            colorRow("地图底色", theme: theme, hex: style.mapBlock) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.mapBlock = hex }
            }
            colorRow("绿地颜色", theme: theme, hex: style.mapPark) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.mapPark = hex }
            }
            colorRow("水面颜色", theme: theme, hex: style.mapWater) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.mapWater = hex }
            }
            colorRow("路径描边颜色", theme: theme, hex: style.routeShadow) { hex in
                model.updateThemeStyle(theme: theme, draft: true) { $0.routeShadow = hex }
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

    /// 像素量步进器（条身粗细、距屏幕边缘等）。
    private func pxRow(_ title: String, theme: Int, value: Int, range: ClosedRange<Int>,
                       set: @escaping (Int) -> Void) -> some View {
        Stepper(value: Binding(
            get: { value },
            set: { set($0) }
        ), in: range) {
            Text("\(title) \(value == 0 ? "默认" : "\(value) px")")
                .font(.subheadline)
                .foregroundStyle(Moto.ink)
        }
    }

    private func colorRow(_ title: String, theme: Int, hex: Int,
                          set: @escaping (Int) -> Void) -> some View {
        ColorPicker(title, selection: Binding(
            get: { Color(hexRGB: hex == 0 ? ThemeStyleStore.defaultValues(for: theme).route : hex) },
            set: { color in set(color.rgbHex ?? 0) }
        ), supportsOpacity: false)
        .font(.subheadline)
    }
}

/// 全局地图显示设置（12-25 需求 19/20 重做）：只剩「导航建筑显影」和「极简地图」
/// 两个开关。原来的「完整/主路网」和「支路网显示范围」被砍掉——完整路网 + 支路
/// 全开是默认，主路网那套远近淡化在骑行场景几乎看不出区别，却让用户以为画面缺块。
/// 不属于任何主题：手机与方屏任一端修改，两端同步保持一致。
struct MapDisplaySettingsView: View {
    @ObservedObject var model: AppModel

    private var style: ThemeStyleValues {
        model.themeStyleOptions[model.displayTheme] ?? ThemeStyleValues()
    }

    var body: some View {
        List {
            Section {
                Toggle("导航建筑显影", isOn: Binding(
                    get: { style.buildingsMode != 2 },
                    set: { shown in
                        model.updateMapDisplay { $0.buildingsMode = shown ? 1 : 2 }
                    }
                ))
                .font(.subheadline)
                .accessibilityIdentifier("map-buildings-toggle")
                Toggle("极简地图", isOn: Binding(
                    get: { style.mapMinimal },
                    set: { minimal in
                        model.updateMapDisplay { $0.mapMinimal = minimal }
                    }
                ))
                .font(.subheadline)
                .accessibilityIdentifier("map-minimal-toggle")
            } header: {
                Text("导航地图")
            } footer: {
                Text("只画路线与紧邻路口，建筑、水面与路名不显示。")
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("导航地图")
        .navigationBarTitleDisplayMode(.inline)
    }
}
