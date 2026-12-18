import Foundation
import simd

nonisolated enum ProjectionMode: String, CaseIterable {
  case scene = "整机场景"
  case clamp = "仅举重钳"
}

/// The housing face follows 工位.py. X points out of the face, Y up and -Z to its right.
/// Inputs use metres in the headset's scene. USD vertices were reduced to 1:40.
nonisolated struct RingRegistration: Equatable {
  typealias V = SIMD3<Float>
  static let width: Float = 0.938
  static let height: Float = 0.726
  static let face = V(-1.441, -4.137, 0)
  static let corners = [
    face + V(0, 0, width / 2), face - V(0, 0, width / 2), face + V(0, -height, width / 2),
  ]
  let frame: simd_float4x4
  let measured: Float
  let measuredHeight: Float
  let skew: Float
  static func basis(_ x: V, _ y: V, _ z: V, _ p: V) -> simd_float4x4 {
    simd_float4x4(columns: (.init(x, 0), .init(y, 0), .init(z, 0), .init(p, 1)))
  }
  static func shift(_ v: V) -> simd_float4x4 { basis([1, 0, 0], [0, 1, 0], [0, 0, 1], v) }
  static func rotate(_ a: Float, _ axis: V) -> simd_float4x4 {
    simd_float4x4(simd_quatf(angle: a * .pi / 180, axis: axis))
  }
  static func xyz(_ v: SIMD4<Float>) -> V { [v.x, v.y, v.z] }
  static func point(_ matrix: simd_float4x4, _ p: V) -> V { xyz(matrix * SIMD4(p, 1)) }
  enum Fault: String, LocalizedError {
    case count = "请依次标记左上 A、右上 B、左下 C。"
    case width = "A、B 间距异常，请重新选取箱体上沿两角。"
    case corner = "C 应在 A 下方的同一平面。请重新取点。"
    case facing = "请从正面按左上、右上、左下的顺序重选。"
    case mismatch = "实测宽度与取点间距相差超过 20%，请核对单位或重选。"
    var errorDescription: String? { rawValue }
  }
  init(_ points: [V], observer: V? = nil, known: Float? = nil) throws {
    guard points.count == 3 else { throw Fault.count }
    let a = points[0]
    let b = points[1]
    let c = points[2]
    let w = simd_distance(a, b)
    guard w.isFinite, (0.15...4).contains(w) else { throw Fault.width }
    let right = (b - a) / w
    let skew = simd_dot(c - a, right)
    let vertical = (a - c) + skew * right
    let h = simd_length(vertical)
    guard h.isFinite, (0.26...1.45).contains(h / w), abs(skew) < h * 0.33 else {
      throw Fault.corner
    }
    let up = vertical / h
    let out = simd_cross(right, up)
    let mid = (a + b) * 0.5
    if let observer, simd_dot(out, observer - mid) < 0.05 { throw Fault.facing }
    if let known, !(0.8...1.2).contains(known / w) { throw Fault.mismatch }
    self.skew = skew
    measured = w
    measuredHeight = h
    frame = Self.basis(out, up, -right, mid)
  }
}

nonisolated struct ProjectionPlacement: Equatable {
  typealias R = RingRegistration
  typealias V = SIMD3<Float>
  var mode: ProjectionMode = .scene
  var sceneScale: Float = 0.1
  var widthMM: Float?
  var fit: R?
  var base = matrix_identity_float4x4
  var offset = V.zero
  var angles = V.zero
  var fixed = false
  private(set) var referenceHead = matrix_identity_float4x4
  var scale: Float {
    if mode == .scene && fit == nil { return sceneScale }
    return (widthMM.map { $0 / 1000 } ?? fit?.measured ?? R.width) / R.width
  }
  var pivot: V { mode == .clamp || fit != nil ? R.face : [3, -6.18, 0] }
  var transform: simd_float4x4 {
    let spin =
      R.rotate(angles.y, [0, 1, 0]) * R.rotate(angles.x, [1, 0, 0]) * R.rotate(angles.z, [0, 0, 1])
    let k = scale / RingSession.scale
    let sized = simd_float4x4(diagonal: [k, k, k, 1])
    return base * R.shift(offset) * spin * sized * R.shift(-pivot * RingSession.scale)
      * referenceHead.inverse
  }
  var widthLabel: String {
    if mode == .scene && fit == nil { return String(format: "模型 %.0f%%", sceneScale * 100) }
    let source = widthMM != nil ? "输入实宽" : (fit != nil ? "头显估宽" : "模型标称")
    return source + String(format: "  AB %.0f mm", scale * R.width * 1000)
  }
  mutating func setWidth(_ mm: Float?) throws {
    if let mm {
      guard mm.isFinite, (150...4000).contains(mm) else { throw R.Fault.width }
      if let fit, !(0.8...1.2).contains(mm / (1000 * fit.measured)) { throw R.Fault.mismatch }
    }
    widthMM = mm
  }
  mutating func register(_ points: [V], eye: V?, head: simd_float4x4 = matrix_identity_float4x4)
    throws
  {
    let result = try R(points, observer: eye, known: widthMM.map { $0 / 1000 })
    referenceHead = head
    fit = result
    base = result.frame
    offset = .zero
    angles = .zero
    fixed = true
  }
  mutating func inFront(of eye: simd_float4x4?, floor: V? = nil) {
    let origin = eye.map { R.xyz($0.columns.3) } ?? V(0, 1.55, 0)
    let dir = eye.map { -R.xyz($0.columns.2) } ?? V(0, 0, -1)
    let heading = abs(dir.x) + abs(dir.z) > 0.01 ? atan2(-dir.x, -dir.z) * 180 / Float.pi : 0
    let yaw = R.rotate(heading, [0, 1, 0])
    referenceHead = matrix_identity_float4x4
    fit = nil
    let d: Float = mode == .scene ? max(3.35, 15 * sceneScale) : max(2.8, 3.15 * scale)
    var center = origin + R.point(yaw, [0, 0, -d])
    center.y = mode == .scene ? max(0, origin.y - 6.18 * sceneScale) : origin.y + 0.22
    base = R.shift(floor ?? center) * yaw * R.rotate(mode == .clamp ? -90 : -32, [0, 1, 0])
    offset = .zero
    angles = .zero
    fixed = false
  }
}

/// Solve the position of the centre of the housing in tunnel coordinates.
/// Consume the absolute drag displacement, never sum successive gesture totals.
nonisolated struct RingPull {
  typealias V = SIMD3<Float>
  let mode: ProjectionMode
  let inverse: simd_float4x4
  let start: V
  static let radius: Float = 4.50
  init(_ p: ProjectionPlacement, hand: RingHand) {
    mode = p.mode
    inverse = p.transform.inverse
    let r = Self.radius - RingSession.travel + hand.reach
    let a = hand.angle * Float.pi / 180
    start = V(hand.x, -r * cos(a), -r * sin(a))
  }
  func apply(_ offset: V, to h: inout RingHand) {
    guard !h.paused, !h.handingOver else { return }
    let delta = RingRegistration.xyz(inverse * SIMD4(offset, 0)) / RingSession.scale
    let pos = start + delta
    let radius = hypot(pos.y, pos.z)
    guard pos.x.isFinite, radius.isFinite, radius > 0.05 else { return }
    let dx = pos.x - h.x
    let dr = radius - Self.radius + RingSession.travel - h.reach
    let da = RingHand.wrap(atan2(-pos.z, -pos.y) * 180 / Float.pi - h.angle)
    if abs(dx) > 0.00001 { h.moveBy(dx > 0 ? .forward : .back, signedStep: dx) }
    if abs(dr) > 0.00001 { h.moveBy(dr > 0 ? .extend : .retract, signedStep: dr) }
    if abs(da) > 0.0001 { h.moveBy(da > 0 ? .ccw : .cw, signedStep: da) }
  }
}
