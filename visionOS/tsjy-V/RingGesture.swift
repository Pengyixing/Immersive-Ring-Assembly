import Foundation
import simd

// The recognizer only sees palm centres and fingertip separations in metres.
// It has no dependency on an AR session, video, network or machine controls.
nonisolated struct RingFingerSample {
  typealias V = SIMD3<Float>
  let time: Double
  let palm: V
  let index: Float?
  let middle: Float?
  let ring: Float?

  var valid: Bool {
    time.isFinite && palm.x.isFinite && palm.y.isFinite && palm.z.isFinite
      && [index, middle, ring].compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 && $0 < 0.4 }
  }
}

nonisolated struct RingGesture {
  typealias V = SIMD3<Float>
  enum Side { case left, right }
  enum Intent: Equatable {
    case missing, openFirst, ready, centred, orbitReady, release, notAligned
    case travel(V)  // viewer right, up, forward
    case orbit(Float)
    case jog(RingHand.Jog, Float)
    case confirm(Float)
    case handoff
  }
  private enum Pinch { case middle, ring }
  private struct Hold {
    let finger: Pinch
    let since: Double
    let origin: V
    let right: V
    let forward: V
    let phase: RingHand.Phase
    var axis: Int?
    var filtered = V.zero
    var stopped: RingHand.Jog?
  }

  static let maximumAge = 0.12
  static let confirmation = 0.80
  private static let close: Float = 0.023
  private static let open: Float = 0.036
  private static let dead: Float = 0.018
  let side: Side
  private var last: Double?
  private var armed = false
  private var hold: Hold?
  private(set) var output: Intent = .missing
  init(_ side: Side) { self.side = side }

  mutating func lose() {
    last = nil
    armed = false
    hold = nil
    output = .missing
  }
  mutating func expire(at now: Double) {
    if let last, !now.isFinite || now - last > Self.maximumAge || last - now > 0.04 { lose() }
  }
  mutating func atLimit(_ jog: RingHand.Jog) {
    hold?.stopped = jog
    output = .centred
  }
  private mutating func needRelease(_ reason: Intent = .openFirst) {
    armed = false
    hold = nil
    output = reason
  }
  mutating func receive(
    _ sample: RingFingerSample, at now: Double, eye: simd_float4x4, walkBasis: simd_float4x4? = nil,
    hand: RingHand
  ) {
    guard sample.valid, now.isFinite, now - sample.time <= Self.maximumAge,
      sample.time <= now + 0.04
    else {
      lose()
      return
    }
    if let last {
      guard sample.time > last else {
        expire(at: now)
        return
      }
      if sample.time - last > Self.maximumAge { lose() }
    }
    last = sample.time
    // The sensor can deliver more than one sample between render ticks.
    // Only the next simulation tick can consume the completed hold.
    if output == .handoff { return }
    let m = sample.middle
    let r = sample.ring
    let opened = (m ?? 0) >= Self.open && (r ?? 0) >= Self.open
    if opened {
      armed = true
      hold = nil
      output = .ready
      return
    }
    guard armed else {
      if output != .release && output != .notAligned { output = .openFirst }
      return
    }

    if hold == nil {
      // A normal index tap or an ambiguous closed fist must never start either joystick.
      guard let m, let r, let i = sample.index, i > 0.028 else {
        needRelease()
        return
      }
      let finger: Pinch
      if m < Self.close && r > m + 0.007 {
        finger = .middle
      } else if r < Self.close && m > r + 0.007 {
        finger = .ring
      } else {
        if min(m, r) < Self.close { needRelease() } else { output = .ready }
        return
      }
      if side == .right {
        guard !hand.handingOver else {
          needRelease()
          return
        }
        if finger == .ring && !hand.canAct {
          needRelease(.notAligned)
          return
        }
      }
      // Freeze the horizontal axes at pinch onset; turning to inspect a seam
      // never steers the other hand, even while the model is rotating.
      let basis = side == .left && finger == .middle ? (walkBasis ?? eye) : eye
      var ahead = V(-basis.columns.2.x, 0, -basis.columns.2.z)
      // Near the crown one can be looking almost vertically up. Keep a
      // horizontal reference from the headset's right axis in this case.
      if simd_length(ahead) < 0.10 { ahead = V(basis.columns.0.z, 0, -basis.columns.0.x) }
      let length = simd_length(ahead)
      guard length.isFinite, length > 0.10 else {
        needRelease()
        return
      }
      let f = ahead / length
      hold = Hold(
        finger: finger, since: sample.time, origin: sample.palm,
        right: simd_cross(f, V(0, 1, 0)), forward: f, phase: hand.phase)
      output = .centred
      return
    }
    guard var pinch = hold else { return }
    let gap = pinch.finger == .middle ? m : r
    guard let gap, gap < Self.open else {
      needRelease()
      return
    }
    if let i = sample.index, i < 0.020 {
      needRelease()
      return
    }
    if let competing = pinch.finger == .middle ? r : m, competing + 0.004 < gap {
      needRelease()
      return
    }
    let elapsed = sample.time - pinch.since
    let offset = sample.palm - pinch.origin
    guard simd_length(offset) < 0.38 else {
      needRelease()
      return
    }
    let raw = V(simd_dot(offset, pinch.right), offset.y, simd_dot(offset, pinch.forward))
    if side == .right && (hand.phase != pinch.phase || hand.handingOver) {
      needRelease()
      return
    }

    if pinch.finger == .ring && side == .right {
      guard hand.canAct else {
        needRelease(.notAligned)
        return
      }
      guard simd_length(offset) < 0.045 else {
        needRelease()
        return
      }
      if elapsed >= Self.confirmation {
        needRelease(.handoff)
      } else {
        output = .confirm(Float(elapsed / Self.confirmation))
      }
      return
    }
    guard elapsed >= 0.065 else {
      output = .centred
      return
    }
    // Immediately stop at neutral. Only smooth motion outside the dead zone.
    let delta: V
    if simd_length(raw) < Self.dead {
      pinch.filtered = .zero
      pinch.axis = nil
      pinch.stopped = nil
      delta = .zero
    } else {
      pinch.filtered += (raw - pinch.filtered) * 0.48
      delta = pinch.filtered
    }
    defer { hold = pinch }
    func response(_ distance: Float) -> Float {
      let amount = min(1, max(0, (abs(distance) - Self.dead) / 0.088))
      return (distance < 0 ? -1 : 1) * amount * (0.36 + 0.64 * amount)
    }
    if side == .left {
      if pinch.finger == .ring {
        let rate = response(delta.x)
        output = rate == 0 ? .orbitReady : .orbit(rate)
      } else {
        let v = V(response(delta.x), response(delta.y), response(delta.z))
        let length = simd_length(v)
        output = length > 0 ? .travel(v / max(1, length)) : .centred
      }
      return
    }
    // One axis per right-hand push, with hysteresis to avoid cross-axis jitter.
    var choice = 0
    for k in 1...2 where abs(delta[k]) > abs(delta[choice]) { choice = k }
    if let previous = pinch.axis, abs(delta[previous]) > Self.dead,
      abs(delta[choice]) < abs(delta[previous]) * 1.45
    {
      choice = previous
    }
    let rate = response(delta[choice])
    guard rate != 0 else {
      pinch.axis = nil
      pinch.stopped = nil
      output = .centred
      return
    }
    pinch.axis = choice
    let jog: RingHand.Jog
    switch choice {
    case 0: jog = rate > 0 ? .cw : .ccw
    case 1: jog = rate > 0 ? .retract : .extend
    default: jog = rate > 0 ? .forward : .back
    }
    if pinch.stopped == jog {
      output = .centred
      return
    }
    pinch.stopped = nil
    output = .jog(jog, abs(rate))
  }

  mutating func take(at now: Double) -> Intent {
    expire(at: now)
    let action = output
    if action == .handoff { output = .release }
    return action
  }
}
