import SwiftUI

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
                    Picker("圆屏主题", selection: Binding(
                        get: { model.displayTheme },
                        set: { model.setDisplayTheme($0) }
                    )) {
                        Text("经典-墨黑").tag(0)
                        Text("雾白-冰蓝").tag(16)
                        if model.displaySupportsGtaTheme {
                            Text("GTA 黑紫").tag(20)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("home-theme-picker")
                    Text("墨黑：纯黑底 + 白色路线；雾白：冰蓝路线 + 雾白插画地图；GTA 黑紫：雷达黑紫地图 + 紫色路线。")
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
