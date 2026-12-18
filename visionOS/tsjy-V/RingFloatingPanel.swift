import RealityKit
import SwiftUI
import simd

struct RingFloatingPanel: View {
  @Bindable var state: RingProjection
  var body: some View {
    Group {
      if let demo = state.demo {
        if state.handsActive {
          RingDemoHandsBar(state: state, demo: demo)
        } else {
          RingDemoPanel(state: state, demo: demo)
        }
      } else if state.handsActive {
        RingGestureHUD(state: state)
      } else {
        RingManual(
          drive: $state.hand, saved: $state.saved, data: nil, fit: .reference, projection: state,
          demo: {}
        )
      }
    }.dynamicTypeSize(.xLarge)
  }
}

// A sibling of the work site in world space. Its pose never inherits the
// rig's scale, registration or station change.
@MainActor final class RingPanelMount {
  let root = Entity()
  private let grip = ModelEntity()
  private var previous = -1
  private var single: Bool?
  private var dragStart: SIMD3<Float>?
  private var attachment: Entity?
  private let navigation: Bool
  init(navigation: Bool = false) {
    self.navigation = navigation
    root.name = navigation ? "WalkConsole" : "IndependentConsole"
    grip.name = navigation ? "WalkHandle" : "ConsoleHandle"
    grip.model = ModelComponent(
      mesh: .generateBox(size: [0.224, 0.014, 0.014], cornerRadius: 0.007),
      materials: [
        UnlitMaterial(
          color: navigation
            ? UIColor(red: 0.31, green: 0.78, blue: 1, alpha: 1)
            : UIColor(red: 0.22, green: 0.96, blue: 0.84, alpha: 1))
      ])
    var shape = CollisionComponent(shapes: [.generateBox(size: [0.29, 0.068, 0.044])])
    shape.filter = .init(group: .default, mask: [])
    grip.components.set(shape)
    grip.components.set(InputTargetComponent())
    grip.components.set(HoverEffectComponent())
    root.addChild(grip)
  }
  func attach(_ card: Entity) {
    if attachment !== card {
      attachment?.removeFromParent()
      root.addChild(card)
      attachment = card
      card.scale = .init(repeating: 1.04)
    }
  }
  func refresh(_ state: RingProjection) {
    root.isEnabled =
      navigation ? state.canWalk : state.stage == .ready && !state.showTools && state.capture == nil
        && !state.controllerPractice
    guard root.isEnabled else {
      dragStart = nil
      return
    }
    let changed = single != state.single
    single = state.single
    if changed || previous != state.panelRevision {
      let eye = state.eye?()
      let viewer = eye.map { RingRegistration.xyz($0.columns.3) } ?? [0, 1.55, 0]
      let forward = eye.map { -RingRegistration.xyz($0.columns.2) } ?? [0, 0, -1]
      let a = atan2(-forward.x, -forward.z)
      let local: SIMD3<Float> =
        state.demo != nil
        ? (navigation
          ? [-0.77 * state.panelSide, -0.10, -1.29]
          : [0.80 * state.panelSide, -0.11, -1.32])
        : state.handsActive
          ? [-0.57, -0.18, -1.18] : [state.panelSide * (navigation ? -0.70 : 0.68), -0.035, -1.19]
      root.position = viewer + simd_quatf(angle: a, axis: [0, 1, 0]).act(local)
      face(viewer)
      dragStart = nil
      previous = state.panelRevision
    }
    fit(state)
  }
  func fit(_ state: RingProjection) {
    guard let card = attachment else { return }
    let bounds = card.visualBounds(relativeTo: root)
    let bottom: Float = navigation ? 0.30 : (state.single ? 0.20 : (state.full ? 0.33 : 0.31))
    let height = bounds.extents.y
    grip.position = [0, height > 0.05 ? bounds.min.y - 0.044 : -bottom, 0.012]
  }
  private func face(_ viewer: SIMD3<Float>) {
    let toward = viewer - root.position
    root.orientation =
      simd_quatf(angle: atan2(toward.x, toward.z), axis: [0, 1, 0])
      * simd_quatf(angle: -atan2(toward.y, hypot(toward.x, toward.z)), axis: [1, 0, 0])
  }
  func move(_ delta: SIMD3<Float>, eye: simd_float4x4?) {
    let viewer = eye.map { RingRegistration.xyz($0.columns.3) } ?? [0, 1.55, 0]
    if dragStart == nil { dragStart = root.position }
    let shift = (dragStart ?? root.position) + delta - viewer
    let d = simd_length(shift)
    guard d.isFinite, d > 0.01 else { return }
    root.position = viewer + shift * (min(2.7, max(0.55, d)) / d)
    face(viewer)
  }
  func finishDrag() { dragStart = nil }
}
