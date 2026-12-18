import Foundation
import RealityKit
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingGestureTests {
  typealias V = SIMD3<Float>
  typealias J = RingHand.Jog
  private let eye = matrix_identity_float4x4

  private func sample(
    _ t: Double, _ p: V = .zero, _ m: Float = 0.01, _ r: Float = 0.075,
    index: Float = 0.08
  ) -> RingFingerSample {
    .init(time: t, palm: p, index: index, middle: m, ring: r)
  }

  private func practice() -> RingProjection {
    let s = RingProjection()
    s.stage = .ready
    s.eye = { matrix_identity_float4x4 }
    s.experience = .interior
    s.setStation(.center)
    s.requestHands()
    s.startHands(s.gestures.ticket!)
    return s
  }

  private func send(
    _ s: RingProjection, _ t: Double, _ left: RingFingerSample?, _ right: RingFingerSample?,
    dt: Double = 0.05
  ) {
    s.gestures.receive(.left, left, eye: eye, state: s, now: t)
    s.gestures.receive(.right, right, eye: eye, state: s, now: t)
    s.gestures.tick(s, now: t, seconds: dt)
  }

  @Test func simultaneousMovementAndIndependentRelease() {
    let s = practice()
    s.showWalk = false
    let start = s.observer
    let pose = s.hand.actual
    send(s, 0, sample(0, .zero, 0.08), sample(0, .zero, 0.08))
    send(s, 0.04, sample(0.04), sample(0.04))
    for i in 2...7 {
      let t = Double(i) * 0.04
      send(s, t, sample(t, [0.10, 0.08, -0.08]), sample(t, [0, 0, -0.09]))
    }
    #expect(s.observer.position.x < start.position.x && s.observer.position.z < start.position.z)
    #expect(s.observer.position.y > start.position.y)
    #expect(s.hand.x > pose.x && s.hand.angle == pose.z && s.hand.reach == pose.y)
    let here = s.observer
    let x = s.hand.x
    send(s, 0.32, sample(0.32, .zero, 0.08), sample(0.32, [0, 0, -0.09]))
    #expect(s.observer == here && s.hand.x > x)
    let grip = s.hand
    send(s, 0.36, sample(0.36), nil)
    send(s, 0.44, sample(0.44, [0.09, 0, 0]), sample(0.44, [0, 0, -0.07]))
    send(s, 0.50, sample(0.50, [0.09, 0, 0]), sample(0.50, [0, 0, -0.10]))
    #expect(s.observer != here && s.hand == grip && s.gestures.toolIntent == .openFirst)
    let stopped = s.observer
    s.gestures.tick(s, now: 0.625, seconds: 0.016)
    #expect(s.observer == stopped && s.gestures.viewIntent == .missing)
  }

  @Test func allSixDirectionsHeadTurnDeadBandAndDominantAxis() {
    for (offset, expected): (V, J) in [
      ([0.12, 0, 0], .cw), ([-0.12, 0, 0], .ccw),
      ([0, 0.12, 0], .retract), ([0, -0.12, 0], .extend), ([0, 0, -0.12], .forward),
      ([0, 0, 0.12], .back),
    ] {
      var g = RingGesture(.right)
      let h = RingHand()
      g.receive(sample(0, .zero, 0.08), at: 0, eye: eye, hand: h)
      g.receive(sample(0.04), at: 0.04, eye: eye, hand: h)
      g.receive(sample(0.11, offset * 0.1), at: 0.11, eye: eye, hand: h)
      #expect(g.take(at: 0.11) == .centred)
      let turned = RingRegistration.rotate(92, [0, 1, 0])
      for n in 1...6 {
        let t = 0.11 + Double(n) * 0.05
        g.receive(sample(t, offset), at: t, eye: turned, hand: h)
      }
      #expect(g.take(at: 0.41) == .jog(expected, 1))
      g.receive(sample(0.45, [0.005, 0, 0]), at: 0.45, eye: turned, hand: h)
      #expect(g.take(at: 0.45) == .centred)
    }
    var g = RingGesture(.right)
    let h = RingHand()
    for (t, x, y) in [
      (0.0, 0.0, 0.0), (0.05, 0, 0), (0.15, 0.08, 0.03), (0.21, 0.07, 0.09), (0.26, 0.07, 0.09),
    ] {
      g.receive(sample(t, [Float(x), Float(y), 0], t == 0 ? 0.08 : 0.01), at: t, eye: eye, hand: h)
    }
    if case .jog(.cw, _) = g.output {} else { Issue.record("Small off-axis drift changed the jog") }
    g.receive(sample(0.3, [0, 0.14, 0]), at: 0.3, eye: eye, hand: h)
    if case .jog(.retract, _) = g.output {} else { Issue.record("Dominant axis did not change") }
  }

  @Test func orbitAndToolAdvanceTogether() {
    let s = practice()
    let start = s.observer
    let h = s.hand
    send(s, 0, sample(0, .zero, 0.08), sample(0, .zero, 0.08))
    send(s, 0.04, sample(0.04, .zero, 0.08, 0.01), sample(0.04))
    for i in 2...15 {
      let t = Double(i) * 0.04
      send(s, t, sample(t, [0.1, 0, 0], 0.08, 0.01), sample(t, [0, 0.07, 0]))
    }
    #expect(s.observer.position.z < start.position.z && s.observer.angle != start.angle)
    #expect(s.hand.reach < h.reach && s.hand.x == h.x && s.hand.angle == 0)
  }

  @Test func ignoreIndexAmbiguousStaleAndOutlierSamples() {
    let h = RingHand()
    for bad in [
      sample(0.04, .zero, 0.012, 0.09, index: 0.008),
      sample(0.04, .zero, 0.011, 0.012), sample(0.04, [.nan, 0, 0]),
      sample(-0.2), sample(3),
    ] {
      var g = RingGesture(.right)
      g.receive(sample(0, .zero, 0.07), at: 0, eye: eye, hand: h)
      g.receive(bad, at: 0.04, eye: eye, hand: h)
      g.receive(sample(0.13, [0.10, 0, 0]), at: 0.13, eye: eye, hand: h)
      #expect(g.output == .openFirst)
    }
    var g = RingGesture(.left)
    g.receive(sample(0, .zero, 0.07), at: 0, eye: eye, hand: h)
    g.receive(sample(0.03), at: 0.03, eye: eye, hand: h)
    g.receive(sample(0.12, [0.40, 0, 0]), at: 0.12, eye: eye, hand: h)
    #expect(g.output == .openFirst)
    g.receive(sample(0.17, .zero, 0.07), at: 0.17, eye: eye, hand: h)
    g.receive(sample(0.21), at: 0.21, eye: eye, hand: h)
    g.receive(
      .init(time: 0.29, palm: [0.10, 0, 0], index: 0.05, middle: nil, ring: 0.08), at: 0.29,
      eye: eye, hand: h)
    #expect(g.output == .openFirst)
  }

  @Test func pendingPermissionPauseAndReturningToPanelCannotReplayInputs() throws {
    let s = RingProjection()
    s.requestHands()
    #expect(s.gestures.ticket == nil)
    s.stage = .ready
    s.experience = .interior
    #expect(!s.handsActive && s.canWalk && s.canDrag)
    s.requestHands()
    let stale = try #require(s.gestures.ticket)
    s.usePanel("denied")
    s.startHands(stale)
    #expect(s.canWalk && s.canDrag && s.gestures.notice == "denied")
    s.requestHands()
    s.startHands(stale)
    #expect(!s.handsActive)
    let id = try #require(s.gestures.ticket)
    s.startHands(id)
    #expect(!s.canWalk && !s.canDrag && s.handsActive)
    let start = s.observer
    s.walk(.height(1), seconds: 0.03)
    #expect(start == s.observer)
    send(s, 0, sample(0, .zero, 0.07), sample(0, .zero, 0.07))
    send(s, 0.04, sample(0.04), sample(0.04))
    send(s, 0.14, sample(0.14, [0.11, 0, 0]), sample(0.14, [0, 0.1, 0]))
    let here = s.observer
    let pose = s.hand.actual
    #expect(start != here && pose.y < RingSession.travel)
    s.hand.pause(true)
    s.gestures.tick(s, now: 0.16, seconds: 0.02)
    s.hand.pause(false)
    for n in 2...5 {
      let t = Double(n) * 0.1
      send(s, t, sample(t, [0.11, 0, 0]), sample(t, [0, 0.1, 0]))
    }
    #expect(s.observer == here && s.hand.actual == pose)
    s.usePanel()
    #expect(s.canWalk && s.canDrag && !s.handsActive && s.gestures.ticket == nil)
    #expect(s.observer == here && s.hand.actual == pose)
    s.requestHands()
    s.startHands(s.gestures.ticket!)
    s.experience = .clamp
    #expect(!s.handsActive && s.gestures.ticket == nil && s.canDrag)
    s.requestHands()
    #expect(s.gestures.ticket == nil)
    s.experience = .interior
    s.requestHands()
    s.startHands(s.gestures.ticket!)
    s.finish()
    #expect(!s.handsActive && s.gestures.ticket == nil)
  }

  @Test func gesturesRespectNearContactAndManualFine() {
    let s = practice()
    send(s, 0, nil, sample(0, .zero, 0.08))
    send(s, 0.05, nil, sample(0.05))
    var amber = false
    for i in 2...140 {
      let t = Double(i) * 0.05
      send(s, t, nil, sample(t, [0, 0, -0.13]))
      if s.hand.automaticFine && s.hand.proximity?.blocked == false { amber = true }
    }
    #expect(amber && s.hand.proximity?.blocked == true)
    #expect(RingClearance.scan(s.hand, s.hand.actual, solid: true).gap > -0.00003)
    let before = s.hand
    send(s, 7.05, nil, sample(7.05, .zero, 0.08))
    #expect(s.hand == before)
    s.usePanel()
    #expect(s.hand == before)
    let fine = practice()
    fine.manualFine = true
    send(fine, 0, nil, sample(0, .zero, 0.08))
    send(fine, 0.05, nil, sample(0.05))
    for i in 2...12 {
      let t = Double(i) * 0.05
      send(fine, t, nil, sample(t, [0, 0.13, 0]))
    }
    let travel = RingSession.travel - fine.hand.reach
    #expect(travel > 0.05 && travel < 0.10)
  }

  @Test func onlyOneSteadyConfirmedHandoffAfterAlignment() {
    var g = RingGesture(.right)
    var h = RingHand()
    func frame(_ t: Double, _ gap: Float = 0.01, _ x: Float = 0) {
      g.receive(sample(t, [x, 0, 0], 0.08, gap), at: t, eye: eye, hand: h)
    }
    frame(0, 0.07)
    frame(0.04)
    #expect(g.output == .notAligned)
    h.assist = true
    for key: J in [.retract, .forward, .extend] {
      var buttons: Set<J> = [key]
      for _ in 0..<400 {
        h.control(0.05, buttons: &buttons, fine: false)
        if buttons.isEmpty { break }
      }
    }
    #expect(h.canAct)
    for i in 2...22 { frame(Double(i) * 0.05) }
    #expect(g.output == .notAligned)
    frame(1.15, 0.08)
    frame(1.20)
    frame(1.25, 0.01, 0.05)
    #expect(g.output == .openFirst)
    frame(1.30, 0.08)
    for i in 27...41 { frame(Double(i) * 0.05) }
    if case .confirm(let fraction) = g.output {
      #expect(fraction < 1)
    } else {
      Issue.record("Early handoff")
    }
    frame(2.10, 0.08)
    #expect(g.take(at: 2.1) == .ready)
    for i in 43...61 { frame(Double(i) * 0.05) }
    #expect(g.take(at: 3.05) == .handoff)
    #expect(g.take(at: 3.06) == .release)
    for i in 62...84 { frame(Double(i) * 0.05) }
    #expect(g.take(at: 4.2) == .release)
  }

  // Every simulation input after setup goes through synthetic palm and finger readings.
  @Test func completeRingThroughHandSamplesIncludingKey() throws {
    let s = practice()
    s.hand.assist = true
    var t = 0.0
    func frame(_ p: V = .zero, m: Float = 0.08, r: Float = 0.08) {
      t += 0.05
      send(s, t, nil, sample(t, p, m, r))
    }
    func push(_ jog: J) {
      let direction: V
      switch jog {
      case .ccw: direction = [-0.13, 0, 0]
      case .cw: direction = [0.13, 0, 0]
      case .forward: direction = [0, 0, -0.13]
      case .back: direction = [0, 0, 0.13]
      case .retract: direction = [0, 0.13, 0]
      case .extend: direction = [0, -0.13, 0]
      }
      frame()
      frame(m: 0.01)
      for i in 1...600 {
        frame(direction, m: 0.01)
        if i >= 2 && s.gestures.toolIntent == .centred { break }
      }
      frame()
    }
    func confirm() {
      frame()
      for _ in 0..<20 { frame(r: 0.01) }
      frame()
      for _ in 0..<100 where s.hand.animating { frame() }
    }
    for i in 0..<RingSession.total {
      if i > 0 {
        try #require(s.hand.phase == .empty && s.hand.canAct)
        confirm()
        if abs(s.hand.angle) > 0.0001 { push(s.hand.angle > 0 ? .cw : .ccw) }
      }
      try #require(s.hand.phase == .pickup)
      push(.retract)
      push(.forward)
      push(.extend)
      try #require(s.hand.canAct)
      confirm()
      try #require(s.hand.attached)
      push(.retract)
      for _ in 0..<24 { frame() }
      push(.back)
      if s.hand.ring.selected != 0 { push(s.hand.ring.roll < 0 ? .cw : .ccw) }
      push(.extend)
      push(.forward)
      try #require(s.hand.canAct && s.hand.aligned)
      confirm()
      try #require(s.hand.ring.seats.count == i + 1)
      push(.retract)
      push(.back)
    }
    #expect(s.hand.ring.done && s.hand.ring.seats.last == RingSession.key)
  }

  @Test func noGazeTargetAndUprightHeadCanStillGripAtCrown() {
    let h = RingHand()
    var g = RingGesture(.right)
    let up = RingRegistration.rotate(90, [1, 0, 0])
    g.receive(sample(0, .zero, 0.08), at: 0, eye: up, hand: h)
    g.receive(sample(0.02), at: 0.02, eye: up, hand: h)
    g.receive(sample(0.12, [0, -0.08, 0]), at: 0.12, eye: up, hand: h)
    if case .jog(.extend, _) = g.output {} else { Issue.record("Lost direction looking up") }
    let s = practice()
    let console = RingPanelMount()
    let walk = RingPanelMount(navigation: true)
    console.refresh(s)
    walk.refresh(s)
    #expect(!walk.root.isEnabled && console.root.isEnabled && console.root.position.x < 0)
    #expect(!s.canDrag)
    s.usePanel()
    console.refresh(s)
    walk.refresh(s)
    #expect(walk.root.isEnabled && console.root.position.x > 0 && s.canDrag)
  }

  @Test func cueAtAlignedBoreShowsProgressAndDisarmsOnDropout() throws {
    let s = practice()
    let cue = RingHandCue()
    cue.update(s)
    #expect(!cue.root.isEnabled)
    s.hand.assist = true
    for key: J in [.retract, .forward, .extend] {
      var buttons: Set<J> = [key]
      for _ in 0..<400 {
        s.hand.control(0.05, buttons: &buttons, fine: false)
        if buttons.isEmpty { break }
      }
    }
    cue.update(s)
    #expect(cue.root.isEnabled)
    let bore = try #require(s.hand.aim?.goal)
    #expect(simd_distance(cue.root.position, bore) < 0.00001)
    #expect(cue.root.children.filter { $0.isEnabled }.count == 4)
    send(s, 0, nil, sample(0, .zero, 0.08))
    for n in 1...10 {
      let t = Double(n) * 0.05
      send(s, t, nil, sample(t, .zero, 0.08, 0.01))
    }
    cue.update(s)
    #expect(cue.root.children.filter { $0.isEnabled }.count > 8)
    #expect(cue.root.children.allSatisfy { $0.components[InputTargetComponent.self] == nil })
    send(s, 0.55, nil, nil)
    cue.update(s)
    #expect(cue.root.children.filter { $0.isEnabled }.count == 4)
    for n in 12...38 {
      let t = Double(n) * 0.05
      send(s, t, nil, sample(t, .zero, 0.08, 0.01))
    }
    #expect(s.hand.atCart && s.hand.canAct && s.gestures.toolIntent == .openFirst)
    s.usePanel()
    cue.update(s)
    #expect(!cue.root.isEnabled)
  }
}
