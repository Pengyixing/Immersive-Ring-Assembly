import Foundation
import simd

/// Cylindrical coordinates in the assembly ring, in metres and degrees.
/// The hole travels with the piece from intake to seat, independently of
/// the camera and the empty clamp. The goal stays on the selected slot.
nonisolated struct RingDemoAlignment {
  typealias R = RingSession
  typealias V = SIMD3<Float>
  let current: V
  let target: V
  let distance: Float
  let pickupGap: Float?

  // Subtract the displayed values so that the signed difference agrees
  // with both columns, even for the non-integral station angles.
  var delta: V {
    let precision = V(1000, 1000, 10)
    let d =
      ((target * precision).rounded(.toNearestOrEven)
        - (current * precision).rounded(.toNearestOrEven)) / precision
    return [d.x, d.y, RingHand.wrap(d.z)]
  }

  init(_ ring: R) {
    let frames = ring.transforms()
    func hole(_ matrix: simd_float4x4) -> V {
      RingRegistration.xyz(matrix * R.bore) / R.scale
    }
    let point = hole(frames["Segment"]!)
    let seat = hole(R.at(ring.roll))
    let degrees = atan2(-point.z, -point.y) * 180 / .pi
    // atan2 can return -180 for the +180 degree crown matrix.
    let angle: Float = ring.isKey && degrees < -179.999 ? 180 : degrees
    current = [point.x, hypot(point.y, point.z), angle]
    target = [0, R.boreRadius, ring.roll]
    distance = simd_distance(point, seat)
    if (17.4..<R.grip).contains(ring.time) {
      let tip = hole(frames["Clamp"]! * R.move(R.home))
      pickupGap = simd_distance(tip, point)
    } else {
      pickupGap = nil
    }
  }
}
