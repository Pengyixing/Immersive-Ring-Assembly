import RealityKit
import UIKit

/// Keep confirmation feedback at the simulated bore even when the panel is out
/// of sight. The ticks are display-only and cannot receive gaze or pinch input.
@MainActor final class RingHandCue {
  let root = Entity()
  private let count = 24
  private var lastCount = -1

  init() {
    root.name = "HandConfirmation"
    root.isEnabled = false
    root.components.set(BillboardComponent())
  }

  private func makeTicks() {
    var ink = UnlitMaterial(color: UIColor(red: 0.44, green: 1, blue: 0.8, alpha: 1))
    ink.readsDepth = false
    ink.writesDepth = false
    let bead = MeshResource.generateSphere(radius: 0.09)
    for i in 0..<count {
      let a = Float(i) * 2 * Float.pi / Float(count)
      let dot = ModelEntity(mesh: bead, materials: [ink])
      dot.position = [sin(a), cos(a), 0]
      root.addChild(dot)
    }
  }

  func update(_ state: RingProjection) {
    let h = state.sceneHand
    guard state.inPractice && (state.handsActive || state.controllingClamp) && h.canAct else {
      if root.isEnabled { root.isEnabled = false }
      return
    }
    if root.children.isEmpty { makeTicks() }
    root.isEnabled = true
    let centre = h.aim?.goal ?? RingWalk.yoke(h) * RingSession.scale
    root.position = centre
    let distance = simd_distance(state.observer.position, centre / RingSession.scale)
    root.scale = .init(repeating: min(0.34, max(0.055, distance * 0.031)) * RingSession.scale)
    let n: Int
    if state.controllingClamp, let amount = state.sense.clamp?.progress, amount > 0 {
      n = max(1, Int((Float(count) * amount).rounded(.up)))
    } else if case .confirm(let amount) = state.gestures.toolIntent {
      n = max(1, Int((Float(count) * amount).rounded(.up)))
    } else {
      n = 0
    }
    guard n != lastCount else { return }
    lastCount = n
    for (i, dot) in root.children.enumerated() {
      let filled = i < n
      dot.isEnabled = filled || i % 6 == 0
      dot.scale = .init(repeating: filled ? 1.22 : 0.8)
    }
  }
}
