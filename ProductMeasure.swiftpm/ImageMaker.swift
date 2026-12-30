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
            let a = P(l / 2, 0, 0), b = P(0, 0, w / 2), hh = P(0, h / 2, 0)
            label("長 \(L)", CGPoint(x: a.x + 40, y: a.y + 50))
            label("寬 \(W)", CGPoint(x: b.x - 40, y: b.y + 50))
            label("高 \(H)", CGPoint(x: hh.x - 110, y: hh.y))

            let note: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 30), .foregroundColor: UIColor.gray]
            ("單位：mm　LiDAR 自動量測，外接盒尺寸" as NSString).draw(at: CGPoint(x: 80, y: size.height - 80), withAttributes: note)
        }
    }
}
