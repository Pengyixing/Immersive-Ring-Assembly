import Foundation
import Testing
import simd

@testable import tsjy_V

#if os(visionOS)
  import RealityKit
#endif

@MainActor struct RingHandTests {
  typealias R = RingSession
  typealias H = RingHand
  func hold(_ h: inout H, _ jog: H.Jog) {
    for _ in 0..<260 {
      if !h.jog(jog, seconds: 0.017, fine: false) { return }
    }
    Issue.record("Axis did not stop")
  }
  func pose(_ h: H) -> RingPose {
    var p = RingPose()
    p.session = h.ring
    p.hand = h
    return p
  }
  func checkAttached(_ h: H) throws {
    let m = h.ring.transforms(h)
    let clamp = try #require(m["Clamp"]) * R.move(R.home)
    let cargo = try #require(m["Segment"])
    for i in 0...3 { #expect(simd_distance(cargo[i], clamp[i]) < 0.00001) }
  }
  @Test func noIdleDriftOrInvalidHandoff() throws {
    var h = H()
    let initial = h
    h.tick(10000)
    h.act()
    #expect(h == initial)
    h.jog(.retract, seconds: 0.1, fine: true)
    let moved = h
    #expect(abs(R.travel - h.reach - 0.018) < 0.0001)
    h.tick(300)
    h.jog(.extend, seconds: .nan, fine: false)
    #expect(h == moved)
    h.assist = true
    hold(&h, .retract)
    hold(&h, .forward)
    h.act()
    #expect(h.atCart && !h.canAct)
    hold(&h, .extend)
    #expect(h.canAct && h.delta == .zero)
    h.act()
    h.tick(0.18)
    #expect(h.pin > 0 && h.pin < 1)
    h.pause(true)
    let paused = h
    h.act()
    h.tick(30)
    hold(&h, .retract)
    #expect(h == paused)
    h.pause(false)
    h.tick(1)
    #expect(h.attached && h.pin == 1)
    h.act()
    #expect(h.phase == .carrying)
    h.assist = false
    h.retry()
    #expect(h == initial)
  }

  @Test func manualRingBothDirections() throws {
    for reverse in [false, true] {
      var h = H()
      h.assist = true
      for n in 0..<10 {
        if reverse { h.choose(h.ring.legal.first!) }
        if n > 0 {
          #expect(h.home && h.canAct)
          #expect(!pose(h).visible(h.ring.panel))
          h.act()
          h.tick(1)
          #expect(h.phase == .supplying && h.home)
          for _ in 0..<200 { h.tick(0.023) }
        }
        let slot = h.ring.selected
        #expect(h.atCart && h.ring.seats.count == n)
        #expect(h.ring.isKey == (n == 9))
        #expect(pose(h).previewRole == "Clamp")
        #expect(R.panels.filter { pose(h).visible($0) } == [h.ring.panel])
        hold(&h, .retract)
        hold(&h, .forward)
        hold(&h, .extend)
        let start = try #require(RingGuide(pose(h)))
        #expect(start.length < 0.00001 && h.canAct)
        #expect(RingClearance.evaluate(h) == nil)
        let position = h.ring.transforms(h)["Segment"]!
        h.act()
        h.tick(0.4)
        #expect(h.attached && pose(h).previewRole == h.ring.panel)
        #expect(RingClearance.evaluate(h) == nil)
        #expect(simd_distance(h.ring.transforms(h)["Segment"]![3], position[3]) < 1e-5)
        hold(&h, .retract)
        #expect(h.animating && h.enabled(.back))
        h.tick(1.25)
        #expect(h.cartX == R.dock)
        hold(&h, .back)
        if slot != 0 {
          let dir: H.Jog = (h.ring.isKey ? reverse : h.ring.roll < 0) ? .cw : .ccw
          h.jog(dir, seconds: 0.123, fine: false)
          #expect(abs(h.delta.z) > 0.5 && !h.canAct)
          try checkAttached(h)
          hold(&h, dir)
        }
        #expect(abs(h.delta.z) < 0.001 && h.x == R.home)
        hold(&h, .extend)
        h.jog(.forward, seconds: 0.32, fine: false)
        try checkAttached(h)
        #expect(!h.canAct && h.enabled(.ccw) && h.enabled(.retract))
        h.act()
        #expect(h.attached)
        hold(&h, .forward)
        let end = try #require(RingGuide(pose(h)))
        #expect(end.length < 1e-6 && h.canAct)
        #expect(RingClearance.evaluate(h) == nil)
        let final = h.ring.transforms(h)["Segment"]!
        for i in 0...3 { #expect(simd_distance(final[i], R.at(h.ring.roll)[i]) < 1e-5) }
        h.act()
        h.tick(0.61)
        #expect(h.shoe > 0.99 && h.pin == 1 && h.ring.seats.count == n)
        h.tick(0.5)
        #expect(h.phase == .empty && h.ring.seats.last == slot)
        #expect(RingClearance.evaluate(h) == nil)
        #expect(!pose(h).visible(h.ring.panel) && pose(h).previewMatrix == nil)
        hold(&h, .retract)
        hold(&h, .back)
        if h.angle != 0 { move(&h, h.angle < 0 ? .ccw : .cw, abs(h.angle)) }
      }
      #expect(h.ring.done && h.ring.seats.last == 5 && Set(h.ring.seats).count == 10)
      #expect(!h.canAct)
    }
  }

  @Test func changingSeatAndRecovering() throws {
    var h = H(key: true)
    h.choose(2)
    #expect(h.ring.isKey && h.ring.seats.count == 9)
    hold(&h, .retract)
    move(&h, .cw, 180)
    #expect(abs(h.angle) == 180 && h.enabled(.forward))
    move(&h, .ccw, 180)
    #expect(h.home)
    var p = pose(h)
    p.view(1)
    #expect(p.visible("SegmentK"))
    p.overlay = false
    #expect(RingGuide(p) == nil && p.previewMatrix == nil)
    h.retry()
    #expect(h == H(key: true))
  }

  #if os(visionOS)
    @Test func realityKitManualGhostAndSeat() async throws {
      let url = try #require(Bundle.main.url(forResource: "RingSite", withExtension: "usdz"))
      let model = try await Entity(contentsOf: url)
      let director = RingDirector()
      try director.prepare(model)
      let space = BoundingBox(min: [-0.4, -0.4, -0.38], max: [0.4, 0.4, 0.38])
      var h = H(key: true)
      h.assist = true
      director.apply(pose(h), to: model, space: space)
      let preview = try #require(model.findEntity(named: "ARPreview"))
      let slot = try #require(model.findEntity(named: "Slot_5"))
      #expect(preview.isEnabled && preview.findEntity(named: "Clamp")?.isEnabled == true)
      hold(&h, .retract)
      hold(&h, .forward)
      hold(&h, .extend)
      h.act()
      h.tick(0.5)
      hold(&h, .retract)
      h.tick(2)
      hold(&h, .back)
      hold(&h, .ccw)
      director.apply(pose(h), to: model, space: space)
      #expect(preview.findEntity(named: "SegmentK")?.isEnabled == true)
      #expect(preview.findEntity(named: "Clamp")?.isEnabled == false)
      #expect(!slot.isEnabled)
      hold(&h, .extend)
      hold(&h, .forward)
      h.act()
      h.tick(1.5)
      director.apply(pose(h), to: model, space: space)
      #expect(slot.isEnabled && !preview.isEnabled)
    }
  #endif
}

extension RingHandTests {
  private func move(_ h: inout H, _ j: H.Jog, _ distance: Float) {
    h.jog(j, seconds: Double(distance) / (h.axis(j) == 2 ? 68.0 : 2.08), fine: false)
  }
  private func grab(_ h: inout H) {
    // Move axially first, correct the radius later without any detent.
    move(&h, .forward, R.feed - R.home)
    move(&h, .retract, R.cradle)
    #expect(h.canAct)
    h.act()
    h.tick(0.5)
    #expect(h.attached)
  }
  @Test func noSequenceOrSnap() throws {
    var h = H()
    #expect(!h.assist && h.enabled(.ccw) && h.enabled(.forward))
    move(&h, .forward, 1.8)
    move(&h, .cw, 47)
    move(&h, .retract, 0.32)
    #expect(H.Jog.allCases.allSatisfy { h.enabled($0) })
    let prev = h.actual
    move(&h, .ccw, 360 + 36)
    #expect(abs(h.angle + 11) < 0.001 && h.x == prev.x && h.reach == prev.y)
    move(&h, .ccw, 11)
    move(&h, .forward, 3)
    #expect(h.x > R.feed && !h.canAct && h.reach > H.pickupReach)
    h.act()
    #expect(h.phase == .pickup)
    move(&h, .back, h.x - R.feed + 0.012)
    move(&h, .retract, h.reach - H.pickupReach)
    #expect(h.canAct && h.x != R.feed)
    let before = h
    h.tick(5)
    #expect(h == before)
    h.act()
    #expect(h.handingOver && h.x == R.feed && !h.enabled(.cw))
    h.tick(1)
    move(&h, .ccw, 32)
    move(&h, .back, 0.88)
    move(&h, .extend, 0.5)
    #expect(abs(h.angle - 32) < 0.001 && abs(h.x - 1.47) < 0.001 && h.reach > 1.3)
    try checkAttached(h)
  }
  @Test func proximityIntersectionAndRecovery() throws {
    var h = H()
    #expect(RingClearance.evaluate(h) == nil)
    move(&h, .forward, 2.49)
    let amber = try #require(RingClearance.evaluate(h))
    #expect(!amber.intersecting && amber.gap >= 0 && amber.gap < RingClearance.near)
    move(&h, .forward, 0.31)
    let rail = try #require(RingClearance.evaluate(h))
    #expect(rail.intersecting && rail.object.contains("轨道"))
    move(&h, .forward, 1.60)
    let red = try #require(RingClearance.evaluate(h))
    #expect(red.intersecting && red.object == "待抓管片")
    #expect(!red.escape.isEmpty && red.marker != amber.marker)
    #expect(h.enabled(.ccw) && h.enabled(.back) && h.enabled(.retract))
    hold(&h, .retract)
    #expect(RingClearance.evaluate(h) == nil)
  }
  @Test func carryingHazardsAndKeySeam() throws {
    var h = H(key: true)
    grab(&h)
    move(&h, .extend, 0.16)
    let saddle = try #require(RingClearance.evaluate(h))
    #expect(saddle.fromPanel && saddle.intersecting && saddle.object.contains("小车"))
    hold(&h, .retract)
    move(&h, .back, R.feed)
    h.tick(2)
    hold(&h, .extend)
    let collision = try #require(RingClearance.evaluate(h))
    #expect(collision.fromPanel && collision.intersecting && collision.object == "已装 A1")
    h.act()
    #expect(!h.canAct && h.ring.seats.count == 9)
    move(&h, .ccw, 175)
    #expect(RingClearance.evaluate(h)?.intersecting == true)
    move(&h, .ccw, 8)
    #expect(abs(h.angle + 177) < 0.01 && abs(h.delta.z + 3) < 0.01)
    move(&h, .cw, 3)
    #expect(RingClearance.evaluate(h) == nil && h.canAct)
    h.act()
    h.tick(2)
    #expect(h.ring.done)
  }
  @Test func simultaneousLogisticsAndNonzeroCall() throws {
    var h = H()
    grab(&h)
    hold(&h, .retract)
    move(&h, .back, R.feed)
    h.tick(2)
    hold(&h, .extend)
    h.act()
    h.tick(2)
    #expect(!h.home && h.canAct && h.ring.seats == [0])
    h.act()
    move(&h, .cw, 36)
    h.tick(2)
    #expect(h.phase == .supplying && abs(h.angle + 36) < 0.01)
    h.pause(true)
    let state = h
    h.tick(10)
    hold(&h, .retract)
    #expect(state == h)
    h.pause(false)
    h.tick(4)
    #expect(h.atCart && h.ring.filled == [0])
    h.retry()
    #expect(h.atCart && h.ring.seats == [0] && h.angle == 0)
  }
}

extension RingHandTests {
  @Test func forecastDoesNotMoveOrFreezeHand() throws {
    var h = H()
    move(&h, .forward, 2.20)
    let start = h
    #expect(RingClearance.evaluate(h) == nil)
    var keys: Set<H.Jog> = [.forward]
    let forecast = try #require(RingClearance.evaluate(h, buttons: keys))
    #expect(!forecast.intersecting && forecast.lead > 0 && forecast.lead <= 0.36)
    #expect(start == h && RingClearance.evaluate(h, buttons: [], fine: false) == nil)
    #expect(RingClearance.evaluate(h, buttons: keys, fine: true) == nil)
    h.integrate(forecast.lead, buttons: &keys, fine: false)
    #expect(RingClearance.evaluate(h)?.intersecting == true && keys.contains(.forward))
    keys = [.ccw, .back, .retract]
    let previous = h.actual
    h.integrate(0.05, buttons: &keys, fine: false)
    #expect(h.angle > previous.z && h.x < previous.x && h.reach < previous.y)
  }
}
