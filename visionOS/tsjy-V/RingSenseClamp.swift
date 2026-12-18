import Observation
import simd

/// Owns the offline exercise clock while both panels are folded away, so
/// looking around during a transfer neither doubles nor stalls the animation.
/// The controller never writes poses, calls the gateway, or bypasses contact tests.
@MainActor @Observable final class RingSenseClamp {
  typealias Jog = RingHand.Jog
  enum Intent: Equatable {
    case idle, driving(Jog), centre, stopped, holding, unavailable, release
  }

  static let holdDuration = 0.6
  private(set) var intent = Intent.idle
  private(set) var progress: Float = 0
  var showKeys = false
  private(set) var driving = true
  @ObservationIgnored private var elapsed: Double = 0

  func reset() {
    change(.idle)
  }

  func toggleRightStick() {
    reset()
    driving.toggle()
  }

  private func change(_ next: Intent) {
    if next != .holding {
      elapsed = 0
      if progress != 0 { progress = 0 }
    }
    if intent != next { intent = next }
  }

  // An ineligible press cannot turn into a grab as the trolley arrives.
  // Hold once per transfer, releasing before the next action can start.
  private func confirm(_ hand: inout RingHand, pressed: Bool, dt: Double) {
    guard hand.canAct else {
      if intent != .release { change(.unavailable) }
      return
    }
    if pressed {
      change(.holding)
      return
    }
    guard intent == .holding else { return }
    elapsed += dt
    if elapsed + 1e-9 >= Self.holdDuration {
      hand.operateOffline()
      change(.release)
    } else {
      progress = Float(elapsed / Self.holdDuration)
    }
  }

  // Pick one dominant axis per deflection. Crossing diagonally, releasing R1
  // mid-stroke or holding past a detent must never start a different motion.
  private func direction(_ v: SIMD2<Float>, grip: Bool) -> Jog? {
    if grip {
      guard abs(v.y) > abs(v.x) else { return nil }
      return v.y > 0 ? .retract : .extend
    }
    if abs(v.y) > 1.15 * abs(v.x) { return v.y > 0 ? .forward : .back }
    if abs(v.x) > 1.15 * abs(v.y) { return v.x > 0 ? .cw : .ccw }
    return nil
  }

  private func request(
    _ pad: RingSensePad, previous: RingSensePad, hand: inout RingHand, dt: Double
  ) -> Jog? {
    let axis = pad.axis
    if pad.upper && !previous.upper && !pad.lower {
      if pad.grip {
        if axis == .zero { hand.assist.toggle() }
      } else {
        hand.pause(!hand.paused)
      }
      change(.centre)
      return nil
    }
    if pad.upper || hand.paused {
      change(.centre)
      return nil
    }
    if pad.lower {
      if axis == .zero && !pad.grip && intent != .centre {
        confirm(&hand, pressed: !previous.lower, dt: dt)
      } else {
        change(.release)
      }
      return nil
    }
    guard axis != .zero else {
      reset()
      return nil
    }
    if intent == .stopped || intent == .centre { return nil }
    guard !previous.lower, !hand.handingOver,
      let jog = direction(axis, grip: pad.grip),
      intent == .idle || intent == .driving(jog)
    else {
      change(.centre)
      return nil
    }
    change(.driving(jog))
    return jog
  }

  func tick(
    _ state: RingProjection, pad: RingSensePad, previous: RingSensePad, fine: Bool,
    seconds: Double
  ) {
    guard state.controllerPractice, state.sense.clamp === self else { return }
    let dt = min(0.05, seconds)
    var hand = state.sceneHand
    let jog = driving ? request(pad, previous: previous, hand: &hand, dt: dt) : nil
    if jog != nil || hand.animating {
      var keys = Set<Jog>()
      if let jog { keys.insert(jog) }
      let gain = jog == .cw || jog == .ccw ? abs(pad.axis.x) : abs(pad.axis.y)
      hand.control(dt, buttons: &keys, fine: fine || state.manualFine, gain: gain)
      if let jog, !keys.contains(jog) { change(.stopped) }
    }
    if hand != state.sceneHand { state.sceneHand = hand }
  }
}
