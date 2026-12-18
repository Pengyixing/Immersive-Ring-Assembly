import Foundation
import Observation
import simd

/// The immersive film and the tabletop share the same single-piece storyboard.
/// Cache only starts of cycles (including the final parked rig). Seeking thus
/// recreates the exact seated slots without running a second machine simulation.
nonisolated struct RingDemoTimeline {
  typealias R = RingSession
  static let duration = Double(R.total) * R.cycle
  private static let starts: [R] = {
    var cursor = R()
    var result = [cursor]
    for _ in 0..<R.total {
      for _ in R.stops.dropFirst() { cursor.advance(R.cycle) }
      result.append(cursor)
    }
    return result
  }()
  static let order = starts.dropLast().map(\.code)
  private(set) var elapsed = 0.0
  private(set) var ring = R()
  var index: Int { min(ring.seats.count, R.total - 1) }
  var fraction: Double { elapsed / Self.duration }

  mutating func seek(_ time: Double) {
    guard time.isFinite else { return }
    elapsed = min(Self.duration, max(0, time))
    let slot = min(R.total, Int(elapsed / R.cycle))
    if slot == R.total {
      ring = Self.starts[slot]
      return
    }
    let local = elapsed - Double(slot) * R.cycle
    if ring.done || ring.seats.count != slot || ring.time > local { ring = Self.starts[slot] }
    // advance() stops at each teaching checkpoint in the manual storyboard.
    // Carry the rest of the frame across the checkpoint during continuous play.
    for _ in R.stops.dropFirst() {
      if ring.time >= local { break }
      ring.advance(local - ring.time)
    }
  }

  var lesson: (title: String, hint: String) {
    let r = ring
    if r.done { return ("整环拼装完成", "7 片标准块、2 片邻接块和 1 片 K 块已就位。") }
    switch r.time {
    case ..<3:
      if r.isKey { return ("K 块进场", "两侧邻接块已装好，最后送入窄楔形封顶块。") }
      if r.panel != "SegmentA" { return ("邻接块进场", "注意斜边，它在拱顶为 K 块留出楔形缺口。") }
      return ("单片进场", "滚道每次送入一片管片，上方吊具等待接片。")
    case ..<8.7: return ("吊机移送", "吊具下降锁住管片，提起后移到小车上方。")
    case ..<13.5: return ("卸到小车", "管片落在弧形托座上，吊具松开并升起。")
    case ..<17.4: return ("轨道送片", "小车把管片送到取片位，举重钳缩回让位。")
    case ..<R.grip: return ("对孔锁钳", "举重钳沿轴向靠近，钳头对准中心孔后伸出锁销。")
    case ..<26.9: return ("提片退车", "锁销固定管片，举重钳提起管片，空车沿轨道退出。")
    case ..<30.2: return ("带片平移", "举重钳带着管片退到环前，留出回转空间。")
    case ..<36.2:
      if r.isKey { return ("拱顶对位", "K 块转至最高点，对准 B1 与 B2 之间的缺口。") }
      if r.selected == 0 { return ("安装底块", "第一片无需回转，直接向下伸到环底。") }
      if r.time < 34 { return ("带片回转", "青色虚影标出安装位置，管片转向已装块的旁边。") }
      return ("径向展开", "向隧道外缘伸出管片，使弧面对齐安装位置。")
    case ..<R.seat:
      return r.isKey
        ? ("K 块楔入", "沿隧道轴线插入封顶块，两侧斜缝逐渐合拢。")
        : ("轴向入环", "管片沿隧道轴线进入本环，贴合目标位置。")
    case ..<40.9: return ("承托松钳", "撑靴接替举重钳承托管片，锁销随后退出。")
    default:
      return r.isKey
        ? ("K 块封顶", "拱顶缺口已闭合，空钳退出并回到底部。")
        : ("空钳回位", "本片已就位。举重钳复位后，下一片才进场。")
    }
  }
}

@MainActor @Observable final class RingAssemblyDemo {
  enum Viewpoint: String, CaseIterable {
    case guided = "自动选位"
    case free = "自由"
    case supply = "吊运"
    case track = "取片"
    case head = "钳头"
    case joint = "拼缝"
    case gallery = "左台"
    case rightGallery = "右台"
    case crown = "封顶"
    case centre = "正视"

    var description: String {
      switch self {
      case .guided: "按演示工序自动选位"
      case .free: "停留在当前视角，自由移动"
      case .head: "近看当前钳头"
      case .joint: "近看本片安装拼缝"
      case .supply: "看吊运"
      case .track: "看取片"
      case .gallery: "左侧走台看环面"
      case .rightGallery: "右侧走台看环面"
      case .crown: "看封顶"
      case .centre: "正视环面"
      }
    }
  }
  let id = UUID()
  var baseline: simd_float4x4?
  private(set) var timeline = RingDemoTimeline()
  private(set) var paused = false
  private(set) var scrubbing = false
  // These controls live only as long as this demo, independent of the drill.
  var showAlignment = true
  var showWalk = true
  var slowWalk = false
  var bookmark: RingWalk?
  private(set) var viewpoint = Viewpoint.guided
  private var pinned = RingWalk(.track)
  var speed = 2
  static let rates = [1, 2, 3, 5]
  var ring: RingSession { timeline.ring }
  var playing: Bool { !paused && !scrubbing && !ring.done }

  private(set) var platform: RingStation
  init(eye: simd_float4x4?, startOnRight: Bool = false) {
    baseline = eye
    platform = startOnRight ? .rightGallery : .gallery
  }

  // The two stations are at opposite ends of the same service walkway.
  // Look back toward the hoist during delivery, then face the erector.
  var deliveryView: RingWalk {
    var walk = RingWalk(platform)
    walk.position.x = 1.62
    walk.face([9.4, 0, 0])
    return walk
  }

  func tick(_ seconds: Double) {
    guard playing, seconds.isFinite, seconds > 0 else { return }
    timeline.seek(timeline.elapsed + min(seconds, 0.1) * Double(speed))
  }
  func pause() { paused = true }
  func toggle() {
    if ring.done { restart() } else { paused.toggle() }
  }
  func restart() {
    timeline.seek(0)
    paused = false
    scrubbing = false
  }
  func jump(to index: Int) {
    guard (0..<RingSession.total).contains(index) else { return }
    let finished = ring.done
    timeline.seek(Double(index) * RingSession.cycle)
    scrubbing = false
    if finished { paused = false }
  }
  func seek(_ time: Double) { timeline.seek(time) }
  func scrub(_ active: Bool) { scrubbing = active }

  // Each cut uses a fixed, level vantage point. The head is never steered or
  // attached to the moving clamp. The operator may pin a single view instead.
  static let handoverCut = 14.7
  static let turnCut = 27.7
  private var high: Bool { abs(ring.roll) > 70 }
  var summary: Bool { ring.done || (ring.isKey && ring.time >= 47) }
  // A detail button is a single cut. Repeated taps resample the current
  // part. Neither the playback clock nor the next segment steers a pinned view.
  func choose(_ option: Viewpoint, from here: RingWalk) {
    switch option {
    case .guided: break
    case .free: pinned = here
    case .supply: pinned = RingWalk(.supply)
    case .track: pinned = RingWalk(.track)
    case .gallery, .rightGallery:
      platform = option == .gallery ? .gallery : .rightGallery
      pinned = RingWalk(platform)
    case .centre: pinned = summary ? front : RingWalk(.center)
    case .crown: pinned = RingWalk(.crown)
    case .head, .joint:
      let limits = RingWalkLimits(ring)
      let target = option == .head ? limits.yoke : joint
      pinned = inspection(of: target, close: option == .head, limits: limits)
    }
    viewpoint = option
  }

  // Aim at the edge adjacent to an installed piece, accounting for the
  // handed taper of the B pieces. Show both sides of the narrow K wedge.
  var joint: SIMD3<Float> {
    let edge = RingClearance.edges(ring.selected, 0.64)
    let inset: Float = ring.isKey ? 0 : (ring.roll > 0 ? edge.x : edge.y)
    let a = (ring.roll + inset) * Float.pi / 180
    return [0.64, -5.4 * cos(a), -5.4 * sin(a)]
  }

  private func inspection(of target: SIMD3<Float>, close: Bool, limits: RingWalkLimits) -> RingWalk
  {
    // Leave room in front of the slide, inside the galleries. Keep the
    // horizon level even at the crown. Never land on the cart or spreader.
    let dz: Float = close && abs(target.z) < 1 ? 1.14 : 0
    let z = max(-2.52, min(2.52, target.z * 0.67 + dz))
    let y = max(-3.56, min(close ? 3.54 : 4.20, target.y * (close ? 0.86 : 0.79)))
    let distance: Float = close ? 3.38 : 4.30
    for offset: Float in [0, 0.85, -0.78, 1.72] {
      var result = RingWalk(.center)
      result.position = [target.x + distance + offset, y, z]
      guard limits.clearance(result.position) > 0.025 else { continue }
      if result.face(target) { return result }
    }
    return RingWalk(.center)
  }

  var view: RingWalk {
    guard viewpoint == .guided else { return pinned }
    if summary { return front }
    if ring.time < Self.handoverCut { return deliveryView }
    var walk = RingWalk(platform)
    if high && ring.time >= Self.turnCut {
      let angle = ring.roll * Float.pi / 180
      let side = -sin(angle)
      // Once the trolley is clear, watch the active joint from its side.
      // No roll or pitch is applied, even when the segment is overhead.
      walk.position = [8.95, -2.45 * cos(angle), 2.06 * side]
      walk.angle = atan2(walk.position.z - 3.42 * side, walk.position.x)
      return walk
    }
    return walk
  }
  // Use the sightline at the ring for stationary close-ups. Walking a little
  // from a detail must not bring the railing back in front of the observer.
  var foreground: [String] {
    switch viewpoint {
    case .guided:
      guard high, ring.time >= Self.turnCut, !summary else { return [] }
      let side = ring.roll > 0 ? "Gallery" : "Balcony"
      return abs(ring.roll) > 100 ? [side, "Overhead"] : [side]
    case .head, .joint, .free:
      let origin = pinned.position
      let ray = pinned.forward
      guard ray.x < -0.25, origin.x > 0.64 else { return [] }
      let z = origin.z + (0.64 - origin.x) / ray.x * ray.z
      var parts = [String]()
      if abs(z) > 2.7 { parts.append(z < 0 ? "Gallery" : "Balcony") }
      if origin.y > 1.8 { parts.append("Overhead") }
      return parts
    default: return []
    }
  }
  private var front: RingWalk {
    var walk = RingWalk(.center)
    walk.position = [12.45, 0, 0]
    return walk
  }
  var shade: Float {
    guard playing, viewpoint == .guided else { return 0 }
    let t = ring.time
    let toCut = min(
      abs(t - Self.handoverCut), high ? abs(t - Self.turnCut) : Double.infinity,
      ring.isKey ? abs(t - 47) : RingSession.cycle - t,
      ring.seats.isEmpty ? Double.infinity : t)
    let x = max(0, min(1, (0.23 - toCut / Double(speed)) / 0.17))
    return Float(x * x * (3 - 2 * x))
  }
}
