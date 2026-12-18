import CoreHaptics
import Foundation
import Testing

@testable import tsjy_V

@MainActor final class RingHapticRecorder: RingHapticMotor {
  let failed = false
  var cues = [RingHapticCue]()
  var gains = [Float]()
  var cancelled = 0
  var disconnected = 0

  func play(_ cue: RingHapticCue, gain: Float) {
    cues.append(cue)
    gains.append(gain)
  }
  func cancel() { cancelled += 1 }
  func disconnect() { disconnected += 1 }
}

@MainActor struct RingSenseHapticTests {
  @Test func fourFiniteControllerPatterns() throws {
    for (cue, count, end) in [
      (RingHapticCue.approach, 1, 0.070), (.collision, 1, 0.240),
      (.grabbed, 2, 0.265), (.aligned, 3, 0.266),
    ] {
      let pulses = cue.pulses
      #expect(pulses.count == count)
      #expect(pulses.first?.start == 0)
      for (a, b) in zip(pulses, pulses.dropFirst()) {
        #expect(a.start + a.duration + 0.05 <= b.start)
      }
      for p in pulses {
        #expect((0...1).contains(p.sharpness) && p.intensity > 0 && p.intensity <= 1)
      }
      for gain: Float in [0.60, 1] {
        let pattern = try cue.pattern(gain: gain)
        #expect(abs(pattern.duration - end) < 0.001)
      }
    }
  }

  @Test func previewStrengthPersistenceAndSingleHandFallback() throws {
    let suite = "test.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let output = RingSenseHaptics(defaults: defaults)
    let l = RingHapticRecorder()
    let r = RingHapticRecorder()
    #expect(!output.enabled && output.strength == .standard)
    output.connect(left: l, right: r)
    for cue in RingHapticCue.allCases { output.play(cue) }
    #expect(l.cues == [.collision] && r.cues == RingHapticCue.allCases)
    #expect(r.gains == [1, 1, 1, 1])
    output.strength = .off
    output.play(.collision)
    #expect(l.cancelled == 1 && r.cancelled == 1 && l.cues.count == 1 && r.cues.count == 4)
    #expect(RingSenseHaptics(defaults: defaults).strength == .off)
    output.strength = .soft
    let single = RingHapticRecorder()
    output.connect(left: single, right: nil)
    #expect(l.disconnected == 1 && r.disconnected == 1)
    for cue in RingHapticCue.allCases { output.play(cue) }
    #expect(single.cues == RingHapticCue.allCases && single.gains.allSatisfy { $0 == 0.60 })
    output.disconnect()
    output.play(.collision)
    #expect(!output.available && single.disconnected == 1 && single.cues.count == 4)
  }

  @Test func contactEdgesDoNotRepeatOrConfuseOrdinaryLimitsWithPickup() {
    var h = RingHand()
    var events = RingHapticEvents()
    var log = [RingHapticCue]()
    func tick(_ frames: Int = 1) {
      for _ in 0..<frames {
        if let e = events.update(h, seconds: 0.016) { log.append(e) }
      }
    }
    tick()
    h.proximity = RingAlert(
      object: "小车车架", fromPanel: false, point: .zero, gap: 0.03, escape: "")
    tick(10)
    #expect(log.isEmpty)
    h.proximity = RingAlert(
      object: RingClearance.pickupObject, fromPanel: false, point: .zero, gap: 0.15, escape: "")
    tick(60)
    h.proximity = RingAlert(
      object: RingClearance.pickupObject, fromPanel: false, point: .zero, gap: 0.19, escape: "")
    tick()
    h.proximity = RingAlert(
      object: RingClearance.pickupObject, fromPanel: false, point: .zero, gap: 0.0, escape: "",
      mating: true)
    tick(30)
    #expect(log == [.approach])
    h.proximity?.mating = false
    h.proximity?.blocked = true
    tick(120)
    h.cartWaiting = true
    h.proximity = nil
    tick(15)
    #expect(log == [.approach, .collision])
    h.cartWaiting = false
    tick()
    h.proximity = RingAlert(
      object: RingClearance.pickupObject, fromPanel: false, point: .zero, gap: 0.15, escape: "")
    tick()
    h.proximity?.blocked = true
    tick(30)
    #expect(log == [.approach, .collision, .approach, .collision])
  }

  @Test func alignmentNeedsDwellAndHysteresisAtTheToleranceEdge() {
    var hand = RingHand()
    var events = RingHapticEvents()
    func tick() -> RingHapticCue? { events.update(hand, seconds: 0.05) }
    #expect(tick() == nil)
    hand.moveBy(.retract, signedStep: hand.delta.y)
    hand.moveBy(.forward, signedStep: hand.delta.x)
    #expect(hand.canAct && tick() == nil)
    hand.moveBy(.back, signedStep: -0.020)
    #expect(!hand.aligned && tick() == nil)
    hand.moveBy(.forward, signedStep: 0.020)
    #expect(tick() == nil)
    #expect(tick() == .aligned)
    hand.moveBy(.back, signedStep: -0.020)
    #expect(tick() == nil)
    hand.moveBy(.forward, signedStep: 0.020)
    for _ in 0..<40 { #expect(tick() == nil) }
    hand.moveBy(.back, signedStep: -0.040)
    #expect(tick() == nil)
    hand.moveBy(.forward, signedStep: 0.040)
    #expect(tick() == nil)
    #expect(tick() == .aligned)
  }

  @Test func reconnectPauseAndModeChangesDoNotReplayContact() {
    let state = RingProjection()
    state.stage = .ready
    state.experience = .interior
    let motor = RingHapticRecorder()
    state.sense.haptics.connect(left: nil, right: motor)
    func tick() {
      state.sense.receive(left: .init(), right: .init(), seconds: 0.02, in: state)
    }
    tick()
    state.sceneHand.cartWaiting = true
    tick()
    #expect(motor.cues == [.collision])
    state.sceneHand.pause(true)
    tick()
    #expect(motor.cancelled == 1)
    state.sceneHand.pause(false)
    tick()
    tick()
    state.beginDemo()
    tick()
    state.sceneHand.cartWaiting = false
    tick()
    state.sceneHand.cartWaiting = true
    tick()
    state.endDemo()
    tick()
    tick()
    #expect(motor.cues == [.collision])
    state.sense.invalidate()
    #expect(!state.sense.haptics.available && motor.disconnected == 1)
    let reconnected = RingHapticRecorder()
    state.sense.haptics.connect(left: nil, right: reconnected)
    tick()
    tick()
    #expect(reconnected.cues.isEmpty)
    state.sense.enabled = false
    #expect(reconnected.disconnected == 1)
  }
}
