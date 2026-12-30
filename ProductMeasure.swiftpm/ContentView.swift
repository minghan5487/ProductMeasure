import SwiftUI
import SceneKit
import UIKit

struct ContentView: View {
    enum Mode { case menu, quick, scan }
    @State private var mode: Mode = .menu

    var body: some View {
        switch mode {
        case .menu: MenuView(mode: $mode)
        case .quick: QuickMeasureView(onClose: { mode = .menu })
        case .scan: ScanFlowView(onClose: { mode = .menu })
        }
    }
}

private struct MenuView: View {
    @Binding var mode: ContentView.Mode
    var body: some View {
        VStack(spacing: 18) {
            Text("商品尺寸").font(.largeTitle.bold())
            Button { mode = .scan } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Label("精準掃描", systemImage: "cube.transparent").font(.title3.bold())
                    Text("繞商品一圈，建出 3D 模型，算出長寬高。任何形狀都可以。").font(.footnote).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .buttonStyle(.bordered).tint(.orange)
            .disabled(!ScanModel.isSupported)
            Button { mode = .quick } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Label("快速量", systemImage: "ruler").font(.title3.bold())
                    Text("對準商品，即時框出大概的長寬高。").font(.footnote).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .buttonStyle(.bordered)
            if !ScanModel.isSupported {
                Text("這支手機不支援精準掃描（需要 LiDAR 與 iOS 17 以上）").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .preferredColorScheme(.dark)
    }
}

struct QuickMeasureView: View {
    @StateObject private var model = MeasureModel()
    let onClose: () -> Void

    var body: some View {
        ZStack {
            if model.unsupported {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text("這支手機沒有 LiDAR").font(.title2.bold())
                    Text("需要 iPhone 12 Pro 以後的 Pro 機型。").foregroundStyle(.secondary)
                }
            } else {
                ARMeasureView(model: model).ignoresSafeArea()
                if model.box == nil { Reticle(active: false) }
                VStack {
                    HStack {
                        Button(action: onClose) { Image(systemName: "chevron.left").font(.headline).padding(12).background(.ultraThinMaterial, in: Circle()) }
                        Spacer()
                    }
                    StatusPill(state: model.state)
                    Spacer()
                    BottomPanel(model: model)
                }
                .padding()
            }
        }
        .sheet(item: $model.result) { r in
            ResultView(result: r) { model.result = nil; model.reset() }
        }
    }
}

private struct Reticle: View {
    let active: Bool
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.7), lineWidth: 1.5).frame(width: 18, height: 18)
            Circle().fill(active ? Color.orange : .white).frame(width: 4, height: 4)
        }
        .shadow(radius: 2)
        .allowsHitTesting(false)
    }
}

private struct StatusPill: View {
    let state: MeasureState
    var text: String {
        switch state {
        case .noPlane: return "慢慢移動手機，讓它認出桌面"
        case .aimAtProduct: return "把中間的圓圈對準商品"
        case .scanning: return "量測中，繞著商品慢慢移動一點"
        case .stable: return "尺寸穩定了，可以按「完成」"
        }
    }
    var body: some View {
        Text(text)
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
    }
}

private struct BottomPanel: View {
    @ObservedObject var model: MeasureModel

    var progress: Float {
        switch model.state {
        case .scanning(let p): return p
        case .stable: return 1
        default: return 0
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 0) {
                Dim(label: "長", value: model.lengthMM)
                Dim(label: "寬", value: model.widthMM)
                Dim(label: "高", value: model.heightMM)
            }
            ProgressView(value: Double(progress))
                .tint(model.state == .stable ? Color.green : Color.orange)
            HStack(spacing: 12) {
                Button {
                    model.reset()
                } label: {
                    Label("重新量", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.bordered)

                Button {
                    model.capture()
                } label: {
                    Group {
                        if model.busy { ProgressView() } else { Label("完成", systemImage: "checkmark") }
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(model.state == .stable ? Color.green : Color.orange)
                .disabled(model.box == nil || model.busy)
            }
            .font(.headline)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
    }
}

private struct Dim: View {
    let label: String
    let value: Int?
    var body: some View {
        VStack(spacing: 2) {
            Text(label + " mm").font(.caption).foregroundStyle(.secondary)
            Text(value.map(String.init) ?? "—")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
    }
}

struct ResultView: View {
    let result: CaptureResult
    let onDone: () -> Void
    @State private var saved = false

    private var images: [UIImage] {
        [result.sheet, result.cutout, result.arSnapshot].compactMap { $0 }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("長 \(result.lengthMM) × 寬 \(result.widthMM) × 高 \(result.heightMM) mm")
                        .font(.title2.bold())
                    Text("LiDAR 的誤差大約幾公釐，要精準到 1mm 請用尺複核。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !result.shapePoints.isEmpty {
                        PointCloudView(points: result.shapePoints, colors: result.shapeColors)
                            .frame(height: 340)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        Text("用手指轉動、縮放，看商品的 3D 形狀").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(Array(images.enumerated()), id: \.offset) { _, img in
                        Image(uiImage: img)
                            .resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    if result.cutout == nil {
                        Text("這張沒能自動去背（主體不明顯），只附原始照片。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
            .navigationTitle("量測結果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("再量一個", action: onDone)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(saved ? "已存到相簿" : "存到相簿") {
                        for img in images { UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil) }
                        saved = true
                    }
                    .disabled(saved)
                }
            }
        }
    }
}


/// 結果頁的 3D 點雲（每個點是商品真實的顏色），可以用手指轉
struct PointCloudView: UIViewRepresentable {
    let points: [SIMD3<Float>]
    let colors: [SIMD3<UInt8>]

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        let scene = SCNScene()
        let verts = points.map { SCNVector3($0.x, $0.y, $0.z) }
        var cols: [Float] = []
        cols.reserveCapacity(points.count * 3)
        for i in points.indices {
            let c = colors.indices.contains(i) ? colors[i] : SIMD3(150, 150, 150)
            cols.append(Float(c.x) / 255); cols.append(Float(c.y) / 255); cols.append(Float(c.z) / 255)
        }
        let vsrc = SCNGeometrySource(vertices: verts)
        let cdata = cols.withUnsafeBufferPointer { Data(buffer: $0) }
        let csrc = SCNGeometrySource(data: cdata, semantic: .color, vectorCount: points.count,
                                     usesFloatComponents: true, componentsPerVector: 3,
                                     bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                                     dataStride: MemoryLayout<Float>.size * 3)
        let el = SCNGeometryElement(indices: Array(0..<Int32(points.count)), primitiveType: .point)
        el.pointSize = 8
        el.minimumPointScreenSpaceRadius = 3
        el.maximumPointScreenSpaceRadius = 7
        let g = SCNGeometry(sources: [vsrc, csrc], elements: [el])
        let m = SCNMaterial(); m.lightingModel = .constant
        g.materials = [m]
        scene.rootNode.addChildNode(SCNNode(geometry: g))
        // 相機放在斜上方看向商品中心
        let maxY = points.map { $0.y }.max() ?? 0.05
        let span = max(0.05, (points.map { abs($0.x) }.max() ?? 0.05) * 2)
        let cam = SCNNode(); cam.camera = SCNCamera(); cam.camera?.zNear = 0.001
        cam.position = SCNVector3(0, Float(maxY) + Float(span) * 0.9, Float(span) * 1.4)
        cam.look(at: SCNVector3(0, maxY / 2, 0))
        scene.rootNode.addChildNode(cam)
        v.scene = scene
        v.pointOfView = cam
        v.allowsCameraControl = true
        v.backgroundColor = UIColor(white: 0.12, alpha: 1)
        return v
    }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}
