import SwiftUI
import UIKit

/// 「固件模拟」：不连方屏，也在手机上验固件的页面逻辑。
///
/// 外壳用 `ESP-Mosaico_3D` 那套官方整机建模（和首页 hero、我的方屏同一份几何），
/// 屏内画面直接复用固件那几页画布（`SquarePanelNative`），所以这里看到的排版就是
/// 设备端会画出来的排版。
///
/// 12-31（十四轮）这一页改了四件事：
///
/// 1. 屏下面那一摞数值控件整块删掉，改成每页自带脚本自演：车速/转速/挡位/水温、
///    歌词相位、姿态三轴、设置页的滚动与弹层、通知的横幅↔下拉、天气的逐时弹层，
///    全部按墙上时钟算出来，进页面就在动。只留页签和左右划屏——不点页签就没法
///    单独看某一页，那不算"设置项"。
/// 2. 心跳 250ms → 16ms，快照间隔 120ms → 16ms。旧写法每帧之间是 `phase += 0.25`
///    的一次跳变，4Hz 下看什么都是一卡一卡；现在相位取墙上时钟，屏内按 60Hz 走，
///    偶发掉帧之后画面回到当前时刻继续，不会累积错位。
/// 3. 设置页九项不再是 ScrollView（见 `SquareSettingsCanvas`），滚动由脚本演，
///    `ImageRenderer` 那张快照里才真看得到设置项。
/// 4. 导航页直接演「演示导航」那一屏：手机正在导航就镜像那一屏，没在导航就按固件
///    演示导航同一套字段自演（`demoState` 用画布里给主题缩略图留的固定路线与底图）。
///    这一页绝不替用户起导航会话——`isNavigationActive` 一真，ContentView 那条派生
///    路径就把栈顶换成骑行页，模拟页当场被打断。一级菜单里那颗「演示导航」按钮同时
///    删掉，要真起演示从首页小组件点。
struct DisplaySimulatorView: View {
    @ObservedObject var model: AppModel
    @StateObject private var sim = DisplaySimulatorState()
    @AppStorage(MosaicoShellColor.defaultsKey) private var shellRaw = MosaicoShellColor.black.rawValue

    /// 外壳快照的身份令牌。`SquarePanelFace` 只有 Equatable（内嵌数组多，不便
    /// 装箱成 AnyHashable），所以画面一变就自增一个版本号交给 panelID。
    @State private var panelRev = 0

    private var shellColor: MosaicoShellColor {
        MosaicoShellColor(rawValue: shellRaw) ?? .black
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            stage
            footnote
            Spacer(minLength: 0)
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
            // 导航画面由心跳按手机状态算好放进 sim.navFace：在导航就镜像那一屏，
            // 没在导航就是脚本演出来的演示导航那一屏。首帧还没算出来时顶一帧就绪页。
            if let navFace = sim.navFace { return .navigation(navFace) }
            return .navigation(RoundFace(content: .lifecycle(.ready)))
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
                // 十四轮-2：60Hz。真正决定刷不刷的是 `onChange(of: face)`——数值没变的
                // 页（静止、关掉脚本）一帧都不会重画，所以这个间隔不会变成固定开销。
                // 0.015 而不是 1/60：心跳是 16.67ms，卡着等长会让偶发提前到达的那一帧被
                // 节流掉、下一帧空一档，看起来就是抖。留出 1.7ms 余量，每拍都出画面。
                paintInterval: 0.015,
                stageLabel: "固件模拟",
                frontOnly: true
            )
            pageStrip
        }
        .gesture(swipe)
        .onChange(of: face) { _ in panelRev &+= 1 }
    }

    /// 左右划屏切页。横向位移超过 44pt 且明显比纵向长才算。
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

    private var footnote: some View {
        Text("左右划屏或点页签换页 · 屏内每页按预置脚本自己演，数值改不动了")
            .font(.footnote)
            .foregroundStyle(Moto.inkSecondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
    }

    // MARK: 心跳

    /// 60Hz 心跳。相位是"距今多少秒"，不是每帧累加，所以掉帧、切后台回来都不会错位。
    /// 真在导航时那一屏的镜像另有 10Hz 节流（见 `playNavigation`），脚本页每帧都算。
    /// 顶栏时钟每分钟才变一次字，60 tick（≈1s）查一遍。
    private func pump() async {
        let origin = sim.epoch
        sim.play(at: 0, model: model)
        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 16_667_000)
            guard !Task.isCancelled else { break }
            tick += 1
            sim.play(at: Date().timeIntervalSince(origin), model: model)
            if tick % 60 == 0 { sim.tickClock() }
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
}

// MARK: - 预置脚本

@MainActor
final class DisplaySimulatorState: ObservableObject {
    /// 心跳的时间原点（进页面那一刻），相位 = 现在 − 它。
    let epoch = Date()
    /// 这一页开始演的时刻，用来让每轮脚本都从第 0 秒起，切页不回卷时间轴。
    private var pageOrigin: Double = 0

    @Published var page: SimulatorPage = .navigation
    /// 秒。喂歌词、等待环、时长条，也喂下面这些脚本。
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
    let track = "起风了"
    let artist = "买辣椒也用券"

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
    @Published var noticeMode: SquareNotificationFace.Mode = .banner
    @Published var noticeHold = 0.72

    // 天气页（0x26 实况；四日与逐时只在手机侧，不下发）
    @Published var weatherPopup = false
    @Published var weatherNowIndex = 0
    @Published var weatherCond = 2
    let weatherTempC = 26
    let weatherFeelsC = 28
    let weatherHighC = 30
    let weatherLowC = 19

    // 导航页
    @Published var navFace: RoundFace?
    /// 上一次镜像实时导航屏的时刻（本页时间轴），用来做 10Hz 节流。
    private var lastMirror = -1.0

    // 等待页文案
    let waitingTitle = "等待导航连接"
    let waitingHint = "请在手机上发起导航"

    var index: Int { SimulatorPage.allCases.firstIndex(of: page) ?? 0 }

    func select(_ next: SimulatorPage) {
        guard page != next else { return }
        page = next
        pageOrigin = phase
        lastMirror = -1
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

    /// 一帧：把相位推到 `t` 秒，再把当前页的预置值按脚本算一遍。全是闭式（sin / 取模 /
    /// 平滑爬升），不做增量累加，所以掉帧、切页、切回来看到的都是确定的同一帧。
    func play(at t: Double, model: AppModel) {
        phase = t
        let x = max(0, t - pageOrigin)
        switch page {
        case .navigation: playNavigation(x, model: model)
        case .speed: playSpeed(x)
        case .music: break          // 歌词只看相位
        case .attitude: playAttitude(x)
        case .settings: playSettings(x)
        case .notifications: playNotice(x)
        case .waiting: break        // 呼吸环与逐字波动只看相位
        case .weather: playWeather(x)
        }
    }

    // MARK: 各页脚本

    /// 导航页：手机在导航就镜像那一屏，否则演「演示导航」的版面。
    private func playNavigation(_ t: Double, model: AppModel) {
        let next: RoundFace
        if model.isNavigationActive {
            // 镜像实时那一屏：NavCore 的快照本身约 4Hz 才变一次，而 RoundFace.current
            // 每次要把整条路线重新投影。60Hz 心跳下每帧算一份纯属浪费，10Hz 足够跟手。
            guard t - lastMirror >= 0.1 else { return }
            lastMirror = t
            next = RoundFace.current(for: model)
        } else {
            let theme = FaceTheme(rawValue: model.displayTheme) ?? .ink
            next = RoundFace(content: .ride(demoRide(t)),
                             theme: theme,
                             arc: RoundFace.arcStyle(for: model, theme: theme))
        }
        if next != navFace { navFace = next }
    }

    /// 四个连续路口。车道与推荐道按 `RoundFace.applyDemoGuidance` 同一套口径给
    /// （LaneTurn 原值 1 左转、3 直行、5 右转，推荐道下标 0/2/4），`demoState`
    /// 顺带给画布那条设计稿固定路线，四轮之后这一屏就不依赖实时算路了。
    private static let demoLegs: [(road: String, symbol: String, recommended: Int)] = [
        ("文一西路", "arrow.turn.up.left", 0),
        ("天目山路", "arrow.up", 2),
        ("紫金港路", "arrow.turn.up.right", 4),
        ("文一西路", "arrow.up", 2),
    ]

    /// 36s 一轮的演示导航：进度线性走满，路口每 9s 一个（米数往下读、到点换动作），
    /// 后 15s 压一段区间限速卡。
    private func demoRide(_ t: Double) -> RoundFace.Ride {
        let period = 36.0
        let x = t.truncatingRemainder(dividingBy: period)
        let totalM = 6_400.0
        let progress = x / period
        let legs = Self.demoLegs
        let leg = min(legs.count - 1, Int(x / 9))
        let current = legs[leg]
        let toManeuver = max(0.0, 300.0 - (x - Double(leg * 9)) * (300.0 / 9.0))

        var ride = RoundFace.Ride(status: .navigating,
                                  distanceValue: "\(Int(toManeuver.rounded()))",
                                  distanceUnit: "m",
                                  progressPermille: Int((progress * 1_000).rounded()),
                                  route: [],
                                  traffic: "畅通")
        ride.maneuverSymbol = current.symbol
        ride.demoState = leg
        ride.lanes = [1, 2, 3, 4, 5]
        ride.recommendedLane = current.recommended
        ride.laneLit = (0 ..< ride.lanes.count).map { $0 == current.recommended }
        ride.roadName = current.road
        ride.speedLimitKPH = 60
        ride.speedKPH = Int((42 + 14 * sin(x * 2 * .pi / 12) + 5 * sin(x * 2 * .pi / 3.7))
            .rounded())
        ride.remainingDistanceM = totalM * (1 - progress)
        ride.remainingDurationS = Int((1_080 * (1 - progress)).rounded())
        ride.totalDistanceM = totalM
        ride.headingDeg = (x * 12).truncatingRemainder(dividingBy: 360)
        // 红绿灯只在离路口 160m 内亮，14s 一轮（8s 红灯读秒、6s 绿灯）——和 BLE 侧
        // 推给方屏的相位公式相同，屏上读的数才和真机一致。
        if toManeuver <= 160 {
            let phase = Int(x * 1_000) % 14_000
            let isRed = phase < 8_000
            ride.signal = isRed ? .red : .green
            ride.signalCountdown = isRed ? max(1, (8_000 - phase + 999) / 1_000) : 0
        }
        if x >= 18 {
            let zone = min(1, (x - 18) / 15)
            ride.zoneActive = true
            ride.zoneLimitKPH = 60
            ride.zoneAverageKPH = Int((52 + 11 * zone).rounded())
            ride.zoneProgressPermille = Int((zone * 1_000).rounded())
        }
        return ride
    }

    /// 挡位区间（km/h 上限）：城市到郊区一圈约 41s，六个挡都能过到。
    private static let gearBands: [(max: Double, gear: String)] = [
        (22, "1"), (46, "2"), (78, "3"), (116, "4"), (160, "5"), (240, "6")
    ]

    /// 车速页：两段不同周期的正弦叠出加减速，转速在同一挡里随车速线性抬、
    /// 换挡那一下回落到 1500（台阶是真换挡观感，不是刷新不及时）。
    private func playSpeed(_ t: Double) {
        let raw = 62 + 44 * sin(t * 2 * .pi / 41) + 10 * sin(t * 2 * .pi / 9.3 + 0.8)
        let speed = max(0, min(SquareSpeedFace.maxValue, raw))
        speedKPH = speed
        let bands = Self.gearBands
        var idx = bands.count - 1
        for i in 0 ..< bands.count where speed <= bands[i].max {
            idx = i
            break
        }
        gear = bands[idx].gear
        let low = idx == 0 ? 0 : bands[idx - 1].max
        let within = max(0, min(1, (speed - low) / max(1, bands[idx].max - low)))
        rpm = Int((1_500 + 5_300 * within + 180 * sin(t * 2 * .pi / 1.6)).rounded())
        // 水温 96s 从 78 暖到 90（半周期余弦，起头不跳），电压跟着充电慢摆。
        coolantC = Int((78 + 12 * (0.5 - 0.5 * cos(t * 2 * .pi / 96))).rounded())
        batteryV = 13.5 + 0.6 * sin(t * 2 * .pi / 23)
        tempText = "\(23 + Int((2 * sin(t * 2 * .pi / 120)).rounded()))°C"
    }

    /// 姿态页：主摆动 ±13°（5.2s 一轮）叠一条 ±4° 的修正——单条正弦像钟摆，两条
    /// 不同周期的正弦叠起来才像连续压弯。海拔 52s 一涨一落 8m，导数正好 29 m/min，
    /// 落在协议给 vsi 的 ±30 里。
    private func playAttitude(_ t: Double) {
        rollDeg = 13.0 * sin(t * 2 * .pi / 5.2) + 4.0 * sin(t * 2 * .pi / 1.7 + 1.1)
        pitchDeg = 2.4 * sin(t * 2 * .pi / 8.6) + 1.1 * sin(t * 2 * .pi / 2.3 + 0.5)
        let w = t * 2 * .pi / 52
        altitudeM = Int((42 + 4 * sin(w)).rounded())
        vsiMPerMin = 4 * 2 * .pi / 52 * cos(w) * 60
        accuracyM = 3 + 2.5 * (0.5 + 0.5 * sin(t * 2 * .pi / 11))
        hasFix = true
    }

    /// 设置页（18s 一轮）：先把九项从顶滚到底、再滚回顶（十四轮-3 起列表是裁剪 +
    /// 位移，滚得到的幅度就是多出来的那 184px），然后演一次点行弹大横条、拖横条改
    /// 数値——亮度与弹窗停留隔轮换。
    private func playSettings(_ t: Double) {
        let x = t.truncatingRemainder(dividingBy: 18)
        let round = Int(t / 18)
        let scroll = max(0, min(1, Self.ramp(x, 0.4, 6.0) - Self.ramp(x, 7.5, 11.5)))
        settings.listScroll = SquareSettingsCanvas.scrollLimit * CGFloat(scroll)
        let kind: SquareSettingsPopup = round.isMultiple(of: 2) ? .brightness : .noticeHold
        // 弹层只在 12~17s 开着，这时候列表已经回到顶部，被遮住的正好是这一组。
        settings.popup = (x >= 12 && x < 17) ? kind : nil
        let bar = Self.ramp(x, 12.4, 16.6)
        if kind == .brightness {
            settings.brightness = Int((42 + 44 * bar).rounded())
        } else {
            settings.noticeSeconds = Int((3 + 9 * bar).rounded())
        }
    }

    /// 通知页（15.5s 一轮）：前 7.5s 是「到达瞬间」那条横幅（固件默认停留 5s，时长条
    /// 一轮轮倒数），后面 8s 看下拉汇总。两态不用手切就能各看一遍。
    private func playNotice(_ t: Double) {
        let x = t.truncatingRemainder(dividingBy: 15.5)
        noticeMode = x < 7.5 ? .banner : .sheet
        noticeHold = x < 7.5 ? max(0.02, 1 - x / 5) : 1
    }

    /// 天气页（24s 一轮）：前 12s 看大卡与四日，12~19s 展开逐时弹层（等效真机点大卡
    /// 那一下），"当前"那格每 1.5s 往后走一格；19s 收起。档位每 12s 换一个，七种手绘
    /// 图标轮着看完。温度是整度数，不做假平滑。
    private func playWeather(_ t: Double) {
        let x = t.truncatingRemainder(dividingBy: 24)
        let open = x >= 12 && x < 19
        if weatherPopup != open { weatherPopup = open }
        let rows = max(1, SquareWeatherCanvas.hourRowCount)
        if open {
            let step = min(rows - 1, Int((x - 12) / 1.5))
            if weatherNowIndex != step { weatherNowIndex = step }
        }
        let codes = [0, 1, 2, 4, 3, 5, 6]
        let cond = codes[Int(t / 12) % codes.count]
        if weatherCond != cond { weatherCond = cond }
    }

    /// 0→1 的平滑爬升（smoothstep）：起停都带缓入缓出。直线插值在 60Hz 下仍能看出
    /// "匀速蹦"，列表滚动和横条拖动都靠它收口。
    private static func ramp(_ x: Double, _ a: Double, _ b: Double) -> Double {
        guard b > a else { return x >= b ? 1 : 0 }
        let u = max(0, min(1, (x - a) / (b - a)))
        return u * u * (3 - 2 * u)
    }

    // MARK: 屏上那两屏的取值

    /// 屏上那一屏通知：横幅态必须有内容（"到达瞬间"就是来了一条），所以直接给稿面
    /// 那四条，首条是文案最长的一条，用来看截断与省略号。
    var notificationFace: SquareNotificationFace {
        var face = SquareNotificationFace()
        face.mode = noticeMode
        face.items = SquareNotificationFace.demo
        face.hold = noticeHold
        return face
    }

    /// 屏上那一屏天气：取到过手机实况就用 0x26 会下发的那批（四日/逐时跟着高德给
    /// 手机侧的数据走），否则用稿面那批预置数值。
    func weatherFace(from snapshot: RoundWeatherSnapshot?) -> SquareWeatherFace {
        var face = SquareWeatherFace()
        face.clockText = clockText
        face.hourlyOpen = weatherPopup
        face.nowIndex = weatherNowIndex
        if let snapshot = snapshot {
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
        // 大卡和首行不一致时看不出条子错位，两处必须同时改。
        if !face.days.isEmpty {
            var days = face.days
            days[0].cond = weatherCond
            days[0].lowC = weatherLowC
            days[0].highC = weatherHighC
            face.days = days
        }
        return face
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
