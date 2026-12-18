import SwiftUI
import simd

#if os(visionOS)
  import RealityKit
#else
  import AppKit
#endif

private let jade = Color(red: 0.34, green: 0.9, blue: 0.8)
private let amber = Color(red: 1, green: 0.74, blue: 0.38)
private typealias Jog = RingHand.Jog

extension RingHand {
  fileprivate var label: String {
    if paused { return "已暂停" }
    if ring.done { return "K 块封顶完成" }
    switch phase {
    case .pickup: return aligned ? "中心孔已对准" : "取片对孔"
    case .locking: return "锁销伸出中"
    case .carrying:
      if animating { return "空车返回中" }
      if aligned { return "已对准安装位" }
      return "带片对位"
    case .securing: return shoe == 1 ? "退销松钳" : "撑靴承托中"
    case .empty: return "空钳 · 可以叫片"
    case .supplying: return ring.owner + " · 单片配送"
    }
  }
  fileprivate var action: String {
    if ring.done { return "整环已完成" }
    if phase == .empty || phase == .supplying { return "叫片 · " + ring.code }
    if atCart { return "锁钳抓取" }
    return ring.isKey ? "支承松钳 · 封顶" : "支承并松钳"
  }
  fileprivate var status: String {
    if paused { return "已冻结模型，恢复后重新按住方向键。" }
    if ring.done { return "已装 10 片，空钳仍可自由移动。" }
    switch phase {
    case .locking: return "锁销正在进入管片中心孔。"
    case .securing: return "撑靴接替承托，退销后计入已装块位。"
    case .supplying: return "单片配送中，钳头可自由移动。"
    case .empty: return "可直接叫下一片，无需回零。"
    case .carrying, .pickup:
      if animating { return "小车返回中，带片可自由移动。" }
      if aligned { return atCart ? "已进入抓取范围，可确认锁钳。" : "已进入就位范围，可确认交接。" }
      return "对位容差  ±18 mm  /  ±0.35°"
    }
  }
}

struct RingManual: View {
  @Binding var drive: RingHand
  @Binding var saved: RingHand?
  let data: Data?
  let fit: RingFit
  let demo: () -> Void
  @State private var pose: RingPose = {
    var p = RingPose()
    p.view(6)
    p.focus = [0.012, -0.018, 0]
    p.zoom = 1.33
    return p
  }()
  @State private var fine = false
  @State private var held: Set<Jog> = []
  @State private var alert: RingAlert?
  @State private var confirm = false
  @Environment(\.scenePhase) private var scenePhase
  @GestureState private var drag = CGSize.zero
  @GestureState private var pinch = 1.0
  private var r: RingSession { drive.ring }
  private var active: Bool { !drive.paused && (!held.isEmpty || drive.animating) }
  #if os(macOS)
    private let gap: CGFloat = 10
    private let sideWidth: CGFloat = 276
    private let dial: CGFloat = 154
  #else
    private let gap: CGFloat = 14
    private let sideWidth: CGFloat = 310
    private let dial: CGFloat = 188
  #endif

  private func start(_ jog: Jog) {
    guard drive.enabled(jog), !held.contains(jog) else { return }
    held = held.filter { drive.axis($0) != drive.axis(jog) }
    var input: Set<Jog> = [jog]
    drive.control(0.016, buttons: &input, fine: fine, isolated: false)
    held.formUnion(input)
  }
  private func stop(_ jog: Jog? = nil) {
    if let jog { held.remove(jog) } else { held.removeAll() }
  }
  private func inspect() {
    alert = drive.proximity
  }
  private func togglePause() {
    stop()
    drive.pause(!drive.paused)
  }
  private func halt() {
    if active { drive.pause(true) }
    stop()
  }
  private func operate() {
    guard drive.canAct else { return }
    stop()
    drive.operateOffline()
  }
  private func run() async {
    guard active else { return }
    var last = ContinuousClock.now
    while !Task.isCancelled && active {
      do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
      guard !Task.isCancelled, active else { return }
      let now = ContinuousClock.now
      let dt = last.duration(to: now).components
      last = now
      let seconds = min(0.06, Double(dt.seconds) + Double(dt.attoseconds) * 1e-18)
      var next = drive
      var inputs = held
      next.control(seconds, buttons: &inputs, fine: fine, isolated: false)
      if inputs != held { held = inputs }
      drive = next
    }
  }
  private func view(_ id: Int) {
    pose.view(id)
    if id == 6 {
      pose.focus = [0.012, -0.018, 0]
      pose.zoom = 1.33
    }
  }
  var body: some View {
    VStack(spacing: gap) {
      header
      HStack(spacing: gap) {
        VStack(spacing: 0) {
          cameras
          stage
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        instruments
          #if os(visionOS)
            .offset(z: 130)
          #endif
      }
      bank
        #if os(visionOS)
          .offset(z: 260)
        #endif
    }
    .padding(14)
    #if os(macOS)
      .background(
        RadialGradient(
          colors: [
            Color(red: 0.124, green: 0.174, blue: 0.2),
            Color(red: 0.038, green: 0.053, blue: 0.069),
          ], center: .center, startRadius: 8, endRadius: 650)
      )
      .environment(\.colorScheme, .dark)
      .frame(minWidth: 990, minHeight: 704)
      .background(RingKeys(event: keyEvent, lost: halt))
    #else
      .dynamicTypeSize(.xLarge)
    #endif
    .task(id: active) { await run() }
    .onChange(of: drive, initial: true) { _, _ in inspect() }
    .onChange(of: held) { _, _ in inspect() }
    .onChange(of: scenePhase) { _, new in if new != .active { halt() } }
    .onDisappear { halt() }
    .alert("重新开始整环练习？", isPresented: $confirm) {
      Button("取消", role: .cancel) {}
      Button("重新开始", role: .destructive) {
        stop()
        saved = nil
        drive = RingHand()
        view(6)
      }
    }
  }

  private var header: some View {
    HStack(spacing: 14) {
      Image(systemName: "move.3d").font(.title).foregroundStyle(jade)
      VStack(alignment: .leading, spacing: 3) {
        Text("盾构隧道 · 自由操控").font(.title2.bold())
        Text("离线训练  /  7A + 2B + K  /  不连接设备").font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      Button(saved == nil ? "单练 K 块" : "返回整环") {
        stop()
        if let state = saved {
          drive = state
          saved = nil
        } else {
          saved = drive
          drive = RingHand(key: true)
          drive.assist = saved?.assist ?? false
        }
        view(6)
      }
      Button("流程演示") {
        stop()
        demo()
      }
      Menu {
        Button("本片重新取片") {
          stop()
          drive.retry()
          view(6)
        }.disabled(r.done)
        Button("整环重练", role: .destructive) {
          halt()
          confirm = true
        }
      } label: {
        Label("重练", systemImage: "arrow.counterclockwise")
      }
      .fixedSize()
      Button(action: togglePause) {
        Label(drive.paused ? "恢复" : "暂停", systemImage: drive.paused ? "play.fill" : "pause.fill")
          .fontWeight(.bold).frame(minWidth: 58)
      }.buttonStyle(.borderedProminent).tint(drive.paused ? .teal : .red).controlSize(.large)
    }.padding(.horizontal, 16).padding(.vertical, 10).ringSurface()
  }

  private var cameras: some View {
    HStack(spacing: gap) {
      Button("作业区") { view(6) }
      Button("取片") { view(2) }
      Button("正视") { view(1) }
      Button("封顶") { view(7) }
      Button("全景") { view(0) }
      Spacer()
      Menu {
        Toggle("显示外壳", isOn: $pose.shell)
        Toggle("掌心尺寸", isOn: $pose.palm)
        Button(pose.layer == 0 ? "隐藏点云" : "叠加点云") {
          pose.layer = pose.layer == 0 ? 1 : 0
          pose.shell = true
        }
      } label: {
        Image(systemName: "square.3.layers.3d")
      }.fixedSize()
      Button {
        pose.overlay.toggle()
      } label: {
        Label("AR 虚影", systemImage: pose.overlay ? "eye" : "eye.slash")
          .foregroundStyle(pose.overlay ? jade : .secondary)
      }
    }.padding(.horizontal, 12).padding(.vertical, 7).ringSurface()
  }
  private var currentPose: RingPose {
    var p = pose
    p.session = drive.ring
    p.hand = drive
    p.alert = alert
    p.fit = fit
    p.yaw += Float(drag.width) * 0.009
    p.pitch = min(1.56, max(-1.3, p.pitch + Float(drag.height) * 0.008))
    p.zoom = min(2.2, max(0.56, p.zoom * pinch))
    return p
  }
  private func orbit(_ v: CGSize) {
    pose.yaw += Float(v.width) * 0.009
    pose.pitch = min(1.56, max(-1.3, pose.pitch + Float(v.height) * 0.008))
  }
  private var stage: some View {
    RingStage(pose: currentPose, data: data)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      #if os(visionOS)
        .gesture(
          DragGesture(minimumDistance: 3).targetedToAnyEntity().updating($drag) { v, s, _ in
            s = v.gestureValue.translation
          }.onEnded { v in orbit(v.gestureValue.translation) }
        )
        .simultaneousGesture(
          MagnifyGesture().targetedToAnyEntity().updating($pinch) { v, s, _ in
            s = v.gestureValue.magnification
          }.onEnded { v in pose.zoom = min(2.2, max(0.56, pose.zoom * v.gestureValue.magnification))
          })
      #else
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 3).updating($drag) { v, s, _ in s = v.translation }.onEnded {
            v in orbit(v.translation)
          }
        )
        .simultaneousGesture(
          MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }.onEnded { v in
            pose.zoom = min(2.2, max(0.56, pose.zoom * v.magnification))
          })
      #endif
      .accessibilityLabel("三维场景，拖动旋转，双指缩放")
  }
  private var instruments: some View {
    VStack(spacing: gap) {
      HStack {
        Text(saved == nil ? "整环进度" : "K 块专项").foregroundStyle(.secondary)
        Spacer()
        Text("\(r.seats.count) / \(r.count)").bold().monospacedDigit().foregroundStyle(jade)
      }
      Spacer(minLength: 0)
      compass
      Spacer(minLength: 0)
      if pose.overlay, let aim = drive.aim {
        let offset = simd_distance(aim.current, aim.goal) / RingSession.scale
        HStack {
          Label("中心距离", systemImage: "scope").foregroundStyle(.secondary)
          Spacer()
          Text(String(format: "%.3f m", offset)).font(.headline.monospacedDigit())
            .foregroundStyle(drive.aligned ? jade : .white)
        }.font(.callout)
      }
      HStack {
        Text(drive.label).font(.headline)
        Spacer()
        if !r.done { Text(r.code + " · " + r.kind).bold().foregroundStyle(amber) }
      }
      warning
      Divider()
      table
      Button(action: operate) {
        HStack {
          Image(systemName: drive.attached ? "arrow.down.to.line" : "scope")
          Text(drive.action).bold()
          #if os(macOS)
            Text("F").font(.caption).opacity(0.75)
          #endif
        }.frame(maxWidth: .infinity, minHeight: 26)
      }.controlSize(.large).buttonStyle(.borderedProminent)
        .tint(.teal).disabled(!drive.canAct)
    }.padding(15).frame(width: sideWidth).frame(maxHeight: .infinity).ringSurface()
  }

  private var warning: some View {
    let ink: Color =
      alert == nil
      ? jade : alert?.intersecting == true ? Color(red: 1, green: 0.40, blue: 0.34) : amber
    return VStack(alignment: .leading, spacing: 5) {
      if let alert {
        HStack(spacing: 4) {
          Image(systemName: "exclamationmark.triangle.fill")
          Text(drive.cartWaiting ? "送片避让" : alert.blocked ? "接触限位" : alert.mating ? "贴合微调" : "接近预警")
            .bold()
          Spacer(minLength: 2)
          Text(alert.title).lineLimit(1).minimumScaleFactor(0.76)
        }.foregroundStyle(ink)
        HStack(spacing: 6) {
          Text(String(format: "间隙 %.0f mm", max(0, alert.gap) * 1000)).monospacedDigit()
          Spacer(minLength: 1)
          Text(drive.cartWaiting ? "移开后续送" : alert.blocked ? "请退开或换向" : "自动微调").foregroundStyle(ink)
        }.font(.caption)
      } else {
        Label("未检出干涉", systemImage: "viewfinder").foregroundStyle(ink)
        Text(drive.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      }
    }.frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
      .padding(.horizontal, 10).padding(.vertical, 6)
      .background(ink.opacity(alert == nil ? 0.065 : 0.14), in: RoundedRectangle(cornerRadius: 10))
      .overlay {
        RoundedRectangle(cornerRadius: 10).stroke(ink.opacity(alert == nil ? 0.16 : 0.65))
      }
  }
  private var compass: some View {
    ZStack {
      Circle().stroke(.white.opacity(0.12), lineWidth: 1)
      ForEach(0..<r.count, id: \.self) { i in
        let a = Double(r.degrees(i))
        let arc = Double(RingSession.span(i))
        let selected = !r.done && r.selected == i
        let selectable = drive.canChoose(i)
        let ink =
          r.seats.contains(i)
          ? jade : selected ? amber : Color.white.opacity(selectable ? 0.96 : 0.28)
        Circle().trim(from: 0.004, to: arc / 360 - 0.004)
          .stroke(ink, lineWidth: selected ? 11 : 7)
          .rotationEffect(.degrees(90 - a - arc / 2)).padding(6)
          .allowsHitTesting(false)
        Button {
          stop()
          drive.choose(i)
        } label: {
          Text(RingSession.codes[i]).font(.caption.bold()).foregroundStyle(ink)
            .frame(width: 31, height: 31).contentShape(Circle())
        }.buttonStyle(.plain).allowsHitTesting(selectable)
          .offset(x: sin(a * .pi / 180) * dial * 0.35, y: cos(a * .pi / 180) * dial * 0.35)
          .accessibilityLabel(RingSession.codes[i] + (selected ? "已选" : selectable ? "可选" : ""))
      }
      if r.done {
        Image(systemName: "checkmark.seal.fill").font(.title).foregroundStyle(jade)
      } else {
        Capsule().fill(.white).frame(width: 3, height: dial * 0.18)
          .offset(y: dial * 0.09).rotationEffect(.degrees(-Double(drive.angle)))
        Circle().fill(.white).frame(width: 9, height: 9)
        Circle().fill(amber).frame(width: 7, height: 7)
          .offset(y: dial * 0.228).rotationEffect(.degrees(-Double(r.roll)))
      }
    }.frame(width: dial, height: dial)
  }
  private func readout(_ value: Float, axis: Int, signed: Bool = false) -> String {
    let format = axis == 2 ? (signed ? "%+.1f°" : "%.1f°") : (signed ? "%+.3f" : "%.3f")
    return String(format: format, value)
  }
  private var table: some View {
    Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 6) {
      GridRow {
        Text("轴 / 米").gridColumnAlignment(.leading)
        Text("当前").frame(minWidth: 54, alignment: .trailing)
        Text(drive.attached ? "安装位" : "孔位").frame(
          minWidth: 54, alignment: .trailing)
        Text("差值").frame(minWidth: 56, alignment: .trailing)
      }.foregroundStyle(.secondary)
      ForEach(0..<3, id: \.self) { i in
        let delta = drive.delta[i]
        let within = abs(delta) <= (i == 2 ? RingHand.angularBand : RingHand.translationBand)
        GridRow {
          Text(["平移", "伸缩", "回转"][i])
          Text(readout(drive.actual[i], axis: i)).bold()
          Text(r.done ? "—" : readout(drive.target[i], axis: i)).foregroundStyle(jade)
          Text(r.done ? "—" : delta == 0 ? "✓" : readout(delta, axis: i, signed: true))
            .foregroundStyle(within ? jade : amber)
        }
      }
    }.font(.callout.monospacedDigit()).frame(maxWidth: .infinity)
  }
  private var bank: some View {
    VStack(spacing: gap) {
      HStack(spacing: gap) {
        #if os(macOS)
          Text("支持多键联动 · 松开即停").bold()
          Text("空格暂停").foregroundStyle(.secondary)
        #else
          Text("注视方向键并捏住移动，松开即停").bold()
        #endif
        Spacer()
        if pose.overlay && (drive.atCart || drive.attached) {
          Text("● 钳头").foregroundStyle(amber)
          Text(drive.atCart ? "● 对孔虚影" : "● 安装虚影").foregroundStyle(jade)
        }
        Toggle(isOn: $drive.assist) {
          Label("辅助停靠", systemImage: drive.assist ? "checkmark.circle.fill" : "circle")
        }.toggleStyle(.button).disabled(!held.isEmpty)
          .help("默认自由操控。开启后，经过当前虚影的目标轴值时停住，再按可越过。")
        Picker("速度", selection: $fine) {
          Text("自动").tag(false)
          Text("手动微调").tag(true)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 188)
      }
      HStack(spacing: gap) {
        pair("平移", .back, .forward)
        Divider().frame(height: 38)
        pair("伸缩", .retract, .extend)
        Divider().frame(height: 38)
        pair("回转", .ccw, .cw)
      }
    }.padding(.horizontal, 16).padding(.vertical, 12).ringSurface()
  }
  private func pair(_ name: String, _ a: Jog, _ b: Jog) -> some View {
    HStack(spacing: 7) {
      Text(name).font(.headline).foregroundStyle(.secondary)
      pad(a)
      pad(b)
    }.frame(maxWidth: .infinity)
  }
  private func pad(_ jog: Jog) -> some View {
    RingPad(
      jog: jog, available: drive.enabled(jog), selected: held.contains(jog),
      start: { start(jog) }, stop: { stop(jog) })
  }
}

extension RingHand.Jog {
  fileprivate var title: String { ["后退", "前进", "缩回", "伸出", "逆时针", "顺时针"][rawValue] }
  fileprivate var symbol: String {
    [
      "arrow.left", "arrow.right", "arrow.up", "arrow.down", "arrow.counterclockwise",
      "arrow.clockwise",
    ][rawValue]
  }
  fileprivate var key: String { ["A", "D", "W", "S", "Q", "E"][rawValue] }
}
private struct RingPad: View {
  let jog: Jog
  let available: Bool
  let selected: Bool
  let start: () -> Void
  let stop: () -> Void
  @GestureState private var down = false
  @State private var tracking = false
  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: jog.symbol)
      Text(jog.title).fontWeight(.semibold)
      #if os(macOS)
        Text(jog.key).font(.caption.monospaced().bold()).foregroundStyle(.secondary)
      #endif
    }
    .frame(maxWidth: .infinity, minHeight: 48)
    .background(
      (selected ? jade : .white).opacity(selected ? 0.32 : available ? 0.125 : 0.045),
      in: RoundedRectangle(cornerRadius: 13)
    )
    .overlay { RoundedRectangle(cornerRadius: 13).stroke(selected ? jade : .white.opacity(0.09)) }
    .opacity(available || selected ? 1 : 0.43)
    .contentShape(RoundedRectangle(cornerRadius: 13))
    #if os(visionOS)
      .hoverEffect()
      .gesture(
        DragGesture(minimumDistance: 0)
          .updating($down) { _, s, _ in s = true }
          .onChanged { _ in
            if !tracking {
              tracking = true
              start()
            }
          }
          .onEnded { _ in
            tracking = false
            stop()
          }
      )
      .onChange(of: down) { _, v in
        if !v && tracking {
          tracking = false
          stop()
        }
      }
    #else
      .overlay(RingPress(start: start, stop: stop))
    #endif
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(jog.title)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction {
      start()
      stop()
    }
  }
}

#if os(macOS)
  private struct RingPress: NSViewRepresentable {
    let start: () -> Void
    let stop: () -> Void
    final class Pad: NSView {
      override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
      var start: (() -> Void)?
      var stop: (() -> Void)?
      override func mouseDown(with event: NSEvent) { start?() }
      override func mouseUp(with event: NSEvent) { stop?() }
      override func mouseDragged(with event: NSEvent) {
        if !bounds.insetBy(dx: -5, dy: -5).contains(convert(event.locationInWindow, from: nil)) {
          stop?()
        }
      }
    }
    func makeNSView(context: Context) -> Pad { Pad() }
    func updateNSView(_ v: Pad, context: Context) {
      v.start = start
      v.stop = stop
    }
  }

  extension RingManual {
    fileprivate func keyEvent(_ e: NSEvent) -> Bool {
      guard !confirm else { return false }
      let key = e.charactersIgnoringModifiers?.uppercased() ?? ""
      if e.type == .keyUp {
        guard let jog = Jog.allCases.first(where: { $0.key == key }) else { return false }
        stop(jog)
        return true
      }
      guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
        return false
      }
      if key == " " || key == "F" {
        if !e.isARepeat { if key == " " { togglePause() } else { operate() } }
        return true
      }
      guard let jog = Jog.allCases.first(where: { $0.key == key }) else { return false }
      if !e.isARepeat { start(jog) }
      return true
    }
  }

  // Only observe events in the key window containing the offline control surface.
  private struct RingKeys: NSViewRepresentable {
    var event: (NSEvent) -> Bool
    var lost: () -> Void
    final class Host: NSView {
      var handler: ((NSEvent) -> Bool)?
      var lost: (() -> Void)?
      var monitor: Any?
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        guard let window else { return }
        NotificationCenter.default.addObserver(
          self, selector: #selector(deactivate),
          name: NSWindow.didResignKeyNotification, object: window)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
          guard let self, let window = self.window, window.isKeyWindow, e.window === window,
            !(window.firstResponder is NSTextView)
          else { return e }
          return self.handler?(e) == true ? nil : e
        }
      }
      @objc func deactivate() { lost?() }
      func detach() {
        NotificationCenter.default.removeObserver(self)
        if let monitor {
          NSEvent.removeMonitor(monitor)
          self.monitor = nil
        }
      }
    }
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ v: Host, context: Context) {
      v.handler = event
      v.lost = lost
    }
    static func dismantleNSView(_ v: Host, coordinator: ()) { v.detach() }
  }
#endif
