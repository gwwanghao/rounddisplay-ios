import SceneKit
import SwiftUI
import UIKit

/// 首页顶部的第二台建模：凡尔赛 C5 X（太空银）真车 3D 模型，和方屏 3D 共用 hero 区域。
///
/// 交互和摄影棚环境沿用模型作者交付的 `C5XTurntableView`（单指转台 + 代码合成的 6 面
/// 立方体贴图，不额外往包里塞 .hdr），按 App 现状改了四点：
///   · 背景透明，融进 Moto.canvas，不再是深灰底；
///   · 模型解包放到后台队列、首帧之后才开始，建完淡入——31.5MB 的 usdz 在主线程解析
///     会把首页和切页卡死（和 DeviceStage 同一个处理方式）；
///   · 机位距离按包围盒和画幅算，不再写死 9.4（hero 比全屏矮得多，写死会只看见车顶）；
///   · 去掉双指缩放，只留横向拖动，和方屏那台一致，纵向手势仍然归页面滚动。
///
/// 模型：3D Warehouse「2022 Citroen C5 X」by Ghøst，署名见 THIRD_PARTY_NOTICES.md。
struct CarStage: View {
    var interactive = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unavailable = false

    /// 和方屏那台共用同一个 3D 总开关 squaredisplay.ThreeDStage。
    private static let threeDEnabled: Bool =
        (UserDefaults.standard.object(forKey: "squaredisplay.ThreeDStage") as? Bool) ?? true

    /// 资源在不在包里只查一次，别在 body 里反复 stat。
    private static let bundled: Bool = CarStageController.modelURL != nil

    private var shows3D: Bool { Self.threeDEnabled && Self.bundled && !unavailable }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                // 接地阴影仍是 2D 画的，和 DeviceStage 一致，比真实投影便宜。
                RoundedRectangle(cornerRadius: proxy.size.width * 0.022, style: .continuous)
                    .fill(Color.black.opacity(colorScheme == .dark ? 0.75 : 0.22))
                    .frame(width: proxy.size.width * 0.42, height: proxy.size.height * 0.05)
                    .blur(radius: proxy.size.height * 0.035)
                    .offset(y: proxy.size.height * 0.44)

                if shows3D {
                    CarSceneView(animated: !reduceMotion, interactive: interactive) {
                        unavailable = true
                    }
                } else {
                    // 关掉 3D 或解包失败就退回车模线稿，hero 不会空着。
                    Image("C5XCar")
                        .resizable()
                        .scaledToFit()
                        .padding(.horizontal, proxy.size.width * 0.12)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("凡尔赛 C5 X 车模")
        .accessibilityValue(shows3D ? "3D 建模，横向拖动可转台" : "图片预览")
    }
}

private struct CarSceneView: UIViewRepresentable {
    let animated: Bool
    let interactive: Bool
    let onUnavailable: () -> Void

    func makeCoordinator() -> CarStageController { CarStageController(onUnavailable: onUnavailable) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero, options: nil)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 30
        view.isPlaying = false
        view.rendersContinuously = false
        view.isUserInteractionEnabled = interactive
        view.alpha = 0
        let pan = UIPanGestureRecognizer(target: context.coordinator,
                                        action: #selector(CarStageController.handlePan(_:)))
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        context.coordinator.attach(view: view, animated: animated)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        view.isUserInteractionEnabled = interactive
        context.coordinator.update(view: view, animated: animated)
    }

    static func dismantleUIView(_ view: SCNView, coordinator: CarStageController) {
        coordinator.teardown()
        view.scene = nil
    }
}

@MainActor
final class CarStageController: NSObject, UIGestureRecognizerDelegate {
    /// 车模解一次要一两秒、几十 MB 显存，来回切不该重复付费：解好的节点和合成的
    /// 环境贴图都挂在静态上，重建时只 clone（几何与材质是共享的）。
    private static var cachedModel: SCNNode?
    private static var cachedEnvironment: [UIImage]?

    static let modelURL: URL? = Bundle.main.url(forResource: "Versailles_C5X_silver",
                                                withExtension: "usdz")

    private let scene = SCNScene()
    private let cameraNode = SCNNode()
    private let turntable = SCNNode()
    private weak var sceneView: SCNView?
    /// applyReflectionChannel 复用同一张合成的立方体，不再另算一份。
    private var envFaces: [UIImage] = []
    private let onUnavailable: () -> Void

    private var yaw: Float = 0.62
    private var pitch: Float = 0.16
    private var beginYaw: Float = 0
    private var beginPitch: Float = 0
    private var distance: Float = 9.4
    /// 机位视点抬高量：整台车因此在画面里下移，落到接地阴影上方。
    private var lift: Float = 0
    /// 交付说明里的车模半尺寸（米），量不到包围盒时用它兜底。
    private var halfExtent = SIMD3<Float>(1.084, 0.761, 2.434)
    private var spinTimer: Timer?
    private var lastSpin = Date()
    private var animated = true
    private var scheduled = false
    private var assembled = false

    init(onUnavailable: @escaping () -> Void) {
        self.onUnavailable = onUnavailable
        super.init()
    }

    func attach(view: SCNView, animated: Bool) {
        sceneView = view
        self.animated = animated
        assemble(view: view)
        scheduleLoadIfNeeded()
    }

    func update(view: SCNView, animated: Bool) {
        sceneView = view
        self.animated = animated
        applyCamera()
        if animated { startSpinIfNeeded() } else { stopSpin() }
    }

    func teardown() {
        stopSpin()
        sceneView = nil
    }

    // MARK: 场景骨架

    /// 相机和灯先架好，模型到了解包结果再往转台上挂。
    private func assemble(view: SCNView) {
        guard !assembled else { return }
        assembled = true
        scene.background.contents = UIColor.clear

        let camera = SCNCamera()
        camera.projectionDirection = .vertical
        camera.fieldOfView = 30
        // HDR 的自动曝光会追着高光跑：车转到反光多的角度就越来越亮，像被太阳
        // 晒爆。关掉 HDR 和 bloom，曝光全程恒定（方屏那台也是 wantsHDR = false）。
        camera.wantsHDR = false
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)
        scene.rootNode.addChildNode(turntable)

        // 12-30 四轮：按需求删掉那盏定向光（用户口中的「太阳光」）。金属漆面的亮度
        // 本来就几乎全来自 lightingEnvironment，定向光只是在车身上甩出一条会随转动扫
        // 过的高光带；去掉之后改由环境贴图 + 一盏无方向的环境光补够正常亮度。
        // 12-31 八轮：320 → 110。环境光是无方向的，金属件（车身/镀铬/轮毂 metal=1）
        // 拿不到它的漫反射，真正被它抬起来的只有玻璃、黑饰条、轮胎、内饰这些非金属 —— 也
        // 就是「蒙了一层白雾」的直接来源。按真实照片量过（work/ref/c5x_c.jpg：玻璃亮度
        // p50 39~44、车顶黑件 p50 74），这两类必须压到很低，所以只留一点补光给暗部细节。
        let fill = SCNLight()
        fill.type = .ambient
        // 十二轮 110 → 155：八轮那版把暗部一起压死了，整车发闷。这盏是无方向的环境光，
        // 抬它只补暗部细节，不会像定向光那样在车身上扫出一条会跑的高光带。
        fill.intensity = 155
        fill.castsShadow = false
        let fillNode = SCNNode()
        fillNode.light = fill
        scene.rootNode.addChildNode(fillNode)

        view.scene = scene
        view.pointOfView = cameraNode
        applyCamera()
    }

    private func scheduleLoadIfNeeded() {
        guard !scheduled else { return }
        scheduled = true
        Task { [weak self] in
            guard let self else { return }
            // 给首帧和转场动画让路，再开始啃这批几何。
            try? await Task.sleep(nanoseconds: 240_000_000)
            MainWatchdog.mark("car stage load begin")
            let outcome = await Self.load()
            guard let model = outcome.model else {
                MainWatchdog.mark("car stage unavailable")
                Diag.log("CAR STAGE unavailable \((Self.modelURL?.lastPathComponent ?? "missing"))")
                self.onUnavailable()
                return
            }
            if let faces = outcome.environment {
                self.envFaces = faces
                self.scene.lightingEnvironment.contents = faces
                // 12-31 八轮：1.45 → 0.45（用户指定）。模型交付说明本来就把
                // lightingEnvironment.intensity 的可用区间写在 0.8~1.0，1.45 是四轮删掉定向光
                // 之后为了补亮度硬抬上去的，副作用就是把玻璃、黑饰条、阴影面整体提灰 —— 就是
                // 「雾蒙蒙」。这张立方体贴图是 8bit 合成的（不是 .hdr），所以 0.45 乘完之后
                // 最亮的顶棚灯格（线性 1.0）落在 sRGB ≈ 179，正好等于实车照片里车身银的
                // 中位数（work/ref/c5x_c.jpg 量到 p50 174~180），而四周的天空格被压到很暗，
                // 明暗跨度反而比 1.45 那版更接近真车。亮度补偿改在 studioRadiance() 里做。
                self.scene.lightingEnvironment.intensity = 0.45
            }
            self.mount(model)
            MainWatchdog.mark("car stage mounted")
            self.applyCamera()
            self.startSpinIfNeeded()
            guard let view = self.sceneView else { return }
            UIView.animate(withDuration: 0.32, delay: 0, options: [.curveEaseOut]) {
                view.alpha = 1
            }
        }
    }

    private static func load() async -> (model: SCNNode?, environment: [UIImage]?) {
        if let cached = cachedModel { return (cached.clone(), cachedEnvironment) }
        guard let url = modelURL else { return (nil, cachedEnvironment) }
        let decoded: (model: SCNNode?, environment: [UIImage]?) = await withCheckedContinuation {
            continuation in
            // USDA 是纯文本几何，31.5MB 解析 + 6 张立方体贴图合成都不能放主线程。
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: (decode(url), studioCubeMap(size: 256)))
            }
        }
        cachedModel = decoded.model
        if cachedEnvironment == nil { cachedEnvironment = decoded.environment }
        return (decoded.model?.clone(), decoded.environment)
    }

    private static func decode(_ url: URL) -> SCNNode? {
        guard let loaded = try? SCNScene(url: url, options: [.checkConsistency: false]) else { return nil }
        let container = SCNNode()
        loaded.rootNode.childNodes.forEach { container.addChildNode($0) }
        return container.childNodes.isEmpty ? nil : container
    }

    /// 车体几何中心挪到原点：转台绕原点才是原地自转，不然会绕车头甩。
    /// 量不到包围盒就沿用交付说明里的尺寸（导出时已经做过回中）。
    private func mount(_ model: SCNNode) {
        let lo = model.boundingBox.min
        let hi = model.boundingBox.max
        let size = SIMD3<Float>(Float(hi.x - lo.x), Float(hi.y - lo.y), Float(hi.z - lo.z))
        if simd_length(size) > 0.001 {
            halfExtent = size / 2
            model.position = SCNVector3(-Float(lo.x + hi.x) / 2,
                                        -Float(lo.y + hi.y) / 2,
                                        -Float(lo.z + hi.z) / 2)
        }
        retintBodyPaint(model)
        polishGlass(model)
        applyReflectionChannel(model)
        turntable.addChildNode(model)
    }

    /// 只重写车身漆：sRGB #B7BBC0（183/187/192）。这是模型交付说明里写死的官方
    /// 太空银值（linearRGB 0.4824/0.5019/0.5216；UIColor 走 sRGB，SceneKit 自己转换，
    /// 所以这里直接填官方十六进制，不再手写线性值）。档位演进
    /// #CCD2D7 → #B4B3B6 → #9C9B9E → #8A8A8B → 本轮。
    ///
    /// 12-31 八轮：上一档 #8A8A8B（138）是六轮按「再暗一点、偏灰一点」定的，结果和实车
    /// 照片里车身的**阴影面**一个亮度（work/ref/c5x_c.jpg 机盖亮度 p5/p25/p50 =
    /// 135/152/174、侧围 101/151/171），受光面本该到 254，所以看起来「银的地方不够亮」。
    /// 抬到官方 #B7BBC0（均值 187）之后正好落在照片的中位到上四分位之间。
    ///
    /// 12-31 十五轮修正：上面那句「其余三件保持模型导出的亮银值」是错的根因 —— 保持
    /// 原值不等于亮，0.500/0.687 这两档反射到的天空本来就被压得很暗，所以轮毂和镀铬
    /// 连发四轮「还是发暗」。窗口改成 0.44 起分三档，见下面的分档实现。
    /// 注意重刷要幂等：色值均值 0.735 仍在下面 0.72~0.85 的窗口里（缓存的 clone 会二次
    /// 进入本函数），色差 0.035 也没超过 0.06，所以第二遍命中后写的还是同一个颜色。
    ///
    /// 12-30 七轮重要修正：上一版亮度门是 0.40 < bright < 0.85，实测把模型里 4 个金属
    /// 材质一起吃掉了（逐值核过 Versailles_C5X_silver.usdz 的 default.usda）——
    ///   · Material_29 0.761/0.776/0.791 rough 0.10 metal 1  Object_18 2.16×1.17×4.84 = 车身外壳
    ///   · Material_22 0.672/0.687/0.701 rough 0.16 metal 1  Object_9  轮组（与近黑轮胎 Object_10 同框）
    ///   · Material_37 0.680/0.680/0.680 rough 0.12 metal 1  Object_28 2.15×0.12×0.09 横向镀铬条
    ///   · Material_25 0.474/0.497/0.527 rough 0.13 metal 1  Object_12 侧裙 / 骨架
    /// 所以五轮那次压暗连同轮毂与镀铬件一起变暗了。亮度下限从 0.40 抬到 0.72 之后，
    /// 只有车身外壳（0.776）落在窗口里，其余三件（0.687 / 0.680 / 0.500）保持模型
    /// 导出的亮银值，就是用户说的「原本的银色镀铬件和轮毂」。轮胎（近黑）、玻璃、
    /// 红色尾灯、蓝色饰件 Material_36（色差 0.30）和贴图材质依旧不会命中（玻璃另走
    /// polishGlass，那边的金属度是 0）。
    private func retintBodyPaint(_ root: SCNNode) {
        let silver = UIColor(red: 183.0 / 255, green: 187.0 / 255, blue: 192.0 / 255, alpha: 1)
        let chrome = UIColor(red: 207.0 / 255, green: 211.0 / 255, blue: 216.0 / 255, alpha: 1)
        let rubber = UIColor(red: 44.0 / 255, green: 46.0 / 255, blue: 50.0 / 255, alpha: 1)
        root.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for material in geometry.materials {
                guard let color = material.diffuse.contents as? UIColor else { continue }
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                color.getRed(&r, green: &g, blue: &b, alpha: &a)
                let metal = (material.metalness.contents as? CGFloat) ?? 0
                let rough = (material.roughness.contents as? CGFloat) ?? 1
                let bright = (r + g + b) / 3
                guard metal >= 0.85, max(r, g, b) - min(r, g, b) <= 0.06 else { continue }
                if metal >= 0.9, rough <= 0.20 {
                    // 0.44~0.62 侧裙蒙皮、0.62~0.72 轮毂与镀铬条、0.72~0.80 车顶外壳。
                    // 中间那档给 #CFD3D8 是因为轮毂/镀铬反射的是位置更暗的侧向天空，
                    // 同色值反而比外壳暗一截；离线复算分区中位数 轮毂 19→142、
                    // 镀铬 22→148、侧裙 32→159（实车照片侧围 p50 171）。
                    // 窗口全部写死上下界 + 绝对值 = 幂等：#B7BBC0 均值 0.735 回到第一档，
                    // #CFD3D8 均值 0.829 落在所有窗口之外，缓存 clone 二次进入不会被改第二遍。
                    if bright >= 0.72, bright < 0.80 {
                        material.diffuse.contents = silver
                    } else if bright >= 0.62, bright < 0.72 {
                        material.diffuse.contents = chrome
                    } else if bright >= 0.44, bright < 0.62 {
                        material.diffuse.contents = silver
                    }
                } else if metal >= 0.85, rough <= 0.40, bright < 0.02 {
                    // 轮胎在模型里是 metal 0.9 + diffuse 纯黑，反射不到天空所以是死黑
                    // （照片里轮胎 p50 约 30）。改哑光深灰走漫反射，不再吃镜面。
                    material.diffuse.contents = rubber
                    material.metalness.contents = CGFloat(0.2)
                    material.roughness.contents = CGFloat(0.62)
                }
            }
        }
    }

    /// 玻璃另算：模型里三块车窗是 default.usda 逐值核过的
    ///   · Material_28 diffuse 0/0/0  metal 0 rough 0.06 opacity 0.545
    ///   · Material_35 同色             rough 0.08 opacity 0.525
    ///   · Material_38 同色             rough 0.10 opacity 0.506
    /// 用户说的「不够透亮」在这套参数上表现为两件事：一是 rough 0.06~0.10 在
    /// SceneKit 里把顶棚灯糊成一整片奶白（照片里玻璃的镜面高光是一条硬边白带），
    /// 二是 opacity 0.5 左右让车内浅色内饰透出来，把挡风抬成灰蓝。实车照片
    /// （work/ref/c5x_c.jpg）挡风亮度 p50 = 44、侧窗 39，比车身阴影面还暗一档，
    /// 所以这里把 roughness 收到 0.02、transparency 降到 0.32（比原来的 0.51~0.55
    /// 更透，透出来的是深色车内），漫反射压到接近纯黑避免再吃一次环境光。
    /// 命中条件要求「本来就半透明 + 非金属 + 低粗糙 + 深色」，镀铬/车身（metal 1）、
    /// 黑饰条 Material_26（rough 0.28、不透明）、轮胎（metal 0.9）都进不来。
    /// 全部写绝对值，缓存 clone 二次进入结果不变。
    private func polishGlass(_ root: SCNNode) {
        root.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for material in geometry.materials {
                guard let color = material.diffuse.contents as? UIColor else { continue }
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                color.getRed(&r, green: &g, blue: &b, alpha: &a)
                let metal = (material.metalness.contents as? CGFloat) ?? 0
                let rough = (material.roughness.contents as? CGFloat) ?? 1
                let bright = (r + g + b) / 3
                guard min(a, CGFloat(material.transparency)) < 0.99,
                      metal < 0.3, rough <= 0.20, bright < 0.25 else { continue }
                material.lightingModel = .physicallyBased
                material.diffuse.contents = UIColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1)
                material.metalness.contents = CGFloat(0)
                material.roughness.contents = CGFloat(0.02)
                material.transparency = 0.32
            }
        }
    }

    /// 十五轮新增：给金属单开一条 `SCNMaterial.reflective` 通道，绕开环境光的天花板。
    /// 十四轮把这条链算到底：贴图是 8bit（峰值只能存到线性 1.0）×
    /// `lightingEnvironment.intensity` 0.45（八轮用户钉死）× 金属自身的银色色调，三层乘完
    /// 侧面只到 sRGB 50~80。也就是说"亮度加不上去"不是参数不够大，是这条路封顶了，
    /// 而抬 intensity 和换 HDR 都要动用户定过的东西。`material.reflective.contents`
    /// 独立于 lightingEnvironment、自带 reflective.intensity，于是车身/镀铬给 2.6、
    /// 玻璃给 0.72、其余金属 1.8，非金属一律不接管（继续吃 0.45 那条路，黑饰条 p50 37、
    /// 内饰 27 都还压得住，不会回到八轮之前的「蒙白雾」）。
    /// 未命中的显式清空 + 全写绝对值，缓存 clone 二次进入结果不变。
    private func applyReflectionChannel(_ root: SCNNode) {
        guard envFaces.count == 6 else { return }
        let faces = envFaces
        root.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for material in geometry.materials {
                guard let color = material.diffuse.contents as? UIColor else { continue }
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                color.getRed(&r, green: &g, blue: &b, alpha: &a)
                let metal = (material.metalness.contents as? CGFloat) ?? 0
                let rough = (material.roughness.contents as? CGFloat) ?? 1
                let bright = (r + g + b) / 3
                let neutral = max(r, g, b) - min(r, g, b) <= 0.06
                material.reflective.contents = nil
                if metal >= 0.9, rough <= 0.20, bright >= 0.44, neutral {
                    material.reflective.contents = faces
                    material.reflective.intensity = 2.6
                } else if metal < 0.3, rough <= 0.20, bright < 0.25,
                          min(a, CGFloat(material.transparency)) < 0.99 {
                    material.reflective.contents = faces
                    material.reflective.intensity = 0.72
                } else if metal >= 0.85 {
                    material.reflective.contents = faces
                    material.reflective.intensity = 1.8
                }
            }
        }
    }

    // MARK: 机位

    /// 机位距离按包围盒和当前画幅算：hero 比全屏矮得多，写死距离就只能看见一条车顶。
    /// 横向用「不管转到哪个角度都不会超出」的对角半宽，转台时画面才不会忽远忽近。
    private func applyCamera() {
        let width = Float(max(sceneView?.bounds.width ?? 1, 1))
        let height = Float(max(sceneView?.bounds.height ?? 1, 1))
        let halfV = tan(Float.pi / 12)
        let halfH = halfV * max(width / height, 0.4)
        let lateral = (halfExtent.x * halfExtent.x + halfExtent.z * halfExtent.z).squareRoot()
        let vertical = halfExtent.y + lateral * abs(sin(pitch))
        // 0.94 -> 1.00：上一档放得过开，整车贴到了画幅边，收 6% 回来留出呼吸。
        // 约束轴仍是侧向，纵向只占约六成半画幅，所以车头车尾都还在画面里。
        distance = max(lateral / max(halfH, 0.01), vertical / max(halfV, 0.01)) * 1.00
        // 0.20 -> 0.16：放大之后视点抬高量收一点，不然车底下沿会被画面裁掉。
        lift = distance * halfV * 0.16

        let cp = cos(pitch)
        let sp = sin(pitch)
        cameraNode.position = SCNVector3(distance * cp * sin(yaw), distance * sp, distance * cp * cos(yaw))
        cameraNode.look(at: SCNVector3(0, lift, 0), up: SCNVector3(0, 1, 0),
                        localFront: SCNVector3(0, 0, -1))
        cameraNode.camera?.zNear = max(0.02, Double(distance) * 0.02)
        cameraNode.camera?.zFar = Double(distance) * 10 + 20
    }

    // MARK: 交互

    @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let host = gesture.view else { return }
        let view = host as? SCNView
        let translation = gesture.translation(in: host)
        switch gesture.state {
        case .began:
            beginYaw = yaw
            beginPitch = pitch
            view?.preferredFramesPerSecond = 60
            stopSpin()
        case .changed:
            yaw = beginYaw - 2 * Float.pi * Float(translation.x) / max(Float(host.bounds.width), 1)
            pitch = min(0.42, max(-0.10, beginPitch + Float.pi * Float(translation.y) / max(Float(host.bounds.height), 1)))
            applyCamera()
        default:
            view?.preferredFramesPerSecond = 30
            startSpinIfNeeded()
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // 只有横向占优的拖动才转车，纵向的留给 ScrollView 滚动。
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
        let velocity = pan.velocity(in: view)
        return abs(velocity.x) > abs(velocity.y) * 1.2
    }

    // MARK: 转台

    private func startSpinIfNeeded() {
        guard animated, spinTimer == nil, turntable.childNodes.isEmpty == false else { return }
        lastSpin = Date()
        let timer = Timer(timeInterval: 1.0 / 30.0, target: self, selector: #selector(tick),
                          userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        spinTimer = timer
    }

    private func stopSpin() {
        spinTimer?.invalidate()
        spinTimer = nil
    }

    @objc private func tick() {
        guard let view = sceneView, view.window != nil else { return }
        let now = Date()
        let delta = Float(min(0.1, now.timeIntervalSince(lastSpin)))
        lastSpin = now
        yaw -= delta * 0.16
        applyCamera()
    }

    // MARK: 程序化摄影棚环境（模型作者交付代码，原样保留）

    /// 生成 6 面立方体贴图：有层次的地面 + 亮顶棚柔光箱 + 两侧竖条灯。
    /// 车身 metallic=1.0，没有环境反射会渲染成黑色，所以宁可现算也不往包里塞 .hdr。
    /// 12-30 四轮：底光从 0.012 抬到 0.09（原来的值折成 8bit 只有 7/255，车身下半身
    /// 直接糊成黑），顶棚不动，所以高光依旧有层次。
    /// 12-31 八轮：环境强度从 1.45 降到 0.45，所以这里改成「灯更小更白、周围更暗」——
    /// 顶棚灯与竖条灯都抬到编码后 255（饱和成纯白），天空基底与地平线冷色带反而压低，
    /// 这样乘完 0.45 之后：正对灯的高光 ≈ 179、侧面反射 ≈ 60~90，明暗跨度按实车照片
    /// （work/ref/c5x_c.jpg：车身 p5 135 / p50 174 / 高光 254）拉开，而不是整体提灰。
    /// 12-31 十二轮：八轮那版暗部压过头，整车看着发闷。亮度加在"灯"上而不是加在
    /// 环境强度上（`lightingEnvironment.intensity` 保持用户指定的 0.45）：基底与
    /// 增益一起抬约三分之一，顶棚起亮位置回退到 0.57、竖条灯加宽到 0.14，受光面
    /// 重新回到照片里的 240+，侧面从 60~90 抬到 110~150；被嫌过的地平线冷色带
    /// 仍然只给 0.12——雾感来自它，不来自灯的亮度。
    /// 12-31 十四轮：还是暗。把这条链算到底了——立方体贴图是 8bit（最亮只能存到
    /// 1.0），`lightingEnvironment.intensity` 又钉在 0.45，车身 `metalness=1` 的镜面
    /// 反射还要再乘一遍官方太空银 #B7BBC0 的色调（均值 0.72）。三层乘完，车身上能
    /// 到的线性亮度就是 1.0 × 0.45 × 0.72 = 0.324，折回 sRGB ≈ 165 —— 只有正对灯
    /// 那一条；侧面反射的是天空基底，编码后 26~45 那档，落到 sRGB 只有 50~80，而实车
    /// 照片车身中位是 174。所以十四轮这版把亮度加在"天空基底与渐变"上（侧面真正反射
    /// 的那一段），灯只加宽不加压不下的峰值：基底 0.048 → 0.130、渐变 0.145 → 0.620、
    /// 顶棚起亮 0.57 → 0.48、竖条灯 σ 0.14 → 0.17 且增益 1.85 → 2.60。地平线冷色带
    /// 只从 0.12 抬到 0.15（雾感来自它），那盏无方向环境光仍是 155 不再往上加
    /// （八轮量过：非金属被它抬起来就是「蒙白雾」）。
    /// 再往照片那种亮度走只有两条路，都动到了用户定过的东西，等用户点头再做：
    ///   · `lightingEnvironment.intensity` 从 0.45 抬回 1.0 上下（八轮就是因为它才发雾）；
    ///   · 环境贴图换成浮点/HDR（现在这张是 8bit，灯的峰值被 255 卡死）。
    /// 12-31 十五轮：这两条都没动，改走第三条 —— 侧面反射到的天空基底再抬一档
    /// （0.130 → 0.400，渐变 0.620 → 0.320 补回落差，总峰值不变），同时用
    /// applyReflectionChannel 给金属单独接一条不受 0.45 限制的反射通道；地平线冷色带
    /// 从 0.15 收回 0.10。顶棚灯和两条竖灯的增益保持十四轮的值。
    private static func studioCubeMap(size: Int) -> [UIImage] {
        // 面顺序必须是 +X -X +Y -Y +Z -Z
        let dirs: [(CGFloat, CGFloat) -> (CGFloat, CGFloat, CGFloat)] = [
            { u, v in (1, v, -u) }, { u, v in (-1, v, u) },
            { u, v in (u, 1, -v) }, { u, v in (u, -1, v) },
            { u, v in (u, v, 1) }, { u, v in (-u, v, -1) },
        ]
        return dirs.map { face in
            let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: size * size * 4)
            defer { bytes.deallocate() }
            for py in 0..<size {
                for px in 0..<size {
                    let u = CGFloat(px) / CGFloat(size - 1) * 2 - 1
                    let v = CGFloat(py) / CGFloat(size - 1) * 2 - 1
                    let (x, y, z) = face(u, v)
                    let len = (x * x + y * y + z * z).squareRoot()
                    let c = studioRadiance(dx: x / len, dy: y / len, dz: z / len)
                    let i = (py * size + px) * 4
                    bytes[i] = UInt8(encode(c.r))
                    bytes[i + 1] = UInt8(encode(c.g))
                    bytes[i + 2] = UInt8(encode(c.b))
                    bytes[i + 3] = 255
                }
            }
            let ctx = CGContext(data: bytes, width: size, height: size, bitsPerComponent: 8,
                                bytesPerRow: size * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return UIImage(cgImage: ctx.makeImage()!)
        }
    }

    /// 压成 8bit 前先做一条软肩曲线，保住顶棚灯和暗地面都还有层次。
    private static func encode(_ x: CGFloat) -> Int {
        let v = x <= 0 ? 0 : (x * (x + 0.6) / (x * x + 0.9 + 0.001))
        return Int((max(0, min(1, v)) * 255).rounded())
    }

    private static func studioRadiance(dx: CGFloat, dy: CGFloat, dz: CGFloat)
        -> (r: CGFloat, g: CGFloat, b: CGFloat)
    {
        // 基础：地面暗 -> 天顶渐亮。八轮把这一档整体收暗（0.090 → 0.030、增益
        // 0.16/0.17/0.20 → 0.10/0.11/0.14）：它贡献的是「无处不在的弱反射」，
        // 也就是雾感的主体。十二轮回抬到 0.048 + 0.145/0.155/0.19，十四轮再抬到
        // 0.130 + 0.620/0.660/0.740 —— 车身侧面反射的正是这一段，8bit 顶棚灯的峰值
        // 再高也照不到侧围，只有把天空基底与渐变抬起来侧围才亮得起来。
        let t = max(0, min(1, (dy + 1) * 0.5))
        var r = 0.400 + 0.320 * t * t
        var g = 0.410 + 0.350 * t * t
        var b = 0.430 + 0.400 * t * t

        // 顶棚主柔光箱：起亮位置 0.57 → 0.48，白区更宽（增益本来就编码到饱和，
        // 抬增益没有意义，扩面积才有）。车身上的反光仍是一条边界清楚的白带。
        let ceiling = smoothstep(0.48, 0.86, dy)
        r += 2.40 * ceiling; g += 2.44 * ceiling; b += 2.50 * ceiling

        // 地平线冷色反光带：0.12 → 0.15。这条带正好落在车身侧面（视线水平方向），
        // 上一版把整个侧围提成蓝灰，是「不够亮又发雾」的另一半原因，所以只跟着一动。
        let horizon = exp(-pow((dy - 0.02) / 0.07, 2)) * 0.10
        r += horizon * 0.8; g += horizon * 0.95; b += horizon * 1.15

        // 两侧竖条灯（车身长边的高光来源）：σ 0.14 → 0.17、增益 1.85 → 2.60、下沿
        // -0.08 → -0.12，让高光带更宽、往下多漏一点点，侧围上半截跟着抬。
        let az = atan2(dz, dx)
        for center in [CGFloat.pi * 0.33, -CGFloat.pi * 0.33] {
            var d = abs(az - center)
            d = min(d, 2 * .pi - d)
            let strip = exp(-pow(d / 0.17, 2)) * smoothstep(-0.12, 0.50, dy) * 2.60
            r += strip; g += strip * 0.97; b += strip * 0.92
        }
        return (r, g, b)
    }

    private static func smoothstep(_ e0: CGFloat, _ e1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = max(0, min(1, (x - e0) / (e1 - e0)))
        return t * t * (3 - 2 * t)
    }
}
