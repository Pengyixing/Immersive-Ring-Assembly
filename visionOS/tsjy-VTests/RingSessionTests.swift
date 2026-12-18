import Foundation
import RealityKit
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingSessionTests {
  @Test func projectEvidence() throws {
    let p = try #require(RingProfile.current)
    #expect(p.count == 10 && p.raw > 1_000_000)
    let bytes = try #require(RingSurvey.bundled)
    let dots = RingSurvey.points(bytes, fit: .reference, context: true)
    #expect(dots.count == 60000)
    #expect(dots.filter(\.context).count > 1000)
    #expect(!dots.filter(\.context).contains { $0.p.x > -0.036 && $0.p.x < 0.036 })
    #expect(RingSurvey.points(bytes.dropLast(), fit: .reference).isEmpty)
    // The public fixture excludes the side view with a site worker.
    #expect(Bundle.main.url(forResource: "RingWalk", withExtension: "jpg") == nil)
    for key in ["Pano", "Close", "Face", "Track"] {
      #expect(Bundle.main.url(forResource: "Ring" + key, withExtension: "jpg") != nil)
    }
  }
  private func sample(_ base: RingSession, _ t: Double) -> RingSession {
    var s = base
    for _ in 0...10 {
      guard !s.done && s.time < t - 1e-8 && s.seats.count == base.seats.count else { break }
      s.advance(t - s.time)
    }
    return s
  }
  @Test func allRoutesCloseWithKeyLast() {
    func walk(_ s: RingSession) -> Int {
      if s.done { return s.seats.last == 5 && Set(s.seats).count == 10 ? 1 : 0 }
      var result = 0
      for i in s.legal {
        var r = s
        r.choose(i)
        if r.seats.count < 7 && r.panel != "SegmentA" { return 0 }
        if r.isKey && (!r.seats.contains(4) || !r.seats.contains(6) || r.seats.count != 9) {
          return 0
        }
        let next = sample(r, 49)
        if next.seats.last != i || next.seats.count != s.seats.count + 1 { return 0 }
        result += walk(next)
      }
      return result
    }
    #expect(walk(RingSession()) == 40)
    #expect(abs((0..<10).reduce(Float(0)) { $0 + RingSession.span($1) } - 360) < 0.001)
    for i in 0..<10 {
      let j = (i + 1) % 10
      let space = (RingSession.centres[j] - RingSession.centres[i] + 360).truncatingRemainder(
        dividingBy: 360)
      #expect(abs(space - (RingSession.span(i) + RingSession.span(j)) / 2) < 0.001)
    }
  }
  @Test func undoAndHandedNeighbors() {
    var r = RingSession()
    r.advance(.infinity)
    r.advance(-2)
    r.choose(5)
    #expect(r.time == 0 && r.selected == 0)
    for _ in 0..<7 { r = sample(r, 49) }
    #expect(Set(r.legal) == [4, 6])
    r.choose(4)
    r.advance(0.1)
    r.choose(6)
    #expect(r.panel == "SegmentBP")
    r.undo()
    r.choose(6)
    #expect(r.panel == "SegmentBN")
    var k = RingSession.keyStart
    #expect(k.legal == [5] && k.isKey)
    k = sample(k, 49)
    #expect(k.done && k.filled.count == 10)
    k.undo()
    #expect(k == RingSession.keyStart)
    k.undo()
    #expect(!k.isKey && k.seats.count == 8 && k.time == 0)
  }
  @Test func onePanelPerCycleAndNoStepJumps() throws {
    let p = try #require(RingProfile.current)
    #expect(!p.groups.contains("Bin") && !p.groups.contains(where: { $0.hasPrefix("Fork") }))
    var r = RingSession()
    for code in ["A1", "A2", "A3", "A4", "A5", "A6", "A7", "B1", "B2", "K"] {
      #expect(r.code == code)
      for t in [
        0.0, 1, 3, 4.65, 8.7, 11.5, 13.5, 17.4, 21.8, 22.4, 24, 26.9, 30.2, 32, 34, 36.2, 37.3,
        38.4, 40.3, 45, 48.999,
      ] {
        let s = sample(r, t)
        let pose = RingPose(session: s)
        let active = RingSession.panels.filter { pose.visible($0) }
        if t == 0 || t >= 40.3 { #expect(active.isEmpty) } else { #expect(active == [s.panel]) }
        #expect(s.filled.count + active.count <= s.seats.count + 1)
        let m = s.transforms()
        let a = m["Segment"]!
        let v = a.columns.3 / RingSession.scale
        if t == 1 { #expect(v.x > 10.7 && v.x < 13.62) }
        if t == 3 { #expect(abs(v.x - 10.7) < 0.0001) }
        if t >= 4.65 && t < 11.5 {
          #expect(abs(v.x - 10.70 - m["Bridge"]!.columns.3.x / RingSession.scale) < 0.0001)
        }
        if t >= 11.5 && t <= 22.4 {
          #expect(abs(v.y - 1.92) < 0.0001)
          #expect(abs(v.x - 7.40 - m["Trolley"]!.columns.3.x / RingSession.scale) < 0.0001)
        }
        if t == 21.8 || t == 38.4 { #expect(s.displacement() < 0.0001) }
        if t >= 22.4 && t <= 40.3 {
          let b = m["Clamp"]! * RingSession.move(-2.05)
          for c in 0...3 { #expect(simd_distance(a[c], b[c]) < 1e-5) }
        }
        if t == 24 { #expect(v.y > 2.77 && v.x > 2.34) }
        if t >= 26.9 { #expect(abs(m["Trolley"]!.columns.3.x) < 1e-6) }
        if t >= 30.2 && t <= 36.2 { #expect(abs(v.x + 2.05) < 0.0001) }
        if t == 37.3 && r.isKey { #expect(v.x < 0 && v.x > -2.05 && a[1].y < -0.9999) }
        if t >= 38.4 {
          let target = RingSession.at(s.roll)
          for c in 0...3 { #expect(simd_distance(a[c], target[c]) < 1e-5) }
        }
        if t >= 40.3 {
          #expect(
            abs(m["Shoe" + String(s.selected)]!.columns.3.x / RingSession.scale - 2.3425) < 0.0001)
        }
      }
      for t in [4.65, 11.5, 22.4, 40.3] {
        let a = sample(r, t - 0.0001).transforms()["Segment"]!
        let b = sample(r, t + 0.0001).transforms()["Segment"]!
        for c in 0...3 { #expect(simd_distance(a[c], b[c]) < 1e-5) }
      }
      let end = sample(r, 48.99999).transforms()
      r = sample(r, 49)
      let start = r.transforms()
      for k in end.keys where k != "Segment" {
        for c in 0...3 { #expect(simd_distance(end[k]![c], start[k]![c]) < 1e-4) }
      }
    }
    #expect(r.done)
  }
  @Test func recoversHeadingAndRejectsMissingFeatures() throws {
    let bytes = try #require(RingSurvey.bundled)
    var partial = Data(bytes.prefix(24000 * 9))
    let p = try #require(RingBearing.candidate(partial))
    #expect(abs(p.yaw - RingFit.reference.yaw) < 0.001)
    partial.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
      for i in 0..<24000 {
        let x = raw.loadUnaligned(fromByteOffset: i * 9, as: Int16.self)
        let z = raw.loadUnaligned(fromByteOffset: i * 9 + 4, as: Int16.self)
        raw.storeBytes(of: z, toByteOffset: i * 9, as: Int16.self)
        raw.storeBytes(of: -x, toByteOffset: i * 9 + 4, as: Int16.self)
      }
    }
    let q = try #require(RingBearing.candidate(partial))
    #expect(abs(q.yaw - p.yaw - 90) < 0.001)
    #expect(RingBearing.candidate(Data(repeating: 0, count: 216000)) == nil)
    #expect(RingBearing.candidate(bytes.prefix(2200)) == nil)
    let a = RingSurvey.points(bytes, fit: p, limit: 300)
    let b = RingSurvey.points(partial, fit: q, limit: 300)
    for i in a.indices { #expect(simd_distance(a[i].p, b[i].p) < 0.00001) }
  }
}

extension RingSessionTests {
  @Test func realityKitRig() async throws {
    let url = try #require(Bundle.main.url(forResource: "RingSite", withExtension: "usdz"))
    let rig = try await Entity(contentsOf: url)
    let director = RingDirector()
    try director.prepare(rig)
    let space = BoundingBox(min: [-0.4, -0.4, -0.38], max: [0.4, 0.4, 0.38])
    var pose = RingPose()
    director.apply(pose, to: rig, space: space)
    #expect(rig.findEntity(named: "Reserve_1") == nil && rig.findEntity(named: "Bin") == nil)
    let templates = try RingSession.panels.map { k in try #require(rig.findEntity(named: k)) }
    let slot = try #require(rig.findEntity(named: "Slot_5"))
    for _ in 0..<10 {
      let s = pose.session
      pose.session = sample(s, 3)
      director.apply(pose, to: rig, space: space)
      let active = templates.filter { $0.isEnabled }
      #expect(active.map { $0.name } == [s.panel])
      let panel = try #require(active.first)
      #expect(abs(panel.position.x / RingSession.scale - 10.7) < 0.001)
      pose.session = sample(s, 17.4)
      director.apply(pose, to: rig, space: space)
      #expect(abs(panel.position.x / RingSession.scale - 2.35) < 0.001)
      #expect(!slot.isEnabled)
      pose.session = sample(s, 49)
      director.apply(pose, to: rig, space: space)
      #expect(templates.allSatisfy { !$0.isEnabled })
    }
    #expect(slot.isEnabled && pose.session.done)
    for i in 0..<10 {
      let seated = try #require(rig.findEntity(named: "Slot_" + String(i)))
      #expect(seated.isEnabled && seated.children.first?.name == RingSession.mesh(i))
    }
  }
}
