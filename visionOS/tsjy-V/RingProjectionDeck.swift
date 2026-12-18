import SwiftUI
import simd

struct RingProjectionDeck: View {
  @Bindable var state: RingProjection
  @Environment(AppModel.self) private var app
  @Environment(\.openImmersiveSpace) private var enter
  @Environment(\.dismissImmersiveSpace) private var leave
  @Environment(\.dismissWindow) private var dismissWindow
  @Environment(\.openWindow) private var openWindow
  @State private var returnWorkspace = false
  @State private var returnPalm = false
  @State private var visible = false
  @State private var width = ""
  @State private var page = 0
  @State private var fine = false
  private var ready: Bool { state.stage == .ready }

  var body: some View {
    VStack(spacing: 14) {
      HStack(spacing: 12) {
        if !ready {
          VStack(alignment: .leading, spacing: 3) {
            Label("盾构隧道 · 空间拼装", systemImage: "view.3d").font(.title3.bold())
            Text("离线训练   /   不发送设备指令").font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          BeamShareButton()
        }
        Picker(
          "进入方式",
          selection: Binding(
            get: { state.experience },
            set: { mode in
              state.experience = mode
              page = state.single ? 1 : 0
            })
        ) {
          ForEach(RingExperience.allCases, id: \.self) { m in Text(m.rawValue).tag(m) }
        }.labelsHidden().pickerStyle(.segmented).frame(width: 380)
          .disabled(
            state.capture != nil || state.trial != nil || (!ready && state.stage != .closed))
        Spacer(minLength: 2)
        if state.trial != nil {
          Button("退出试贴") { state.endPreview() }.tint(.teal)
        } else if ready {
          if state.full {
            Button("重置视向") {
              state.resetView()
              state.recall(state.panelSide)
            }
          } else {
            Button(state.showTools ? "返回操控" : "放置与对位") {
              state.cancel()
              state.showTools.toggle()
            }
          }
        }
        if ready && !state.showTools {
          if state.demo != nil {
            Button(state.handsActive ? "切回面板" : "召回面板") {
              state.usePanel()
              state.showWalk = true
              state.recall(state.panelSide)
            }
            Button("返回练习") { state.endDemo() }.tint(.teal)
          } else if state.handsActive {
            Button("切回面板") { state.usePanel() }.tint(.teal)
          } else {
            Button("召回面板") {
              if state.full { state.showWalk = true }
              state.recall(state.panelSide)
            }.tint(.teal)
          }
        }
        if state.stage == .closed {
          if state.full {
            Button {
              Task { await launch(automatic: true) }
            } label: {
              Label("自动拼装", systemImage: "play.fill")
            }.buttonStyle(.borderedProminent).tint(.teal).accessibilityIdentifier("projection.demo")
          }
          Button(state.full ? "进入现场" : "开始投射") { Task { await launch() } }
            .tint(state.full ? .gray : .teal).accessibilityIdentifier(
              "projection.launch")
        } else {
          Button("退出空间") { Task { await exitSpace() } }
            .disabled(state.stage == .opening || state.stage == .closing)
        }
      }
      if ready {
        if state.showTools && !state.full {
          Divider()
          tools
          Label(
            state.placement.widthLabel, systemImage: state.placement.fixed ? "lock.fill" : "ruler")
        }
        if state.trial != nil {
          HStack(spacing: 18) {
            Label("照片试贴  /  仅供正面对照", systemImage: "photo")
            Spacer()
            Text("━ 照片识别").foregroundStyle(.yellow)
            Text("━ 钳体模型").foregroundStyle(.mint)
          }.font(.callout)
        }
      } else if state.stage == .closed {
        Divider()
        HStack(spacing: 22) {
          Image(state.single ? "RingHousing.jpg" : "RingFace.jpg").resizable().scaledToFill()
            .frame(width: 330, height: 182).clipShape(RoundedRectangle(cornerRadius: 18))
          VStack(alignment: .leading, spacing: 10) {
            Text(state.full ? "先看一环拼装，再亲手练习" : state.single ? "与静止的举重钳对照" : "在空地上放置整机").font(
              .title2.bold())
            Text(
              state.full
                ? "点「自动拼装」，从吊机卸片到 K 块封顶，连续看完 10 片的安装过程。"
                : state.single
                  ? "只显示钳体和锁销。在「放置与对位」中选取箱体三个角点，校准位置、朝向和大小。" : "透视环境中的 1∶10 剖视模型。可更改比例、点选地面或与实物对位。"
            )
            .fixedSize(horizontal: false, vertical: true)
            Text(
              state.full
                ? "点「进入现场」可用面板或双手手势练习。左手漫游，右手控钳。" : "捏住操控板下方的青色横条移位。找不到面板时，低头点「召回面板」。"
            )
            .foregroundStyle(.secondary).fixedSize(
              horizontal: false, vertical: true)
          }
        }
      } else {
        ProgressView("正在切换空间…").padding(24)
      }
      if !state.message.isEmpty {
        Text(state.message).font(.callout.weight(.medium)).foregroundStyle(.yellow)
      }
    }
    .padding(ready && !state.showTools ? 13 : 24).frame(width: 966).background(
      .black.opacity(0.38), in: RoundedRectangle(cornerRadius: 36)
    )
    .glassBackgroundEffect(
      in: RoundedRectangle(cornerRadius: 36),
      displayMode: ready && !state.showTools ? .never : .always
    )
    .onAppear {
      visible = true
      if state.stage == .closed && !VisionWorkspaceRuntime.isOfflinePreview {
        state.experience = .interior
      }
      if let mm = state.placement.widthMM { width = String(format: "%g", mm) }
      page = state.single ? 1 : 0
    }
    .onChange(of: state.stage) { _, stage in
      if stage == .ready && !VisionWorkspaceRuntime.isOfflinePreview {
        if state.workspaceShown {
          returnWorkspace = true
          dismissWindow(id: "workspace")
        }
        if state.palmShown {
          returnPalm = true
          dismissWindow(id: "siteRing")
        }
      }
      if stage == .closed { restoreWindows() }
    }
    .onDisappear {
      visible = false
      restoreWindows()
      Task { await exitSpace() }
    }
    .task {
      #if DEBUG
        guard VisionWorkspaceRuntime.isOfflinePreview,
          CommandLine.arguments.contains("--ui-preview-projection")
        else { return }
        dismissWindow(id: "workspace")
        if CommandLine.arguments.contains("--ui-preview-interior") {
          state.experience = .interior
          if CommandLine.arguments.contains("--ui-preview-gallery") { state.station = .gallery }
          if CommandLine.arguments.contains("--ui-preview-crown") { state.station = .crown }
          if CommandLine.arguments.contains("--ui-preview-supply") { state.station = .supply }
          if CommandLine.arguments.contains("--ui-preview-center") { state.station = .center }
        }
        if CommandLine.arguments.contains("--ui-preview-contact")
          || CommandLine.arguments.contains("--ui-preview-slow")
        {
          var input: Set<RingHand.Jog> = [.forward]
          for _ in 0..<100 {
            state.sceneHand.control(0.04, buttons: &input, fine: false)
            if input.isEmpty
              || (state.hand.automaticFine && CommandLine.arguments.contains("--ui-preview-slow"))
            {
              break
            }
          }
        }
        if CommandLine.arguments.contains("--ui-preview-clamp") {
          state.experience = .clamp
          page = 1
        }
        if CommandLine.arguments.contains("--ui-preview-projection-menu") { return }
        try? await Task.sleep(for: .milliseconds(650))
        if visible && !Task.isCancelled {
          await launch(automatic: CommandLine.arguments.contains("--ui-preview-assembly-demo"))
          if CommandLine.arguments.contains("--ui-preview-registration")
            || CommandLine.arguments.contains("--ui-preview-photo")
          {
            page = 1
            state.showTools = true
          }
        }
      #endif
    }
  }
  private func restoreWindows() {
    if returnWorkspace {
      returnWorkspace = false
      openWindow(id: "workspace")
    }
    if returnPalm {
      returnPalm = false
      openWindow(id: "siteRing", value: "assembly")
    }
  }
  private func launch(automatic: Bool = false) async {
    guard state.stage == .closed else { return }
    guard app.immersiveSpaceState == .closed else {
      state.message = "请先退出全景空间，再开始投射。"
      return
    }
    state.message = ""
    state.demoOnOpen = automatic && state.full
    state.stage = .opening
    state.showTools = false
    switch await enter(id: "ringProjectionSpace") {
    case .opened:
      if state.stage == .opening { state.stage = .loading }
      if !visible { await exitSpace() }
    case .userCancelled: state.finish()
    default:
      state.finish()
      state.message = "无法进入投射空间，请退出其他沉浸空间后重试。"
    }
  }
  private func exitSpace() async {
    guard state.stage == .ready || state.stage == .loading else { return }
    state.stage = .closing
    state.cancel()
    await leave()
    if state.stage == .closing { state.finish() }
  }
  @ViewBuilder private var tools: some View {
    if state.capture == nil {
      HStack {
        Picker("位置", selection: $page) {
          Text("空间放置").tag(0)
          Text("实物对位").tag(1)
          Text("手动微调").tag(2)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 419)
        Spacer()
        Toggle("钳体轮廓", isOn: $state.outline).toggleStyle(.button)
        Text("钳体").foregroundStyle(.secondary)
        Slider(value: $state.opacity, in: (state.outline ? 0 : 0.08)...1).frame(width: 135)
          .onChange(of: state.outline) { _, value in
            if !value && state.opacity < 0.08 { state.opacity = 0.7 }
          }
        Text(String(format: "%.0f%%", state.opacity * 100)).monospacedDigit().frame(width: 52)
      }
    }
    if state.capture == .housing || page == 1 {
      registration
    } else if state.capture == .floor {
      picking
    } else if page == 0 {
      HStack {
        Button("移到面前") { state.front() }.disabled(state.placement.fixed)
        if !state.single {
          Button("点选地面") { state.begin(.floor) }.disabled(state.placement.fixed)
          Picker("比例", selection: $state.placement.sceneScale) {
            ForEach([10, 5, 2, 1], id: \.self) { n in Text("1∶\(n)").tag(1 / Float(n)) }
          }.labelsHidden().pickerStyle(.segmented).frame(width: 330)
            .disabled(state.placement.fixed || state.placement.fit != nil)
            .onChange(of: state.placement.sceneScale) { _, _ in state.front() }
        } else {
          Text("单钳按建模原尺寸放置，实物宽度可在对位页输入。").foregroundStyle(.secondary)
        }
        Spacer()
        lock
      }
      if !state.single {
        HStack {
          Text("场景不透明度")
          Slider(value: $state.surroundings, in: 0.1...1)
          Text(String(format: "%.0f%%", state.surroundings * 100)).monospacedDigit().frame(
            width: 58)
        }
      }
      Text(state.placement.fit == nil ? "可在「手动微调」里移动或转动模型。锁定后仍可操作钳头。" : "已套用实物对位。解锁后选择「移到面前」可解除对位。")
        .foregroundStyle(.secondary)
    } else {
      HStack {
        Text("以模型正面为准")
        Spacer()
        Toggle("精调", isOn: $fine).toggleStyle(.button)
        Button("清零微调") {
          state.placement.offset = .zero
          state.placement.angles = .zero
        }
        .disabled(state.placement.fixed)
        lock
      }
      HStack(spacing: 32) {
        VStack {
          axis(2, "左右", false)
          axis(1, "高低", false)
          axis(0, "前后", false)
        }
        VStack {
          axis(1, "转向", true)
          axis(2, "俯仰", true)
          axis(0, "侧倾", true)
        }
      }.disabled(state.placement.fixed)
    }
  }
  private var lock: some View {
    Button {
      state.placement.fixed.toggle()
    } label: {
      Label(
        state.placement.fixed ? "解锁位置" : "锁定位置",
        systemImage: state.placement.fixed ? "lock.fill" : "lock.open")
    }
  }
  private func axis(_ i: Int, _ label: String, _ rotation: Bool) -> some View {
    let sign: Float = i == 2 && !rotation ? -1 : 1
    let step: Float = rotation ? (fine ? 0.25 : 5) : (fine ? 0.005 : 0.10)
    let value = Binding<Float>(
      get: { sign * (rotation ? state.placement.angles[i] : state.placement.offset[i]) },
      set: { x in
        if rotation {
          state.placement.angles[i] = x * sign
        } else {
          state.placement.offset[i] = x * sign
        }
      })
    let limit: Float = rotation ? 180 : 15
    return HStack(spacing: 8) {
      Text(label)
      Button {
        value.wrappedValue = max(-limit, value.wrappedValue - step)
      } label: {
        Image(systemName: "minus")
      }
      Slider(value: value, in: (-limit)...limit, step: step)
      Button {
        value.wrappedValue = min(limit, value.wrappedValue + step)
      } label: {
        Image(systemName: "plus")
      }
      Text(String(format: rotation ? "%+.2f°" : "%+.3f m", value.wrappedValue)).font(
        .caption.monospacedDigit()
      ).frame(width: 94)
    }
  }
  private var registration: some View {
    HStack(spacing: 22) {
      RingReference(state: state, review: app.arReview, locked: state.capture != nil)
      VStack(alignment: .leading, spacing: 10) {
        if state.capture != nil {
          picking
        } else {
          Text("中央箱体  ·  三点对位").font(.title3.bold())
          Text("对静止实物依次选左上 A、右上 B、左下 C。未填实宽时，按头显取点估算。").font(.callout).fixedSize(
            horizontal: false, vertical: true)
          HStack {
            TextField("AB 实宽（毫米）", text: $width).textFieldStyle(.roundedBorder).keyboardType(
              .decimalPad)
            Button("应用") { setWidth() }.disabled(width.isEmpty)
            if state.placement.widthMM != nil {
              Button("清除") {
                width = ""
                setWidth()
              }
            }
          }
          HStack {
            Button("开始选三点") {
              if !width.isEmpty {
                setWidth()
                guard
                  Float(width.trimmingCharacters(in: .whitespacesAndNewlines))
                    == state.placement.widthMM,
                  state.placement.widthMM != nil
                else { return }
              }
              state.begin(.housing)
            }.buttonStyle(.borderedProminent).tint(.teal)
            lock
          }
          if let fit = state.placement.fit {
            Text(
              String(
                format: "取点宽 %.0f mm  ·  高 %.0f mm  ·  高度差 %+.0f mm", fit.measured * 1000,
                fit.measuredHeight * 1000,
                (fit.measuredHeight - state.placement.scale * RingRegistration.height) * 1000)
            ).font(.caption)
          }
          Text("按当前钳姿贴合，重新取点将替换原位置。").font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }
  private func setWidth() {
    do {
      let input = width.trimmingCharacters(in: .whitespacesAndNewlines)
      try state.placement.setWidth(input.isEmpty ? nil : (Float(input) ?? .nan))
      state.message = input.isEmpty ? "已清除输入实宽。" : "实宽已应用到单钳和实物对位。"
    } catch { state.message = error.localizedDescription }
  }
  private var picking: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        state.capture == .floor
          ? "请选择地面放置点" : ["A  ·  左上角", "B  ·  右上角", "C  ·  左下角"][min(2, state.marks.count)]
      )
      .font(.title.bold()).foregroundStyle(.mint)
      Text(state.surfaces ? "注视真实表面，轻捏确认。若无响应，请换个角度让头显扫描表面。" : "正在扫描，请缓慢观察目标表面…")
      HStack {
        if !state.marks.isEmpty {
          Button("撤回一点") { state.marks.removeLast() }
        }
        Button("取消选取") { state.cancel() }
      }
    }
  }
}
