import ARKit
import QuartzCore
import simd

extension RingFingerSample {
  static func reading(_ update: AnchorUpdate<HandAnchor>) -> Self? {
    let anchor = update.anchor
    guard update.event != .removed, anchor.isTracked, let skeleton = anchor.handSkeleton else {
      return nil
    }
    func point(_ name: HandSkeleton.JointName) -> V? {
      let joint = skeleton.joint(name)
      guard joint.isTracked else { return nil }
      return RingRegistration.xyz(
        anchor.originFromAnchorTransform * joint.anchorFromJointTransform.columns.3)
    }
    guard let wrist = point(.wrist), let knuckle = point(.middleFingerKnuckle),
      let thumb = point(.thumbTip)
    else { return nil }
    func gap(_ name: HandSkeleton.JointName) -> Float? {
      point(name).map { simd_distance($0, thumb) }
    }
    return Self(
      time: update.timestamp, palm: (wrist + knuckle) * 0.5, index: gap(.indexFingerTip),
      middle: gap(.middleFingerTip), ring: gap(.ringFingerTip))
  }
}

@MainActor final class RingHandTracking {
  private var provider: HandTrackingProvider?
  var suspended = false
  #if DEBUG && targetEnvironment(simulator)
    private var played = false
  #endif

  func track(_ state: RingProjection, session: ARKitSession, world: WorldTrackingProvider) async {
    let input = state.gestures
    guard !Task.isCancelled else { return }
    guard let ticket = input.ticket else {
      if provider != nil {
        provider = nil
        if state.stage == .ready, state.capture == nil, world.state == .running {
          try? await session.run([world])
        }
      }
      return
    }
    func current() -> Bool {
      !Task.isCancelled && state.inTunnel && input.ticket == ticket
    }
    guard current() else { return }
    #if DEBUG && targetEnvironment(simulator)
      if Self.demo && !played {
        played = true
        if state.inPractice { state.sceneHand.assist = true }
        state.startHands(ticket)
        return
      }
    #endif
    guard HandTrackingProvider.isSupported, WorldTrackingProvider.isSupported else {
      state.usePanel("当前环境不支持手部追踪，请使用面板。")
      return
    }
    let permission = await session.requestAuthorization(for: [.handTracking])
    guard current() else { return }
    guard permission[.handTracking] == .allowed else {
      state.usePanel("未获手部追踪权限，可在系统设置中开启。")
      return
    }
    let hands = HandTrackingProvider()
    provider = hands
    do {
      try await session.run([world, hands])
      guard current(), provider === hands else { return }
      state.startHands(ticket)
      for await update in hands.anchorUpdates {
        guard current(), provider === hands else { return }
        guard !suspended, hands.state == .running, let eye = state.eye?() else {
          input.reset()
          continue
        }
        input.receive(
          update.anchor.chirality == .left ? .left : .right,
          RingFingerSample.reading(update), eye: eye, state: state, now: CACurrentMediaTime())
      }
    } catch {
      if current() { state.usePanel("手部追踪启动失败，已保留面板。") }
      return
    }
    if current() { state.usePanel("手部追踪已中断，已切回面板。") }
  }

  func run(_ state: RingProjection) async {
    guard state.handsActive, let ticket = state.gestures.ticket else { return }
    var last = CACurrentMediaTime()
    #if DEBUG && targetEnvironment(simulator)
      var demoTime = 0.0
    #endif
    while !Task.isCancelled && state.handsActive && state.gestures.ticket == ticket {
      do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
      guard !Task.isCancelled, state.handsActive, state.gestures.ticket == ticket else { return }
      let now = CACurrentMediaTime()
      let seconds = now - last
      last = now
      guard !suspended, state.acceptsHandInput else {
        state.gestures.reset()
        continue
      }
      #if DEBUG && targetEnvironment(simulator)
        if Self.demo {
          // Step prerecorded input time independently of simulator frame stalls.
          let dt = min(0.05, seconds)
          demoTime += dt
          if state.demo != nil {
            tourPlayback(state, now: demoTime)
          } else {
            playback(state, now: demoTime)
          }
          state.gestures.tick(state, now: demoTime, seconds: dt)
          continue
        }
      #endif
      guard let provider, provider.state != .stopped else {
        state.usePanel("手部追踪已中断，已切回面板。")
        return
      }
      guard provider.state == .running, state.eye?() != nil else {
        state.gestures.reset()
        continue
      }
      state.gestures.tick(state, now: now, seconds: seconds)
    }
  }

  #if DEBUG && targetEnvironment(simulator)
    static var tourPreview: Bool {
      VisionWorkspaceRuntime.isOfflinePreview
        && CommandLine.arguments.contains("--ui-preview-assembly-hands")
    }
    static var demo: Bool {
      tourPreview
        || (VisionWorkspaceRuntime.isOfflinePreview
          && CommandLine.arguments.contains("--ui-preview-hands"))
    }

    // Synthetic sensor readings only. The normal gesture path moves the
    // observer and pauses/resumes playback, including simultaneous input.
    private func tourPlayback(_ state: RingProjection, now: Double) {
      let travel = (1.1..<3.15).contains(now)
      let orbit = (4.7..<8.8).contains(now)
      let turnBack = (9.5..<11.9).contains(now)
      let toggle = (5.0..<6.35).contains(now) || (9.8..<10.85).contains(now)
      let onset: Double = travel ? 1.1 : orbit ? 4.7 : 9.5
      let gain = Float(min(1, max(0, (now - onset - 0.12) * 3)))
      let palm = SIMD3<Float>(travel ? 0.034 : orbit ? 0.084 : -0.079, 0, travel ? -0.087 : 0)
      let left = RingFingerSample(
        time: now, palm: palm * gain, index: 0.070,
        middle: travel ? 0.012 : 0.081, ring: orbit || turnBack ? 0.013 : 0.074)
      let right = RingFingerSample(
        time: now, palm: .zero, index: 0.068,
        middle: toggle ? 0.010 : 0.082, ring: 0.065)
      state.gestures.receive(.left, left, eye: matrix_identity_float4x4, state: state, now: now)
      state.gestures.receive(.right, right, eye: matrix_identity_float4x4, state: state, now: now)
    }

    // Explicit simulator-only walkthrough. Both samples enter the normal
    // recognition, rate limiting, contact and view movement code paths.
    private func playback(_ state: RingProjection, now: Double) {
      typealias V = SIMD3<Float>
      let start: Double
      let left: V
      let right: V
      let confirm = (11.5..<13.2).contains(now)
      switch now {
      case ..<3.4:
        start = 0
        left = [0.046, 0, 0]
        right = [0, 0.093, 0]
      case ..<7.4:
        start = 3.4
        left = [-0.044, 0, 0]
        right = [0, 0, -0.102]
      case ..<11.5:
        start = 7.4
        left = [0.039, 0, 0]
        right = [0, -0.086, 0]
      case 13.2..<17:
        start = 13.2
        left = [-0.04, 0, 0]
        right = [0, 0.086, 0]
      default:
        start = 11.5
        left = .zero
        right = .zero
      }
      let offset = Float(min(1, max(0, (now - start - 0.6) * 3)))
      for side: RingGesture.Side in [.left, .right] {
        let v = side == .left ? left : right
        let close = now - start > 0.35
        let sample = RingFingerSample(
          time: now, palm: v * offset, index: 0.073,
          middle: close && v != .zero ? 0.010 : 0.085,
          ring: close && confirm && side == .right ? 0.012 : 0.069)
        state.gestures.receive(side, sample, eye: matrix_identity_float4x4, state: state, now: now)
      }
    }
  #endif
}
