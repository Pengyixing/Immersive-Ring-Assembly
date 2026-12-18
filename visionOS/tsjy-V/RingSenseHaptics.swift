import CoreHaptics
import Foundation
import GameController
import Observation

// Each action is a single finite pattern, including the gaps between pulses.
nonisolated enum RingHapticCue: String, CaseIterable {
  case approach, collision, grabbed, aligned

  struct Pulse {
    let start, duration: Double
    let intensity, sharpness: Float

    init(_ start: Double, _ duration: Double, _ intensity: Float, _ sharpness: Float) {
      self.start = start
      self.duration = duration
      self.intensity = intensity
      self.sharpness = sharpness
    }
  }

  var pulses: [Pulse] {
    switch self {
    case .approach: return [.init(0, 0.070, 0.38, 0.30)]
    case .collision: return [.init(0, 0.240, 1.0, 0.80)]
    case .grabbed: return [.init(0, 0.070, 0.76, 0.60), .init(0.155, 0.110, 0.85, 0.40)]
    case .aligned: return [0.0, 0.110, 0.220].map { .init($0, 0.046, 0.58, 0.92) }
    }
  }

  func pattern(gain: Float) throws -> CHHapticPattern {
    let events = pulses.map { p in
      CHHapticEvent(
        eventType: .hapticContinuous,
        parameters: [
          CHHapticEventParameter(parameterID: .hapticIntensity, value: p.intensity * gain),
          CHHapticEventParameter(parameterID: .hapticSharpness, value: p.sharpness),
        ], relativeTime: p.start, duration: p.duration)
    }
    return try CHHapticPattern(events: events, parameters: [])
  }
}

// Only consume resolved contact and assembly state. Forecasts, button presses,
// travel limits and the visual assist detent are not physical contacts.
nonisolated struct RingHapticEvents {
  private var prior: RingHand.Phase?
  private var segment: Int?
  private var near = false
  private var blocked = false
  private var aligned = false
  private var stable = 0.0

  mutating func update(_ hand: RingHand, seconds: Double) -> RingHapticCue? {
    let alert = hand.proximity
    let collision = hand.cartWaiting || (alert?.blocked == true && alert?.mating == false)
    let atPanel = (hand.phase == .pickup || hand.phase == .supplying)
      && alert?.object == RingClearance.pickupObject
    let approaching = atPanel && (alert?.gap ?? .infinity) <= RingClearance.near
    let target = hand.phase == .pickup || hand.phase == .carrying
    let ready = target && hand.canAct && !collision
    let sameSegment = segment == hand.ring.selected
    let wasBlocked = blocked
    let wasNear = near && sameSegment
    let grabbed = sameSegment && prior == .locking && hand.phase == .carrying
    let first = prior == nil
    if prior != hand.phase || !sameSegment {
      aligned = false
      stable = 0
    }
    prior = hand.phase
    segment = hand.ring.selected
    blocked = collision
    // Keep the original clearance hysteresis until the tool backs away.
    near = approaching || (wasNear && atPanel)
    if first {
      aligned = ready
      return nil
    }

    if !ready {
      stable = 0
      let d = hand.delta
      if collision || abs(d.x) > RingHand.translationBand * 1.5
        || abs(d.y) > RingHand.translationBand * 1.5 || abs(d.z) > RingHand.angularBand * 1.5
      { aligned = false }
    } else if !aligned {
      stable += min(seconds, 0.05)
    }

    if collision { return wasBlocked ? nil : .collision }
    if grabbed { return .grabbed }
    if ready && !aligned && stable >= 0.10 {
      aligned = true
      return .aligned
    }
    if approaching && !wasNear { return .approach }
    return nil
  }
}

@MainActor protocol RingHapticMotor: AnyObject {
  var failed: Bool { get }
  func play(_ cue: RingHapticCue, gain: Float)
  func cancel()
  func disconnect()
}

// One controller-backed engine per physical hand. Starting an idle engine must
// never block the controller loop or replay an obsolete cue after a disconnect.
@MainActor @Observable final class RingControllerMotor: RingHapticMotor {
  private(set) var failed = false
  private let engine: CHHapticEngine
  @ObservationIgnored private var player: (any CHHapticPatternPlayer)?
  @ObservationIgnored private var pending: Task<Void, Never>?

  init?(_ controller: GCController) {
    guard let engine = controller.haptics?.createEngine(withLocality: .default) else { return nil }
    self.engine = engine
    engine.playsHapticsOnly = true
    engine.isAutoShutdownEnabled = true
    engine.resetHandler = { @Sendable [weak self] in
      Task { @MainActor [weak self] in self?.cancel() }
    }
    engine.stoppedHandler = { @Sendable [weak self] _ in
      Task { @MainActor [weak self] in self?.cancel() }
    }
  }

  func play(_ cue: RingHapticCue, gain: Float) {
    cancel()
    let issued = ContinuousClock.now
    pending = Task { @MainActor [weak self] in
      guard let self, !Task.isCancelled else { return }
      do {
        try await engine.start()
        guard !Task.isCancelled else { return }
        guard issued.duration(to: .now) < .milliseconds(300) else {
          failed = true
          return
        }
        let next = try engine.makePlayer(with: cue.pattern(gain: gain))
        try next.start(atTime: CHHapticTimeImmediate)
        player = next
        failed = false
      } catch {
        // A controller or its haptic service may disappear during start.
        // The next event will start the engine again with a fresh player.
        if !Task.isCancelled { failed = true }
      }
    }
  }

  func cancel() {
    pending?.cancel()
    pending = nil
    try? player?.stop(atTime: CHHapticTimeImmediate)
    player = nil
  }

  func disconnect() {
    cancel()
    engine.stop(completionHandler: nil)
  }
}

@MainActor @Observable final class RingSenseHaptics {
  enum Strength: String, CaseIterable {
    case off = "关", soft = "轻柔", standard = "标准"
    var gain: Float { self == .standard ? 1 : self == .soft ? 0.60 : 0 }
  }
  private static let key = "ring.sense.hapticStrength"
  private let defaults: UserDefaults
  var strength: Strength {
    didSet {
      defaults.set(strength.rawValue, forKey: Self.key)
      reset()
    }
  }
  private(set) var left: (any RingHapticMotor)?
  private(set) var right: (any RingHapticMotor)?
  @ObservationIgnored private var events = RingHapticEvents()
  @ObservationIgnored private var active = false
  var available: Bool { left != nil || right != nil }
  var enabled: Bool { strength != .off && available }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    strength = defaults.string(forKey: Self.key).flatMap(Strength.init(rawValue:)) ?? .standard
  }

  func connect(left: (any RingHapticMotor)?, right: (any RingHapticMotor)?) {
    disconnect()
    self.left = left
    self.right = right
  }

  func disconnect() {
    left?.disconnect()
    right?.disconnect()
    left = nil
    right = nil
    events = RingHapticEvents()
    active = false
  }

  func reset() {
    left?.cancel()
    right?.cancel()
    events = RingHapticEvents()
    active = false
  }

  func observe(_ hand: RingHand, seconds: Double) {
    guard enabled, !hand.paused, !hand.ring.done else {
      if active { reset() }
      return
    }
    active = true
    if let cue = events.update(hand, seconds: seconds) { play(cue) }
  }

  func play(_ cue: RingHapticCue) {
    guard enabled else { return }
    if cue == .collision {
      left?.play(cue, gain: strength.gain)
      right?.play(cue, gain: strength.gain)
    } else {
      (right ?? left)?.play(cue, gain: strength.gain)
    }
  }
}
