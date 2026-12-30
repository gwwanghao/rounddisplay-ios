import SceneKit
import SwiftUI
import UIKit

/// A real-time 3D render of the ESP-Mosaico head unit. The body is built from
/// parametric extrusions rather than a surface of revolution: a square 2.16"
/// module inside a black 3D-printed case, with the board showing through it. The
/// panel mirrors the face the hardware is showing. Drag sideways to turn it.
struct DeviceStage: View {
    var face: RoundFace
    var interactive = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                // Soft contact shadow, drawn in 2D so it stays cheap and clean.
                // A square footprint replaces the ellipse that matched the old
                // round case.
                RoundedRectangle(cornerRadius: proxy.size.width * 0.022, style: .continuous)
                    .fill(Color.black.opacity(colorScheme == .dark ? 0.75 : 0.22))
                    .frame(width: proxy.size.width * 0.30, height: proxy.size.height * 0.055)
                    .blur(radius: proxy.size.height * 0.035)
                    .offset(y: proxy.size.height * 0.40)

                DeviceSceneView(
                    face: face,
                    interactive: interactive,
                    animated: !reduceMotion,
                    isDark: colorScheme == .dark
                )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mosaico 方屏")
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

private struct DeviceSceneView: UIViewRepresentable {
    let face: RoundFace
    let interactive: Bool
    let animated: Bool
    let isDark: Bool

    func makeCoordinator() -> DeviceSceneController { DeviceSceneController() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero, options: nil)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling4X
        // SceneKit draws on changes. A drag raises the frame-rate ceiling.
        view.preferredFramesPerSecond = 30
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.cameraNode
        view.isPlaying = false
        view.rendersContinuously = false
        view.isUserInteractionEnabled = interactive
        // The scene is built after the presenting transition commits, so the
        // model fades in instead of stalling the launch or sheet animation.
        view.alpha = 0
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(DeviceSceneController.handlePan(_:)))
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        context.coordinator.attach(view: view, face: face, dark: isDark, animated: animated)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        view.isUserInteractionEnabled = interactive
        context.coordinator.update(face: face, dark: isDark, animated: animated, view: view)
    }

    static func dismantleUIView(_ view: SCNView, coordinator: DeviceSceneController) {
        coordinator.stopSpin()
        view.isPlaying = false
        view.scene = nil
    }
}

@MainActor
final class DeviceSceneController: NSObject, UIGestureRecognizerDelegate {
    let scene = SCNScene()
    let cameraNode = SCNNode()

    private let turntable = SCNNode()   // user drag
    private let floatNode = SCNNode()   // idle motion
    private let device = SCNNode()
    private let screenMaterial = SCNMaterial()
    private var paintedFace: RoundFace?
    private var lastPaint = Date.distantPast
    private var isDark: Bool?
    private var idleMotion: Bool?
    private var dragStart = SCNVector3Zero
    private var spinTimer: Timer?
    private var lastSpin = Date()
    private var dragging = false

    private var scheduled = false
    private var didBuild = false
    private var pendingFace: RoundFace?
    private var desiredDark = false
    private var desiredAnimated = true
    private weak var sceneView: SCNView?

    // MARK: ESP-Mosaico envelope, in millimetres
    //
    // The panel is 2.16" on the diagonal and square at 480 × 480, so the active
    // area is 2.16 × 25.4 / √2 ≈ 38.8 mm on a side. Everything around it comes
    // from the Espressif product render and the Mosaico FAQ: a near-borderless
    // square AMOLED module in a black 3D-printed case, three physical
    // keys (BOOT left of USB-C, power right of it, AI at the top corner), and a
    // magnetic expansion face with pogo pins on each flank.
    private let screenSide: Float = 38.8
    private let screenCorner: Float = 3.4
    private let moduleSide: Float = 43.6
    private let moduleCorner: Float = 4.6
    private let moduleFront: Float = 5.0
    private let moduleBack: Float = 1.2
    private let caseSide: Float = 49.5
    private let caseCorner: Float = 6.2
    private let caseHalf: Float = 4.7
    private let boardSide: Float = 47.2
    private let boardCorner: Float = 5.4
    private let boardFront: Float = 1.2
    private let boardBack: Float = -0.4

    // Less yaw than the round case took: a flat square panel goes from lit
    // display to black slab as soon as it turns away from the camera.
    private let restAngles = SCNVector3(-0.16, -0.40, -0.03)
    private lazy var pcb = Self.finish(0.045, metal: 0.06, roughness: 0.74)
    private lazy var mask = Self.finish(0.018, metal: 0.10, roughness: 0.55)
    private lazy var shield = Self.finish(0.80, metal: 0.95, roughness: 0.30)
    private lazy var darkShield = Self.finish(0.30, metal: 0.80, roughness: 0.42)
    private lazy var steel = Self.finish(0.72, metal: 0.96, roughness: 0.24)
    private lazy var gold = Self.goldFinish()
    private lazy var portVoid = Self.finish(0.02, metal: 0.0, roughness: 0.90)
    private lazy var keyPlate = Self.finish(red: 0.93, green: 0.45, blue: 0.10,
                                            metal: 0.25, roughness: 0.55)
    private lazy var silk = Self.finish(0.86, metal: 0.0, roughness: 0.62)
    private lazy var acrylic = Self.acrylicFinish()
    private lazy var glass = Self.coverFinish()

    override init() {
        super.init()
    }

    /// Defers the expensive geometry and studio-environment work until after
    /// SwiftUI has committed the first frame. A fresh push or cold launch then
    /// keeps its animation and the model simply fades in.
    func attach(view: SCNView, face: RoundFace, dark: Bool, animated: Bool) {
        sceneView = view
        pendingFace = face
        desiredDark = dark
        desiredAnimated = animated
        scheduleBuildIfNeeded()
    }

    func update(face: RoundFace, dark: Bool, animated: Bool, view: SCNView) {
        sceneView = view
        pendingFace = face
        desiredDark = dark
        desiredAnimated = animated
        guard didBuild else {
            scheduleBuildIfNeeded()
            return
        }
        applyPending()
    }

    private func scheduleBuildIfNeeded() {
        guard !scheduled else { return }
        scheduled = true
        Task { [weak self] in
            guard let self else { return }
            // Give the launch overlay and the first frame a clean run before
            // the geometry work starts.
            try? await Task.sleep(nanoseconds: 240_000_000)
            MainWatchdog.mark("stage build begin")
            await self.buildScene()
            MainWatchdog.mark("stage build done")
            self.didBuild = true
            self.applyPending()
            guard let view = self.sceneView else { return }
            UIView.animate(withDuration: 0.32, delay: 0, options: [.curveEaseOut]) {
                view.alpha = 1
            }
        }
    }

    private func applyPending() {
        guard pendingFace != nil else { return }
        setAppearance(dark: desiredDark)
        setIdleMotion(desiredAnimated)
        startSpinIfNeeded()
        showScreen()
    }

    private static func finish(_ value: CGFloat, metal: CGFloat, roughness: CGFloat) -> SCNMaterial {
        finish(red: value, green: value, blue: value, metal: metal, roughness: roughness)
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

    private static func goldFinish() -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = UIColor(red: 0.83, green: 0.63, blue: 0.24, alpha: 1)
        material.metalness.contents = 1.0
        material.roughness.contents = 0.26
        return material
    }

    /// The printed case is the only translucent part, and it is printed in black:
    /// `dualLayer` draws its far walls before the near ones and it never writes
    /// depth, so the board inside stays readable from every angle.
    private static func acrylicFinish() -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = UIColor.black
        material.metalness.contents = 0.0
        material.roughness.contents = 0.10
        material.transparency = 0.30
        material.transparencyMode = .dualLayer
        material.isDoubleSided = true
        return material
    }

    private static func coverFinish() -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .blinn
        material.diffuse.contents = UIColor(white: 0.010, alpha: 1)
        material.specular.contents = UIColor(white: 0.19, alpha: 1)
        material.shininess = 0.7
        material.reflective.contents = UIColor.white
        material.reflective.intensity = 0.075
        return material
    }

    private func buildScene() async {
        MainWatchdog.mark("stage scene begin")
        scene.background.contents = UIColor.clear
        let camera = SCNCamera()
        camera.projectionDirection = .vertical
        camera.fieldOfView = 20
        camera.zNear = 10
        camera.zFar = 400
        camera.wantsHDR = false
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, 176)
        scene.rootNode.addChildNode(cameraNode)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 430
        key.eulerAngles = SCNVector3(-0.61, -0.62, 0)
        scene.rootNode.addChildNode(key)
        let sideLight = SCNNode()
        sideLight.light = SCNLight()
        sideLight.light?.type = .directional
        sideLight.light?.intensity = 420
        sideLight.eulerAngles = SCNVector3(0.21, 1.18, 0)
        scene.rootNode.addChildNode(sideLight)
        scene.rootNode.addChildNode(turntable)
        turntable.addChildNode(floatNode)
        floatNode.addChildNode(device)
        device.eulerAngles = restAngles
        // Yield between chunks so the loading spinner keeps animating instead
        // of freezing while the plates are tessellated.
        await Task.yield()

        // MARK: Display module
        //
        // The CO5300 assembly sits proud of the case front: a black mask
        // frame, cover glass over it, and the emitting panel inset in both.
        // Emission carries the live face, so only its lit pixels show.
        addSlab(roundedRect(side: moduleSide, corner: moduleCorner),
                depth: moduleFront - moduleBack, bevel: 0.35,
                z: (moduleFront + moduleBack) / 2, mask)
        addSlab(roundedRect(side: moduleSide - 1.4, corner: moduleCorner - 0.7),
                depth: 0.55, bevel: 0.24, z: moduleFront - 0.14, glass)
        // Inactive border beneath the emitting area, so the rounded corners of
        // the glass read as glass rather than a cropped photograph.
        addSlab(roundedRect(side: screenSide + 1.6, corner: screenCorner + 0.8),
                depth: 0.25, bevel: 0.07, z: moduleFront - 0.02, portVoid)

        let face = SCNPlane(width: CGFloat(screenSide), height: CGFloat(screenSide))
        face.cornerRadius = CGFloat(screenCorner)
        face.cornerSegmentCount = 12
        screenMaterial.lightingModel = glass.lightingModel
        screenMaterial.diffuse.contents = glass.diffuse.contents
        screenMaterial.roughness.contents = glass.roughness.contents
        screenMaterial.specular.contents = glass.specular.contents
        screenMaterial.shininess = glass.shininess
        screenMaterial.reflective.contents = glass.reflective.contents
        screenMaterial.reflective.intensity = glass.reflective.intensity
        face.materials = [screenMaterial]
        let panel = SCNNode(geometry: face)
        panel.position = SCNVector3(0, 0, moduleFront + 0.10)
        device.addChildNode(panel)
        MainWatchdog.mark("stage scene panel done")
        await Task.yield()

        // MARK: Board and the silhouette seen through the case
        addSlab(roundedRect(side: boardSide, corner: boardCorner),
                depth: boardFront - boardBack, bevel: 0.12,
                z: (boardFront + boardBack) / 2, pcb)
        addSlab(roundedRect(width: 25.0, height: 20.4, corner: 1.2),
                depth: 1.10, bevel: 0.14, z: boardBack - 0.55, shield,
                offset: SIMD2(-7.6, 1.6))
        addSlab(roundedRect(width: 12.6, height: 12.6, corner: 1.0),
                depth: 0.90, bevel: 0.12, z: boardBack - 0.45, darkShield,
                offset: SIMD2(12.8, 11.2))
        addSlab(roundedRect(width: 15.4, height: 9.2, corner: 1.0),
                depth: 0.70, bevel: 0.10, z: boardBack - 0.35, shield,
                offset: SIMD2(11.4, -6.4))
        addSilkscreen("ESP-Mosaico", width: 21.0, z: boardBack - 1.13, at: SIMD2(-4.0, 14.5))
        addSilkscreen("Curiosity V1.2", width: 13.0, z: boardBack - 1.13, at: SIMD2(-2.0, -14.0))
        MainWatchdog.mark("stage scene board done")
        await Task.yield()

        // MARK: Case
        //
        // An open-front tray rather than a closed box: capping it would lay a
        // translucent film across the live screen.
        let shell = addSlab(roundedRect(side: caseSide, corner: caseCorner),
                            depth: caseHalf * 2, bevel: 0.85, z: 0, acrylic,
                            frontCap: false)
        shell.renderingOrder = 100
        MainWatchdog.mark("stage scene shell done")
        await Task.yield()

        // MARK: Edges
        //
        // Bottom: USB-C with BOOT to its left and the power key to its right,
        // exactly as Espressif documents the three physical keys. Top: the AI
        // key, offset toward one corner.
        let bottom = facePivot(.bottom)
        addSlab(roundedRect(width: 9.4, height: 3.6, corner: 1.7),
                depth: 1.60, bevel: 0.22, z: 0.20, steel, parent: bottom)
        addSlab(roundedRect(width: 7.8, height: 2.2, corner: 1.0),
                depth: 0.70, bevel: 0.10, z: 0.45, portVoid, parent: bottom)
        addSlab(roundedRect(side: 3.4, corner: 1.2), depth: 0.90, bevel: 0.16, z: 0.25,
                keyPlate, offset: SIMD2(-9.8, 0.4), parent: bottom)
        addSlab(roundedRect(side: 3.4, corner: 1.2), depth: 0.90, bevel: 0.16, z: 0.25,
                keyPlate, offset: SIMD2(9.8, 0.4), parent: bottom)

        let top = facePivot(.top)
        addSlab(roundedRect(side: 4.0, corner: 1.4), depth: 1.00, bevel: 0.18, z: 0.28,
                keyPlate, offset: SIMD2(11.5, 0.4), parent: top)

        // Flanks: the magnetic expansion faces. Each carries a recessed pad, a
        // row of four pogo pins, and a second USB-C toward the front.
        for axis in [Edge.left, .right] {
            let flank = facePivot(axis)
            addSlab(roundedRect(width: 3.0, height: 21.0, corner: 1.4),
                    depth: 0.50, bevel: 0.10, z: 0.06,
                    portVoid, offset: SIMD2(0, -1.0), parent: flank)
            for i in 0..<4 {
                addSlab(circle(diameter: 1.7), depth: 0.55, bevel: 0.13, z: 0.14,
                        gold, offset: SIMD2(0, -10.5 + Float(i) * 7.0), parent: flank)
            }
            addSlab(roundedRect(width: 3.4, height: 9.4, corner: 1.7),
                    depth: 1.50, bevel: 0.22, z: 0.18,
                    steel, offset: SIMD2(0, 12.5), parent: flank)
            addSlab(roundedRect(width: 2.2, height: 7.8, corner: 1.0),
                    depth: 0.70, bevel: 0.10, z: 0.42,
                    portVoid, offset: SIMD2(0, 12.5), parent: flank)
        }
        MainWatchdog.mark("stage scene edges done")
        await Task.yield()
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
                         frontCap: Bool = true,
                         backCap: Bool = true,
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

        /// One band of the wall: two adjacent rings joined as a quad strip.
        func band(_ inset0: Float, _ plane0: Float, _ tilt0: Float,
                  _ inset1: Float, _ plane1: Float, _ tilt1: Float) {
            let front = ring(inset0, plane0, tilt0)
            _ = ring(inset1, plane1, tilt1)
            wall(front)
        }

        if frontCap { fan(b, half, 1) }
        // Front chamfer, straight wall, rear chamfer. A tilt of ±0.7071 tips the
        // normal 45° toward or away from the face; 0 leaves it on the silhouette.
        band(b, half, 0.7071, 0, half - b, 0.7071)
        band(0, half - b, 0, 0, -half + b, 0)
        band(0, -half + b, -0.7071, b, -half, -0.7071)
        if backCap { fan(b, -half, -1) }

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

    /// Node whose local +z points out of one face of the case, so edge detail
    /// can be authored as a flat plate.
    private enum Edge {
        case top, bottom, left, right
    }

    private func facePivot(_ edge: Edge) -> SCNNode {
        let node = SCNNode()
        let half = caseSide / 2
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
        }
        device.addChildNode(node)
        return node
    }

    /// Raised rear silkscreen. The plate is turned a half turn about Y so the
    /// text reads correctly when the model is rotated to show its back.
    private func addSilkscreen(_ string: String, width target: Float, z: Float,
                               at origin: SIMD2<Float>) {
        guard let font = UIFont(name: "HelveticaNeue", size: 10) else { return }
        let text = SCNText(string: string, extrusionDepth: 0.05)
        text.font = font
        text.materials = [silk]
        let box = text.boundingBox
        let lo = box.min
        let hi = box.max
        let measured = hi.x - lo.x
        guard measured > 0.01 else { return }
        let scale = target / measured
        let holder = SCNNode()
        holder.position = SCNVector3(origin.x, origin.y, z)
        holder.eulerAngles = SCNVector3(0, Float.pi, 0)
        let node = SCNNode(geometry: text)
        node.scale = SCNVector3(scale, scale, scale)
        node.position = SCNVector3(-target / 2, -(hi.y - lo.y) * scale / 2, 0)
        node.castsShadow = false
        holder.addChildNode(node)
        device.addChildNode(holder)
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
    /// 触发重绘，所以不用开 rendersContinuously。方屏正反两面（屏显与 PCB）都会轮到。
    private func startSpinIfNeeded() {
        guard idleMotion == true, didBuild, !dragging, spinTimer == nil else { return }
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

    /// 面板贴图 = 设备正在显示的那一屏。画面没变或刚画过就跳过，别把
    /// ImageRenderer 变成每秒的固定开销。
    func showScreen() {
        guard let face = pendingFace else { return }
        let now = Date()
        guard face != paintedFace, now.timeIntervalSince(lastPaint) > 1.2 else { return }
        MainWatchdog.mark("stage show begin")
        let renderer = ImageRenderer(content: nativeFace(face))
        renderer.scale = 1
        renderer.isOpaque = true
        guard let image = renderer.uiImage else { return }
        MainWatchdog.mark("stage show rendered")
        paintedFace = face
        lastPaint = now
        SCNTransaction.begin()
        SCNTransaction.animationDuration = idleMotion == false ? 0 : 0.35
        screenMaterial.emission.contents = image
        SCNTransaction.commit()
        // isPlaying = false 时 SceneKit 只在画面被标脏的那一帧重画，改材质贴图
        // 不一定标脏，这里催一帧，否则画面停在黑屏。
        sceneView?.setNeedsDisplay()
        MainWatchdog.mark("stage show committed")
    }

    /// 和 2D 回退 `RoundFaceView` 同一套分发，但直接给 480 原生画布：
    /// `RoundFaceView` 是 GeometryReader，ImageRenderer 在离屏宿主里量不到
    /// 尺寸，缩放量算成 0 会画出一张空图。480 下 `displayCorner(480)` 等于
    /// `corner`，所以裁角结果和 2D 完全一致。
    @ViewBuilder
    private func nativeFace(_ face: RoundFace) -> some View {
        Group {
            if face.theme == .motoNav, case let .ride(ride) = face.content {
                MotoNavFaceCanvas(ride: ride, arc: face.arc)
            } else {
                RoundFaceCanvas(face: face)
            }
        }
        .frame(width: RoundFace.canvas, height: RoundFace.canvas)
        .clipShape(RoundedRectangle(cornerRadius: RoundFace.corner, style: .continuous))
        .environment(\.colorScheme, .dark)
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
        // Only horizontal drags turn the model; vertical drags scroll the page.
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
        let velocity = pan.velocity(in: view)
        return abs(velocity.x) > abs(velocity.y) * 1.2
    }

    // MARK: Generated textures

    /// An equirectangular "photo studio": a graded cyclorama with large soft
    /// boxes. Its reflections are what make the metal shields and the pogo pins
    /// read as metal through the translucent case.
    /// Fixed for the lifetime of the app: rebuilding this blurred studio map
    /// for every stage (home hero, device sheet) cost a visible main-thread
    /// stall when a sheet opened.
    private static var studioEnvironments: [Bool: UIImage] = [:]
    private static func studioEnvironment(dark: Bool) -> UIImage {
        if let cached = studioEnvironments[dark] { return cached }
        let size = CGSize(width: 1024, height: 512)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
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

