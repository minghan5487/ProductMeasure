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
    var sheet: UIImage?         // 尺寸圖（俯視、側視的真實輪廓）
    var shapePoints: [SIMD3<Float>] = []   // 商品座標：x 沿長、z 沿寬、y 離桌面高（公尺）
    var shapeColors: [SIMD3<UInt8>] = []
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
        let rgb = sampleRGB(frame.capturedImage, w: w, h: h)
        let K = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        let sx = Float(w) / Float(res.width), sy = Float(h) / Float(res.height)
        let planes = frame.anchors.compactMap { $0 as? ARPlaneAnchor }
            .filter { $0.alignment == .horizontal }
            .map { a -> SIMD3<Float> in let t = a.transform.columns.3; return SIMD3(t.x, t.y, t.z) }
        let sample = DepthSample(depth: depth, conf: conf, w: w, h: h,
                                 fx: K[0][0] * sx, fy: K[1][1] * sy, cx: K[2][0] * sx, cy: K[2][1] * sy,
                                 transform: frame.camera.transform, planeHeights: planes, time: frame.timestamp,
                                 rgb: rgb)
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
        // 把點換成商品自己的座標：x 沿長邊、z 沿寬邊、y 從桌面往上
        let planeY = box.center.y - box.height / 2
        let ca = cos(box.angle), sa = sin(box.angle), swap = box.length < box.width
        let local: [SIMD3<Float>] = box.points.map { p in
            let dx = p.x - box.center.x, dz = p.z - box.center.z
            let u = dx * ca + dz * sa, w = -dx * sa + dz * ca
            return swap ? SIMD3(w, p.y - planeY, u) : SIMD3(u, p.y - planeY, w)
        }
        let cols = box.colors
        DispatchQueue.global(qos: .userInitiated).async {
            let cutout = ImageMaker.whiteBackgroundCutout(from: ci, context: ctx)
            let sheet = ImageMaker.shapeSheet(points: local, colors: cols, L: L, W: W, H: H)
            var result = CaptureResult(lengthMM: L, widthMM: W, heightMM: H, photo: photo,
                                       arSnapshot: snapshot, cutout: cutout, sheet: sheet)
            result.shapePoints = local
            result.shapeColors = cols
            let done = result
            DispatchQueue.main.async {
                self.model.busy = false
                self.model.result = done
            }
        }
    }
}

// MARK: - 複製 CVPixelBuffer

/// 在相機畫面（YCbCr）上，取每個深度像素對應位置的顏色
private func sampleRGB(_ pb: CVPixelBuffer, w: Int, h: Int) -> [UInt8] {
    guard CVPixelBufferGetPlaneCount(pb) >= 2 else { return [] }
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0), let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return [] }
    let iw = CVPixelBufferGetWidthOfPlane(pb, 0), ih = CVPixelBufferGetHeightOfPlane(pb, 0)
    let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), cStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
    let yp = yBase.assumingMemoryBound(to: UInt8.self), cp = cBase.assumingMemoryBound(to: UInt8.self)
    var out = [UInt8](repeating: 0, count: w * h * 3)
    for v in 0..<h {
        let iy = min(ih - 1, Int((Float(v) + 0.5) * Float(ih) / Float(h)))
        for u in 0..<w {
            let ix = min(iw - 1, Int((Float(u) + 0.5) * Float(iw) / Float(w)))
            let Y = Float(yp[iy * yStride + ix])
            let ci = (iy / 2) * cStride + (ix / 2) * 2
            let cb = Float(cp[ci]) - 128, cr = Float(cp[ci + 1]) - 128
            let r = Y + 1.402 * cr, g = Y - 0.344136 * cb - 0.714136 * cr, b = Y + 1.772 * cb
            let o = (v * w + u) * 3
            out[o] = UInt8(max(0, min(255, r))); out[o + 1] = UInt8(max(0, min(255, g))); out[o + 2] = UInt8(max(0, min(255, b)))
        }
    }
    return out
}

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
