import SwiftUI

/// Everything a rider rarely needs, out of the way of the ride.
struct SettingsSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    // Stored now so the settings survive updates; the firmware side is wired
    // up in a later release.
    @AppStorage("rounddisplay.MusicPlayersEnabled") private var musicPlayersEnabled = true
    @AppStorage("rounddisplay.WeChatNotificationsEnabled") private var weChatNotificationsEnabled = true
    @AppStorage("rounddisplay.SMSNotificationsEnabled") private var smsNotificationsEnabled = true
    @AppStorage("rounddisplay.CallNotificationsEnabled") private var callNotificationsEnabled = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 14) {
                        MotoAppGlyph()
                            .frame(width: 76, height: 76)
                        VStack(spacing: 4) {
                            Text("roundDisplay")
                                .font(.system(.title3, weight: .heavy).width(.expanded))
                                .foregroundStyle(Moto.ink)
                            Text("车把圆屏导航 · 版本 \(appVersion)")
                                .font(.footnote)
                                .foregroundStyle(Moto.inkSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .listRowBackground(Color.clear)

                Section("圆屏") {
                    NavigationLink {
                        DeviceDetailView(model: model)
                    } label: {
                        settingsLabel("我的圆屏", systemImage: "circle.circle", value: model.deviceStatusText)
                    }
                    .accessibilityIdentifier("settings-device")
                    NavigationLink {
                        DisplayPagesView(model: model)
                    } label: {
                        settingsLabel("圆屏页面", systemImage: "square.stack")
                    }
                    NavigationLink {
                        ActionCameraSettingsView(camera: model.actionCamera, device: model.device)
                    } label: {
                        settingsLabel("运动相机", systemImage: "camera")
                    }
                }

                Section("地图与导航") {
                    Button {
                        dismiss()
                        model.startDemoNavigation()
                    } label: {
                        settingsLabel("演示导航", systemImage: "play")
                    }
                    .accessibilityIdentifier("demo-navigation-button")
                    NavigationLink {
                        MapDownloadsContent(
                            store: model.surroundingMap,
                            gatewayBaseURL: model.mapGatewayBaseURL,
                            route: model.mapDownloadRoute,
                            destinationName: model.selectedPlace?.name
                        )
                    } label: {
                        settingsLabel("离线地图", systemImage: "arrow.down.to.line")
                    }
                    .accessibilityIdentifier("settings-maps")
                    NavigationLink {
                        GatewaySettingsForm(model: model)
                    } label: {
                        settingsLabel("高德 Key", systemImage: "key", value: model.amapKeyDisplayName)
                    }
                    .accessibilityIdentifier("amap-key-settings-button")
                }

                Section {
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
                } header: {
                    Text("提醒与音乐")
                } footer: {
                    Text("开关会保存在手机上。第三方播放器（汽水、网易云等）识别与微信 / 短信 / 电话提醒需要配套固件和系统通知权限，将在后续版本启用。")
                        .padding(.top, 6)
                }

                Section("隐私") {
                    NavigationLink {
                        DataUseContent()
                    } label: {
                        settingsLabel("隐私与数据", systemImage: "hand.raised")
                    }
                    .accessibilityIdentifier("privacy-data-button")
                    Button { openSystemSettings() } label: {
                        HStack(spacing: 14) {
                            MotoRowIcon(systemImage: "location")
                            Text("定位与蓝牙权限").foregroundStyle(Moto.ink)
                            Spacer(minLength: 8)
                            Text(model.searchLocationStatusText).foregroundStyle(Moto.inkSecondary)
                            Image(systemName: "arrow.up.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Moto.inkTertiary)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        LicensesView()
                    } label: {
                        settingsLabel("许可与致谢", systemImage: "doc.text")
                    }
                } footer: {
                    Text("作者 Maler X · 署名 / 非商业使用 · 实验性样机。路线与路况由高德提供，圆屏道路与建筑 © OpenStreetMap contributors。")
                        .padding(.top, 6)
                }
            }
            .listStyle(.insetGrouped)
            .motoCanvas()
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("settings-done")
                }
            }
            .accessibilityIdentifier("settings-sheet")
        }
        .background(Moto.canvas.ignoresSafeArea())
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version)（\(build)）"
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

/// Licences and notices shipped in the bundle.
struct LicensesView: View {
    private let documents: [(title: String, resource: String)] = [
        ("项目许可", "LICENSE"),
        ("声明", "NOTICE"),
        ("第三方声明", "THIRD_PARTY_NOTICES"),
    ]

    var body: some View {
        List {
            ForEach(documents, id: \.resource) { document in
                NavigationLink(document.title) {
                    ScrollView {
                        Text(text(for: document.resource))
                            .font(.footnote.monospaced())
                            .foregroundStyle(Moto.ink)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Moto.gutter)
                    }
                    .background(Moto.canvas.ignoresSafeArea())
                    .navigationTitle(document.title)
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            Section {
                Link("OpenStreetMap 数据与许可", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                Link("Protomaps 地图数据", destination: URL(string: "https://protomaps.com")!)
                Link("高德隐私政策", destination: URL(string: "https://lbs.amap.com/home/privacy/")!)
            }
        }
        .listStyle(.insetGrouped)
        .motoCanvas()
        .navigationTitle("许可与致谢")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func text(for resource: String) -> String {
        for ext in ["md", "txt", ""] {
            if let url = Bundle.main.url(forResource: resource, withExtension: ext.isEmpty ? nil : ext),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                return text
            }
        }
        return "未找到文件。"
    }
}
