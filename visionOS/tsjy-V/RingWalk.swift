import Foundation
import simd

// The view moves in the authored work site (metres, +Y up). Only the
// site-to-room transform changes. The headset still owns stereo and head pose.
nonisolated struct RingWalk: Equatable {
  typealias V = SIMD3<Float>
  typealias R = RingRegistration
  enum Input: Equatable {
    case translate(SIMD2<Float>)  // right, forward
    case height(Float)
    case yaw(Float)  // positive turns right
    case pitch(Float)  // explicit stick input only, positive looks up
    case orbit(Float)  // positive moves the observer to the right
  }
  var position: V
  var angle: Float
  var pitch: Float = 0
  var forward: V { [-cos(angle), 0, -sin(angle)] }
  var right: V { [sin(angle), 0, -cos(angle)] }
  private static let up = V(0, 1, 0)
  private static let degrees: Float = .pi / 180
  init(_ station: RingStation) {
    position = station.position
    let target: Float = station == .supply ? 8.4 : (station == .track ? 0.8 : 0)
    angle = atan2(position.z, position.x - target)
  }

  func placement(_ baseline: simd_float4x4?) -> ProjectionPlacement {
    let origin = baseline.map { R.xyz($0.columns.3) } ?? [0, 1.55, 0]
    let ahead = baseline.map { -R.xyz($0.columns.2) } ?? [0, 0, -1]
    let heading = hypot(ahead.x, ahead.z) > 0.01 ? atan2(-ahead.x, -ahead.z) : 0
    var p = ProjectionPlacement()
    p.sceneScale = 1
    var rotation = R.rotate((heading + angle) / Self.degrees - 90, Self.up)
    if pitch != 0 {
      // Tilt around the horizontal right axis of the original viewing frame.
      // Physical head pose and the floating panels remain under system control.
      let rightAxis = V(cos(heading), 0, -sin(heading))
      rotation = R.rotate(-pitch / Self.degrees, rightAxis) * rotation
    }
    p.base = R.shift(origin) * rotation * R.shift(p.pivot - position)
    p.fixed = true
    return p
  }

  // Rebase at the tracked eyes, preserving the original horizontal heading.
  // Looking down or toward a control must not steer, roll or pitch the tunnel.
  mutating func rebase(_ baseline: inout simd_float4x4?, eye: simd_float4x4?) {
    guard let eye else { return }
    let original = baseline ?? R.shift([0, 1.55, 0])
    let change = R.xyz(eye.columns.3 - original.columns.3)
    guard simd_length_squared(change) > 0.00000001, simd_length_squared(change).isFinite else {
      return
    }
    let frame = placement(original).transform
    position += R.xyz(frame.inverse * SIMD4(change, 0)) / RingSession.scale
    var adjusted = original
    adjusted.columns.3 = eye.columns.3
    baseline = adjusted
  }

  static func yoke(_ h: RingHand) -> V {
    let a = h.angle * degrees
    let r = RingPull.radius - RingSession.travel + h.reach
    return [h.x, -r * cos(a), -r * sin(a)]
  }
  static func wrapped(_ radians: Float) -> Float { atan2(sin(radians), cos(radians)) }

  @discardableResult mutating func face(_ target: V) -> Bool {
    let offset = position - target
    guard hypot(offset.x, offset.z) > 0.08 else { return false }
    angle = atan2(offset.z, offset.x)
    return true
  }

  func isAvailable(near hand: RingHand) -> Bool {
    RingWalkLimits(hand.ring, hand: hand).clearance(position) >= -0.0001
  }

  // Input is a velocity, never an absolute position or a command to the drive.
  // Clamp the frame time after a stall; there is no inertial movement at release.
  mutating func advance(_ input: Input, seconds: Double, slow: Bool, limits: RingWalkLimits)
    -> String?
  {
    guard seconds.isFinite, seconds > 0 else { return nil }
    let dt = Float(min(0.05, seconds))
    let distance = dt * (slow ? 0.28 : 1.45)
    let turn = dt * (slow ? 10 : 36) * Self.degrees
    let start = position
    var destination = start
    var orbitTarget: V?
    switch input {
    case .translate(let axis):
      let length = simd_length(axis)
      guard length.isFinite, length > 0 else { return nil }
      let v = axis / max(1, length)
      destination += (right * v.x + forward * v.y) * distance
    case .height(let sign):
      guard sign.isFinite else { return nil }
      destination.y += min(1, max(-1, sign)) * distance * 0.72
    case .yaw(let sign):
      guard sign.isFinite else { return nil }
      angle = Self.wrapped(angle + min(1, max(-1, sign)) * turn)
      return nil
    case .pitch(let sign):
      guard sign.isFinite else { return nil }
      let bound = 25 * Self.degrees
      let delta = min(1, max(-1, sign)) * dt * (slow ? 7 : 24) * Self.degrees
      pitch = min(bound, max(-bound, pitch + delta))
      return nil
    case .orbit(let sign):
      guard sign.isFinite, sign != 0 else { return nil }
      let target = limits.yoke
      let difference = position - target
      let radius = hypot(difference.x, difference.z)
      guard radius > 0.48 else { return "靠近回转中心，请先平移" }
      let bearing = atan2(difference.z, difference.x)
      let offset = Self.wrapped(bearing - angle)
      // Approach the heading continuously, without a large snap when starting behind the tool.
      if abs(offset) > turn {
        angle = Self.wrapped(angle + (offset > 0 ? turn : -turn))
        return "正在面向钳头"
      }
      let next = bearing - min(1, max(-1, sign)) * min(distance / radius, turn)
      destination = [target.x + radius * cos(next), position.y, target.z + radius * sin(next)]
      orbitTarget = target
    }
    let prior = min(0, limits.clearance(start))
    var notice: String?
    if limits.clearance(destination) >= prior {
      position = destination
    } else {
      // Stop at the surface, also allowing a retreat if a moving part has
      // approached a stationary observer. Never push or pause the actual rig.
      var a: Float = 0
      var b: Float = 1
      for _ in 0..<9 {
        let mid = (a + b) * 0.5
        if limits.clearance(start + (destination - start) * mid) >= prior {
          a = mid
        } else {
          b = mid
        }
      }
      position = start + (destination - start) * a
      notice = "观察边界，请换向或升降"
    }
    if let focus = orbitTarget {
      angle = atan2(position.z - focus.z, position.x - focus.x)
    }
    return notice
  }
}

// Clearances for virtual observation, separate from RingClearance and from
// the physical room. The generous open centre remains traversable.
nonisolated struct RingWalkLimits {
  typealias V = SIMD3<Float>
  let yoke: V
  private let lift: Float
  private let cartX: Float
  private let segmentIndex: Int
  let inverseSlide: simd_float4x4
  let inverseSegment: simd_float4x4?
  let bridgeX: Float
  let spreaderY: Float

  // Use the very same local transforms as RingDirector. During playback
  // the idle practice hand can be metres away from the animated equipment.
  init(_ ring: RingSession, hand: RingHand? = nil) {
    let frames = ring.transforms(hand)
    let head = frames["Clamp"]!
    let scale = RingSession.scale
    let centre = V(RingSession.home, -RingPull.radius, 0)
    yoke = RingRegistration.point(head, centre * scale) / scale
    inverseSlide = frames["Rotary"]!.transpose
    lift = (inverseSlide * head.columns.3).y / scale
    cartX = RingSession.dock + frames["Trolley"]!.columns.3.x / scale
    segmentIndex = ring.selected
    inverseSegment =
      !ring.released && !ring.done && ring.time > 0 ? frames["Segment"]?.inverse : nil
    bridgeX = RingSession.bay + frames["Bridge"]!.columns.3.x / scale
    spreaderY = frames["Spreader"]!.columns.3.y / scale
  }
  func clearance(_ p: V) -> Float {
    // Proxy shapes use the same Blender dimensions as the interactive model.
    let x = p.x
    let y = p.y
    let z = abs(p.z)
    var gap = min(x + 4.05, 20.9 - x, 4.52 - hypot(y, z))
    func box(_ a: Float, _ b: Float, _ c: Float) {
      gap = min(gap, max(a, b, c) - 0.19)
    }
    let bay = x > 12.45 ? x - 11.4 : x
    box(abs(bay - 6.54) - 5.35, abs(y + 1.70) - 0.13, 3.34 - z)
    box(abs(bay - 6.54) - 5.32, abs(y + 1.04) - 0.69, abs(z - 3.41) - 0.055)
    box(abs(bay - 1.75) - 0.39, abs(y + 2.5) - 1.58, abs(z - 3.22) - 0.24)
    box(abs(bay - 6.4) - 3.15, abs(y + 0.65) - 1.0, 3.91 - z)
    box(abs(x - 13.56) - 1.46, y + 2.74, z - 2.36)
    box(abs(x - 8.59) - 3.67, 3.98 - y, abs(z - 1.13) - 0.21)
    box(abs(x - bridgeX) - 1.05, 3.39 - y, z - 1.41)
    box(abs(x - bridgeX) - 0.74, abs(y - spreaderY + 4.79) - 0.71, z - 1.74)
    box(abs(x - cartX) - 1.04, y + 4.01, z - 1.9)
    if let inverseSegment {
      let q = RingRegistration.point(inverseSegment, p * RingSession.scale) / RingSession.scale
      let offset = abs(atan2(q.z, -q.y)) - RingSession.span(segmentIndex) * Float.pi / 360
      box(abs(q.x) - 0.95, abs(hypot(q.y, q.z) - 5.72) - 0.33, offset * 5.4)
    }
    let local = RingRegistration.xyz(inverseSlide * SIMD4(p, 1))
    let side = abs(local.z)
    let dx = abs(x - yoke.x)
    box(dx - 0.70, abs(local.y - lift + 4.15) - 1.27, side - 2.18)
    box(
      dx - 0.41, abs(local.y - (0.28 + lift * 0.5)) - (3.33 - lift * 0.5), abs(side - 1.77) - 0.31)
    box(dx - 0.43, abs(local.y - 1.06) - 0.36, side - 2.11)
    box(x - yoke.x, abs(local.y - 1.04) - 0.37, abs(side - 1.25) - 0.41)
    box(x - yoke.x, abs(local.y - 0.84) - 0.23, abs(side - 0.53) - 0.20)
    return gap
  }
}
