import AppKit
import SceneKit
import SwiftUI

struct RingStage: NSViewRepresentable {
  let pose: RingPose
  var data: Data? = nil
  @MainActor final class Director {
    let root = SCNNode()
    let camera = SCNNode()
    private var parts = [String: SCNNode]()

    private var seats = [SCNNode]()
    private let ghost = SCNNode()
    private let tip = SCNNode(geometry: SCNSphere(radius: 0.0022))
    private let goal = SCNNode(geometry: SCNSphere(radius: 0.0028))
    private let ray = SCNNode(
      geometry: SCNBox(width: 0.00065, height: 0.00065, length: 1, chamferRadius: 0))
    private let warnings = [SCNNode(), SCNNode()]
    private let cloud = SCNNode()
    private var previous: RingPose?
    private var used: Data?
    private func samples(_ points: [RingPoint], _ context: Bool, _ cut: Bool) -> SCNGeometry? {
      let samples =
        context ? points.filter(\.context) : (cut ? points.filter { $0.p.x <= 0.181 } : points)
      if samples.isEmpty { return nil }
      let src = SCNGeometrySource(vertices: samples.map { SCNVector3($0.p) })
      var colors = [Float]()
      colors.reserveCapacity(samples.count * 4)
      for p in samples {
        for i in 0..<3 { colors.append(pow(Float(p.rgb[i]) / 255, 2.2)) }
        colors.append(1)
      }
      let rgb = SCNGeometrySource(
        data: colors.withUnsafeBytes { Data($0) }, semantic: .color, vectorCount: samples.count,
        usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0,
        dataStride: 16)
      let faces = SCNGeometryElement(
        indices: Array(0..<UInt32(samples.count)), primitiveType: .point)
      faces.pointSize = context ? 0.0017 : 0.0021
      faces.minimumPointScreenSpaceRadius = 1
      faces.maximumPointScreenSpaceRadius = context ? 5 : 4
      let g = SCNGeometry(sources: [src, rgb], elements: [faces])
      let m = SCNMaterial()
      m.lightingModel = .constant
      m.diffuse.contents = NSColor.white
      g.materials = [m]
      return g
    }
    func configure(_ n: Int) throws {
      guard let bolts = parts["Bolts"] else {
        throw CocoaError(.fileReadCorruptFile)
      }
      for i in 0..<n {
        guard let panel = parts[RingSession.mesh(i)] else { throw CocoaError(.fileReadCorruptFile) }
        let node = SCNNode()
        node.name = "Slot_\(i)"
        node.addChildNode(panel.clone())
        node.addChildNode(bolts.clone())
        node.simdTransform = RingSession.at(RingSession.centres[i])
        root.addChildNode(node)
        seats.append(node)
      }
      let teal = SCNMaterial()
      teal.lightingModel = .constant
      teal.diffuse.contents = NSColor(srgbRed: 0.06, green: 0.98, blue: 0.85, alpha: 1)
      teal.transparency = 0.13
      teal.writesToDepthBuffer = false
      teal.readsFromDepthBuffer = true
      let edge = teal.copy() as! SCNMaterial
      edge.fillMode = .lines
      edge.transparency = 0.055
      for key in RingSession.panels + ["Clamp"] {
        guard let panel = parts[key] else { throw CocoaError(.fileReadCorruptFile) }
        let preview = SCNNode()
        preview.name = key
        ghost.addChildNode(preview)
        for ink in [teal, edge] {
          let copy = panel.clone()
          copy.enumerateChildNodes { child, _ in
            if let g = child.geometry?.copy() as? SCNGeometry {
              child.geometry = g
              g.materials = [ink]
              child.renderingOrder = 203
            }
          }
          preview.addChildNode(copy)
        }
      }
      ghost.name = "ARPreview"
      root.addChildNode(ghost)
      for (order, marker) in [ray, tip, goal].enumerated() {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents =
          marker === goal
          ? NSColor(srgbRed: 0.2, green: 1, blue: 0.89, alpha: 1)
          : NSColor(srgbRed: 1, green: 0.67, blue: 0.19, alpha: 1)
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
        marker.geometry?.materials = [material]
        marker.renderingOrder = 210 + order
        marker.isHidden = true
        root.addChildNode(marker)
      }
      for (index, group) in warnings.enumerated() {
        group.name = index == 0 ? "Proximity" : "Interference"
        group.isHidden = true
        root.addChildNode(group)
        let ink = SCNMaterial()
        ink.lightingModel = .constant
        ink.diffuse.contents =
          index == 0 ? NSColor.systemYellow : NSColor(srgbRed: 1, green: 0.08, blue: 0.05, alpha: 1)
        ink.readsFromDepthBuffer = false
        ink.writesToDepthBuffer = false
        let dot = SCNNode(geometry: SCNSphere(radius: 0.0031))
        let circle = SCNNode(geometry: SCNTorus(ringRadius: 0.008, pipeRadius: 0.00084))
        circle.eulerAngles.x = .pi / 2
        for mark in [dot, circle] {
          mark.geometry?.materials = [ink]
          mark.renderingOrder = 225
          group.addChildNode(mark)
        }
      }
      cloud.name = "RegisteredCloud"
      root.addChildNode(cloud)
    }
    func load(_ view: SCNView) throws {
      guard let url = Bundle.main.url(forResource: "RingSite", withExtension: "usdz") else {
        throw CocoaError(.fileNoSuchFile)
      }
      let asset = try SCNScene(url: url)
      for type in RingSession.panels {
        asset.rootNode.childNode(withName: type, recursively: true)?.enumerateChildNodes {
          child, _ in
          for finish in child.geometry?.materials ?? [] { finish.isDoubleSided = true }
        }
      }
      let scene = SCNScene()
      for node in asset.rootNode.childNodes { root.addChildNode(node) }
      for id in RingPose.pieces {
        guard let n = root.childNode(withName: id, recursively: true) else {
          throw CocoaError(.fileReadCorruptFile)
        }
        parts[id] = n
      }
      guard let profile = RingProfile.current else { throw CocoaError(.fileReadCorruptFile) }
      try configure(profile.count)
      scene.rootNode.addChildNode(root)
      let lens = SCNCamera()
      lens.usesOrthographicProjection = true
      lens.zNear = 0.003
      lens.zFar = 10
      lens.wantsHDR = true
      lens.screenSpaceAmbientOcclusionIntensity = 1.2
      lens.screenSpaceAmbientOcclusionRadius = 0.014
      lens.screenSpaceAmbientOcclusionBias = 0.0007
      lens.wantsExposureAdaptation = false
      lens.automaticallyAdjustsZRange = false
      camera.camera = lens
      camera.position = SCNVector3(0, -0.021, 1)
      scene.rootNode.addChildNode(camera)
      func light(
        _ type: SCNLight.LightType, _ power: CGFloat, _ position: SCNVector3, _ tint: NSColor
      ) {
        let node = SCNNode()
        let lamp = SCNLight()
        lamp.type = type
        lamp.intensity = power
        lamp.color = tint
        node.light = lamp
        node.position = position
        node.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(node)
      }
      light(.ambient, 315, SCNVector3(0, 1, 0.1), .white)
      light(.directional, 1010, SCNVector3(1, 2, 1.3), .white)
      light(
        .directional, 555, SCNVector3(-1, 0.7, -1),
        NSColor(red: 0.94, green: 0.96, blue: 1, alpha: 1))
      light(.directional, 335, SCNVector3(-1, 0, 1.4), .white)
      view.backgroundColor = .clear
      view.antialiasingMode = .multisampling4X
      view.scene = scene
      view.pointOfView = camera
    }

    func apply(_ p: RingPose, data: Data? = nil) {
      SCNTransaction.begin()
      SCNTransaction.disableActions = true
      defer { SCNTransaction.commit() }
      let r = p.session
      root.simdOrientation =
        simd_quatf(angle: p.pitch, axis: [1, 0, 0]) * simd_quatf(angle: p.yaw, axis: [0, 1, 0])
      root.simdPosition = -root.simdOrientation.act(p.focus)
      camera.camera?.usesOrthographicProjection = !p.inside
      camera.camera?.fieldOfView = 56 / p.zoom
      camera.position = p.inside ? SCNVector3(0, 0, 0.171) : SCNVector3(0, 0, 1)
      camera.camera?.orthographicScale =
        ((p.stationCloseUp ? 0.105 : p.face ? 0.254 : 0.231) + 0.025
          * Double(sin(p.pitch) * sin(p.pitch)))
        / (p.zoom * (p.palm ? 0.62 : 1))
      if previous?.session != r || previous?.hand != p.hand {
        for (id, m) in r.transforms(p.hand) {
          parts[id == "Segment" ? r.panel : id]?.simdTransform = m
        }
      }
      for (id, node) in parts { node.isHidden = !p.visible(id) }
      for (i, node) in seats.enumerated() { node.isHidden = p.layer == 2 || !r.filled.contains(i) }
      for n in ghost.childNodes { n.isHidden = n.name != p.previewRole }
      ghost.isHidden = p.previewMatrix == nil
      if let transform = p.previewMatrix { ghost.simdTransform = transform }
      if let g = RingGuide(p) {
        goal.isHidden = false
        tip.isHidden = g.length < 0.0001
        ray.isHidden = tip.isHidden
        tip.simdPosition = g.start
        goal.simdPosition = g.end
        ray.simdPosition = (g.start + g.end) / 2
        ray.simdOrientation = g.rotation
        ray.simdScale = [1, 1, max(g.length, 0.00001)]
      } else {
        goal.isHidden = true
        tip.isHidden = true
        ray.isHidden = true
      }
      for (i, group) in warnings.enumerated() {
        group.isHidden = p.alert == nil || p.alert?.intersecting != (i == 1)
        if let a = p.alert, !group.isHidden {
          group.simdPosition = a.marker
          group.simdOrientation = root.simdOrientation.inverse
          group.simdScale = SIMD3(repeating: max(0.44, 1 / Float(p.zoom)))
        }
      }
      cloud.isHidden = p.layer == 1 || p.layer == 0 && !p.shell
      if previous?.layer != p.layer || previous?.shell != p.shell || previous?.fit != p.fit
        || data != used
      {
        if p.layer != 1, let source = data ?? RingSurvey.bundled {
          cloud.geometry = samples(
            RingSurvey.points(source, fit: p.fit, limit: 150000, context: p.layer == 0),
            p.layer == 0, !p.shell)
        }
        used = data
      }
      previous = p
    }
  }
  func makeCoordinator() -> Director { Director() }
  func makeNSView(context: Context) -> SCNView {
    let view = SCNView(frame: .zero)
    do {
      try context.coordinator.load(view)
      context.coordinator.apply(pose, data: data)
    } catch {
      let errorLabel = NSTextField(labelWithString: "沙盘加载失败，请检查 RingSite.usdz 资源。")
      view.addSubview(errorLabel)
      errorLabel.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        errorLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        errorLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      ])
    }
    return view
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: SCNView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 640, height: proposal.height ?? 405)
  }
  func updateNSView(_ view: SCNView, context: Context) {
    context.coordinator.apply(pose, data: data)
  }
}
