import SwiftUI
import simd

// Navigation and jogging use independent gestures and clocks. A change of
// viewpoint never takes ownership of the hand's direction keys or its timers.
struct RingWalkPanel: View {
  @Bindable var state: RingProjection
  @Environment(\.scenePhase) private var phase
  @State private var held: RingWalk.Input?
  #if DEBUG && targetEnvironment(simulator)
    @State private var mapping = VisionWorkspaceRuntime.isOfflinePreview &&
      CommandLine.arguments.contains("--ui-preview-sense-keys")
  #else
    @State private var mapping = false
  #endif
  @GestureState private var onPad = false
  private let ink = Color(red: 0.45, green: 0.83, blue: 1)
  private var moving: Bool { held != nil && state.canWalk && phase == .active }
  private var stick: SIMD2<Float> {
    if case .translate(let p) = held { return p }
    return state.sense.leftPad.axis
  }

  private func highlighted(_ input: RingWalk.Input) -> Bool {
    if held == input { return true }
    let left = state.sense.leftPad
    let right = state.sense.rightPad
    switch input {
    case .height(let sign): return left.upper != left.lower && (sign > 0) == left.upper
    case .yaw(let sign): return !right.grip && sign * right.axis.x > 0
    case .orbit(let sign): return right.grip && sign * right.axis.x > 0
    default: return false
    }
  }

  private var help: String {
    if state.sense.waiting || state.sense.waitingForRight { return "请松开按键并让摇杆回中" }
    if mapping {
      if !state.sense.enabled { return "打开「自动接入」后识别已连接的手柄" }
      return state.sense.connected ? "按住 L1 精细观察 · 松开恢复原速度" : "在系统蓝牙中连接左右手柄，进入隧道后自动识别"
    }
    if moving { return "松开即停" }
    if state.sense.rightPad.grip { return "R1 · 左右推右摇杆绕钳观察" }
    if state.sense.leftPad.grip { return "L1 · 临时慢速，松开恢复原速度" }
    if state.sense.pitchEnabled && state.sense.rightPad.axis.y != 0 {
      let pitch = state.demo?.view.pitch ?? state.observer.pitch
      return String(format: "俯仰 %+.1f°  ·  按 ○ 回平并面向钳头", pitch * 180 / .pi)
    }
    if let demo = state.demo {
      return demo.viewpoint == .guided
        ? "移动即接管视角 · 不影响播放"
        : "自由观察 · 点「自动选位」恢复跟随"
    }
    if state.sense.rightConnected { return "R3 进入控钳 · 控钳时按 L3 查看按键" }
    return "按住方向盘移动 · 蓝色横条拖动面板"
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 10) {
        Label("自由观察", systemImage: "figure.walk").font(.headline).lineLimit(1).minimumScaleFactor(
          0.8
        ).foregroundStyle(ink)
        Spacer()
        Picker("移动速度", selection: $state.slowWalk) {
          Text("常速").tag(false)
          Text("慢速").tag(true)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 144)
        Button {
          release()
          state.showWalk = false
        } label: {
          Image(systemName: "minus")
        }.accessibilityLabel("收起漫游面板")
      }
      // Track the observer's real leans too, without steering the model.
      TimelineView(.animation(minimumInterval: 0.125, paused: !state.canWalk)) { _ in
        HStack {
          let delta = state.eyePosition - state.walkLimits.yoke
          Text(String(format: "距钳头 %.2f m", simd_length(delta)))
          Spacer()
          Text(String(format: "高差 %+.2f m", delta.y))
        }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
      }
      Button {
        release()
        mapping.toggle()
      } label: {
        HStack(spacing: 9) {
          Label("PS VR2", systemImage: "gamecontroller.fill").bold()
          Text(connection).foregroundStyle(state.sense.connected ? ink : .secondary)
          Spacer(minLength: 0)
          Text(mapping ? "方向盘" : "按键")
          Image(systemName: mapping ? "chevron.left" : "chevron.right")
        }.font(.callout).lineLimit(1).minimumScaleFactor(0.76)
      }.accessibilityIdentifier("ring.sense.mapping")
      if mapping {
        RingSenseGuide(state: state)
      } else {
        HStack(spacing: 18) {
          joystick
          VStack(spacing: 10) {
            key(.height(1), "上升", "arrow.up.to.line", height: 92)
            key(.height(-1), "下降", "arrow.down.to.line", height: 92)
          }
        }
        HStack(spacing: 9) {
          key(.yaw(-1), "左转", "rotate.left")
          Button("面向钳头") {
            release()
            state.faceYoke()
          }.tint(.blue)
          key(.yaw(1), "右转", "rotate.right")
        }
        HStack(spacing: 9) {
          key(.orbit(-1), "向左绕钳", "arrow.uturn.left")
          key(.orbit(1), "向右绕钳", "arrow.uturn.right")
        }
      }
      Divider()
      HStack(spacing: 10) {
        Button {
          release()
          state.saveView()
        } label: {
          Label("记住视角", systemImage: "bookmark").frame(maxWidth: .infinity)
        }
        Button {
          release()
          state.restoreView()
        } label: {
          Label("回到记忆", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity)
        }.disabled(state.activeBookmark == nil)
      }
      Text(state.sense.waiting || mapping ? help : state.viewHint ?? help)
        .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(state.viewHint == nil ? Color.secondary : ink)
    }.padding(20).frame(width: 404)
      .background(.black.opacity(0.57), in: RoundedRectangle(cornerRadius: 32))
      .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 32))
      .dynamicTypeSize(.xLarge)
      .task(id: moving) {
        guard moving else { return }
        var previous = ContinuousClock.now
        while !Task.isCancelled && moving {
          do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
          guard moving, !Task.isCancelled, let held else { return }
          let now = ContinuousClock.now
          let dt = previous.duration(to: now).components
          previous = now
          state.walk(held, seconds: Double(dt.seconds) + Double(dt.attoseconds) * 1e-18)
        }
      }
      .onChange(of: state.canWalk) { _, on in if !on { release() } }
      .onChange(of: state.viewRevision) { _, _ in held = nil }
      .onChange(of: state.panelRevision) { _, _ in release() }
      .onChange(of: phase) { _, p in if p != .active { release() } }
      .onDisappear { release() }
  }

  private var connection: String {
    let input = state.sense
    if !input.enabled { return "已关闭" }
    if state.gestures.ticket != nil { return "手势优先" }
    if input.waiting { return "等待回中" }
    if input.leftConnected && input.rightConnected { return "左右手已连接" }
    if input.leftConnected { return "仅左手已连接" }
    if input.rightConnected { return "仅右手已连接" }
    return input.unidentified ? "左右手未识别" : "等待连接"
  }

  private func press(_ input: RingWalk.Input) {
    guard state.canWalk, phase == .active else { return }
    if held == nil { state.walk(input, seconds: 0.024) }
    held = input
  }
  private func release() {
    if held != nil { state.viewHint = nil }
    held = nil
  }
  private func key(_ input: RingWalk.Input, _ title: String, _ symbol: String, height: CGFloat = 50)
    -> some View
  {
    RingWalkKey(
      title: title, symbol: symbol, height: height, selected: highlighted(input),
      press: { press(input) }, release: { if held == input { release() } },
      step: { state.walk(input, seconds: 0.05) })
  }

  private var joystick: some View {
    ZStack {
      Circle().fill(ink.opacity(0.08))
      Circle().stroke(ink.opacity(0.48), lineWidth: 1.5)
      Circle().stroke(ink.opacity(0.20), lineWidth: 1).padding(37)
      ForEach(0..<4, id: \.self) { n in
        Image(systemName: "chevron.up").font(.title2.bold())
          .offset(y: -82).rotationEffect(.degrees(Double(n * 90)))
      }
      Circle().fill(ink.opacity(stick == .zero ? 0.40 : 0.82))
        .frame(width: 54, height: 54).overlay(Image(systemName: "move.3d").font(.title3))
        .offset(x: CGFloat(stick.x) * 60, y: -CGFloat(stick.y) * 60)
        .allowsHitTesting(false)
    }.frame(width: 196, height: 196).contentShape(Circle()).hoverEffect()
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
          .updating($onPad) { _, value, _ in value = true }
          .onChanged { point in
            let raw = SIMD2<Float>(Float(point.location.x) - 98, 98 - Float(point.location.y))
            let r = simd_length(raw)
            guard r.isFinite, r > 12 else {
              if case .translate = held { release() }
              return
            }
            press(.translate(raw / r * min(1, (r - 12) / 60)))
          }
          .onEnded { _ in if case .translate = held { release() } }
      )
      .onChange(of: onPad) { _, v in if !v, case .translate = held { release() } }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("移动观察位置")
      .accessibilityHint("捏住前后左右方向，拖向斜角可斜向移动，松开即停")
      .accessibilityAction(named: "前进") { state.walk(.translate([0, 1]), seconds: 0.05) }
      .accessibilityAction(named: "后退") { state.walk(.translate([0, -1]), seconds: 0.05) }
      .accessibilityAction(named: "向左") { state.walk(.translate([-1, 0]), seconds: 0.05) }
      .accessibilityAction(named: "向右") { state.walk(.translate([1, 0]), seconds: 0.05) }
  }
}

private struct RingSenseGuide: View {
  let state: RingProjection
  #if DEBUG && targetEnvironment(simulator)
    @State private var feedback = VisionWorkspaceRuntime.isOfflinePreview &&
      CommandLine.arguments.contains("--ui-preview-sense-haptics")
  #else
    @State private var feedback = false
  #endif

  var body: some View {
    @Bindable var sense = state.sense
    VStack(spacing: 10) {
      HStack {
        Toggle("自动接入", isOn: $sense.enabled)
          .accessibilityIdentifier("ring.sense.enabled")
        Toggle("摇杆俯仰", isOn: $sense.pitchEnabled)
          .accessibilityIdentifier("ring.sense.pitch")
        if state.inPractice {
          Button(feedback ? "按键" : "震动") { feedback.toggle() }
            .accessibilityIdentifier("ring.sense.haptics")
        }
      }.toggleStyle(.button).tint(.blue).lineLimit(1).minimumScaleFactor(0.78)
      if feedback && state.inPractice {
        RingHapticGuide(sense: sense)
      } else {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
          row("左摇杆", "前后左右移动")
          row("△  /  □", "上升  /  下降")
          row("左握键 L1", "按住慢移、慢转")
          row("按左摇杆 L3", "收起或展开漫游面板")
          Divider()
          row("右摇杆", sense.pitchEnabled ? "左右转向、上下看" : "左右转向")
          row("右握键 R1", "按住并左右推右摇杆绕钳")
          row("○", state.demo == nil ? "面向钳头 · R1 + ○ 回站位" : "回平并面向钳头")
          row("×", state.demo == nil ? "显示或隐藏对位虚影" : "暂停、继续或合环后重播")
          row("按右摇杆 R3", state.demo == nil ? "切换观察 / 控钳" : "恢复自动选位")
        }.font(.callout).lineLimit(1).minimumScaleFactor(0.75)
      }
    }.frame(height: 320)
      .onChange(of: sense.enabled) { _, on in
        if !on { state.levelView() }
      }
      .onChange(of: sense.pitchEnabled) { _, on in
        if !on { state.levelView() }
      }
  }

  private func row(_ key: String, _ action: String) -> some View {
    GridRow {
      Text(key).fontWeight(.semibold).foregroundStyle(.cyan)
      Text(action).frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct RingHapticGuide: View {
  let sense: RingSense
  private var output: RingSenseHaptics { sense.haptics }
  private var status: String {
    if !sense.enabled { return "自动接入已关" }
    if !sense.connected { return "震动强度" }
    if !output.available { return "手柄未提供震动" }
    if output.right?.failed == true { return "右手未响应，重试" }
    if output.left?.failed == true { return "左手未响应，重试" }
    if output.left == nil { return "仅右手" }
    return output.right == nil ? "仅左手" : "左右手"
  }

  var body: some View {
    @Bindable var haptics = output
    VStack(spacing: 7) {
      HStack {
        Text(status).font(.caption).foregroundStyle(.secondary)
        Spacer(minLength: 4)
        Picker("震动强度", selection: $haptics.strength) {
          ForEach(RingSenseHaptics.Strength.allCases, id: \.self) { level in
            Text(level.rawValue).tag(level)
          }
        }.labelsHidden().pickerStyle(.segmented).frame(width: 211)
          .accessibilityIdentifier("ring.sense.strength")
      }
      let side = output.left != nil && output.right == nil ? "左手" : "右手"
      let both = (output.left != nil && output.right != nil) || !output.available
      cue(.approach, "接近管片", "\(side)轻震一下")
      cue(.collision, "碰撞限位", both ? "双手长震" : "\(side)长震")
      cue(.grabbed, "抓取成功", "\(side)一短一长")
      cue(.aligned, "对位准确", "\(side)快震三下")
    }.lineLimit(1).minimumScaleFactor(0.8)
  }

  private func cue(_ event: RingHapticCue, _ label: String, _ rhythm: String) -> some View {
    HStack {
      Text(label).fontWeight(.semibold).foregroundStyle(event == .collision ? .orange : .cyan)
      Text(rhythm).foregroundStyle(.secondary)
      Spacer(minLength: 4)
      Button("试震") { output.play(event) }
        .disabled(!output.enabled)
        .accessibilityLabel("试震，\(label)，\(rhythm)")
        .accessibilityIdentifier("ring.sense.preview.\(event.rawValue)")
    }.font(.callout)
  }
}

private struct RingWalkKey: View {
  let title: String
  let symbol: String
  let height: CGFloat
  let selected: Bool
  let press: () -> Void
  let release: () -> Void
  let step: () -> Void
  @GestureState private var down = false
  @State private var tracking = false
  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: symbol)
      Text(title).fontWeight(.semibold)
    }.lineLimit(1).minimumScaleFactor(0.8)
      .frame(maxWidth: .infinity, minHeight: height)
      .background(
        selected ? Color.blue.opacity(0.6) : .white.opacity(0.13),
        in: RoundedRectangle(cornerRadius: 15)
      )
      .contentShape(RoundedRectangle(cornerRadius: 15))
      .hoverEffect()
      .gesture(
        DragGesture(minimumDistance: 0)
          .updating($down) { _, flag, _ in flag = true }
          .onChanged { _ in
            if !tracking {
              tracking = true
              press()
            }
          }
          .onEnded { _ in
            tracking = false
            release()
          }
      )
      .onChange(of: down) { _, on in
        if !on && tracking {
          tracking = false
          release()
        }
      }
      .accessibilityElement(children: .ignore).accessibilityLabel(title)
      .accessibilityAddTraits(.isButton).accessibilityAction { step() }
  }
}
