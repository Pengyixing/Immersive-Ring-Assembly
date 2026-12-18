import RealityKit
import UIKit

/// Label the newly installed piece after handoff, then show the whole ring.
/// Dimensions and K/B tapers come from the same model as simulated contact.
@MainActor final class RingDemoMarks {
  private let root = Entity()
  private var previous: [Int] = []
  private var marks: [Entity] = []

  func update(_ demo: RingAssemblyDemo?, site: Entity) {
    guard let demo else {
      if root.parent != nil { root.removeFromParent() }
      return
    }
    if root.parent !== site {
      root.name = "InstalledSegments"
      root.scale = .init(repeating: RingSession.scale)
      site.addChild(root)
    }
    let r = demo.ring
    let visible = demo.summary ? r.filled : (r.released ? [r.selected] : [])
    if marks.isEmpty {
      for i in 0..<RingSession.total {
        let mark = makeMark(i)
        mark.isEnabled = false
        root.addChild(mark)
        marks.append(mark)
      }
    }
    guard visible != previous else { return }
    previous = visible
    for (index, mark) in marks.enumerated() { mark.isEnabled = visible.contains(index) }
  }

  private func makeMark(_ i: Int) -> Entity {
    typealias V = SIMD3<Float>
    let entity = Entity()
    let code = RingSession.codes[i]
    entity.name = "Installed_" + code
    let angle = RingSession.centres[i] * Float.pi / 180
    let color =
      i == RingSession.key
      ? UIColor(red: 1, green: 0.73, blue: 0.22, alpha: 1)
      : UIColor(red: 0.30, green: 0.95, blue: 0.82, alpha: 1)
    var ink = UnlitMaterial(color: color)
    ink.faceCulling = .none
    var points = [V]()
    var ids = [UInt32]()
    func p(_ x: Float, _ a: Float) -> V {
      let t = angle + a * Float.pi / 180
      return [x, -5.367 * cos(t), -5.367 * sin(t)]
    }
    func strip(_ a: V, _ b: V, _ c: V, _ d: V) {
      let n = UInt32(points.count)
      points += [a, b, c, d]
      ids += [n, n + 1, n + 2, n + 1, n + 2, n + 3]
    }
    let width: Float = 0.082
    let half = RingClearance.half - 0.055
    for x in [-half, half] {
      let edges = RingClearance.edges(i, x)
      let start = edges.x + 0.36
      let step = (edges.y - 0.36 - start) / 26
      for j in 0..<26 {
        let a = start + Float(j) * step
        strip(
          p(x - width / 2, a), p(x + width / 2, a), p(x - width / 2, a + step),
          p(x + width / 2, a + step))
      }
    }
    for n in 0..<2 {
      let inset: Float = n == 0 ? 0.36 : -0.36
      let a = RingClearance.edges(i, -half)[n] + inset
      let b = RingClearance.edges(i, half)[n] + inset
      strip(p(-half, a - 0.18), p(-half, a + 0.18), p(half, b - 0.18), p(half, b + 0.18))
    }
    var desc = MeshDescriptor(name: "InstalledEdge_" + code)
    desc.positions = MeshBuffers.Positions(points)
    desc.primitives = .triangles(ids)
    if let mesh = try? MeshResource.generate(from: [desc]) {
      entity.addChild(ModelEntity(mesh: mesh, materials: [ink]))
    }
    let badge = Entity()
    badge.components.set(BillboardComponent())
    badge.position = [0.72, -4.99 * cos(angle), -4.99 * sin(angle)]
    let plate = ModelEntity(
      mesh: .generateBox(size: [0.69, 0.40, 0.025], cornerRadius: 0.055),
      materials: [UnlitMaterial(color: UIColor(red: 0.025, green: 0.09, blue: 0.11, alpha: 1))])
    let shape = MeshResource.generateText(
      code, extrusionDepth: 0.003, font: .boldSystemFont(ofSize: 1))
    let label = ModelEntity(mesh: shape, materials: [ink])
    let bounds = label.visualBounds(relativeTo: label)
    let scale = min(0.49 / max(0.001, bounds.extents.x), 0.225 / max(0.001, bounds.extents.y))
    label.scale = .init(repeating: scale)
    label.position = V(0, 0, 0.024) - bounds.center * scale
    badge.addChild(plate)
    badge.addChild(label)
    entity.addChild(badge)
    return entity
  }
}
