import SwiftUI
import UIKit

/// 首页 hero 与「我的方屏」里的方屏 3D 建模。
///
/// 外壳本体（机身、玻璃、丝印、端子、按键、背板）已经按
/// `ESP-Mosaico_3D/成品整机_模型` 的官方整机建模重建，抽到了
/// `MosaicoShellStage` 里，固件模拟页用的是同一份几何。这里只负责把设备
/// 正在显示的那一屏喂给外壳，并保留原来的无障碍描述。
struct DeviceStage: View {
    var face: RoundFace
    var shellColor: MosaicoShellColor = .black
    var interactive = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MosaicoShellStage(
            panel: AnyView(RoundFaceNative(face: face)),
            panelID: AnyHashable(face),
            shellColor: shellColor,
            interactive: interactive,
            animated: !reduceMotion,
            isDark: colorScheme == .dark,
            stageLabel: "Mosaico 方屏"
        )
        .accessibilityValue(accessibilityDescription)
    }

    /// 面板与设备同画面，无障碍描述跟着当前画面走。
    private var accessibilityDescription: String {
        switch face.content {
        case .lifecycle(let lifecycle): return lifecycle.title
        case .ride: return "导航画面"
        }
    }
}
