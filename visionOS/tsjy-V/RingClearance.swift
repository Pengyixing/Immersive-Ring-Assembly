import Foundation
import simd

/// Approximation of the Blender cutaway. Coordinates are (axial, down, right),
/// before reducing to the 1:40 scene. Does not read any physical sensors.
nonisolated enum RingClearance {
  typealias R = RingSession
  typealias V = SIMD3<Float>
  static let near: Float = 0.16
  static let pickupObject = "待抓管片"
  static let rad: Float = .pi / 180
  static let half: Float = 0.934

  // The leading edge of K is narrower; the sloped faces of B1 and B2 mate with it.
  static func edges(_ i: Int, _ x: Float) -> SIMD2<Float> {
    let a = R.span(i) / 2 - 0.125
    let slope = max(-1, min(1, x / half)) * 1.04
    switch i {
    case R.key: return [-a + slope, a - slope]
    case 4: return [-a, a + slope]
    case 6: return [-a - slope, a]
    default: return [-a, a]
    }
  }

  private static func arc(_ width: Float, _ lo: Float, _ hi: Float, _ range: SIMD2<Float>, _ n: Int)
    -> [V]
  {
    var out = [V]()
    for k in 0...n {
      let a = (range.x + (range.y - range.x) * Float(k) / Float(n)) * rad
      for x in [-width, 0, width] {
        for r in [lo, hi] { out.append([x, r * cos(a), r * sin(a)]) }
      }
    }
    return out
  }
  private static let head: [V] = {
    var p = arc(0.615, 3.27, 3.752, [-34, 34], 14)
    p += arc(0.625, 4.93, 5.344, [-21.4, 21.4], 20)
    for sign: Float in [-1, 1] {
      p += arc(0.475, 5.342, 5.4, [4.15 * sign - 1.72, 4.15 * sign + 1.72], 3)
      for k in 0...6 {
        let t = Float(k) / 6
        for x: Float in [-0.43, 0.43] {
          p.append([x, 4.75 - 1.48 * t, sign * (0.74 + 1.27 * t)])
        }
      }
    }
    return p
  }()
  // Interior profiles and front/back corners of the yoke. They complement
  // the arcs at stepped rail ends and the thin sides of the support rack.
  private static let detail: [V] = {
    var p = arc(0.645, 5.00, 5.265, [-21.4, 21.4], 32)
    p += arc(0.585, 5.06, 5.18, [-21.4, 21.4], 40)
    for sign: Float in [-1, 1] {
      for x: Float in [-0.46, 0, 0.46] {
        for k in 0...9 {
          let t = Float(k) / 9
          p.append([x, 4.75 - 1.37 * t, sign * (1.19 + 0.92 * t)])
          p.append([x, 4.205 - 0.945 * t, sign * (0.88 + 0.79 * t)])
        }
      }
      for x: Float in [-0.645, 0.645] {
        for y: Float in [4.055, 4.49, 4.93] {
          p.append([x, y, sign * 0.54])
        }
      }
      for y: Float in [2.86, 3.14, 3.36] {
        p.append([0.36, y, sign * 1.98])
        p.append([-0.36, y, sign * 1.98])
      }
    }
    return p
  }()
  private static let panels: [[V]] = (0..<R.total).map { i in
    var points = [V]()
    for j in 0...6 {
      let x = (Float(j) / 3 - 1) * half
      let edge = edges(i, x)
      let count = i == R.key ? 12 : 24
      for k in 0...count {
        let a = (edge.x + (edge.y - edge.x) * Float(k) / Float(count)) * rad
        for r: Float in [5.40, 5.72, 6.04] {
          points.append([x, r * cos(a), r * sin(a)])
        }
      }
    }
    return points
  }

  struct Hit {
    var solid = false
    var gap = near
    var name = ""
    var point = V.zero
    var panel = false
    var intended = false
    mutating func check(_ d: Float, _ name: String, _ p: V, _ panel: Bool, mating: Bool = false) {
      guard d < gap, solid || !mating || d < -0.003 else { return }
      self = Hit(solid: solid, gap: d, name: name, point: p, panel: panel, intended: mating)
    }
  }

  // Signed separation from a box or a cylindrical sector in its local coordinates.
  private static func distance(_ a: Float, _ b: Float, _ c: Float) -> Float {
    let x = max(a, 0)
    let y = max(b, 0)
    let z = max(c, 0)
    return min(0, max(a, b, c)) + sqrt(x * x + y * y + z * z)
  }
  private static func sector(_ i: Int, _ x: Float, _ radius: Float, _ angle: Float) -> Float {
    let e = edges(i, x)
    return distance(
      abs(x) - half, abs(radius - 5.72) - 0.32, max(e.x - angle, angle - e.y) * 5.4 * rad)
  }

  static func scan(_ h: RingHand, _ pose: V, solid: Bool = false, cartOnly: Bool = false) -> Hit {
    let a = pose.z * rad
    let c = cos(a)
    let s = sin(a)
    let lift = R.travel - pose.y
    var hit = Hit(solid: solid, gap: solid ? 0.30 : near)
    let i = h.ring.selected
    let onCart = h.atCart || (h.phase == .supplying && h.ring.time >= R.handover)
    let cart = h.cartX
    let bore = abs(pose.x - cart) <= 0.026 && abs(pose.z) <= 0.5
    let facing = abs(RingHand.wrap(pose.z - h.ring.roll)) <= 0.42
    let installing = h.attached && facing && lift < 0.028 && pose.x <= 0.021
    let leaving =
      !h.attached
      && h.ring.seats.contains { index in
        abs(RingHand.wrap(pose.z - R.centres[index])) < 0.5 && abs(pose.x) < 0.035
      }
    func visit(_ samples: [V], _ load: Bool) {
      for v in samples {
        let p = V(pose.x + v.x, (v.y - lift) * c - v.z * s, (v.y - lift) * s + v.z * c)
        let x = p.x
        let down = p.y
        let side = abs(p.z)
        let radius = sqrt(down * down + side * side)
        if !cartOnly && solid && x > 0.75 && down < -2.5 {
          for angle: Float in [133, 144] {
            let dy = down - 4.856 * cos(angle * rad)
            let dz = side - 4.856 * sin(angle * rad)
            hit.check(distance(1.12 - x, sqrt(dy * dy + dz * dz) - 0.461, -1), "顶部管道", p, load)
          }
        }
        if !cartOnly && x > 0.65 {
          hit.check(distance(0.958 - x, 5.40 - radius, -1), "既有衬砌", p, load, mating: installing)
          if down > 4.48 {
            hit.check(
              distance(1.243 - x, abs(side - 0.888) - 0.09, abs(down - 5.08) - 0.105), "运片轨道", p,
              load)
            hit.check(
              distance(abs(x - 1.35) - 0.112, abs(side - 0.888) - 0.142, abs(down - 4.91) - 0.235),
              "轨道端挡", p, load)
            hit.check(distance(1.24 - x, side - 1.2, abs(down - 5.23) - 0.054), "轨道横梁", p, load)
          }
          if side > 2.75 {
            hit.check(
              distance(1.21 - x, abs(side - 4.15) - 0.78, abs(down - 1.68) - 0.098), "侧平台", p, load)
            hit.check(
              distance(1.28 - x, abs(side - 3.41) - 0.054, abs(down - 1.04) - 0.67), "平台护栏", p, load
            )
            let ladder = 3.39 - 0.137 * max(0, down - 1.55)
            hit.check(
              distance(abs(x - 1.75) - 0.37, abs(side - ladder) - 0.065, abs(down - 3.03) - 1.46),
              "平台扶梯", p, load)
            if radius > 4.67 {
              let angle = atan2(side, down) / rad
              for line: Float in [80, 84, 87, 99, 104, 109, 115, 120] {
                let d = (angle - line) * rad * 5.1
                hit.check(
                  distance(1.061 - x, sqrt(d * d + (radius - 5.09) * (radius - 5.09)) - 0.14, -1),
                  "侧壁管线", p, load)
              }
            }
          }
        }
        if abs(x - cart) < 1.34 && down > 2.72 {
          let px = x - cart
          if onCart {
            let local = down + R.cradle
            let d = sector(i, px, sqrt(local * local + side * side), atan2(p.z, local) / rad)
            hit.check(d, pickupObject, p, load, mating: bore)
          }
          let taking = load && abs(pose.x - cart) < 0.04 && abs(pose.z) < 0.45
          hit.check(
            distance(abs(px) - 0.96, side - 1.407, abs(down - 4.37) - 0.144), "小车车架", p, load,
            mating: taking)
          if side < 2.3 {
            let local = down + R.cradle
            let phi = atan2(side, local) / rad
            let saddle = min(abs(phi - 4.3) - 1.42, abs(phi - 15.1) - 4.5) * rad * 6.04
            hit.check(
              distance(
                abs(abs(px) - 0.534) - 0.157, abs(sqrt(local * local + side * side) - 6.14) - 0.10,
                saddle), "小车托座", p, load, mating: taking)
            hit.check(
              distance(
                abs(abs(px) - 0.534) - 0.125, abs(side - 1.442) - 0.678, abs(down - 4.16) - 0.063),
              "小车支架", p, load, mating: taking)
          }
        }
        if !cartOnly && x < 1.24 && radius > 5.08 && !h.ring.seats.isEmpty {
          let angle = atan2(p.z, down) / rad
          for j in h.ring.seats {
            let offset = RingHand.wrap(angle - R.centres[j])
            if abs(offset) > 23 { continue }
            if abs(x) < 1.24 {
              let d = sector(j, x, radius, offset)
              if d < hit.gap {
                hit.check(d, "已装 " + R.codes[j], p, load, mating: installing || leaving)
              }
            }
            if x < -0.77 {
              let da =
                j == R.key ? abs(abs(offset) - 3.48) : min(abs(offset), abs(abs(offset) - 11.4))
              let lateral = da * rad * 5.686
              let shoe = distance(
                abs(x + 1.112) - 0.178, abs(radius - 5.686) - 0.222, lateral - 0.267)
              let rod = distance(
                x + 1.206, sqrt(pow(radius - 5.686, 2) + lateral * lateral) - 0.175, -1)
              if min(shoe, rod) < hit.gap {
                hit.check(min(shoe, rod), "撑靴 " + R.codes[j], p, load, mating: installing)
              }
            }
          }
        }
      }
    }
    visit(head, false)
    if solid {
      visit(detail, false)
      // The slide cylinders share rotation and translation but not the lift.
      if pose.x > 0.42 {
        for sign: Float in [-1, 1] {
          for d: Float in [-3.61, -3.35, -3, -2.7] {
            let side = sign * 1.77
            let y = d * c - side * s
            let z = abs(d * s + side * c)
            let tip = V(pose.x, y, d * s + side * c)
            if !cartOnly {
              hit.check(
                distance(1.21 - pose.x, abs(z - 4.15) - 0.78, abs(y - 1.68) - 0.098) - 0.25, "侧平台",
                tip, false)
              hit.check(
                distance(1.28 - pose.x, abs(z - 3.41) - 0.054, abs(y - 1.04) - 0.67) - 0.25, "平台护栏",
                tip, false)
            }
            if y > 2.2 && z < 2.52 && onCart {
              let local = y + R.cradle
              let d = sector(
                i, pose.x - cart, sqrt(local * local + z * z), atan2(tip.z, local) / rad)
              hit.check(d - 0.25, pickupObject, tip, false)
            }
          }
        }
      }
    }
    if h.attached { visit(panels[i], true) }
    return hit
  }
  // Sample a copy, including the trolley and any optional detent. Never change the
  // real hand or keep a prediction once the operator releases the direction.
  static func evaluate(_ h: RingHand, buttons: Set<RingHand.Jog> = [], fine: Bool = false)
    -> RingAlert?
  {
    let moving = !h.paused && (!buttons.isEmpty || h.animating)

    let hit = scan(h, h.actual)
    if hit.gap >= near {
      guard moving else { return nil }
      var forecast = h
      var keys = buttons
      for k in 1...9 {
        forecast.integrate(0.04, buttons: &keys, fine: fine)
        let future = scan(forecast, forecast.actual)
        if future.gap < -0.002 {
          return RingAlert(
            object: future.name, fromPanel: future.panel, point: future.point,
            gap: future.gap, escape: "", lead: Double(k) * 0.04)
        }
        if keys.isEmpty && !forecast.animating { break }
      }
      return nil
    }
    var escape = ""
    // Only offer a correction that improves the minimum separation across ALL proxies.
    if !moving {
      var best = hit.gap + 0.003
      for j in RingHand.Jog.allCases where h.enabled(j) {
        if hit.name == pickupObject && h.reach > RingHand.pickupReach && j == .extend { continue }
        var candidate = h
        candidate.assist = false
        candidate.jog(j, seconds: h.axis(j) == 2 ? 0.033 : 0.052, fine: false)
        let immediate = scan(h, candidate.actual).gap
        guard immediate > hit.gap + 0.003 else { continue }
        candidate.jog(j, seconds: h.axis(j) == 2 ? 0.055 : 0.078, fine: false)
        let further = scan(h, candidate.actual).gap
        guard further >= immediate - 0.003 else { continue }
        let score = (further + immediate) / 2
        if score > best {
          escape = ["后退", "前进", "缩回", "伸出", "逆时针", "顺时针"][j.rawValue]
          best = score
        }
      }
    }
    return RingAlert(
      object: hit.name, fromPanel: hit.panel, point: hit.point, gap: hit.gap, escape: escape)
  }
}

// The hydraulic drives prescribe the motion. Resolve contact in joint space,
// before the same transforms are rendered by RealityKit and SceneKit.
// The raw RingHand operations remain pure kinematics for candidate sweeps and
// for the independent trajectory predictor.
extension RingHand {
  private typealias Contact = RingClearance.Hit
  private static let leaveBand: Float = 0.22
  private static let releaseRed: Float = 0.045
  private static let slop: Float = 0.00002

  private var surface: Contact { RingClearance.scan(self, actual, solid: true) }

  private mutating func sense(_ hit: Contact, stopped: Bool = false) {
    let previous = proximity
    guard !hit.name.isEmpty, hit.gap <= (previous == nil ? RingClearance.near : Self.leaveBand)
    else {
      proximity = nil
      return
    }
    let locked =
      stopped || (hit.gap <= 0.002 && !hit.intended)
      || (previous?.blocked == true && hit.gap <= Self.releaseRed)
    proximity = RingAlert(
      object: hit.name, fromPanel: hit.panel, point: hit.point,
      gap: max(0, hit.gap), escape: "", blocked: locked, mating: hit.intended && !locked)
  }
  mutating func refreshContacts() { sense(surface) }

  // Reject inward travel only. Tangential motion and backing away remain
  // available even if a loaded legacy session starts with a small overlap.
  private mutating func resolve(_ candidate: Self, interpolate: (Float) -> Self) -> Bool {
    let end = candidate.surface
    if end.gap >= -Self.slop {
      self = candidate
      sense(end)
      return true
    }
    let lower = min(-Self.slop, surface.gap)
    if end.gap >= lower {
      self = candidate
      sense(end, stopped: true)
      return true
    }
    var a: Float = 0
    var b: Float = 1
    var accepted = self
    for _ in 0..<11 {
      let m = (a + b) * 0.5
      let trial = interpolate(m)
      if trial.surface.gap >= lower {
        a = m
        accepted = trial
      } else {
        b = m
      }
    }
    self = accepted
    sense(surface, stopped: true)
    return false
  }

  // Spend a time budget on the requested axis. Each test advances by at
  // most 20 mm at the outside of the load, even for a large drag or slow frame.
  private mutating func travel(_ jog: Jog, seconds: Double, fine: Bool, limit: Float = .infinity)
    -> Bool
  {
    guard seconds.isFinite, seconds > 0, enabled(jog), limit > 0 else { return false }
    let rotation = axis(jog) == 2
    let sign: Float = jog == .forward || jog == .extend || jog == .ccw ? 1 : -1
    var time = Float(min(1, seconds))
    var left = limit
    while time > 0.000001 && left > 0.000001 {
      let slow = fine || automaticFine
      let rate: Float = rotation ? (slow ? 7 : 68) : (slow ? 0.18 : 2.08)
      let step = min(rotation ? 0.18 : 0.02, time * rate, left)
      let prior = self
      var next = prior
      let more = next.moveBy(jog, signedStep: sign * step)
      let advanced = resolve(next) { f in
        var probe = prior
        probe.moveBy(jog, signedStep: sign * step * f)
        return probe
      }
      if !advanced || !more { return false }
      left -= step
      time -= step / rate
    }
    return enabled(jog)
  }

  private mutating func advanceLogistics(_ dt: Double) {
    guard animating else { return }
    // The trolley can approach a stationary tool. Test its own trajectory
    // and hold the feed clock at contact until the operator clears the path.
    // Do not inch forward between two ribs while the operator is escaping.
    // Check only the trolley and its payload, independent of any lining contact.
    if cartWaiting {
      guard RingClearance.scan(self, actual, solid: true, cartOnly: true).gap > 0.06 else { return }
      cartWaiting = false
    }
    var time = dt
    while time > 0.0000001 && animating {
      let moving = phase == .supplying && ring.time >= 13.45 || phase == .carrying
      let sub = min(time, moving ? 0.0022 : 0.01)
      let old = self
      var next = self
      next.tick(sub)
      if next.cartX != cartX {
        if !resolve(
          next,
          interpolate: { fraction in
            var probe = old
            probe.tick(sub * Double(fraction))
            return probe
          })
        {
          cartWaiting = true
          return
        }
      } else {
        self = next
        if phase != old.phase { refreshContacts() }
      }
      cartWaiting = false
      time -= sub
    }
  }

  mutating func operateOffline() {
    guard canAct else { return }
    act()
    refreshContacts()
  }
  mutating func control(
    _ dt: Double, buttons: inout Set<Jog>, fine: Bool, isolated: Bool = false, gain: Float = 1
  ) {
    guard !paused, dt.isFinite, dt > 0 else { return }
    if isolated {
      proximity = nil
      integrate(dt, buttons: &buttons, fine: fine)
      return
    }
    advanceLogistics(min(dt, 1))
    // Joystick deflection affects the clamp, never the trolley or lock timing.
    let seconds = gain.isFinite ? dt * Double(min(1, max(0, gain))) : 0
    for j in Jog.allCases where buttons.contains(j) {
      if !travel(j, seconds: seconds, fine: fine) { buttons.remove(j) }
    }
  }
  mutating func dragControlled(
    towards goal: SIMD3<Float>, seconds: Double, fine: Bool, isolated: Bool = false
  ) {
    guard !paused, !handingOver, seconds.isFinite, seconds > 0 else { return }
    var d = goal - actual
    d.z = Self.wrap(d.z)
    guard d.x.isFinite, d.y.isFinite, d.z.isFinite else { return }
    for i in 0..<3 where abs(d[i]) > 0.00001 {
      let j: Jog
      switch i {
      case 0: j = d[i] > 0 ? .forward : .back
      case 1: j = d[i] > 0 ? .extend : .retract
      default: j = d[i] > 0 ? .ccw : .cw
      }
      if isolated {
        let rate: Float = i == 2 ? (fine ? 7 : 68) : (fine ? 0.18 : 2.08)
        let limit = Float(min(seconds, 0.06)) * rate
        moveBy(j, signedStep: max(-limit, min(limit, d[i])))
      } else {
        _ = travel(j, seconds: min(seconds, 0.06), fine: fine, limit: abs(d[i]))
      }
    }
  }
}
