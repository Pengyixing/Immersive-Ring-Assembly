import CoreGraphics
import Foundation
import RealityKit
import UIKit
import simd

/// Independent front-view comparison. Pixel locations are mapped onto a
/// virtual picture plane using a chosen scale. Never update physical anchors.
@MainActor struct RingPhotoTrial {
  typealias R = RingRegistration
  let id = UUID()
  let image: CGImage
  let hand: RingHand
  let outline: Bool
  let opacity: Float
  let placement: ProjectionPlacement
  let plane: simd_float4x4
  let size: SIMD2<Float>
  let shape: ARPhotoStructure
  init(_ image: CGImage, shape: ARPhotoStructure, state: RingProjection) throws {
    guard state.single, state.trial == nil, shape.housing.count == 4,
      image.width == shape.width, image.height == shape.height
    else { throw ARStructureFailure.housing }
    self.image = image
    self.shape = shape
    hand = state.hand
    opacity = state.opacity
    outline = state.outline
    var p = ProjectionPlacement(mode: .clamp)
    p.widthMM = state.placement.widthMM
    let view = state.eye?()
    p.inFront(of: view)
    let eye = view.map { R.xyz($0.columns.3) } ?? SIMD3(0, 1.55, 0)
    let points = shape.housing.map { SIMD2(Float($0.x), Float($0.y)) }
    let midpoint = (points[0] + points[1]) / 2
    let ab = simd_distance(points[0], points[1])
    guard ab > 2 else { throw ARStructureFailure.housing }
    let unit = p.scale * R.width / ab
    let distance = max(3.9, Float(image.width) * unit * 0.87)
    let reference = p.base * R.shift([max(2.8, 3.15 * p.scale) - distance, 0, 0])
    func onPlane(_ pixel: SIMD2<Float>) -> SIMD3<Float> {
      let d = (pixel - midpoint) * unit
      return R.point(reference, [0, -d.y, -d.x])
    }
    let marks = [0, 1, 3].map { onPlane(points[$0]) }
    let head = hand.ring.transforms(hand)["Clamp"] ?? matrix_identity_float4x4
    try p.register(marks, eye: eye, head: head)
    placement = p
    // Push the backing print behind the deepest part and preserve its
    // apparent size for the original eye point.
    let ratio: Float = 1.58
    let pixels = SIMD2(Float(image.width), Float(image.height))
    let center = eye + ratio * (onPlane(pixels / 2) - eye)
    size = pixels * unit * ratio
    plane = R.basis(
      -R.xyz(reference.columns.2), R.xyz(reference.columns.1), R.xyz(reference.columns.0), center)
  }
  func makeEntity() async throws -> Entity {
    let texture = try await TextureResource(image: image, options: .init(semantic: .color))
    var paper = UnlitMaterial()
    paper.color = .init(tint: .white, texture: .init(texture))
    let plate = ModelEntity(mesh: .generatePlane(width: size.x, height: size.y), materials: [paper])
    plate.transform = Transform(matrix: plane)
    // Keep the actual image contours on the backing plane. These never
    // inherit the training head's transform.
    var vertices = [SIMD3<Float>]()
    var indices = [UInt32]()
    func inPlate(_ point: ARPoint) -> SIMD3<Float> {
      let u = Float(point.x) / Float(image.width) - 0.5
      let v = 0.5 - Float(point.y) / Float(image.height)
      return [u * size.x, v * size.y, 0.006]
    }
    let width = size.x * 0.0016
    func trace(_ path: [ARPoint]) {
      let points = path.map(inPlate)
      for (a, b) in zip(points, points.dropFirst()) where simd_distance(a, b) > 0.00001 {
        let d = simd_normalize(b - a)
        let tangent = d * width
        let n = SIMD3<Float>(d.y, -d.x, 0) * width
        let i = UInt32(vertices.count)
        vertices += [a - n - tangent, a + n - tangent, b + n + tangent, b - n + tangent]
        indices += [i, i + 1, i + 2, i, i + 2, i + 3]
      }
    }
    for t in shape.left + shape.right { trace(t.path) }
    if let upper = shape.upper { trace(upper.path) }
    if let lip = shape.lip { trace(lip.path) }
    trace(shape.shoe.path)
    trace(shape.housing + [shape.housing[0]])
    var desc = MeshDescriptor()
    desc.positions = MeshBuffers.Positions(vertices)
    desc.primitives = .triangles(indices)
    var gold = UnlitMaterial(color: UIColor(red: 1, green: 0.79, blue: 0.16, alpha: 1))
    gold.faceCulling = .none
    let edges = ModelEntity(mesh: try MeshResource.generate(from: [desc]), materials: [gold])
    edges.name = "ImageContours"
    plate.addChild(edges)
    return plate
  }
}
