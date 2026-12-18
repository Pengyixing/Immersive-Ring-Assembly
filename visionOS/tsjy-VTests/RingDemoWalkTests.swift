import Foundation
import RealityKit
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingDemoWalkTests {
  typealias R = RingSession
  typealias V = SIMD3<Float>

  private func space() -> RingProjection {
    let space = RingProjection()
    space.stage = .ready
    space.experience = .interior
    return space
  }

  @Test func heldMovementTakesOverFromLiveFrameAndSurvivesCutsScrubsAndReplay() throws {
    let s = space()
    let base = s.observer
    s.beginDemo()
    let demo = try #require(s.demo)
    #expect(s.canWalk && !s.canDrag && !s.inPractice && !s.handsActive)
    demo.seek(14.62)
    let current = demo.view
    let before = s.viewRevision
    s.walk(.translate([0, 1]), seconds: 0.05)
    let next = demo.view
    #expect(demo.viewpoint == .free && s.viewRevision == before)
    #expect(simd_distance(next.position, current.position + 0.0725 * current.forward) < 0.0001)
    #expect(demo.playing && demo.timeline.elapsed == 14.62 && demo.shade == 0)
    demo.tick(0.09)
    #expect(demo.timeline.elapsed > 14.7 && demo.view == next)
    demo.jump(to: 9)
    demo.seek(9 * R.cycle + 37)
    #expect(demo.view == next && demo.shade == 0)
    demo.pause()
    s.walk(.height(1), seconds: 0.05)
    #expect(demo.view.position.y > next.position.y && demo.paused)
    let stopped = demo.view
    demo.seek(490)
    #expect(demo.view == stopped && demo.ring.done)
    s.walk(.yaw(-1), seconds: 0.05)
    let end = demo.view
    #expect(end.angle != stopped.angle)
    demo.restart()
    #expect(demo.view == end && demo.playing)
    s.selectDemoView(.guided)
    #expect(demo.view == demo.deliveryView)
    demo.seek(15)
    #expect(demo.view != demo.deliveryView)
    s.selectDemoView(.free)
    let held = demo.view
    demo.seek(0)
    #expect(demo.view == held && s.observer == base)
  }

  @Test func recallAndClippingUseTheAnimatedEquipmentNotTheDrill() throws {
    let s = space()
    s.setStation(.crown)
    s.slowWalk = true
    s.saveView()
    let drill = s.observer
    s.showWalk = false
    let pose = s.sceneHand
    s.beginDemo()
    let demo = try #require(s.demo)
    #expect(s.showWalk && !s.slowWalk && s.activeBookmark == nil)
    demo.pause()
    s.setStation(.center)
    for _ in 0..<27 { s.walk(.height(-1), seconds: 0.05) }
    for _ in 0..<62 { s.walk(.translate([0, 1]), seconds: 0.05) }
    s.saveView()
    let stored = try #require(s.activeBookmark)
    s.selectDemoView(.crown)
    let high = demo.view
    demo.seek(21.9)
    #expect(simd_distance(s.walkLimits.yoke, RingWalk.yoke(pose)) > 4)
    #expect(s.walkLimits.clearance(stored.position) < 0)
    s.restoreView()
    #expect(demo.view == high && s.viewHint?.contains("占用") == true)
    demo.seek(0)
    s.restoreView()
    #expect(demo.view == stored && demo.viewpoint == .free)
    s.showWalk = false
    s.walk(.height(-1), seconds: 0.05)
    #expect(demo.view == stored && !s.canWalk)
    s.selectDemoView(.supply)
    #expect(demo.view == RingWalk(.supply))
    s.showWalk = true
    s.endDemo()
    #expect(!s.showWalk && s.slowWalk && s.observer == drill && s.bookmark == drill)
    #expect(s.sceneHand == pose && s.activeBookmark == drill)
  }

  @Test func quickDetailsAimAtCurrentGeometryAndPermitFurtherTravel() throws {
    let s = space()
    s.beginDemo()
    let d = try #require(s.demo)
    d.pause()
    for i in 0..<R.total {
      for phase in [0.0, 8.8, 17.5, 21.95, 24.1, 31.5, 33.4, 36.9, 38.3, 41.7, 45.2] {
        let time = Double(i) * R.cycle + phase
        d.seek(time)
        let before = d.ring
        let clamp = try #require(before.transforms()["Clamp"])
        let yoke = RingRegistration.point(clamp, V(R.home, -RingPull.radius, 0) * R.scale) / R.scale
        #expect(simd_distance(s.walkLimits.yoke, yoke) < 0.0001)
        for option in [RingAssemblyDemo.Viewpoint.head, .joint] {
          s.selectDemoView(option)
          let target = option == .head ? yoke : d.joint
          let view = d.view
          let offset = target - view.position
          #expect(simd_dot(offset, view.forward) > 1 && abs(simd_dot(offset, view.right)) < 0.001)
          #expect(s.walkLimits.clearance(view.position) >= 0)
          #expect(d.ring == before && d.timeline.elapsed == time && d.paused)
          s.walk(.yaw(1), seconds: 0.05)
          #expect(d.view.angle != view.angle && d.viewpoint == .free && d.ring == before)
        }
      }
    }
    d.seek(21.9)
    s.selectDemoView(.head)
    let pickup = d.view
    d.seek(9 * R.cycle + 38)
    #expect(d.view == pickup)
    s.selectDemoView(.head)
    #expect(d.view != pickup && d.view.position.y > 2)
    s.selectDemoView(.joint)
    #expect(d.view.position.y > 2 && abs(d.view.position.z) < 0.01)
  }

  @Test func orbitUsesRenderedYokeAndAccountsForRealHeadTranslation() throws {
    let s = space()
    var eye = RingRegistration.shift([1, 1.5, 0.25])
    s.eye = { eye }
    s.resetView()
    s.beginDemo()
    let demo = try #require(s.demo)
    demo.seek(R.cycle * 4 + 38)
    demo.pause()
    s.selectDemoView(.centre)
    let original = s.displayPlacement.transform
    let moved = V(1.19, 1.63, 0.11)
    eye = RingRegistration.shift(moved) * RingRegistration.rotate(31, [0, 1, 0])
    let expected = RingRegistration.point(original.inverse, moved) / R.scale
    #expect(simd_distance(expected, s.eyePosition) < 0.0001)
    s.faceYoke()
    #expect(simd_distance(expected, demo.view.position) < 0.0001)
    let yoke = s.walkLimits.yoke
    #expect(abs(simd_dot(yoke - expected, demo.view.right)) < 0.0001)
    let before = demo.view
    for _ in 0..<16 { s.walk(.orbit(-1), seconds: 0.05) }
    let after = demo.view
    #expect(simd_distance(after.position, before.position) > 0.3)
    #expect(abs(simd_distance(after.position, yoke) - simd_distance(expected, yoke)) < 0.001)
    #expect(abs(simd_dot(after.right, yoke - after.position)) < 0.001)
    #expect(demo.paused && s.observer == RingWalk(.gallery))
  }

  @Test func bothDemoPanelsRemainSeparateDuringPlaybackAndCanBeRecalled() throws {
    let s = space()
    s.beginDemo()
    let d = try #require(s.demo)
    let left = RingPanelMount(navigation: true)
    let right = RingPanelMount()
    func refresh() {
      left.refresh(s)
      right.refresh(s)
    }
    refresh()
    #expect(left.root.isEnabled && right.root.isEnabled)
    #expect(left.root.position.x < -0.3 && right.root.position.x > 0.3)
    let pos = right.root.position
    left.move([0.12, -0.08, 0], eye: nil)
    left.finishDrag()
    let shifted = left.root.position
    s.selectDemoView(.joint)
    for _ in 0..<42 {
      s.walk(.translate([0.5, 0]), seconds: 0.03)
      d.tick(0.03)
      refresh()
    }
    #expect(d.timeline.elapsed > 2 && d.viewpoint == .free)
    #expect(left.root.position == shifted && right.root.position == pos)
    s.showWalk = false
    refresh()
    #expect(!left.root.isEnabled && right.root.isEnabled)
    s.showWalk = true
    s.recall(s.panelSide)
    refresh()
    #expect(left.root.isEnabled && left.root.position != shifted)
    s.experience = .scene
    refresh()
    #expect(!left.root.isEnabled && s.demo == nil)
  }
}
