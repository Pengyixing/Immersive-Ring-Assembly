import CryptoKit
import Foundation
import simd

nonisolated struct RingProfile: Decodable {
  let count: Int
  let yaw: Float
  let raw: Int
  let groups: [String]
  let sha: String
  static let current: Self? = {
    guard let u = Bundle.main.url(forResource: "RingProfile", withExtension: "json"),
      let d = try? Data(contentsOf: u), let p = try? JSONDecoder().decode(Self.self, from: d),
      p.count == RingSession.total,
      Set(["Bridge", "Intake", "SegmentA", "SegmentBP", "SegmentBN", "SegmentK"]).isSubset(
        of: p.groups), p.yaw.isFinite, abs(p.yaw) < 45,
      let asset = Bundle.main.url(forResource: "RingSite", withExtension: "usdz"),
      let mesh = try? Data(contentsOf: asset, options: .mappedIfSafe),
      SHA256.hash(data: mesh).map({ String(format: "%02x", $0) }).joined() == p.sha
    else { return nil }
    return p
  }()
}

/// Isolated storyboard. Slots are indexed from six o'clock, in the model's X rotation convention.
nonisolated struct RingSession: Equatable {
  static let total = 10
  static let key = 5
  static let standard: Float = 272.0 / 7
  static let centres: [Float] = [
    0, standard, 2 * standard, 3 * standard, 154, 180, -154, -3 * standard, -2 * standard,
    -standard,
  ]
  static let panels = ["SegmentA", "SegmentBP", "SegmentBN", "SegmentK"]
  static let codes = ["A1", "A3", "A5", "A7", "B2", "K", "B1", "A6", "A4", "A2"]
  static func mesh(_ i: Int) -> String {
    switch i {
    case 4: return "SegmentBP"
    case key: return "SegmentK"
    case 6: return "SegmentBN"
    default: return "SegmentA"
    }
  }
  static func span(_ i: Int) -> Float { i == key ? 16 : (i == 4 || i == 6 ? 36 : standard) }
  var count: Int { Self.total }
  var panel: String { Self.mesh(selected) }
  var isKey: Bool { selected == Self.key }
  var code: String { Self.codes[selected] }
  var kind: String { isKey ? "封顶块" : (panel == "SegmentA" ? "标准块" : "邻接块") }
  private(set) var seats: [Int] = []
  private(set) var selected = 0
  private(set) var time = 0.0
  static let stops = [0.0, 3, 8.7, 13.5, 17.4, 24, 30.2, 34, 36.2, 38.4, 49]
  static let names = [
    "单片待运", "单片到站", "小车上方", "卸片完成", "取片核对", "带片提离", "选择安装位", "回转到位", "轴向对位", "贴合核对", "回位",
  ]
  static let actions = [
    "运入一片", "起吊移送", "卸到小车", "小车送片", "确认取片", "退车移片", "确认朝向", "径向展开", "轴向入环", "交接回位",
  ]
  static let movements = [
    "单片进场", "吊机移送", "卸片脱钩", "小车送片", "对孔提片", "退车移片", "带片转向", "径向展开", "轴向入环", "交接回位",
  ]
  static var keyStart: Self {
    var s = Self()
    while s.seats.count < total - 1 { s.advance(cycle) }
    return s
  }
  var done: Bool { seats.count == count }
  var phase: Int { Self.stops.lastIndex(where: { $0 <= time }) ?? 0 }
  var parked: Bool { Self.stops.contains(time) }
  var next: Double { Self.stops.first(where: { $0 > time }) ?? Self.cycle }
  var released: Bool { time >= Self.release }
  var filled: [Int] { seats + (released && !done ? [selected] : []) }
  var legal: [Int] {
    if done { return [] }
    if seats.isEmpty { return [0] }
    if seats.count == 9 { return seats.contains(4) && seats.contains(6) ? [Self.key] : [] }
    let group = seats.count < 7 ? [1, 2, 3, 7, 8, 9] : [4, 6]
    return group.filter {
      !seats.contains($0) && (seats.contains(($0 + 1) % count) || seats.contains($0 - 1))
    }
  }
  // The two handed B pieces cannot swap physically once the vehicle starts.
  var canSelect: Bool { time == 0 || (panel == "SegmentA" && time <= 30.2) }
  func degrees(_ i: Int) -> Float { Self.centres[i] }
  var easiest: Int {
    legal.sorted {
      abs(degrees($0)) == abs(degrees($1)) ? $0 > $1 : abs(degrees($0)) < abs(degrees($1))
    }.first ?? 0
  }
  mutating func choose(_ n: Int) {
    guard canSelect, legal.contains(n) else { return }
    selected = n
  }
  mutating func advance(_ dt: Double) {
    guard !done, dt.isFinite, dt > 0, legal.contains(selected) else { return }
    time = min(next, time + dt)
    if time >= Self.cycle {
      seats.append(selected)
      if !done {
        time = 0
        selected = easiest
      }
    }
  }
  mutating func undo() {
    if done || time == 0 {
      if let i = seats.popLast() { selected = i }
      time = 0
    } else {
      time = Self.stops.last(where: { $0 < time }) ?? 0
    }
  }
  // Blender metres are reduced 1:40, with Z-up converted into the native Y-up convention.
  static let scale: Float = 0.025
  // Local reference at the centre hole on the inner face. Shared by the
  // animation readout, the manual guide, and the AR line endpoints.
  static let boreRadius: Float = 5.4
  static let bore = SIMD4<Float>(0, -boreRadius * scale, 0, 1)
  static let bay: Float = 10.70, dock: Float = 7.40, feed: Float = 2.35, home: Float = -2.05
  static let travel: Float = 2.78, cradle: Float = 1.92, high: Float = 3.65
  static let inlet: Float = 13.62
  static let handover = 11.5, grip = 22.4, seat = 38.4, release = 40.3, cycle = 49.0
  static func move(_ x: Float, _ h: Float = 0) -> simd_float4x4 {
    var m = matrix_identity_float4x4
    m.columns.3 = [x * scale, h * scale, 0, 1]
    return m
  }
  static func at(_ degrees: Float) -> simd_float4x4 {
    simd_float4x4(simd_quatf(angle: degrees * .pi / 180, axis: [1, 0, 0]))
  }
  var roll: Float { degrees(selected) }
  var ghost: Bool { !done && (time >= 17.4 && time < 21.8 || time >= 24 && time < Self.seat) }
  var target: simd_float4x4 { time < Self.grip ? Self.move(Self.feed, Self.cradle) : Self.at(roll) }
  var owner: String {
    if done { return "已合环" }
    switch time {
    case ..<4.65: return "进料滚道"
    case ..<Self.handover: return "上方吊机"
    case ..<Self.grip: return "运片小车"
    case ..<Self.release: return "举重钳"
    default: return "已就位"
    }
  }
  var remaining: Int { count - filled.count }
  func transforms(_ hand: RingHand? = nil) -> [String: simd_float4x4] {
    let time = self.time - 3
    func ramp(_ start: Double, _ end: Double) -> Float {
      let f = Float(min(1, max(0, (self.time - start) / (end - start))))
      return f * f * (3 - 2 * f)
    }
    func ease(_ a: Double, _ b: Double) -> Float {
      let t = Float(min(1, max(0, (time - a) / (b - a))))
      return t * t * (3 - 2 * t)
    }
    func along(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
    func stretch(_ x: Float, _ h: Float, _ k: Float, _ vertical: Bool) -> simd_float4x4 {
      let s = simd_float4x4(diagonal: SIMD4<Float>(vertical ? 1 : k, vertical ? k : 1, 1, 1))
      return Self.move(x, h) * s * Self.move(-x, -h)
    }
    let feedX = along(Self.inlet, Self.bay, ramp(0, 3))
    let x = along(Self.bay, Self.dock, ease(3.25, 5.7) - ease(10.5, 13))
    let descent = ease(0, 1.2) - ease(1.65, 3.25) + ease(5.7, 8.5) - ease(8.95, 10.5)
    let z = along(Self.high, Self.cradle, descent)
    let cart = hand?.cartX ?? along(Self.dock, Self.feed, ease(10.5, 14.4) - ease(21, 23.9))
    var dx =
      (Self.feed - Self.home) * (ease(14.4, 17.5) - ease(23.9, 27.2))
      - Self.home * (ease(33.2, 35.4) - ease(40.1, 41.9))
    var lift =
      Self.travel
      * (ease(10.5, 14.4) - ease(selected == 0 ? 27.2 : 31, 33.2) + ease(37.9, 40.1)
        - ease(selected == 0 ? 41.9 : 44.3, 46))
      - (Self.travel - Self.cradle) * (ease(17.5, 18.8) - ease(19.4, 21))
    var pin = ease(18.8, 19.4) - ease(37.3, 37.9)
    var rotation = Self.at(roll * (ease(27.2, 31) - ease(41.9, 44.3)))
    if let hand {
      dx = hand.x - Self.home
      lift = Self.travel - hand.reach
      rotation = Self.at(hand.angle)
      pin = hand.pin
    }
    let slide = rotation * Self.move(dx)
    let head = slide * Self.move(0, lift)
    let top = Self.move(x - Self.bay)
    let lock = ease(1.2, 1.65) - ease(8.5, 8.95)
    let trolley = Self.move(cart - Self.dock)
    let spin = simd_float4x4(simd_quatf(angle: (cart - Self.dock) / 0.22, axis: [0, 0, -1]))
    var m = [
      "Bridge": top, "Ropes": top * stretch(0, 3.8, (7.96 - z) / 7.96, true),
      "Locks": Self.move(x - Self.bay, z - 0.133 * lock), "Spreader": Self.move(x - Self.bay, z),
      "Trolley": trolley,
      "Rotary": rotation, "Extension": rotation * Self.move(dx * 0.5),
      "TravelPiston": rotation * stretch(-3.08, 0, 1 + dx / 1.03, false),
      "Slide": slide, "Plunger": slide * stretch(0, 0.207, 1 - lift / 3.097, true),
      "Clamp": head, "Pin": head * Self.move(0, -0.146 * pin),
    ]
    for (id, offset) in [("WheelA", Float(-0.618)), ("WheelB", Float(0.618))] {
      let cx = Self.dock + offset
      m[id] = trolley * Self.move(cx, -4.76) * spin * Self.move(-cx, 4.76)
    }
    for i in 0..<count {
      let ram: Float =
        seats.contains(i) ? 1 : (selected == i ? hand?.shoe ?? ramp(Self.seat, Self.release) : 0)
      m["Thrust" + String(i)] = stretch(-3.94, 0, 1 + 2.3425 * ram / 0.39, false)
      m["Shoe" + String(i)] = Self.move(2.3425 * ram)
    }
    if hand?.attached == true {
      m["Segment"] = head * Self.move(Self.home)
    } else if self.time < 4.65 {
      m["Segment"] = Self.move(feedX, Self.cradle)
    } else if self.time < Self.handover {
      m["Segment"] = Self.move(x, z)
    } else if self.time < Self.grip {
      m["Segment"] = Self.move(cart, Self.cradle)
    } else if self.time < Self.release {
      m["Segment"] = head * Self.move(Self.home)
    } else {
      m["Segment"] = Self.at(roll)
    }
    return m
  }
  func displacement() -> Float {
    let m = transforms()
    let p = Self.bore
    let src = time < Self.grip ? m["Clamp"]! * (Self.move(Self.home) * p) : m["Segment"]! * p
    return simd_distance(src, target * p) / Self.scale
  }
}

nonisolated struct RingFit: Equatable {
  var yaw: Double = 0, scale: Double = 1, x: Double = 0, y: Double = 0, z: Double = 0
  static let reference = Self(yaw: Double(RingProfile.current?.yaw ?? 0))
}
nonisolated struct RingPoint: Sendable {
  let p: SIMD3<Float>, rgb: SIMD3<UInt8>
  var context: Bool
}
nonisolated enum RingSurvey {
  static let bundled: Data? = Bundle.main.url(forResource: "RingCloud", withExtension: "bin")
    .flatMap { try? Data(contentsOf: $0) }
  // The same shuffled, nine-byte scene preview used by SceneTransfer on both clients.
  // Relative alignment: x along tunnel, z up, sensor 0.56 above invert in model units.
  static func points(_ data: Data, fit: RingFit, limit: Int = 60000, context: Bool = false)
    -> [RingPoint]
  {
    guard data.count % 9 == 0, data.count >= 9 else { return [] }
    let a = Float(fit.yaw) * .pi / 180
    let cs = cos(a)
    let sn = sin(a)
    var result = [RingPoint]()
    let n = min(data.count / 9, limit)
    result.reserveCapacity(n)
    let k = 4.7 * Float(fit.scale) / 30000
    data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
      for i in 0..<n {
        let j = i * 9
        func coord(_ u: Int) -> Float {
          Float(Int16(littleEndian: b.loadUnaligned(fromByteOffset: j + u, as: Int16.self))) * k
        }
        let u = coord(0)
        let v = coord(2)
        let w = coord(4)
        let x = 3.60 + Float(fit.x) + cs * w + sn * u
        let y = Float(fit.y) + sn * w - cs * u
        let z = -1.94 + Float(fit.z) - v
        let r = sqrt(y * y + z * z)
        // A cutaway volume protects the moving grip, cart and assembly plane from the still image.
        let lip = x > 2.85 || x < 1.38 && r > 2.42
        let back = y > -0.7 || z < -1.95 && y > -1.36
        let use =
          lip && back && x < 5.45 && r < 3.125 && r > 1.56 && z < 1.86
          && (abs(y) > 0.93 || z < -2.27)
        // Snap only the static lining band in the cutaway to the proxy's inner radius.
        // Leave the scan-only tab untouched so the estimate can be inspected independently.
        let factor: Float = context && use && r > 2.29 ? (2.465 + 0.06 * (r - 2.5)) / r : 1
        result.append(
          .init(
            p: .init((x - 2.12) * 0.05, z * factor * 0.054, -y * factor * 0.054),
            rgb: .init(b[j + 6], b[j + 7], b[j + 8]), context: use))
      }
    }
    return result
  }
}

nonisolated struct RingPose: Equatable {
  var session = RingSession()
  var hand: RingHand?
  var alert: RingAlert?
  var demonstrating = false
  var previewRole: String {
    hand?.atCart == true || (demonstrating && session.time < RingSession.grip)
      ? "Clamp" : session.panel
  }
  var previewMatrix: simd_float4x4? {
    guard overlay && layer != 2 else { return nil }
    if demonstrating && session.ghost && previewRole == "Clamp" {
      return RingSession.move(RingSession.feed - RingSession.home, RingSession.cradle)
    }
    guard let hand else { return session.ghost ? session.target : nil }
    if hand.atCart {
      return RingSession.move(RingSession.feed - RingSession.home, RingSession.cradle)
    }
    return hand.attached ? RingSession.at(session.roll) : nil
  }
  var layer = 1
  var shell = true
  var yaw: Float = -0.41, pitch: Float = 0.31
  var zoom = 0.956
  var focus = SIMD3<Float>(0.089, -0.010, 0)
  var fit = RingFit.reference
  var palm = false
  var overlay = true
  var inside = false
  var face = false
  var stationCloseUp = false
  mutating func view(_ i: Int) {
    if layer == 2 && i != 3 { layer = 1 }
    inside = i == 4
    face = i == 1
    stationCloseUp = i == 7 || i == 8
    shell = ![1, 3].contains(i)
    switch i {
    case 1:
      yaw = -1.57
      pitch = 0
      zoom = 1.42
      focus = [0, 0, 0]
    case 2:
      yaw = -0.58
      pitch = 0.27
      zoom = 1.88
      focus = [0.059, -0.071, 0]
    case 3:
      yaw = -1.48
      pitch = 0.16
      zoom = 1.37
      focus = [0.048, -0.04, 0]
    case 4:
      yaw = -1.57
      pitch = 0.14
      zoom = 1
      focus = [-0.036, -0.059, 0]
    case 5:
      yaw = -0.18
      pitch = 0.15
      zoom = 1.34
      focus = [0.245, -0.002, 0]
    case 7:
      yaw = -0.45
      pitch = 0.985
      zoom = 2.06
      focus = [-0.022, 0.136, 0]
    case 8:
      yaw = 0.29
      pitch = 0.46
      zoom = 1.73
      focus = [0.267, -0.082, 0]
    case 6:
      yaw = -0.62
      pitch = 0.22
      zoom = 1.24
      focus = [-0.031, -0.006, 0]
    default:
      yaw = -0.41
      pitch = 0.31
      zoom = 0.956
      focus = [0.089, -0.01, 0]
    }
  }
  static let pieces = RingProfile.current?.groups ?? []
  func visible(_ key: String) -> Bool {
    if layer == 2 || key == "Bolts" { return false }
    if ["Roof", "Near", "Crown", "Balcony", "Side", "Overhead"].contains(key) && !inside {
      return false
    }
    if !shell
      && [
        "Liner", "Skin", "Gallery", "Roof", "Near", "Crown", "Balcony", "Side", "Overhead",
        "Support",
      ].contains(key)
    {
      return false
    }
    // In the final teaching view only, hide the service decks and supply rail
    // crossing the labels. Keep the assembled ring and its erector visible.
    if demonstrating && face && ["Gallery", "Balcony", "Overhead"].contains(key) { return false }
    if face
      && ([
        "Track", "Trolley", "WheelA", "WheelB", "Intake", "Spreader", "Locks", "Ropes", "Bridge",
        "Rail",
      ].contains(key))
    {
      return false
    }
    if key.hasPrefix("Segment") {
      return key == session.panel && !session.released && !session.done
        && (session.time > 0 || demonstrating)
        && (hand != nil || !face || session.time >= 24)
    }
    return true
  }

}

/// A coarse, rotation-only match against the saved X5 scene. Does not estimate tool pose.
/// Three latitude bands exclude the floor, the nadir of the tripod and the zenith.
/// Normalize within bands so a bright floor alone cannot trigger a match.
nonisolated enum RingBearing {
  static let bins = 120
  private static func strip(_ bytes: Data) -> [SIMD3<Float>]? {
    guard bytes.count % 9 == 0, bytes.count >= 90000 else { return nil }
    var sums = [SIMD3<Float>](repeating: .zero, count: bins * 3)
    var count = [Int](repeating: 0, count: bins * 3)
    bytes.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
      for i in 0..<min(bytes.count / 9, 24000) {
        let k = i * 9
        func c(_ b: Int) -> Float {
          Float(Int16(littleEndian: p.loadUnaligned(fromByteOffset: k + b, as: Int16.self)))
        }
        let x = c(0)
        let y = c(2)
        let z = c(4)
        let r = sqrt(x * x + y * y + z * z)
        guard r > 2 else { continue }
        let lat = y / r
        guard lat > -0.80, lat < 0.28 else { continue }
        let band = lat < -0.44 ? 0 : lat < -0.11 ? 1 : 2
        let longitude = atan2(x, z)
        let bin = Int(((longitude + .pi) * Float(bins) / (2 * Float.pi)).rounded()) % bins
        let j = band * bins + bin
        let R = Float(p[k + 6])
        let G = Float(p[k + 7])
        let B = Float(p[k + 8])
        sums[j] += SIMD3((R + 2 * G + B) / 4, R - B, r / 140)
        count[j] += 1
      }
    }
    guard count.filter({ $0 >= 4 }).count >= bins * 3 - 7 else { return nil }
    for b in 0..<3 {
      let range = (b * bins)..<((b + 1) * bins)
      var mu = SIMD3<Float>.zero
      let valid = range.filter { count[$0] >= 4 }
      for j in valid {
        sums[j] /= Float(count[j])
        mu += sums[j]
      }
      mu /= Float(valid.count)
      var sq = SIMD3<Float>.zero
      for j in range {
        sums[j] = count[j] < 4 ? .zero : sums[j] - mu
        sq += sums[j] * sums[j]
      }
      guard sq.x > Float(bins * 25) else { return nil }
      let divisor = SIMD3<Float>(sqrt(sq.x + 1), sqrt(sq.y + 900), sqrt(sq.z + 100))
      for j in range { sums[j] /= divisor }
    }
    return sums
  }
  private static let reference = RingSurvey.bundled.flatMap(strip)
  static func candidate(_ bytes: Data) -> RingFit? {
    guard let saved = reference, let fresh = strip(bytes) else { return nil }
    var scores = [Float]()
    for shift in 0..<bins {
      var sum = SIMD3<Float>.zero
      for i in saved.indices {
        let j = (i / bins) * bins + (i + shift) % bins
        sum += saved[i] * fresh[j]
      }
      scores.append(simd_dot(sum, [0.53, 0.22, 0.25]) / 3)
    }
    guard let peak = scores.max(), peak >= 0.7, let best = scores.firstIndex(of: peak) else {
      return nil
    }
    for i in scores.indices where min(abs(i - best), bins - abs(i - best)) >= 6 {
      if scores[i] > peak - 0.095 { return nil }
    }
    var fit = RingFit.reference
    fit.yaw += Double(best) * 360 / Double(bins)
    if fit.yaw > 180 { fit.yaw -= 360 }
    return fit
  }
}

// MARK: - Offline manual simulator. Only the single-piece supply uses the storyboard clock.
extension RingSession {
  fileprivate nonisolated mutating func recordSeat() {
    guard legal.contains(selected) else { return }
    seats.append(selected)
    time = 0
    if !done { selected = easiest }
  }
}

nonisolated struct RingHand: Equatable {
  typealias R = RingSession
  enum Jog: Int, CaseIterable { case back, forward, retract, extend, ccw, cw }
  enum Phase { case pickup, locking, carrying, securing, empty, supplying }
  private(set) var ring: R
  private(set) var phase = Phase.pickup
  private(set) var x = R.home
  private(set) var reach = R.travel
  private(set) var angle: Float = 0
  var assist = false
  // This latch belongs to the simulated assembly, not the lifetime of any pad.
  var proximity: RingAlert?
  var cartWaiting = false
  var automaticFine: Bool { proximity != nil }

  private(set) var paused = false
  private var elapsed = 0.0
  private var retreat: Float = 0
  private var returningCart = false
  static let pickupReach = R.travel - R.cradle
  static let deliveryEnd = R.stops[4]
  init(key: Bool = false) {
    ring = key ? .keyStart : R()
    readyCart()
  }
  private mutating func readyCart() {
    while ring.time < Self.deliveryEnd && !ring.done { ring.advance(Self.deliveryEnd) }
  }
  mutating func retry() {
    guard !ring.done else { return }
    let previous = ring
    let mode = assist
    self = Self()
    assist = mode
    ring = previous
    readyCart()
  }
  mutating func pause(_ flag: Bool) { paused = flag }
  var atCart: Bool { phase == .pickup || phase == .locking }
  var attached: Bool { phase == .carrying || phase == .securing }
  var home: Bool { x == R.home && reach == 0 && angle == 0 }
  var animating: Bool {
    phase == .locking || phase == .securing || phase == .supplying || returningCart
  }
  // The feed and seat poses are references, never travel limits.
  static func wrap(_ degrees: Float) -> Float {
    let a = degrees.truncatingRemainder(dividingBy: 360)
    return a > 180 ? a - 360 : a < -180 ? a + 360 : a
  }
  static let translationBand: Float = 0.018
  static let angularBand: Float = 0.35
  var bearing: Float { ring.isKey && angle < 0 ? -180 : ring.roll }
  var target: SIMD3<Float> {
    attached ? [0, R.travel, bearing] : [R.feed, Self.pickupReach, 0]
  }
  var actual: SIMD3<Float> { [x, reach, angle] }
  var delta: SIMD3<Float> {
    var d = target - actual
    d.z = Self.wrap(d.z)
    return d
  }
  var aligned: Bool {
    let d = delta
    return abs(d.x) <= Self.translationBand && abs(d.y) <= Self.translationBand
      && abs(d.z) <= Self.angularBand
  }
  var handingOver: Bool { phase == .locking || phase == .securing }
  var canAct: Bool {
    guard !paused, !ring.done, !animating else { return false }
    return phase == .empty || aligned
  }
  func canChoose(_ i: Int) -> Bool {
    !paused && ring.legal.contains(i) && ring.canSelect && !handingOver && phase != .supplying
  }
  mutating func choose(_ i: Int) {
    if canChoose(i) { ring.choose(i) }
  }
  private func ease(_ t: Float) -> Float {
    let f = max(0, min(1, t))
    return f * f * (3 - 2 * f)
  }
  var pin: Float {
    switch phase {
    case .locking: return ease(Float(elapsed) / 0.38)
    case .carrying: return 1
    case .securing: return 1 - ease((Float(elapsed) - 0.62) / 0.38)
    default: return 0
    }
  }
  var shoe: Float { phase == .securing ? ease(Float(elapsed) / 0.62) : 0 }
  var cartX: Float {
    if phase == .supplying {
      return R.dock + (R.feed - R.dock) * ease(Float(ring.time - 13.5) / 3.9)
    }
    if phase == .empty { return R.dock }
    return R.feed + (R.dock - R.feed) * ease(retreat)
  }
  mutating func act() {
    guard canAct else { return }
    // Only explicit handoff closes the small remaining registration error.
    if atCart || attached {
      let t = target
      x = t.x
      reach = t.y
      angle = t.z
    }
    elapsed = 0
    switch phase {
    case .pickup: phase = .locking
    case .carrying: phase = .securing
    case .empty:
      retreat = 0
      phase = .supplying
    default: break
    }
  }
  mutating func tick(_ dt: Double) {
    guard dt.isFinite, dt > 0, !paused, animating else { return }
    elapsed += dt
    switch phase {
    case .supplying:
      // Consume boundary crossings without pausing at any of the demo stops.
      let end = min(Self.deliveryEnd, ring.time + dt * 4.5)
      while ring.time < end {
        let before = ring.time
        ring.advance(end - before)
        if ring.time <= before { break }
      }
      if ring.time >= Self.deliveryEnd { phase = .pickup }
    case .locking: if elapsed >= 0.38 { phase = .carrying }
    case .carrying:
      retreat = min(1, retreat + Float(dt / 1.1))
      if retreat == 1 { returningCart = false }
    case .securing:
      if elapsed >= 1 {
        ring.recordSeat()
        phase = .empty
      }
    default: break
    }
  }

  // A free joint only has its own travel endpoints. Rotation wraps across the crown.
  // Auxiliary logistics can run while the operator moves a joint.
  static let farEnd = R.feed + 0.32
  func axis(_ jog: Jog) -> Int { jog.rawValue / 2 }
  func enabled(_ jog: Jog) -> Bool {
    guard !paused, !handingOver else { return false }
    switch jog {
    case .forward: return x < Self.farEnd
    case .back: return x > R.home
    case .extend: return reach < R.travel
    case .retract: return reach > 0
    case .ccw, .cw: return true
    }
  }
  @discardableResult mutating func jog(_ jog: Jog, seconds: Double, fine: Bool) -> Bool {
    guard enabled(jog), seconds.isFinite, seconds > 0 else { return false }
    let i = axis(jog)
    let positive = jog == .forward || jog == .extend || jog == .ccw
    let speed: Float = i == 2 ? (fine ? 7 : 68) : (fine ? 0.18 : 2.08)
    return moveBy(jog, signedStep: (positive ? speed : -speed) * Float(min(60, seconds)))
  }

  // Direct spatial dragging and the pads share travel, seat and trolley logic.
  @discardableResult mutating func moveBy(_ jog: Jog, signedStep step: Float) -> Bool {
    guard enabled(jog), step.isFinite else { return false }
    let i = axis(jog)
    let positive = jog == .forward || jog == .extend || jog == .ccw
    guard positive ? step > 0 : step < 0 else { return false }
    // Optional detents should not catch an unrelated axis en route to a different point.
    let local =
      i == 2 || (atCart && (i == 0 || abs(x - R.feed) < 0.12))
      || (attached && (i == 1 || (abs(delta.z) < 1.5 && reach > R.travel - 0.10)))
    let gap = i == 2 && abs(delta.z) == 180 ? (positive ? Float(180) : -180) : delta[i]
    let catchTarget =
      assist && local && (atCart || attached) && abs(gap) > 0.00001
      && abs(gap) <= abs(step) && step * gap > 0
    let next = catchTarget ? target[i] : actual[i] + step
    switch i {
    case 0: x = min(Self.farEnd, max(R.home, next))
    case 1: reach = min(R.travel, max(0, next))
    default: angle = Self.wrap(next)
    }
    // Moving away from the saddle frees the trolley. No particular return pose is required.
    if attached && retreat == 0 && !returningCart {
      let lowest =
        (5.4 + 0.64 - R.travel + reach) * cos(angle * .pi / 180)
        + 2.04 * abs(sin(angle * .pi / 180))
      if lowest < 3.70 || x < R.feed - 1.99 { returningCart = true }
    }
    return !catchTarget && enabled(jog)
  }

  var freeHead: Self {
    var copy = Self()
    copy.x = x
    copy.reach = reach
    copy.angle = angle
    return copy
  }

  // One integration step, shared by the preview and the operator's live controls.
  mutating func integrate(_ dt: Double, buttons: inout Set<Jog>, fine: Bool) {
    guard !paused && dt.isFinite && dt > 0 else { return }
    tick(dt)
    for j in Jog.allCases where buttons.contains(j) {
      if !jog(j, seconds: dt, fine: fine) { buttons.remove(j) }
    }
  }

  // World-space guide between the authored centre of the gripper and the target bore.
  var aim: (current: SIMD3<Float>, goal: SIMD3<Float>)? {
    guard attached || atCart else { return nil }
    func point(_ pose: SIMD3<Float>) -> SIMD3<Float> {
      let v =
        R.at(pose.z) * (R.move(pose.x, R.travel - pose.y) * R.bore)
      return [v.x, v.y, v.z]
    }
    return (point(actual), point(target))
  }
}

nonisolated struct RingGuide {
  let start: SIMD3<Float>, end: SIMD3<Float>, length: Float, rotation: simd_quatf
  init?(_ pose: RingPose) {
    guard pose.previewMatrix != nil else { return nil }
    if pose.demonstrating {
      let r = pose.session
      let frames = r.transforms()
      let tip = RingSession.bore
      guard let head = frames["Clamp"], let panel = frames["Segment"] else { return nil }
      let source = r.time < RingSession.grip ? head * RingSession.move(RingSession.home) : panel
      start = RingRegistration.xyz(source * tip)
      end = RingRegistration.xyz(r.target * tip)
    } else if let aim = pose.hand?.aim {
      start = aim.current
      end = aim.goal
    } else {
      return nil
    }
    let d = end - start
    length = simd_length(d)
    rotation =
      length > 0.00001
      ? simd_quatf(from: [0, 0, 1], to: d / length) : simd_quatf(angle: 0, axis: [0, 0, 1])
  }
}

// Contact estimates belong solely to the offline diorama.
nonisolated struct RingAlert: Equatable {
  let object: String
  let fromPanel: Bool
  let point: SIMD3<Float>
  let gap: Float
  let escape: String
  var lead: Double = 0
  var blocked = false
  var mating = false
  var intersecting: Bool { blocked || (lead == 0 && gap < -0.002) }
  var title: String { (fromPanel ? "管片" : "钳头") + " · " + object }
  var marker: SIMD3<Float> { SIMD3(point.x, -point.y, -point.z) * RingSession.scale }
}
