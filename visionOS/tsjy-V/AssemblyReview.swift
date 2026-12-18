import Foundation
import SwiftUI

#if os(visionOS)
    import RealityKit
#endif

/// Read-only synthetic software timing examples. No gateway or PLC dependencies.
nonisolated struct ReviewItem: Decodable {
    let name: String
    let group: String
    let elapsed: Double
    let rtt: Int
    let latency: Double
    let n: Int
    let result: String

    static func load(from bundle: Bundle = .main) -> [Self] {
        guard let url = bundle.url(forResource: "Trial002", withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let rows = try? JSONDecoder().decode([Self].self, from: data),
            rows.count == 22, rows.allSatisfy({ $0.n > 0 && $0.result == "TIMEOUT" && $0.rtt >= 0 }),
            zip(rows, rows.dropFirst()).allSatisfy({ $0.elapsed < $1.elapsed })
        else { return [] }
        return rows
    }
    var part: String {
        switch group {
        case "Turn": "回转总成"
        case "Slide": "轴向滑架"
        case "Lift": "油缸 · 示意"
        default: "泵站未建模"
        }
    }
    var stamp: String {
        String(format: "%02d:%05.2f", Int(elapsed / 60), elapsed.truncatingRemainder(dividingBy: 60))
    }
}

struct AssemblyPose: Equatable {
    var yaw: Float = -0.46
    var pitch: Float = 0.46
    var zoom = 1.0
    var ar: AssemblyAR.Phase?
    var time = 0.0
    var focus = SIMD3<Float>.zero
    var shell = true
    var highlight = ""
    static let context = Set(["Services", "Jacket", "Lining", "Socket"])
    func visible(_ group: String) -> Bool { shell || !Self.context.contains(group) }
}

struct AssemblyReview: View {
    @Environment(\.openWindow) private var openRing
    #if os(visionOS) && DEBUG
        @Environment(\.dismissWindow) private var dismissWindow
    #endif
    private static let events = ReviewItem.load()
    @State private var index = 7
    @State private var pose = AssemblyPose()
    @State private var highlightMode = ""
    @GestureState private var delta = CGSize.zero
    private let mint = Color(red: 0.64, green: 0.82, blue: 0.74)
    private let gold = Color(red: 0.96, green: 0.78, blue: 0.49)
    #if os(visionOS)
        private let spacing: CGFloat = 16
    #else
        private let spacing: CGFloat = 12
    #endif
    @Environment(\.scenePhase) private var phase
    @State private var history = false
    @State private var guided = true
    @State private var ar = AssemblyAR()
    @State private var seconds = 0.0
    @State private var target: Double?
    @State private var speed = 1.0
    @State private var panelTint = false
    @State private var demoPose = AssemblyPose(pitch: 0.54, zoom: 1.10)

    var body: some View {
        let item = Self.events.indices.contains(index) ? Self.events[index] : nil
        VStack(spacing: spacing) {
            HStack(spacing: 12) {
                Image(systemName: "cube.transparent").foregroundStyle(mint).font(.title2)
                Text("拼装作业沙盘").font(.title2.bold())
                Text("DEMO-RING").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("掌上拼装") { openRing(id:"siteRing",value:"assembly") }
                Picker("沙盘模式", selection: Binding(get: { history ? 2 : (guided ? 0 : 1) }, set: resetMode)) {
                    Text("AR 模拟").tag(0)
                    Text("流程演示").tag(1)
                    Text("示例复盘").tag(2)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 346)
            }
            #if os(visionOS)
                .padding(.horizontal, 16).padding(.vertical, 10).reviewPanel()
            #endif
            if history {
                if let item {
                    header(item)
                    viewport
                    controls(item)
                } else {
                    ContentUnavailableView("缺少复盘记录", systemImage: "doc.badge.exclamationmark")
                }
            } else if let plan = AssemblyMotion.demo {
                progressCard(plan)
                viewport
                if guided { arCard }
                player(plan)
            } else {
                ContentUnavailableView(
                    "无法读取拼装演示", systemImage: "cube", description: Text("请检查 AssemblyMotion.json。"))
            }
        }
        .padding(16)
        .task(id: target) {
            guard let end = target else { return }
            var last = ContinuousClock.now
            while !Task.isCancelled && seconds < end {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard !Task.isCancelled, !history, target == end else { return }
                let now = ContinuousClock.now
                let delta = last.duration(to: now).components
                last = now
                let elapsed = Double(delta.seconds) + Double(delta.attoseconds) * 1e-18
                seconds = min(end, seconds + min(elapsed, 0.12) * speed)
            }
            if !Task.isCancelled && target == end { target = nil }
        }
        .onChange(of: history) { _, _ in target = nil }
        .onChange(of: phase) { _, value in if value != .active { target = nil } }
        .onDisappear { target = nil }
        #if os(macOS)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.17, green: 0.17, blue: 0.165),
                        Color(red: 0.077, green: 0.078, blue: 0.078),
                    ], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 22)
            )
            .environment(\.colorScheme, .dark)
            .frame(minWidth: 745, minHeight: 535)
        #else
            .dynamicTypeSize(.xLarge)
                #if DEBUG
                    .onAppear {
                        if VisionWorkspaceRuntime.isOfflinePreview
                            && CommandLine.arguments.contains("--ui-preview-assembly")
                        {
                            if CommandLine.arguments.contains("--preview-seams") {
                                seek(AssemblyAR.feed)
                                ar.scan(seconds)
                                if ar.confirm(seconds) {
                                    seek(AssemblyAR.carried)
                                    ar.scan(seconds)
                                }
                            }
                            dismissWindow(id: "workspace")
                        }
                    }
                #endif
        #endif
    }
    private var viewport: some View {
        #if os(macOS)
            GeometryReader { bounds in stage.frame(width: bounds.size.width, height: bounds.size.height) }
        #else
            stage
        #endif
    }
    private var orbit: AssemblyPose {
        get { history ? pose : demoPose }
        nonmutating set { if history { pose = newValue } else { demoPose = newValue } }
    }

    private func progressCard(_ plan: AssemblyMotion) -> some View {
        let steps = plan.stops
        let i = steps.firstIndex(where: { $0.time >= seconds }) ?? steps.count - 1
        let k = steps[i]
        let moving = seconds < k.time
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(String(format: "%02d / %02d", i + 1, steps.count)).font(.headline.monospacedDigit())
                    .foregroundStyle(mint)
                Text(k.title).font(.title2.bold())
                if moving { Text(target == nil ? "已暂停" : "演示中").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Label("承载 · \(plan.owner(at:seconds).rawValue)", systemImage: "shippingbox").foregroundStyle(gold)
                Divider().frame(height: 18)
                Label("离线示意 · 不控制设备", systemImage: "lock").foregroundStyle(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.78)
            Text(waiting != nil ? "演示已暂停，请识别并确认模型位置。确认后继续播放。" : (moving ? "本步目标　" + k.note : k.note)).font(
                .callout
            ).foregroundStyle(.secondary).lineLimit(2)
        }.padding(.horizontal, 16).padding(.vertical, 12).reviewPanel()
    }
    private var waiting: AssemblyAR.Phase? { guided ? ar.pending(seconds) : nil }
    private func run(to end: Double) {
        guard waiting == nil else { return }
        target = guided ? min(end, ar.checkpoint ?? end) : end
    }
    private func resetMode(_ value: Int) {
        target = nil
        history = value == 2
        guided = value == 0
        ar = AssemblyAR()
        seconds = 0
        chooseCamera(0)
        panelTint = false
    }
    private var arCard: some View {
        let next = waiting
        let result = ar.visible(seconds).flatMap { AssemblyAR.Features.model?.solve($0) }
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                if let s = result {
                    let a = String(format: "%.1f°", abs(s.angle) < 0.01 ? 0 : s.angle)
                    Text((s.phase == .pickup ? "扣头孔" : "预装孔") + "　" + s.mm(s.center) + " mm　绕 X " + a)
                        .font(.callout.bold().monospacedDigit()).foregroundStyle(gold)
                    let d = s.delta(seconds)
                    let turn = abs(s.angularError(seconds))
                    Text("目标减当前　" + s.mm(d) + " mm　夹角 " + String(format: "%.1f°", turn))
                        .font(.callout.monospacedDigit())
                    Text(s.phase == .pickup ? "模型推算 · 5 孔定位　金线连接扣头与中心孔" : "模型推算 · 6 个邻片特征点　青色为预装轮廓")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let phase = next {
                    Text(
                        ar.occluded || ar.failed
                            ? "特征不足，位置未确认" : (phase == .pickup ? "核对 01   /   识别待抓管片" : "核对 02   /   识别相邻管片")
                    )
                    .font(.headline).foregroundStyle(ar.occluded || ar.failed ? gold : mint)
                    Text(
                        ar.occluded
                            ? "模拟孔位或接缝被遮挡。请恢复视野后重新识别。"
                            : (ar.failed
                                ? "模型特征缺失或不匹配，请重新检查资源。"
                                : (phase == .pickup ? "用中心孔和四个连接孔推算抓取点。" : "根据同环接缝和邻环端面推算待装位置。"))
                    )
                    .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(ar.placed ? "两处模型位置已核对" : (ar.picked ? "已确认取片位，提离后核对安装位" : "先识别管片，再核对邻片安装位"))
                        .font(.headline).foregroundStyle(mint)
                    Text("AR 模拟 · 模型坐标　X 轴向　Y 横向　Z 竖向").font(.callout).foregroundStyle(.secondary)
                }
            }.lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            if let phase = next {
                Button(ar.occluded ? "恢复视野" : "模拟遮挡") {
                    let blocked = !ar.occluded
                    ar.clearObservation()
                    ar.occluded = blocked
                }
                if result == nil {
                    Button(phase == .pickup ? "识别管片" : "识别邻片") {
                        ar.scan(seconds)
                    }.buttonStyle(.borderedProminent).tint(Color(red: 0.12, green: 0.45, blue: 0.42))
                } else {
                    Button(phase == .pickup ? "确认取片位" : "确认安装位") {
                        if ar.confirm(seconds), let duration = AssemblyMotion.demo?.duration { run(to: duration) }
                    }.buttonStyle(.borderedProminent).tint(Color(red: 0.12, green: 0.45, blue: 0.42))
                }
            } else if let t = ar.checkpoint {
                Button(ar.picked ? "前往安装核对" : "前往取片核对") { seek(t) }
            } else if seconds >= 21.4 {
                Button("重新核对") { seek(0) }
            }
        }.padding(.horizontal, 15).padding(.vertical, 9).reviewPanel()
    }
    private func seek(_ time: Double) {
        target = nil
        seconds = guided ? ar.seek(time) : time
    }
    private func chooseCamera(_ view: Int) {
        let shell = demoPose.shell
        switch view {
        case 1:
            demoPose = AssemblyPose(yaw: -0.25, pitch: 0.76, zoom: 1.30, focus: [0.126, -0.03, 0], shell: shell)
        case 2: demoPose = AssemblyPose(yaw: -1.42, pitch: 0.12, zoom: 1.23, focus: [0.07, 0, 0], shell: false)
        case 3: demoPose = AssemblyPose(yaw: 0, pitch: 1.55, zoom: 1.03, shell: shell)
        default: demoPose = AssemblyPose(pitch: 0.54, zoom: 1.10)
        }
    }
    private func player(_ plan: AssemblyMotion) -> some View {
        let stops = plan.stops
        let next = stops.first(where: { $0.time > seconds })?.time
        let last = stops.last(where: { $0.time < seconds })?.time
        let i = stops.firstIndex(where: { $0.time >= seconds }) ?? stops.count - 1
        return VStack(spacing: spacing) {
            HStack(spacing: spacing) {
                Button {
                    if target != nil {
                        target = nil
                    } else {
                        if seconds >= plan.duration { seek(0) }
                        run(to: plan.duration)
                    }
                } label: {
                    Label(
                        target != nil ? "暂停" : (seconds >= plan.duration ? "重播" : (seconds > 0 ? "继续" : "播放")),
                        systemImage: target != nil ? "pause.fill" : "play.fill"
                    )
                    .frame(minWidth: 59)
                }.buttonStyle(.borderedProminent).tint(Color(red: 0.18, green: 0.46, blue: 0.40)).disabled(
                    waiting != nil)
                Button {
                    if let last { seek(last) }
                } label: {
                    Label("上一步", systemImage: "backward.end.fill")
                }.disabled(last == nil)
                Button {
                    if let next { run(to: next) }
                } label: {
                    Label("下一步", systemImage: "forward.end.fill")
                }.disabled(next == nil || target == next || waiting != nil)
                Slider(value: Binding(get: { seconds }, set: { seek($0) }), in: 0...plan.duration)
                    .tint(mint).accessibilityLabel("拖动查看拼装过程")
                Text(String(format: "%04.1f / %.1f s", seconds, plan.duration)).font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary).fixedSize()
                Picker("播放速度", selection: $speed) {
                    Text("0.5×").tag(0.5)
                    Text("1×").tag(1.0)
                    Text("2×").tag(2.0)
                }.labelsHidden().pickerStyle(.menu).fixedSize()
            }
            HStack(spacing: spacing) {
                Menu {
                    ForEach(stops.indices, id: \.self) { j in
                        Button {
                            seek(stops[j].time)
                        } label: {
                            if i == j {
                                Label("\(j+1)　\(stops[j].title)", systemImage: "checkmark")
                            } else {
                                Text("\(j+1)　\(stops[j].title)")
                            }
                        }
                    }
                } label: {
                    Label("跳到步骤", systemImage: "list.number")
                }.fixedSize()
                Menu {
                    ForEach(0..<4, id: \.self) { j in
                        Button(["全景", "取片近景", "沿轴观察", "俯视"][j]) { chooseCamera(j) }
                    }
                } label: {
                    Label("视角", systemImage: "viewfinder")
                }.fixedSize()
                Button(demoPose.shell ? "隐藏外壳" : "显示外壳") { demoPose.shell.toggle() }
                Button(panelTint ? "恢复原色" : "标出管片") { panelTint.toggle() }
                Spacer(minLength: 2)
                Image(systemName: "minus.magnifyingglass")
                Slider(value: $demoPose.zoom, in: 0.7...1.32).frame(maxWidth: 142).accessibilityLabel("模型大小")
                Image(systemName: "plus.magnifyingglass")
                Button {
                    seek(0)
                    chooseCamera(0)
                    panelTint = false
                    speed = 1
                } label: {
                    Label("复位", systemImage: "arrow.counterclockwise")
                }
            }
        }.lineLimit(1).minimumScaleFactor(0.8).padding(14).reviewPanel()
    }
    private func header(_ item: ReviewItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("示例请求 · 只读 · 模型为参考姿态", systemImage: "clock.arrow.circlepath").foregroundStyle(mint)
                Spacer()
                Text("示例数据   /   DEMO").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Divider()
            HStack(spacing: 16) {
                fact("请求  \(String(format:"%02d",index+1))   ·   \(item.stamp)", item.name, .white)
                Divider()
                fact("模拟记录", "已准入", mint)
                fact("协议往返", "\(item.rtt) ms", .white)
                fact("附近画面中位延迟", String(format: "%.1f ms", item.latency), .white)
                Divider()
                fact("独立动作反馈", "未确认", gold)
            }.fixedSize(horizontal: false, vertical: true)
            Text("前后各 1 秒内 \(item.n) 帧的采集至软件显示延迟。示例记录 \(item.result)，接口缺少该项独立反馈，无法判定动作结果。")
                .font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(
                    horizontal: false, vertical: true)
        }.padding(16).reviewPanel()
    }
    private func fact(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit()).foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).minimumScaleFactor(0.7)
    }
    private var stage: some View {
        var viewPose = orbit
        viewPose.yaw += Float(delta.width) * 0.009
        viewPose.pitch = max(-0.75, min(1.55, viewPose.pitch + Float(delta.height) * 0.008))
        if history, Self.events.indices.contains(index) {
            viewPose.highlight = highlightMode == "follow" ? Self.events[index].group : highlightMode
        } else {
            viewPose.time = seconds
            viewPose.ar = guided ? ar.visible(seconds) : nil
            viewPose.highlight = panelTint ? "Segment" : ""
        }
        return AssemblyStage(pose: viewPose)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(visionOS)
                .gesture(
                    DragGesture(minimumDistance: 3).targetedToAnyEntity()
                        .updating($delta) { value, state, _ in state = value.gestureValue.translation }
                        .onEnded { value in
                            orbit.yaw += Float(value.gestureValue.translation.width) * 0.009
                            orbit.pitch = max(
                                -0.75,
                                min(1.55, orbit.pitch + Float(value.gestureValue.translation.height) * 0.008)
                            )
                        }
                )
            #else
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 3).updating($delta) { v, s, _ in s = v.translation }.onEnded {
                        v in
                        orbit.yaw += Float(v.translation.width) * 0.009
                        orbit.pitch = max(-0.75, min(1.55, orbit.pitch + Float(v.translation.height) * 0.008))
                    }
                )
            #endif
            .accessibilityLabel("拼装机参考模型，拖动旋转")
    }
    private func controls(_ item: ReviewItem) -> some View {
        VStack(spacing: spacing) {
            HStack(spacing: spacing) {
                Picker("突出部件", selection: $highlightMode) {
                    Text("现场原色").tag("")
                    Text("随事件 · \(item.part)").tag("follow")
                    Text("回转总成").tag("Turn")
                    Text("滑架").tag("Slide")
                    Text("举重钳").tag("Clamp")
                    Text("举升油缸").tag("Lift")
                }.labelsHidden().pickerStyle(.menu).frame(minWidth: 150)
                Button(pose.shell ? "仅看机构" : "显示环境") { pose.shell.toggle() }
                Button("俯视") {
                    pose.yaw = 0
                    pose.pitch = 1.55
                }
                Button("复位") {
                    pose = AssemblyPose()
                    highlightMode = ""
                }
                Spacer(minLength: 2)
                Image(systemName: "minus.magnifyingglass")
                Slider(value: $pose.zoom, in: 0.7...1.32).frame(maxWidth: 142).accessibilityLabel("模型大小")
                Image(systemName: "plus.magnifyingglass")
            }
            HStack(spacing: spacing) {
                Button {
                    select(index - 1)
                } label: {
                    Image(systemName: "chevron.left")
                }.disabled(index == 0).accessibilityLabel("上一条请求")
                Text("\(index+1) / \(Self.events.count)").font(.headline.monospacedDigit()).frame(minWidth: 54)
                Slider(
                    value: Binding(get: { Double(index) }, set: { select(Int($0.rounded())) }),
                    in: 0...Double(Self.events.count - 1), step: 1
                )
                .tint(mint).accessibilityLabel("按请求顺序复盘")
                Button {
                    select(index + 1)
                } label: {
                    Image(systemName: "chevron.right")
                }.disabled(index == Self.events.count - 1).accessibilityLabel("下一条请求")
            }
            HStack {
                Label(
                    highlightMode.isEmpty || highlightMode == "follow" ? "请求关联部件 · \(item.part)" : "手动查看部件",
                    systemImage: "scope"
                ).foregroundStyle(gold)
                Spacer()
                Text("参考几何 · 无实测轨迹 · 不发送控制指令").foregroundStyle(.secondary)
            }.font(.callout)
        }.padding(16).reviewPanel()
    }
    private func select(_ newIndex: Int) {
        guard Self.events.indices.contains(newIndex), newIndex != index else { return }
        index = newIndex
    }
}
extension View {
    @ViewBuilder fileprivate func reviewPanel() -> some View {
        #if os(visionOS)
            self.background(.black.opacity(0.20), in: RoundedRectangle(cornerRadius: 26)).glassBackgroundEffect(
                in: RoundedRectangle(cornerRadius: 26))
        #else
            self.background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.085)))
        #endif
    }
}
