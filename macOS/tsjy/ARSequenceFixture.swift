import CoreGraphics
import Foundation

// A controlled regression input, never used to initialize or correct the tracker.
// The photo's whole image is moved. Independent masks and a cut strip exercise
// rejection rules; they do not model real device articulation or camera geometry.
nonisolated enum ARSequenceFixture {
    static let fps = 8.0
    static let count = 64
    struct Frame: @unchecked Sendable {
        let image: CGImage
        let truth: ARFrameMotion
        let label: String
    }
    static func make(_ source: CGImage, index: Int) throws -> Frame {
        let w = Double(source.width)
        let h = Double(source.height)
        let i = Double(index)
        let left = index < 35 ? 9 * sin(i * 0.071) : -6 + 0.40 * (i - 35)
        let scale = 1 + 0.055 * sin(i * 0.103)
        let dx = 0.036 * w * sin(i * 0.112)
        let dy = 0.019 * h * sin(i * 0.135)
        let angle = left * Double.pi / 180
        let a = cos(angle) * scale
        let b = -sin(angle) * scale
        let truth = ARFrameMotion(a: a, b: b, tx: (w - a * w + b * h) / 2 + dx, ty: (h - b * w - a * h) / 2 + dy)
        guard
            let ctx = CGContext(
                data: nil, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ARStructureFailure.image }
        let all = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(CGColor(gray: 0.085, alpha: 1))
        ctx.fill(all)
        ctx.translateBy(x: w / 2 + dx, y: h / 2 - dy)
        ctx.rotate(by: angle)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -w / 2, y: -h / 2)
        ctx.interpolationQuality = .high
        var label = index < 35 ? "画面左旋与缩放" : "大幅换位后返回"
        if (31...34).contains(index) {
            label = "整帧遮挡"
        } else {
            ctx.draw(source, in: all)
            switch index {
            case 7...12:
                label = "左臂遮挡"
                ctx.fill(CGRect(x: 0, y: h * 0.49, width: w * 0.32, height: h * 0.40))
            case 17...24:
                label = "下方弧板遮挡"
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.54))
            case 49...55:
                label = "下部图带单独右移"
                ctx.clip(to: CGRect(x: 0, y: h * 0.34, width: w, height: h * 0.15))
                ctx.fill(all)
                ctx.draw(source, in: all.offsetBy(dx: 0.022 * w, dy: 0))
            default:
                if index >= 40 { label = "画面平移与旋转" }
            }
        }
        guard let image = ctx.makeImage() else { throw ARStructureFailure.image }
        return Frame(image: image, truth: truth, label: label)
    }
}
