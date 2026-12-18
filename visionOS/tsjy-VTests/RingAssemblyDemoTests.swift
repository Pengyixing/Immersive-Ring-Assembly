import Foundation
import RealityKit
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingAssemblyDemoTests {
  typealias R = RingSession
  private func space() -> RingProjection {
    let s = RingProjection()
    s.stage = .ready
    s.experience = .interior
    return s
  }
  @Test func continuousPlaybackAtEverySpeedFinishesWithOnlyTenInstalledPieces() {
    let expected = ["A1", "A2", "A3", "A4", "A5", "A6", "A7", "B1", "B2", "K"]
    #expect(RingDemoTimeline.order == expected)
    for speed in RingAssemblyDemo.rates {
      let player = RingAssemblyDemo(eye: nil)
      player.speed = speed
      var codes = [String]()
      var visited = Set<Int>()
      var clock = 0.0
      for _ in 0..<7000 {
        let r = player.ring
        if r.done { break }
        if codes.last != r.code { codes.append(r.code) }
        visited.insert(10 * r.seats.count + r.phase)
        player.tick(0.087)
        clock += 0.087 * Double(speed)
      }
      #expect(codes == expected && visited.count == 100)
      #expect(player.ring.done && !player.playing && player.ring.seats.last == R.key)
      #expect(player.ring.filled.count == 10 && Set(player.ring.filled).count == 10)
      #expect(abs(clock - RingDemoTimeline.duration) < 0.44)
      #expect(player.shade == 0 && player.timeline.fraction == 1)
      player.toggle()
      #expect(player.playing && player.timeline.elapsed == 0 && player.ring == R())
    }
  }

  @Test func preciseSeekingAcrossCheckpointsAndPausedControls() {
    let p = RingAssemblyDemo(eye: nil)
    p.seek(17.32)
    p.tick(0.095)
    #expect(abs(p.ring.time - 17.51) < 0.0001)
    p.seek(48.95)
    p.tick(0.08)
    #expect(p.ring.code == "A2" && abs(p.ring.time - 0.11) < 0.0001)
    p.pause()
    p.jump(to: 9)
    #expect(!p.playing && p.ring.isKey && p.ring.seats.count == 9)
    p.tick(0.07)
    #expect(p.ring.time == 0)
    p.seek(9 * R.cycle + 37.1)
    #expect(p.timeline.lesson.title == "K 块楔入" && p.ring.owner == "举重钳")
    p.seek(9 * R.cycle + 41.5)
    #expect(p.ring.filled.count == 10 && p.ring.seats.count == 9)
    p.seek(12)
    #expect(p.ring.seats.isEmpty && p.ring.owner == "运片小车")
    p.toggle()
    p.scrub(true)
    p.seek(6 * R.cycle + 19.2)
    let original = p.ring
    p.tick(0.1)
    p.jump(to: -1)
    p.jump(to: 10)
    p.seek(.infinity)
    p.seek(.nan)
    #expect(!p.playing && original == p.ring)
    p.scrub(false)
    p.tick(0.05)
    #expect(p.playing && original != p.ring)
    p.seek(1000)
    #expect(!p.playing && p.ring.done)
    p.jump(to: 3)
    #expect(p.playing && p.ring.seats.count == 3 && p.ring.code == "A4")
    p.seek(-1)
    #expect(p.ring == R())
  }

  @Test func demoDoesNotOverwriteDrillGesturesOrPhysicalRegistration() throws {
    let s = space()
    s.setStation(.crown)
    s.walk(.height(-1), seconds: 0.04)
    s.saveView()
    let previous = s.observer
    let prior = s.insidePlacement.transform
    s.hand = RingHand(key: true)
    s.hand.assist = true
    s.guide = false
    s.manualFine = true
    s.hand.pause(true)
    let before = s.hand
    s.requestHands()
    let id = try #require(s.gestures.ticket)
    s.startHands(id)
    #expect(s.handsActive)
    s.beginDemo()
    let p = try #require(s.demo)
    #expect(s.gestures.ticket == nil)
    s.requestHands()
    let tourTicket = try #require(s.gestures.ticket)
    s.startHands(id)
    #expect(!s.canDrag && s.canWalk && !s.handsActive && tourTicket != id)
    s.usePanel()
    #expect(!s.inPractice && s.pose.hand == nil && s.pose.inside && s.pose.overlay)
    s.walk(.height(1), seconds: 0.05)
    s.setStation(.supply)
    p.seek(490)
    #expect(s.pose.session.done && s.hand == before && s.observer == previous)
    s.endDemo()
    #expect(s.demo == nil && s.canWalk && s.manualFine && !s.guide && s.sceneHand == before)
    #expect(
      s.observer == previous && s.bookmark == previous
        && simd_equal(prior, s.insidePlacement.transform))
    s.beginDemo()
    s.experience = .clamp
    s.beginDemo()
    #expect(s.demo == nil && s.single && s.sceneHand == before)
    s.experience = .scene
    s.beginDemo()
    #expect(s.demo == nil)
    s.experience = .interior
    s.beginDemo()
    s.finish()
    #expect(s.demo == nil && !s.demoOnOpen && s.stage == .closed)
  }
  @Test func guidedCameraCutsAreLevelAndPausingNeverHidesScene() throws {
    let s = space()
    s.beginDemo()
    let player = try #require(s.demo)
    let observer = player.view
    player.seek(RingAssemblyDemo.handoverCut)
    #expect(player.shade > 0.99 && player.view != observer)
    player.pause()
    #expect(player.shade == 0)
    player.toggle()
    player.seek(9 * R.cycle + 37)
    let target = try #require(RingGuide(s.pose)?.end)
    let q = RingRegistration.point(s.insidePlacement.transform, target) - SIMD3<Float>(0, 1.55, 0)
    #expect(q.z < -6 && abs(q.x) < 1 && abs(q.y / q.z) < 0.43)
    let up = RingRegistration.xyz(s.insidePlacement.transform.columns.1)
    #expect(simd_distance(simd_normalize(up), [0, 1, 0]) < 0.00001)
    s.selectDemoView(.track)
    let stationary = player.view
    for t in stride(from: 0.0, through: 490.0, by: 0.9) {
      player.seek(t)
      if player.view != stationary || player.shade != 0 {
        Issue.record("Pinned view changed")
        break
      }
    }
    s.selectDemoView(.guided)
    player.seek(490)
    #expect(player.summary && player.shade == 0 && s.pose.face)
  }

  @Test func stageUsesOneMovingPieceAndOnlySeatedLabels() async throws {
    let site = try await Entity(
      contentsOf: #require(Bundle.main.url(forResource: "RingSite", withExtension: "usdz")))
    let s = space()
    let stage = RingDirector()
    let marks = RingDemoMarks()
    try stage.prepareProjection(site)
    s.beginDemo()
    let p = try #require(s.demo)
    let grip = try #require(site.findEntity(named: "DragYoke"))
    let slots = try (0..<10).map { try #require(site.findEntity(named: "Slot_\($0)")) }
    func render(_ t: Double) {
      p.seek(t)
      stage.project(s, to: site)
      marks.update(p, site: site)
    }
    for i in 0..<R.total {
      let start = Double(i) * R.cycle
      render(start + 7)
      #expect(!grip.isEnabled && p.ring.owner == "上方吊机" && s.pose.previewMatrix == nil)
      #expect(R.panels.filter { s.pose.visible($0) } == [p.ring.panel])
      render(start + 19)
      #expect(
        s.pose.previewRole == "Clamp" && site.findEntity(named: "GripReference")?.isEnabled == true)
      let pickup = try #require(RingGuide(s.pose))
      #expect(pickup.length > 0 && p.ring.owner == "运片小车")
      render(start + 32)
      #expect(p.ring.owner == "举重钳" && s.pose.previewRole == p.ring.panel)
      #expect(site.findEntity(named: "ARPreview")?.isEnabled == true)
      render(start + R.seat - 0.001)
      let seated = try #require(RingGuide(s.pose))
      #expect(seated.length < 0.0001 && slots.filter { $0.isEnabled }.count == i)
      render(start + R.release + 0.05)
      #expect(
        slots.filter { $0.isEnabled }.count == i + 1 && R.panels.allSatisfy { !s.pose.visible($0) })
      let name = "Installed_" + p.ring.code
      #expect(site.findEntity(named: name)?.isEnabled == true)
    }
    // Switching viewpoints while paused must restore the overhead structure.
    let overhead = try #require(site.findEntity(named: "Overhead"))
    p.pause()
    render(9 * R.cycle + 37.1)
    #expect(overhead.components[OpacityComponent.self]?.opacity == 0.10)
    s.selectDemoView(.track)
    stage.project(s, to: site)
    #expect(overhead.components[OpacityComponent.self]?.opacity == 1)
    s.selectDemoView(.guided)
    stage.project(s, to: site)
    #expect(overhead.components[OpacityComponent.self]?.opacity == 0.10)
    // Reframe the same paused side joint. The station and the assembly
    // pose do not advance when the gallery fades out or is restored.
    let gallery = try #require(site.findEntity(named: "Gallery"))
    render(4 * R.cycle + 37.7)
    let snapshot = p.ring
    s.selectDemoView(.track)
    stage.project(s, to: site)
    #expect(gallery.components[OpacityComponent.self]?.opacity == 1)
    s.selectDemoView(.joint)
    stage.project(s, to: site)
    #expect(gallery.components[OpacityComponent.self]?.opacity == 0.10)
    s.walk(.height(1), seconds: 0.05)
    stage.project(s, to: site)
    #expect(gallery.components[OpacityComponent.self]?.opacity == 0.10)
    s.selectDemoView(.gallery)
    stage.project(s, to: site)
    #expect(gallery.components[OpacityComponent.self]?.opacity == 1)
    #expect(p.ring == snapshot && p.paused)
    s.selectDemoView(.guided)
    render(490)
    let labels = try #require(site.findEntity(named: "InstalledSegments"))
    #expect(
      slots.allSatisfy { $0.isEnabled } && labels.children.filter { $0.isEnabled }.count == 10)
    render(3)
    #expect(slots.allSatisfy { !$0.isEnabled } && labels.children.allSatisfy { !$0.isEnabled })
    s.endDemo()
    stage.project(s, to: site)
    marks.update(s.demo, site: site)
    #expect(grip.isEnabled && labels.parent == nil && s.pose.hand == s.sceneHand)
  }
}
