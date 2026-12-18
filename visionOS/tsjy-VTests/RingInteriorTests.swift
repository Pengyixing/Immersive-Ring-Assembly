import Foundation
import RealityKit
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingInteriorTests {
  typealias R = RingRegistration
  let viewer = SIMD3<Float>(2.1, 1.63, -2)

  @Test func allStationsAtFullSizeAndDoNotFollowGlances() {
    let s = RingProjection()
    var eye = R.shift(viewer) * R.rotate(48, [0, 1, 0])
    s.eye = { eye }
    s.stage = .ready
    s.placement.fixed = true
    let base = s.placement.transform
    s.experience = .interior
    s.sceneHand = RingHand(key: true)
    let progress = s.hand
    s.begin(.housing)
    #expect(s.capture == nil && s.full && s.pose.inside)
    let initial = eye
    eye = R.shift(viewer) * R.rotate(4, [0, 1, 0])
    for station in RingStation.allCases {
      s.setStation(station)
      let t = s.displayPlacement.transform
      let origin = R.point(t, station.position * RingSession.scale)
      #expect(simd_distance(origin, viewer) < 0.0001)
      #expect(abs(simd_length(t.columns.0) * RingSession.scale - 1) < 0.0001)
      let target: Float = station == .supply ? 8.4 : (station == .track ? 0.8 : 0)
      let front = R.point(t, SIMD3(target, station.position.y, 0) * RingSession.scale)
      #expect(simd_dot(simd_normalize(front - origin), -R.xyz(initial.columns.2)) > 0.999)
    }
    let old = s.displayPlacement.transform
    s.resetView()
    #expect(!simd_equal(old, s.displayPlacement.transform))
    s.experience = .scene
    #expect(simd_equal(s.displayPlacement.transform, base) && s.hand == progress)
    s.experience = .clamp
    #expect(!s.full && s.single)
    s.experience = .interior
    #expect(s.hand == progress && !s.single)
  }

  @Test func consoleDragIsIndependentAndRecallWorks() {
    let s = RingProjection()
    let eye = R.shift(viewer)
    s.eye = { eye }
    s.stage = .ready
    s.experience = .interior
    let pad = RingPanelMount()
    pad.refresh(s)
    #expect(pad.root.isEnabled && pad.root.position.x > viewer.x)
    let initial = pad.root.position
    let original = s.displayPlacement.transform
    let shift = SIMD3<Float>(-0.15, 0.12, 0.08)
    pad.move(shift * 0.5, eye: eye)
    pad.move(shift, eye: eye)
    pad.finishDrag()
    #expect(simd_equal(s.displayPlacement.transform, original))
    #expect(simd_distance(pad.root.position, initial + shift) < 0.0001)
    s.setStation(.crown)
    pad.refresh(s)
    #expect(simd_distance(pad.root.position, initial + shift) < 0.0001)
    s.recall(-1)
    pad.refresh(s)
    #expect(pad.root.position.x < viewer.x)
    s.showTools = true
    pad.refresh(s)
    #expect(!pad.root.isEnabled)
  }

  @Test func interiorShowsWorkSiteAndPersistentWarningsWithoutOverlay() async throws {
    let model = try await Entity(
      contentsOf: #require(Bundle.main.url(forResource: "RingSite", withExtension: "usdz")))
    let stage = RingDirector()
    try stage.prepareProjection(model)
    let surround = RingInterior()
    let s = RingProjection()
    s.stage = .ready
    s.experience = .interior
    func draw() {
      stage.project(s, to: model)
      surround.update(site: model, state: s)
    }
    draw()
    #expect(surround.root.isEnabled && surround.root.findEntity(named: "Rear_Liner") != nil)
    #expect(model.findEntity(named: "GripReference")?.isEnabled == true)
    #expect(model.findEntity(named: "ARPreview")?.isEnabled == false)
    #expect(model.findEntity(named: "Crown")?.isEnabled == true)
    s.guide = false
    var keys: Set<RingHand.Jog> = [.forward]
    for _ in 0..<60 where !s.hand.automaticFine {
      s.hand.control(0.05, buttons: &keys, fine: false)
    }
    draw()
    #expect(model.findEntity(named: "Proximity")?.isEnabled == true)
    for _ in 0..<120 where !keys.isEmpty { s.hand.control(0.05, buttons: &keys, fine: false) }
    #expect(keys.isEmpty && s.hand.proximity?.blocked == true)
    s.hand.control(0.5, buttons: &keys, fine: false)
    draw()
    #expect(model.findEntity(named: "Interference")?.isEnabled == true)
    s.experience = .clamp
    draw()
    #expect(!surround.root.isEnabled)
    #expect(model.findEntity(named: "Interference")?.isEnabled == false)
    #expect(model.findEntity(named: "Crown")?.isEnabled == false)
    s.experience = .interior
    draw()
    #expect(model.findEntity(named: "Interference")?.isEnabled == true)
  }
}
