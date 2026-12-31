import Foundation
import simd

/// 一個深度畫面的資料（在主執行緒從 ARFrame 複製出來，之後在背景處理）
struct DepthSample {
    var depth: [Float]          // 公尺
    var conf: [UInt8]           // 0 低 / 1 中 / 2 高
    var w: Int
    var h: Int
    var fx: Float, fy: Float, cx: Float, cy: Float   // 已換算到深度圖解析度
    var transform: simd_float4x4                     // 相機 → 世界
    var planeHeights: [SIMD3<Float>]                 // 水平面錨點的位置（世界座標）
    var time: TimeInterval
    var rgb: [UInt8] = []       // 每個深度像素對應的相機顏色（r,g,b），用來替點上色
}

/// 商品的外接盒（世界座標，y 朝上）
struct BoxResult: Equatable {
    var center: SIMD3<Float>    // 盒子中心
    var angle: Float            // 繞 y 軸旋轉（XZ 平面上的角度）
    var length: Float           // 公尺，沿盒子本地 x
    var width: Float            // 公尺，沿盒子本地 z
    var height: Float           // 公尺
    var voxelCount: Int
    var points: [SIMD3<Float>] = []   // 商品表面的點（世界座標），用來畫出貼合形狀的輪廓
    var colors: [SIMD3<UInt8>] = []   // 每個點的真實顏色
}

enum MeasureState: Equatable {
    case noPlane                    // 還沒找到桌面
    case aimAtProduct               // 準心沒對到商品
    case scanning(progress: Float)  // 正在累積
    case stable                     // 尺寸穩定了
}

/// 自動量測：把每一幀的 LiDAR 深度點投到世界座標，切出桌面上的商品，累積成體素，算出外接盒。
final class Measurer {
    let voxel: Float = 0.004            // 4mm 體素
    private struct Vox { var n: UInt16 = 0; var r: UInt32 = 0; var g: UInt32 = 0; var b: UInt32 = 0; var t: TimeInterval = 0 }
    // 只記得最近幾秒看到的點：鏡頭移開後，舊的（旁邊的東西、桌墊）會自動忘掉
    private let memory: TimeInterval = 3.0
    private var now: TimeInterval = 0
    private var seedXZ: SIMD2<Float>?
    private var voxels: [Int64: Vox] = [:]
    private(set) var planeY: Float?
    private var productXZ: SIMD2<Float>?
    private var startTime: TimeInterval?
    private var history: [(TimeInterval, BoxResult)] = []
    private(set) var lastBox: BoxResult?
    private var frames = 0
    private var planeJumps = 0

    func reset() {
        voxels.removeAll(keepingCapacity: true)
        productXZ = nil
        seedXZ = nil
        startTime = nil
        history.removeAll()
        lastBox = nil
        frames = 0
    }

    // MARK: - 主流程

    func process(_ s: DepthSample) -> (MeasureState, BoxResult?) {
        // 1. 準心（畫面中央）對到的點
        guard let p0 = centerPoint(s) else { return (.aimAtProduct, lastBox) }

        // 2. 桌面：p0 下方（或附近）最高的水平面
        let near = s.planeHeights.filter { simd_distance(SIMD2($0.x, $0.z), SIMD2(p0.x, p0.z)) < 1.5 }
        if near.isEmpty { return (.noPlane, lastBox) }
        // 準心對到的就是某個水平面（多半是桌面）
        // 判斷方式：準心高度有一個平面，而且（已知桌面時）和桌面同高，或（未知時）下方 50 公分內沒有別的平面
        let atPlaneLevel = near.contains(where: { abs($0.y - p0.y) < 0.015 })
        let lowerPlaneNearby = near.contains(where: { $0.y < p0.y - 0.015 && $0.y > p0.y - 0.5 })
        let onTable: Bool
        if let py0 = planeY { onTable = abs(p0.y - py0) < 0.012 } else { onTable = atPlaneLevel && !lowerPlaneNearby }
        if onTable {
            return (lastBox == nil ? MeasureState.aimAtProduct : stateFromHistory(s.time), lastBox)
        }
        // 桌面 = p0 下方至少 1.5 公分、最高的那個水平面（商品頂面也會被偵測成平面，要排除）
        guard let plane = near.filter({ $0.y < p0.y - 0.015 }).max(by: { $0.y < $1.y }) else {
            return (lastBox == nil ? MeasureState.aimAtProduct : stateFromHistory(s.time), lastBox)
        }
        // 用準心外圍一圈的深度點校正桌面高度（ARKit 平面高度常差幾公釐）
        let refined = refinePlane(s, around: p0, guess: plane.y) ?? plane.y
        if let old = planeY, abs(old - refined) < 0.03 {
            planeY = old * 0.8 + refined * 0.2
        } else if let old = planeY, abs(old - refined) >= 0.03, lastBox != nil {
            // 高度突然差很多：可能換到別張桌子，要連續幾幀都這樣才換
            planeJumps += 1
            if planeJumps >= 5 { reset(); planeY = refined; planeJumps = 0 }
            else { return (stateFromHistory(s.time), lastBox) }
        } else {
            planeY = refined
        }
        planeJumps = 0
        let py = planeY!

        if p0.y - py < 0.012 {
            return (lastBox == nil ? MeasureState.aimAtProduct : stateFromHistory(s.time), lastBox)
        }

        // 3. 換商品了？（準心落在離目前商品很遠的地方）
        if let box = lastBox {
            let d = simd_distance(SIMD2(p0.x, p0.z), SIMD2(box.center.x, box.center.z))
            if d > max(box.length, box.width) / 2 + 0.12 { reset() }
        }

        // 4. 取出桌面上方、準心附近的高信心點
        var pts: [SIMD3<Float>] = []
        var pix: [Int] = []
        pts.reserveCapacity(8000); pix.reserveCapacity(8000)
        let p0xz = SIMD2(p0.x, p0.z)
        for v in stride(from: 0, to: s.h, by: 1) {
            for u in stride(from: 0, to: s.w, by: 1) {
                let i = v * s.w + u
                guard s.conf[i] >= 2 else { continue }
                let d = s.depth[i]
                guard d > 0.1, d < 1.6 else { continue }
                let p = unproject(u, v, d, s)
                let hgt = p.y - py
                guard hgt > 0.012, hgt < 0.8 else { continue }
                guard simd_distance(SIMD2(p.x, p.z), p0xz) < 0.35 else { continue }
                pts.append(p); pix.append(i)
            }
        }
        if pts.count < 30 { return (lastBox == nil ? MeasureState.aimAtProduct : stateFromHistory(s.time), lastBox) }

        // 5. 只留和準心連在一起的那一團（去掉旁邊的其他東西）
        let product = connectedCluster(pts, seed: p0xz, cell: 0.006)
        if product.count < 30 { return (.aimAtProduct, lastBox) }

        // 6. 累積到體素（連同顏色）
        let hasRGB = s.rgb.count == s.w * s.h * 3
        now = s.time
        seedXZ = p0xz
        for idx in product {
            let k = key(pts[idx])
            var v = voxels[k] ?? Vox()
            if v.n < 60000 {
                v.n += 1
                v.t = s.time
                if hasRGB { let q = pix[idx] * 3; v.r += UInt32(s.rgb[q]); v.g += UInt32(s.rgb[q + 1]); v.b += UInt32(s.rgb[q + 2]) }
                voxels[k] = v
            }
        }
        if frames % 30 == 0 { voxels = voxels.filter { s.time - $0.value.t < memory } }
        if startTime == nil { startTime = s.time }
        frames += 1
        // 每兩幀算一次外接盒就夠了
        if frames % 2 == 0, let b = lastBox { return (stateFromHistory(s.time), b) }

        // 7. 外接盒
        guard let box = computeBox(planeY: py) else { return (MeasureState.scanning(progress: 0), nil) }
        lastBox = box
        productXZ = SIMD2(box.center.x, box.center.z)
        history.append((s.time, box))
        history.removeAll { s.time - $0.0 > 2.5 }
        return (stateFromHistory(s.time), box)
    }

    private func stateFromHistory(_ t: TimeInterval) -> MeasureState {
        guard let st = startTime else { return .aimAtProduct }
        let elapsed = Float(t - st)
        guard let first = history.first, t - first.0 >= 2.2, elapsed >= 5, history.count >= 12 else {
            return .scanning(progress: min(0.95, elapsed / 5))
        }
        func range(_ f: (BoxResult) -> Float) -> Float {
            let vals = history.map { f($0.1) }
            return (vals.max() ?? 0) - (vals.min() ?? 0)
        }
        let stable = range { $0.length } < 0.004 && range { $0.width } < 0.004 && range { $0.height } < 0.004
        return stable ? .stable : .scanning(progress: 0.95)
    }

    // MARK: - 幾何

    private func unproject(_ u: Int, _ v: Int, _ d: Float, _ s: DepthSample) -> SIMD3<Float> {
        // 影像座標（x 右、y 下、z 前）→ ARKit 相機座標（x 右、y 上、z 後）
        let x = (Float(u) + 0.5 - s.cx) / s.fx * d
        let y = (Float(v) + 0.5 - s.cy) / s.fy * d
        let w = s.transform * SIMD4<Float>(x, -y, -d, 1)
        return SIMD3(w.x, w.y, w.z)
    }

    /// 準心外圍 15–35 公分一圈、接近 ARKit 平面高度的深度點，取高度中位數當桌面
    private func refinePlane(_ s: DepthSample, around p0: SIMD3<Float>, guess: Float) -> Float? {
        var ys: [Float] = []
        let c = SIMD2(p0.x, p0.z)
        for v in stride(from: 0, to: s.h, by: 2) {
            for u in stride(from: 0, to: s.w, by: 2) {
                let i = v * s.w + u
                guard s.conf[i] >= 2, s.depth[i] > 0.1, s.depth[i] < 1.6 else { continue }
                let p = unproject(u, v, s.depth[i], s)
                guard abs(p.y - guess) < 0.03 else { continue }
                let d = simd_distance(SIMD2(p.x, p.z), c)
                if d > 0.15 && d < 0.35 { ys.append(p.y) }
            }
        }
        guard ys.count >= 50 else { return nil }
        ys.sort()
        return ys[ys.count / 2]
    }

    private func centerPoint(_ s: DepthSample) -> SIMD3<Float>? {
        var ds: [Float] = []
        let cu = s.w / 2, cv = s.h / 2
        for v in (cv - 4)...(cv + 4) {
            for u in (cu - 4)...(cu + 4) {
                let i = v * s.w + u
                if s.conf[i] >= 1, s.depth[i] > 0.1, s.depth[i] < 2 { ds.append(s.depth[i]) }
            }
        }
        guard ds.count >= 10 else { return nil }
        ds.sort()
        return unproject(cu, cv, ds[ds.count / 2], s)
    }

    private func key(_ p: SIMD3<Float>) -> Int64 {
        let o: Int64 = 1 << 20
        let ix = Int64((p.x / voxel).rounded(.down)) + o
        let iy = Int64((p.y / voxel).rounded(.down)) + o
        let iz = Int64((p.z / voxel).rounded(.down)) + o
        return (ix << 42) | (iy << 21) | iz
    }

    private func center(of k: Int64) -> SIMD3<Float> {
        let m: Int64 = (1 << 21) - 1, o: Int64 = 1 << 20
        let ix = ((k >> 42) & m) - o, iy = ((k >> 21) & m) - o, iz = (k & m) - o
        return SIMD3((Float(ix) + 0.5) * voxel, (Float(iy) + 0.5) * voxel, (Float(iz) + 0.5) * voxel)
    }

    /// XZ 平面上的網格連通區塊，取包含（或最接近）種子點的那一團
    private func connectedCluster(_ pts: [SIMD3<Float>], seed: SIMD2<Float>, cell: Float) -> [Int] {
        func ck(_ x: Float, _ z: Float) -> SIMD2<Int32> { SIMD2(Int32((x / cell).rounded(.down)), Int32((z / cell).rounded(.down))) }
        var cells: [SIMD2<Int32>: [Int]] = [:]
        for (i, p) in pts.enumerated() { cells[ck(p.x, p.z), default: []].append(i) }
        // 種子：最接近準心的格子
        let sk = ck(seed.x, seed.y)
        var start: SIMD2<Int32>? = cells[sk] != nil ? sk : nil
        if start == nil {
            var best: Float = .infinity
            for c in cells.keys {
                let dx = Float(c.x - sk.x), dz = Float(c.y - sk.y)
                let d = dx * dx + dz * dz
                if d < best { best = d; start = c }
            }
            if best > 64 { return [] }   // 超過約 5 公分都沒有點
        }
        guard let s0 = start else { return [] }
        var seen: Set<SIMD2<Int32>> = [s0]
        var queue = [s0]
        var out: [Int] = []
        while let c = queue.popLast() {
            for i in cells[c] ?? [] { out.append(i) }
            for dx: Int32 in -1...1 {
                for dz: Int32 in -1...1 where dx != 0 || dz != 0 {
                    let n = SIMD2(c.x + dx, c.y + dz)
                    if cells[n] != nil, !seen.contains(n) { seen.insert(n); queue.append(n) }
                }
            }
        }
        return out
    }

    private func computeBox(planeY: Float) -> BoxResult? {
        // 被看到至少兩次的體素才算（去掉 LiDAR 邊緣的飛點）
        var good: [SIMD3<Float>] = []
        var goodCol: [SIMD3<UInt8>] = []
        let minHits = UInt16(max(3, min(18, Int(Float(frames) * 0.2))))
        for (k, v) in voxels where v.n >= minHits && now - v.t < memory {
            let p = center(of: k)
            if p.y - planeY > 0.008 {
                good.append(p)
                let n = UInt32(v.n)
                goodCol.append(v.r == 0 && v.g == 0 && v.b == 0 ? SIMD3(160, 160, 160) : SIMD3(UInt8(min(255, v.r / n)), UInt8(min(255, v.g / n)), UInt8(min(255, v.b / n))))
            }
        }
        guard good.count >= 40 else { return nil }

        // 只留和準心連在一起的那一團（旁邊分開的東西，例如耳機盒，不算）
        if let seed = seedXZ {
            var cells: [SIMD2<Int32>: [Int]] = [:]
            for (i, p) in good.enumerated() { cells[SIMD2(Int32((p.x / voxel).rounded(.down)), Int32((p.z / voxel).rounded(.down))), default: []].append(i) }
            let sc = SIMD2(Int32((seed.x / voxel).rounded(.down)), Int32((seed.y / voxel).rounded(.down)))
            // 起點：離準心最近的格子
            var start = sc
            if cells[sc] == nil {
                var best = Float.greatestFiniteMagnitude
                for c in cells.keys {
                    let dx = Float(c.x - sc.x), dz = Float(c.y - sc.y)
                    let d = dx * dx + dz * dz
                    if d < best { best = d; start = c }
                }
                if best > 100 { return nil }   // 4 公分內都沒有商品
            }
            var seen: Set<SIMD2<Int32>> = [start]
            var queue = [start]
            var qi = 0
            while qi < queue.count {
                let c = queue[qi]; qi += 1
                for dx: Int32 in -1...1 { for dz: Int32 in -1...1 where dx != 0 || dz != 0 {
                    let nb = SIMD2(c.x + dx, c.y + dz)
                    if cells[nb] != nil && !seen.contains(nb) { seen.insert(nb); queue.append(nb) }
                } }
            }
            var keep: [Int] = []
            for c in seen { keep.append(contentsOf: cells[c]!) }
            good = keep.map { good[$0] }
            goodCol = keep.map { goodCol[$0] }
            guard good.count >= 40 else { return nil }
        }

        // XZ 網格：去掉鄰居太少的孤立格子
        var grid: [SIMD2<Int32>: Int] = [:]
        for p in good { grid[SIMD2(Int32((p.x / voxel).rounded(.down)), Int32((p.z / voxel).rounded(.down))), default: 0] += 1 }
        var xz: [SIMD2<Float>] = []
        for (c, _) in grid {
            var n = 0
            for dx: Int32 in -1...1 { for dz: Int32 in -1...1 where dx != 0 || dz != 0 { if grid[SIMD2(c.x + dx, c.y + dz)] != nil { n += 1 } } }
            if n >= 3 { xz.append(SIMD2((Float(c.x) + 0.5) * voxel, (Float(c.y) + 0.5) * voxel)) }
        }
        guard xz.count >= 10 else { return nil }
        // 方向用凸包的最小外接矩形；長寬用 1–99 百分位，避免邊緣飛點把框撐大
        let rect = minAreaRect(convexHull(xz))
        let ca = cos(rect.angle), sa = sin(rect.angle)
        var us = xz.map { $0.x * ca + $0.y * sa }, ws = xz.map { -$0.x * sa + $0.y * ca }
        us.sort(); ws.sort()
        func pct(_ a: [Float], _ q: Float) -> Float { a[min(a.count - 1, max(0, Int(Float(a.count - 1) * q)))] }
        let u0 = pct(us, 0.01), u1 = pct(us, 0.99), w0 = pct(ws, 0.01), w1 = pct(ws, 0.99)
        let uc = (u0 + u1) / 2, wc = (w0 + w1) / 2
        let cxz = SIMD2(uc * ca - wc * sa, uc * sa + wc * ca)

        // 高度：取 98 百分位
        var ys = good.map { $0.y }
        ys.sort()
        let height = pct(ys, 0.98) - planeY

        // 取最多 2500 個點拿來顯示形狀
        let step = max(1, good.count / 6000)
        let idxs = Array(stride(from: 0, to: good.count, by: step))
        let shape = idxs.map { good[$0] }, shapeCol = idxs.map { goodCol[$0] }
        return BoxResult(center: SIMD3(cxz.x, planeY + height / 2, cxz.y),
                         angle: rect.angle,
                         length: u1 - u0, width: w1 - w0, height: height,
                         voxelCount: good.count, points: shape, colors: shapeCol)
    }
}

// MARK: - 凸包與最小外接矩形

func convexHull(_ input: [SIMD2<Float>]) -> [SIMD2<Float>] {
    let pts = input.sorted { $0.x < $1.x || ($0.x == $1.x && $0.y < $1.y) }
    if pts.count < 3 { return pts }
    func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }
    var lower: [SIMD2<Float>] = []
    for p in pts {
        while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
        lower.append(p)
    }
    var upper: [SIMD2<Float>] = []
    for p in pts.reversed() {
        while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
        upper.append(p)
    }
    lower.removeLast(); upper.removeLast()
    return lower + upper
}

struct Rect2 { var c: SIMD2<Float>; var w: Float; var h: Float; var angle: Float }

/// 旋轉卡尺：最小面積外接矩形。w 是沿 angle 方向的邊長。
func minAreaRect(_ hull: [SIMD2<Float>]) -> Rect2 {
    guard hull.count >= 2 else { return Rect2(c: hull.first ?? .zero, w: 0, h: 0, angle: 0) }
    var best = Rect2(c: .zero, w: 0, h: 0, angle: 0)
    var bestArea = Float.infinity
    for i in 0..<hull.count {
        let p = hull[i], q = hull[(i + 1) % hull.count]
        let ang = atan2(q.y - p.y, q.x - p.x)
        let c = cos(ang), s = sin(ang)
        var a0 = Float.infinity, a1 = -Float.infinity, b0 = Float.infinity, b1 = -Float.infinity
        for v in hull {
            let u = v.x * c + v.y * s, w = -v.x * s + v.y * c
            a0 = min(a0, u); a1 = max(a1, u); b0 = min(b0, w); b1 = max(b1, w)
        }
        let area = (a1 - a0) * (b1 - b0)
        if area < bestArea {
            bestArea = area
            let uc = (a0 + a1) / 2, wc = (b0 + b1) / 2
            best = Rect2(c: SIMD2(uc * c - wc * s, uc * s + wc * c), w: a1 - a0, h: b1 - b0, angle: ang)
        }
    }
    // 讓 w 是長邊
    if best.w < best.h {
        best = Rect2(c: best.c, w: best.h, h: best.w, angle: best.angle + .pi / 2)
    }
    return best
}
