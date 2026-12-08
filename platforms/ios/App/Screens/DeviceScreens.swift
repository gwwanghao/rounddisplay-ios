import Foundation
import SwiftUI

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
        .task(id: model.displayNavStyle) {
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
                    settingsLabel("圆屏页面", systemImage: "square.stack", value: visiblePagesSummary)
                }
                .accessibilityIdentifier("display-page-settings")
                NavigationLink {
                    ActionCameraSettingsView(camera: model.actionCamera, device: model.device)
                } label: {
                    settingsLabel("运动相机", systemImage: "camera")
                }
                .accessibilityIdentifier("action-camera-settings")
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
    @State private var showBootImagePicker = false
    @State private var bootPickerSlot = 0
    @State private var bootPreviews: [UIImage?] = [BootSlotStore.preview(0), BootSlotStore.preview(1)]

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
                    Text("更新圆屏固件后可调节亮度和运动相机页面。")
                }
            }

            Section {
                calibrationSlider(
                    title: "旋转",
                    value: "\(String(format: "%+.1f", Double(model.displayCalibrationRotation) / 10))°",
                    binding: Binding(
                        get: { Double(model.displayCalibrationRotation) },
                        set: { model.setDisplayCalibrationRotation(Int($0.rounded())) }
                    ),
                    range: -100...100,
                    accessibilityValue: "\(model.displayCalibrationRotation / 10) 度"
                )
                calibrationSlider(
                    title: "水平偏移",
                    value: "\(model.displayCalibrationOffsetX) px",
                    binding: Binding(
                        get: { Double(model.displayCalibrationOffsetX) },
                        set: { model.setDisplayCalibrationOffsetX(Int($0.rounded())) }
                    ),
                    range: -40...40,
                    accessibilityValue: "\(model.displayCalibrationOffsetX) 像素"
                )
                calibrationSlider(
                    title: "垂直偏移",
                    value: "\(model.displayCalibrationOffsetY) px",
                    binding: Binding(
                        get: { Double(model.displayCalibrationOffsetY) },
                        set: { model.setDisplayCalibrationOffsetY(Int($0.rounded())) }
                    ),
                    range: -40...40,
                    accessibilityValue: "\(model.displayCalibrationOffsetY) 像素"
                )
                Button("恢复默认") {
                    model.resetDisplayCalibration()
                }
                .foregroundStyle(Moto.ink)
                .disabled(!model.deviceReady)
            } header: {
                Text("画面校准")
            } footer: {
                if !model.deviceReady {
                    Text("连接圆屏后自动应用；屏幕模组安装有轻微倾斜时可整体旋转和位移。")
                } else if !model.device.supportsDisplayCalibration {
                    Text("更新圆屏固件后可微调整屏角度和偏移。")
                } else {
                    Text("屏幕模组安装有轻微倾斜时微调；全为 0 时不额外处理。")
                }
            }

            Section {
                NavigationStylePickers(model: model)

                HStack {
                    Spacer()
                    NavStylePreview(style: model.displayNavStyle)
                    Spacer()
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 10, trailing: 0))
            } header: {
                Text("圆屏导航主题与布局")
            } footer: {
                if model.deviceReady && !model.device.supportsNavigationStyle {
                    Text("选择已保存在手机，更新圆屏固件后自动同步。")
                } else {
                    Text("4 套主题 × 4 种固定布局，共 16 种画面；连接圆屏后自动同步。")
                }
            }

            Section {
                pageStrip
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            Section {
                Picker("开机画面", selection: Binding(
                    get: { model.displayBootLogo },
                    set: { model.setDisplayBootLogo($0) }
                )) {
                    Text("roundDisplay 品牌").tag(0)
                    Text("黑苹果").tag(1)
                    Text("白苹果").tag(2)
                    Text("自定义画面").tag(3)
                }
                .pickerStyle(.menu)

                HStack {
                    Spacer()
                    BootLogoPreview(logo: model.displayBootLogo,
                                    customImage: previewImage(for: model.bootCustomSlot))
                    Spacer()
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 10, trailing: 0))

                HStack(alignment: .top, spacing: 10) {
                    ForEach(0 ..< BootSlotStore.count, id: \.self) { slot in
                        bootSlotCard(slot)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))

                if let progress = model.bootImageUploadProgress {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress)
                            .tint(Moto.ink)
                        Text("正在上传 \(Int(progress * 100))% · 请保持连接")
                            .font(.footnote)
                            .foregroundStyle(Moto.inkSecondary)
                    }
                } else {
                    Button {
                        model.clearBootImageUploadError()
                        bootPickerSlot = model.bootCustomSlot
                        showBootImagePicker = true
                    } label: {
                        Label("选择图片或视频…", systemImage: "photo.on.rectangle")
                            .foregroundStyle(Moto.ink)
                    }
                    .accessibilityIdentifier("boot-image-upload")

                    if let data = BootSlotStore.rgbData(model.bootCustomSlot) {
                        Button {
                            model.clearBootImageUploadError()
                            model.uploadBootImage(data)
                        } label: {
                            Label("把画面 \(model.bootCustomSlot + 1) 写入圆屏",
                                  systemImage: "arrow.up.circle")
                                .foregroundStyle(Moto.ink)
                        }
                        .disabled(model.bootImageUploadProgress != nil)
                    }

                    if let error = model.bootImageUploadError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(Moto.critical)
                    } else if model.displayBootLogo == 3 {
                        Text(model.deviceReady && !model.device.supportsBootImage
                             ? "画面已保存在手机；更新圆屏固件后即可写入。"
                             : "自定义画面已写入圆屏，下次开机生效。")
                            .font(.footnote)
                            .foregroundStyle(Moto.inkSecondary)
                    }
                }
            } header: {
                Text("圆屏开机画面")
            } footer: {
                Text("可保存 2 个自定义画面，每个都可以选图片或视频。视频仅在 App 内循环预览；圆屏显示静态画面，写入的是视频中段的一帧。")
            }

            Section {
                HStack(spacing: 14) {
                    MotoRowIcon(systemImage: "location.north.fill")
                    Text("导航")
                    Spacer()
                    Text("固定第 1 页").foregroundStyle(Moto.inkSecondary)
                }
                .moveDisabled(true)
                ForEach(model.displayPages.order) { page in
                    HStack(spacing: 14) {
                        MotoRowIcon(systemImage: page.symbol)
                        Toggle(page.title, isOn: Binding(
                            get: { !model.displayPages.hidden.contains(page) },
                            set: { model.setDisplayPage(page, visible: $0) }
                        ))
                        .tint(Moto.positive)
                    }
                    .accessibilityAction(named: "上移\(page.title)") { model.moveDisplayPage(page, by: -1) }
                    .accessibilityAction(named: "下移\(page.title)") { model.moveDisplayPage(page, by: 1) }
                }
                .onMove(perform: model.reorderDisplayPages)
            } header: {
                Text("拖动调整顺序")
            } footer: {
                Text("从上到下，对应圆屏从左到右滑动的顺序。关闭的页面会被跳过。")
            }

            if !model.deviceReady {
                Section { Text("连接圆屏后自动同步。").foregroundStyle(Moto.inkSecondary) }
            } else if !model.device.supportsDisplayPageOrder {
                Section { Text("请更新圆屏固件以同步页面设置。").foregroundStyle(Moto.inkSecondary) }
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, .constant(.active))
        .motoCanvas()
        .navigationTitle("圆屏页面")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showBootImagePicker) {
            BootImagePicker(slot: bootPickerSlot) { data in
                bootPreviews = (0 ..< BootSlotStore.count).map(BootSlotStore.preview)
                model.setDisplayBootLogo(3)
                model.setBootCustomSlot(bootPickerSlot)
                model.uploadBootImage(data)
            }
        }
        .onAppear {
            bootPreviews = (0 ..< BootSlotStore.count).map(BootSlotStore.preview)
        }
    }

    @ViewBuilder
    private func calibrationSlider(
        title: String,
        value: String,
        binding: Binding<Double>,
        range: ClosedRange<Double>,
        accessibilityValue: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(title, value: value)
            Slider(value: binding, in: range, step: 1)
                .tint(Moto.ink)
                .accessibilityLabel(title)
                .accessibilityValue(accessibilityValue)
        }
    }

    private func previewImage(for slot: Int) -> UIImage? {
        guard bootPreviews.indices.contains(slot) else { return nil }
        return bootPreviews[slot]
    }

    @ViewBuilder
    private func bootSlotCard(_ slot: Int) -> some View {
        let selected = model.displayBootLogo == 3 && model.bootCustomSlot == slot
        let preview = previewImage(for: slot)
        VStack(spacing: 6) {
            Button {
                model.setDisplayBootLogo(3)
                model.setBootCustomSlot(slot)
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.black)
                        .frame(width: 88, height: 88)
                    if let preview {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 88, height: 88)
                            .clipShape(Circle())
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(Moto.inkSecondary)
                    }
                }
                .overlay {
                    Circle().strokeBorder(selected ? Moto.ink : Moto.hairline,
                                          lineWidth: selected ? 2.5 : 1)
                }
            }
            .buttonStyle(.plain)

            HStack(spacing: 4) {
                Text("画面 \(slot + 1)")
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(Moto.ink)
                if BootSlotStore.kind(slot) == .video {
                    Image(systemName: "play.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(Moto.inkSecondary)
                }
            }
            Button("更换") {
                model.clearBootImageUploadError()
                bootPickerSlot = slot
                showBootImagePicker = true
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Moto.inkSecondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// A miniature of the swipe order on the display.
    private var pageStrip: some View {
        let visible = model.displayPages.order.filter { !model.displayPages.hidden.contains($0) }
        let symbols = ["location.north.fill"] + visible.map(\.symbol)
        return HStack(spacing: 0) {
            ForEach(Array(symbols.enumerated()), id: \.offset) { index, symbol in
                if index > 0 {
                    Image(systemName: "chevron.compact.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Moto.inkTertiary)
                        .frame(width: 12)
                }
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(white: 0.95))
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(Color(white: 0.04)))
                    .overlay(Circle().strokeBorder(Color(white: 0.7).opacity(0.6), lineWidth: 2))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("圆屏页面顺序")
        .accessibilityValue((["导航"] + visible.map(\.title)).joined(separator: "，"))
    }
}

extension RoundDisplayPage {
    var symbol: String {
        switch self {
        case .speed: return "gauge.with.dots.needle.67percent"
        case .compass: return "safari"
        case .music: return "music.note"
        case .camera: return "video"
        }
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

/// Independent theme and layout controls still write the same 0...15 BLE value.
struct NavigationStylePickers: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 8) {
            Picker("主题", selection: theme) {
                ForEach(RoundFace.NavigationTheme.allCases) { theme in
                    Text(theme.title).tag(theme.rawValue)
                }
            }
            .pickerStyle(.menu)
            .accessibilityLabel("圆屏主题")
            .accessibilityIdentifier("navigation-theme-picker")

            Picker("布局", selection: layout) {
                ForEach(RoundFace.NavigationLayout.allCases) { layout in
                    Text(layout.title).tag(layout.rawValue)
                }
            }
            .pickerStyle(.menu)
            .accessibilityLabel("圆屏布局")
            .accessibilityIdentifier("navigation-layout-picker")
        }
    }

    private var theme: Binding<Int> {
        Binding(
            get: { (model.displayNavStyle >> 2) & 3 },
            set: { value in
                let theme = RoundFace.NavigationTheme(rawValue: value)!
                let layout = RoundFace.NavigationLayout(rawValue: model.displayNavStyle & 3)!
                model.setDisplayNavigationStyle(RoundFace.style(theme: theme, layout: layout))
            }
        )
    }

    private var layout: Binding<Int> {
        Binding(
            get: { model.displayNavStyle & 3 },
            set: { value in
                let theme = RoundFace.NavigationTheme(rawValue: (model.displayNavStyle >> 2) & 3)!
                let layout = RoundFace.NavigationLayout(rawValue: value)!
                model.setDisplayNavigationStyle(RoundFace.style(theme: theme, layout: layout))
            }
        )
    }
}

/// Settings and DeviceStage render the exact same face implementation as a ride.
private struct NavStylePreview: View {
    let style: Int

    var body: some View {
        RoundFaceView(face: RoundFace.preview(style: style))
            .frame(width: 200, height: 200)
            .overlay(Circle().strokeBorder(Moto.hairline, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// A miniature of the roundDisplay's boot screen.
private struct BootLogoPreview: View {
    let logo: Int
    let customImage: UIImage?

    var body: some View {
        ZStack {
            Circle().fill(logo == 2 ? Color(white: 0.96) : Color.black)
            if logo == 0 {
                Text("roundDisplay")
                    .font(.system(size: 18, weight: .heavy))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .foregroundColor(.white)
            } else if logo == 3, let customImage {
                Image(uiImage: customImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 200, height: 200)
                    .clipShape(Circle())
            } else if logo == 3 {
                Image(systemName: "photo")
                    .font(.system(size: 52, weight: .light))
                    .foregroundColor(.white.opacity(0.8))
            } else {
                Image(systemName: "applelogo")
                    .font(.system(size: 64))
                    .foregroundColor(logo == 2 ? .black : .white)
            }
        }
        .frame(width: 200, height: 200)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Moto.hairline, lineWidth: 1))
        .animation(.easeInOut(duration: 0.25), value: logo)
        .accessibilityHidden(true)
    }
}
