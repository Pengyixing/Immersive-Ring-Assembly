import ImageIO
import SwiftUI

private enum SitePhoto {
  static let cache: [String: CGImage] = {
    var images = [String: CGImage]()
    for key in ["Pano", "Face", "Close", "Track"] {
      if let url = Bundle.main.url(forResource: "Ring" + key, withExtension: "jpg"),
        let src = CGImageSourceCreateWithURL(url as CFURL, nil),
        let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
      {
        images[key] = cg
      }
    }
    return images
  }()
  static func get(_ key: String) -> Image {
    guard let cg = cache[key] else { return Image(systemName: "photo.badge.exclamationmark") }
    return Image(decorative: cg, scale: 1)
  }
}
#if os(visionOS)
  import RealityKit
#endif

private let lagoon = Color(red: 0.39, green: 0.89, blue: 0.80)
private let sand = Color(red: 1, green: 0.75, blue: 0.40)
extension View {
  func ringSurface() -> some View {
    #if os(macOS)
      self.background(Color.white.opacity(0.053), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
          RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.085), lineWidth: 1)
            .allowsHitTesting(false)
        }
    #else
      self.background(.black.opacity(0.33), in: RoundedRectangle(cornerRadius: 28))
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 28))
    #endif
  }
}

struct RingWorkshop: View {
  var available: Data? = nil
  @State private var manual = true
  @State private var drive = RingHand()
  @State private var savedHand: RingHand?
  @State private var pose = RingPose()
  @State private var savedRun: RingPose?
  @State private var auto = false
  @State private var running = false
  @State private var rate = 3.0
  @State private var confirmReset = false
  @State private var evidence = false
  @State private var editing = false
  @State private var draft = RingFit.reference
  @State private var imported: Data?
  @State private var suggested: RingFit?
  @Environment(\.scenePhase) private var phase
  @GestureState private var drag = CGSize.zero
  @GestureState private var pinch = 1.0
  #if os(visionOS)
    @Environment(\.dismissWindow) private var dismissWindow
    private let gap: CGFloat = 16
  #else
    private let gap: CGFloat = 12
  #endif
  private var r: RingSession { pose.session }
  private var cloudOnly: Bool { pose.layer == 2 }
  private var onHold: Bool { !running && !r.parked }
  private var note: String {
    if cloudOnly { return "单帧估深 · 相对尺度。切回融合继续拼装。" }
    if r.done { return "K 块已嵌入两侧 B 块之间，十片合环。" }
    if r.isKey {
      switch r.phase {
      case 0: return "两块 B 已就位。只运入一片窄楔形 K 块，金色双线标出它的两端。"
      case 6: return "空车已退出。将 K 块转至拱顶，窄端朝向已装环。"
      case 7: return "对准 B1 与 B2 间的缺口，先在环前沿径向展开。"
      case 8: return "沿轴线插入 K 块，两侧斜缝逐渐收合。可切换「封顶近景」查看。"
      case 9: return "确认两侧接缝，支承后再释放举重钳，完成整环。"
      default: break
      }
    }
    if running || onHold {
      return [
        "滚道送入当前一片，到站后停止。", "吊具下降、对孔，提起本片并移至小车上方。", "落到弧形托座，收销后抬起吊具。", "小车沿轨道送片，举重钳上提让位。",
        "举重钳前伸，对孔后提离托座。",
        "空车先退回，举重钳再带片移至回转区。", "在环前调整朝向，底块保持正下方。", "对准块位并沿径向展开。", "沿隧道轴向进入目标位置。",
        "撑靴接替承托，退钳复位后才允许下一片进场。",
      ][r.phase]
    }
    if r.phase == 0 && r.panel != "SegmentA" { return "选择 B 块方向后再进片，斜面朝向顶部 K 块缺口。" }
    return [
      "滚道空闲，每次只送入一片。", "本片已到吊机下方，小车空载等候。", "核对弧形托座与管片位置，再开始下放。", "管片已由小车承托，吊具已抬离。",
      "小车已停稳，核对内弧面与中心孔。",
      "管片已离开托座，空车可以返回。", r.panel == "SegmentA" ? "确认环图中的目标块位，再开始转向。" : "B 块方向已在供片时确定。",
      "沿径向展开至安装半径。", "管片已对准缺口，再沿轴向入环。", "核对接缝。撑靴接替承托后，举重钳回到底部。",
    ][r.phase]
  }
  private var title: String {
    if cloudOnly { return "X5 可见表面" }
    if r.done { return "K 块封顶完成" }
    if onHold { return "已暂停" }
    if r.isKey && r.phase == 8 { return running ? "K 块楔入" : "拱顶缺口对位" }
    if r.selected == 0 && r.phase == 6 { return running ? "底块下放" : "底块免转向" }
    return running ? RingSession.movements[r.phase] : RingSession.names[r.phase]
  }
  private var action: String {
    if r.done { return "查看正面" }
    if running { return "暂停" }
    if onHold { return "继续" }
    if r.selected == 0 && r.phase == 6 { return "下放底块" }
    if r.isKey && r.phase == 8 { return "楔入 K 块" }
    return RingSession.actions[r.phase]
  }
  private func toggleKeyDemo() {
    pause()
    editing = false
    if let old = savedRun {
      pose = old
      savedRun = nil
    } else {
      savedRun = pose
      pose.session = .keyStart
      pose.layer = 1
      pose.palm = false
      pose.view(8)
      auto = true
      running = true
    }
  }
  var body: some View {
    if manual, RingProfile.current != nil {
      RingManual(drive: $drive, saved: $savedHand, data: imported, fit: pose.fit) {
        pause()
        manual = false
      }
      #if os(visionOS) && DEBUG
        .onAppear {
          if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-ring") {
            dismissWindow(id: "workspace")
          }
        }
      #endif
    } else {
      storyboard
    }
  }
  private var storyboard: some View {
    VStack(spacing: gap) {
      topBar
      if RingProfile.current == nil || RingSurvey.bundled == nil {
        ContentUnavailableView(
          "现场资源不完整", systemImage: "cube", description: Text("请核对配套模型、分块配置与全景点云。"))
      } else {
        HStack(spacing: gap) {
          stage
          side
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        if editing { fitBar }
        footer
      }
    }
    .padding(16)
    #if os(macOS)
      .background(
        RadialGradient(
          colors: [
            Color(red: 0.142, green: 0.18, blue: 0.20),
            Color(red: 0.049, green: 0.064, blue: 0.079),
          ], center: .center, startRadius: 5, endRadius: 640)
      )
      .environment(\.colorScheme, .dark)
      .frame(minWidth: 940, minHeight: 680)
    #else
      .dynamicTypeSize(.xLarge)
        #if DEBUG
          .onAppear {
            if VisionWorkspaceRuntime.isOfflinePreview
              && CommandLine.arguments.contains("--ui-preview-ring")
            {
              for _ in 0..<12 { pose.session.advance(40) }
              dismissWindow(id: "workspace")
            }
          }
        #endif
    #endif
    .task(id: running) {
      guard running else { return }
      var last = ContinuousClock.now
      while !Task.isCancelled && running {
        do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
        guard running, !Task.isCancelled else { return }
        let now = ContinuousClock.now
        let elapsed = last.duration(to: now).components
        last = now
        let fine = savedRun != nil && r.time >= 34 && r.time < 38.4
        pose.session.advance(
          min(0.1, Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18) * rate
            * (fine ? 0.45 : 1))
        if savedRun != nil && r.time == 3 { pose.view(5) }
        if savedRun != nil && r.time == 13.5 { pose.view(0) }
        if savedRun != nil && r.isKey && r.time == 34 && !r.done {
          pose.view(7)
        }
        if r.done || !auto && r.parked {
          pause()
          break
        }
      }
    }
    .onDisappear { pause() }
    .onChange(of: phase) { _, v in if v != .active { pause() } }
    .sheet(isPresented: $evidence) { RingEvidence() }
    .alert("清空本次拼装进度？", isPresented: $confirmReset) {
      Button("取消", role: .cancel) {}
      Button("重新拼装", role: .destructive) {
        savedRun = nil
        pose.session = RingSession()
        pose.view(0)
      }
    }
  }
  private func pause() {
    running = false
    auto = false
  }
  private var topBar: some View {
    HStack(spacing: 14) {
      Image(systemName: "cube.transparent").font(.title).foregroundStyle(lagoon)
      VStack(alignment: .leading, spacing: 3) {
        Text("盾构隧道 · 管片拼装").font(.title2.bold())
        Text("7A + 2B + K  /  单片进场  /  离线示意").font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      Button("手动操控") {
        pause()
        editing = false
        manual = true
      }
      Picker(
        "图层",
        selection: Binding(
          get: { pose.layer },
          set: { i in
            pause()
            editing = false
            pose.layer = i
            pose.view(i == 2 ? 3 : 0)
          })
      ) {
        Text("实景融合").tag(0)
        Text("精细沙盘").tag(1)
        Text("全景点云").tag(2)
      }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 360)
      Button {
        pause()
        evidence = true
      } label: {
        Label("实拍对照", systemImage: "photo.on.rectangle")
      }
    }.padding(.horizontal, 16).padding(.vertical, 11).ringSurface()
  }
  private var currentPose: RingPose {
    var p = pose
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
    RingStage(pose: currentPose, data: imported)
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
  private var side: some View {
    VStack(alignment: .leading, spacing: gap) {
      HStack {
        Text(cloudOnly ? "场景来源" : "拼装进度").foregroundStyle(.secondary)
        Spacer()
        Text(cloudOnly ? "X5" : "\(r.filled.count) / \(r.count)").font(.headline.monospacedDigit())
          .foregroundStyle(lagoon)
      }
      if cloudOnly {
        SitePhoto.get("Pano").resizable().scaledToFit().clipShape(
          RoundedRectangle(cornerRadius: 10))
        Text(imported == nil ? "原图 850 × 416 · 球面展开" : "上图为项目参考，当前为外部点云").font(.caption)
          .foregroundStyle(.secondary)
        Text(imported == nil ? "建图采样约 133 万点，界面显示抽样。" : "请核对朝向与模型比例。").font(.callout)
      } else {
        dial
      }
      Divider()
      Text(title).font(.title2.bold())
      Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(
        horizontal: false, vertical: true)
      if !cloudOnly && !r.done {
        HStack {
          Text(r.code + " · " + r.kind).bold()
          Spacer()
          Text(String(format: "%+.0f°", r.roll))
        }.foregroundStyle(sand).monospacedDigit()
        Text((r.time == 0 ? "待运  " : "承托  ") + r.owner + "   ·   待装  " + String(r.remaining)).font(
          .caption.bold()
        )
        .foregroundStyle(lagoon)
        if r.ghost && pose.overlay {
          Text(String(format: "模型偏差  %.2f m（示意）", r.displacement())).font(
            .caption.monospacedDigit()
          ).foregroundStyle(lagoon)
        }
      }
      #if os(macOS)
        if !cloudOnly && !editing && imported == nil {
          GeometryReader { proxy in
            if proxy.size.height > 70 {
              Button {
                pause()
                evidence = true
              } label: {
                SitePhoto.get(r.phase == 4 ? "Close" : (r.phase > 4 || r.done ? "Face" : "Pano"))
                  .resizable().scaledToFill()
                  .frame(width: proxy.size.width, height: min(114, proxy.size.height))
                  .clipped().clipShape(RoundedRectangle(cornerRadius: 9))
              }.buttonStyle(.plain).accessibilityLabel("查看实拍依据")
            }
          }
        } else {
          Spacer(minLength: 0)
        }
      #else
        Spacer(minLength: 0)
      #endif
      if pose.layer != 1 {
        Text(
          imported == nil
            ? "现场 X5  ·  单帧估深  ·  示意配准" : (suggested == nil ? "未认出参考场景 · 手动配准" : "同机位候选 · 请目视核对")
        ).font(.caption)
          .foregroundStyle(.secondary)
        Button(editing ? "收起配准" : "调整点云配准") {
          pause()
          draft = pose.fit
          editing.toggle()
          if !cloudOnly { pose.shell = true }
        }
      }
    }
    #if os(macOS)
      .padding(18).frame(width: 226).frame(maxHeight: .infinity, alignment: .top).ringSurface()
    #else
      .padding(22).frame(width: 296).ringSurface()
    #endif
  }
  private var dial: some View {
    ZStack {
      Circle().stroke(.white.opacity(0.12), lineWidth: 1)
      ForEach(0..<r.count, id: \.self) { i in
        let angle = Double(r.degrees(i))
        let a = angle * .pi / 180
        let filled = r.filled.contains(i)
        let selected = !r.done && i == r.selected && !filled
        let enabled = r.legal.contains(i) && !running && r.canSelect
        let span = Double(RingSession.span(i))
        let key = i == RingSession.key
        let color: Color =
          key
          ? sand
          : filled
            ? lagoon : selected ? sand : enabled ? .white.opacity(0.69) : .white.opacity(0.16)
        Circle().trim(from: 0.006, to: span / 360 - 0.006)
          .stroke(color, style: StrokeStyle(lineWidth: key ? 11 : 8, lineCap: .butt))
          .rotationEffect(.degrees(90 - angle - span / 2))
          .padding(6)
        Button {
          pose.session.choose(i)
        } label: {
          Text(RingSession.codes[i]).font(.caption.monospacedDigit()).bold().foregroundStyle(
            key ? sand : filled ? lagoon : selected ? sand : enabled ? Color.white : .secondary
          )
          .frame(width: 26, height: 26).contentShape(Circle())
        }.buttonStyle(.plain).allowsHitTesting(enabled).accessibilityAddTraits(
          enabled ? .isButton : .isStaticText
        )
        .offset(x: sin(a) * dialSize * 0.347, y: cos(a) * dialSize * 0.347)
        .accessibilityLabel(
          RingSession.codes[i] + (filled ? " 已就位" : selected ? " 已选择" : enabled ? " 可选" : ""))
      }
      Image(systemName: r.done ? "checkmark.seal.fill" : "scope").font(.title2).foregroundStyle(
        lagoon)
    }.frame(width: dialSize, height: dialSize).frame(maxWidth: .infinity)
  }
  #if os(macOS)
    private let dialSize: CGFloat = 148
  #else
    private let dialSize: CGFloat = 196
  #endif
  private var fitBar: some View {
    HStack(spacing: gap) {
      Menu(imported == nil ? "内置现场" : "外部点云") {
        Button("盾构隧道 X5") {
          imported = nil
          draft = .reference
          pose.fit = draft
        }
        Button("用本次重建或已接收点云") {
          guard let available else { return }
          imported = available
          suggested = RingBearing.candidate(available)
          draft = suggested ?? RingFit()
          if suggested == nil {
            pose.layer = 2
            pose.view(3)
          }
          pose.fit = draft
        }.disabled(available == nil)
      }
      Group {
        fit("方位", value: $draft.yaw, range: -180...180)
        fit("比例", value: $draft.scale, range: 0.3...2.4)
        fit("轴向", value: $draft.x, range: -4...4)
        fit("横向", value: $draft.y, range: -2...2)
        fit("高度", value: $draft.z, range: -2...2)
      }
      Button("应用") { pose.fit = draft }
      Button("还原") {
        draft = imported == nil ? .reference : (suggested ?? RingFit())
        pose.fit = draft
      }
    }.padding(12).ringSurface()
  }
  private func fit(_ name: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View
  {
    VStack {
      Text(name + String(format: " %+.2f", value.wrappedValue)).font(.caption.monospacedDigit())
      Slider(value: value, in: range).accessibilityLabel(name)
    }
  }
  private var footer: some View {
    VStack(spacing: gap) {
      HStack(spacing: gap) {
        Button("视角复位") {
          pose.palm = false
          pose.view(cloudOnly ? 3 : 0)
        }
        if !cloudOnly {
          Button("正视环面") { pose.view(1) }
          Menu("工位视角") {
            Button("封顶近景") { pose.view(7) }
            Button("单片进场") { pose.view(8) }
            Button("吊机卸片") { pose.view(5) }
            Button("小车交接") { pose.view(2) }
            Button("拼装回转") { pose.view(6) }
            #if os(macOS)
              Button("隧道内视角") { pose.view(4) }
            #endif
          }.fixedSize()
          Button(pose.overlay ? "隐藏虚影" : "显示虚影") { pose.overlay.toggle() }
        }
        Button(cloudOnly ? (pose.shell ? "剖开前半" : "完整点云") : (pose.shell ? "仅看作业区" : "显示外壳")) {
          pose.shell.toggle()
        }
        Spacer()
        Button(pose.palm ? "桌面尺寸" : "掌心尺寸") {
          if pose.inside { pose.view(0) }
          pose.palm.toggle()
        }
        Image(systemName: "minus.magnifyingglass")
        Slider(value: $pose.zoom, in: 0.56...2.2).frame(maxWidth: 142).accessibilityLabel("沙盘大小")
        Image(systemName: "plus.magnifyingglass")
      }
      if !cloudOnly {
        Divider()
        HStack(spacing: gap) {
          Button {
            if running {
              pause()
            } else if r.done {
              pose.view(1)
            } else {
              auto = false
              running = true
            }
          } label: {
            Label(action, systemImage: running ? "pause.fill" : r.done ? "viewfinder" : "play.fill")
              .frame(minWidth: 104)
          }.buttonStyle(.borderedProminent).tint(Color(red: 0.08, green: 0.45, blue: 0.39))
            .accessibilityIdentifier("ring.advance")
          Button("退一步") {
            pause()
            pose.session.undo()
            if r.time < 34 && savedRun != nil { pose.view(0) }
          }.disabled((r.seats.isEmpty || savedRun != nil) && r.time == 0)
          Button(savedRun == nil ? "演示 K 块" : "返回原进度") { toggleKeyDemo() }
            .accessibilityIdentifier("ring.jumpKey")
          Button("自动拼环") {
            auto = true
            running = true
          }.disabled(running || r.done)
          ProgressView(value: r.done ? 1 : r.time / RingSession.cycle).tint(lagoon).frame(
            minWidth: 72)
          Text(r.done ? "已合环" : "\(r.phase+1) / 10").monospacedDigit().foregroundStyle(.secondary)
          Menu(String(format: "%.0f×", rate)) {
            ForEach([1, 2, 3, 5, 8], id: \.self) { i in Button("\(i)×") { rate = Double(i) } }
          }.fixedSize()
          Button("重拼") {
            pause()
            confirmReset = true
          }.disabled(r.time == 0 && r.seats.isEmpty)
        }
      } else {
        Button("回到拼装") {
          pose.layer = 1
          pose.view(0)
        }
      }
    }.padding(.vertical, 14).padding(.horizontal, 18).ringSurface()
  }
}

private struct RingEvidence: View {
  @Environment(\.dismiss) private var dismiss
  @State private var i = 0
  let items = ["全景", "正面", "举重钳", "运动"]
  let sources = ["Pano", "Face", "Close", "Track"]
  let notes = [
    "固定机位的左右接缝已移到隧道方向。利用橙色机构和两侧黄栏估计朝向，单目深度没有实测比例。",
    "正面截图 · 只标出已装衬砌边缘的候选点。遮挡区不外推，待运管片与十个块位由模型补建。", "近照 · 使用现场 AR 的轮廓识别。青色为斜臂和弧板，金色为箱体，外形参照这些特征补建。",
    "倍速录像 B · 青色追踪钳座，金色追踪平台。约 33.8 秒后停止采用跟踪结果。画面位移不能换算真实行程。",
  ]
  var body: some View {
    VStack(spacing: 16) {
      HStack {
        Text("盾构隧道 · 实拍依据").font(.title2.bold())
        Spacer()
        Button("完成") { dismiss() }
      }
      Picker("素材", selection: $i) {
        ForEach(items.indices, id: \.self) { j in Text(items[j]).tag(j) }
      }.pickerStyle(.segmented).labelsHidden()
      SitePhoto.get(sources[i]).resizable().scaledToFit().frame(
        maxWidth: .infinity, maxHeight: .infinity)
      Text(notes[i]).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.secondary)
    }.padding(22).frame(width: 740, height: 570)
  }
}
