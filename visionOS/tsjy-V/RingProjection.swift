import RealityKit
import SwiftUI
import simd

@MainActor @Observable final class RingProjection {
  enum Stage { case closed, opening, loading, ready, closing }
  enum Capture { case floor, housing }
  var stage = Stage.closed
  var full = false
  var style: ImmersionStyle = .mixed
  var station = RingStation.gallery
  private(set) var observer = RingWalk(.gallery)
  private(set) var bookmark: RingWalk?
  private(set) var freeView = false
  private(set) var viewRevision = 0
  var viewHint: String?
  private var practicePanel = true
  private var practiceSlow = false
  var showWalk: Bool {
    get { demo?.showWalk ?? practicePanel }
    set {
      if let demo { demo.showWalk = newValue } else { practicePanel = newValue }
    }
  }
  var slowWalk: Bool {
    get { demo?.slowWalk ?? practiceSlow }
    set {
      if let demo { demo.slowWalk = newValue } else { practiceSlow = newValue }
    }
  }
  var activeBookmark: RingWalk? {
    if let demo { return demo.bookmark }
    return bookmark
  }
  var walkLimits: RingWalkLimits {
    if let demo { return RingWalkLimits(demo.ring) }
    return RingWalkLimits(sceneHand.ring, hand: sceneHand)
  }
  var demoOnOpen = false
  private(set) var demo: RingAssemblyDemo?
  var insidePlacement: ProjectionPlacement {
    if let demo { return demo.view.placement(demo.baseline) }
    return observer.placement(interiorEye)
  }

  func beginDemo(keepHands: Bool = false) {
    guard inPractice else { return }
    sense.exitClamp()
    // Only a deliberate switch from the active exercise HUD keeps the provider.
    // Clear held fingers before assigning the right hand its new role.
    if !keepHands || !handsActive { usePanel() }
    stopWalk()
    demo = RingAssemblyDemo(eye: eye?() ?? interiorEye, startOnRight: station == .rightGallery)
    panelRevision += 1
  }

  func endDemo() {
    demoOnOpen = false
    guard demo != nil else { return }
    usePanel()
    demo = nil
    stopWalk()
    panelRevision += 1
  }

  let gestures = RingDualInput()
  let sense = RingSense()
  var inTunnel: Bool {
    full && !single && stage == .ready && !palm && !showTools && capture == nil
      && trial == nil
  }
  var inPractice: Bool { demo == nil && inTunnel }
  var handsActive: Bool { inTunnel && gestures.active }
  var acceptsHandInput: Bool { handsActive && (demo != nil || !sceneHand.paused) }
  var canWalk: Bool { inTunnel && showWalk && !handsActive && !controllerPractice }
  // The walk panel can be folded away. Explicit hand control always takes priority.
  var canUseSense: Bool { inTunnel && sense.enabled && gestures.ticket == nil }
  var controllerPractice: Bool { inPractice && canUseSense && sense.clamp != nil }
  var controllingClamp: Bool { controllerPractice && sense.clamp?.driving == true }
  func requestHands() {
    guard inTunnel else { return }
    sense.exitClamp()
    gestures.request()
  }
  func usePanel(_ reason: String = "") {
    let wasActive = gestures.active
    gestures.end(reason)
    if wasActive {
      stopWalk()
      panelRevision += 1
    }
  }
  func startHands(_ ticket: UUID) {
    guard inTunnel, gestures.enable(ticket) else { return }
    stopWalk()
    panelRevision += 1
  }

  var manualFine = false
  var palm = false
  var panelSide: Float = 1
  var panelRevision = 0
  var workspaceShown = false
  var palmShown = false
  var experience: RingExperience {
    get { full ? .interior : single ? .clamp : .scene }
    set {
      guard capture == nil, trial == nil else { return }
      if newValue != .interior {
        sense.exitClamp()
        endDemo()
        usePanel()
      }
      let target: ProjectionMode = newValue == .clamp ? .clamp : .scene
      if placement.mode != target { change(target) }
      full = newValue == .interior
      style = full ? .full : .mixed
      if full { resetView() }
      showTools = false
      message = ""
      panelRevision += 1
    }
  }
  // Looking at the side panel to pick a station must not turn the tunnel.
  private(set) var interiorEye: simd_float4x4?
  var eyePosition: SIMD3<Float> {
    guard let pose = eye?() else { return demo?.view.position ?? observer.position }
    return RingRegistration.point(
      insidePlacement.transform.inverse, RingRegistration.xyz(pose.columns.3)) / RingSession.scale
  }
  func resetView() {
    if let demo {
      demo.baseline = eye?() ?? demo.baseline
      stopWalk()
      return
    }
    interiorEye = eye?()
    if !freeView { observer = RingWalk(station) }
    stopWalk()
  }
  private func stopWalk() {
    gestures.reset()
    sense.rearm()
    viewRevision += 1
    viewHint = nil
  }
  // Start at the exact rendered viewpoint, including physical leaning. Do
  // not change either the timeline or the exercise's baseline during a tour.
  private func rebasedView() -> RingWalk {
    var here = demo?.view ?? observer
    if let demo {
      here.rebase(&demo.baseline, eye: eye?())
    } else {
      here.rebase(&interiorEye, eye: eye?())
    }
    return here
  }
  private func moveObserver(to next: RingWalk) {
    var next = next
    if !sense.enabled || !sense.pitchEnabled { next.pitch = 0 }
    if let demo {
      demo.choose(.free, from: next)
    } else {
      freeView = true
      observer = next
    }
  }
  func selectDemoView(_ option: RingAssemblyDemo.Viewpoint) {
    guard inTunnel, let demo else { return }
    stopWalk()
    demo.choose(option, from: rebasedView())
  }
  func setStation(_ next: RingStation) {
    if demo != nil {
      switch next {
      case .track: selectDemoView(.track)
      case .supply: selectDemoView(.supply)
      case .center: selectDemoView(.centre)
      case .gallery: selectDemoView(.gallery)
      case .rightGallery: selectDemoView(.rightGallery)
      case .crown: selectDemoView(.crown)
      }
      return
    }
    _ = rebasedView()
    station = next
    observer = RingWalk(next)
    freeView = false
    stopWalk()
  }
  func walk(_ input: RingWalk.Input, seconds: Double, fromHands: Bool = false) {
    guard fromHands ? acceptsHandInput : canWalk, seconds.isFinite, seconds > 0
    else { return }
    navigate([input], seconds: seconds, slow: slowWalk)
  }
  // All axes use the same tracked eye, clearance snapshot and rendered update.
  func navigate(_ inputs: [RingWalk.Input], seconds: Double, slow: Bool) {
    var next = rebasedView()
    let start = next
    let limits = walkLimits
    var note: String?
    for input in inputs {
      if let hint = next.advance(input, seconds: seconds, slow: slow, limits: limits) {
        note = hint
      }
    }
    if note != viewHint { viewHint = note }
    if next != start || demo != nil {
      // No revision bump here. A held stick must survive taking over from auto.
      moveObserver(to: next)
    } else if next != observer {
      observer = next
    }
  }
  func levelView() {
    guard inTunnel, (demo?.view ?? observer).pitch != 0 else { return }
    var next = rebasedView()
    next.pitch = 0
    moveObserver(to: next)
  }
  func faceYoke(fromController: Bool = false) {
    guard fromController ? canUseSense : canWalk else { return }
    stopWalk()
    var next = rebasedView()
    next.pitch = 0
    if !next.face(walkLimits.yoke) { viewHint = "钳头在正上方或下方，请先平移" }
    moveObserver(to: next)
  }
  func saveView() {
    guard canWalk else { return }
    stopWalk()
    if let demo {
      var here = demo.view
      var baseline = demo.baseline
      here.rebase(&baseline, eye: eye?())
      demo.bookmark = here
    } else {
      observer = rebasedView()
      bookmark = observer
    }
    viewHint = "已记住当前视角"
  }
  func restoreView() {
    guard canWalk, let saved = activeBookmark else { return }
    stopWalk()
    guard walkLimits.clearance(saved.position) >= -0.0001 else {
      viewHint = "记忆位置被占用，请换个角度"
      return
    }
    _ = rebasedView()
    moveObserver(to: saved)
  }
  func recall(_ side: Float = 1) {
    gestures.reset()
    if controllerPractice { sense.exitClamp() }
    panelSide = side
    panelRevision += 1
  }
  static func palmControl() -> RingProjection {
    let p = RingProjection()
    p.stage = .ready
    p.palm = true
    return p
  }
  var placement = ProjectionPlacement()
  var single: Bool { placement.mode == .clamp }
  var alignedHead: RingHand?
  var direct = true
  var canDrag: Bool {
    demo == nil && !handsActive && !controllerPractice && direct && stage == .ready
      && capture == nil && !showTools
      && !hand.paused
      && !hand.handingOver
  }
  private var lockedPositions = [ProjectionMode: ProjectionPlacement]()
  var sceneHand = RingHand()
  var clampHand = RingHand()
  var saved: RingHand?
  var hand: RingHand {
    get { single ? clampHand : sceneHand }
    set { if single { clampHand = newValue } else { sceneHand = newValue } }
  }
  var cutaway = true
  var guide = true
  var opacity: Float = 1
  var surroundings: Float = 1
  var trial: RingPhotoTrial?
  var displayPlacement: ProjectionPlacement {
    full ? insidePlacement : (trial?.placement ?? placement)
  }
  func preview(_ image: CGImage, shape: ARPhotoStructure) {
    do {
      trial = try RingPhotoTrial(image, shape: shape, state: self)
      outline = true
      opacity = 0.20
      showTools = false
      message = ""
    } catch { message = error.localizedDescription }
  }
  func endPreview() {
    guard let old = trial else { return }
    opacity = old.opacity
    outline = old.outline
    clampHand = old.hand
    trial = nil
  }
  var outline = false
  var capture: Capture?
  var marks = [SIMD3<Float>]()
  var surfaces = false
  var message = ""
  var showTools = false
  var eye: (() -> simd_float4x4?)?
  var pose: RingPose {
    var p = RingPose()
    if let demo {
      p.session = demo.ring
      p.inside = true
      p.demonstrating = true
      p.face = demo.summary && demo.view.position.x > 10 && abs(demo.view.position.z) < 3.34
      return p
    }
    p.session = hand.ring
    p.hand = hand
    p.inside = full || !cutaway
    p.overlay = !single && guide
    p.alert = single ? nil : hand.proximity
    return p
  }
  func change(_ mode: ProjectionMode) {
    guard mode != placement.mode, capture == nil else { return }
    endDemo()
    usePanel()
    endPreview()
    if placement.fit == nil {
      lockedPositions[placement.mode] = placement.fixed ? placement : nil
    }
    placement.mode = mode
    message = ""
    if placement.fit == nil {
      if var saved = lockedPositions[mode] {
        saved.widthMM = placement.widthMM
        placement = saved
      } else {
        front()
      }
      opacity = single ? 0.76 : 1
      outline = single
    } else {
      message = "保留同一空间基准，两种模式各自保留操作姿态。"
    }
  }
  func front(_ point: SIMD3<Float>? = nil) {
    alignedHead = nil
    placement.inFront(of: eye?(), floor: point)
    placement.fixed = point != nil
    message = ""
  }
  func begin(_ task: Capture) {
    guard !full, stage == .ready, trial == nil else { return }
    marks = []
    message = ""
    surfaces = false
    capture = task
  }
  func cancel(_ reason: String = "") {
    capture = nil
    marks = []
    surfaces = false
    message = reason
  }
  func select(_ point: SIMD3<Float>) {
    guard let task = capture, surfaces, point.x.isFinite, point.y.isFinite, point.z.isFinite else {
      return
    }
    if task == .floor {
      front(point)
      cancel("已固定在选定位置。")
      return
    }
    marks.append(point)
    message = ""
    guard marks.count == 3 else { return }
    do {
      let head = hand.ring.transforms(hand)["Clamp"]!
      try placement.register(
        marks, eye: eye?().map { RingRegistration.xyz($0.columns.3) }, head: head)
      alignedHead = hand.freeHead
      if !single { clampHand = hand.freeHead }
      surroundings = 0.42
      opacity = 0.36
      outline = true
      cancel("已按当前钳姿固定。请从多个角度核对青色轮廓。")
    } catch {
      marks = []
      message = error.localizedDescription
    }
  }
  func finish() {
    sense.invalidate()
    endDemo()
    usePanel()
    endPreview()
    cancel()
    alignedHead = nil
    lockedPositions.removeAll()
    eye = nil
    interiorEye = nil
    if station != .rightGallery { station = .gallery }
    observer = RingWalk(station)
    freeView = false
    showWalk = true
    bookmark = nil
    stopWalk()
    placement.inFront(of: nil)
    stage = .closed
  }
}

@MainActor enum RingContour {
  // Geometry in metres in the same frame as the Blender yoke. Batch the
  // strips in one mesh so moving the tool does not allocate geometry.
  static func populate(_ root: Entity) {
    typealias V = SIMD3<Float>
    var points = [V]()
    var triangles = [UInt32]()
    func line(_ a: V, _ b: V) {
      let v = simd_normalize(b - a)
      let n = simd_normalize(simd_cross(v, V(1, 0, 0))) * 0.009
      let i = UInt32(points.count)
      points += [a - n - v * 0.009, a + n - v * 0.009, b + n + v * 0.009, b - n + v * 0.009].map {
        $0 * RingSession.scale
      }
      triangles += [i, i + 1, i + 2, i, i + 2, i + 3]
    }
    func path(_ q: [V]) {
      for (a, b) in zip(q, q.dropFirst()) { line(a, b) }
      line(q.last!, q[0])
    }
    let c = RingRegistration.corners.map { $0 + V(0.059, 0, 0) }
    path([c[0], c[1], c[1] + c[2] - c[0], c[2]])
    func arc(_ inner: Float, _ outer: Float, _ deg: Float) {
      func edge(_ r: Float) -> [V] {
        (-32...32).map { i in
          let a = Float(i) * deg * Float.pi / 5760
          return V(-1.384, -r * cos(a), r * sin(a))
        }
      }
      path(edge(inner) + edge(outer).reversed())
    }
    arc(3.27, 3.752, 34)
    arc(4.91, 5.344, 21.55)
    for sign: Float in [-1, 1] {
      path([
        V(-1.58, -4.812, sign * 0.47), V(-1.58, -4.812, sign * 0.93), V(-1.58, -4.75, sign * 1.19),
        V(-1.58, -3.38, sign * 2.11), V(-1.58, -3.18, sign * 2.1), V(-1.58, -3.12, sign * 1.87),
        V(-1.58, -3.26, sign * 1.67), V(-1.58, -4.205, sign * 0.88), V(-1.58, -4.205, sign * 0.47),
      ])
    }
    var desc = MeshDescriptor()
    desc.positions = MeshBuffers.Positions(points)
    desc.primitives = .triangles(triangles)
    var ink = UnlitMaterial(color: UIColor(red: 0.08, green: 1, blue: 0.88, alpha: 1))
    ink.readsDepth = true
    ink.writesDepth = true
    ink.faceCulling = .none
    if let mesh = try? MeshResource.generate(from: [desc]) {
      root.addChild(ModelEntity(mesh: mesh, materials: [ink]))
    }
  }
}
