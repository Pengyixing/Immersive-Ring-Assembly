import Foundation
import RealityKit
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingWalkTests {
  typealias V = SIMD3<Float>
  typealias R = RingRegistration

  private func rig(_ station: RingStation = .track) -> RingProjection {
    let state = RingProjection()
    state.stage = .ready
    state.experience = .interior
    state.setStation(station)
    return state
  }

  @Test func moveAndTurnInMetresWithNoPresetOrGestureDependence() {
    let s = rig(.center)
    let first = s.observer
    for _ in 0..<20 { s.walk(.translate([0, 1]), seconds: 0.05) }
    #expect(simd_distance(s.observer.position, first.position + V(-1.45, 0, 0)) < 0.0001)
    let p = s.observer.position
    for _ in 0..<50 { s.walk(.yaw(1), seconds: 0.05) }
    #expect(s.observer.position == p)
    #expect(simd_distance(s.observer.forward, V(0, 0, -1)) < 0.0001)
    s.slowWalk = true
    for _ in 0..<20 { s.walk(.translate([1, 1]), seconds: 0.05) }
    let delta = s.observer.position - p
    #expect(abs(simd_length(delta) - 0.28) < 0.0001 && delta.z < 0 && delta.x > 0)
    s.walk(.height(1), seconds: 5)
    #expect(abs(s.observer.position.y - p.y - 0.05 * 0.28 * 0.72) < 0.0001)
    #expect(s.freeView)
    s.setStation(.center)
    #expect(!s.freeView && first == s.observer)
    for station in RingStation.allCases {
      s.setStation(station)
      #expect(s.observer.isAvailable(near: s.hand))
    }
  }

  @Test func orbitPreservesHeightRadiusAndIndependentClampPose() {
    let s = rig(.center)
    s.hand.pause(true)
    let initial = s.hand
    let target = RingWalk.yoke(initial)
    let start = s.observer.position
    s.faceYoke()
    for _ in 0..<32 { s.walk(.orbit(1), seconds: 0.05) }
    let current = s.observer
    #expect(current.position.z < -2 && current.position.y == start.y)
    #expect(abs(simd_distance(current.position, target) - simd_distance(start, target)) < 0.0001)
    #expect(abs(simd_dot(current.right, target - current.position)) < 0.0001)
    for _ in 0..<32 { s.walk(.orbit(-1), seconds: 0.05) }
    #expect(simd_distance(s.observer.position, start) < 0.0001 && s.hand == initial)
    s.walk(.yaw(-1), seconds: 0.05)
    s.walk(.yaw(-1), seconds: 0.05)
    s.walk(.orbit(1), seconds: 0.05)
    #expect(simd_distance(s.observer.position, start) < 0.0001)
  }

  @Test func turningUsesTrackedEyesWithoutChasingControlGlances() {
    let s = rig(.center)
    let origin = V(-1.30, 1.69, 2.17)
    var eye = R.shift(origin) * R.rotate(35, [0, 1, 0])
    s.eye = { eye }
    s.resetView()
    let old = s.displayPlacement.transform
    let moved = origin + V(-0.34, 0.11, 0.25)
    eye = R.shift(moved) * R.rotate(-41, [0, 1, 0]) * R.rotate(20, [1, 0, 0])
    let inside = R.point(old.inverse, moved) / RingSession.scale
    #expect(simd_distance(s.eyePosition, inside) < 0.0001)
    s.walk(.yaw(-1), seconds: 0.05)
    #expect(simd_distance(s.observer.position, inside) < 0.0001)
    let new = s.displayPlacement.transform
    #expect(simd_distance(R.point(new, inside * RingSession.scale), moved) < 0.0001)
    let up = R.xyz(new.columns.1) * RingSession.scale
    #expect(simd_distance(up, V(0, 1, 0)) < 0.0001)
    let heading = s.observer.forward
    s.walk(.translate([0, 1]), seconds: 0.05)
    #expect(simd_distance(s.observer.position, inside + heading * 0.0725) < 0.0001)
    let pose = s.observer
    s.resetView()
    #expect(pose == s.observer)
    #expect(
      simd_distance(R.point(s.displayPlacement.transform, pose.position * RingSession.scale), moved)
        < 0.0001)
  }

  @Test func movingDuringJogKeepsContactsProgressAndSavedViewIndependent() throws {
    let s = rig()
    s.saveView()
    let initial = try #require(s.bookmark)
    var keys: Set<RingHand.Jog> = [.forward]
    var other = keys
    var control = s.hand
    for _ in 0..<100 {
      s.hand.control(0.05, buttons: &keys, fine: false)
      control.control(0.05, buttons: &other, fine: false)
      s.walk(.translate([0.42, 0.05]), seconds: 0.04)
      #expect(control == s.hand)
    }
    #expect(control.proximity?.blocked == true)
    #expect(s.observer != initial && s.bookmark == initial)
    s.restoreView()
    #expect(s.observer == initial && s.hand == control)
    s.experience = .scene
    let retained = s.observer
    s.walk(.translate([1, 0]), seconds: 0.04)
    #expect(s.observer == retained)
    s.experience = .clamp
    s.walk(.height(1), seconds: 0.04)
    #expect(s.observer == retained && s.sceneHand == control)
    s.experience = .interior
    s.showWalk = false
    s.walk(.yaw(1), seconds: 0.04)
    #expect(s.observer == retained)
    s.finish()
    #expect(s.bookmark == nil && !s.canWalk && !s.freeView)
  }

  @Test func constraintsStopClippingAndPermitBackingAway() {
    let s = rig(.center)
    for _ in 0..<150 { s.walk(.height(1), seconds: 0.05) }
    #expect(s.observer.position.y < 4.53 && s.observer.position.y > 4.50 && s.viewHint != nil)
    s.walk(.height(-1), seconds: 0.05)
    #expect(s.viewHint == nil && s.observer.position.y < 4.5)
    s.setStation(.center)
    // The parked spreader crosses this line of sight. Rise above it to reach the rear.
    for _ in 0..<80 { s.walk(.translate([0, -1]), seconds: 0.05) }
    #expect(abs(s.observer.position.x - (RingSession.bay - 0.93)) < 0.005 && s.viewHint != nil)
    for _ in 0..<15 { s.walk(.height(1), seconds: 0.05) }
    for _ in 0..<220 { s.walk(.translate([0, -1]), seconds: 0.05) }
    #expect(s.observer.position.x < 20.91 && s.observer.position.x > 20.88)
    let end = s.observer
    s.walk(.translate([.nan, 0]), seconds: 0.05)
    s.walk(.height(1), seconds: .infinity)
    #expect(s.observer == end)
    s.walk(.translate([0, 1]), seconds: 0.05)
    #expect(s.observer.position.x < end.position.x)
    s.setStation(.center)
    for _ in 0..<18 { s.walk(.height(-1), seconds: 0.05) }
    for _ in 0..<180 { s.walk(.translate([0, 1]), seconds: 0.05) }
    #expect(s.viewHint != nil && s.observer.position.x < -4.04 && s.observer.position.x >= -4.05)
    #expect(s.hand.proximity == nil)
  }

  @Test func changedYokeBlocksRecallWithoutTeleportingOrMovingEquipment() {
    let s = rig(.center)
    for _ in 0..<27 { s.walk(.height(-1), seconds: 0.05) }
    for _ in 0..<62 { s.walk(.translate([0, 1]), seconds: 0.05) }
    #expect(s.observer.isAvailable(near: s.hand))
    s.saveView()
    s.setStation(.track)
    let outside = s.observer
    s.hand.assist = true
    for key in [RingHand.Jog.retract, .forward] {
      var keys: Set<RingHand.Jog> = [key]
      for _ in 0..<100 where !keys.isEmpty { s.hand.control(0.05, buttons: &keys, fine: false) }
    }
    let moved = s.hand
    s.restoreView()
    #expect(s.observer == outside && s.viewHint?.contains("占用") == true && s.hand == moved)
    for _ in 0..<140 { s.walk(.translate([0, 1]), seconds: 0.05) }
    #expect(s.observer.position.x >= moved.x + 0.87 && s.viewHint != nil)
    s.walk(.translate([0, -1]), seconds: 0.05)
    #expect(s.viewHint == nil)
  }

  @Test func navigationPanelAndDriveAreIndependentOfEachOtherAndOfSceneMotion() async throws {
    let s = rig()
    let eye = R.shift(V(0, 1.64, 0))
    s.eye = { eye }
    s.resetView()
    let left = RingPanelMount(navigation: true)
    let right = RingPanelMount()
    let director = RingDirector()
    let interior = RingInterior()
    let model = try await Entity(
      contentsOf: #require(Bundle.main.url(forResource: "RingSite", withExtension: "usdz")))
    try director.prepareProjection(model)
    func draw() {
      director.project(s, to: model)
      interior.update(site: model, state: s)
      left.refresh(s)
      right.refresh(s)
    }
    draw()
    let rightInitial = right.root.position
    #expect(left.root.position.x < 0 && rightInitial.x > 0)
    #expect(left.root.findEntity(named: "WalkHandle") != nil)
    left.move([0.08, -0.07, 0.09], eye: eye)
    left.finishDrag()
    let leftMoved = left.root.position
    let axis = try #require(model.findEntity(named: "Clamp"))
    let oldClamp = axis.transform
    let oldModel = model.transform
    s.walk(.translate([1, 0]), seconds: 0.05)
    s.walk(.yaw(-1), seconds: 0.05)
    draw()
    #expect(left.root.position == leftMoved && right.root.position == rightInitial)
    #expect(model.transform != oldModel && axis.transform == oldClamp)
    #expect(
      interior.root.position == model.position && interior.root.orientation == model.orientation)
    s.showWalk = false
    draw()
    #expect(!left.root.isEnabled && right.root.isEnabled)
    s.showWalk = true
    s.recall(-1)
    draw()
    #expect(left.root.position.x > 0 && right.root.position.x < 0)
    s.experience = .scene
    draw()
    #expect(!left.root.isEnabled && !interior.root.isEnabled)
  }
}
