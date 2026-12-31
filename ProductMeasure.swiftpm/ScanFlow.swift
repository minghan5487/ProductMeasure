import SwiftUI
import RealityKit
import SceneKit
import UIKit

/// 精準掃描：用 Apple 的 Object Capture（iOS 17+，需要 LiDAR）
/// 流程：自動框選商品 → 繞一圈自動拍攝 → 手機上重建 3D 模型 → 從模型算長寬高
@MainActor
final class ScanModel: ObservableObject {
    enum Phase: Equatable {
        case idle, capturing, reconstructing(Double), done(URL), failed(String)
    }
    @Published var phase: Phase = .idle
    @Published var captureState: ObjectCaptureSession.CaptureState = .initializing
    @Published var dims: SIMD3<Float>?          // 公尺：x 寬、y 高、z 深
    @Published var feedbackText: String = ""
    var session: ObjectCaptureSession?
    private var tasks: [Task<Void, Never>] = []

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("Scan", isDirectory: true)
    private var imagesDir: URL { root.appendingPathComponent("Images", isDirectory: true) }
    private var checkpointDir: URL { root.appendingPathComponent("Checkpoint", isDirectory: true) }
    private var modelURL: URL { root.appendingPathComponent("model.usdz") }

    static var isSupported: Bool { ObjectCaptureSession.isSupported }

    func start() {
        cleanup()
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: checkpointDir, withIntermediateDirectories: true)

        let s = ObjectCaptureSession()
        var config = ObjectCaptureSession.Configuration()
        config.checkpointDirectory = checkpointDir
        s.start(imagesDirectory: imagesDir, configuration: config)
        session = s
        phase = .capturing
        dims = nil

        // 每 0.3 秒直接讀 session 的狀態（不靠事件通知，避免漏掉「準備好了」）
        // 並且自動往下走：準備好 → 自動框選；繞完一圈 → 自動完成
        tasks.append(Task { [weak self] in
            var autoDetected = false
            while !Task.isCancelled {
                guard let self, let s = self.session else { return }
                let st = s.state
                self.captureState = st
                self.feedbackText = ScanModel.describe(s.feedback)
                switch st {
                case .ready:
                    if !autoDetected { autoDetected = s.startDetecting() }
                case .capturing:
                    if s.userCompletedScanPass { s.finish() }
                case .completed:
                    self.reconstruct()
                    return
                case .failed(let err):
                    self.phase = .failed("掃描失敗：\(err.localizedDescription)")
                    return
                default:
                    break
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        })
    }

    func cancel() {
        session?.cancel()
        cleanup()
        phase = .idle
    }

    private func cleanup() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        session = nil
    }

    static func describe(_ fb: Set<ObjectCaptureSession.Feedback>) -> String {
        if fb.contains(.objectTooClose) { return "太近了，往後退一點" }
        if fb.contains(.objectTooFar) { return "太遠了，靠近一點" }
        if fb.contains(.movingTooFast) { return "移動太快，慢一點" }
        if fb.contains(.environmentLowLight) { return "光線太暗" }
        if fb.contains(.environmentTooDark) { return "環境太暗" }
        if fb.contains(.outOfFieldOfView) { return "商品跑出畫面了" }
        return ""
    }

    // MARK: - 重建 3D 模型

    private func reconstruct() {
        phase = .reconstructing(0)
        let images = imagesDir, checkpoint = checkpointDir, out = modelURL
        session = nil
        Task { [weak self] in
            do {
                var config = PhotogrammetrySession.Configuration()
                config.checkpointDirectory = checkpoint
                let ps = try PhotogrammetrySession(input: images, configuration: config)
                try ps.process(requests: [.modelFile(url: out)])
                for try await output in ps.outputs {
                    switch output {
                    case .requestProgress(_, let fraction):
                        self?.phase = .reconstructing(fraction)
                    case .requestError(_, let error):
                        self?.phase = .failed("建模失敗：\(error.localizedDescription)")
                    case .processingComplete:
                        self?.finish(out)
                    default:
                        break
                    }
                }
            } catch {
                self?.phase = .failed("建模失敗：\(error.localizedDescription)")
            }
        }
    }

    private func finish(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            phase = .failed("沒有產生模型檔，請再掃一次")
            return
        }
        // 從 3D 模型的範圍算出尺寸（Object Capture 的模型是真實比例，單位公尺）
        if let entity = try? Entity.load(contentsOf: url) {
            dims = entity.visualBounds(relativeTo: nil).extents
        }
        phase = .done(url)
    }
}

// MARK: - 畫面

struct ScanFlowView: View {
    @StateObject private var model = ScanModel()
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch model.phase {
            case .idle:
                startView
            case .capturing:
                captureView
            case .reconstructing(let p):
                VStack(spacing: 16) {
                    ProgressView(value: p).tint(.orange).frame(width: 240)
                    Text("正在手機上建立 3D 模型… \(Int(p * 100))%").font(.headline)
                    Text("大約 1～3 分鐘，請不要關掉 App").font(.footnote).foregroundStyle(.secondary)
                }
            case .done(let url):
                ScanResultView(url: url, dims: model.dims, onAgain: { model.start() }, onClose: onClose)
            case .failed(let msg):
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text(msg).multilineTextAlignment(.center)
                    Button("再試一次") { model.start() }.buttonStyle(.borderedProminent).tint(.orange)
                    Button("返回", action: onClose)
                }.padding()
            }
        }
        .preferredColorScheme(.dark)
    }

    private var startView: some View {
        VStack(spacing: 18) {
            Text("精準掃描").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 10) {
                Label("商品放在桌上，周圍留一點空間", systemImage: "cube")
                Label("對準商品，會自動框出範圍", systemImage: "viewfinder")
                Label("繞著商品慢慢走一圈，會自動拍照", systemImage: "arrow.triangle.2.circlepath")
                Label("完成後在手機上建出 3D 模型和尺寸", systemImage: "ruler")
            }.font(.callout)
            Button { model.start() } label: {
                Text("開始").font(.headline).frame(maxWidth: .infinity, minHeight: 52)
            }.buttonStyle(.borderedProminent).tint(.orange)
            Button("返回", action: onClose)
        }.padding(24)
    }

    @ViewBuilder private var captureView: some View {
        if let session = model.session {
            ZStack {
                ObjectCaptureView(session: session).ignoresSafeArea()
                VStack {
                    Text(stepText)
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                    if !model.feedbackText.isEmpty {
                        Text(model.feedbackText).font(.footnote.weight(.semibold))
                            .padding(8).background(Color.orange.opacity(0.85), in: Capsule())
                    }
                    Spacer()
                    HStack(spacing: 12) {
                        Button("取消") { model.cancel() }
                            .frame(maxWidth: .infinity, minHeight: 50).buttonStyle(.bordered)
                        actionButton
                    }.font(.headline).padding()
                }.padding(.top, 8)
            }
        }
    }

    private var stepText: String {
        switch model.captureState {
        case .initializing: return "準備中…"
        case .ready: return "把商品放在畫面中間"
        case .detecting: return "框住整個商品後，按下面的「開始掃描」"
        case .capturing: return "繞著商品慢慢走一圈（會自動拍照，繞完自動結束）"
        case .finishing: return "整理中…"
        default: return ""
        }
    }

    @ViewBuilder private var actionButton: some View {
        let s = model.session
        switch model.captureState {
        case .ready:
            Button { _ = s?.startDetecting() } label: { Text("框選").frame(maxWidth: .infinity, minHeight: 50) }
                .buttonStyle(.borderedProminent).tint(.orange)
        case .detecting:
            Button { s?.startCapturing() } label: { Text("開始掃描").frame(maxWidth: .infinity, minHeight: 50) }
                .buttonStyle(.borderedProminent).tint(.orange)
        case .capturing:
            Button { s?.finish() } label: { Text("完成").frame(maxWidth: .infinity, minHeight: 50) }
                .buttonStyle(.borderedProminent).tint(.green)
        default:
            ProgressView().frame(maxWidth: .infinity, minHeight: 50)
        }
    }
}

// MARK: - 結果：可以轉的 3D 模型 + 尺寸

struct ScanResultView: View {
    let url: URL
    let dims: SIMD3<Float>?
    let onAgain: () -> Void
    let onClose: () -> Void

    private var sorted: (Int, Int, Int)? {
        guard let d = dims else { return nil }
        let h = Int((d.y * 1000).rounded())
        let a = Int((d.x * 1000).rounded()), b = Int((d.z * 1000).rounded())
        return (max(a, b), min(a, b), h)
    }

    var body: some View {
        VStack(spacing: 14) {
            if let s = sorted {
                Text("長 \(s.0) × 寬 \(s.1) × 高 \(s.2) mm").font(.title2.bold())
            } else {
                Text("模型完成（尺寸讀取失敗）").font(.title3.bold())
            }
            ModelView(url: url)
                .frame(maxWidth: .infinity, minHeight: 360)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            Text("用手指轉動、縮放模型。尺寸是 3D 模型的外接盒，LiDAR 誤差約幾公釐。")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            ShareLink(item: url) {
                Label("分享／儲存 3D 模型（USDZ）", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity, minHeight: 48)
            }.buttonStyle(.bordered)
            HStack(spacing: 12) {
                Button("返回", action: onClose).frame(maxWidth: .infinity, minHeight: 50).buttonStyle(.bordered)
                Button(action: onAgain) { Text("再掃一個").frame(maxWidth: .infinity, minHeight: 50) }
                    .buttonStyle(.borderedProminent).tint(.orange)
            }.font(.headline)
        }.padding()
    }
}

struct ModelView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.scene = try? SCNScene(url: url, options: nil)
        v.allowsCameraControl = true
        v.autoenablesDefaultLighting = true
        v.backgroundColor = UIColor(white: 0.12, alpha: 1)
        return v
    }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}
