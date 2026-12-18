import Foundation
import RealityKit
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingPlatformTests {
  typealias R = RingSession
  typealias V = SIMD3<Float>

  private func space() -> RingProjection {
    let s = RingProjection()
    s.stage = .ready
    s.experience = .interior
    return s
  }

  @Test func standingOnEitherSideAndLookingOverTheRail() throws {
    let s = space()
    #expect(s.station == .gallery && s.observer == RingWalk(.gallery))
    for side in [RingStation.gallery, .rightGallery] {
      s.setStation(side)
      let observer = s.observer
      s.beginDemo()
      let d = try #require(s.demo)
      #expect(d.platform == side && d.showAlignment && d.viewpoint == .guided)
      for time in [0.0, 7, 14, 15, 20.9, 37] {
        d.seek(time)
        let view = d.view
        let p = view.position
        #expect(p.x > 1.324 && p.x < 11.756)
        #expect(abs(p.y - (-1.5915 + 1.65)) < 0.0001)
        #expect(abs(p.z) > 3.454 && abs(p.z) < 3.91)
        #expect((p.z > 0) == (side == .gallery))
        #expect(abs(view.forward.y) < 0.00001)
        #expect(s.walkLimits.clearance(p) > 0)
        let point = RingRegistration.xyz(d.ring.transforms()["Segment"]! * R.bore) / R.scale
        let crossing = (abs(p.z) - 3.411) / abs(p.z - point.z)
        let atRail = p.y + crossing * (point.y - p.y)
        #expect(atRail > -0.431 + 0.043)
        #expect(simd_dot(point - p, view.forward) > 1)
        #expect(s.pose.visible("Gallery") && s.pose.visible("Balcony"))
      }
      s.endDemo()
      #expect(s.observer == observer)
    }
    s.setStation(.track)
    s.finish()
    #expect(s.observer == RingWalk(.gallery))
  }

  @Test func platformChoicePinsThroughScrubbingAndWalkingAndSurvivesHandChanges() throws {
    let s = space()
    s.beginDemo()
    let d = try #require(s.demo)
    d.pause()
    let drill = s.sceneHand
    for side in [RingStation.gallery, .rightGallery] {
      s.setStation(side)
      let v = d.view
      #expect(v == RingWalk(side))
      for time in [0.0, 21.1, 283.0, 479.1, 490] {
        d.seek(time)
        #expect(d.view == v && d.paused && !s.pose.face && d.foreground.isEmpty)
        #expect(s.pose.visible("Gallery") && s.pose.visible("Balcony"))
      }
      d.seek(19.8)
      let reading = RingDemoAlignment(d.ring)
      d.showAlignment = false
      s.requestHands()
      s.startHands(try #require(s.gestures.ticket))
      #expect(s.handsActive && d.paused && !d.showAlignment && d.view == v)
      d.showAlignment = true
      s.usePanel()
      s.walk(.translate([0, 1]), seconds: 0.05)
      #expect(d.viewpoint == .free && d.view != v && d.showAlignment)
      #expect(RingDemoAlignment(d.ring).current == reading.current)
      s.selectDemoView(.guided)
      #expect(d.view == v && d.paused && s.sceneHand == drill)
    }
  }

  @Test func currentHoleFollowsOnlyTheMovingPieceFromRollersToSeat() throws {
    var t = RingDemoTimeline()
    for order in 0..<R.total {
      for time in [
        0.0, 1.9, 4.8, 6.6, 9.3, 12.2, 14.7, 17.6, 21.5, 22.4, 23.7, 28.8, 32.7, 35.1, 37.4, 38.5,
        42, 48.9,
      ] {
        t.seek(Double(order) * R.cycle + time)
        let ring = t.ring
        let reading = RingDemoAlignment(ring)
        let m = try #require(ring.transforms()["Segment"])
        let expected = RingRegistration.xyz(m * R.bore) / R.scale
        let a = reading.current.z * .pi / 180
        let reconstructed = V(
          reading.current.x, -reading.current.y * cos(a), -reading.current.y * sin(a))
        #expect(simd_distance(expected, reconstructed) < 0.00002)
        #expect(reading.target == V(0, 5.4, R.centres[ring.selected]))
        let goal = RingRegistration.xyz(R.at(ring.roll) * R.bore) / R.scale
        #expect(abs(reading.distance - simd_distance(expected, goal)) < 0.0001)
        if time == 0 {
          #expect(abs(reading.current.x - R.inlet) < 0.0001)
        }
        if time >= R.seat {
          #expect(reading.distance < 0.0001 && reading.delta == .zero)
        }
      }
    }
  }

  @Test func pickupGapTracksARBeforeLockAndKeepsFinalGoal() throws {
    let s = space()
    s.beginDemo()
    let d = try #require(s.demo)
    d.seek(441)
    #expect(s.pose.visible("SegmentK"))
    let target = V(0, 5.4, 180)
    for t in [17.5, 19.5, 20.9, 21.4] {
      d.seek(441 + t)
      let sample = RingDemoAlignment(d.ring)
      let guide = try #require(RingGuide(s.pose))
      let distance = try #require(sample.pickupGap)
      #expect(abs(distance - guide.length / R.scale) < 0.0001)
      #expect(sample.target == target)
      #expect(simd_distance(sample.current, [2.35, 3.48, 0]) < 0.0001)
    }
    d.seek(463.1)
    #expect((RingDemoAlignment(d.ring).pickupGap ?? 1) < 0.0001)
    d.seek(473.2)
    let turning = RingDemoAlignment(d.ring)
    let guide = try #require(RingGuide(s.pose))
    #expect(turning.pickupGap == nil && turning.target == target)
    #expect(abs(turning.distance - guide.length / R.scale) < 0.0001)
  }

  @Test func crownNeverWrapsOrFollowsTheReturningEmptyClamp() {
    var t = RingDemoTimeline()
    for time in [475.1, 477, 478, 479.5, 482, 487, 490] {
      t.seek(time)
      let display = RingDemoAlignment(t.ring)
      #expect(
        display.target.z == 180 && abs(display.current.z - 180) < 0.001 && display.delta.z == 0)
      if time >= 479.5 { #expect(display.delta == .zero && display.distance < 0.0001) }
    }
    t.seek(228.7)
    let side = RingDemoAlignment(t.ring)
    #expect(abs(side.delta.z - 21) < 0.001)
    t.seek(0)
    #expect(t.ring.code == "A1" && RingDemoAlignment(t.ring).target == V(0, 5.4, 0))
  }
}
