import Foundation
import Observation
import simd

/// One simulation clock owns both channels in the immersive exercise.
/// Permission and provider callbacks are tied to one request, never a later visit.
@MainActor @Observable final class RingDualInput {
  @ObservationIgnored private var left = RingGesture(.left)
  @ObservationIgnored private var right = RingGesture(.right)
  @ObservationIgnored private var playback = RingPlaybackPinch()
  @ObservationIgnored private var flashUntil = 0.0
  private(set) var playbackStatus: RingPlaybackPinch.Status = .missing
  enum Feedback: Equatable {
    case holding(Float)
    case paused, playing
  }
  private(set) var feedback: Feedback?
  private(set) var ticket: UUID?
  private(set) var active = false
  private(set) var notice = ""
  private(set) var viewIntent: RingGesture.Intent = .missing
  private(set) var toolIntent: RingGesture.Intent = .missing

  func request() {
    guard ticket == nil else { return }
    notice = ""
    ticket = UUID()
  }

  func enable(_ id: UUID) -> Bool {
    guard ticket == id, !active else { return false }
    active = true
    reset()
    return true
  }

  func end(_ reason: String) {
    ticket = nil
    active = false
    notice = reason
    reset()
  }

  func reset() {
    left.lose()
    right.lose()
    playback.lose()
    flashUntil = 0
    if playbackStatus != .missing { playbackStatus = .missing }
    if feedback != nil { feedback = nil }
    publish(.missing, .missing)
  }

  private func publish(_ a: RingGesture.Intent, _ b: RingGesture.Intent) {
    if viewIntent != a { viewIntent = a }
    if toolIntent != b { toolIntent = b }
  }

  func receive(
    _ side: RingGesture.Side, _ sample: RingFingerSample?, eye: simd_float4x4,
    state: RingProjection, now: Double
  ) {
    guard state.acceptsHandInput else {
      reset()
      return
    }
    if side == .left {
      guard let sample else {
        left.lose()
        return
      }
      let basis = state.demo == nil ? state.interiorEye : state.demo?.baseline
      left.receive(sample, at: now, eye: eye, walkBasis: basis, hand: state.sceneHand)
    } else if let demo = state.demo {
      guard let sample, !demo.ring.done, !demo.scrubbing else {
        playback.lose()
        return
      }
      playback.receive(sample, at: now, paused: demo.paused)
    } else {
      guard let sample else {
        right.lose()
        return
      }
      right.receive(sample, at: now, eye: eye, hand: state.sceneHand)
    }
  }

  private func controlPlayback(_ demo: RingAssemblyDemo, now: Double) {
    if demo.ring.done || demo.scrubbing {
      playback.lose()
      flashUntil = 0
    } else if playback.take(at: now, paused: demo.paused) {
      demo.toggle()
      flashUntil = now + 0.78
    }
    if playbackStatus != playback.status { playbackStatus = playback.status }
    let next: Feedback?
    if case .holding(let progress) = playback.status {
      next = .holding(progress)
      flashUntil = 0
    } else if now < flashUntil {
      next = demo.paused ? .paused : .playing
    } else {
      next = nil
    }
    if feedback != next { feedback = next }
  }

  func tick(_ state: RingProjection, now: Double, seconds: Double) {
    guard state.acceptsHandInput, seconds.isFinite,
      seconds > 0, seconds <= RingGesture.maximumAge, now.isFinite
    else {
      reset()
      return
    }
    let dt = min(0.05, seconds)
    let move = left.take(at: now)
    if let demo = state.demo {
      controlPlayback(demo, now: now)
    } else {
      controlPractice(state, now: now, dt: dt)
    }
    switch move {
    case .travel(let v):
      if v.x != 0 || v.z != 0 {
        state.walk(.translate([v.x, v.z]), seconds: dt, fromHands: true)
      }
      if v.y != 0 { state.walk(.height(v.y), seconds: dt, fromHands: true) }
    case .orbit(let amount):
      state.walk(.orbit(amount), seconds: dt, fromHands: true)
    default:
      if state.viewHint != nil { state.viewHint = nil }
    }
    publish(move, state.demo == nil ? right.output : .missing)
  }

  private func controlPractice(_ state: RingProjection, now: Double, dt: Double) {
    let tool = right.take(at: now)
    var keys: Set<RingHand.Jog> = []
    var gain: Float = 1
    if case .jog(let jog, let rate) = tool {
      keys.insert(jog)
      gain = rate
    }
    if tool == .handoff, state.sceneHand.canAct {
      state.sceneHand.operateOffline()
    }
    if !keys.isEmpty || state.sceneHand.animating {
      var next = state.sceneHand
      next.control(dt, buttons: &keys, fine: state.manualFine, gain: gain)
      if next != state.sceneHand { state.sceneHand = next }
      if case .jog(let jog, _) = tool, !keys.contains(jog) { right.atLimit(jog) }
    }
  }
}
