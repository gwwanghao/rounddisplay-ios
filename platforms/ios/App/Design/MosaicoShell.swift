import SceneKit
import SwiftUI
import UIKit

/// 方屏外壳配色。对应 `ESP-Mosaico_3D` 资源包里成品整机的两套官方配色：
/// 白壳 `#F2F0EC`、黑壳 `#101114`（几何完全相同，只换 `Shell` 材质）。
enum MosaicoShellColor: String, CaseIterable, Identifiable {
    case black
    case white

    var id: String { rawValue }
    var title: String { self == .white ? "白壳" : "黑壳" }
    var shortTitle: String { self == .white ? "白" : "黑" }

    /// 首页 hero、我的方屏、设备模拟页共用同一个键（调用方用 `@AppStorage`
    /// 读原始值）。纯手机端展示设置，不下发固件（方屏本身没有外壳配色概念）。
    static let defaultsKey = "squaredisplay.ShellColor"
}

/// ESP-Mosaico 整机 3D 外壳。首页 hero、我的方屏和设备模拟页共用这一份几何，
/// 屏内内容由调用方给（`panel`），按 `paintInterval` 快照成自发光贴图。
///
/// 几何、材质与细节全部照 `ESP-Mosaico_3D/成品整机_模型/mosaico_build.html`
/// 里乐鑫官方整机构建脚本的常量搬过来（44.9 × 44.9 见方，圆角 7.1，倒角 0.9），
/// 对照 `成品整机_图片/` 的 8 角度渲染图逐面核过。装配厚 14.3 mm 在 20° 窄视角
/// 的正对取景里被透视压成了"一摞砖"，十二轮-3 按观感压到 10.6 mm。
///
/// `frontOnly = true` 时只给正视图：不装拖动手势、不空转、不做浮动，屏内快照
/// 也不走淡入交叉溶解——设备模拟页要的是"盯着屏幕看逻辑"，省下的都是帧。
struct MosaicoShellStage: View {
    /// 480 × 480 原生栅格的屏内内容，调用方自己加 `.frame` 与裁角。
    let panel: AnyView
    /// 屏内内容的身份（Equatable 的 face 值装箱）。变了才重画快照。
    let panelID: AnyHashable
    var shellColor: MosaicoShellColor = .black
    var interactive = true
    var animated = true
    var isDark = true
    /// 屏内快照的最小间隔（秒）。动画页要更跟手就调小。
    var paintInterval: TimeInterval = 1.2
    var stageLabel = "Mosaico 方屏"
    /// 只展示正视角度（设备模拟页用）。
    var frontOnly = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                // 接地阴影照旧用 2D 画，比真实投影便宜。机身从 49.5 收窄到
                // 44.9，阴影跟着收窄一点。
                RoundedRectangle(cornerRadius: proxy.size.width * 0.022, style: .continuous)
                    .fill(Color.black.opacity(isDark ? 0.75 : 0.22))
                    .frame(width: proxy.size.width * 0.28, height: proxy.size.height * 0.055)
                    .blur(radius: proxy.size.height * 0.035)
                    .offset(y: proxy.size.height * 0.40)

                ShellSceneView(
                    panel: panel,
                    panelID: panelID,
                    shellColor: shellColor,
                    interactive: interactive,
                    animated: animated,
                    isDark: isDark,
                    paintInterval: paintInterval,
                    frontOnly: frontOnly
                )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stageLabel)
    }
}

private struct ShellSceneView: UIViewRepresentable {
    let panel: AnyView
    let panelID: AnyHashable
    let shellColor: MosaicoShellColor
    let interactive: Bool
    let animated: Bool
    let isDark: Bool
    let paintInterval: TimeInterval
    let frontOnly: Bool

    func makeCoordinator() -> MosaicoShellController { MosaicoShellController() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero, options: nil)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = frontOnly ? .none : .multisampling4X
        // SceneKit draws on changes. A drag raises the frame-rate ceiling.
        // 十四轮-2：正视图这一档原来压在 20，为的是给屏内快照省帧；设备模拟页现在按
        // 60Hz 出快照，任何低于它的上限都会把帧并掉，看起来又变成跳。整机渲染只在标脏
        // 的那一帧发生（isPlaying / rendersContinuously 都是 false），抬到 60 不空转。
        view.preferredFramesPerSecond = 60
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.cameraNode
        view.isPlaying = false
        view.rendersContinuously = false
        view.isUserInteractionEnabled = interactive && !frontOnly
        // The scene is built after the presenting transition commits, so the
        // model fades in instead of stalling the launch or sheet animation.
        view.alpha = 0
        if !frontOnly {
            let pan = UIPanGestureRecognizer(
                target: context.coordinator,
                action: #selector(MosaicoShellController.handlePan(_:)))
            pan.delegate = context.coordinator
            view.addGestureRecognizer(pan)
        }
        context.coordinator.attach(
            view: view, panel: panel, panelID: panelID, shell: shellColor,
            dark: isDark, animated: animated, paintInterval: paintInterval,
            frontOnly: frontOnly)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        view.isUserInteractionEnabled = interactive && !frontOnly
        context.coordinator.update(
            view: view, panel: panel, panelID: panelID, shell: shellColor,
            dark: isDark, animated: animated, paintInterval: paintInterval,
            frontOnly: frontOnly)
    }

    static func dismantleUIView(_ view: SCNView, coordinator: MosaicoShellController) {
        coordinator.stopSpin()
        view.isPlaying = false
        view.scene = nil
    }
}

@MainActor
final class MosaicoShellController: NSObject, UIGestureRecognizerDelegate {
    let scene = SCNScene()
    let cameraNode = SCNNode()

    private let turntable = SCNNode()   // user drag
    private let floatNode = SCNNode()   // idle motion
    private let device = SCNNode()
    private let screenMaterial = SCNMaterial()
    /// 外壳材质是实例属性而不是静态：白/黑切换只改这一份的 diffuse。
    private let shellMaterial = SCNMaterial()

    private var pendingPanel: AnyView?
    private var pendingID: AnyHashable?
    private var paintedID: AnyHashable?
    private var lastPaint = Date.distantPast
    private var paintInterval: TimeInterval = 1.2
    private var desiredShell: MosaicoShellColor = .black
    private var appliedShell: MosaicoShellColor?
    private var isDark: Bool?
    private var idleMotion: Bool?
    private var dragStart = SCNVector3Zero
    private var spinTimer: Timer?
    private var lastSpin = Date()
    private var dragging = false

    private var scheduled = false
    private var didBuild = false
    private weak var sceneView: SCNView?
    /// 正视图模式：禁拖、禁自转、禁浮动，快照不走淡入。
    private var frontOnly = false

    // MARK: ESP-Mosaico 整机尺寸，单位 mm
    //
    // 取自 `ESP-Mosaico_3D/成品整机_模型/mosaico_build.html` 顶部常量：机身
    // 44.9 见方、圆角 7.1、挤出倒角 0.9；正面三层是黑色窗框
    // 42.9 → 玻璃面板 41.4 → 自发光显示区 39.2（2.16" 480×480 的可视区）。
    // 装配厚官方是 14.3，但 20° 窄视角正对取景会把侧面透视放大，看着像一摞砖，
    // 十二轮-3 按观感压到 10.6（正面三层与背板都挂在 frontZ 上，跟着一起收）。
    private let bodySide: Float = 44.9
    private let bodyDepth: Float = 10.6
    private let bodyCorner: Float = 7.1
    private let bezelSide: Float = 42.9
    private let bezelCorner: Float = 6.5
    private let glassSide: Float = 41.4
    private let glassCorner: Float = 6.2
    private let screenSide: Float = 39.2
    /// 39.2 × 44/480 ≈ 3.59：和 480 栅格自己的裁角半径对齐，屏内不会露出直角。
    private let screenCorner: Float = 3.6
    private var frontZ: Float { bodyDepth / 2 }

    /// 比圆屏那台少一点偏航：平板方屏一转开就从亮屏变成黑块。
    private let restAngles = SCNVector3(-0.16, -0.40, -0.03)

    // 材质取官方 `mats()`：dark #0A0A0C、orange #F0511F、gold #D8B56A、
    // steel #B9BCC0、glass #050507 rough 0.06、背板 #0F1013。
    private lazy var dark = Self.finish(red: 0.039, green: 0.039, blue: 0.047,
                                        metal: 0.0, roughness: 0.55)
    private lazy var orange = Self.finish(red: 0.941, green: 0.318, blue: 0.122,
                                          metal: 0.0, roughness: 0.50)
    private lazy var gold = Self.finish(red: 0.847, green: 0.710, blue: 0.416,
                                        metal: 1.0, roughness: 0.30)
    private lazy var steel = Self.finish(red: 0.725, green: 0.737, blue: 0.753,
                                         metal: 1.0, roughness: 0.28)
    private lazy var glass = Self.finish(red: 0.020, green: 0.020, blue: 0.027,
                                         metal: 0.0, roughness: 0.06)
    private lazy var backPlate = Self.finish(red: 0.059, green: 0.063, blue: 0.075,
                                             metal: 0.0, roughness: 0.55)
    private lazy var pinTable = Self.decalFinish(image: Self.pinTableImage(), roughness: 0.62)
    private lazy var backSilk = Self.decalFinish(image: Self.backSilkImage(), roughness: 0.55)

    override init() {
        super.init()
    }

    /// Defers the expensive geometry and studio-environment work until after
    /// SwiftUI has committed the first frame. A fresh push or cold launch then
    /// keeps its animation and the model simply fades in.
    func attach(view: SCNView, panel: AnyView, panelID: AnyHashable,
                shell: MosaicoShellColor, dark: Bool, animated: Bool,
                paintInterval: TimeInterval, frontOnly: Bool) {
        sceneView = view
        pendingPanel = panel
        pendingID = panelID
        desiredShell = shell
        isDarkOverride = dark
        desiredAnimated = animated
        self.paintInterval = paintInterval
        self.frontOnly = frontOnly
        scheduleBuildIfNeeded()
    }

    func update(view: SCNView, panel: AnyView, panelID: AnyHashable,
                shell: MosaicoShellColor, dark: Bool, animated: Bool,
                paintInterval: TimeInterval, frontOnly: Bool) {
        sceneView = view
        pendingPanel = panel
        pendingID = panelID
        desiredShell = shell
        isDarkOverride = dark
        desiredAnimated = animated
        self.paintInterval = paintInterval
        self.frontOnly = frontOnly
        guard didBuild else {
            scheduleBuildIfNeeded()
            return
        }
        applyPending()
    }

    private var isDarkOverride = true
    private var desiredAnimated = true

    private func scheduleBuildIfNeeded() {
        guard !scheduled else { return }
        scheduled = true
        Task { [weak self] in
            guard let self else { return }
            // Give the launch overlay and the first frame a clean run before
            // the geometry work starts.
            try? await Task.sleep(nanoseconds: 240_000_000)
            MainWatchdog.mark("shell build begin")
            await self.buildScene()
            MainWatchdog.mark("shell build done")
            self.didBuild = true
            self.applyPending()
            guard let view = self.sceneView else { return }
            UIView.animate(withDuration: 0.32, delay: 0, options: [.curveEaseOut]) {
                view.alpha = 1
            }
        }
    }

    private func applyPending() {
        guard pendingPanel != nil else { return }
        setShellColor(desiredShell)
        setAppearance(dark: isDarkOverride)
        setIdleMotion(frontOnly ? false : desiredAnimated)
        if frontOnly {
            turntable.eulerAngles = SCNVector3Zero
            device.eulerAngles = SCNVector3Zero
        }
        startSpinIfNeeded()
        showScreen()
    }

    private static func finish(red: CGFloat, green: CGFloat, blue: CGFloat,
                               metal: CGFloat, roughness: CGFloat) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = UIColor(red: red, green: green, blue: blue, alpha: 1)
        material.metalness.contents = metal
        material.roughness.contents = roughness
        return material
    }

    /// 丝印贴花：只有一面可见，避免从机身内部透出来。
    private static func decalFinish(image: UIImage, roughness: CGFloat) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = image
        material.metalness.contents = 0.0
        material.roughness.contents = roughness
        material.isDoubleSided = false
        return material
    }

    private func setShellColor(_ color: MosaicoShellColor) {
        guard appliedShell != color else { return }
        appliedShell = color
        let white = color == .white
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        shellMaterial.diffuse.contents = white
            ? UIColor(red: 0.949, green: 0.941, blue: 0.925, alpha: 1)   // #F2F0EC
            : UIColor(red: 0.063, green: 0.067, blue: 0.078, alpha: 1)   // #101114
        shellMaterial.roughness.contents = white ? 0.48 : 0.50
        SCNTransaction.commit()
    }

    // MARK: Scene

    private func buildScene() async {
        MainWatchdog.mark("shell scene begin")
        scene.background.contents = UIColor.clear
        let camera = SCNCamera()
        camera.projectionDirection = .vertical
        camera.fieldOfView = 20
        camera.zNear = 10
        camera.zFar = 400
        camera.wantsHDR = false
        cameraNode.camera = camera
        // 机身从 49.5 收窄到 44.9，机位跟着拉近，画面占比和上一版一致。
        cameraNode.position = SCNVector3(0, 0, 158)
        scene.rootNode.addChildNode(cameraNode)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 430
        key.eulerAngles = SCNVector3(-0.61, -0.62, 0)
        scene.rootNode.addChildNode(key)
        let rimLight = SCNNode()
        rimLight.light = SCNLight()
        rimLight.light?.type = .directional
        rimLight.light?.intensity = 240
        rimLight.eulerAngles = SCNVector3(0.21, 1.18, 0)
        scene.rootNode.addChildNode(rimLight)
        // 官方脚本的 fill：从下前方补一道弱光，白壳的下沿才不会死黑。
        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = 110
        fill.eulerAngles = SCNVector3(1.05, 0.20, 0)
        scene.rootNode.addChildNode(fill)

        scene.rootNode.addChildNode(turntable)
        turntable.addChildNode(floatNode)
        floatNode.addChildNode(device)
        device.eulerAngles = frontOnly ? SCNVector3Zero : restAngles
        // Yield between chunks so the loading spinner keeps animating instead
        // of freezing while the plates are tessellated.
        await Task.yield()

        // MARK: 机身与正面三层
        //
        // 官方外壳是不透明的打印件（PETG），不再是早先那版透光的亚克力托。
        shellMaterial.lightingModel = .physicallyBased
        shellMaterial.metalness.contents = 0.0
        setShellColor(desiredShell)
        addSlab(roundedRect(side: bodySide, corner: bodyCorner),
                depth: bodyDepth, bevel: 0.9, z: 0, shellMaterial)
        addSlab(roundedRect(side: bezelSide, corner: bezelCorner),
                depth: 0.6, bevel: 0.12, z: frontZ - 0.10, dark)
        addSlab(roundedRect(side: glassSide, corner: glassCorner),
                depth: 0.45, bevel: 0.10, z: frontZ + 0.18, glass)

        let panel = SCNPlane(width: CGFloat(screenSide), height: CGFloat(screenSide))
        panel.cornerRadius = CGFloat(screenCorner)
        panel.cornerSegmentCount = 12
        screenMaterial.lightingModel = glass.lightingModel
        screenMaterial.diffuse.contents = glass.diffuse.contents
        screenMaterial.roughness.contents = glass.roughness.contents
        screenMaterial.metalness.contents = 0.0
        panel.materials = [screenMaterial]
        let screen = SCNNode(geometry: panel)
        screen.position = SCNVector3(0, 0, frontZ + 0.42)
        device.addChildNode(screen)
        MainWatchdog.mark("shell scene panel done")
        await Task.yield()

        // MARK: 顶边：5 条喇叭开孔 + 橙色功能键
        let top = facePivot(.top)
        for i in 0..<5 {
            addSlab(roundedRect(width: 2.2, height: 1.6, corner: 0.4),
                    depth: 1.0, bevel: 0.15, z: 0.25, dark,
                    offset: SIMD2(-9.8 + Float(i) * 3.6, 0.25), parent: top)
        }
        addSlab(roundedRect(width: 9.0, height: 7.6, corner: 0.8),
                depth: 1.1, bevel: 0.20, z: 0.25, orange,
                offset: SIMD2(13.0, 0.25), parent: top)
        addSlab(roundedRect(width: 6.2, height: 5.0, corner: 0.6),
                depth: 0.9, bevel: 0.15, z: 0.45, dark,
                offset: SIMD2(13.0, 0.25), parent: top)

        // MARK: 底边：USB-C、两枚带防滑点的侧键、麦克风孔、充电灯
        let bottom = facePivot(.bottom)
        addSlab(roundedRect(width: 10.0, height: 4.0, corner: 0.7),
                depth: 1.0, bevel: 0.20, z: 0.25, dark,
                offset: SIMD2(0, -0.55), parent: bottom)
        for side in [Float(-1), Float(1)] {
            addSlab(roundedRect(width: 6.8, height: 3.0, corner: 0.9),
                    depth: 1.0, bevel: 0.20, z: 0.25, shellMaterial,
                    offset: SIMD2(side * 14.0, -0.55), parent: bottom)
            for i in 0..<5 {
                addSlab(roundedRect(width: 0.7, height: 0.7, corner: 0.25),
                        depth: 0.9, bevel: 0.10, z: 0.35, dark,
                        offset: SIMD2(side * 14.0 - 2.8 + Float(i) * 1.4, -0.55),
                        parent: bottom)
            }
        }
        addSlab(roundedRect(width: 1.5, height: 1.5, corner: 0.4),
                depth: 1.0, bevel: 0.15, z: 0.25, dark,
                offset: SIMD2(-6.0, -3.15), parent: bottom)
        addSlab(roundedRect(width: 2.1, height: 1.4, corner: 0.4),
                depth: 1.0, bevel: 0.15, z: 0.25, shellMaterial,
                offset: SIMD2(6.1, -3.15), parent: bottom)
        MainWatchdog.mark("shell scene edges done")
        await Task.yield()

        // MARK: 右侧：丝印引脚表 + 橙色标记
        let right = facePivot(.right)
        addDecal(width: 9.4, height: 28.0, corner: 0.5, pinTable,
                 z: 0.16, offset: SIMD2(0.25, 2.5), parent: right)
        addSlab(roundedRect(width: 2.2, height: 2.4, corner: 0.3),
                depth: 0.35, bevel: 0.08, z: 0.06, orange,
                offset: SIMD2(0.25, 15.6), parent: right)

        // MARK: 左侧：模块端子窗 + 2×10 端子
        let left = facePivot(.left)
        addDecal(width: 10.8, height: 31.8, corner: 1.2, glass,
                 z: 0.16, offset: SIMD2(-0.25, -0.4), parent: left)
        for i in 0..<10 {
            for j in 0..<2 {
                addSlab(roundedRect(width: 2.1, height: 2.1, corner: 0.2),
                        depth: 0.6, bevel: 0.10, z: 0.24, dark,
                        offset: SIMD2(-2.65 + Float(j) * 2.9, -13.4 + Float(i) * 2.98),
                        parent: left)
            }
        }
        MainWatchdog.mark("shell scene flanks done")
        await Task.yield()

        // MARK: 背板：丝印贴花 + 4 颗螺钉 + 7 个金色触点
        let back = facePivot(.back)
        addSlab(roundedRect(side: 41.2, corner: 5.0),
                depth: 0.7, bevel: 0.15, z: -0.05, backPlate, parent: back)
        addDecal(width: 41.2, height: 41.2, corner: 5.0, backSilk,
                 z: 0.32, parent: back)
        for sx in [Float(-1), Float(1)] {
            for sy in [Float(-1), Float(1)] {
                let centre = SIMD2(-sx * 17.0, sy * 17.0)
                addSlab(circle(diameter: 3.4), depth: 0.5, bevel: 0.10,
                        z: 0.35, dark, offset: centre, parent: back)
                addSlab(roundedRect(width: 2.1, height: 0.5, corner: 0.1),
                        depth: 0.2, bevel: 0.05, z: 0.62, steel,
                        offset: centre, parent: back)
            }
        }
        for i in 0..<7 {
            addSlab(roundedRect(width: 3.0, height: 0.9, corner: 0.4),
                    depth: 2.3, bevel: 0.20, z: 0.50, gold,
                    offset: SIMD2(10.8 - Float(i) * 3.6, -13.4), parent: back)
        }
        MainWatchdog.mark("shell scene back done")
    }

    // MARK: Geometry

    /// Rounded square sampled counter-clockwise, in millimetres.
    private func roundedRect(side: Float, corner: Float, steps: Int = 10) -> [SIMD2<Float>] {
        roundedRect(width: side, height: side, corner: corner, steps: steps)
    }

    private func roundedRect(width: Float, height: Float, corner: Float,
                             steps: Int = 10) -> [SIMD2<Float>] {
        let r = min(corner, min(width, height) / 2 - 0.001)
        let hx = width / 2 - r
        let hy = height / 2 - r
        let centres = [SIMD2(hx, hy), SIMD2(-hx, hy), SIMD2(-hx, -hy), SIMD2(hx, -hy)]
        var outline = [SIMD2<Float>]()
        outline.reserveCapacity(4 * (steps + 1))
        for (index, centre) in centres.enumerated() {
            let start = Float(index) * .pi / 2
            for step in 0...steps {
                let angle = start + (.pi / 2) * Float(step) / Float(steps)
                outline.append(centre + SIMD2(cos(angle), sin(angle)) * r)
            }
        }
        return outline
    }

    private func circle(diameter: Float, steps: Int = 16) -> [SIMD2<Float>] {
        (0..<steps).map { i in
            let angle = Float(i) * 2 * .pi / Float(steps)
            return SIMD2(cos(angle), sin(angle)) * diameter / 2
        }
    }

    /// Extruded plate with a 45° chamfer where each face meets the wall, built
    /// from any counter-clockwise outline. Rings are duplicated between bands
    /// so the caps stay sharp while each face shades on its own normal.
    ///
    /// `depth` and `z` are in millimetres; the plate spans `z ± depth/2` along
    /// the node's local axis, with the outline's own origin as its centre.
    @discardableResult
    private func addSlab(_ outline: [SIMD2<Float>], depth: Float, bevel: Float,
                         z plateZ: Float, _ material: SCNMaterial,
                         offset: SIMD2<Float> = .zero,
                         parent: SCNNode? = nil) -> SCNNode {
        let half = depth / 2
        let b = max(0.005, min(bevel, half * 0.8))
        let count = outline.count
        var positions = [SCNVector3]()
        var normals = [SCNVector3]()
        var indices = [Int32]()

        func outward(_ i: Int) -> SIMD2<Float> {
            let tangent = outline[(i + 1) % count] - outline[(i - 1 + count) % count]
            let length = simd_length(tangent)
            guard length > 0 else { return SIMD2(1, 0) }
            // Counter-clockwise outline: outward is the tangent turned -90°.
            return SIMD2(tangent.y / length, -tangent.x / length)
        }

        func point(_ i: Int, inset: Float) -> SIMD2<Float> {
            outline[i] - outward(i) * inset + offset
        }

        func ring(_ inset: Float, _ plane: Float, _ tilt: Float) -> Int {
            let base = positions.count
            // Unit normals: a chamfer band tips 45°, a straight wall stays flat.
            let lateral = tilt == 0 ? Float(1) : 0.7071
            for i in 0..<count {
                let p = point(i, inset: inset)
                let o = outward(i)
                positions.append(SCNVector3(p.x, p.y, plane + plateZ))
                normals.append(SCNVector3(o.x * lateral, o.y * lateral, tilt))
            }
            return base
        }

        /// Quad strip between two consecutive rings, the first one nearer the
        /// camera. Wound so the outward face is counter-clockwise on screen.
        func wall(_ front: Int) {
            let step = Int32(count)
            for i in 0..<count {
                let a = Int32(front + i), c = Int32(front + (i + 1) % count)
                indices += [a, a + step, c, c, a + step, c + step]
            }
        }

        /// One band of the wall: two adjacent rings joined as a quad strip.
        func band(_ inset0: Float, _ plane0: Float, _ tilt0: Float,
                  _ inset1: Float, _ plane1: Float, _ tilt1: Float) {
            let front = ring(inset0, plane0, tilt0)
            _ = ring(inset1, plane1, tilt1)
            wall(front)
        }

        /// Flat cap facing `direction`, fanned from the outline's own centre.
        func fan(_ inset: Float, _ plane: Float, _ direction: Float) {
            let base = positions.count
            positions.append(SCNVector3(offset.x, offset.y, plane + plateZ))
            normals.append(SCNVector3(0, 0, direction))
            for i in 0..<count {
                let p = point(i, inset: inset)
                positions.append(SCNVector3(p.x, p.y, plane + plateZ))
                normals.append(SCNVector3(0, 0, direction))
            }
            for i in 0..<count {
                let a = Int32(base + 1 + i), c = Int32(base + 1 + (i + 1) % count)
                indices += direction > 0 ? [Int32(base), a, c] : [Int32(base), c, a]
            }
        }

        fan(b, half, 1)
        // Front chamfer, straight wall, rear chamfer, then the far cap. A tilt
        // of ±0.7071 tips the normal 45° toward or away from the face.
        band(b, half, 0.7071, 0, half - b, 0.7071)
        band(0, half - b, 0, 0, -half + b, 0)
        band(0, -half + b, -0.7071, b, -half, -0.7071)
        fan(b, -half, -1)

        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        let geometry = SCNGeometry(
            sources: [SCNGeometrySource(vertices: positions),
                      SCNGeometrySource(normals: normals)],
            elements: [element])
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        (parent ?? device).addChildNode(node)
        return node
    }

    /// Flat textured plate sitting just proud of a face. `SCNPlane` carries its
    /// own UVs, which the extruded slabs do not, so all silkscreen goes here.
    private func addDecal(width: Float, height: Float, corner: Float,
                          _ material: SCNMaterial, z: Float,
                          offset: SIMD2<Float> = .zero, parent: SCNNode) {
        let plane = SCNPlane(width: CGFloat(width), height: CGFloat(height))
        plane.cornerRadius = CGFloat(max(0, corner))
        plane.cornerSegmentCount = 10
        plane.materials = [material]
        let node = SCNNode(geometry: plane)
        node.position = SCNVector3(offset.x, offset.y, z)
        node.castsShadow = false
        parent.addChildNode(node)
    }

    /// Node whose local +z points out of one face of the case, so edge detail
    /// can be authored as a flat plate. Local x/y follow the official script:
    /// on the flanks x runs along the body depth, on top/bottom y does.
    private enum Edge {
        case top, bottom, left, right, back
    }

    private func facePivot(_ edge: Edge) -> SCNNode {
        let node = SCNNode()
        let half = bodySide / 2
        switch edge {
        case .bottom:
            node.position = SCNVector3(0, -half, 0)
            node.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
        case .top:
            node.position = SCNVector3(0, half, 0)
            node.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        case .left:
            node.position = SCNVector3(-half, 0, 0)
            node.eulerAngles = SCNVector3(0, -Float.pi / 2, 0)
        case .right:
            node.position = SCNVector3(half, 0, 0)
            node.eulerAngles = SCNVector3(0, Float.pi / 2, 0)
        case .back:
            node.position = SCNVector3(0, 0, -frontZ)
            node.eulerAngles = SCNVector3(0, Float.pi, 0)
        }
        device.addChildNode(node)
        return node
    }

    // MARK: State

    func setAppearance(dark: Bool) {
        guard isDark != dark else { return }
        isDark = dark
        scene.lightingEnvironment.contents = Self.studioEnvironment(dark: dark)
        scene.lightingEnvironment.intensity = dark ? 1.4 : 1.0
    }

    func setIdleMotion(_ enabled: Bool) {
        guard idleMotion != enabled else { return }
        idleMotion = enabled
        floatNode.removeAllActions()
        floatNode.position = SCNVector3Zero
        floatNode.eulerAngles = SCNVector3Zero
        guard enabled else {
            stopSpin()
            return
        }
        floatNode.eulerAngles.y = -0.09
        let settle = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 1.25)
        settle.timingMode = .easeOut
        floatNode.runAction(settle)
    }

    // MARK: 自转

    /// 和车模那台同一路子：主线程定时器改 turntable 的偏航角，SceneKit 靠节点变化
    /// 触发重绘，所以不用开 rendersContinuously。方屏正反两面（屏显与背板）都会轮到。
    private func startSpinIfNeeded() {
        guard !frontOnly, idleMotion == true, didBuild, !dragging, spinTimer == nil else { return }
        lastSpin = Date()
        let timer = Timer(timeInterval: 1.0 / 30.0, target: self, selector: #selector(spinTick),
                          userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        spinTimer = timer
    }

    func stopSpin() {
        spinTimer?.invalidate()
        spinTimer = nil
    }

    @objc private func spinTick() {
        guard let view = sceneView, view.window != nil else { return }
        let now = Date()
        let delta = Float(min(0.1, now.timeIntervalSince(lastSpin)))
        lastSpin = now
        turntable.eulerAngles.y -= delta * 0.13
    }

    /// 面板贴图 = 调用方给的那一屏。画面没变或刚画过就跳过，别把
    /// ImageRenderer 变成每秒的固定开销。
    func showScreen() {
        guard let panel = pendingPanel, let id = pendingID else { return }
        let now = Date()
        guard id != paintedID, now.timeIntervalSince(lastPaint) > paintInterval else { return }
        MainWatchdog.mark("shell paint begin")
        let renderer = ImageRenderer(content: panel)
        renderer.scale = 1
        renderer.isOpaque = true
        guard let image = renderer.uiImage else { return }
        paintedID = id
        lastPaint = now
        SCNTransaction.begin()
        // 正视图模式下不做淡入：0.35s 的交叉溶解叠在新旧两屏上，看上去就像画面
        // 慢半拍。这里要的是"改了就立刻是这一屏"。
        SCNTransaction.animationDuration = (idleMotion == false || frontOnly) ? 0 : 0.35
        screenMaterial.emission.contents = image
        SCNTransaction.commit()
        // isPlaying = false 时 SceneKit 只在画面被标脏的那一帧重画，改材质贴图
        // 不一定标脏，这里催一帧，否则画面停在黑屏。
        sceneView?.setNeedsDisplay()
        MainWatchdog.mark("shell paint done")
    }

    // MARK: Interaction

    @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let view = gesture.view else { return }
        let translation = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            (view as? SCNView)?.preferredFramesPerSecond = 60
            dragStart = turntable.eulerAngles
            turntable.removeAllActions()
            dragging = true
            stopSpin()
        case .changed:
            let yaw = dragStart.y + Float(translation.x) * 0.009
            let pitch = max(-0.35, min(0.35, dragStart.x + Float(translation.y) * 0.004))
            turntable.eulerAngles = SCNVector3(pitch, yaw, 0)
        default:
            // Settle back to the resting pose, taking the shortest way round.
            var yaw = turntable.eulerAngles.y.truncatingRemainder(dividingBy: 2 * .pi)
            if yaw > .pi { yaw -= 2 * .pi }
            if yaw < -.pi { yaw += 2 * .pi }
            turntable.eulerAngles.y = yaw
            SCNTransaction.begin()
            SCNTransaction.animationDuration = idleMotion == false ? 0 : 1.1
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.25, 0.36, 1)
            SCNTransaction.completionBlock = { [weak view] in
                (view as? SCNView)?.preferredFramesPerSecond = 30
            }
            turntable.eulerAngles = SCNVector3Zero
            SCNTransaction.commit()
            dragging = false
            // 回位动画跑完再接自转，否则隐式动画会和定时器抢同一个角度。
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                self?.startSpinIfNeeded()
            }
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if frontOnly { return false }
        // Only horizontal drags turn the model; vertical drags scroll the page.
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
        let velocity = pan.velocity(in: view)
        return abs(velocity.x) > abs(velocity.y) * 1.2
    }

    // MARK: Generated textures

    /// 右侧模块接口丝印表，照官方脚本的 `silkTexture()`：480 × 1440，顶部橙条，
    /// 六行两列（MODULE/BUS、CODEC/46 47、UART/38 39、I2C/11 110、IN/5V 3V、GND/0 1），
    /// 字是竖排的（旋转 -90°）。
    private static var generatedTextures: [String: UIImage] = [:]

    private static func pinTableImage() -> UIImage {
        if let cached = generatedTextures["pinTable"] { return cached }
        let size = CGSize(width: 480, height: 1440)
        let image = draw(size: size) { cg in
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            cg.setFillColor(UIColor(red: 0.910, green: 0.259, blue: 0.047, alpha: 1).cgColor) // #E8420C
            cg.fill(CGRect(x: 0, y: 0, width: 480, height: 140))
            let ink = UIColor(red: 0.039, green: 0.039, blue: 0.039, alpha: 1).cgColor // #0A0A0A
            cg.setStrokeColor(ink)
            cg.setLineWidth(22)
            cg.stroke(CGRect(x: 11, y: 11, width: 458, height: 1418))
            let heavy = UIFont.systemFont(ofSize: 66, weight: .heavy)
            let medium = UIFont.systemFont(ofSize: 54, weight: .bold)
            let rows: [(String, String)] = [
                ("MODULE", "BUS"), ("CODEC", "46 47"), ("UART", "38 39"),
                ("I2C", "11 110"), ("IN", "5V 3V"), ("GND", "0 1"),
            ]
            var y: CGFloat = 140
            for row in rows {
                cg.setLineWidth(10)
                cg.stroke(CGRect(x: 22, y: y, width: 436, height: 216))
                cg.move(to: CGPoint(x: 240, y: y))
                cg.addLine(to: CGPoint(x: 240, y: y + 216))
                cg.strokePath()
                drawRotated(row.0, font: heavy, colour: ink,
                            at: CGPoint(x: 126, y: y + 108), in: cg)
                drawRotated(row.1, font: medium, colour: ink,
                            at: CGPoint(x: 356, y: y + 108), in: cg)
                y += 216
            }
        }
        generatedTextures["pinTable"] = image
        return image
    }

    /// 背板丝印，照官方脚本的 `backTexture()`：1024²，橙色圆环 logo + ESP-MOSAICO
    /// + Powered by Espressif + 二维码 + 7 个触点名 + 底部型号行。
    private static func backSilkImage() -> UIImage {
        if let cached = generatedTextures["backSilk"] { return cached }
        let side = 1024
        let image = draw(size: CGSize(width: side, height: side)) { cg in
            let base = UIColor(red: 0.059, green: 0.063, blue: 0.075, alpha: 1).cgColor // #0F1013
            cg.setFillColor(base)
            cg.fill(CGRect(x: 0, y: 0, width: side, height: side))
            cg.setFillColor(UIColor(red: 0.910, green: 0.259, blue: 0.047, alpha: 1).cgColor)
            cg.fillEllipse(in: CGRect(x: 138, y: 118, width: 124, height: 124))
            cg.setFillColor(base)
            cg.fillEllipse(in: CGRect(x: 175, y: 155, width: 50, height: 50))

            let paper = UIColor(red: 0.949, green: 0.949, blue: 0.949, alpha: 1) // #F2F2F2
            drawCentered("ESP-MOSAICO", font: .systemFont(ofSize: 82, weight: .bold),
                         colour: paper, at: CGPoint(x: CGFloat(side) / 2 + 55, y: 165), in: cg)
            drawCentered("Powered by Espressif", font: .systemFont(ofSize: 34, weight: .regular),
                         colour: UIColor(red: 0.714, green: 0.714, blue: 0.729, alpha: 1),
                         at: CGPoint(x: CGFloat(side) / 2 + 55, y: 240), in: cg)

            // 二维码：装饰用，模块由同一个线性同余序列生成。
            let q: CGFloat = 290
            let x0 = (CGFloat(side) - q) / 2
            let y0: CGFloat = 350
            let n = 25
            let cell = q / CGFloat(n)
            cg.setFillColor(paper.cgColor)
            cg.fill(CGRect(x: x0 - 16, y: y0 - 16, width: q + 32, height: q + 32))
            var seed: Int64 = 20261231
            func rnd() -> Double {
                seed = (seed &* 1103515245 &+ 12345) & 0x7FFF_FFFF
                return Double(seed) / Double(0x7FFF_FFFF)
            }
            cg.setFillColor(base)
            for i in 0..<n {
                for j in 0..<n where rnd() > 0.5 {
                    cg.fill(CGRect(x: x0 + CGFloat(i) * cell, y: y0 + CGFloat(j) * cell,
                                   width: cell * 0.92, height: cell * 0.92))
                }
            }
            for locator in [(0, 0), (n - 7, 0), (0, n - 7)] {
                let ox = x0 + CGFloat(locator.0) * cell
                let oy = y0 + CGFloat(locator.1) * cell
                cg.setFillColor(base)
                cg.fill(CGRect(x: ox, y: oy, width: cell * 7, height: cell * 7))
                cg.setFillColor(paper.cgColor)
                cg.fill(CGRect(x: ox + cell, y: oy + cell, width: cell * 5, height: cell * 5))
                cg.setFillColor(base)
                cg.fill(CGRect(x: ox + cell * 2, y: oy + cell * 2, width: cell * 3, height: cell * 3))
            }
            let gold = UIColor(red: 0.847, green: 0.710, blue: 0.416, alpha: 1) // #D8B56A
            for (index, pin) in ["GND", "BOOT", "RST", "RX", "TX", "5V", "GND"].enumerated() {
                drawCentered(pin, font: .systemFont(ofSize: 19, weight: .bold), colour: gold,
                             at: CGPoint(x: x0 + (CGFloat(index) + 0.5) * (q / 7), y: y0 + q + 158),
                             in: cg)
            }
            drawCentered("ESP32-S31  ·  3.7V 65mAh  ·  MADE IN CHINA",
                         font: .systemFont(ofSize: 27, weight: .regular),
                         colour: UIColor(red: 0.545, green: 0.545, blue: 0.565, alpha: 1),
                         at: CGPoint(x: CGFloat(side) / 2, y: CGFloat(side) - 95), in: cg)
        }
        generatedTextures["backSilk"] = image
        return image
    }

    private static func draw(size: CGSize, _ body: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            body(context.cgContext)
        }
    }

    /// 居中绘制一行字（对应 canvas 的 textAlign/baseline = center）。
    private static func drawCentered(_ text: String, font: UIFont, colour: UIColor,
                                     at point: CGPoint, in cg: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colour]
        let measured = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(
            at: CGPoint(x: point.x - measured.width / 2, y: point.y - measured.height / 2),
            withAttributes: attributes)
    }

    /// 竖排丝印：绕 -90° 画，和 canvas 的 `rotate(-Math.PI/2)` 同向。
    private static func drawRotated(_ text: String, font: UIFont, colour: CGColor,
                                    at point: CGPoint, in cg: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: UIColor(cgColor: colour)
        ]
        let measured = (text as NSString).size(withAttributes: attributes)
        cg.saveGState()
        cg.translateBy(x: point.x, y: point.y)
        cg.rotate(by: -CGFloat.pi / 2)
        (text as NSString).draw(
            at: CGPoint(x: -measured.width / 2, y: -measured.height / 2),
            withAttributes: attributes)
        cg.restoreGState()
    }

    /// An equirectangular "photo studio": a graded cyclorama with large soft
    /// boxes. Its reflections are what make the metal pads and the orange key
    /// read as moulded plastic under a lamp.
    /// Fixed for the lifetime of the app: rebuilding this blurred studio map
    /// for every stage (home hero, device sheet, simulator) would cost a
    /// visible main-thread stall when a sheet opened.
    private static var studioEnvironments: [Bool: UIImage] = [:]

    private static func studioEnvironment(dark: Bool) -> UIImage {
        if let cached = studioEnvironments[dark] { return cached }
        let size = CGSize(width: 1024, height: 512)
        let image = draw(size: size) { cg in
            let space = CGColorSpaceCreateDeviceRGB()
            let colors: [CGColor] = dark
                ? [UIColor(white: 0.30, alpha: 1).cgColor, UIColor(white: 0.10, alpha: 1).cgColor, UIColor(white: 0.03, alpha: 1).cgColor]
                : [UIColor(white: 0.96, alpha: 1).cgColor, UIColor(white: 0.66, alpha: 1).cgColor, UIColor(white: 0.30, alpha: 1).cgColor]
            let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.5, 1])!
            cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])

            func softbox(_ rect: CGRect, _ white: CGFloat, blur: CGFloat) {
                cg.saveGState()
                cg.setShadow(offset: .zero, blur: blur, color: UIColor(white: white, alpha: 1).cgColor)
                cg.setFillColor(UIColor(white: white, alpha: 1).cgColor)
                cg.fill(rect)
                cg.restoreGState()
            }
            if !dark {
                // Black flags: a horizon band and two verticals give the edges
                // the dark reflections that make metal look like metal.
                softbox(CGRect(x: 0, y: 236, width: 1024, height: 34), 0.12, blur: 26)
                softbox(CGRect(x: 520, y: 60, width: 70, height: 300), 0.18, blur: 30)
                softbox(CGRect(x: 880, y: 80, width: 90, height: 280), 0.22, blur: 30)
            }
            // Key softbox (front-left, high), rim strip (right), ceiling panel.
            softbox(CGRect(x: 300, y: 70, width: 170, height: 120), 1.0, blur: 40)
            softbox(CGRect(x: 660, y: 90, width: 36, height: 260), dark ? 0.95 : 1.0, blur: 24)
            softbox(CGRect(x: 0, y: 0, width: 1024, height: 22), dark ? 0.6 : 1.0, blur: 30)
            softbox(CGRect(x: 120, y: 150, width: 60, height: 160), dark ? 0.45 : 0.9, blur: 28)
            // Floor bounce.
            cg.setFillColor(UIColor(white: dark ? 0.06 : 0.42, alpha: 1).cgColor)
            cg.fill(CGRect(x: 0, y: 420, width: 1024, height: 92))
        }
        studioEnvironments[dark] = image
        return image
    }
}
