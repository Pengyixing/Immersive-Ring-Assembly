import ARKit
import Combine
import GameController
import RealityKit
import SwiftUI

@MainActor private final class RingRoom {
  let session = ARKitSession()
  let world = WorldTrackingProvider()
  let hands = RingHandTracking()
  let cue = RingHandCue()
  let playbackHint = Entity()
  let clampStatus = AnchorEntity(.head)
  let seats = RingDemoMarks()
  let stage = RingDirector()
  let interior = RingInterior()
  let console = RingPanelMount()
  let navigator = RingPanelMount(navigation: true)
  let surfaces = Entity()
  let markers = Entity()
  let photograph = Entity()
  var model: Entity?
  var active = true
  private var fading = false
  var previousMarks = [SIMD3<Float>]()
  var meshProvider: SceneReconstructionProvider?

  var view: simd_float4x4? {
    guard world.state == .running,
      let anchor = world.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()), anchor.isTracked
    else { return nil }
    return anchor.originFromAnchorTransform
  }
  func load(_ state: RingProjection, into content: RealityViewContent) async {
    clampStatus.isEnabled = false
    content.add(clampStatus)
    playbackHint.isEnabled = false
    content.add(playbackHint)
    content.add(interior.root)
    content.add(console.root)
    content.add(navigator.root)
    content.add(surfaces)
    content.add(markers)
    content.add(photograph)
    if WorldTrackingProvider.isSupported {
      try? await session.run([world])
    }
    do {
      guard let url = Bundle.main.url(forResource: "RingSite", withExtension: "usdz") else {
        throw CocoaError(.fileNoSuchFile)
      }
      let site = try await Entity(contentsOf: url)
      try Task.checkCancellation()
      guard active else { return }
      try stage.prepareProjection(site)
      site.addChild(cue.root)
      model = site
      state.eye = { [weak self] in self?.view }
      state.front()
      state.resetView()
      content.add(site)
      state.stage = .ready
      if state.demoOnOpen {
        state.demoOnOpen = false
        state.beginDemo()
      }
      #if DEBUG && targetEnvironment(simulator)
        if VisionWorkspaceRuntime.isOfflinePreview, let demo = state.demo {
          if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--demo-at=") }),
            let seconds = Double(arg.dropFirst("--demo-at=".count))
          {
            demo.seek(seconds)
          }
          if let flag = CommandLine.arguments.first(where: { $0.hasPrefix("--demo-view=") }),
            let option = RingAssemblyDemo.Viewpoint(
              rawValue: String(flag.dropFirst("--demo-view=".count)))
          {
            state.selectDemoView(option)
          }
          if CommandLine.arguments.contains("--demo-paused") { demo.pause() }
          if RingHandTracking.tourPreview { demo.speed = 1 }
          if CommandLine.arguments.contains("--demo-fast") { demo.speed = 5 }
          if CommandLine.arguments.contains("--demo-overview") { demo.speed = 3 }
        }
        if RingHandTracking.demo
          || (VisionWorkspaceRuntime.isOfflinePreview
            && CommandLine.arguments.contains("--ui-preview-hands-check"))
        {
          state.requestHands()
        }
      #endif
      refresh(state)
      await interior.light(site)
    } catch is CancellationError {} catch {
      if active { state.message = "空间模型加载失败，请退出并检查 RingSite.usdz。" }
    }
  }
  func attachStatus(_ card: Entity?) {
    guard let card, card.parent !== clampStatus else { return }
    // Keep the lower edge in front of the gallery rail while leaving the
    // central bore and its confirmation arc visible above the status line.
    card.position = [0, -0.338, -0.82]
    card.orientation = simd_quatf(angle: -0.39, axis: [1, 0, 0])
    card.scale = .init(repeating: 0.77)
    clampStatus.addChild(card)
  }
  func refresh(_ state: RingProjection) {
    clampStatus.isEnabled = state.controllerPractice
    // Snapshot the viewing axis once. Do not attach an always-visible UI to
    // the head or the moving rig. Scene fades do not obscure the response.
    let showHint = state.demo != nil && state.handsActive && state.gestures.feedback != nil
    if playbackHint.isEnabled != showHint {
      if showHint {
        let eye = view ?? RingRegistration.shift([0, 1.55, 0])
        playbackHint.transform = Transform(
          matrix: eye * RingRegistration.shift([0, -0.237, -1.02]))
      }
      playbackHint.isEnabled = showHint
    }
    if let model {
      stage.project(state, to: model)
      cue.update(state)
      seats.update(state.demo, site: model)
      interior.update(site: model, state: state)
      // Fade only the scenery between guided viewpoints. The panel stays still.
      let shade = state.demo?.shade ?? 0
      if shade > 0 {
        let alpha = OpacityComponent(opacity: 1 - shade)
        model.components.set(alpha)
        interior.root.components.set(alpha)
        fading = true
      } else if fading {
        model.components.remove(OpacityComponent.self)
        interior.root.components.remove(OpacityComponent.self)
        fading = false
      }
    }
    console.refresh(state)
    navigator.refresh(state)
    if previousMarks != state.marks {
      previousMarks = state.marks
      markers.children.removeAll()
      for (index, p) in state.marks.enumerated() {
        let mark = ModelEntity(
          mesh: .generateSphere(radius: 0.018),
          materials: [UnlitMaterial(color: index == 0 ? .cyan : .systemYellow)])
        mark.position = p
        markers.addChild(mark)
      }
    }
  }
  func scan(_ state: RingProjection) async {
    // Remove hit targets as soon as picking ends. Never leave an invisible
    // mesh intercepting the operator's gestures in the exercise.
    surfaces.children.removeAll()
    if meshProvider != nil {
      meshProvider = nil
      if active && world.state == .running { try? await session.run([world]) }
    }
    guard active, !Task.isCancelled, state.capture != nil else { return }
    guard SceneReconstructionProvider.isSupported, world.state == .running else {
      state.cancel("当前环境无法取点，可用手动微调。真机需开启空间感知。")
      return
    }
    let permission = await session.requestAuthorization(for: [.worldSensing])
    guard active, !Task.isCancelled, state.capture != nil else { return }
    guard permission[.worldSensing] == .allowed else {
      state.cancel("未授权空间感知。可在设置中开启，或手动微调。")
      return
    }
    let provider = SceneReconstructionProvider()
    meshProvider = provider
    do {
      try await session.run([world, provider])
      var hits = [UUID: Entity]()
      for await update in provider.anchorUpdates {
        guard active, !Task.isCancelled, state.capture != nil, provider === meshProvider else {
          return
        }
        let anchor = update.anchor
        let id = anchor.id
        if update.event == .removed {
          hits.removeValue(forKey: id)?.removeFromParent()
        } else {
          guard let shape = try? await ShapeResource.generateStaticMesh(from: anchor) else {
            continue
          }
          guard active, !Task.isCancelled, state.capture != nil, provider === meshProvider else {
            return
          }
          let target = hits[id] ?? Entity()
          target.name = "SiteSurface"
          target.transform = Transform(matrix: anchor.originFromAnchorTransform)
          target.components.set(InputTargetComponent())
          var collision = CollisionComponent(shapes: [shape], isStatic: true)
          collision.filter = .init(group: .default, mask: [])
          target.components.set(collision)
          if hits[id] == nil {
            surfaces.addChild(target)
            hits[id] = target
          }
        }
        if state.surfaces != !hits.isEmpty { state.surfaces = !hits.isEmpty }
      }
      if active && !Task.isCancelled && provider === meshProvider { state.cancel("环境网格已中断，请重试。") }
    } catch {
      if active && !Task.isCancelled && provider === meshProvider {
        state.cancel("无法读取环境，请重试或手动微调。")
      }
    }
  }
}

struct RingProjectionSpace: View {
  let state: RingProjection
  @Environment(\.scenePhase) private var scenePhase
  @State private var room = RingRoom()
  @State private var pull: RingPull?
  @GestureState private var dragging = false
  @State private var lastDrag: TimeInterval?
  private var senseSession: Int? {
    scenePhase == .active && state.canUseSense ? state.sense.revision : nil
  }
  private var senseEvents: GCUIEventTypes {
    senseSession != nil && state.sense.connected ? .gamepad : []
  }
  private var playingDemo: UUID? {
    guard scenePhase == .active, state.stage == .ready, let demo = state.demo, demo.playing else {
      return nil
    }
    return demo.id
  }

  private func playDemo() async {
    guard let id = playingDemo, let demo = state.demo else { return }
    var last = CACurrentMediaTime()
    while !Task.isCancelled && playingDemo == id {
      do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
      guard !Task.isCancelled, playingDemo == id else { return }
      let now = CACurrentMediaTime()
      demo.tick(now - last)
      last = now
    }
  }
  var body: some View {
    RealityView { content, attachments in
      await room.load(state, into: content)
      room.attachStatus(attachments.entity(for: "clampStatus"))
      if let hint = attachments.entity(for: "playbackHint"), hint.parent !== room.playbackHint {
        room.playbackHint.addChild(hint)
      }
      if let card = attachments.entity(for: "pad") { room.console.attach(card) }
      if let card = attachments.entity(for: "walk") { room.navigator.attach(card) }
      room.refresh(state)
    } update: { _, attachments in
      room.attachStatus(attachments.entity(for: "clampStatus"))
      if let hint = attachments.entity(for: "playbackHint"), hint.parent !== room.playbackHint {
        room.playbackHint.addChild(hint)
      }
      if let card = attachments.entity(for: "pad") { room.console.attach(card) }
      if let card = attachments.entity(for: "walk") { room.navigator.attach(card) }
      room.refresh(state)
    } attachments: {
      Attachment(id: "clampStatus") { RingSenseHUD(state: state) }
      Attachment(id: "playbackHint") { RingPlaybackHint(state: state) }
      Attachment(id: "pad") {
        RingFloatingPanel(state: state)
          .handlesGameControllerEvents(matching: senseEvents, withOptions: .receivesEventsInView(true))
      }
      Attachment(id: "walk") {
        RingWalkPanel(state: state)
          .handlesGameControllerEvents(matching: senseEvents, withOptions: .receivesEventsInView(true))
      }
    }
    // In clamp mode, physical buttons must not also select the object under gaze.
    .handlesGameControllerEvents(
      matching: senseEvents, withOptions: .receivesEventsInView(!state.controllerPractice))
    .onReceive(
      NotificationCenter.default.publisher(for: .GCControllerDidConnect)
        .merge(with: NotificationCenter.default.publisher(for: .GCControllerDidDisconnect))
    ) { note in
      guard (note.object as? GCController)?.productCategory == GCProductCategorySpatialController
      else { return }
      state.sense.invalidate()
    }
    .task(id: senseSession) {
      guard let token = senseSession else { return }
      await state.sense.run(in: state, revision: token)
    }
    .task(id: scenePhase == .active ? BeamSharing.shared.relay?.id : nil) {
      guard !Task.isCancelled, scenePhase == .active, let beam = BeamSharing.shared.relay else { return }
      let ticket = beam.enter()
      defer { beam.leave(ticket) }
      while !Task.isCancelled {
        beam.model(state, eye: room.view, owner: ticket)
        do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
      }
    }
    .onChange(of: senseSession == nil) { _, inactive in
      if inactive { state.sense.invalidate() }
    }
    .task(id: state.panelRevision) {
      try? await Task.sleep(for: .milliseconds(420))
      room.console.fit(state)
      room.navigator.fit(state)
    }
    .gesture(
      SpatialTapGesture().targetedToAnyEntity().onEnded { hit in
        guard hit.entity.name == "SiteSurface", room.view != nil else { return }
        let point: SIMD3<Float> = hit.convert(hit.location3D, from: .local, to: .scene)
        state.select(point)
      }
    )
    .simultaneousGesture(
      DragGesture(minimumDistance: 3).targetedToAnyEntity()
        .updating($dragging) { _, flag, _ in flag = true }
        .onChanged { hit in
          let start: SIMD3<Float> = hit.convert(hit.startLocation3D, from: .local, to: .scene)
          let current: SIMD3<Float> = hit.convert(hit.location3D, from: .local, to: .scene)
          if hit.entity.name == "WalkHandle" {
            room.navigator.move(current - start, eye: room.view)
            return
          }
          if hit.entity.name == "ConsoleHandle" {
            room.console.move(current - start, eye: room.view)
            return
          }
          guard hit.entity.name == "DragYoke", state.canDrag else { return }
          let gesture = pull ?? RingPull(state.displayPlacement, hand: state.hand)
          if pull == nil { pull = gesture }
          guard gesture.mode == state.placement.mode else { return }
          let now = CACurrentMediaTime()
          let dt = lastDrag.map { now - $0 } ?? 0.016
          lastDrag = now
          if state.single && !state.manualFine {
            gesture.apply(current - start, to: &state.hand)
          } else {
            var proposed = state.hand
            gesture.apply(current - start, to: &proposed)
            state.hand.dragControlled(
              towards: proposed.actual, seconds: dt, fine: state.manualFine, isolated: state.single)
          }
        }
        .onEnded { _ in
          pull = nil
          lastDrag = nil
          room.console.finishDrag()
          room.navigator.finishDrag()
        }
    )
    .onChange(of: dragging) { _, value in
      if !value {
        pull = nil
        lastDrag = nil
        room.console.finishDrag()
        room.navigator.finishDrag()
      }
    }
    .onChange(of: state.canDrag) { _, value in
      if !value {
        pull = nil
        lastDrag = nil
        room.console.finishDrag()
        room.navigator.finishDrag()
      }
    }
    .onChange(of: state.viewRevision) { _, _ in
      pull = nil
      lastDrag = nil
    }
    .onChange(of: state.panelRevision) { _, _ in
      pull = nil
      lastDrag = nil
    }
    .task(id: state.trial?.id) {
      room.photograph.children.removeAll()
      guard let photo = state.trial else { return }
      do {
        let plane = try await photo.makeEntity()
        guard !Task.isCancelled, state.trial?.id == photo.id else { return }
        room.photograph.addChild(plane)
      } catch {
        if state.trial?.id == photo.id {
          state.endPreview()
          state.message = "参考照片加载失败。"
        }
      }
    }
    .task(id: playingDemo) { await playDemo() }
    .task(id: state.capture) { await room.scan(state) }
    .task(id: state.gestures.ticket) {
      await room.hands.track(state, session: room.session, world: room.world)
    }
    .task(id: state.handsActive ? state.gestures.ticket : nil) { await room.hands.run(state) }
    .onChange(of: scenePhase, initial: true) { _, phase in
      room.hands.suspended = phase != .active
      state.gestures.reset()
      if phase != .active { state.demo?.pause() }
      if phase != .active && state.inPractice && state.handsActive { state.sceneHand.pause(true) }
    }
    .onChange(of: state.sceneHand.paused) { _, _ in state.gestures.reset() }
    .onDisappear {
      room.active = false
      room.session.stop()
      state.finish()
    }
  }
}
