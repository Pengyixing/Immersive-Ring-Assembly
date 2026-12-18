import SwiftUI

extension ARSequenceReading.Status {
    @MainActor var shade: Color {
        switch self {
        case .locked: ARStructureColors.arms
        case .pending, .searching: Color(red: 0.53, green: 0.77, blue: 1)
        case .conflict, .lost: Color(red: 1, green: 0.45, blue: 0.40)
        case .predicted, .unsupported: Color(red: 1, green: 0.76, blue: 0.29)
        }
    }
}

struct ARSequenceCanvas: View {
    let frame: ARSequenceFrame
    var contours = true
    var points = true
    var body: some View {
        Canvas { ctx, size in
            let image = frame.image
            let r = frame.reading
            let s = min(size.width / Double(image.width), size.height / Double(image.height))
            let w = Double(image.width) * s
            let h = Double(image.height) * s
            let rect = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
            ctx.clip(to: Path(rect))
            ctx.draw(Image(decorative: image, scale: 1), in: rect)
            guard let model = r.reference, let motion = r.motion else { return }
            func pixel(_ p: ARPoint) -> CGPoint {
                CGPoint(x: rect.minX + s * p.x, y: rect.minY + s * p.y)
            }
            let thickness = max(1.65, w / 385)
            let gold = Color(red: 1, green: 0.75, blue: 0.24)
            func trace(_ path: [ARPoint], zone: ARFrameMatch.Zone) {
                guard contours, !r.hidden.contains(zone) else { return }
                let inferred = zone == .shoe ? r.status == .predicted : r.inferred.contains(zone)
                let color = inferred ? gold : (zone == .shoe ? ARStructureColors.plate : ARStructureColors.arms)
                var line = Path()
                line.addLines(path.map { pixel(motion.map($0)) })
                var pen = StrokeStyle(
                    lineWidth: thickness + 2, lineCap: .round, lineJoin: .round, dash: inferred ? [7, 6] : [])
                ctx.stroke(line, with: .color(.black.opacity(0.75)), style: pen)
                pen.lineWidth = thickness
                ctx.stroke(line, with: .color(color), style: pen)
            }
            for edge in model.left { trace(edge.path, zone: .left) }
            for edge in model.right { trace(edge.path, zone: .right) }
            trace(model.housing + [model.housing[0]], zone: .center)
            if r.shoeVisible {
                trace(model.shoe.path, zone: .shoe)
                if let lip = model.lip { trace(lip.path, zone: .shoe) }
            }
            guard points else { return }
            for m in r.inliers + (r.status == .locked ? r.shoeChecks : []) where !r.hidden.contains(m.zone) {
                let p = pixel(m.observed)
                let radius = max(2.7, w / 220)
                let dot = Path(
                    ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
                ctx.fill(dot, with: .color(.black.opacity(0.82)))
                ctx.stroke(dot, with: .color(m.zone == .shoe ? ARStructureColors.plate : .white), lineWidth: 1.7)
            }
        }.background(ARStructureColors.dark)
    }
}

struct ARSequenceSummary: View {
    let frame: ARSequenceFrame
    var body: some View {
        let r = frame.reading
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Circle().fill(r.status.shade).frame(width: 9, height: 9)
                Text(r.status.rawValue).font(.title3.bold()).foregroundStyle(r.status.shade)
            }
            Text(r.reason).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !r.regionNote.isEmpty { Text(r.regionNote).foregroundStyle(.yellow).font(.callout.bold()) }
            Divider().overlay(.white.opacity(0.18))
            line("相对参考帧", r.angle)
            line("上部匹配点", "\(r.inliers.count)")
            HStack(spacing: 8) {
                forZone(.left, "左臂")
                forZone(.center, "箱体")
                forZone(.right, "右臂")
            }
            line("弧板同向点", "\(r.shoeChecks.count)")
            line("拟合残差", r.rms.map { String(format: "%.2f px", $0) } ?? "—")
            Divider().overlay(.white.opacity(0.18))
            legend(ARStructureColors.arms, "上部参考轮廓")
            legend(ARStructureColors.plate, "弧板经独立复核")
            legend(.yellow, "虚线为短时推算", dash: true)
        }.font(.callout).foregroundStyle(.white)
            .padding(16).background(ARStructureColors.dark, in: RoundedRectangle(cornerRadius: 13))
    }
    private func line(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).foregroundStyle(.white.opacity(0.76))
            Spacer(minLength: 3)
            Text(value).monospacedDigit().bold()
        }
    }
    private func forZone(_ zone: ARFrameMatch.Zone, _ title: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.white.opacity(0.8))
            Text("\(frame.reading.inliers.filter{$0.zone == zone}.count)").font(.headline.monospacedDigit())
        }.frame(maxWidth: .infinity).padding(.vertical, 6).background(
            .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }
    private func legend(_ color: Color, _ title: String, dash: Bool = false) -> some View {
        HStack(spacing: 8) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 4))
                p.addLine(to: CGPoint(x: 22, y: 4))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 2.5, dash: dash ? [4, 3] : [])).frame(
                width: 22, height: 8)
            Text(title).font(.caption)
        }
    }
}

// Used by the repeatable offline benchmark. Labelled as a simulation on every frame.
struct ARSequenceReport: View {
    let frame: ARSequenceFrame
    let index: Int
    let event: String
    var body: some View {
        HStack(spacing: 0) {
            ARSequenceCanvas(frame: frame).frame(width: 960, height: 720)
            VStack(alignment: .leading, spacing: 10) {
                Text("现场 AR   /   连续跟踪").font(.system(size: 22, weight: .bold))
                Text("七月实拍照片生成 · 模拟测试").font(.system(size: 17)).foregroundStyle(.white.opacity(0.74))
                Divider().overlay(.white.opacity(0.22))
                Text(event).font(.system(size: 21, weight: .semibold))
                Text(String(format: "%02d / %02d       %.3f s", index + 1, ARSequenceFixture.count, frame.time))
                    .font(.system(size: 16, design: .monospaced)).foregroundStyle(.white.opacity(0.8))
                Capsule().fill(Color.white.opacity(0.16)).frame(height: 5)
                    .overlay(alignment: .leading) {
                        Capsule().fill(ARStructureColors.arms).frame(
                            width: 280 * Double(index + 1) / Double(ARSequenceFixture.count), height: 5)
                    }
                ARSequenceSummary(frame: frame).environment(\.controlSize, .large).scaleEffect(
                    1.14, anchor: .topLeading
                ).frame(width: 246, alignment: .leading)
                Spacer()
                Text("圆点为匹配点，线为参考投影\n没有相机标定或实机三维位姿").font(.system(size: 15)).foregroundStyle(.white.opacity(0.73))
            }.padding(20).frame(width: 320, height: 720, alignment: .topLeading)
        }.frame(width: 1280, height: 720).foregroundStyle(.white).background(ARStructureColors.dark)
            .environment(\.colorScheme, .dark)
    }
}

struct ARSharedSequenceFrame: View {
    let frame: ARSequenceFrame
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("现场 AR    /    相机同帧二维轮廓     ·     青色为上部，绿色为弧板")
                .font(.system(size: 18, weight: .medium)).foregroundStyle(.white).padding(.leading, 15)
            ARSequenceCanvas(frame: frame, points: false).frame(width: 1120, height: 740)
        }.padding(.top, 10).background(ARStructureColors.dark)
    }
}
