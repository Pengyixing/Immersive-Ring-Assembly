import Foundation
import GameController
import Observation
import simd

// PS VR2 Sense exposes two spatial controllers. On *each* hand A is the
// lower face button (square/cross), B the upper one (triangle/circle).
nonisolated struct RingSensePad: Equatable {
  var stick: SIMD2<Float> = .zero
  var lower = false
  var upper = false
  var grip = false
  var click = false

  var axis: SIMD2<Float> {
    let length = simd_length(stick)
    let dead: Float = 0.16
    guard length.isFinite, length > dead else { return .zero }
    let magnitude = (min(length, 1) - dead) / (1 - dead)
    // Radial dead zone, gentle small adjustments, full travel at the rim.
    return stick / length * (magnitude * (0.5 + 0.5 * magnitude))
  }
  var neutral: Bool { axis == .zero && !lower && !upper && !grip && !click }

  @MainActor static func read(_ controller: GCController?) -> Self {
    guard let input = controller?.input.capture(), let stick = input.dpads[.thumbstick] else {
      return Self()
    }
    return Self(
      stick: [stick.xAxis.value, stick.yAxis.value],
      lower: input.buttons[.a]?.pressedInput.isPressed == true,
      upper: input.buttons[.b]?.pressedInput.isPressed == true,
      grip: input.buttons[.grip]?.pressedInput.isPressed == true,
      click: input.buttons[.thumbstickButton]?.pressedInput.isPressed == true)
  }
}

@MainActor @Observable final class RingSense {
  let haptics = RingSenseHaptics()
  var enabled = true {
    didSet { if !enabled { invalidate() } }
  }
  var pitchEnabled = true
  private(set) var leftConnected = false
  private(set) var rightConnected = false
  private(set) var unidentified = false
  private(set) var waiting = false
  private(set) var revision = 0
  var connected: Bool { leftConnected || rightConnected }

  private(set) var leftPad = RingSensePad()
  private(set) var rightPad = RingSensePad()
  private(set) var clamp: RingSenseClamp?
  private(set) var waitingForRight = false
  @ObservationIgnored private var armed = false

  func exitClamp() {
    clamp = nil
    rearm()
  }

  func rearm() {
    armed = false
    haptics.reset()
    clamp?.reset()
    if waitingForRight { waitingForRight = false }
    if leftPad != RingSensePad() { leftPad = RingSensePad() }
    if rightPad != RingSensePad() { rightPad = RingSensePad() }
    if waiting { waiting = false }
  }

  func invalidate() {
    haptics.disconnect()
    revision += 1
    leftConnected = false
    rightConnected = false
    unidentified = false
    exitClamp()
  }

  enum Side { case left, right, unspecified }

  // Constructing ARKit.Accessory for chirality alone opens the tracking service.
  // A developer assertion there terminates the app outside Swift error handling.
  // The exercise only needs GameController buttons and haptics.
  static func side(
    lower: String?, upper: String?, vendor: String? = nil
  ) -> Side {
    // Match the base symbol, ignoring modifiers like ".circle.fill". In
    // particular, "a.circle" and "b.circle" do not identify either hand.
    func symbol(_ name: String?) -> String {
      String(name?.lowercased().split(separator: ".").first ?? "")
    }
    let a = symbol(lower)
    let b = symbol(upper)
    let name = vendor?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let left = a == "square" || b == "triangle" || name.hasSuffix("(l)") || name.hasSuffix("(left)")
    let right = a == "xmark" || b == "circle" || name.hasSuffix("(r)") || name.hasSuffix("(right)")
    guard left != right else { return .unspecified }
    return left ? .left : .right
  }

  // One SwiftUI task per foreground session / hardware change. Do not depend
  // on the order in which the two controllers reappear.
  func run(in state: RingProjection, revision token: Int) async {
    guard !Task.isCancelled, revision == token, state.canUseSense else { return }
    var left: GCController?
    var right: GCController?
    var unknown = false
    for controller in GCController.controllers()
    where controller.productCategory == GCProductCategorySpatialController {
      let input = controller.input
      guard input.dpads[.thumbstick] != nil else { continue }
      // System remaps affect how the pad is played, not its physical side.
      let physical = input.unmapped ?? input
      switch Self.side(
        lower: physical.buttons[.a]?.sfSymbolsName ?? input.buttons[.a]?.sfSymbolsName,
        upper: physical.buttons[.b]?.sfSymbolsName ?? input.buttons[.b]?.sfSymbolsName,
        vendor: controller.vendorName)
      {
      case .left: if left == nil { left = controller }
      case .right: if right == nil { right = controller }
      case .unspecified: unknown = true
      }
    }
    guard !Task.isCancelled, revision == token, state.canUseSense else { return }
    leftConnected = left != nil
    rightConnected = right != nil
    unidentified = unknown
    rearm()
    haptics.connect(
      left: left.flatMap(RingControllerMotor.init),
      right: right.flatMap(RingControllerMotor.init))
    #if DEBUG && targetEnvironment(simulator)
      if !connected && state.inPractice && VisionWorkspaceRuntime.isOfflinePreview
        && CommandLine.arguments.contains("--ui-preview-sense-clamp")
      {
        previewClamp(in: state)
        return
      }
    #endif
    guard connected else { return }

    var last = ContinuousClock.now
    while !Task.isCancelled && revision == token && state.canUseSense {
      do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
      guard !Task.isCancelled, revision == token, state.canUseSense else { return }
      let now = ContinuousClock.now
      let dt = last.duration(to: now).components
      last = now
      receive(
        left: .read(left), right: .read(right),
        seconds: Double(dt.seconds) + Double(dt.attoseconds) * 1e-18, in: state)
    }
  }

  #if DEBUG && targetEnvironment(simulator)
    // Render the help and hold indicators from synthetic input, without
    // marking hardware connected or directly modifying the exercise pose.
    private func previewClamp(in state: RingProjection) {
      func frame(_ pad: RingSensePad = .init(), left: RingSensePad = .init()) {
        receive(left: left, right: pad, seconds: 0.05, in: state)
      }
      frame()
      frame(.init(click: true))
      frame()
      frame(left: .init(click: true))
      frame()
      guard CommandLine.arguments.contains("--sense-preview-grab") else { return }
      frame(.init(upper: true, grip: true))
      frame()
      for pad in [RingSensePad(stick: [0, 1], grip: true), .init(stick: [0, 1]),
                  .init(stick: [0, -1], grip: true)] {
        for _ in 0..<600 {
          frame(pad)
          if clamp?.intent == .stopped { break }
        }
        frame()
      }
      for _ in 0..<9 { frame(.init(lower: true)) }
    }
  #endif

  func receive(left: RingSensePad, right: RingSensePad, seconds: Double, in state: RingProjection) {
    guard state.canUseSense, seconds.isFinite, seconds > 0, seconds < 0.25 else {
      rearm()
      return
    }
    // A held button must never resume a demo or move the observer on entry,
    // reconnection, mode switch, station change, or returning from the background.
    guard armed else {
      let held = !left.neutral || !right.neutral
      if waiting != held { waiting = held }
      armed = !held
      if armed && state.inPractice { haptics.observe(state.sceneHand, seconds: 0) }
      return
    }
    let priorLeft = leftPad
    let priorRight = rightPad
    // Resting stick noise must not keep the SwiftUI walk panel redrawing.
    let visibleLeft = left.neutral ? RingSensePad() : left
    let visibleRight = right.neutral ? RingSensePad() : right
    if visibleLeft != leftPad { leftPad = visibleLeft }
    if visibleRight != rightPad { rightPad = visibleRight }
    // R3 transfers only the right channel. Keep left-hand travel continuous,
    // even if the right stick was pushed off centre while clicking it.
    if state.inPractice && right.click && !priorRight.click && !waitingForRight {
      if let clamp { clamp.toggleRightStick() }
      else { clamp = RingSenseClamp() }
      waitingForRight = true
    }
    if waitingForRight && right.neutral { waitingForRight = false }
    if left.click && !priorLeft.click {
      if let clamp {
        if clamp.driving { clamp.showKeys.toggle() }
        else {
          exitClamp()
          state.showWalk = true
          return
        }
      } else {
        state.showWalk.toggle()
      }
    }
    let move = left.axis
    var inputs: [RingWalk.Input] = []
    if move != .zero { inputs.append(.translate(move)) }
    if left.upper != left.lower { inputs.append(.height(left.upper ? 1 : -1)) }
    clamp?.tick(
      state, pad: waitingForRight ? RingSensePad() : right, previous: priorRight,
      fine: left.grip, seconds: seconds)
    // Read the resolved offline pose, including a lock finishing while R3 is in look mode.
    if state.inPractice { haptics.observe(state.sceneHand, seconds: seconds) }
    if !state.controllingClamp && !waitingForRight {
      if right.lower && !priorRight.lower {
        if let demo = state.demo {
          if !demo.scrubbing { demo.toggle() }
        } else {
          state.guide.toggle()
        }
      }
      if state.demo != nil && right.click && !priorRight.click {
        state.selectDemoView(.guided)
        return
      }
      if right.upper && !priorRight.upper {
        if state.inPractice && right.grip { state.setStation(state.station) }
        else { state.faceYoke(fromController: true) }
        return
      }
      let look = right.axis
      if look.x != 0 { inputs.append(right.grip ? .orbit(look.x) : .yaw(look.x)) }
      if pitchEnabled && look.y != 0 { inputs.append(.pitch(look.y)) }
    }
    if !inputs.isEmpty {
      state.navigate(inputs, seconds: seconds, slow: left.grip || state.slowWalk)
    }
  }
}
