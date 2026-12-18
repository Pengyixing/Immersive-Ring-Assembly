import simd

/// Right hand in a tour. Never produces a jog, lock, or handoff.
nonisolated struct RingPlaybackPinch {
  enum Status: Equatable {
    case missing, openFirst, ready
    case holding(Float)
    case release
  }

  static let duration = 0.40
  private struct Hold {
    let time: Double
    let palm: SIMD3<Float>
    let paused: Bool
  }
  private var last: Double?
  private var hold: Hold?
  private var pending: Bool?
  private(set) var status: Status = .missing

  mutating func lose() { self = Self() }

  private mutating func disarm() {
    hold = nil
    if status != .release { status = .openFirst }
  }

  mutating func receive(_ sample: RingFingerSample, at now: Double, paused: Bool) {
    guard sample.valid, now.isFinite, now - sample.time <= RingGesture.maximumAge,
      sample.time <= now + 0.04
    else {
      lose()
      return
    }
    if let last {
      guard sample.time > last else { return }
      if sample.time - last > RingGesture.maximumAge { lose() }
    }
    last = sample.time
    // A completed hold belongs to one simulation tick, even if several
    // sensor frames arrive before it. Opening the hand rearms the next hold.
    guard pending == nil else { return }
    guard let index = sample.index, let middle = sample.middle, let ring = sample.ring,
      index > 0.028, ring > 0.030
    else {
      disarm()
      return
    }
    if middle >= 0.036 && ring >= 0.036 {
      hold = nil
      status = .ready
      return
    }
    if let start = hold {
      guard middle < 0.036, ring > middle + 0.004, paused == start.paused,
        simd_distance(sample.palm, start.palm) < 0.045
      else {
        disarm()
        return
      }
      let duration = sample.time - start.time
      if duration >= Self.duration {
        pending = paused
        status = .release
        hold = nil
      } else {
        status = .holding(Float(duration / Self.duration))
      }
    } else if status == .ready {
      if middle < 0.023 && ring > middle + 0.007 {
        hold = Hold(time: sample.time, palm: sample.palm, paused: paused)
        status = .holding(0)
      }
    } else {
      disarm()
    }
  }

  mutating func take(at now: Double, paused: Bool) -> Bool {
    guard let last, now.isFinite, now - last <= RingGesture.maximumAge, last <= now + 0.04 else {
      lose()
      return false
    }
    if let hold, hold.paused != paused { disarm() }
    guard let pending else { return false }
    self.pending = nil
    return pending == paused
  }
}
