import AppKit
import SwiftUI

enum ARFieldLayer: Int, CaseIterable {
    case observed, first, second, source
    var title: String {
        switch self {
        case .observed: "实测特征"
        case .first: "试放 A"
        case .second: "试放 B"
        case .source: "原图"
        }
    }
}

struct ARFieldCanvas: View {
    let image: CGImage
    let result: ARFieldResult
    let mesh: ARGripperMesh
    var layer: ARFieldLayer = .observed
    var full = false
    var body: some View {
        let test = layer == .first ? result.first : (layer == .second ? result.alternative : nil)
        let outlines = test?.outlines(mesh) ?? []
        Canvas { ctx, size in
            let w = Double(result.width)
            let h = Double(result.height)
            let s = full ? min(size.width / w, size.height / h) : max(size.width / w, size.height / h)
            let x = (size.width - w * s) / 2
            let top =
                full
                ? (size.height - h * s) / 2 : min(0, max(size.height - h * s, size.height * 0.69 - result.arch.y0 * s))
            func point(_ p: ARPoint) -> CGPoint { CGPoint(x: x + p.x * s, y: top + p.y * s) }
            let rect = CGRect(x: x, y: top, width: w * s, height: h * s)
            ctx.clip(to: Path(rect))
            ctx.draw(Image(decorative: image, scale: 1), in: rect)
            guard layer != .source else { return }
            let pink = Color(red: 1, green: 0.45, blue: 0.67)
            let ghost = layer == .second ? Color.yellow : pink
            for part in outlines where part.count > 2 {
                var line = Path()
                line.addLines(part.map(point))
                line.closeSubpath()
                ctx.fill(line, with: .color(ghost.opacity(0.09)))
                ctx.stroke(line, with: .color(.black.opacity(0.65)), lineWidth: 2.3)
                ctx.stroke(line, with: .color(ghost), style: StrokeStyle(lineWidth: 1.6, dash: [6, 3]))
            }
            var path = Path()
            var last: ARPoint?
            for p in result.measured {
                let v = point(p)
                if let last, p.x - last.x < 4 { path.addLine(to: v) } else { path.move(to: v) }
                last = p
            }
            ctx.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 5)
            ctx.stroke(
                path, with: .color(Color(red: 0.08, green: 1, blue: 0.87)),
                style: StrokeStyle(lineWidth: 3, lineCap: .round))
            for (i, p) in result.spots.enumerated() {
                let v = point(p)
                let r = max(5, 12 * s)
                let circle = Path(ellipseIn: CGRect(x: v.x - r, y: v.y - r, width: 2 * r, height: 2 * r))
                ctx.stroke(circle, with: .color(.black.opacity(0.8)), lineWidth: 4)
                ctx.stroke(circle, with: .color(.white), lineWidth: 2)
                if layer == .observed && !full && result.spots.count <= 5 {
                    let q = CGPoint(x: v.x, y: v.y - r - 21)
                    var leader = Path()
                    leader.move(to: CGPoint(x: v.x, y: v.y - r))
                    leader.addLine(to: q)
                    ctx.stroke(leader, with: .color(.white), lineWidth: 1.3)
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: q.x - 11, y: q.y - 11, width: 22, height: 22)),
                        with: .color(.black.opacity(0.78)))
                    ctx.draw(Text("\(i+1)").font(.system(size: 13, weight: .bold)).foregroundStyle(.white), at: q)
                }
            }
        }
        .background(Color(white: 0.065)).clipped()
        .overlay(alignment: .topLeading) {
            if test != nil {
                Text(layer.title + "  ·  假设位置，未确认").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(0.78), in: Capsule()).padding(10)
            }
        }
    }
}

// Triangle projection of the extracted mesh. The diagnostic image layer uses
// per-part convex outlines for its tests and displays those same outlines.
struct ARGripperPreview: View {
    let mesh: ARGripperMesh
    var yaw: Double = 18
    var pitch: Double = -15
    var body: some View {
        Canvas { ctx, size in
            let pose = ARFieldPose(yaw: yaw, pitch: pitch, scale: 1, tx: 0, ty: 0, rms: 0, samples: 0)
            let u = yaw * .pi / 180
            let t = pitch * .pi / 180
            let vertices = mesh.parts.map { $0.vertices.map(pose.project) }
            let all = vertices.flatMap { $0 }
            let x = all.map(\.x)
            let y = all.map(\.y)
            guard let left = x.min(), let right = x.max(), let top = y.min(), let bottom = y.max() else { return }
            let s = min((size.width - 24) / max(1, right - left), (size.height - 24) / max(1, bottom - top))
            func pixel(_ v: ARPoint) -> CGPoint {
                CGPoint(
                    x: size.width / 2 + (v.x - (left + right) / 2) * s,
                    y: size.height / 2 + (v.y - (top + bottom) / 2) * s)
            }
            var faces = [(Double, Path, Color)]()
            for (i, part) in mesh.parts.enumerated() {
                let depths = part.vertices.map { v in
                    (v[1] - 2475) * sin(t) + cos(t) * ((v[2] - 2135) * cos(u) - v[0] * sin(u))
                }
                for ids in part.triangles {
                    let a = vertices[i][ids[0]]
                    let b = vertices[i][ids[1]]
                    let c = vertices[i][ids[2]]
                    let nz = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
                    guard nz < -0.001 else { continue }
                    let da = depths[ids[0]]
                    let db = depths[ids[1]]
                    let dc = depths[ids[2]]
                    let nx = (b.y - a.y) * (dc - da) - (db - da) * (c.y - a.y)
                    let ny = (db - da) * (c.x - a.x) - (b.x - a.x) * (dc - da)
                    let light = abs(0.4 * nx + 0.6 * ny + 0.65 * nz) / sqrt(nx * nx + ny * ny + nz * nz)
                    let seat = part.id.hasPrefix("draw_seat") || part.id.hasPrefix("draw_pad")
                    let tone = part.id == "draw_head" ? 0.46 : (seat ? 0.09 : 0.58)
                    let color = Color(hue: tone, saturation: seat ? 0.85 : 0.50, brightness: 0.42 + light * 0.55)
                    var f = Path()
                    f.addLines([pixel(a), pixel(b), pixel(c)])
                    f.closeSubpath()
                    faces.append(((da + db + dc) / 3, f, color))
                }
            }
            for (_, poly, color) in faces.sorted(by: { $0.0 > $1.0 }) {
                ctx.fill(poly, with: .color(color))
                ctx.stroke(poly, with: .color(color), lineWidth: 0.6)
            }
        }
        .background(Color(red: 0.07, green: 0.12, blue: 0.18))
    }
}

struct ARFieldCard: View {
    var image: CGImage
    var result: ARFieldResult
    var mesh: ARGripperMesh
    var shareOnly = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("举重钳   /   实拍核验").font(.system(size: 26, weight: .bold))
                Spacer()
                Text("DEMO-RING     ·     DEMO-GRIP     /     P.82").font(
                    .system(size: 15, weight: .medium, design: .monospaced)
                ).foregroundStyle(.secondary)
            }
            HStack {
                Text(result.verdict).font(.system(size: 21, weight: .semibold)).foregroundStyle(
                    Color(red: 0.72, green: 0.29, blue: 0.04))
                Spacer()
                Text("\(result.width) × \(result.height) px   ·   静态照片").font(.system(size: 15)).foregroundStyle(
                    .secondary)
            }
            ARFieldCanvas(image: image, result: result, mesh: mesh).frame(height: 355).clipShape(
                RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 12) {
                Circle().fill(Color.teal).frame(width: 10, height: 10)
                Text("青线标出实际检出的下缘，共 \(result.measured.count) 列像素")
                Spacer()
                Text("白圈标出 \(result.spots.count) 个孔状暗点，孔位尚待图纸核实")
            }.font(.system(size: 16))
            if !shareOnly {
                Divider()
                HStack {
                    Text(result.alternative == nil ? "用其他结构复核弧边试放位置" : "同一段弧边可以对应不同位置").font(
                        .system(size: 21, weight: .bold))
                    Spacer()
                    Text("虚线为简化模型试放，仅供检查").font(.system(size: 15)).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 16) {
                    candidate(.first, result.first)
                    if let other = result.alternative { candidate(.second, other) }
                }
                if let separation = result.separation {
                    Text(String(format: "两组试放的其他部件中心最多相差 %.0f px。弧边残差仅反映局部贴合程度。", separation))
                        .font(.system(size: 18, weight: .semibold))
                }
                HStack(spacing: 20) {
                    ARGripperPreview(mesh: mesh).frame(width: 265, height: 146).clipShape(
                        RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 10) {
                        Text("复核左支承、右支承和扣头").font(.system(size: 18, weight: .bold))
                        Text(
                            "共检查 \(result.tested) 组摆法，\(result.nearCount) 组局部残差接近最小值，其中 \(result.supportHistogram[3]) 组同时通过三处轮廓检查。"
                        )
                        Text("模型取自项目整环版的 14 个重建零件。未标定相机，不能据此测量距离或控制设备。")
                            .foregroundStyle(.secondary)
                    }.font(.system(size: 16)).fixedSize(horizontal: false, vertical: true)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(
                    Color.blue.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            }
        }.padding(26).frame(width: 1080).background(Color.white).environment(\.colorScheme, .light)
    }
    private func candidate(_ layer: ARFieldLayer, _ pose: ARFieldPose) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ARFieldCanvas(image: image, result: result, mesh: mesh, layer: layer).frame(height: 266).clipShape(
                RoundedRectangle(cornerRadius: 10))
            Text(String(format: "弧边均方根误差 %.2f px    ·    独立轮廓 %d / 3 通过", pose.rms, pose.checks))
                .font(.system(size: 16, weight: .medium))
        }
    }
    @MainActor func raster() throws -> CGImage {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 1
        guard let rendered = renderer.cgImage else { throw ARFieldError.pixels }
        return rendered
    }
    @MainActor func save(_ url: URL) throws {
        let image = try raster()
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ARFieldError.pixels
        }
        try data.write(to: url, options: .atomic)
    }
}
