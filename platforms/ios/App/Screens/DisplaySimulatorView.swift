import SwiftUI

/// 「固件模拟」：不连方屏，也在手机上验固件的页面逻辑。
///
/// 外壳用 `ESP-Mosaico_3D` 那套官方整机建模（和首页 hero、我的方屏同一份几何），
/// 屏内画面直接复用固件那几页画布（`SquarePanelNative`），所以这里看到的排版就是
/// 设备端会画出来的排版。数据全是预制的：车速/转速/挡位、歌曲与歌词相位、
/// 俯仰横滚海拔定位精度、设置页五项，都能在下面改，改完立刻反映到屏上。
///
/// 页面切换：默认「屏上滑动切页」（左右划屏切页，和真机一致）；切成「拖动转体」
/// 后拖动归 3D 外壳，可以从各角度检查外形与丝印，此时用下面的页签切页。
struct DisplaySimulatorView: View {
    @ObservedObject var model: AppModel
    @StateObject private var sim = DisplaySimulatorState()
    @State private var navFace: RoundFace?
    @AppStorage(MosaicoShellColor.defaultsKey) private var shellRaw = MosaicoShellColor.black.rawValue

    /// 手势归属：false = 左右划屏切页（默认），true = 拖动旋转 3D 外壳。
    @State private var dragToRotate = false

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
            // 导航页没有预制数据：直接把手机当前画面搬上来，开演示导航就能看到
            // 真机收到的那一屏。首帧还没算出来时先按等待页顶一帧。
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
            return .settings(sim.settings)
        case .waiting:
            return .waiting(SquareWaitingFace(title: sim.waitingTitle,
                                              hint: sim.waitingHint,
                                              clock: sim.phase))
        }
    }

    private var stage: some View {
        Group {
            if dragToRotate { shell } else { shell.gesture(swipe) }
        }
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
                interactive: dragToRotate,
                animated: true,
                isDark: true,
                paintInterval: sim.animate ? 0.2 : 0.6,
                stageLabel: "固件模拟"
            )
            pageStrip
        }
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
                Picker("滑动方向", selection: $dragToRotate) {
                    Text("屏上滑动切页").tag(false)
                    Text("拖动旋转外壳").tag(true)
                }
                .pickerStyle(.segmented)
                .font(.caption)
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
                Text(sim.page == .navigation
                     ? "导航页显示手机当前的真实画面：开「演示导航」或直接发起导航，回到这里就能看到。"
                     : "屏内画布与固件同源，改下面数值即刻反映到屏上。")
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
        case .waiting: SimulatorWaitingRows(sim: sim)
        }
    }

    /// 心跳：250ms 推一次相位（只有歌词/等待页需要），1s 走一次时钟、自动换页
    /// 与导航画面。和 LiveDeviceStage 同一套做法（.task + 循环 + 只在变化时赋值）。
    private func pump() async {
        navFace = RoundFace.current(for: model)
        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { break }
            tick += 1
            if sim.animate, sim.page.needsMotion { sim.phase += 0.25 }
            guard tick % 4 == 0 else { continue }
            MainWatchdog.count(4)
            sim.tickClock()
            if sim.animate, sim.autoCycle { sim.step(1) }
            if sim.page == .navigation {
                let next = RoundFace.current(for: model)
                if next != navFace { navFace = next }
            }
        }
    }
}

// MARK: - 页面枚举

enum SimulatorPage: Int, CaseIterable, Identifiable {
    /// 顺序照固件的页序：可拖动的导航/车速/音乐在前，追加页（姿态、设置、等待）
    /// 固定在后。
    case navigation, speed, music, attitude, settings, waiting

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .navigation: return "导航"
        case .speed: return "车速"
        case .music: return "音乐"
        case .attitude: return "车辆姿态"
        case .settings: return "设置"
        case .waiting: return "等待导航"
        }
    }

    var systemImage: String {
        switch self {
        case .navigation: return "arrow.turn.up.right"
        case .speed: return "speedometer"
        case .music: return "music.note"
        case .attitude: return "level"
        case .settings: return "gearshape"
        case .waiting: return "antenna.radiowaves.left.and.right"
        }
    }

    /// 需要 4Hz 相位推进的页面（歌词、等待环）。
    var needsMotion: Bool { self == .music || self == .waiting }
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

    // 设置页（mosaico_settings 的五个回调项）
    @Published var settings = SquareSettingsFace()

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

    var popupSlider: Double {
        get { Double(settings.popupPercent) }
        set { dragPopup(Int(newValue.rounded())) }
    }

    /// 弹层：点行出现、拖横条实时改、点遮罩关闭，和 `mosaico_settings` 一致。
    func openPopup(_ kind: SquareSettingsPopup) {
        settings.popup = kind
        settings.popupValue = kind == .volume ? settings.volume : settings.brightness
    }

    func dragPopup(_ percent: Int) {
        guard let kind = settings.popup else { return }
        let clamped = max(0, min(100, percent))
        settings.popupValue = clamped
        if kind == .volume { settings.volume = clamped } else { settings.brightness = clamped }
    }

    func closePopup() {
        settings.popup = nil
        settings.popupValue = nil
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
            Text("「等待导航连接」是固件在导航页已开、但还没收到导航数据时画的那一屏。设备侧自动切，这里手动选它检查排版。")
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

    var body: some View {
        Section {
            if let popup = sim.settings.popup {
                SimulatorSliderRow(title: "拖动\(popup.title)",
                                   value: "\(sim.settings.popupPercent)%",
                                   slider: Binding(get: { sim.popupSlider },
                                                   set: { sim.popupSlider = $0 }),
                                   range: 0 ... 100, step: 1)
                Button("关闭弹层（等效点遮罩）") { sim.closePopup() }
                    .font(.subheadline)
            } else {
                Button("点「屏幕亮度」行") { sim.openPopup(.brightness) }
                    .font(.subheadline)
                Button("点「提示音量」行") { sim.openPopup(.volume) }
                    .font(.subheadline)
            }
        } header: {
            Text("弹层（点行出现）")
        } footer: {
            Text("亮度/音量不在行内放细滑杆：480 方屏上划不准，改成点行弹出大横条，拖动时行内百分比同步。")
        }

        Section {
            Toggle("蓝牙", isOn: Binding(
                get: { sim.settings.bluetoothOn }, set: { sim.settings.bluetoothOn = $0 }
            )).font(.subheadline)
            Toggle("定位服务", isOn: Binding(
                get: { sim.settings.locationOn }, set: { sim.settings.locationOn = $0 }
            )).font(.subheadline)
            LabeledContent("卫星数") {
                Stepper("\(sim.settings.satellites)", value: Binding(
                    get: { sim.settings.satellites }, set: { sim.settings.satellites = $0 }
                ), in: 0 ... 32)
            }
            Picker("单位制", selection: Binding(
                get: { sim.settings.units }, set: { sim.settings.units = $0 }
            )) {
                Text("km/h").tag("km/h")
                Text("mph").tag("mph")
            }
            .font(.subheadline)
            TextField("蓝牙名", text: Binding(
                get: { sim.settings.bluetoothName }, set: { sim.settings.bluetoothName = $0 }
            )).font(.subheadline)
            TextField("信号文案", text: Binding(
                get: { sim.settings.signalText }, set: { sim.settings.signalText = $0 }
            )).font(.subheadline)
            SimulatorSliderRow(title: "屏幕亮度", value: "\(sim.settings.brightness)%",
                               slider: Binding(get: { Double(sim.settings.brightness) },
                                               set: { sim.settings.brightness = Int($0.rounded()) }),
                               range: 0 ... 100, step: 1)
            SimulatorSliderRow(title: "提示音量", value: "\(sim.settings.volume)%",
                               slider: Binding(get: { Double(sim.settings.volume) },
                                               set: { sim.settings.volume = Int($0.rounded()) }),
                               range: 0 ... 100, step: 1)
        } header: {
            Text("开关与文案")
        } footer: {
            Text("定位关掉时屏上那颗绿点跟着消失，副标题保留最后一次的卫星数——和固件一致。")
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
