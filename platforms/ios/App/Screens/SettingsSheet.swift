import PhotosUI
import SwiftUI
import UIKit

/// The former settings sheet, now embedded on the home screen as cards.
/// Reboot lives in the home top bar;「我的圆屏」is reached from the status pill.
struct HomeSettingsCards: View {
    @ObservedObject var model: AppModel
    let present: (MotoSheet) -> Void

    // Stored now so the settings survive updates; the firmware side is wired
    // up in a later release.
    @AppStorage("rounddisplay.MusicPlayersEnabled") private var musicPlayersEnabled = true
    @AppStorage("rounddisplay.WeChatNotificationsEnabled") private var weChatNotificationsEnabled = true
    @AppStorage("rounddisplay.SMSNotificationsEnabled") private var smsNotificationsEnabled = true
    @AppStorage("rounddisplay.CallNotificationsEnabled") private var callNotificationsEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                MotoSectionHeader("圆屏")
                NavigationLink {
                    DisplayPagesView(model: model)
                } label: {
                    entryRow("首页展示项", systemImage: "square.stack", value: pagesSummary)
                }
                .accessibilityIdentifier("display-page-settings")
                NavigationLink {
                    DisplayPagesView(model: model)
                } label: {
                    entryRow("圆屏亮度", systemImage: "sun.max", value: "\(model.displayBrightness)%")
                }
                .accessibilityIdentifier("display-brightness-settings")
                VStack(alignment: .leading, spacing: 10) {
                    Text("圆屏主题")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Moto.inkSecondary)
                        .padding(.horizontal, 6)
                    // 选项卡式选择：每个主题一张实时渲染的圆屏预览图。
                    HStack(spacing: 12) {
                        ThemeOptionCard(
                            title: "经典-墨黑",
                            isSelected: model.displayTheme == 0
                        ) {
                            ClassicFacePreview(theme: .ink, side: 76)
                        }
                        .onTapGesture { model.setDisplayTheme(0) }
                        .accessibilityIdentifier("home-theme-ink")
                        ThemeOptionCard(
                            title: "羊皮-冰蓝",
                            isSelected: model.displayTheme == 16
                        ) {
                            ClassicFacePreview(theme: .mist, side: 76)
                        }
                        .onTapGesture { model.setDisplayTheme(16) }
                        .accessibilityIdentifier("home-theme-mist")
                    }
                    Text("墨黑：纯黑底 + 白色路线；羊皮：羊皮纸插画地图 + 冰蓝路线。")
                        .font(.footnote)
                        .foregroundStyle(Moto.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                    Divider()
                    NavigationLink {
                        ThemeBackgroundSettingsView(model: model)
                    } label: {
                        HStack(spacing: 14) {
                            MotoRowIcon(systemImage: "photo.on.rectangle.angled")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("主题背景")
                                    .foregroundStyle(Moto.ink)
                                Text("每个主题单独设置纯色或照片")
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
                entryButton("演示导航", systemImage: "play") {
                    model.startDemoNavigation()
                }
                .accessibilityIdentifier("demo-navigation-button")
                entryButton("离线地图", systemImage: "arrow.down.to.line") {
                    present(.maps)
                }
                .accessibilityIdentifier("map-downloads-button")
                NavigationLink {
                    GatewaySettingsForm(model: model)
                } label: {
                    entryRow("高德 Key", systemImage: "key", value: model.amapKeyDisplayName)
                }
                .accessibilityIdentifier("amap-key-settings-button")
            }

            VStack(alignment: .leading, spacing: 10) {
                MotoSectionHeader("提醒与音乐")
                VStack(spacing: 16) {
                    Toggle(isOn: $musicPlayersEnabled) {
                        settingsLabel("识别手机上的播放器", systemImage: "music.note.list")
                    }
                    Toggle(isOn: $weChatNotificationsEnabled) {
                        settingsLabel("微信消息提醒", systemImage: "message")
                    }
                    Toggle(isOn: $smsNotificationsEnabled) {
                        settingsLabel("短信提醒", systemImage: "text.bubble")
                    }
                    Toggle(isOn: $callNotificationsEnabled) {
                        settingsLabel("来电提醒", systemImage: "phone")
                    }
                }
                .padding(16)
                .motoCard()
                Text("开关会保存在手机上。第三方播放器（汽水、网易云等）识别与微信 / 短信 / 电话提醒需要配套固件和系统通知权限，将在后续版本启用。")
                    .font(.footnote)
                    .foregroundStyle(Moto.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 10) {
                MotoSectionHeader("通知测试")
                entryButton("发送测试消息", systemImage: "bell.badge") {
                    model.sendTestNotification()
                }
                .accessibilityIdentifier("notify-test-message-button")
                entryButton("模拟来电流程", systemImage: "phone.arrow.down.left") {
                    model.sendTestIncomingCall()
                }
                .accessibilityIdentifier("notify-test-call-button")
                Text("直接通过蓝牙发一条测试通知到圆屏；「模拟来电」会依次发送来电、通话中、通话结束。用于确认圆屏通知链路，不依赖越狱插件。")
                    .font(.footnote)
                    .foregroundStyle(Moto.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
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

/// 导航方式选择：图标 + 名称，选中态填充描边，与主题选择卡同一套观感。
struct TravelModeChip: View {
    let mode: NavigationTravelMode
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
    /// 固件主题索引：0 墨黑，1 雾白（2 为已下线的 GTA）。
    static let themes = [0, 1]

    static func title(for theme: Int) -> String {
        theme == 1 ? "羊皮-冰蓝" : "经典-墨黑"
    }

    static func defaultColor(for theme: Int) -> Int {
        theme == 1 ? 0xF2F4F3 : 0x050607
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

/// 主题背景设置：每个主题三选一（默认 / 纯色调色盘 / 照片）。
struct ThemeBackgroundSettingsView: View {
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
                Text("二选一：纯色调色盘或一张照片。设置后下发到该主题的导航背景、演示导航背景、等待连接背景和车速背景；照片会等比裁成 466 × 466。")
            }

            Section {
                Button {
                    model.syncThemeBackgrounds(force: true)
                } label: {
                    HStack {
                        Text("同步到圆屏")
                        Spacer()
                        if model.isSyncingThemeBackground { ProgressView() }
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
                    Text("当前固件不支持自定义主题背景，请先更新固件。")
                } else {
                    Text("每个主题的照片约 434 KB，上传时会与导航数据分时传输。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("主题背景")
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
        VStack(alignment: .leading, spacing: 12) {
            Text(ThemeBackgroundStore.title(for: theme))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Moto.ink)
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
        }
        .padding(.vertical, 4)
    }

    private func modeBinding(_ theme: Int) -> Binding<ThemeBackgroundMode> {
        Binding(
            get: { model.themeBackgroundOptions[theme]?.mode ?? .system },
            set: { model.setThemeBackgroundMode(theme: theme, mode: $0) }
        )
    }
}

