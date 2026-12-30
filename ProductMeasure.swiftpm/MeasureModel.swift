import SwiftUI
import ARKit
import SceneKit
import UIKit

/// 量測結果（按下「完成」後產生）
struct CaptureResult: Identifiable {
    let id = UUID()
    let lengthMM: Int
    let widthMM: Int
    let heightMM: Int
    let photo: UIImage          // 原始照片
    let arSnapshot: UIImage     // 帶 3D 框的畫面
    var cutout: UIImage?        // 白底去背商品圖
    var sheet: UIImage?         // 尺寸圖
}

/// 畫面狀態（只在主執行緒修改）
final class MeasureModel: ObservableObject {
    @Published var state: MeasureState = .noPlane
    @Published var box: BoxResult?
    @Published var result: CaptureResult?
    @Published var busy = false
    @Published var unsupported = !ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)

    weak var controller: ARController?

    func reset() { controller?.reset() }
    func capture() { controller?.capture() }

    var lengthMM: Int? { box.map { Int((max($0.length, $0.width) * 1000).rounded()) } }
    var widthMM: Int? { box.map { Int((min($0.length, $0.width) * 1000).rounded()) } }
    var heightMM: Int? { box.map { Int(($0.height * 1000).rounded()) } }
}

/// 管 AR session、深度處理、3D 框顯示
final class ARController: NSObject, ARSessionDelegate {
    let view = ARSCNView(frame: .zero)
    private let model: MeasureModel
    private let measurer = Measurer()
    private let queue = DispatchQueue(label: "measure", qos: .userInitiated)
    private var processing = false
    private var lastTime: TimeInterval = 0
    private var resetPending = false
    private let boxNode = SCNNode()
    private let cloudNode = SCNNode()   // 貼著商品表面的點
    private var wasStable = false
    private let haptic = UINotificationFeedbackGenerator()

    init(model: MeasureModel) {
        self.model = model
        super.init()
        view.automaticallyUpdatesLighting = true
        view.session.delegate = self
        view.scene.rootNode.addChildNode(boxNode)
        view.scene.rootNode.addChildNode(cloudNode)
        model.controller = self
    }

    func start() {
        guard ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else { return }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics = [.smoothedSceneDepth]
        } else {
            config.frameSemantics = [.sceneDepth]
        }
        view.session.run(config)
    }

    func pause() { view.session.pause() }

    func reset() {
        resetPending = true
        boxNode.childNodes.forEach { $0.removeFromParentNode() }
        cloudNode.geometry = nil
        model.box = nil
        model.state = .aimAtProduct
        wasStable = false
    }

    // MARK: - 每一幀

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard !processing, frame.timestamp - lastTime > 0.12 else { return }
        guard let depthData = frame.smoothedSceneDepth ?? frame.sceneDepth,
              let confMap = depthData.confidenceMap else { return }
        lastTime = frame.timestamp
        processing = true

        let (depth, w, h) = copyFloat(depthData.depthMap)
        let conf = copyUInt8(confMap)
        let K = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        let sx = Float(w) / Float(res.width), sy = Float(h) / Float(res.height)
        let planes = frame.anchors.compactMap { $0 as? ARPlaneAnchor }
            .filter { $0.alignment == .horizontal }
            .map { a -> SIMD3<Float> in let t = a.transform.columns.3; return SIMD3(t.x, t.y, t.z) }
        let sample = DepthSample(depth: depth, conf: conf, w: w, h: h,
                                 fx: K[0][0] * sx, fy: K[1][1] * sy, cx: K[2][0] * sx, cy: K[2][1] * sy,
                                 transform: frame.camera.transform, planeHeights: planes, time: frame.timestamp)
        let doReset = resetPending
        resetPending = false

        queue.async { [weak self] in
            guard let self else { return }
            if doReset { self.measurer.reset() }
            let (state, box) = self.measurer.process(sample)
            DispatchQueue.main.async {
                self.processing = false
                self.model.state = state
                self.model.box = box
                self.updateBoxNode(box, stable: state == .stable)
                if state == .stable && !self.wasStable { self.haptic.notificationOccurred(.success) }
                self.wasStable = state == .stable
            }
        }
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {}

    // MARK: - 3D 框

    private func updateBoxNode(_ box: BoxResult?, stable: Bool) {
        boxNode.childNodes.forEach { $0.removeFromParentNode() }
        guard let b = box else { cloudNode.geometry = nil; return }
        boxNode.simdPosition = b.center
        boxNode.simdEulerAngles = SIMD3(0, -b.angle, 0)
        let color = stable ? UIColor.systemGreen : UIColor.orange
        // 主角：貼著商品形狀的點雲；外接盒只畫成淡淡的細線當參考
        updateCloud(b.points, color: color)
        let lineColor = color.withAlphaComponent(0.45)

        let hx = b.length / 2, hy = b.height / 2, hz = b.width / 2
        let corners: [SIMD3<Float>] = [
            [-hx, -hy, -hz], [hx, -hy, -hz], [hx, -hy, hz], [-hx, -hy, hz],
            [-hx, hy, -hz], [hx, hy, -hz], [hx, hy, hz], [-hx, hy, hz]
        ]
        let edges = [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4), (0, 4), (1, 5), (2, 6), (3, 7)]
        for (a, c) in edges {
            boxNode.addChildNode(lineNode(corners[a], corners[c], color: lineColor))
        }
    }

    private func updateCloud(_ pts: [SIMD3<Float>], color: UIColor) {
        guard !pts.isEmpty else { cloudNode.geometry = nil; return }
        let verts = pts.map { SCNVector3($0.x, $0.y, $0.z) }
        let src = SCNGeometrySource(vertices: verts)
        let idx: [Int32] = Array(0..<Int32(verts.count))
        let el = SCNGeometryElement(indices: idx, primitiveType: .point)
        el.pointSize = 6
        el.minimumPointScreenSpaceRadius = 2
        el.maximumPointScreenSpaceRadius = 5
        let g = SCNGeometry(sources: [src], elements: [el])
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .constant
        g.materials = [m]
        cloudNode.geometry = g
    }

    private func lineNode(_ a: SIMD3<Float>, _ b: SIMD3<Float>, color: UIColor) -> SCNNode {
        let len = simd_distance(a, b)
        let cyl = SCNCylinder(radius: 0.0006, height: CGFloat(len))
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .constant
        cyl.materials = [m]
        let n = SCNNode(geometry: cyl)
        n.simdPosition = (a + b) / 2
        // 圓柱預設沿 y 軸，轉到 a→b 方向
        let dir = simd_normalize(b - a)
        let up = SIMD3<Float>(0, 1, 0)
        let axis = simd_cross(up, dir)
        let axisLen = simd_length(axis)
        if axisLen > 1e-5 {
            n.simdOrientation = simd_quatf(angle: acos(max(-1, min(1, simd_dot(up, dir)))), axis: axis / axisLen)
        } else if simd_dot(up, dir) < 0 {
            n.simdOrientation = simd_quatf(angle: .pi, axis: SIMD3(1, 0, 0))
        }
        return n
    }

    // MARK: - 拍攝結果

    func capture() {
        guard let box = model.box, let frame = view.session.currentFrame, !model.busy else { return }
        model.busy = true
        let snapshot = view.snapshot()
        let ci = CIImage(cvPixelBuffer: frame.capturedImage).oriented(.right)
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(ci, from: ci.extent) else { model.busy = false; return }
        let photo = UIImage(cgImage: cg)
        let L = Int((max(box.length, box.width) * 1000).rounded())
        let W = Int((min(box.length, box.width) * 1000).rounded())
        let H = Int((box.height * 1000).rounded())
        DispatchQueue.global(qos: .userInitiated).async {
            let cutout = ImageMaker.whiteBackgroundCutout(from: ci, context: ctx)
            let sheet = ImageMaker.dimensionSheet(product: cutout ?? photo, L: L, W: W, H: H)
            let result = CaptureResult(lengthMM: L, widthMM: W, heightMM: H, photo: photo,
                                       arSnapshot: snapshot, cutout: cutout, sheet: sheet)
            DispatchQueue.main.async {
                self.model.busy = false
                self.model.result = result
            }
        }
    }
}

// MARK: - 複製 CVPixelBuffer

private func copyFloat(_ pb: CVPixelBuffer) -> ([Float], Int, Int) {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
    var out = [Float](repeating: 0, count: w * h)
    guard let base = CVPixelBufferGetBaseAddress(pb) else { return (out, w, h) }
    for y in 0..<h {
        let row = base.advanced(by: y * bpr).assumingMemoryBound(to: Float32.self)
        for x in 0..<w { out[y * w + x] = row[x] }
    }
    return (out, w, h)
}

private func copyUInt8(_ pb: CVPixelBuffer) -> [UInt8] {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
    var out = [UInt8](repeating: 0, count: w * h)
    guard let base = CVPixelBufferGetBaseAddress(pb) else { return out }
    for y in 0..<h {
        let row = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt8.self)
        for x in 0..<w { out[y * w + x] = row[x] }
    }
    return out
}

// MARK: - SwiftUI 包裝

struct ARMeasureView: UIViewRepresentable {
    let model: MeasureModel

    func makeCoordinator() -> ARController { ARController(model: model) }

    func makeUIView(context: Context) -> ARSCNView {
        context.coordinator.start()
        return context.coordinator.view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}

    static func dismantleUIView(_ uiView: ARSCNView, coordinator: ARController) {
        coordinator.pause()
    }
}
