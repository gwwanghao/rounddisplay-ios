import SwiftUI
import UIKit
import WidgetKit
// 交互小组件（Button(intent:) + AppIntent）要 iOS 17 SDK；Xcode 14.2 里没有这些
// API，整段用 #if compiler(>=5.9) 隔开，旧编译器编出来的还是原来的 Link 行为。
#if compiler(>=5.9)
import AppIntents
#endif

private let appGroupIdentifier = "group.org.example.squaremini"
/// 主题线值与交接通知：App 侧对应 AppModel.widgetThemeKey / widgetThemeDarwinEvent。
private let themeKey = "squaredisplay.DisplayTheme"
private let widgetThemeHandoffEvent = "org.example.squaremini.theme"
private let motoNavTheme = 20

/// 白底小组件的墨色：底板是白的，图标和文字得反过来。
private let widgetInk = Color(white: 0.08)

struct RecentEntry: TimelineEntry {
    let date: Date
}

struct RecentProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecentEntry {
        RecentEntry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (RecentEntry) -> Void) {
        completion(RecentEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecentEntry>) -> Void) {
        // 主题名要从 App Group 现读，切换后由 AppIntent 主动 reload 一次。
        completion(Timeline(entries: [RecentEntry(date: Date())], policy: .never))
    }
}

/// White dashboard in the spirit of car-control widgets: a grid of tiles.
/// White dashboard: 中号 3×2 六块 tile、小号三行；没有「最近目的地」那一行。
struct MiniSquareDisplayWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: RecentEntry

    var body: some View {
        #if compiler(>=5.9)
        if #available(iOS 17.0, *) {
            // containerBackground 让白底板铺满整块小组件，不留系统那圈边。
            band.containerBackground(for: .widget) { WidgetBlurBackdrop() }
        } else {
            band.background(WidgetBlurBackdrop())
        }
        #else
        // Xcode 14.2：iOS 16 SDK 没有 containerBackground，只能自己铺满。
        band.background(WidgetBlurBackdrop())
        #endif
    }

    /// 内容带：tile 只占整块高度的 80%（上下各留 10%）并垂直居中，不再顶到边缘。
    /// 底板仍由 background/containerBackground 铺满整块，所以露出来的是白底、不是系统底色。
    private var band: some View {
        GeometryReader { geo in
            tiles
                .frame(height: geo.size.height * 0.8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var tiles: some View {
        Group {
            if family == .systemMedium {
                medium
            } else {
                small
            }
        }
        .environment(\.colorScheme, .light)
        .foregroundStyle(widgetInk)
    }

    /// 中号：3 列 × 2 行共六个常用入口。高度由小组件给（原来固定 64 再整体缩到
    /// 0.85，上下就空出一圈）；两行之间留 8pt，图标和字号各收一档，否则六个键挤在
    /// 一起会顶到 tile 边上。
    private var medium: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                controlTile(icon: "magnifyingglass", title: "导航", url: searchURL, stacked: true)
                controlTile(icon: "square.grid.2x2", title: "展示项", url: displayURL, stacked: true)
                themeTile(stacked: true)
            }
            HStack(spacing: 8) {
                controlTile(icon: "arrow.triangle.turn.up.right.diamond.fill",
                            title: "演示", url: demoURL, stacked: true)
                controlTile(icon: "dot.radiowaves.left.and.right",
                            title: "设备", url: deviceURL, stacked: true)
                controlTile(icon: "network", title: "网关", url: gatewayURL, stacked: true)
            }
        }
        .padding(6)
    }

    /// 小号：一行一个动作，图标在左标题在右，三行铺满整块。
    private var small: some View {
        VStack(spacing: 6) {
            controlTile(icon: "magnifyingglass", title: "导航", url: searchURL, stacked: false)
            controlTile(icon: "square.grid.2x2", title: "展示项", url: displayURL, stacked: false)
            themeTile(stacked: false)
        }
        .padding(6)
    }

    private func controlTile(icon: String, title: String, url: URL, stacked: Bool) -> some View {
        Link(destination: url) {
            tileLabel(icon: icon, title: title, stacked: stacked)
        }
    }

    /// 主题键：iOS 17 走 AppIntent，在小组件里就地切换、不唤起 App；旧编译器仍用
    /// Link，点了必然打开 App（iOS 16 小组件唯一的交互就是 Link）。
    @ViewBuilder
    private func themeTile(stacked: Bool) -> some View {
        #if compiler(>=5.9)
        if #available(iOS 17.0, *) {
            Button(intent: CycleDisplayThemeIntent()) {
                tileLabel(icon: "paintpalette.fill", title: themeName, stacked: stacked)
            }
            .buttonStyle(.plain)
        } else {
            Link(destination: themeURL) {
                tileLabel(icon: "paintpalette.fill", title: themeName, stacked: stacked)
            }
        }
        #else
        Link(destination: themeURL) {
            tileLabel(icon: "paintpalette.fill", title: themeName, stacked: stacked)
        }
        #endif
    }

    private func tileLabel(icon: String, title: String, stacked: Bool) -> some View {
        Group {
            if stacked {
                // 六个键排 3×2，每块 tile 比原来三键一行时矮一半，图标/字号各收一档。
                VStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 22)
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(widgetInk)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.black.opacity(0.10), lineWidth: 1)
        )
    }

    /// 当前主题：App 每次切换都会写进 App Group，这里只读来做键名。
    private var themeName: String {
        let stored = UserDefaults(suiteName: appGroupIdentifier)?
            .object(forKey: themeKey) as? Int
        return (stored ?? 0) == motoNavTheme ? "MotoNav" : "墨黑"
    }

    private var searchURL: URL { URL(string: "squaremini://search")! }
    private var displayURL: URL { URL(string: "squaremini://display")! }
    private var themeURL: URL { URL(string: "squaremini://theme/cycle")! }
    /// 第二行三个入口，深链都由 ContentView.onOpenURL 接。
    private var demoURL: URL { URL(string: "squaremini://demo")! }
    private var deviceURL: URL { URL(string: "squaremini://device")! }
    private var gatewayURL: URL { URL(string: "squaremini://gateway")! }
}

/// 小组件底：实白底板，不跟随壁纸也不做毛玻璃。
private struct WidgetBlurBackdrop: View {
    var body: some View {
        Rectangle()
            .fill(Color.white)
            .ignoresSafeArea()
    }
}

#if compiler(>=5.9)
/// 交互小组件跑在扩展进程里，没有 BLE，所以主题写进 App Group 再 notify 一次：
/// App 活着立刻下发方屏，被挂起则下次启动补上（监听在 AppModel 侧）。
@available(iOS 17.0, *)
struct CycleDisplayThemeIntent: AppIntent {
    static var title: LocalizedStringResource = "切换方屏主题"
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult {
        let defaults = UserDefaults(suiteName: appGroupIdentifier)
        let stored = defaults?.object(forKey: themeKey) as? Int
        let current = stored ?? 0
        let next = current == motoNavTheme ? 0 : motoNavTheme
        defaults?.set(next, forKey: themeKey)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(widgetThemeHandoffEvent as CFString),
            nil,
            nil,
            true
        )
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
#endif

@main
struct MiniSquareDisplayWidgetBundle: WidgetBundle {
    var body: some Widget {
        MiniSquareDisplayWidget()
    }
}

struct MiniSquareDisplayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MiniSquareDisplayWidget", provider: RecentProvider()) { entry in
            // 这里不能再 .padding：底板由外层背景铺满，加内缩会让毛玻璃边缘
            // 露出一圈系统底色，看起来就是"有边框"。
            MiniSquareDisplayWidgetView(entry: entry)
        }
        // 关掉系统默认内容边距，白底板才真的铺满整块，四周不会露出一圈系统底色。
        .contentMarginsDisabled()
        .configurationDisplayName("小方屏")
        .description("导航、展示项、主题、演示、设备与网关六个快捷入口。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
