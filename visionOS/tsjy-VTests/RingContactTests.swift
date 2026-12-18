import Foundation
import Testing
import simd

@testable import tsjy_V

struct RingContactTests {
  typealias H = RingHand
  typealias R = RingSession
  func go(_ h: inout H, _ j: H.Jog, n: Int = 600, stopAtSlow: Bool = false) {
    var keys: Set<H.Jog> = [j]
    for _ in 0..<n {
      h.control(0.05, buttons: &keys, fine: false)
      if keys.isEmpty || stopAtSlow && h.automaticFine { return }
    }
  }
  func idle(_ h: inout H, seconds: Double) {
    var keys = Set<H.Jog>()
    for _ in 0..<Int(ceil(seconds / 0.05)) { h.control(0.05, buttons: &keys, fine: false) }
  }
  func grab(_ h: inout H) {
    h.assist = true
    go(&h, .retract)
    go(&h, .forward)
    go(&h, .extend)
    #expect(h.aligned && h.canAct)
    h.operateOffline()
    idle(&h, seconds: 0.5)
  }

  @Test func proximitySurvivesReleaseAndManualFineDoesNotClear() throws {
    var h = H()
    go(&h, .forward, stopAtSlow: true)
    let amber = try #require(h.proximity)
    #expect(h.automaticFine && !amber.intersecting && amber.gap <= 0.16)
    let p = h.actual
    idle(&h, seconds: 0.6)
    #expect(h.actual == p && h.proximity == amber)
    go(&h, .forward, n: 1)
    #expect(abs(h.x - p.x - 0.009) < 0.0002)
    go(&h, .forward)
    let red = try #require(h.proximity)
    #expect(red.blocked && red.gap < 0.001)
    #expect(RingClearance.scan(h, h.actual, solid: true).gap > -0.00003)
    let stuck = h.actual
    idle(&h, seconds: 0.3)
    go(&h, .forward)
    #expect(h.proximity?.blocked == true && simd_distance(h.actual, stuck) < 0.0002)
    go(&h, .back, n: 2)
    #expect(h.proximity?.blocked == true && h.x < stuck.x)
    // The pads first slide tangentially along the lining. Measure actual clearance.
    for _ in 0..<64 where (h.proximity?.gap ?? 1) < 0.17 { go(&h, .back, n: 1) }
    #expect(h.automaticFine && h.proximity?.blocked == false && h.proximity!.gap > 0.16)
    go(&h, .back, n: 12)
    #expect(h.proximity == nil)
    let before = h.x
    var keys: Set<H.Jog> = [.back]
    h.control(0.05, buttons: &keys, fine: true)
    #expect(abs(before - h.x - 0.009) < 0.0001)
    h.control(0.05, buttons: &keys, fine: false)
    #expect(abs(before - h.x - 0.113) < 0.0002)
  }

  @Test func dragCannotSkipRailOrSeatAndIsolatedToolIgnoresHiddenCart() throws {
    var h = H()
    for _ in 0..<90 { h.dragControlled(towards: [12, h.reach, 0], seconds: 1, fine: false) }
    #expect(h.x < 1.1 && h.proximity?.blocked == true)
    let x = h.x
    h.dragControlled(towards: [-30, h.reach, 0], seconds: 1, fine: false)
    #expect(h.x < x && x - h.x < 0.012)
    var free = H()
    for _ in 0..<60 {
      free.dragControlled(towards: [12, free.reach, 0], seconds: 0.06, fine: false, isolated: true)
    }
    #expect(free.x == H.farEnd && free.proximity == nil)
    var key = H(key: true)
    grab(&key)
    go(&key, .extend)
    #expect(key.proximity?.blocked == true && key.reach <= H.pickupReach + 0.0001)
    go(&key, .retract)
    idle(&key, seconds: 1.2)
    for _ in 0..<50 { key.dragControlled(towards: [0, 0, 0], seconds: 0.06, fine: false) }
    #expect(abs(key.x) < 0.001)
    go(&key, .extend)
    #expect(key.proximity?.blocked == true && key.proximity?.fromPanel == true)
    #expect(key.proximity?.object == "已装 A1" && !key.canAct)
    go(&key, .retract)
    #expect(key.proximity == nil)
  }

  @Test func trolleyHoldsForParkedToolAndRestartsAfterSeparation() {
    var h = H()
    grab(&h)
    go(&h, .retract)
    idle(&h, seconds: 1.2)
    go(&h, .back)
    go(&h, .extend)
    go(&h, .forward)
    h.operateOffline()
    idle(&h, seconds: 1.2)
    #expect(h.phase == .empty)
    go(&h, .retract)
    go(&h, .forward)
    go(&h, .extend)
    h.operateOffline()
    idle(&h, seconds: 5)
    #expect(h.cartWaiting && h.phase == .supplying && h.proximity?.blocked == true)
    let x = h.cartX
    idle(&h, seconds: 0.2)
    #expect(abs(x - h.cartX) < 0.0002)
    go(&h, .retract)
    idle(&h, seconds: 1)
    #expect(h.atCart && !h.cartWaiting && h.cartX == R.feed)
  }

  @Test func loadedRotationStopsAtSaddleAndGuardrailInBothDirections() throws {
    for direction in [H.Jog.cw, .ccw] {
      var h = H()
      grab(&h)
      go(&h, direction)
      #expect(h.proximity?.object == "小车托座" && h.proximity?.blocked == true)
      #expect(abs(h.angle) < 0.01)
      go(&h, .retract)
      idle(&h, seconds: 1.2)
      go(&h, direction, stopAtSlow: true)
      #expect(h.automaticFine && h.proximity?.blocked == false)
      let before = h.angle
      go(&h, direction, n: 1)
      #expect(abs(abs(h.angle - before) - 0.35) < 0.001)
      go(&h, direction)
      let hit = try #require(h.proximity)
      #expect(hit.blocked && hit.object == "平台护栏" && hit.fromPanel)
      #expect(abs(h.angle) < 45 && abs(h.angle) > 20)
      #expect(RingClearance.scan(h, h.actual, solid: true).gap > -0.00003)
      h.pause(true)
      idle(&h, seconds: 0.3)
      #expect(h.proximity == hit)
      h.pause(false)
      let escape: H.Jog = direction == .cw ? .ccw : .cw
      go(&h, escape, n: 18)
      let yellow = try #require(h.proximity)
      #expect(!yellow.blocked && h.automaticFine && yellow.gap > 0.05 && yellow.gap < 0.22)
      go(&h, escape, n: 15)
      #expect(h.proximity == nil)
    }
  }

  @Test func guardedAssemblyCompletesBothOrders() throws {
    for reverse in [false, true] {
      var h = H()
      for i in 0..<10 {
        if reverse { h.choose(try #require(h.ring.legal.first)) }
        if i > 0 {
          h.operateOffline()
          idle(&h, seconds: 4.1)
        }
        grab(&h)
        try #require(h.attached)
        go(&h, .retract)
        idle(&h, seconds: 1.2)
        go(&h, .back)
        if h.ring.selected != 0 {
          go(&h, (h.ring.isKey ? reverse : h.ring.roll < 0) ? .cw : .ccw)
        }
        go(&h, .extend)
        go(&h, .forward)
        try #require(h.aligned && h.canAct)
        h.operateOffline()
        idle(&h, seconds: 1.1)
        #expect(h.ring.seats.count == i + 1)
        go(&h, .retract)
        go(&h, .back)
        for _ in 0..<48 where abs(h.angle) > 0.0001 {
          h.dragControlled(towards: [h.x, h.reach, 0], seconds: 0.06, fine: false)
        }
      }
      #expect(h.ring.done && h.ring.seats.last == R.key)
    }
  }
}
