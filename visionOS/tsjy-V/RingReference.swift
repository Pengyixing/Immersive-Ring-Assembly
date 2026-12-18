import SwiftUI

extension ARReviewState {
  func housingReference(at now: TimeInterval) -> CGImage? {
    guard header?.part == .photoStructure, !expired(at: now) else { return nil }
    return visibleImage(at: now)
  }
}

struct RingReference: View {
  let state: RingProjection
  let review: ARReviewState
  let locked: Bool
  @State private var photo: CGImage?
  @State private var shape: ARPhotoStructure?
  @State private var frozen = false
  @State private var status = ""
  @State private var token = UUID()
  var body: some View {
    VStack(spacing: 6) {
      ZStack {
        if let photo {
          Image(decorative: photo, scale: 1).resizable().scaledToFit()
          if let shape { drawing(shape) }
        } else {
          Color.black.opacity(0.3)
        }
      }
      .frame(width: 410, height: 238)
      .clipShape(RoundedRectangle(cornerRadius: 14))
      HStack {
        Text(frozen ? "现场 AR · 截帧参考" : "七月泥水盾构 · 示意图")
          .font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button(frozen ? "返回示例" : "取现场 AR 帧") { load(!frozen) }.disabled(locked)
      }
      if state.single, let photo, let shape {
        Button("用这张照片试贴") { state.preview(photo, shape: shape) }.disabled(locked)
      }
      if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.yellow) }
    }.frame(width: 410)
      .onAppear { load(false) }
  }
  private func load(_ live: Bool) {
    let image: CGImage?
    if live {
      image = review.housingReference(at: ProcessInfo.processInfo.systemUptime)
    } else {
      image = Bundle.main.url(forResource: "RingHousing", withExtension: "jpg").flatMap {
        ARImages.load($0, maximum: 1800)
      }
    }
    guard let image else {
      status = live ? "暂无有效实拍轮廓帧，保留示例。" : "示例不可用。"
      return
    }
    let id = UUID()
    token = id
    frozen = live
    shape = nil
    photo = image
    status = "正在识别轮廓…"
    Task {
      let found = await Task.detached(priority: .userInitiated) {
        try? ARStructureDetector(image).detect()
      }.value
      guard token == id else { return }
      shape = found
      #if DEBUG
        if let found, state.single, VisionWorkspaceRuntime.isOfflinePreview,
          CommandLine.arguments.contains("--ui-preview-photo")
        {
          state.preview(image, shape: found)
        }
      #endif
      status = found == nil ? "未检出完整轮廓，请对照原图或返回示例。" : ""
    }
  }

  private func drawing(_ s: ARPhotoStructure) -> some View {
    Canvas { ctx, size in
      let rect = ARInspectionCanvas.imageRect(in: size, aspect: Double(s.width) / Double(s.height))
      func pixel(_ p: ARPoint) -> CGPoint {
        CGPoint(
          x: rect.minX + p.x * rect.width / Double(s.width),
          y: rect.minY + p.y * rect.height / Double(s.height))
      }
      func edge(_ points: [ARPoint], _ color: Color) {
        var path = Path()
        path.addLines(points.map(pixel))
        ctx.stroke(path, with: .color(color), lineWidth: 1.6)
      }
      for t in s.left + s.right { edge(t.path, .cyan) }
      if let upper = s.upper { edge(upper.path, .cyan) }
      edge(s.shoe.path, .green)
      edge(s.housing + [s.housing[0]], .white)
      for (label, i) in [("A", 0), ("B", 1), ("C", 3)] {
        let p = pixel(s.housing[i])
        let center = CGPoint(x: p.x + (i == 1 ? 14 : -14), y: p.y + (i == 3 ? 10 : -10))
        ctx.fill(
          Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(.white)
        )
        ctx.fill(
          Path(ellipseIn: CGRect(x: center.x - 11, y: center.y - 11, width: 22, height: 22)),
          with: .color(.black))
        ctx.draw(
          Text(label).font(.system(size: 15, weight: .bold)).foregroundStyle(.mint), at: center)
      }
    }
  }
}
