import RealityKit
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingSenseClampTests {
  typealias Pad = RingSensePad
  private let r3 = Pad(click: true)
  private let forward = Pad(stick: [0, 1])
  private let back = Pad(stick: [0, -1])
  private let retract = Pad(stick: [0, 1], grip: true)
  private let extend = Pad(stick: [0, -1], grip: true)
  private let clockwise = Pad(stick: [1, 0])
  private let counter = Pad(stick: [-1, 0])
  private let confirm = Pad(lower: true)
  private let assist = Pad(upper: true, grip: true)

  private func frame(
    _ state: RingProjection, _ right: Pad = Pad(), left: Pad = Pad(), count: Int = 1,
    dt: Double = 0.05
  ) {
    for _ in 0..<count {
      state.sense.receive(left: left, right: right, seconds: dt, in: state)
    }
  }

  private func practice() -> RingProjection {
    let s = RingProjection()
    s.stage = .ready
    s.experience = .interior
    s.setStation(.center)
    frame(s)
    frame(s, r3)
    frame(s)
    return s
  }

  private func push(_ s: RingProjection, _ pad: Pad) {
    for _ in 0..<600 {
      frame(s, pad)
      if s.sense.clamp?.intent == .stopped { break }
    }
    frame(s)
  }

  private func handoff(_ s: RingProjection) {
    frame(s, confirm, count: 16)
    frame(s)
    for _ in 0..<110 where s.sceneHand.animating { frame(s) }
  }

  private func align(_ s: RingProjection) {
    push(s, retract)
    push(s, forward)
    push(s, extend)
  }

  @Test func completeTenSegmentsAndKeyUsingOnlyControllerFrames() throws {
    let s = practice()
    let motor = RingHapticRecorder()
    s.sense.haptics.connect(left: nil, right: motor)
    try #require(s.controllingClamp && !s.sceneHand.assist)
    frame(s, assist)
    frame(s)
    try #require(s.sceneHand.assist)
    for i in 0..<RingSession.total {
      if i > 0 {
        try #require(s.sceneHand.phase == .empty && s.sceneHand.canAct)
        handoff(s)
        if abs(s.sceneHand.angle) > 0.0001 {
          push(s, s.sceneHand.angle > 0 ? clockwise : counter)
        }
      }
      try #require(s.sceneHand.phase == .pickup)
      align(s)
      try #require(s.sceneHand.canAct && s.sceneHand.aligned)
      handoff(s)
      try #require(s.sceneHand.attached)
      push(s, retract)
      frame(s, count: 25)
      push(s, back)
      if s.sceneHand.ring.selected != 0 {
        push(s, s.sceneHand.ring.roll < 0 ? clockwise : counter)
      }
      push(s, extend)
      push(s, forward)
      try #require(s.sceneHand.aligned && s.sceneHand.canAct)
      handoff(s)
      try #require(s.sceneHand.ring.seats.count == i + 1)
      push(s, retract)
      push(s, back)
    }
    #expect(s.sceneHand.ring.done && s.sceneHand.ring.seats.last == RingSession.key)
    #expect(s.controllingClamp && s.demo == nil)
    let piece: [RingHapticCue] = [.approach, .aligned, .grabbed, .aligned]
    #expect(motor.cues == (0..<RingSession.total).flatMap { _ in piece })
  }

  @Test func feedbackWaitsForTrueLockEvenWhenSwitchingToLookAround() throws {
    let s = practice()
    let r = RingHapticRecorder()
    let l = RingHapticRecorder()
    s.sense.haptics.connect(left: l, right: r)
    frame(s, assist)
    frame(s)
    frame(s, confirm, count: 18)
    frame(s)
    #expect(r.cues.isEmpty)
    align(s)
    try #require(s.sceneHand.canAct)
    frame(s, count: 30)
    #expect(r.cues == [.approach, .aligned])
    frame(s, confirm, count: 13)
    #expect(s.sceneHand.phase == .locking && !r.cues.contains(.grabbed))
    frame(s, r3)
    frame(s, count: 36)
    #expect(!s.controllingClamp && s.sceneHand.attached)
    #expect(r.cues == [.approach, .aligned, .grabbed] && l.cues.isEmpty)
  }

  @Test func realCollisionVibratesBothHandsOnceUntilRetreat() throws {
    let s = practice()
    let r = RingHapticRecorder()
    let l = RingHapticRecorder()
    s.sense.haptics.connect(left: l, right: r)
    frame(s)
    push(s, forward)
    try #require(s.sceneHand.proximity?.blocked == true)
    frame(s, forward, count: 15)
    frame(s)
    frame(s, back)
    #expect(s.sceneHand.proximity?.blocked == true)
    #expect(l.cues == [.collision] && r.cues.last == .collision)
    // Backward travel initially slides along the lining, with zero change in clearance.
    for _ in 0..<64 where s.sceneHand.proximity?.blocked == true { frame(s, back) }
    try #require(s.sceneHand.proximity?.blocked != true)
    frame(s)
    push(s, forward)
    #expect(l.cues == [.collision, .collision])
    #expect(r.cues.filter { $0 == .collision }.count == 2)
  }

  @Test func rightStickSwitchNeverSteersAndJogsTogether() {
    let s = practice()
    let a = s.observer
    let pose = s.sceneHand
    let console = RingPanelMount()
    let walk = RingPanelMount(navigation: true)
    console.refresh(s)
    walk.refresh(s)
    #expect(!s.canDrag && !s.canWalk && !console.root.isEnabled && !walk.root.isEnabled)
    frame(s, forward, left: forward, count: 3)
    #expect(s.sceneHand.x > pose.x && s.sceneHand.angle == pose.angle)
    #expect(s.observer.position != a.position && s.observer.pitch == 0)
    let moved = s.sceneHand
    let position = s.observer.position
    frame(s, Pad(stick: [1, 0], click: true), left: forward, count: 4)
    #expect(!s.controllingClamp && s.sense.waitingForRight)
    #expect(s.observer.position != position && s.observer.angle == a.angle)
    frame(s, clockwise)
    #expect(s.observer.angle == a.angle)
    frame(s)
    frame(s, clockwise)
    #expect(s.observer.angle > a.angle && s.sceneHand == moved)
    let angle = s.observer.angle
    frame(s, Pad(stick: [-1, 0], click: true), left: Pad(upper: true))
    frame(s, counter, left: Pad(upper: true))
    #expect(s.observer.position.y > a.position.y && s.observer.angle == angle)
    #expect(s.sceneHand == moved && s.controllingClamp)
    frame(s)
    frame(s, counter)
    #expect(s.sceneHand.angle > 0 && s.observer.angle == angle)
    frame(s, r3)
    frame(s)
    console.refresh(s)
    walk.refresh(s)
    #expect(s.controllerPractice && !s.controllingClamp)
    #expect(!console.root.isEnabled && !walk.root.isEnabled)
    frame(s, left: Pad(click: true))
    console.refresh(s)
    walk.refresh(s)
    #expect(s.canDrag && s.canWalk && console.root.isEnabled && walk.root.isEnabled)
  }

  @Test func axisIsolationProportionalJogPauseAndCollisionRetreat() throws {
    let s = practice()
    let start = s.sceneHand
    frame(s, Pad(stick: [0.8, 0.8]))
    #expect(s.sceneHand == start)
    frame(s)
    frame(s, retract, left: Pad(grip: true))
    let stepped = s.sceneHand
    #expect(abs(start.reach - stepped.reach - 0.009) < 0.0001)
    frame(s, forward, count: 3)
    #expect(s.sceneHand == stepped)
    frame(s)
    frame(s, Pad(stick: [0, 0.55]))
    #expect(s.sceneHand.x > start.x && s.sceneHand.x < start.x + 0.104)
    frame(s, Pad(upper: true), count: 8)
    let paused = s.sceneHand
    frame(s)
    frame(s, retract, left: forward)
    #expect(paused.paused && s.sceneHand == paused)
    frame(s)
    frame(s, Pad(upper: true))
    frame(s)
    #expect(!s.sceneHand.paused)
    push(s, forward)
    let red = try #require(s.sceneHand.proximity)
    #expect(red.blocked && s.sceneHand.automaticFine)
    let blocked = s.sceneHand.actual
    frame(s, forward, count: 5)
    #expect(simd_distance(s.sceneHand.actual, blocked) < 0.0001)
    frame(s)
    frame(s, back)
    #expect(s.sceneHand.x < blocked.x && s.sceneHand.proximity?.blocked == true)
    #expect(RingClearance.scan(s.sceneHand, s.sceneHand.actual, solid: true).gap > -0.00003)
  }

  @Test func handoffRequiresFreshStationaryHoldAndCannotRepeat() throws {
    let s = practice()
    frame(s, confirm, count: 20)
    #expect(s.sceneHand.phase == .pickup && s.sense.clamp?.intent == .unavailable)
    frame(s)
    frame(s, assist)
    frame(s)
    align(s)
    try #require(s.sceneHand.canAct)
    let cue = RingHandCue()
    frame(s, confirm, count: 8)
    cue.update(s)
    #expect(cue.root.isEnabled && cue.root.children.filter(\.isEnabled).count > 4)
    frame(s, Pad(stick: [0, 1], lower: true))
    frame(s, confirm, count: 16)
    #expect(s.sceneHand.phase == .pickup)
    frame(s)
    frame(s, confirm, count: 8)
    frame(s, confirm, dt: 0.4)
    frame(s, confirm, count: 15)
    #expect(s.sense.waiting && s.sceneHand.phase == .pickup)
    frame(s)
    frame(s, confirm, count: 12)
    #expect(s.sceneHand.phase == .pickup)
    frame(s, confirm)
    #expect(s.sceneHand.phase == .locking)
    frame(s, confirm, count: 4)
    #expect(s.sceneHand.phase == .locking)
    frame(s, confirm, count: 25)
    #expect(s.sceneHand.phase == .carrying && s.sceneHand.ring.seats.isEmpty)
    frame(s)
    frame(s, confirm, count: 14)
    #expect(s.sceneHand.attached && s.sceneHand.ring.seats.isEmpty)
  }

  @Test func disconnectHandAndDemoTransitionsDropPendingCommands() throws {
    let s = practice()
    frame(s, assist)
    frame(s)
    align(s)
    try #require(s.sceneHand.canAct)
    frame(s, confirm, count: 10)
    let snapshot = s.sceneHand
    s.sense.invalidate()
    frame(s, confirm, count: 15)
    #expect(!s.controllingClamp && s.sceneHand == snapshot && s.guide)
    frame(s)
    frame(s, r3)
    frame(s)
    frame(s, confirm, count: 10)
    s.beginDemo()
    frame(s)
    frame(s, r3)
    #expect(!s.controllingClamp && s.demo?.viewpoint == .guided && s.sceneHand == snapshot)
    s.endDemo()
    frame(s)
    frame(s, r3)
    frame(s)
    frame(s, confirm, count: 10)
    s.requestHands()
    frame(s, confirm, count: 15)
    s.usePanel()
    #expect(!s.controllingClamp && s.sense.clamp == nil && s.sceneHand == snapshot)
    frame(s)
    frame(s, r3)
    frame(s)
    s.recall()
    #expect(!s.controllingClamp && s.canWalk && s.sceneHand == snapshot)
    s.finish()
    #expect(s.sense.clamp == nil && !s.canUseSense)
  }

  @Test func unassistedGrabKeepsOneClockWhileLookingAround() throws {
    let s = practice()
    let r = RingHapticRecorder()
    s.sense.haptics.connect(left: nil, right: r)
    let target = s.sceneHand.target
    try #require(!s.sceneHand.assist)
    push(s, retract)
    for _ in 0..<300 where s.sceneHand.x < target.x - 0.005 {
      frame(s, forward, left: Pad(grip: target.x - s.sceneHand.x < 0.13))
    }
    frame(s)
    for _ in 0..<150 where s.sceneHand.reach < target.y - 0.005 {
      frame(s, extend, left: Pad(grip: target.y - s.sceneHand.reach < 0.13))
    }
    frame(s)
    try #require(s.sceneHand.canAct)
    frame(s, confirm, count: 7)
    frame(s, r3)
    frame(s)
    #expect(s.sceneHand.phase == .pickup && !s.controllingClamp)
    frame(s, r3)
    frame(s)
    frame(s, confirm, count: 13)
    try #require(s.sceneHand.phase == .locking)
    let pose = s.sceneHand.actual
    frame(s, r3)
    frame(s)
    frame(s, clockwise, count: 3)
    #expect(s.sceneHand.phase == .locking && s.observer.angle > 0)
    frame(s, clockwise, count: 3)
    #expect(s.sceneHand.attached && s.sceneHand.actual == pose)
    frame(s)
    frame(s, r3)
    frame(s)
    #expect(s.controllingClamp && s.sceneHand.attached)
    #expect(r.cues == [.approach, .aligned, .grabbed])
  }
}
