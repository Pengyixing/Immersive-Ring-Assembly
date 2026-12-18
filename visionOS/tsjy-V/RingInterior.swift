import RealityKit
import SwiftUI
import simd

enum RingExperience: String, CaseIterable {
  case interior = "全沉浸"
  case scene = "整机投射"
  case clamp = "仅举重钳"
}

nonisolated enum RingStation: String, CaseIterable {
  case track = "取片位"
  case gallery = "左侧走台"
  case rightGallery = "右侧走台"
  case center = "正视环面"
  case crown = "封顶位"
  case supply = "回看送片"

  var shortName: String {
    switch self {
    case .track: "取片"
    case .gallery: "左台"
    case .rightGallery: "右台"
    case .center: "正视"
    case .crown: "封顶"
    case .supply: "送片"
    }
  }

  // Blender: deck grating at -1.625 m, 67 mm deep. Stand on the
  // walkway, just behind the yellow top rail (|z| = 3.411, y = -0.431).
  static let deckSurface: Float = -1.625 + 0.067 / 2
  static let standingEye = deckSurface + 1.65
  static let railOffset: Float = 3.59

  // These are eye locations in the full-size Blender work site, in metres.
  var position: SIMD3<Float> {
    switch self {
    case .track: [7.68, -1.92, 1.88]
    case .gallery: [11.5, Self.standingEye, Self.railOffset]
    case .rightGallery: [11.5, Self.standingEye, -Self.railOffset]
    case .center: [6.85, -0.42, 0]
    case .crown: [4.9, 2.66, 0]
    case .supply: [3.74, -1.68, -1.72]
    }
  }
  func placement(_ eye: simd_float4x4?) -> ProjectionPlacement {
    RingWalk(self).placement(eye)
  }
}

@MainActor final class RingInterior {
  let root = Entity()
  private var built = false
  private let lighting = Entity()
  private var receiver: ImageBasedLightReceiverComponent?
  private var wasFull = false
  func light(_ site: Entity) async {
    guard let url = Bundle.main.url(forResource: "RingPano", withExtension: "jpg"),
      let panorama = ARImages.load(url, maximum: 1024),
      let environment = try? await EnvironmentResource(
        equirectangular: panorama, withName: "TSJYWorkshopLight")
    else { return }
    lighting.components.set(
      ImageBasedLightComponent(source: .single(environment), intensityExponent: 1.1))
    lighting.name = "WorkshopLight"
    root.addChild(lighting)
    receiver = ImageBasedLightReceiverComponent(imageBasedLight: lighting)
    if wasFull { setLighting(site, true) }
  }
  private func setLighting(_ site: Entity, _ on: Bool) {
    if on, let receiver {
      site.components.set(receiver)
      root.components.set(receiver)
    } else {
      site.components.remove(ImageBasedLightReceiverComponent.self)
      root.components.remove(ImageBasedLightReceiverComponent.self)
    }
  }
  // Extend the open delivery end of the cutaway. The exercise is still a
  // single dynamic rig, with no duplicate rings, tools or collision targets.
  func update(site: Entity, state: RingProjection) {
    if wasFull != state.full {
      setLighting(site, state.full)
      wasFull = state.full
    }
    root.isEnabled = state.full
    guard state.full else { return }
    if !built {
      build(site)
      built = true
    }
    var t = site.transform
    t.scale = [1, 1, 1]
    root.transform = t
  }
  private func build(_ site: Entity) {
    root.name = "TunnelSurround"
    let continuation = Entity()
    continuation.scale = .init(repeating: 1 / RingSession.scale)
    continuation.position.x = 11.4
    for id in ["Liner", "Support", "Crown", "Near", "Gallery", "Balcony", "Overhead"] {
      if let source = site.findEntity(named: id) {
        let segment = source.clone(recursive: true)
        segment.name = "Rear_" + id
        segment.isEnabled = true
        segment.components.remove(OpacityComponent.self)
        continuation.addChild(segment)
      }
    }
    root.addChild(continuation)
    let steel = SimpleMaterial(
      color: UIColor(white: 0.26, alpha: 1), roughness: 0.68, isMetallic: true)
    let enamel = SimpleMaterial(
      color: UIColor(red: 0.52, green: 0.48, blue: 0.39, alpha: 1), roughness: 0.73,
      isMetallic: false)
    let rubber = SimpleMaterial(
      color: UIColor(white: 0.072, alpha: 1), roughness: 0.85, isMetallic: false)
    let yellow = SimpleMaterial(
      color: UIColor(red: 0.84, green: 0.54, blue: 0.09, alpha: 1), roughness: 0.54,
      isMetallic: false)
    let white = UnlitMaterial(color: UIColor(red: 1, green: 0.97, blue: 0.88, alpha: 1))
    let unit = MeshResource.generateBox(size: 1)
    func box(_ p: SIMD3<Float>, _ size: SIMD3<Float>, _ m: any RealityKit.Material) {
      let e = ModelEntity(mesh: unit, materials: [m])
      e.position = p
      e.scale = size
      root.addChild(e)
    }
    // Closed maintenance bulkhead beyond the conveyor and the surrounding
    // tunnel sleeves prevent gaps in the authored cutaway from opening to void.
    box([23.15, 0, 0], [0.3, 13, 13], steel)
    box([-7.16, 0, 0], [0.15, 13, 13], rubber)
    let sleeve = ModelEntity(mesh: .generateCylinder(height: 32, radius: 6.5), materials: [rubber])
    var liner = rubber
    liner.faceCulling = .front
    sleeve.model?.materials = [liner]
    sleeve.orientation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
    sleeve.position = [8, 0, 0]
    root.addChild(sleeve)
    for i in -4...4 {
      box([22.94, 0, 1.08 * Float(i)], [0.12, 10.6, 0.98], enamel)
    }
    box([22.7, 0, 0], [0.34, 7.75, 4.6], steel)
    for k in -11...11 { box([22.46, Float(k) * 0.30, 0], [0.25, 0.20, 4.2], rubber) }
    for k in 0..<10 { box([14.6 + Float(k) * 0.84, -4.22, 0], [0.70, 0.16, 3.4], steel) }
    for s: Float in [-1, 1] {
      box([18.5, -4.28, s * 1.75], [8.3, 0.28, 0.14], enamel)
      box([18.5, -3.36, s * 1.75], [8.3, 0.07, 0.07], yellow)
      for k in 0..<7 { box([14.7 + Float(k) * 1.32, -3.84, s * 1.75], [0.07, 1, 0.07], yellow) }

      for k in 0..<10 {
        let x = 1.88 + Float(k) * 2.17
        box([x, 0.79, 4.847 * s], [1.42, 0.098, 0.034], white)
      }
      box([-4.4, -0.25, s * 4.6], [1.9, 0.09, 0.08], white)
    }
    for (point, power) in [
      (SIMD3<Float>(1.7, 0.7, 3.9), Float(12800)), ([-1, 1.3, -3.65], 11800),
      ([8.4, 2.9, -0.55], 9500),
    ] {
      let light = PointLight()
      light.light.intensity = power
      light.light.attenuationRadius = 12
      light.light.color = UIColor(red: 1, green: 0.96, blue: 0.89, alpha: 1)
      light.position = point
      root.addChild(light)
    }
  }
}
