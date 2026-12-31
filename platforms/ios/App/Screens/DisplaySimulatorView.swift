import SwiftUI

/// 「固件模拟」：不连方屏，也在手机上验固件的页面逻辑。
///
/// 外壳用 `ESP-Mosaico_3D` 那套官方整机建模（和首页 hero、我的方屏同一份几何），
/// 屏内画面直接复用固件那几页画布（`SquarePanelNative`），所以这里看到的排版就是
/// 设备端会画出来的排版。数据全是预制的：车速/转速/挡位、歌曲与歌词相位、
/// 俯仰横滚海拔定位精度、设置页五项、通知的条数与停留进度、天气的档位与温度，
/// 都能在下面改，改完立刻反映到屏上。天气页还能改成手机上刚取到的那批实况。
///
/// 页面切换：屏上左右划（和真机一致）+ 下面的页签。十二轮-2 起外壳固定正视图，
/// 不再提供拖动转体——省下的帧全部给屏内画面本身。
struct DisplaySimulatorView: View {
    @ObservedObject var model: AppModel
    @StateObject private var sim = DisplaySimulatorState()
    @State private var navFace: RoundFace?
    @AppStorage(MosaicoShellColor.defaultsKey) private var shellRaw = MosaicoShellColor.black.rawValue

    /// 外壳快照的身份令牌。`SquarePanelFace` 只有 Equatable（内嵌数组多，不便
    /// 装箱成 AnyHashable），所以画面一变就自增一个版本号交给 panelID。
    @State private var panelRev = 0

    private var shellColor: MosaicoShellColor {
        MosaicoShellColor(rawValue: shellRaw) ?? .black
    }

    var body: some View {
        VStack(spacing: 0) {
            stage
            controls
        }
        .motoCanvas()
        .navigationTitle("固件模拟")
        .navigationBarTitleDisplayMode(.inline)
        .task { await pump() }
        .onAppear { MainWatchdog.mark("page simulator") }
    }

    // MARK: 屏与外壳

    private var face: SquarePanelFace {
        switch sim.page {
        case .navigation:
            // 导航页由心跳按 sim.navDemoScene / sim.navTheme 算好放进 navFace：
            // 要么镜像手机当前画面，要么直接看演示导航那一屏。
            // 首帧还没算出来时先按等待页顶一帧。
            if let navFace { return .navigation(navFace) }
            return .waiting(SquareWaitingFace())
        case .speed:
            return .speed(SquareSpeedFace(speedKPH: sim.speedKPH,
                                          rpm: sim.rpm,
                                          gear: sim.gear,
                                          mode: sim.mode,
                                          clockText: sim.clockText,
                                          tempText: sim.tempText,
                                          coolantC: sim.coolantC,
                                          batteryV: sim.batteryV))
        case .music:
            return .music(SquareMusicFace(title: sim.track,
                                          artist: sim.artist,
                                          clock: sim.phase))
        case .attitude:
            return .attitude(SquareAttitudeFace(rollDeg: sim.rollDeg,
                                                pitchDeg: sim.pitchDeg,
                                                altitudeM: sim.altitudeM,
                                                vsiMPerMin: sim.vsiMPerMin,
                                                accuracyM: sim.accuracyM,
                                                hasFix: sim.hasFix,
                                                clockText: sim.clockText))
        case .settings:
            // 顶栏时间跟其他页一样走模拟时钟，和固件那条 1 秒一跳的 settings_clock 同步。
            var face = sim.settings
            face.clockText = sim.clockText
            return .settings(face)
        case .notifications:
            return .notifications(sim.notificationFace)
        case .waiting:
            return .waiting(SquareWaitingFace(title: sim.waitingTitle,
                                              hint: sim.waitingHint,
                                              clock: sim.phase))
        case .weather:
            return .weather(sim.weatherFace(from: model.weatherSnapshot))
        }
    }

    private var stage: some View {
        shell
            .padding(.top, 6)
            .padding(.bottom, 8)
            .frame(height: 372)
    }

    private var shell: some View {
        VStack(spacing: 8) {
            MosaicoShellStage(
                panel: AnyView(SquarePanelNative(face: face)),
                panelID: AnyHashable(panelRev),
                shellColor: shellColor,
                interactive: false,
                animated: false,
                isDark: true,
                paintInterval: sim.animate ? 0.12 : 0.5,
                stageLabel: "固件模拟",
                frontOnly: true
            )
            pageStrip
        }
        .gesture(swipe)
        .onChange(of: face) { _ in panelRev &+= 1 }
    }

    /// 左右划屏切页。横向位移超过 44pt 且明显比纵向长才算，斜着划和上下滚动
    /// 都不触发——纵向本来就是下面那摞控件的滚动方向。
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 24).onEnded { value in
            let dx = value.translation.width
            let dy = value.translation.height
            guard abs(dx) > 44, abs(dx) > abs(dy) * 1.4 else { return }
            sim.step(dx < 0 ? 1 : -1)
        }
    }

    private var pageStrip: some View {
        VStack(spacing: 7) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SimulatorPage.allCases) { page in
                        SimulatorPageChip(page: page, isSelected: sim.page == page) {
                            sim.select(page)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            HStack(spacing: 14) {
                Button { sim.step(-1) } label: {
                    Image(systemName: "chevron.left").frame(width: 28, height: 26)
                }
                .buttonStyle(.bordered)
                Spacer()
                Text("\(sim.index + 1) / \(SimulatorPage.allCases.count) · \(sim.page.title)")
                    .font(.footnote)
                    .foregroundStyle(Moto.inkSecondary)
                    .monospacedDigit()
                Spacer()
                Button { sim.step(1) } label: {
                    Image(systemName: "chevron.right").frame(width: 28, height: 26)
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: 控件

    private var controls: some View {
        List {
            Section {
                Toggle("动效（歌词、等待环）", isOn: Binding(
                    get: { sim.animate }, set: { sim.animate = $0 }
                )).font(.subheadline)
                Toggle("自动换页", isOn: Binding(
                    get: { sim.autoCycle }, set: { sim.autoCycle = $0 }
                )).font(.subheadline)
                .disabled(!sim.animate)
            } header: {
                Text("模拟")
            } footer: {
                Text("外壳只给正视图，左右划屏切页。屏内画布与固件同源，改下面数值即刻反映到屏上。")
            }
            pageControls
        }
        .listStyle(.insetGrouped)
    }

    /// 每页自己的预制数据控件。各写一个小 struct：合并进 body 会让泛型类型
    /// 长到运行时展开崩（见 DeviceDetailView 的注释）。
    @ViewBuilder
    private var pageControls: some View {
        switch sim.page {
        case .navigation: SimulatorNavRows(model: model, sim: sim)
        case .speed: SimulatorSpeedRows(sim: sim)
        case .music: SimulatorMusicRows(sim: sim)
        case .attitude: SimulatorAttitudeRows(sim: sim)
        case .settings: SimulatorSettingsRows(sim: sim)
        case .notifications: SimulatorNoticeRows(sim: sim)
        case .waiting: SimulatorWaitingRows(sim: sim)
        case .weather: SimulatorWeatherRows(model: model, sim: sim)
        }
    }

    /// 心跳：250ms 推一次相位（只有歌词/等待页需要）、刷一遍导航页画面；
    /// 1s 走一次时钟与自动换页。导航画面本来就是 4Hz 在变，压到 1s 取一次
    /// 看上去就是"屏慢半拍"，十二轮-2 把它挪到 250ms 这一档。
    private func pump() async {
        navFace = RoundFace.current(for: model, themeOverride: sim.navTheme)
        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { break }
            tick += 1
            if sim.animate, sim.page.needsMotion { sim.phase += 0.25 }
            if sim.page == .navigation {
                // 选了「演示导航画面」但导航并不在跑（别处点了停止）：在这里补一次，
                // 屏上才有那一屏。放在心跳里而不是 body 里，避免在视图更新中改状态。
                if sim.navDemoScene, !model.isNavigationActive {
                    model.startDemoNavigation()
                }
                let next = RoundFace.current(for: model, themeOverride: sim.navTheme)
                if next != navFace { navFace = next }
            }
            guard tick % 4 == 0 else { continue }
            MainWatchdog.count(4)
            sim.tickClock()
            if sim.animate, sim.autoCycle { sim.step(1) }
        }
    }
}

// MARK: - 页面枚举

enum SimulatorPage: Int, CaseIterable, Identifiable {
    /// 顺序照固件的页序：可拖动的导航/车速/音乐在前，追加页（姿态、设置、通知、
    /// 等待、天气）固定在后。
    case navigation, speed, music, attitude, settings, notifications, waiting, weather

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .navigation: return "导航"
        case .speed: return "车速"
        case .music: return "音乐"
        case .attitude: return "车辆姿态"
        case .settings: return "设置"
        case .notifications: return "消息通知"
        case .waiting: return "等待导航"
        case .weather: return "天气"
        }
    }

    var systemImage: String {
        switch self {
        case .navigation: return "arrow.turn.up.right"
        case .speed: return "speedometer"
        case .music: return "music.note"
        case .attitude: return "level"
        case .settings: return "gearshape"
        case .notifications: return "bell.badge"
        case .waiting: return "antenna.radiowaves.left.and.right"
        case .weather: return "cloud.sun"
        }
    }

    /// 需要 4Hz 相位推进的页面（歌词、等待环、到达横幅的时长条）。
    var needsMotion: Bool { self == .music || self == .waiting || self == .notifications }
}

// MARK: - 预制状态

@MainActor
final class DisplaySimulatorState: ObservableObject {
    // 页与节奏
    @Published var page: SimulatorPage = .navigation
    @Published var animate = true
    @Published var autoCycle = false
    /// 秒数，喂给歌词与等待环。
    @Published var phase: Double = 0
    @Published var clockText = DisplaySimulatorState.formattedClock()

    // 车速页（0x2F + 车速）
    @Published var speedKPH: Double = 46
    @Published var rpm = 3_200
    @Published var gear = "3"
    @Published var mode = "SPORT"
    @Published var tempText = "23°C"
    @Published var coolantC = 88
    @Published var batteryV = 12.6

    // 音乐页（AVRCP 元数据）
    @Published var track = "起风了"
    @Published var artist = "买辣椒也用券"

    // 姿态页（0x30）
    @Published var rollDeg = -6.5
    @Published var pitchDeg = 3.2
    @Published var altitudeM = 42
    @Published var vsiMPerMin = 6.0
    @Published var accuracyM: Double? = 4
    @Published var hasFix = true

    // 设置页（固件 create_settings_page 的那九项）
    @Published var settings = SquareSettingsFace()

    // 通知页（0x1B 到达横幅 + 下拉汇总列表）
    @Published var noticeMode: SquareNotificationFace.Mode = .sheet
    /// 列表里放几条，0 = 空态。
    @Published var noticeCount = 4
    /// 到达横幅那根时长条的占比（0…1）。
    @Published var noticeHold = 0.72
    /// true = 时长条自己按 5 秒（固件默认停留）一轮轮倒数，不用手拖。
    @Published var noticeCountdown = false
    /// 首条标题，用来检查超长文案的截断与省略号。
    @Published var noticeTitle = SquareNotificationFace.demo[0].title

    // 天气页（0x26 实况；四日与逐时只在手机侧，不下发）
    /// true = 用手机上刚取到的那批天气（有快照才有效），false = 用稿面演示数值。
    @Published var weatherUseLive = false
    /// 逐时弹层是否展开 = 真机上点天气大卡那一下。
    @Published var weatherPopup = false
    /// 逐时列表里「当前」那一格的下标。
    @Published var weatherNowIndex = 0
    @Published var weatherCond = 2
    @Published var weatherTempC = 26
    @Published var weatherFeelsC = 28
    @Published var weatherHighC = 30
    @Published var weatherLowC = 19

    // 导航页（镜像自手机，唯一不是预制的一页）
    /// true = 直接看演示导航那一屏（不在跑时自动起一次演示）。
    @Published var navDemoScene = false
    /// 屏内导航页的主题覆盖，nil = 跟随手机「方屏主题」。只影响这一页的画布，
    /// 不改 model.displayTheme，也就不会顺手把主题下发到真机。
    @Published var navTheme: FaceTheme?

    // 等待页文案
    @Published var waitingTitle = "等待导航连接"
    @Published var waitingHint = "请在手机上发起导航"

    var index: Int { SimulatorPage.allCases.firstIndex(of: page) ?? 0 }

    func select(_ next: SimulatorPage) {
        guard page != next else { return }
        page = next
        phase = 0
    }

    /// 环形切页：越过两端绕回另一头，和真机连按侧键翻页一样。
    func step(_ delta: Int) {
        let pages = SimulatorPage.allCases
        let raw = index + delta
        select(pages[((raw % pages.count) + pages.count) % pages.count])
    }

    func tickClock() {
        let text = Self.formattedClock()
        if text != clockText { clockText = text }
    }

    private static func formattedClock() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f.string(from: Date())
    }

    // 滑杆只吃 Double，整数量在这几个桥属性上收口。
    var rpmSlider: Double {
        get { Double(rpm) }
        set { rpm = Int(newValue.rounded()) }
    }

    var coolantSlider: Double {
        get { Double(coolantC) }
        set { coolantC = Int(newValue.rounded()) }
    }

    var altitudeSlider: Double {
        get { Double(altitudeM) }
        set { altitudeM = Int(newValue.rounded()) }
    }

    var accuracySlider: Double {
        get { accuracyM ?? 5 }
        set { accuracyM = newValue }
    }

    /// 弹层横条的百分比（按该项自己的区间折算，不是数值本身），拖动时换算回实际值。
    var popupSlider: Double {
        get {
            guard let kind = settings.popup else { return 0 }
            return Double(kind.fraction(settings.popupAmount(kind)) * 100)
        }
        set { dragPopup(newValue) }
    }

    var noticeCountSlider: Double {
        get { Double(noticeCount) }
        set { noticeCount = Int(newValue.rounded()) }
    }

    /// 屏上那一屏通知：条数、首条标题、时长条都来自下面的控件。横幅态必须有
    /// 内容（"到达瞬间"就是来了一条），所以条数拖到 0 时仍顶一条上来。
    var notificationFace: SquareNotificationFace {
        var face = SquareNotificationFace()
        face.mode = noticeMode
        let keep = max(0, min(SquareNotificationFace.demo.count, noticeCount))
        face.items = Array(SquareNotificationFace.demo.prefix(keep))
        if noticeMode == .banner, face.items.isEmpty {
            face.items = Array(SquareNotificationFace.demo.prefix(1))
        }
        if !face.items.isEmpty { face.items[0].title = noticeTitle }
        face.hold = noticeCountdown
            ? max(0.02, 1 - (phase / 5).truncatingRemainder(dividingBy: 1))
            : noticeHold
        return face
    }

    /// 屏上那一屏天气：默认是稿面那批数值（可改档位与温度），选「手机实况」且
    /// 确实取到过天气时，换成 `model.weatherSnapshot` 里那批——就是 0x26 会下发的
    /// 内容（四日/逐时只来自高德，跟着快照走，方便检查同一版面的另一种数据量）。
    func weatherFace(from snapshot: RoundWeatherSnapshot?) -> SquareWeatherFace {
        var face = SquareWeatherFace()
        face.clockText = clockText
        face.hourlyOpen = weatherPopup
        face.nowIndex = weatherNowIndex
        if weatherUseLive, let snapshot = snapshot {
            let missing = RoundWeatherSnapshot.noValue
            if !snapshot.city.isEmpty { face.city = snapshot.city }
            face.cond = snapshot.cond
            face.condition = SquareWeatherFace.conditionName(snapshot.cond)
            if snapshot.tempC != missing { face.tempC = snapshot.tempC }
            if snapshot.feelsC != missing { face.feelsC = snapshot.feelsC }
            if snapshot.highC != missing { face.highC = snapshot.highC }
            if snapshot.lowC != missing { face.lowC = snapshot.lowC }
            if !snapshot.daily.isEmpty {
                face.days = snapshot.daily.prefix(4).map {
                    SquareWeatherDay(label: $0.label, cond: $0.cond,
                                     lowC: $0.lowC, highC: $0.highC)
                }
            }
            if !snapshot.hourly.isEmpty {
                face.hours = snapshot.hourly.prefix(SquareWeatherCanvas.hourRowCount).map {
                    SquareWeatherHour(label: $0.hourLabel, cond: $0.cond, tempC: $0.tempC)
                }
            }
            return face
        }
        face.cond = weatherCond
        face.condition = SquareWeatherFace.conditionName(weatherCond)
        face.tempC = weatherTempC
        face.feelsC = weatherFeelsC
        face.highC = weatherHighC
        face.lowC = weatherLowC
        // 「今天」那一行跟着一起改：区间条是按整组最低/最高同一把尺子折算的，
        // 大卡和首行不一致时看不出条子错位，改数据时得能同时盯住两处。
        if !face.days.isEmpty {
            var days = face.days
            days[0].cond = weatherCond
            days[0].lowC = weatherLowC
            days[0].highC = weatherHighC
            face.days = days
        }
        return face
    }

    /// 弹层：点行出现、拖横条实时改、点遮罩关闭，和固件 `settings_popup_open` 一致。
    func openPopup(_ kind: SquareSettingsPopup) {
        settings.popup = kind
    }

    /// 百分比按该项区间折算成实际值：亮度 5~100（%）、弹窗停留 1~30（秒）。
    func dragPopup(_ percent: Double) {
        guard let kind = settings.popup else { return }
        let ratio = max(0, min(1, percent / 100))
        let lo = Double(kind.range.lowerBound)
        let hi = Double(kind.range.upperBound)
        let amount = Int((lo + (hi - lo) * ratio).rounded())
        if kind == .brightness { settings.brightness = amount } else { settings.noticeSeconds = amount }
    }

    func closePopup() {
        settings.popup = nil
    }
}

// MARK: - 页签

private struct SimulatorPageChip: View {
    let page: SimulatorPage
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: page.systemImage)
                    .font(.system(size: 12, weight: .medium))
                Text(page.title)
                    .font(.footnote.weight(isSelected ? .semibold : .regular))
            }
            .foregroundStyle(isSelected ? Moto.ink : Moto.inkSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(isSelected ? Moto.raised : Color.clear))
            .overlay(Capsule().strokeBorder(isSelected ? Moto.ink.opacity(0.7) : Color.white.opacity(0.10),
                                            lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(MotoPressableStyle())
        .accessibilityIdentifier("sim-page-\(page.rawValue)")
    }
}

// MARK: - 滑杆行（各页共用）

private struct SimulatorSliderRow: View {
    let title: String
    let value: String
    @Binding var slider: Double
    var range: ClosedRange<Double>
    var step: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline).foregroundStyle(Moto.ink)
                Spacer()
                Text(value).font(.subheadline).foregroundStyle(Moto.inkSecondary)
                    .monospacedDigit()
            }
            if let step {
                Slider(value: $slider, in: range, step: step).tint(Moto.ink)
            } else {
                Slider(value: $slider, in: range).tint(Moto.ink)
            }
        }
        .accessibilityLabel(title)
    }
}

// MARK: - 各页数据控件

private struct SimulatorNavRows: View {
    @ObservedObject var model: AppModel
    @ObservedObject var sim: DisplaySimulatorState

    var body: some View {
        Section {
            Picker("导航画面", selection: Binding(
                get: { sim.navDemoScene },
                set: {
                    sim.navDemoScene = $0
                    if $0, !model.isNavigationActive { model.startDemoNavigation() }
                }
            )) {
                Text("镜像手机当前画面").tag(false)
                Text("演示导航画面").tag(true)
            }
            .pickerStyle(.segmented)
            .font(.caption)
            .accessibilityIdentifier("sim-nav-source")
            Picker("屏内主题", selection: Binding(
                get: { sim.navTheme },
                set: { sim.navTheme = $0 }
            )) {
                Text("跟随手机").tag(FaceTheme?.none)
                ForEach(FaceTheme.allCases) { theme in
                    Text(theme.title).tag(FaceTheme?.some(theme))
                }
            }
            .font(.subheadline)
            .accessibilityIdentifier("sim-nav-theme")
            HStack {
                Text(model.isNavigationActive ? "导航进行中" : "当前无导航")
                    .font(.subheadline)
                    .foregroundStyle(Moto.ink)
                Spacer()
                Button(model.isNavigationActive ? "停止导航" : "演示导航") {
                    if model.isNavigationActive {
                        model.stopNavigation()
                    } else {
                        model.startDemoNavigation()
                    }
                }
                .font(.subheadline)
                .accessibilityIdentifier("sim-demo-navigation")
            }
            Toggle("改看等待导航页", isOn: Binding(
                get: { sim.page == .waiting },
                set: { sim.select($0 ? .waiting : .navigation) }
            )).font(.subheadline)
        } header: {
            Text("导航")
        } footer: {
            Text("「演示导航画面」直接跑手机那套演示算路，屏上就是真机收到的那一屏；主题只换屏内画布，不改下发给方屏的主题设置。「等待导航连接」是固件在导航页已开、但还没收到导航数据时画的那一屏。")
        }
    }
}

private struct SimulatorSpeedRows: View {
    @ObservedObject var sim: DisplaySimulatorState

    var body: some View {
        Section {
            SimulatorSliderRow(title: "车速", value: "\(Int(sim.speedKPH.rounded())) km/h",
                               slider: Binding(get: { sim.speedKPH }, set: { sim.speedKPH = $0 }),
                               range: 0 ... 240)
            SimulatorSliderRow(title: "转速", value: "\(sim.rpm) rpm",
                               slider: Binding(get: { sim.rpmSlider }, set: { sim.rpmSlider = $0 }),
                               range: 0 ... 8_000, step: 100)
            SimulatorSliderRow(title: "冷却液", value: "\(sim.coolantC)°C",
                               slider: Binding(get: { sim.coolantSlider },
                                               set: { sim.coolantSlider = $0 }),
                               range: 40 ... 130, step: 1)
            SimulatorSliderRow(title: "电压", value: String(format: "%.1f V", sim.batteryV),
                               slider: Binding(get: { sim.batteryV }, set: { sim.batteryV = $0 }),
                               range: 11.0 ... 14.8)
            Picker("挡位", selection: Binding(get: { sim.gear }, set: { sim.gear = $0 })) {
                ForEach(["N", "1", "2", "3", "4", "5", "6"], id: \.self) { Text($0).tag($0) }
            }
            .font(.subheadline)
            Picker("驾驶模式", selection: Binding(get: { sim.mode }, set: { sim.mode = $0 })) {
                ForEach(["SPORT", "TOUR", "RAIN", "ECO"], id: \.self) { Text($0).tag($0) }
            }
            .font(.subheadline)
            TextField("环境温度", text: Binding(get: { sim.tempText }, set: { sim.tempText = $0 }))
                .font(.subheadline)
        } header: {
            Text("车速页数据")
        } footer: {
            Text("固件在没接到 OBD 时会按车速推算转速与挡位；这里给的是 OBD 真值，用来检查有真值时的排版。")
        }
    }
}

private struct SimulatorMusicRows: View {
    @ObservedObject var sim: DisplaySimulatorState

    var body: some View {
        Section {
            TextField("曲名", text: Binding(get: { sim.track }, set: { sim.track = $0 }))
                .font(.subheadline)
            TextField("歌手", text: Binding(get: { sim.artist }, set: { sim.artist = $0 }))
                .font(.subheadline)
            SimulatorSliderRow(title: "歌词相位",
                               value: String(format: "%.1f s", sim.phase),
                               slider: Binding(get: { sim.phase }, set: { sim.phase = $0 }),
                               range: 0 ... SquareMusicFace.cycle * 2)
        } header: {
            Text("音乐页数据")
        } footer: {
            Text("歌词是稿内那七句《起风了》，拖相位能逐格看过进出场的错位与虚位槽。")
        }
    }
}

private struct SimulatorAttitudeRows: View {
    @ObservedObject var sim: DisplaySimulatorState

    var body: some View {
        Section {
            SimulatorSliderRow(title: "横滚", value: String(format: "%.1f°", sim.rollDeg),
                               slider: Binding(get: { sim.rollDeg }, set: { sim.rollDeg = $0 }),
                               range: -60 ... 60)
            SimulatorSliderRow(title: "俯仰", value: String(format: "%.1f°", sim.pitchDeg),
                               slider: Binding(get: { sim.pitchDeg }, set: { sim.pitchDeg = $0 }),
                               range: -20 ... 20)
            SimulatorSliderRow(title: "爬升率",
                               value: String(format: "%.1f m/min", sim.vsiMPerMin),
                               slider: Binding(get: { sim.vsiMPerMin }, set: { sim.vsiMPerMin = $0 }),
                               range: -30 ... 30)
            SimulatorSliderRow(title: "海拔", value: "\(sim.altitudeM) m",
                               slider: Binding(get: { sim.altitudeSlider },
                                               set: { sim.altitudeSlider = $0 }),
                               range: -300 ... 6_000, step: 1)
            Toggle("有定位", isOn: Binding(
                get: { sim.hasFix },
                set: {
                    sim.hasFix = $0
                    sim.accuracyM = $0 ? (sim.accuracyM ?? 4) : nil
                }
            )).font(.subheadline)
            if sim.hasFix {
                SimulatorSliderRow(title: "定位精度",
                                   value: "±\(Int(sim.accuracySlider.rounded())) m",
                                   slider: Binding(get: { sim.accuracySlider },
                                                   set: { sim.accuracySlider = $0 }),
                                   range: 1 ... 40)
            }
        } header: {
            Text("姿态页数据（0x30）")
        } footer: {
            Text("iOS 取不到在轨卫星数，屏上那颗 GPS 显示的是定位精度 ±米，信号格按精度分四档——与固件端同一套口径。")
        }
    }
}

private struct SimulatorSettingsRows: View {
    @ObservedObject var sim: DisplaySimulatorState

    /// 开机画面的六种取值，与固件 `kBootLogoOptions` 同一批文案。
    private static let bootLogos = ["品牌", "Citroen 字标", "雪铁龙车标",
                                    "C5X 车模", "自定义", "镂空车模"]

    var body: some View {
        Section {
            if let popup = sim.settings.popup {
                SimulatorSliderRow(title: "拖动\(popup.title)",
                                   value: popup.text(sim.settings.popupAmount(popup)),
                                   slider: Binding(get: { sim.popupSlider },
                                                   set: { sim.popupSlider = $0 }),
                                   range: 0 ... 100, step: 1)
                Button("关闭弹层（等效点遮罩）") { sim.closePopup() }
                    .font(.subheadline)
            } else {
                Button("点「亮度显示」行") { sim.openPopup(.brightness) }
                    .font(.subheadline)
                Button("点「消息弹窗停留」行") { sim.openPopup(.noticeHold) }
                    .font(.subheadline)
            }
        } header: {
            Text("弹层（点行出现）")
        } footer: {
            Text("亮度、弹窗停留不在行内放细滑杆：480 方屏上划不准，改成点行弹出大横条，拖动时行内数值同步。横条按各自区间折算——亮度 5~100%，停留 1~30 秒。")
        }

        Section {
            Toggle("手机连接（顶栏右上）", isOn: Binding(
                get: { sim.settings.phoneLinked }, set: { sim.settings.phoneLinked = $0 }
            )).font(.subheadline)
            Toggle("高德导航投屏", isOn: Binding(
                get: { sim.settings.amapMirrorOn }, set: { sim.settings.amapMirrorOn = $0 }
            )).font(.subheadline)
            Toggle("导航建筑显影", isOn: Binding(
                get: { sim.settings.buildingsOn }, set: { sim.settings.buildingsOn = $0 }
            )).font(.subheadline)
            Toggle("极简地图", isOn: Binding(
                get: { sim.settings.mapMinimalOn }, set: { sim.settings.mapMinimalOn = $0 }
            )).font(.subheadline)
            Toggle("车辆信息（OBD 已连接）", isOn: Binding(
                get: { sim.settings.vehicleConnected }, set: { sim.settings.vehicleConnected = $0 }
            )).font(.subheadline)
            Picker("主题选择", selection: Binding(
                get: { sim.settings.themeText }, set: { sim.settings.themeText = $0 }
            )) {
                Text("经典夜").tag("经典夜")
                Text("MotoNav").tag("MotoNav")
            }
            .font(.subheadline)
            Picker("开机画面", selection: Binding(
                get: { sim.settings.bootLogoText }, set: { sim.settings.bootLogoText = $0 }
            )) {
                ForEach(Self.bootLogos, id: \.self) { Text($0).tag($0) }
            }
            .font(.subheadline)
            SimulatorSliderRow(title: "亮度显示", value: "\(sim.settings.brightness)%",
                               slider: Binding(get: { Double(sim.settings.brightness) },
                                               set: { sim.settings.brightness = Int($0.rounded()) }),
                               range: 5 ... 100, step: 1)
            SimulatorSliderRow(title: "消息弹窗停留",
                               value: "\(sim.settings.noticeSeconds) 秒",
                               slider: Binding(get: { Double(sim.settings.noticeSeconds) },
                                               set: { sim.settings.noticeSeconds = Int($0.rounded()) }),
                               range: 1 ... 30, step: 1)
        } header: {
            Text("三组九项")
        } footer: {
            Text("每个控件对应屏上设置页的一行：三个布尔项行尾是开关，主题/开机画面/车辆信息是右侧数值，亮度与停留时间走弹层，重启那行只给文案。顶栏右上显示真实连接态，不是版本号。")
        }
    }
}

private struct SimulatorNoticeRows: View {
    @ObservedObject var sim: DisplaySimulatorState

    var body: some View {
        Section {
            Picker("显示态", selection: Binding(
                get: { sim.noticeMode },
                set: { sim.noticeMode = $0 }
            )) {
                ForEach(SquareNotificationFace.Mode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .font(.caption)
            .accessibilityIdentifier("sim-notice-mode")
            SimulatorSliderRow(title: "通知条数", value: "\(sim.noticeCount) 条",
                               slider: Binding(get: { sim.noticeCountSlider },
                                               set: { sim.noticeCountSlider = $0 }),
                               range: 0 ... 4, step: 1)
            TextField("首条标题", text: Binding(
                get: { sim.noticeTitle }, set: { sim.noticeTitle = $0 }
            )).font(.subheadline)
            if sim.noticeMode == .banner {
                Toggle("时长条自动倒数", isOn: Binding(
                    get: { sim.noticeCountdown }, set: { sim.noticeCountdown = $0 }
                )).font(.subheadline)
                if !sim.noticeCountdown {
                    SimulatorSliderRow(title: "剩余停留",
                                       value: "\(Int((sim.noticeHold * 100).rounded()))%",
                                       slider: Binding(get: { sim.noticeHold },
                                                       set: { sim.noticeHold = $0 }),
                                       range: 0 ... 1)
                }
            }
        } header: {
            Text("消息通知")
        } footer: {
            Text("「下拉汇总」是顶部拉下来的玻璃面板：卡片 448×84、94 一格，第四张只露上半截暗示还能往下拉。「到达瞬间」是通知进来时压在页面上方的横幅，底部细条是剩余停留时长（固件默认 5 秒，手机端「联动设置 → 消息弹窗停留」可改）。真机上图标那块砖是手机推过来的应用图标，模拟里没有那条管线，用系统符号顶位。")
        }
    }
}

private struct SimulatorWaitingRows: View {
    @ObservedObject var sim: DisplaySimulatorState

    var body: some View {
        Section {
            TextField("主标题", text: Binding(
                get: { sim.waitingTitle }, set: { sim.waitingTitle = $0 }
            )).font(.subheadline)
            TextField("副标题", text: Binding(
                get: { sim.waitingHint }, set: { sim.waitingHint = $0 }
            )).font(.subheadline)
            SimulatorSliderRow(title: "动画相位", value: String(format: "%.1f s", sim.phase),
                               slider: Binding(get: { sim.phase }, set: { sim.phase = $0 }),
                               range: 0 ... 8)
        } header: {
            Text("等待页")
        } footer: {
            Text("逐字波动 1.7s 一轮、相邻字延后 0.16s；三层呼吸环 3.6s 一轮、依次延后 0/0.6/1.2s。关掉动效后相位由这条滑杆控制。")
        }
    }
}

private struct SimulatorWeatherRows: View {
    @ObservedObject var model: AppModel
    @ObservedObject var sim: DisplaySimulatorState

    var body: some View {
        Section {
            Picker("数据来源", selection: Binding(
                get: { sim.weatherUseLive },
                set: { sim.weatherUseLive = $0 }
            )) {
                Text("稿面演示数值").tag(false)
                Text("手机实况").tag(true)
            }
            .pickerStyle(.segmented)
            .font(.caption)
            .accessibilityIdentifier("sim-weather-source")
            if sim.weatherUseLive {
                HStack {
                    Text(model.weatherSnapshot.map { "已取到 \($0.city) 的天气" }
                         ?? "还没取到天气")
                        .font(.subheadline)
                        .foregroundStyle(Moto.ink)
                    Spacer()
                    Button("重新获取") { model.refreshWeather() }
                        .font(.subheadline)
                        .accessibilityIdentifier("sim-weather-refresh")
                }
            } else {
                Picker("天气档位", selection: Binding(
                    get: { sim.weatherCond }, set: { sim.weatherCond = $0 }
                )) {
                    ForEach([0, 1, 2, 3, 4, 5, 6], id: \.self) { code in
                        Text(SquareWeatherFace.conditionName(code)).tag(code)
                    }
                }
                .font(.subheadline)
                .accessibilityIdentifier("sim-weather-cond")
                weatherSlider("当前温度", range: -20 ... 45, binding: $sim.weatherTempC)
                weatherSlider("体感温度", range: -25 ... 45, binding: $sim.weatherFeelsC)
                weatherSlider("当日最高", range: -10 ... 45, binding: $sim.weatherHighC)
                weatherSlider("当日最低", range: -25 ... 40, binding: $sim.weatherLowC)
            }
            Toggle("展开逐时弹层", isOn: Binding(
                get: { sim.weatherPopup }, set: { sim.weatherPopup = $0 }
            )).font(.subheadline)
            .accessibilityIdentifier("sim-weather-popup")
            SimulatorSliderRow(title: "「当前」所在格",
                               value: "\(sim.weatherNowIndex + 1) / \(SquareWeatherCanvas.hourRowCount)",
                               slider: Binding(
                                   get: { Double(sim.weatherNowIndex) },
                                   set: { sim.weatherNowIndex = Int($0.rounded()) }
                               ),
                               range: 0 ... Double(SquareWeatherCanvas.hourRowCount - 1),
                               step: 1)
        } header: {
            Text("天气")
        } footer: {
            Text("版面取自桌面「乐鑫-天气页面设计」：大卡 448×196（88pt 温度 + 状况 + 体感/最高/最低 + 118 手绘图标），下面 448×170 是四日预报，温度区间条按整组最低~最高同一把尺子折算。「展开逐时弹层」就是真机上点大卡那一下：384×384 玻璃层压在全页糊 6px 的底上。0x26 只带实况（天气码/当前/体感/当日高低/城市），四日与逐时是高德给手机侧的，只在这台手机上排、不下发方屏——设备端因此只画「今天」一行，大卡点击是收起回入口图标，不会弹这个空壳。")
        }
    }

    /// 温度滑杆。`SimulatorSliderRow` 只吃 Double，整数在这层收口。
    private func weatherSlider(_ title: String, range: ClosedRange<Double>,
                               binding: Binding<Int>) -> some View {
        SimulatorSliderRow(title: title, value: "\(binding.wrappedValue)°",
                           slider: Binding(get: { Double(binding.wrappedValue) },
                                           set: { binding.wrappedValue = Int($0.rounded()) }),
                           range: range, step: 1)
    }
}
