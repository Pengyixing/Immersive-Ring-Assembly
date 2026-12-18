import Foundation
import RealityKit
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingDemoGestureTests {
  typealias V = SIMD3<Float>
  private let eye = matrix_identity_float4x4

  private func space() -> RingProjection {
    let s = RingProjection()
    s.stage = .ready
    s.experience = .interior
    s.eye = { matrix_identity_float4x4 }
    return s
  }

  private func tour() throws -> (RingProjection, RingAssemblyDemo) {
    let s = space()
    s.sceneHand.pause(true)
    s.beginDemo()
    s.requestHands()
    let ticket = try #require(s.gestures.ticket)
    s.startHands(ticket)
    return (s, try #require(s.demo))
  }

  private func sample(
    _ t: Double, _ palm: V = .zero, middle: Float = 0.01,
    ring: Float = 0.075, index: Float = 0.08
  ) -> RingFingerSample {
    .init(time: t, palm: palm, index: index, middle: middle, ring: ring)
  }

  private func send(
    _ s: RingProjection, _ t: Double, _ left: RingFingerSample?, _ right: RingFingerSample?
  ) {
    s.gestures.receive(.left, left, eye: eye, state: s, now: t)
    s.gestures.receive(.right, right, eye: eye, state: s, now: t)
    s.gestures.tick(s, now: t, seconds: 0.05)
  }

  @Test func simultaneousTravelPauseOrbitAndResumeLeaveExerciseUnchanged() throws {
    let (s, d) = try tour()
    let drill = s.sceneHand
    let observer = s.observer
    #expect(s.handsActive && s.acceptsHandInput && !s.canWalk && !s.canDrag)
    d.seek(21)
    let start = d.view
    let opened = sample(0, middle: 0.08)
    send(s, 0, opened, opened)
    for i in 1...11 {
      let t = Double(i) * 0.05
      send(s, t, sample(t, i == 1 ? .zero : [0.08, 0.065, -0.07]), sample(t))
      if i == 6 {
        guard case .holding = s.gestures.feedback else {
          Issue.record("No hold feedback")
          return
        }
        #expect(d.playing)
      }
      d.tick(0.05)
    }
    #expect(d.viewpoint == .free && d.view != start)
    #expect(d.paused && s.gestures.feedback == .paused)
    let here = d.view
    let frozen = d.timeline.elapsed
    for i in 12...36 {
      let t = Double(i) * 0.05
      let left = sample(
        t, i <= 13 ? .zero : [0.08, 0, 0], middle: 0.08, ring: i == 12 ? 0.075 : 0.01)
      send(s, t, left, sample(t))
      d.tick(0.05)
    }
    #expect(d.view.angle != here.angle && d.timeline.elapsed == frozen)
    #expect(d.paused && s.gestures.feedback == nil && s.gestures.playbackStatus == .release)
    let inspected = d.view
    for i in 37...48 {
      let t = Double(i) * 0.05
      send(s, t, nil, sample(t, middle: i == 37 ? 0.08 : 0.01))
    }
    #expect(d.playing && s.gestures.feedback == .playing && d.view == inspected)
    d.tick(0.05)
    #expect(d.timeline.elapsed > frozen && d.view == inspected)
    #expect(s.gestures.toolIntent == .missing && s.sceneHand == drill && s.observer == observer)
  }

  @Test func rightAlonePreservesGuidedCameraAndIgnoresShortTapsOrOtherFingers() throws {
    let (s, d) = try tour()
    let start = d.view
    for i in 0...70 {
      let t = Double(i) * 0.05
      let r: RingFingerSample
      switch i {
      case 0, 7, 21, 35, 49, 60: r = sample(t, middle: 0.08)
      case 8...20: r = sample(t, index: 0.01)
      case 22...34: r = sample(t, middle: 0.08, ring: 0.01)
      case 36...48: r = sample(t, ring: 0.01)
      case 51...59: r = sample(t, [0.06, 0, 0])
      default: r = sample(t)
      }
      send(s, t, nil, r)
      if i <= 60 { #expect(d.playing) }
    }
    #expect(d.paused && d.viewpoint == .guided && d.view == start)
  }

  @Test func lostOrStaleRightHandAndFrameStallRequireFreshOpen() throws {
    let (s, d) = try tour()
    for i in 0...74 {
      let t = Double(i) * 0.05
      switch i {
      case 0, 18, 36, 54: send(s, t, nil, sample(t, middle: 0.08))
      case 7: send(s, t, nil, nil)
      case 25: send(s, t, nil, sample(t - 0.24))
      case 43: s.gestures.tick(s, now: t, seconds: 0.19)
      case 61: s.gestures.reset()
      default: send(s, t, nil, sample(t))
      }
    }
    #expect(d.playing && s.gestures.playbackStatus == .openFirst && s.gestures.feedback == nil)
  }

  @Test func externalPlaybackChangesScrubAndCompletionCancelPinch() throws {
    let (s, d) = try tour()
    for i in 0...50 {
      let t = Double(i) * 0.05
      if i == 5 { d.pause() }
      if i == 22 { d.scrub(true) }
      if i == 25 { d.scrub(false) }
      if i == 40 { d.seek(490) }
      send(s, t, nil, sample(t, middle: i % 18 == 0 ? 0.08 : 0.01))
      if i >= 5 { #expect(d.paused) }
    }
    #expect(d.ring.done && s.gestures.playbackStatus == .missing && s.gestures.feedback == nil)
    let end = d.view
    for i in 51...64 {
      let t = Double(i) * 0.05
      send(s, t, sample(t, i == 52 ? .zero : [0.09, 0, 0], middle: i == 51 ? 0.08 : 0.01), nil)
    }
    #expect(d.view != end && d.ring.done)
  }

  @Test func activatingFromPracticeClearsHeldJogAndReturningDisarmsBothHands() throws {
    let s = space()
    s.requestHands()
    let id = try #require(s.gestures.ticket)
    s.startHands(id)
    send(s, 0, nil, sample(0, middle: 0.08))
    send(s, 0.05, nil, sample(0.05))
    send(s, 0.1, nil, sample(0.1, [0, 0, -0.09]))
    let original = s.sceneHand
    s.beginDemo(keepHands: true)
    let d = try #require(s.demo)
    #expect(s.handsActive && s.gestures.ticket == id)
    for i in 3...18 {
      let t = Double(i) * 0.05
      send(s, t, nil, sample(t))
    }
    #expect(d.playing && s.gestures.playbackStatus == .openFirst && s.sceneHand == original)
    s.endDemo()
    s.startHands(id)
    #expect(s.inPractice && !s.handsActive && s.canWalk && s.gestures.ticket == nil)
    #expect(s.sceneHand == original && s.gestures.feedback == nil)
  }

  @Test func fallbackAndNewPermissionRequestsKeepViewAndTimeline() throws {
    let (s, d) = try tour()
    d.seek(459.8)
    s.selectDemoView(.joint)
    let here = d.view
    let old = try #require(s.gestures.ticket)
    s.usePanel("未获权限")
    #expect(s.gestures.notice == "未获权限" && s.canWalk)
    s.requestHands()
    let next = try #require(s.gestures.ticket)
    s.startHands(old)
    #expect(!s.handsActive)
    s.startHands(next)
    #expect(s.handsActive && d.view == here && d.playing && d.timeline.elapsed == 459.8)
    s.experience = .scene
    s.startHands(next)
    #expect(s.demo == nil && s.gestures.ticket == nil && !s.handsActive)
  }

  @Test func batchedSamplesEmitOneEventAndCannotUndoPanelPause() {
    for external in [false, true] {
      var g = RingPlaybackPinch()
      g.receive(sample(0, middle: 0.08), at: 0, paused: false)
      for i in 1...12 {
        let t = Double(i) * 0.05
        g.receive(sample(t), at: t, paused: false)
      }
      #expect(g.take(at: 0.61, paused: external) == !external)
      let repeated = g.take(at: 0.62, paused: false)
      #expect(!repeated)
    }
  }
}
