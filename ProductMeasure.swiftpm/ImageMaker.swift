import UIKit
import Vision
import CoreImage

enum ImageMaker {

    /// 用 Vision 切出前景主體，貼到白底上
    static func whiteBackgroundCutout(from image: CIImage, context: CIContext) -> UIImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first else { return nil }
            let masked = try obs.generateMaskedImage(ofInstances: obs.allInstances, from: handler, croppedToInstancesExtent: true)
            let fg = CIImage(cvPixelBuffer: masked)
            // 四周留白 12%
            let pad = max(fg.extent.width, fg.extent.height) * 0.12
            let canvas = fg.extent.insetBy(dx: -pad, dy: -pad)
            let white = CIImage(color: CIColor.white).cropped(to: canvas)
            let out = fg.composited(over: white)
            guard let cg = context.createCGImage(out, from: canvas) else { return nil }
            return UIImage(cgImage: cg)
        } catch {
            return nil
        }
    }

    /// 尺寸圖：上方商品圖，下方等角示意盒 + 尺寸
    static func dimensionSheet(product: UIImage, L: Int, W: Int, H: Int) -> UIImage {
        let size = CGSize(width: 1500, height: 1900)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            let c = ctx.cgContext
            UIColor.white.setFill()
            c.fill(CGRect(origin: .zero, size: size))

            let title: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 64, weight: .bold), .foregroundColor: UIColor.black]
            let sub: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 46, weight: .medium), .foregroundColor: UIColor.darkGray]
            ("商品尺寸" as NSString).draw(at: CGPoint(x: 80, y: 70), withAttributes: title)
            ("長 \(L) × 寬 \(W) × 高 \(H) mm" as NSString).draw(at: CGPoint(x: 80, y: 160), withAttributes: sub)

            // 商品圖
            let area = CGRect(x: 80, y: 260, width: 1340, height: 820)
            let s = min(area.width / product.size.width, area.height / product.size.height)
            let pw = product.size.width * s, ph = product.size.height * s
            product.draw(in: CGRect(x: area.midX - pw / 2, y: area.midY - ph / 2, width: pw, height: ph))

            // 等角示意盒
            let maxD = CGFloat(max(L, W, H, 1))
            let k = 420 / maxD
            let l = CGFloat(L) * k, w = CGFloat(W) * k, h = CGFloat(H) * k
            let c30 = cos(CGFloat.pi / 6), s30 = sin(CGFloat.pi / 6)
            let origin = CGPoint(x: 750 - (l - w) * c30 / 2, y: 1150 + h + (l + w) * s30 + 60)
            func P(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CGPoint {
                CGPoint(x: origin.x + x * c30 - z * c30, y: origin.y - y - x * s30 - z * s30)
            }
            let orange = UIColor(red: 1, green: 0.31, blue: 0, alpha: 1)
            let faces: [([CGPoint], CGFloat)] = [
                ([P(0, h, 0), P(l, h, 0), P(l, h, w), P(0, h, w)], 0.10),   // 頂
                ([P(0, 0, 0), P(l, 0, 0), P(l, h, 0), P(0, h, 0)], 0.18),   // 前（長）
                ([P(0, 0, 0), P(0, 0, w), P(0, h, w), P(0, h, 0)], 0.26)    // 側（寬）
            ]
            for (pts, a) in faces {
                c.beginPath(); c.addLines(between: pts); c.closePath()
                c.setFillColor(orange.withAlphaComponent(a).cgColor); c.fillPath()
                c.beginPath(); c.addLines(between: pts); c.closePath()
                c.setStrokeColor(UIColor.black.cgColor); c.setLineWidth(4); c.strokePath()
            }
            let lab: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 44, weight: .bold), .foregroundColor: orange]
            func label(_ t: String, _ p: CGPoint) {
                let str = t as NSString, sz = str.size(withAttributes: lab)
                str.draw(at: CGPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2), withAttributes: lab)
            }
            let a = P(l / 2, 0, 0), b = P(0, 0, w / 2), hh = P(0, h / 2, w)
            label("長 \(L)", CGPoint(x: a.x + 40, y: a.y + 50))
            label("寬 \(W)", CGPoint(x: b.x - 40, y: b.y + 50))
            label("高 \(H)", CGPoint(x: hh.x - 90, y: hh.y))

            let note: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 30), .foregroundColor: UIColor.gray]
            ("單位：mm　LiDAR 自動量測，外接盒尺寸" as NSString).draw(at: CGPoint(x: 80, y: size.height - 80), withAttributes: note)
        }
    }

    /// 尺寸圖（真實形狀）：用 LiDAR 點雲畫出商品的俯視、側視輪廓，顏色取自相機
    /// points：商品座標（公尺），x 沿長、z 沿寬、y 從桌面往上
    static func shapeSheet(points: [SIMD3<Float>], colors: [SIMD3<UInt8>], L: Int, W: Int, H: Int) -> UIImage {
        let size = CGSize(width: 1500, height: 1700)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            let c = ctx.cgContext
            UIColor.white.setFill(); c.fill(CGRect(origin: .zero, size: size))
            let title: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 64, weight: .bold), .foregroundColor: UIColor.black]
            let sub: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 46, weight: .medium), .foregroundColor: UIColor.darkGray]
            let cap: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 34, weight: .semibold), .foregroundColor: UIColor.gray]
            ("商品尺寸" as NSString).draw(at: CGPoint(x: 80, y: 60), withAttributes: title)
            ("長 \(L) × 寬 \(W) × 高 \(H) mm" as NSString).draw(at: CGPoint(x: 80, y: 150), withAttributes: sub)
            guard !points.isEmpty else { return }

            let Lm = CGFloat(max(L, 1)), Wm = CGFloat(max(W, 1)), Hm = CGFloat(max(H, 1))
            let k = min(1100 / Lm, 560 / Wm, 420 / Hm)          // 每 mm 幾像素（兩個視圖同比例）
            let dot = max(4, 4.5 * k)                            // 每個點畫成的圓點大小（約 4.5mm）
            let orange = UIColor(red: 1, green: 0.31, blue: 0, alpha: 1)
            let idx = Array(points.indices)

            func drawView(origin: CGPoint, project: (SIMD3<Float>) -> CGPoint, order: [Int]) {
                for i in order {
                    let q = project(points[i]), col = colors.indices.contains(i) ? colors[i] : SIMD3(150, 150, 150)
                    c.setFillColor(UIColor(red: CGFloat(col.x) / 255, green: CGFloat(col.y) / 255, blue: CGFloat(col.z) / 255, alpha: 1).cgColor)
                    c.fillEllipse(in: CGRect(x: origin.x + q.x - dot / 2, y: origin.y + q.y - dot / 2, width: dot, height: dot))
                }
            }
            func arrow(_ a: CGPoint, _ b: CGPoint, _ text: String, offset: CGPoint) {
                c.setStrokeColor(orange.cgColor); c.setLineWidth(4)
                c.beginPath(); c.move(to: a); c.addLine(to: b); c.strokePath()
                let ang = atan2(b.y - a.y, b.x - a.x)
                for (p, sgn) in [(a, CGFloat(1)), (b, CGFloat(-1))] {
                    c.beginPath(); c.move(to: p)
                    c.addLine(to: CGPoint(x: p.x + sgn * 18 * cos(ang - 0.4), y: p.y + sgn * 18 * sin(ang - 0.4)))
                    c.addLine(to: CGPoint(x: p.x + sgn * 18 * cos(ang + 0.4), y: p.y + sgn * 18 * sin(ang + 0.4)))
                    c.closePath(); c.setFillColor(orange.cgColor); c.fillPath()
                }
                let at: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 42, weight: .bold), .foregroundColor: orange]
                let str = text as NSString, sz = str.size(withAttributes: at)
                str.draw(at: CGPoint(x: (a.x + b.x) / 2 - sz.width / 2 + offset.x, y: (a.y + b.y) / 2 - sz.height / 2 + offset.y), withAttributes: at)
            }

            // 俯視（從上往下看）：x→右，z→下；高的點後畫，蓋在上面
            ("俯視" as NSString).draw(at: CGPoint(x: 80, y: 250), withAttributes: cap)
            let topO = CGPoint(x: 750, y: 310 + Wm * k / 2 + 20)
            drawView(origin: topO, project: { p in CGPoint(x: CGFloat(p.x) * 1000 * k, y: CGFloat(p.z) * 1000 * k) },
                     order: idx.sorted { points[$0].y < points[$1].y })
            let tl = CGPoint(x: topO.x - Lm * k / 2, y: topO.y - Wm * k / 2), br = CGPoint(x: topO.x + Lm * k / 2, y: topO.y + Wm * k / 2)
            arrow(CGPoint(x: tl.x, y: br.y + 50), CGPoint(x: br.x, y: br.y + 50), "長 \(L)", offset: CGPoint(x: 0, y: 34))
            arrow(CGPoint(x: tl.x - 50, y: tl.y), CGPoint(x: tl.x - 50, y: br.y), "寬 \(W)", offset: CGPoint(x: -70, y: 0))

            // 側視（從正面看）：x→右，y→上；靠近觀看者（z 小）的點後畫
            let sideTop = br.y + 170
            ("側視" as NSString).draw(at: CGPoint(x: 80, y: sideTop - 40), withAttributes: cap)
            let sideO = CGPoint(x: 750, y: sideTop + Hm * k + 20)      // 桌面那條線
            drawView(origin: sideO, project: { p in CGPoint(x: CGFloat(p.x) * 1000 * k, y: -CGFloat(p.y) * 1000 * k) },
                     order: idx.sorted { points[$0].z > points[$1].z })
            c.setStrokeColor(UIColor.lightGray.cgColor); c.setLineWidth(2)
            c.beginPath(); c.move(to: CGPoint(x: 120, y: sideO.y)); c.addLine(to: CGPoint(x: 1380, y: sideO.y)); c.strokePath()
            arrow(CGPoint(x: sideO.x - Lm * k / 2 - 50, y: sideO.y), CGPoint(x: sideO.x - Lm * k / 2 - 50, y: sideO.y - Hm * k), "高 \(H)", offset: CGPoint(x: -70, y: 0))

            let note: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 30), .foregroundColor: UIColor.gray]
            ("單位：mm　形狀與顏色來自 LiDAR 點雲，尺寸為外接盒" as NSString).draw(at: CGPoint(x: 80, y: size.height - 70), withAttributes: note)
        }
    }
}
