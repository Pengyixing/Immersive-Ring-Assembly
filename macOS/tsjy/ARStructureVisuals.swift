import AppKit
import SwiftUI

enum ARStructureLayer: String, CaseIterable {
    case all = "全部轮廓"
    case ring = "上方黄弧"
    case arms = "双臂和箱体"
    case shoe = "下方弧板"
    case original = "原图"
}
enum ARStructureColors {
    static let upper = Color(red: 0.41, green: 0.77, blue: 1)
    static let arms = Color(red: 0.10, green: 1, blue: 0.93)
    static let plate = Color(red: 0.66, green: 1, blue: 0.24)
    static let dark = Color(red: 0.04, green: 0.09, blue: 0.14)
}

struct ARStructureCanvas: View {
    let image: CGImage
    let result: ARPhotoStructure
    var layer: ARStructureLayer = .all
    var opacity: Double = 0.95
    var marks = true
    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width / Double(image.width), size.height / Double(image.height))
            let dw = Double(image.width) * s
            let dh = Double(image.height) * s
            let rect = CGRect(x: (size.width - dw) / 2, y: (size.height - dh) / 2, width: dw, height: dh)
            ctx.clip(to: Path(rect))
            ctx.draw(Image(decorative: image, scale: 1), in: rect)
            guard layer != .original else { return }
            ctx.opacity = opacity
            let thickness = min(3.2, max(1.7, dw / 430))
            func pixel(_ p: ARPoint) -> CGPoint { CGPoint(x: rect.minX + p.x * s, y: rect.minY + p.y * s) }
            func stroke(_ points: [ARPoint], color: Color, dash: Bool = false) {
                guard points.count >= 2 else { return }
                var p = Path()
                p.addLines(points.map(pixel))
                let style = StrokeStyle(
                    lineWidth: dash ? thickness * 0.85 : thickness, lineCap: .round, lineJoin: .round,
                    dash: dash ? [5, 5] : [])
                var outline = style
                outline.lineWidth += 1.8
                ctx.stroke(p, with: .color(.black.opacity(0.66)), style: outline)
                ctx.stroke(p, with: .color(color), style: style)
            }
            func fill(_ points: [ARPoint], _ color: Color) {
                var p = Path()
                p.addLines(points.map(pixel))
                p.closeSubpath()
                ctx.fill(p, with: .color(color.opacity(0.105)))
            }
            // Dash the full candidate. Only actual nearby samples support a solid segment.
            func trace(_ line: ARTrace, _ color: Color) {
                stroke(line.path, color: color, dash: true)
                let sorted = line.observations.sorted { $0.x < $1.x }
                var path = Path()
                var prev: ARPoint?
                for p in sorted {
                    if let prev, p.distance(to: prev) < Double(result.width) * 0.005 {
                        path.addLine(to: pixel(p))
                    } else {
                        path.move(to: pixel(p))
                    }
                    prev = p
                }
                ctx.stroke(path, with: .color(.black.opacity(0.72)), lineWidth: thickness + 1.6)
                ctx.stroke(
                    path, with: .color(color),
                    style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round))
            }
            func badge(_ v: ARPoint, _ text: String) {
                let q = pixel(v)
                let radius = min(14.0, max(8, dw / 78))
                let tag = CGPoint(x: q.x, y: q.y - radius - 7)
                ctx.fill(Path(ellipseIn: CGRect(x: q.x - 3, y: q.y - 3, width: 6, height: 6)), with: .color(.white))
                let circle = Path(
                    ellipseIn: CGRect(x: tag.x - radius, y: tag.y - radius, width: 2 * radius, height: 2 * radius))
                ctx.fill(circle, with: .color(ARStructureColors.dark))
                ctx.stroke(circle, with: .color(.white), lineWidth: 1.4)
                ctx.draw(
                    Text(text).font(.system(size: radius * 1.16, weight: .bold, design: .rounded)).foregroundStyle(
                        .white), at: tag)
            }
            if layer == .all || layer == .ring, let arc = result.upper { trace(arc, ARStructureColors.upper) }
            if layer == .all || layer == .arms {
                for side in [result.left, result.right] {
                    fill(side[0].path + side[1].path.reversed(), ARStructureColors.arms)
                    for line in side { trace(line, ARStructureColors.arms) }
                }
                let box = result.housing
                fill(box, .white)
                stroke([box[1], box[2], box[3], box[0]], color: .white, dash: true)
                trace(result.roof, .white)
                if marks {
                    badge(box[0], "A")
                    badge(box[1], "B")
                }
            }
            if layer == .all || layer == .shoe {
                if let lip = result.lip {
                    fill(lip.path + result.shoe.path.reversed(), ARStructureColors.plate)
                    trace(lip, ARStructureColors.plate)
                }
                trace(result.shoe, ARStructureColors.plate)
            }
        }.background(ARStructureColors.dark)
    }
}

struct ARTrialCanvas: View {
    let frames: ARStructureTrial.Frames
    var reveal = false
    var body: some View {
        let stats = frames.stats
        Canvas { ctx, size in
            let s = min(size.width / Double(stats.width), size.height / Double(stats.height))
            let w = Double(stats.width) * s
            let h = Double(stats.height) * s
            let rect = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
            func xy(_ p: ARPoint) -> CGPoint { CGPoint(x: rect.minX + p.x * s, y: rect.minY + p.y * s) }
            ctx.clip(to: Path(rect))
            ctx.draw(Image(decorative: reveal ? frames.reveal : frames.masked, scale: 1), in: rect)
            let color = ARStructureColors.plate
            for points in stats.projectedOutlines {
                var trace = Path()
                trace.addLines(points.map(xy))
                ctx.stroke(trace, with: .color(.black.opacity(0.45)), lineWidth: 2.6)
                ctx.stroke(
                    trace, with: .color(ARStructureColors.arms.opacity(0.9)),
                    style: StrokeStyle(lineWidth: 1.6, dash: [5, 4]))
            }
            var line = Path()
            line.addLines(stats.projectedShoe.map(xy))
            ctx.stroke(line, with: .color(.black.opacity(0.68)), lineWidth: 4)
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2.5, dash: [7, 4]))
            for (i, p) in stats.anchors.enumerated() {
                let q = xy(p)
                let mark = Path(ellipseIn: CGRect(x: q.x - 5, y: q.y - 5, width: 10, height: 10))
                ctx.fill(mark, with: .color(.black))
                ctx.stroke(mark, with: .color(.white), lineWidth: 2)
                ctx.draw(
                    Text(i == 0 ? "A" : "B").font(.system(size: 14, weight: .bold)).foregroundStyle(.white),
                    at: CGPoint(x: q.x, y: q.y - 17))
            }
        }.background(ARStructureColors.dark)
    }
}

struct ARStructureReport: View {
    let image: CGImage
    let result: ARPhotoStructure
    var title: String = "七月泥水盾构"
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 30, weight: .bold)).lineLimit(1)
                Spacer()
                Text("实拍轮廓    /    \(result.width) × \(result.height) px").font(.system(size: 19, weight: .medium))
            }
            ARStructureCanvas(image: image, result: result)
                .aspectRatio(Double(result.width) / Double(result.height), contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 1030).clipShape(RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 20) {
                if result.upper != nil { key("上方黄弧", ARStructureColors.upper) }
                key("两侧斜臂", ARStructureColors.arms)
                key("箱体参考角 A / B", .white)
                key("下方弧板", ARStructureColors.plate)
                Spacer()
                Text("虚线为推算边界").foregroundStyle(.white.opacity(0.8))
            }.font(.system(size: 18, weight: .medium))
            Text(
                String(
                    format: "箱体中心在画面中线%@侧约 %.0f 像素。线条根据本张照片提取，无法据此确定设备实际回转角。", result.offset < 0 ? "左" : "右",
                    abs(result.offset))
            )
            .font(.system(size: 18)).foregroundStyle(.white.opacity(0.82))
        }.padding(24).frame(width: 1280).foregroundStyle(.white).background(ARStructureColors.dark)
    }
    private func key(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 22, height: 6)
            Text(text)
        }
    }
}

struct ARTrialReport: View {
    let frames: ARStructureTrial.Frames
    var body: some View {
        let r = frames.stats
        VStack(alignment: .leading, spacing: 16) {
            Text("七月泥水盾构    /    遮挡复测").font(.system(size: 28, weight: .bold))
            Text(String(format: "同一张照片左旋 %.0f° 并裁切。先遮住下方弧板，程序从双臂与箱体定位 A、B 两角，再推算轮廓。", r.rotationLeft))
            HStack(spacing: 16) {
                panel("01    隐藏下方弧板，推算位置", false)
                panel("02    显示原像素，检查绿线", true)
            }
            Text(
                String(
                    format: "估算左旋 %.2f°      /      弧边 %d 点      /      平均偏差 %.2f px      /      最大偏差 %.2f px",
                    r.estimatedLeft, r.visibleSamples, r.mean, r.maximum)
            )
            .font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundStyle(ARStructureColors.plate)
            Text("偏差相对已知图像变换计算。此项只检验二维复定位，不能用来推断实机角度、距离或跨项目精度。")
                .foregroundStyle(.white.opacity(0.82))
        }.font(.system(size: 18)).foregroundStyle(.white).padding(24).frame(width: 1328).background(
            ARStructureColors.dark)
    }
    private func panel(_ title: String, _ reveal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 19, weight: .semibold))
            ARTrialCanvas(frames: frames, reveal: reveal)
                .aspectRatio(Double(frames.stats.width) / Double(frames.stats.height), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }
}

@MainActor enum ARStructureExport {
    static func render<V: View>(_ view: V) throws -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let image = renderer.cgImage else { throw ARStructureFailure.image }
        return image
    }
    static func save<V: View>(_ view: V, to url: URL) throws {
        let image = try render(view)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ARStructureFailure.image
        }
        try png.write(to: url, options: .atomic)
    }
}
