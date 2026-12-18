import Foundation
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingSenseTests {
  typealias Pad = RingSensePad
  typealias R = RingRegistration
  typealias V = SIMD3<Float>

  private func space() -> RingProjection {
    let s = RingProjection()
    s.stage = .ready
    s.experience = .interior
    s.setStation(.center)
    frame(s)
    return s
  }

  private func frame(
    _ s: RingProjection, left: Pad = Pad(), right: Pad = Pad(), dt: Double = 0.05
  ) {
    s.sense.receive(left: left, right: right, seconds: dt, in: s)
  }

  @Test func spatialGamepadIsOptionalAndHandsNeverDependOnOrder() {
    let info = Bundle.main.infoDictionary
    let profiles = info?["GCSupportedGameControllers"] as? [[String: String]]
    #expect(info?["GCSupportsControllerUserInteraction"] as? Bool == true)
    #expect(profiles?.contains(["ProfileName": "SpatialGamepad"]) == true)
    #expect(info?["GCRequiresControllerUserInteraction"] as? Bool != true)
    #expect(RingSense.side(lower: "square.circle", upper: "triangle.circle") == .left)
    #expect(RingSense.side(lower: "xmark.circle", upper: "circle.circle") == .right)
    #expect(RingSense.side(lower: nil, upper: "triangle.circle") == .left)
    #expect(RingSense.side(lower: "xmark.circle", upper: nil) == .right)
    #expect(RingSense.side(lower: "a.circle", upper: "b.circle") == .unspecified)
    #expect(Pad.read(nil).neutral)
  }

  @Test func gameControllerMetadataDoesNotRequireAccessoryTracking() {
    #expect(RingSense.side(lower: nil, upper: nil, vendor: "PS VR2 Sense (L)") == .left)
    #expect(RingSense.side(lower: nil, upper: nil, vendor: "PS VR2 Sense (R)") == .right)
    #expect(RingSense.side(lower: "square.fill", upper: nil) == .left)
    #expect(RingSense.side(lower: nil, upper: "circle.circle.fill") == .right)
    #expect(RingSense.side(lower: "xmark.circle", upper: "triangle") == .unspecified)
    #expect(RingSense.side(lower: "square", upper: nil, vendor: "Sense (R)") == .unspecified)
    #expect(RingSense.side(lower: nil, upper: nil) == .unspecified)
  }

  @Test func simultaneousAxesStayHorizontalAndReleaseStops() {
    let s = space()
    let first = s.observer
    let hand = s.sceneHand
    s.showWalk = false
    #expect(!s.canWalk && s.canUseSense)
    frame(s, left: Pad(stick: [0, 1], upper: true), right: Pad(stick: [0.6, 0.8]))
    let moved = s.observer
    #expect(s.sense.leftPad.axis == [0, 1] && s.sense.leftPad.upper)
    #expect(s.sense.rightPad.axis.x > 0 && s.sense.rightPad.axis.y > 0)
    let delta = moved.position - first.position
    #expect(simd_distance(delta, V(-0.0725, 0.0522, 0)) < 0.0001)
    #expect(moved.angle > 0 && moved.pitch > 0)
    frame(s, left: Pad(lower: true, upper: true))
    #expect(s.observer == moved)
    frame(s, left: Pad(stick: [1, 0], lower: true))
    let after = s.observer
    #expect(simd_distance(after.position, first.position + first.forward * 0.0725 + moved.right * 0.0725) < 0.0001)
    frame(s)
    frame(s, left: Pad(stick: [0.10, -0.10]), right: Pad(stick: [.nan, 1]))
    #expect(s.sense.leftPad == Pad() && s.sense.rightPad == Pad())
    #expect(s.observer == after && s.sceneHand == hand)
    #expect(abs(simd_length(Pad(stick: [1, 1]).axis) - 1) < 0.0001)
    #expect(Pad(stick: [0.5, 0]).axis.x > 0 && Pad(stick: [0.5, 0]).axis.x < 0.5)
  }

  @Test func pitchUsesEyePivotAndBaselineEvenWhenLookingSideways() {
    let s = space()
    let origin = V(0.7, 1.6, -0.4)
    let base = R.shift(origin) * R.rotate(37, [0, 1, 0])
    var eye = base
    s.eye = { eye }
    s.resetView()
    frame(s)
    let before = s.observer.position
    for _ in 0..<12 { frame(s, right: Pad(stick: [1, 0])) }
    for _ in 0..<32 { frame(s, right: Pad(stick: [0, 1])) }
    let tilted = s.observer
    #expect(abs(tilted.pitch - 25 * .pi / 180) < 0.0001)
    #expect(tilted.position == before)
    let m = s.displayPlacement.transform
    let sight = simd_normalize(R.xyz(m.inverse * -base.columns.2))
    let up = V(0, 1, 0)
    #expect(simd_distance(sight, tilted.forward * cos(tilted.pitch) + up * sin(tilted.pitch)) < 0.0001)
    #expect(simd_distance(R.point(m, before * RingSession.scale), origin) < 0.0001)
    let lean = origin + V(0.12, 0.04, -0.08)
    eye = R.shift(lean) * R.rotate(-21, [0, 1, 0])
    let actual = s.eyePosition
    frame(s, right: Pad(stick: [-1, 0]))
    #expect(simd_distance(actual, s.eyePosition) < 0.0001)
    frame(s, right: Pad(upper: true))
    #expect(s.observer.pitch == 0)
    #expect(abs(simd_dot(s.observer.right, s.walkLimits.yoke - s.observer.position)) < 0.0001)
    frame(s)
    s.sense.pitchEnabled = false
    let level = s.observer
    frame(s, right: Pad(stick: [0, -1]))
    #expect(s.observer == level)
  }

  @Test func demoCanBeObservedWhilePausedAndAutomaticCutsCanResume() throws {
    let s = space()
    let practice = s.sceneHand
    s.beginDemo()
    let demo = try #require(s.demo)
    demo.seek(20)
    frame(s)
    frame(s, left: Pad(stick: [0.1, 0]), right: Pad(stick: [0, 0.1]))
    #expect(demo.viewpoint == .guided && demo.playing)
    let start = demo.view
    for _ in 0..<3 {
      frame(s, left: Pad(stick: [0, 1]), right: Pad(stick: [-1, 0], lower: true))
    }
    #expect(demo.paused && demo.viewpoint == .free && demo.view != start)
    #expect(demo.timeline.elapsed == 20 && demo.view.angle < start.angle)
    frame(s)
    frame(s, right: Pad(lower: true))
    #expect(demo.playing)
    demo.tick(0.05)
    #expect(demo.timeline.elapsed > 20 && demo.viewpoint == .free)
    frame(s, right: Pad(click: true))
    #expect(demo.viewpoint == .guided && demo.playing)
    frame(s)
    demo.scrub(true)
    frame(s, right: Pad(lower: true))
    demo.scrub(false)
    frame(s, right: Pad(lower: true))
    #expect(!demo.paused)
    frame(s)
    demo.seek(RingDemoTimeline.duration)
    frame(s, right: Pad(lower: true))
    #expect(demo.timeline.elapsed == 0 && demo.playing)
    s.endDemo()
    let guide = s.guide
    frame(s, right: Pad(lower: true))
    #expect(s.guide == guide && s.sense.waiting)
    frame(s)
    frame(s, right: Pad(lower: true))
    frame(s, right: Pad(lower: true))
    #expect(s.guide != guide && s.sceneHand == practice)
  }

  @Test func hotPlugStallAndHandPriorityRequireNeutral() throws {
    let s = space()
    let initial = s.observer
    let move = Pad(stick: [0, 1])
    s.sense.invalidate()
    frame(s, left: move, right: Pad(click: true))
    #expect(s.sense.waiting && s.observer == initial)
    frame(s)
    #expect(!s.sense.waiting)
    frame(s, left: move, dt: 0.5)
    frame(s, left: move)
    #expect(s.observer == initial)
    frame(s)
    s.requestHands()
    frame(s, left: move)
    s.startHands(try #require(s.gestures.ticket))
    frame(s, left: move)
    #expect(!s.canUseSense && s.observer == initial)
    s.usePanel()
    frame(s, left: move)
    #expect(s.observer == initial)
    frame(s)
    s.sense.enabled = false
    frame(s, left: move)
    #expect(!s.canUseSense && s.canWalk && s.observer == initial)
    s.sense.enabled = true
    frame(s)
    frame(s, left: move)
    #expect(s.observer != initial)
    s.sense.invalidate()
    #expect(s.sense.leftPad == Pad() && s.sense.rightPad == Pad())
    s.experience = .scene
    let old = s.observer
    let guide = s.guide
    frame(s, left: move, right: Pad(lower: true))
    #expect(s.observer == old && s.guide == guide && !s.canUseSense)
    s.finish()
    #expect(!s.canUseSense && !s.sense.connected && !s.sense.waiting)
  }

  @Test func gripsPanelShortcutAndBoundariesRespectExercise() {
    let s = space()
    let hand = s.sceneHand
    let start = s.observer.position
    for _ in 0..<20 { frame(s, left: Pad(stick: [0, 1], grip: true)) }
    #expect(abs(simd_distance(start, s.observer.position) - 0.28) < 0.0001 && !s.slowWalk)
    for _ in 0..<3 { frame(s, left: Pad(click: true)) }
    #expect(!s.showWalk)
    frame(s)
    frame(s, left: Pad(click: true))
    #expect(s.showWalk)
    frame(s, right: Pad(upper: true))
    frame(s)
    let orbit = s.observer
    let yoke = s.walkLimits.yoke
    for _ in 0..<10 { frame(s, right: Pad(stick: [1, 0], grip: true)) }
    #expect(s.observer.position.z < orbit.position.z)
    #expect(abs(simd_distance(yoke, s.observer.position) - simd_distance(yoke, orbit.position)) < 0.001)
    frame(s, right: Pad(upper: true, grip: true))
    #expect(s.observer == RingWalk(.center) && !s.freeView)
    frame(s)
    for _ in 0..<120 { frame(s, left: Pad(upper: true), right: Pad(stick: [1, 0])) }
    #expect(s.walkLimits.clearance(s.observer.position) >= -0.0001)
    #expect(s.viewHint?.contains("边界") == true)
    #expect(s.sceneHand == hand)
  }
}
