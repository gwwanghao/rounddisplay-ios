import Foundation
import SwiftUI
import UIKit

/// "My display" as a sheet from home or the ride screen.
struct DeviceSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DeviceDetailView(model: model)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("device-details-done")
                    }
                }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .background(Moto.canvas.ignoresSafeArea())
    }
}

/// The display's live 3D preview. The projected map is recomputed on a slow
/// cadence instead of on every 25 Hz navigation tick; doing it at tick rate
/// made the home hero and this sheet stutter while the demo was running.
///
/// 169 修复：去掉 GeometryReader + 等值包装（StageFacePreview + .equatable）组合。越狱机
/// 上这两个修饰器叠加会让 SwiftUI 在每次蓝牙快照 / 状态变更后多触发一轮
/// UIKit layout，最终把主线程拖进 recursive layout 循环（栈满是
/// UIKitCore + SwiftUI 的 layout 回调）。改成固定 size 的直接渲染。
struct LiveDeviceStage: View {
    @ObservedObject var model: AppModel
    var interactive = true

    /// 是否用 3D 建模（SceneKit + Metal）实时渲染：屏内是实时 RoundFace 贴图，
    /// 带入场回正动画和横向拖动转体。首页开启；关掉时退回固定 180 尺寸的 2D
    /// 圆角方屏预览，避免 SceneKit 视图参与 List 的自测量。
    var use3D = false

    @State private var face: RoundFace?
    /// 外壳配色，和首页 hero、固件模拟页共用 `squaredisplay.ShellColor`。
    @AppStorage(MosaicoShellColor.defaultsKey) private var shellRaw = MosaicoShellColor.black.rawValue

    private var shellColor: MosaicoShellColor {
        MosaicoShellColor(rawValue: shellRaw) ?? .black
    }

    /// 3D 总开关，默认开启。要临时退回 2D 画布，把 UserDefaults 的
    /// squaredisplay.ThreeDStage 设为 false 后重开 App。
    private static let threeDEnabled: Bool =
        (UserDefaults.standard.object(forKey: "squaredisplay.ThreeDStage") as? Bool) ?? true

    var body: some View {
        ZStack {
            if let face {
                if use3D && Self.threeDEnabled {
                    DeviceStage(face: face, shellColor: shellColor, interactive: interactive)
                } else if DiagFlags.isOff("preview") {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.black)
                        .frame(width: 180, height: 180)
                } else {
                    // RoundFaceView 会把 480 栅格整体缩放到给定尺寸并按面板圆角
                    // 裁切；直接用 RoundFaceCanvas 会按 480 原尺寸溢出、只截到中间。
                    RoundFaceView(face: face)
                        .frame(width: 180, height: 180)
                        .overlay(
                            // 退回 2D 时外圈跟着外壳配色走，白壳不会顶着一圈黑边。
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(shellColor == .white
                                            ? Moto.raised
                                            : Color.black.opacity(0.35),
                                        lineWidth: 2)
                        )
                }
            }
            if face == nil {
                ProgressView()
                    .tint(Moto.inkSecondary)
                    .accessibilityLabel("正在加载方屏预览")
            }
        }
        .task {
            face = RoundFace.current(for: model)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { break }
                let next = RoundFace.current(for: model)
                MainWatchdog.count(4) // 方屏预览刷新
                if next != face { face = next }
            }
        }
    }
}

/// The display: live model, connection control, and its own settings.
///
/// body 一定不能写成一个大而全的 List：嵌套修饰器会让 SwiftUI 生成几百
/// 字符长的巨型泛型类型，Swift 运行时第一次完成它的类型元数据时会递归
/// 展开并直接 SIGSEGV（dSYM 符号化确认过崩溃帧）。这里把每一段拆成独立
/// 的小 struct，让每个类型都足够小。
struct DeviceDetailView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List {
            DeviceStageSection(model: model)
            DeviceStatusSection(model: model)
            if model.deviceReady {
                DeviceConnectionInfoSection(model: model)
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("我的方屏")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { MainWatchdog.mark("page device") }
        .accessibilityIdentifier("device-details-sheet")
    }
}

private struct DeviceStageSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Section {
            LiveDeviceStage(model: model, use3D: true)
                .frame(height: 210)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }
}

private struct DeviceStatusSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                DeviceStatusHeader(model: model)
                Text(model.deviceName)
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Moto.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(model.deviceDetailText)
                    .font(.body)
                    .foregroundStyle(Moto.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
                DeviceConnectionButton(model: model)
            }
            .padding(.vertical, 6)
        }
    }
}

private struct DeviceStatusHeader: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            StatusLamp(color: model.deviceStatusColor, isLive: model.deviceIsBusy)
            Text(model.deviceStatusText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Moto.inkSecondary)
        }
    }
}

private struct DeviceConnectionButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            switch model.device.connection {
            case .idle, .failed, .bluetoothUnavailable:
                Button(model.connectionActionTitle) {
                    if model.needsBluetoothPermission {
                        openSystemSettings()
                    } else {
                        model.toggleDeviceConnection()
                    }
                }
                .buttonStyle(MotoPrimaryButtonStyle())
            case .connected, .connecting, .scanning:
                Button(model.connectionActionTitle, action: model.toggleDeviceConnection)
                    .buttonStyle(MotoSecondaryButtonStyle())
            }
        }
        .accessibilityIdentifier("device-connection-action")
    }
}

private struct DeviceConnectionInfoSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Section("连接信息") {
            LabeledContent("蓝牙协议", value: model.device.negotiatedProtocol)
        }
    }
}

/// 174：绑定 setter 是在 SwiftUI 更新事务里同步执行的。List 行里的 Toggle /
/// Picker / Slider / DatePicker 一旦在 setter 里改 `@Published`，SwiftUI 会在
/// 同一次事务里把整棵视图树重新失效重算——真机卡死栈里 AttributeGraph 的递归
/// 就是这个样子（主线程 100%，栈里是重复的 SwiftUI 帧 + CollectionViewCore）。
/// 统一把 setter 推迟到下一个 runloop：控件晚一帧跟上，循环彻底消失。
private func deferred<T>(_ binding: Binding<T>) -> Binding<T> {
    Binding(
        get: { binding.wrappedValue },
        set: { value in DispatchQueue.main.async { binding.wrappedValue = value } }
    )
}

/// 方屏正常亮度与按时段调暗设置。
struct BrightnessSettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("方屏亮度", value: "\(model.displayBrightness)%")
                    Slider(value: deferred(Binding(
                        get: { Double(model.displayBrightness) },
                        set: { model.setDisplayBrightness(Int($0.rounded())) }
                    )), in: 1...100, step: 1)
                    .tint(Moto.ink)
                    .accessibilityLabel("方屏亮度")
                    .accessibilityValue("\(model.displayBrightness)%")
                }
            }

            Section {
                Toggle("按时段自动调暗", isOn: deferred(Binding(
                    get: { model.nightDimEnabled },
                    set: { model.setNightDimEnabled($0) }
                )))
                if model.nightDimEnabled {
                    DatePicker(
                        "开始时间",
                        selection: deferred(Binding(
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
                        )),
                        displayedComponents: .hourAndMinute
                    )
                    DatePicker(
                        "结束时间",
                        selection: deferred(Binding(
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
                        )),
                        displayedComponents: .hourAndMinute
                    )
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("夜间亮度", value: "\(model.nightBrightness)%")
                        Slider(value: deferred(Binding(
                            get: { Double(model.nightBrightness) },
                            set: { model.setNightBrightness(Int($0.rounded())) }
                        )), in: 1...100, step: 1)
                        .tint(Moto.ink)
                        .accessibilityLabel("夜间亮度")
                        .accessibilityValue("\(model.nightBrightness)%")
                    }
                }
            } header: {
                Text("时段调暗")
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("亮度调节")
        .navigationBarTitleDisplayMode(.inline)
    }

}

/// 方屏首页展示项：控制方屏上有哪些页面、顺序与表情内容。
struct HomePagesSettingsView: View {
    @ObservedObject var model: AppModel
    /// 默认非编辑态，行内入口可直接点击；点右上角「编辑」再拖动排序。
    @State private var editMode: EditMode = .inactive

    var body: some View {
        List {
            Section {
                ForEach(model.displayPages.order.filter {
                    !SquareDisplayPages.retiredPages.contains($0) && !$0.isAppendedPage
                }) { page in
                    Toggle(isOn: visibleBinding(page)) {
                        HStack(spacing: 14) {
                            if page.assetName.isEmpty {
                                MotoRowIcon(systemImage: page.systemImageName)
                            } else {
                                HomeRowIcon(asset: page.assetName)
                            }
                            Text(page.title).foregroundStyle(Moto.ink)
                        }
                    }
                }
                .onMove { source, destination in
                    model.reorderDisplayPages(fromOffsets: source, toOffset: destination)
                }
                // 表情页已在方屏侧下线，这里不再给入口（SquareDisplayPages.retiredPages）。
                Toggle(isOn: deferred(Binding(
                    get: { model.displaySettingsPageEnabled },
                    set: { model.setDisplaySettingsPageEnabled($0) }
                ))) {
                    HStack(spacing: 14) {
                        MotoRowIcon(systemImage: "gearshape")
                        Text("设置").foregroundStyle(Moto.ink)
                    }
                }
                .disabled(model.deviceReady && !model.device.supportsSettingsPage)
                // 天气页和设置页一样不占首页那 4 个可拖动槽位：方屏页序的 3bit 槽位
                // 已经排满，固件按 WeatherInfo 里的 page_enabled 把它追加到末尾。
                Toggle(isOn: deferred(Binding(
                    get: { model.weatherPageEnabled },
                    set: { model.setWeatherPageEnabled($0) }
                ))) {
                    HStack(spacing: 14) {
                        MotoRowIcon(systemImage: "cloud.sun")
                        Text("天气").foregroundStyle(Moto.ink)
                        Spacer(minLength: 8)
                        if let weather = model.weatherSnapshot {
                            Text(weather.tempC == RoundWeatherSnapshot.noValue
                                 ? weather.city
                                 : "\(weather.city) \(weather.tempC)°")
                                .font(.subheadline)
                                .foregroundStyle(Moto.inkSecondary)
                        }
                    }
                }
                // 12-25（需求 2）：车辆信息加入「首页展示项」。
                // 它是追加页，不占 3bit 槽位（槽位已被既有页面占满），也不参与
                // 拖动排序——顺序由固件固定（设置页之前）。要调显示哪些字段，
                // 进「车辆信息」详情页勾选。
                //
                // 显隐走 displayPages.hidden，与其它页面同一套机制：这样
                // 「首页展示项」里勾选/取消，和车辆详情页里的判断永远一致，
                // 不会出现两个开关互相打架。
                Toggle(isOn: deferred(Binding(
                    get: { !model.displayPages.hidden.contains(.vehicle) },
                    set: { model.setDisplayPage(.vehicle, visible: $0) }
                ))) {
                    HStack(spacing: 14) {
                        MotoRowIcon(systemImage: "car")
                        Text("车辆信息").foregroundStyle(Moto.ink)
                        Spacer(minLength: 8)
                        Text(model.displayPages.hidden.contains(.vehicle)
                             ? "已隐藏"
                             : model.vehicleRoundSummary)
                            .font(.subheadline)
                            .foregroundStyle(Moto.inkSecondary)
                    }
                }
                // 12-31（八轮-2）：车辆姿态页。和车辆信息一样是追加页（0x30），
                // 不占 3bit 槽位；开关本身只决定 page_enabled 位，姿态数据由
                // DeviceAttitudeSource 以 5Hz 推给设备。
                Toggle(isOn: deferred(Binding(
                    get: { model.attitudePageEnabled },
                    set: { model.setDisplayPage(.attitude, visible: $0) }
                ))) {
                    HStack(spacing: 14) {
                        MotoRowIcon(systemImage: "level")
                        Text("车辆姿态").foregroundStyle(Moto.ink)
                        Spacer(minLength: 8)
                        Text(model.attitudePageEnabled ? "俯仰/横滚/海拔" : "已隐藏")
                            .font(.subheadline)
                            .foregroundStyle(Moto.inkSecondary)
                    }
                }
            } header: {
                Text("首页展示项")
            }

            if !model.deviceReady {
                Section { Text("连接方屏后自动同步。").foregroundStyle(Moto.inkSecondary) }
            } else if !model.device.supportsDisplayPageOrder {
                Section { Text("请更新方屏固件以同步页面设置。").foregroundStyle(Moto.inkSecondary) }
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("首页设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .environment(\.editMode, $editMode)
    }

    private func visibleBinding(_ page: SquareDisplayPage) -> Binding<Bool> {
        deferred(Binding(
            get: { !model.displayPages.hidden.contains(page) },
            set: { model.setDisplayPage(page, visible: $0) }
        ))
    }

}

/// 方屏车速页的门槛与配色。
struct SpeedSettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("显示车速门槛",
                                   value: "\(model.speedShowThreshold) km/h")
                    Slider(value: deferred(Binding(
                        get: { Double(model.speedShowThreshold) },
                        set: { model.setSpeedShowThreshold(Int($0.rounded())) }
                    )), in: 5...60, step: 5)
                    .tint(Moto.ink)
                    .accessibilityLabel("显示车速门槛")
                }
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("变色门槛",
                                   value: "\(model.speedColorThreshold) km/h")
                    Slider(value: deferred(Binding(
                        get: { Double(model.speedColorThreshold) },
                        set: { model.setSpeedColorThreshold(Int($0.rounded())) }
                    )), in: 15...160, step: 5)
                    .tint(Moto.ink)
                    .accessibilityLabel("变色门槛")
                }
                ColorPicker("车速颜色", selection: deferred(Binding(
                    get: { Color(hexRGB: model.speedColorHex) },
                    set: { model.setSpeedColorHex($0.rgbHex ?? 0xC2453C) }
                )), supportsOpacity: false)
            } header: {
                Text("车速页显示")
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("车速设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 车速页时间设置（12-20 起为系统级：对所有主题生效，不属于任何单个主题）。
struct TimeSettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List {
            Section {
                Picker("时间格式", selection: Binding(
                    get: { model.timeSettings.format },
                    set: {
                        model.updateTimeSettings(format: $0,
                                                 size: model.timeSettings.size,
                                                 color: model.timeSettings.color)
                    }
                )) {
                    Text("24 小时制").tag(0)
                    Text("12 小时制").tag(1)
                }
                .pickerStyle(.segmented)
                Stepper(value: Binding(
                    get: { model.timeSettings.size == 0 ? 100 : model.timeSettings.size },
                    set: {
                        model.updateTimeSettings(format: model.timeSettings.format,
                                                 size: $0 == 100 ? 0 : $0,
                                                 color: model.timeSettings.color)
                    }
                ), in: 50 ... 200, step: 10) {
                    Text("时间字号 \(model.timeSettings.size == 0 ? "默认" : "\(model.timeSettings.size)%")")
                }
                ColorPicker("时间颜色", selection: Binding(
                    get: { Color(hexRGB: model.timeSettings.color == 0 ? 0xF2F5F8 : model.timeSettings.color) },
                    set: {
                        model.updateTimeSettings(format: model.timeSettings.format,
                                                 size: model.timeSettings.size,
                                                 color: $0.rgbHex ?? 0)
                    }
                ), supportsOpacity: false)
            } header: {
                Text("车速页时间")
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("车速页时间")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 方屏开机画面选择。
struct BootLogoView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List {
            Section {
                Picker("开机画面", selection: deferred(Binding(
                    get: { model.displayBootLogo },
                    set: { model.setDisplayBootLogo($0) }
                ))) {
                    Text("小方屏品牌").tag(0)
                    Text("Citroën 字标").tag(1)
                    Text("雪铁龙车标").tag(2)
                    Text("C5X 车模").tag(4)
                    Text("镂空车模").tag(5)
                }
                .pickerStyle(.menu)
            } header: {
                Text("方屏开机画面")
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("开机画面")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 联动设置：消息提醒与消息弹窗停留（12-25 需求 5：音乐相关移到「音乐设置」）。
struct LinkageSettingsView: View {
    @ObservedObject var model: AppModel
    @AppStorage("squaredisplay.MessageNotificationsEnabled")
    private var messageNotificationsEnabled = true

    var body: some View {
        List {
            Section {
                Toggle("消息提醒", isOn: $messageNotificationsEnabled)
            } header: {
                Text("消息提醒")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("消息弹窗停留",
                                   value: "\(model.noticeHoldSeconds) 秒")
                    Slider(value: deferred(Binding(
                        get: { Double(model.noticeHoldSeconds) },
                        set: { model.setNoticeHoldSeconds(Int($0.rounded())) }
                    )), in: 2...20, step: 1)
                    .tint(Moto.ink)
                    .accessibilityLabel("消息弹窗停留时长")
                }
            } header: {
                Text("消息弹窗")
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("联动设置")
        .navigationBarTitleDisplayMode(.inline)
    }

}

/// 12-25（需求 5）：音乐相关的设置原先散在「联动设置」（播放器开关）与「首页
/// 设置」（歌词样式）两处，找一个要翻两个页面。现在集中成独立的一页。
struct MusicSettingsView: View {
    @ObservedObject var model: AppModel
    @AppStorage("squaredisplay.MusicPlayersEnabled")
    private var musicPlayersEnabled = true

    var body: some View {
        List {
            Section {
                Toggle("读取系统播放器", isOn: $musicPlayersEnabled)
                    .font(.subheadline)
                Toggle(isOn: deferred(Binding(
                    get: { !model.displayPages.hidden.contains(.music) },
                    set: { model.setDisplayPage(.music, visible: $0) }
                ))) {
                    HStack(spacing: 14) {
                        MotoRowIcon(systemImage: "music.note")
                        Text("方屏音乐页").foregroundStyle(Moto.ink)
                    }
                }
            } header: {
                Text("音乐")
            }

            Section {
                NavigationLink {
                    LyricStyleSettingsView(model: model)
                } label: {
                    HStack(spacing: 14) {
                        MotoRowIcon(systemImage: "text.quote")
                        Text("歌词样式").foregroundStyle(Moto.ink)
                        Spacer(minLength: 8)
                        Text(model.lyricStyle.summaryText)
                            .font(.subheadline)
                            .foregroundStyle(Moto.inkSecondary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("音乐设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension SquareDisplayPage {
    /// Leading mark asset for the 首页展示项 list (black template image).
    var assetName: String {
        switch self {
        case .navigation: return "HomeIconNav"
        case .speed: return "HomeIconSpeed"
        case .music: return "HomeIconMusic"
        case .carousel: return ""
        case .face: return ""
        case .vehicle: return ""
        case .attitude: return ""
        }
    }

    /// 没有对应位图资源时改用的 SF Symbol（照片轮播 / 表情 / 车辆信息 / 车辆姿态）。
    var systemImageName: String {
        switch self {
        case .navigation: return "location.north.circle"
        case .speed: return "speedometer"
        case .music: return "music.note"
        case .carousel: return "photo.stack"
        case .face: return "face.smiling"
        case .vehicle: return "car"
        case .attitude: return "level"
        }
    }
}

private struct HomeRowIcon: View {
    let asset: String

    var body: some View {
        Image(asset)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 17, height: 17)
            .foregroundStyle(Color.black)
            .frame(width: 32, height: 32)
            .background(Moto.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: - Square-panel previews

extension Color {
    init(hexRGB: Int) {
        self.init(
            red: Double((hexRGB >> 16) & 0xFF) / 255.0,
            green: Double((hexRGB >> 8) & 0xFF) / 255.0,
            blue: Double(hexRGB & 0xFF) / 255.0
        )
    }

    /// Converted through UIColor so wide-gamut display values round-trip to sRGB 8-bit.
    var rgbHex: Int? {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return (Int((r * 255).rounded()) << 16)
            | (Int((g * 255).rounded()) << 8)
            | Int((b * 255).rounded())
    }
}
