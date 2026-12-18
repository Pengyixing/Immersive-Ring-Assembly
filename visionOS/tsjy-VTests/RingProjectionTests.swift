import CoreGraphics
import Foundation
import RealityKit
import Testing
import simd

@testable import tsjy_V

@MainActor struct RingProjectionTests {
  typealias R = RingRegistration
  typealias V = SIMD3<Float>

  @Test func placedScaleAndPivot() throws {
    var p = ProjectionPlacement()
    let floor = V(2, 0.6, -3)
    p.inFront(of: nil, floor: floor)
    #expect(simd_distance(R.point(p.transform, p.pivot * RingSession.scale), floor) < 1e-5)
    #expect(abs(simd_length(p.transform.columns.0) - 4) < 0.001)
    p.sceneScale = 1
    #expect(abs(simd_length(p.transform.columns.0) - 40) < 0.001)
    p.mode = .clamp
    p.inFront(of: nil)
    try p.setWidth(1200)
    let ends = R.corners.map { R.point(p.transform, $0 * RingSession.scale) }
    #expect(abs(simd_distance(ends[0], ends[1]) - 1.2) < 1e-5)
    #expect(ends[0].x < ends[1].x && ends[0].y > ends[2].y)
    #expect(throws: R.Fault.self) { try p.setWidth(-1) }
    #expect(p.widthMM == 1200)
  }

  @Test func registerAnAlreadyMovingHeadAndPreserveBase() throws {
    let s = RingProjection()
    s.change(.clamp)
    s.hand.jog(.forward, seconds: 0.54, fine: false)
    s.hand.jog(.ccw, seconds: 0.43, fine: false)
    s.hand.jog(.retract, seconds: 0.24, fine: false)
    let front =
      R.shift([0.6, 1.9, -3.1]) * R.rotate(-71, [0, 1, 0]) * R.rotate(12, [1, 0, 0])
      * R.rotate(8, [0, 0, 1])
    let marks = R.corners.map { R.point(front, ($0 - R.face) * 1.12) }
    s.stage = .ready
    s.eye = { R.shift([0, 1.55, 0]) }
    s.begin(.housing)
    s.surfaces = true
    for p in marks { s.select(p) }
    #expect(s.placement.fixed && s.capture == nil)
    let base = s.placement.transform
    let m = try #require(s.hand.ring.transforms(s.hand)["Clamp"])
    for i in 0..<3 {
      let projected = R.point(base * m, R.corners[i] * RingSession.scale)
      #expect(simd_distance(projected, marks[i]) < 1e-4)
    }
    s.hand.jog(.cw, seconds: 0.41, fine: false)
    #expect(s.placement.transform == base)
    #expect(s.hand.ring.transforms(s.hand)["Clamp"] != m)
    s.change(.scene)
    #expect(s.placement.transform == base)
    s.finish()
    #expect(s.placement.fit == nil && !s.placement.fixed && s.stage == .closed)
  }

  @Test func malformedSamplesDontReplacePlacement() throws {
    var p = ProjectionPlacement()
    let a = V(-0.5, 1, -2)
    let b = V(0.5, 1, -2)
    let c = V(-0.5, 0.3, -2)
    try p.register([a, b, c], eye: .zero)
    let original = p
    for bad in [
      [a, a, c], [a, b, b], [a, b, b + [0, -0.7, 0]], [a, b, a + [0, 0.75, 0]],
      [a, b, V(.nan, 0, 0)], [a, c],
    ] {
      #expect(throws: R.Fault.self) { try p.register(bad, eye: .zero) }
      #expect(p == original)
    }
    #expect(throws: R.Fault.self) { try p.setWidth(1300) }
    #expect(p == original)
    try p.setWidth(1080)
    #expect(abs(p.scale * R.width - 1.08) < 0.0001)
    try p.setWidth(nil)
    #expect(abs(p.scale * R.width - 1) < 0.0001)
  }

  @Test func onlyClampAndPinSurviveModeSwitch() async throws {
    let model = try await Entity(
      contentsOf: #require(Bundle.main.url(forResource: "RingSite", withExtension: "usdz")))
    let stage = RingDirector()
    try stage.prepareProjection(model)
    let state = RingProjection()
    state.front()
    state.sceneHand = RingHand(key: true)
    let progress = state.sceneHand
    stage.project(state, to: model)
    #expect(model.components[InputTargetComponent.self] == nil)
    #expect(model.findEntity(named: "ARPreview")?.isEnabled == true)
    state.change(.clamp)
    state.hand.jog(.ccw, seconds: 0.1, fine: false)
    stage.project(state, to: model)
    #expect(model.findEntity(named: "ARPreview")?.isEnabled == false)
    #expect(model.findEntity(named: "HousingContour")?.children.count == 1)
    for i in 0..<10 { #expect(model.findEntity(named: "Slot_\(i)")?.isEnabled == false) }
    for key in RingPose.pieces {
      let part = try #require(model.findEntity(named: key))
      #expect(part.isEnabled == (key == "Clamp" || key == "Pin"))
    }
    let clamp = try #require(model.findEntity(named: "Clamp"))
    #expect(model.findEntity(named: "HousingContour")?.transform == clamp.transform)
    state.stage = .ready
    state.begin(.housing)
    stage.project(state, to: model)
    #expect(!model.isEnabled)
    state.cancel()
    state.change(.scene)
    stage.project(state, to: model)
    #expect(state.hand == progress && model.isEnabled)
    #expect(model.findEntity(named: "Slot_0")?.isEnabled == true)
    state.change(.clamp)
    #expect(state.hand.angle > 0 && state.hand.ring.seats.isEmpty)
  }

  @Test func detectSamePhotoAsMacAndRejectStaleFrame() throws {
    let url = try #require(Bundle.main.url(forResource: "RingHousing", withExtension: "jpg"))
    let image = try #require(ARImages.load(url, maximum: 1800))
    let s = try ARStructureDetector(image).detect()
    #expect(s.housing.count == 4)
    #expect(s.housing[0].x < s.housing[1].x && s.housing[3].y > s.housing[0].y)
    let small = try #require(ARImages.resize(image, maximum: 600))
    let data = try #require(ARImages.jpeg(small))
    let review = ARReviewState()
    let h = ARInspectionHeader(
      sessionID: "demo", sequence: 1, sourceID: "camera-structure", captureTime: 100, mode: "live",
      part: .photoStructure, width: small.width, height: small.height, transform: nil,
      state: "fixture", note: "test", matchedFeatures: 0, opacity: 1, showFill: false,
      sourceProjection: "inspection-frame", alignmentMethod: "tracked-structure", isSynthetic: false
    )
    review.receive(try h.packet(jpeg: data))
    #expect(review.housingReference(at: review.receivedAt + 0.1) != nil)
    #expect(review.housingReference(at: review.receivedAt + 5) == nil)
  }

  @Test func dragRespectsSizeHeadingLimitsAndPause() {
    for mode in ProjectionMode.allCases {
      var p = ProjectionPlacement()
      p.mode = mode
      p.inFront(of: R.rotate(27, [0, 1, 0]))
      p.angles = [13, 7, -5]
      var h = RingHand()
      let gesture = RingPull(p, hand: h)
      let angle: Float = .pi / 6
      let target = V(0.3, -3.9 * cos(angle), -3.9 * sin(angle))
      let offset = R.xyz(p.transform * SIMD4((target - gesture.start) * RingSession.scale, 0))
      gesture.apply(offset, to: &h)
      #expect(abs(h.x - 0.3) < 0.001)
      #expect(abs(h.angle - 30) < 0.001)
      #expect(abs(h.reach - (RingSession.travel - 0.6)) < 0.001)
      let actual = h.actual
      gesture.apply(offset, to: &h)
      #expect(simd_distance(actual, h.actual) < 0.0001)
      h.pause(true)
      gesture.apply(.zero, to: &h)
      #expect(simd_distance(actual, h.actual) < 0.0001)
      h.pause(false)
      gesture.apply(offset * 50, to: &h)
      #expect(h.x == RingHand.farEnd && h.reach == RingSession.travel)
    }
  }

  @Test func floorCaptureAndCancel() {
    let s = RingProjection()
    s.stage = .ready
    s.front()
    let start = s.placement
    s.begin(.floor)
    s.select([1, 2, -3])
    #expect(s.placement == start && !s.canDrag)
    s.cancel()
    #expect(s.placement == start && s.canDrag)
    s.begin(.floor)
    s.surfaces = true
    let point = V(1, 0.2, -3)
    s.select(point)
    #expect(s.capture == nil && s.placement.fixed)
    s.change(.clamp)
    s.change(.scene)
    #expect(s.placement.fixed)
    #expect(
      simd_distance(R.point(s.placement.transform, s.placement.pivot * RingSession.scale), point)
        < 0.0001)
  }

  @Test func temporaryPhotoComparisonLeavesPhysicalSetupAlone() async throws {
    let url = try #require(Bundle.main.url(forResource: "RingHousing", withExtension: "jpg"))
    let image = try #require(ARImages.load(url, maximum: 1800))
    let shape = try ARStructureDetector(image).detect()
    let state = RingProjection()
    state.change(.clamp)
    state.stage = .ready
    state.begin(.housing)
    state.surfaces = true
    state.select([-0.5, 1.7, -2])
    state.select([0.5, 1.7, -2])
    state.select([-0.5, 1, -2])
    let known = state.placement
    let hand = state.hand
    state.preview(image, shape: shape)
    let photo = try #require(state.trial)
    #expect(known != state.displayPlacement)
    let board = try await photo.makeEntity()
    #expect(board.findEntity(named: "ImageContours") != nil)
    state.hand.jog(.ccw, seconds: 0.4, fine: false)
    #expect(state.hand != hand && state.placement == known)
    state.endPreview()
    #expect(state.hand == hand && state.placement == known && state.trial == nil)
  }
}
