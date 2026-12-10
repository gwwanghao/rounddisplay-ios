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
struct LiveDeviceStage: View {
    @ObservedObject var model: AppModel
    var interactive = true

    @State private var face: RoundFace?

    var body: some View {
        ZStack {
            if let face {
                DeviceStage(face: face, interactive: interactive)
            }
            if face == nil {
                ProgressView()
                    .tint(Moto.inkSecondary)
                    .accessibilityLabel("正在加载圆屏预览")
            }
        }
        .task {
            face = RoundFace.current(for: model)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { break }
                face = RoundFace.current(for: model)
            }
        }
    }
}

/// The display: live model, connection control, and its own settings.
struct DeviceDetailView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List {
            Section {
                LiveDeviceStage(model: model)
                    .frame(height: 210)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 8) {
                        StatusLamp(color: model.deviceStatusColor, isLive: model.deviceIsBusy)
                        Text(model.deviceStatusText)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Moto.inkSecondary)
                    }
                    Text(model.deviceName)
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(Moto.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(model.deviceDetailText)
                        .font(.body)
                        .foregroundStyle(Moto.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)
                    connectionButton
                }
                .padding(.vertical, 6)
            }

            Section {
                NavigationLink {
                    DisplayPagesView(model: model)
                } label: {
                    settingsLabel("首页展示项", systemImage: "square.stack", value: visiblePagesSummary)
                }
                .accessibilityIdentifier("display-page-settings")
            } header: {
                Text("圆屏设置")
            }

            if model.deviceReady {
                Section("连接信息") {
                    LabeledContent("蓝牙协议", value: model.device.negotiatedProtocol)
                }
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("我的圆屏")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("device-details-sheet")
    }

    private var connectionButton: some View {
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

    private var visiblePagesSummary: String {
        let visible = model.displayPages.order.filter { !model.displayPages.hidden.contains($0) }
        return "\(visible.count + 1) 页"
    }
}

/// Order and visibility of the roundDisplay's pages.
struct DisplayPagesView: View {
    @ObservedObject var model: AppModel
    /// 默认非编辑态，行内入口可直接点击；点右上角「编辑」再拖动排序。
    @State private var editMode: EditMode = .inactive

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("圆屏亮度", value: "\(model.displayBrightness)%")
                    Slider(value: Binding(
                        get: { Double(model.displayBrightness) },
                        set: { model.setDisplayBrightness(Int($0.rounded())) }
                    ), in: 1...100, step: 1)
                    .tint(Moto.ink)
                    .accessibilityLabel("圆屏亮度")
                    .accessibilityValue("\(model.displayBrightness)%")
                }
            } footer: {
                if !model.deviceReady {
                    Text("连接圆屏后自动应用。")
                } else if !model.device.supportsDisplaySettings {
                    Text("更新圆屏固件后可调节亮度、车速页面和开机画面。")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("显示车速门槛",
                                   value: "\(model.speedShowThreshold) km/h")
                    Slider(value: Binding(
                        get: { Double(model.speedShowThreshold) },
                        set: { model.setSpeedShowThreshold(Int($0.rounded())) }
                    ), in: 5...60, step: 5)
                    .tint(Moto.ink)
                    .accessibilityLabel("显示车速门槛")
                }
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("变色门槛",
                                   value: "\(model.speedColorThreshold) km/h")
                    Slider(value: Binding(
                        get: { Double(model.speedColorThreshold) },
                        set: { model.setSpeedColorThreshold(Int($0.rounded())) }
                    ), in: 15...160, step: 5)
                    .tint(Moto.ink)
                    .accessibilityLabel("变色门槛")
                }
                ColorPicker("车速颜色", selection: Binding(
                    get: { Color(hexRGB: model.speedColorHex) },
                    set: { model.setSpeedColorHex($0.rgbHex ?? 0xC2453C) }
                ), supportsOpacity: false)
            } header: {
                Text("车速页显示")
            } footer: {
                Text("低于显示门槛时居中显示当前时间，达到后显示车速；车速达到变色门槛后数字换成所选颜色。需更新圆屏固件。")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("消息弹窗停留",
                                   value: "\(model.noticeHoldSeconds) 秒")
                    Slider(value: Binding(
                        get: { Double(model.noticeHoldSeconds) },
                        set: { model.setNoticeHoldSeconds(Int($0.rounded())) }
                    ), in: 2...20, step: 1)
                    .tint(Moto.ink)
                    .accessibilityLabel("消息弹窗停留时长")
                }
                if model.recentNotices.isEmpty {
                    LabeledContent("本次启动转发的消息", value: "暂无")
                } else {
                    ForEach(model.recentNotices) { item in
                        noticeRow(item)
                    }
                }
                Button(role: .destructive, action: model.clearDeviceNotices) {
                    HStack(spacing: 8) {
                        Image(systemName: "trash")
                        Text("删除圆屏弹窗与历史")
                    }
                }
                .disabled(!model.deviceReady)
                .accessibilityIdentifier("notice-clear-device")
            } header: {
                Text("消息弹窗")
            } footer: {
                Text(noticeHoldFooter)
            }

            Section {
                Toggle("按时段自动调暗", isOn: Binding(
                    get: { model.nightDimEnabled },
                    set: { model.setNightDimEnabled($0) }
                ))
                if model.nightDimEnabled {
                    DatePicker(
                        "开始时间",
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
                        "结束时间",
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
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("夜间亮度", value: "\(model.nightBrightness)%")
                        Slider(value: Binding(
                            get: { Double(model.nightBrightness) },
                            set: { model.setNightBrightness(Int($0.rounded())) }
                        ), in: 1...100, step: 1)
                        .tint(Moto.ink)
                        .accessibilityLabel("夜间亮度")
                        .accessibilityValue("\(model.nightBrightness)%")
                    }
                }
            } header: {
                Text("时段调暗")
            } footer: {
                if model.nightDimEnabled {
                    Text(model.isNightWindowActive
                         ? "当前处于夜间时段，圆屏正以 \(model.nightBrightness)% 亮度运行。"
                         : "每天 \(timeText(model.nightStartMinutes)) 至 \(timeText(model.nightEndMinutes)) 自动切到夜间亮度。")
                } else {
                    Text("开启后，夜间时段自动把圆屏调到更低亮度，白天恢复正常。")
                }
            }

            Section {
                HStack(spacing: 14) {
                    HomeRowIcon(asset: "HomeIconNav")
                    Text("导航")
                        .foregroundStyle(Moto.ink)
                    Spacer(minLength: 8)
                    Text("默认首页")
                        .font(.subheadline)
                        .foregroundStyle(Moto.inkSecondary)
                }
                ForEach(model.displayPages.order.filter { !RoundDisplayPages.retiredPages.contains($0) }) { page in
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
            } header: {
                Text("首页展示项")
            } footer: {
                Text("导航固定在最前，是圆屏默认首页；开启的项目会按顺序出现在圆屏首页，连接圆屏后左右滑动切换。点右上角「编辑」后可上下拖动调整顺序，排序会同步到圆屏。")
            }

            Section {
                Picker("开机画面", selection: Binding(
                    get: { model.displayBootLogo },
                    set: { model.setDisplayBootLogo($0) }
                )) {
                    Text("roundDisplay 品牌").tag(0)
                    Text("Citroën 字标").tag(1)
                    Text("雪铁龙车标").tag(2)
                    Text("C5X 车模").tag(4)
                }
                .pickerStyle(.menu)
            } header: {
                Text("圆屏开机画面")
            } footer: {
                Text("下次开机时显示所选画面。")
            }

            if !model.deviceReady {
                Section { Text("连接圆屏后自动同步。").foregroundStyle(Moto.inkSecondary) }
            } else if !model.device.supportsDisplayPageOrder {
                Section { Text("请更新圆屏固件以同步页面设置。").foregroundStyle(Moto.inkSecondary) }
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("首页展示项")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .environment(\.editMode, $editMode)
    }

    private var noticeHoldFooter: String {
        if model.deviceReady && !model.device.supportsNoticeHold {
            return "需更新圆屏固件后才能自定义停留时长。"
        }
        return "圆屏通知页只保留最近几条，且不支持按条删除：左滑只能删掉手机上的记录，"
            + "要让圆屏立即消失请用下面的删除按钮。在圆屏上点一下横幅，或上滑、左右滑动，"
            + "同样可以提前删除。"
    }

    /// 一条已转发给圆屏的消息：左滑删除本地记录。
    private func noticeRow(_ item: PhoneNoticeItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(item.app.isEmpty ? item.kindTitle : item.app)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Moto.inkSecondary)
                Text(item.kindTitle)
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Moto.ink.opacity(0.08), in: Capsule())
                    .foregroundStyle(Moto.inkSecondary)
                Spacer(minLength: 8)
                Text(item.date, style: .time)
                    .font(.caption2)
                    .foregroundStyle(Moto.inkTertiary)
            }
            Text(item.headline)
                .font(.subheadline)
                .foregroundStyle(Moto.ink)
                .lineLimit(1)
            if let detail = item.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Moto.inkSecondary)
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notice-row-\(item.id)")
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                model.deleteNotice(item)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func visibleBinding(_ page: RoundDisplayPage) -> Binding<Bool> {
        Binding(
            get: { !model.displayPages.hidden.contains(page) },
            set: { model.setDisplayPage(page, visible: $0) }
        )
    }

    /// "22:05" style rendering for the night-window footer.
    private func timeText(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}

extension RoundDisplayPage {
    /// Leading mark asset for the 首页展示项 list (black template image).
    var assetName: String {
        switch self {
        case .speed: return "HomeIconSpeed"
        case .music: return "HomeIconMusic"
        case .carousel: return ""
        }
    }

    /// 没有对应位图资源时改用的 SF Symbol（照片轮播）。
    var systemImageName: String {
        switch self {
        case .speed: return "speedometer"
        case .music: return "music.note"
        case .carousel: return "photo.stack"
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

func settingsLabel(_ title: String, systemImage: String, value: String? = nil) -> some View {
    HStack(spacing: 14) {
        MotoRowIcon(systemImage: systemImage)
        Text(title).foregroundStyle(Moto.ink)
        Spacer(minLength: 8)
        if let value {
            Text(value)
                .foregroundStyle(Moto.inkSecondary)
                .lineLimit(1)
        }
    }
}

// MARK: - Round-display previews

/// A miniature of the round-face theme: the real `RoundFaceCanvas` rendering
/// of design screen S2 (right turn 300 m), scaled down, so the phone previews
/// exactly what the round face draws. 首页主题选择卡也复用这张预览。
struct ClassicFacePreview: View {
    let theme: FaceTheme
    /// 缩略边长；主题选择卡里用 76pt 小图，其他位置保持 100pt。
    var side: CGFloat = 100

    private var face: RoundFace {
        var ride = RoundFace.Ride(
            status: .navigating,
            maneuverSymbol: "arrow.turn.up.right",
            distanceValue: "300",
            distanceUnit: "m",
            progressPermille: 886,
            route: [],
            traffic: "preview"
        )
        ride.speedLimitKPH = 60
        ride.speedKPH = 45
        ride.lanes = [1, 3, 3, 3, 5]
        ride.laneLit = [false, true, true, true, false]
        ride.zoneActive = true
        ride.zoneAverageKPH = 58
        ride.zoneLimitKPH = 60
        ride.zoneProgressPermille = 620
        // 墨黑 S2 / 雾白 S4 both draw the right elbow matching the turn icon.
        ride.demoState = theme == .mist ? 3 : 1
        return RoundFace(content: .ride(ride), theme: theme)
    }

    var body: some View {
        RoundFaceCanvas(face: face)
            .frame(width: 466, height: 466)
            .scaleEffect(side / 466.0)
            .frame(width: side, height: side)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Moto.hairline, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// A miniature of the 车速 page for the selected theme.
private struct SpeedFacePreview: View {
    let theme: FaceTheme

    var body: some View {
        SpeedFaceView(theme: theme, speedKPH: 45)
            .scaleEffect(100.0 / 466.0)
            .frame(width: 100, height: 100)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Moto.hairline, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// A miniature of the roundDisplay's boot screen.
private struct BootLogoPreview: View {
    let logo: Int

    var body: some View {
        ZStack {
            Circle().fill(Color.black)
            if logo == 0 {
                Text("roundDisplay")
                    .font(.system(size: 18, weight: .heavy))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .foregroundColor(.white)
            } else if logo == 1 {
                Text("CITROEN")
                    .font(.system(size: 18, weight: .heavy))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .foregroundColor(.white)
            } else if logo == 2 {
                Image("CitroenMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 48, height: 43)
            } else {
                Image("C5XCar")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 142, height: 70)
            }
        }
        .frame(width: 200, height: 200)
        .scaleEffect(100.0 / 200.0)
        .frame(width: 100, height: 100)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Moto.hairline, lineWidth: 1))
        .animation(.easeInOut(duration: 0.25), value: logo)
        .accessibilityHidden(true)
    }
}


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
