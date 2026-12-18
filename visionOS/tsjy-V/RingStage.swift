import RealityKit
import SwiftUI
import UIKit

nonisolated struct RingDots: Sendable {
  var v = [SIMD3<Float>](), uv = [SIMD2<Float>](), f = [UInt32]()
  var atlas = [UInt8](repeating: 255, count: 256 * 256 * 4)
  init(_ bytes: Data, fit: RingFit, context: Bool, cut: Bool) {
    let points = RingSurvey.points(bytes, fit: fit, context: context)
    let h: Float = context ? 0.0024 : 0.00188
    for p in points {
      if context && !p.context || cut && !context && p.p.x > 0.181 { continue }
      let i = v.count / 4
      let base = UInt32(v.count)
      v += [p.p + [h, h, h], p.p + [-h, -h, h], p.p + [-h, h, -h], p.p + [h, -h, -h]]
      f += [
        base, base + 1, base + 2, base, base + 3, base + 1, base, base + 2, base + 3, base + 1,
        base + 3, base + 2,
      ]
      let t = SIMD2<Float>((Float(i % 256) + 0.5) / 256, 1 - (Float(i / 256) + 0.5) / 256)
      uv += [t, t, t, t]
      for c in 0..<3 { atlas[i * 4 + c] = p.rgb[c] }
    }
  }
}

@MainActor final class RingDirector {
  private var parts = [String: Entity]()

  private var seats = [Entity]()
  private var ghost = Entity()
  private var previous: RingPose?
  private var projectedInterior = false
  private var projectedForeground = [String]()
  private let warnings = [Entity(), Entity()]
  private let tip = ModelEntity()
  private let goal = ModelEntity()
  private let ray = ModelEntity()
  let cloud = Entity()
  func prepare(_ model: Entity) throws {
    guard let profile = RingProfile.current else { throw CocoaError(.fileReadCorruptFile) }
    for name in RingPose.pieces {
      guard let item = model.findEntity(named: name) else { throw CocoaError(.fileReadCorruptFile) }
      parts[name] = item
    }
    guard let bolts = parts["Bolts"] else {
      throw CocoaError(.fileReadCorruptFile)
    }
    seats = []

    previous = nil
    projectedInterior = false
    for i in 0..<profile.count {
      guard let piece = parts[RingSession.mesh(i)] else { throw CocoaError(.fileReadCorruptFile) }
      let slot = Entity()
      slot.name = "Slot_\(i)"
      slot.addChild(piece.clone(recursive: true))
      slot.addChild(bolts.clone(recursive: true))
      slot.transform = Transform(
        matrix: RingSession.at(RingSession.centres[i]))
      model.addChild(slot)
      seats.append(slot)
    }
    ghost = Entity()
    ghost.name = "ARPreview"
    var ink = UnlitMaterial(color: UIColor(red: 0.04, green: 0.94, blue: 0.86, alpha: 1))
    ink.blending = .transparent(opacity: .init(floatLiteral: 0.16))
    ink.writesDepth = false
    ink.readsDepth = true
    func tint(_ node: Entity) {
      if var mesh = node.components[ModelComponent.self] {
        mesh.materials = mesh.materials.map { _ in ink }
        node.components.set(mesh)
      }
      for c in node.children { tint(c) }
    }
    for key in RingSession.panels + ["Clamp"] {
      guard let piece = parts[key] else { throw CocoaError(.fileReadCorruptFile) }
      let preview = piece.clone(recursive: true)
      preview.name = key
      ghost.addChild(preview)
    }
    tint(ghost)
    model.addChild(ghost)
    for marker in [ray, tip, goal] {
      var ink = UnlitMaterial(
        color: marker === goal
          ? UIColor(red: 0.2, green: 1, blue: 0.89, alpha: 1)
          : UIColor(red: 1, green: 0.67, blue: 0.19, alpha: 1))
      ink.writesDepth = false
      ink.readsDepth = false
      let mesh: MeshResource =
        marker === ray
        ? .generateBox(size: [0.00065, 0.00065, 1])
        : .generateSphere(radius: marker === tip ? 0.0022 : 0.0028)
      marker.model = ModelComponent(mesh: mesh, materials: [ink])
      marker.isEnabled = false
      model.addChild(marker)
    }
    for (index, group) in warnings.enumerated() {
      group.name = index == 0 ? "Proximity" : "Interference"
      group.isEnabled = false
      model.addChild(group)
      guard group.children.isEmpty else { continue }
      var ink = UnlitMaterial(color: index == 0 ? .systemYellow : .systemRed)
      ink.readsDepth = false
      ink.writesDepth = false
      group.addChild(ModelEntity(mesh: .generateSphere(radius: 0.0034), materials: [ink]))
      let tick = MeshResource.generateSphere(radius: 0.001)
      for k in 0..<24 {
        let a = Float(k) * .pi / 12
        let dot = ModelEntity(mesh: tick, materials: [ink])
        dot.position = [0.008 * cos(a), 0.008 * sin(a), 0]
        group.addChild(dot)
      }
    }
    model.addChild(cloud)
    model.components.set(CollisionComponent(shapes: [.generateBox(size: [0.62, 0.34, 0.38])]))
    model.components.set(InputTargetComponent())
  }
  func draw(_ points: RingDots) async throws {
    guard !points.v.isEmpty, let p = CGDataProvider(data: Data(points.atlas) as CFData),
      let image = CGImage(
        width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 1024,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw CocoaError(.fileReadCorruptFile) }
    var mesh = MeshDescriptor(name: "X5")
    mesh.positions = MeshBuffers.Positions(points.v)
    mesh.textureCoordinates = MeshBuffers.TextureCoordinates(points.uv)
    mesh.primitives = .triangles(points.f)
    let texture = try await TextureResource(
      image: image, options: .init(semantic: .color, mipmapsMode: .none))
    var mat = UnlitMaterial()
    mat.faceCulling = .none
    mat.color = .init(tint: .white, texture: .init(texture))
    try Task.checkCancellation()
    cloud.components.set(
      ModelComponent(mesh: try MeshResource.generate(from: [mesh]), materials: [mat]))
  }
  func apply(_ p: RingPose, to model: Entity, space: BoundingBox) {
    let ext = space.extents
    model.orientation =
      simd_quatf(angle: p.pitch, axis: [1, 0, 0]) * simd_quatf(angle: p.yaw, axis: [0, 1, 0])
    let fit = min(ext.x / 0.85, ext.y / 0.85, ext.z / 1.0)
    // Keep the protruding input conveyor clear of the manual control strip.
    let magnification = p.hand == nil ? Float(p.zoom) : min(1.44, 0.81 * Float(p.zoom))
    let scale = (p.palm ? min(fit, 0.325) : fit) * magnification
    model.scale = SIMD3(repeating: scale)
    model.position =
      SIMD3(space.center.x, space.center.y + 0.013, 0) - model.orientation.act(p.focus) * scale
    applyNodes(p, to: model, magnification: magnification)
  }
  private let contour = Entity()
  private let targetOutline = Entity()
  private let gripTarget = Entity()
  func prepareProjection(_ model: Entity) throws {
    try prepare(model)
    model.components.remove(InputTargetComponent.self)
    model.components.remove(CollisionComponent.self)
    contour.name = "HousingContour"
    RingContour.populate(contour)
    model.addChild(contour)
    RingContour.populate(targetOutline)
    targetOutline.name = "GripReference"
    model.addChild(targetOutline)
    gripTarget.name = "DragYoke"
    // A small set of local volumes keeps the opening between the arms clear.
    let boxes: [(SIMD3<Float>, SIMD3<Float>)] = [
      ([-2.05, -4.48, 0], [1.2, 0.89, 1.84]),
      ([-2.05, -5.01, 0], [1.25, 0.56, 3.68]),
      ([-2.05, -3.44, 0], [1.2, 0.58, 2.86]),
      ([-2.05, -3.46, -1.66], [1.2, 0.99, 0.93]),
      ([-2.05, -3.46, 1.66], [1.2, 0.99, 0.93]),
    ]
    var collider = CollisionComponent(
      shapes: boxes.map { center, size in
        ShapeResource.generateBox(size: size * RingSession.scale).offsetBy(
          translation: center * RingSession.scale)
      })
    collider.filter = .init(group: .default, mask: [])
    gripTarget.components.set(collider)
    gripTarget.components.set(InputTargetComponent())
    model.addChild(gripTarget)
  }
  func project(_ state: RingProjection, to model: Entity) {
    model.isEnabled = state.capture == nil
    guard model.isEnabled else { return }
    model.transform = Transform(matrix: state.displayPlacement.transform)
    let single = state.single
    let p = state.pose
    // Navigation frames only move the site root. Preserve all local part
    // transforms and avoid touching dozens of unchanged render components.
    // A paused camera change can toggle the foreground cutaway at the same pose.
    let foreground = state.demo?.foreground ?? []
    if state.full && projectedInterior && p == previous && foreground == projectedForeground {
      gripTarget.isEnabled = state.canDrag
      for group in warnings where group.isEnabled { group.orientation = model.orientation.inverse }
      return
    }
    projectedInterior = state.full
    projectedForeground = foreground
    applyNodes(p, to: model, magnification: 1, onlyClamp: single)
    let lineTarget = state.full && p.previewRole == "Clamp" && p.previewMatrix != nil
    targetOutline.isEnabled = lineTarget
    if lineTarget, let target = p.previewMatrix {
      targetOutline.transform = Transform(matrix: target)
    }
    ghost.isEnabled = p.previewMatrix != nil && !lineTarget
    ghost.components.set(OpacityComponent(opacity: state.full ? 0.35 : 1))
    contour.isEnabled = state.outline && !state.full
    contour.transform = parts["Clamp"]!.transform
    gripTarget.isEnabled = state.canDrag
    gripTarget.transform = contour.transform
    for (id, item) in parts {
      let alpha: Float =
        state.full
        ? (foreground.contains(id) ? 0.10 : 1)
        : (id == "Clamp" || id == "Pin" ? state.opacity : state.surroundings)
      if item.components[OpacityComponent.self]?.opacity != alpha {
        item.components.set(OpacityComponent(opacity: alpha))
      }
    }
    let seatAlpha: Float = state.full ? 1 : state.surroundings
    for seat in seats where seat.components[OpacityComponent.self]?.opacity != seatAlpha {
      seat.components.set(OpacityComponent(opacity: seatAlpha))
    }
  }
  private func applyNodes(
    _ p: RingPose, to model: Entity, magnification: Float, onlyClamp: Bool = false
  ) {
    let r = p.session
    if previous?.session != r || previous?.hand != p.hand {
      for (id, m) in r.transforms(p.hand) {
        parts[id == "Segment" ? r.panel : id]?.transform = Transform(matrix: m)
      }
    }
    for (id, n) in parts {
      n.isEnabled = onlyClamp ? (id == "Clamp" || id == "Pin") : p.visible(id)
    }
    for (i, n) in seats.enumerated() {
      n.isEnabled = !onlyClamp && p.layer != 2 && r.filled.contains(i)
    }
    for n in ghost.children { n.isEnabled = n.name == p.previewRole }
    ghost.isEnabled = p.previewMatrix != nil
    if let matrix = p.previewMatrix { ghost.transform = Transform(matrix: matrix) }
    if let g = RingGuide(p) {
      goal.isEnabled = true
      tip.isEnabled = g.length >= 0.0001
      ray.isEnabled = tip.isEnabled
      tip.position = g.start
      goal.position = g.end
      ray.position = (g.start + g.end) / 2
      ray.orientation = g.rotation
      ray.scale = [1, 1, max(g.length, 0.00001)]
    } else {
      goal.isEnabled = false
      tip.isEnabled = false
      ray.isEnabled = false
    }
    for (i, group) in warnings.enumerated() {
      group.isEnabled = p.alert != nil && p.alert?.intersecting == (i == 1)
      if let a = p.alert, group.isEnabled {
        group.position = a.marker
        group.orientation = model.orientation.inverse
        group.scale = SIMD3(repeating: max(0.6, 1 / magnification))
      }
    }
    cloud.isEnabled = p.layer == 2 || p.layer == 0 && p.shell
    previous = p
  }
}
struct RingStage: View {
  let pose: RingPose
  var data: Data? = nil
  @State private var stage = RingDirector()
  @State private var failed = false
  @State private var empty = false
  private struct Source: Equatable {
    let bytes: Data?
    let fit: RingFit
    let layer: Int
    let cut: Bool
  }
  var body: some View {
    GeometryReader3D { proxy in
      RealityView { content in
        do {
          guard let url = Bundle.main.url(forResource: "RingSite", withExtension: "usdz") else {
            throw CocoaError(.fileNoSuchFile)
          }
          let model = try await Entity(contentsOf: url)
          try Task.checkCancellation()
          try stage.prepare(model)
          content.add(model)
          stage.apply(
            pose, to: model,
            space: content.convert(proxy.frame(in: .local), from: .local, to: .scene))
        } catch is CancellationError {} catch { failed = true }
      } update: { content in
        if let model = content.entities.first {
          stage.apply(
            pose, to: model,
            space: content.convert(proxy.frame(in: .local), from: .local, to: .scene))
        }
      }
      .task(
        id: Source(
          bytes: data, fit: pose.fit, layer: pose.layer, cut: pose.layer == 2 && !pose.shell)
      ) {
        stage.cloud.components.remove(ModelComponent.self)
        empty = false
        guard pose.layer != 1, let source = data ?? RingSurvey.bundled else { return }
        let fit = pose.fit
        let context = pose.layer == 0
        let cut = !pose.shell
        let dots = await Task.detached { RingDots(source, fit: fit, context: context, cut: cut) }
          .value
        do {
          try Task.checkCancellation()
          try await stage.draw(dots)
        } catch is CancellationError {} catch { if !Task.isCancelled { empty = true } }
      }
      .overlay { if failed { Text("现场模型资源加载失败") } else if empty { Text("当前剖面没有点云，请调整配准") } }
    }.frame(maxDepth: .infinity)
  }
}
