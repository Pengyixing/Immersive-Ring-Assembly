import SwiftUI

struct ContentView: View {
    private enum Destination: String, CaseIterable, Identifiable {
        case control = "工作台"
        case model = "模型空间"
        case ar = "AR 对照"
        case watch = "现场监看"
        case library = "内容库"
        case status = "状态与试验"
        case connection = "现场连接"

        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .ar: "viewfinder"
            case .model: "cube.transparent"
            case .watch: "video"
            case .control: "slider.horizontal.3"
            case .library: "square.stack"
            case .status: "waveform.path.ecg"
            case .connection: "network"
            }
        }
        var subtitle: String {
            switch self {
            case .ar: "来自 Mac 的同帧图纸叠加与局部跟踪"
            case .model: "现场点云 · 拼装机历史复盘"
            case .watch: "让现场画面保持在视野中心"
            case .control: "现场画面 · 设备模型 · 快捷控制"
            case .library: "本机素材与现场 Mac 共享内容"
            case .status: "分别查看请求、PLC 回报和画面时效"
            case .connection: "选择现场网关与连接方式"
            }
        }
    }

    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @State private var showSavedOnly = false
    @State private var destination: Destination = .control
    @AppStorage("evidencePanel.english") private var evidenceEnglish = false

    init() {
        #if DEBUG
        if CommandLine.arguments.contains("--ar-workspace") { _destination = State(initialValue: .ar) }
        if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-model") {
            _destination = State(initialValue: .model)
        }
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            workspaceHeader
            Rectangle().fill(VisionWorkspaceStyle.hairline.opacity(0.55)).frame(height: 1)
            Group {
                switch destination {
                case .ar: ARRemoteInspectionView(review: appModel.arReview)
                case .watch: watchPage
                case .control: controlPage
                case .model: modelPage
                case .library: libraryPage
                case .status: statusPage
                case .connection: connectionPage
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 52)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .tint(nil as Color?)
        .frame(minWidth: 880, minHeight: 640)
        .ornament(attachmentAnchor: .scene(.bottom)) {
            workspaceNavigation
        }
        .task {
            #if DEBUG
            if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-projection") {
                openWindow(id:"ringSpaceToolbar", value:"training")
            }
            if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-ring") {
                openWindow(id:"siteRing",value:"assembly")
            }
            if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-assembly") {
                openWindow(id: "assemblyReview",value:"trial-002")
            }
            if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-workspace-controls") {
                openWindow(id: "controlWindow")
            }
            #endif
            guard !VisionWorkspaceRuntime.isOfflinePreview else { return }
            appModel.startDiscovery()
        }
        .onDisappear {
            guard !VisionWorkspaceRuntime.isOfflinePreview else { return }
            appModel.stopDiscovery()
        }
    }

    private var workspaceHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 20) {
                VisionBrandMark()
                Rectangle().fill(VisionWorkspaceStyle.hairline).frame(width: 1, height: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(destination == .control ? "管片拼装工作台" : destination.rawValue).font(.system(size: 24, weight: .semibold))
                    Text(destination.subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                BeamShareButton()
                Button {
                    openWindow(id: "controlWindow")
                } label: {
                    Label("快捷控制", systemImage: "slider.horizontal.3")
                        .frame(minHeight: 38)
                }
                .buttonStyle(.bordered)
                Button(role: .destructive) {
                    appModel.setHeadsetLocked(true)
                } label: {
                    Label("锁定本头显", systemImage: "lock.fill")
                        .frame(minHeight: 38)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .disabled(!appModel.canLockHeadset || VisionWorkspaceRuntime.isOfflinePreview)
                .help("请求 Mac 撤去远程运动指令，泵保留原状态")
            }
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                HStack(alignment: .center, spacing: 12) {
                    Label(appModel.latestSnapshot?.gatewayName ?? "尚未连接现场", systemImage: "network")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.white.opacity(0.05), in: Capsule())
                    Label(appModel.authorizationText(at: ProcessInfo.processInfo.systemUptime),
                          systemImage: appModel.isSessionArmed ? "lock.open" : "lock")
                        .foregroundStyle(appModel.isSessionArmed ? Color.primary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.caption)
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .background(LinearGradient(colors: [.white.opacity(0.035), .clear], startPoint: .top, endPoint: .bottom))
    }

    private var workspaceNavigation: some View {
        HStack(spacing: 5) {
            ForEach(Destination.allCases) { item in
                Button {
                    guard destination != item else { return }
                    destination = item
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 21, weight: destination == item ? .semibold : .regular))
                            .foregroundStyle(destination == item ? Color.primary : Color.secondary)
                        Text(item.rawValue).font(.system(size: 14, weight: destination == item ? .semibold : .medium))
                    }
                    .frame(width: 100, height: 64)
                    .background {
                        if destination == item {
                            RoundedRectangle(cornerRadius: 20)
                                .fill(LinearGradient(colors: [.white.opacity(0.14), .white.opacity(0.065)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 20)
                                        .strokeBorder(.white.opacity(0.22), lineWidth: 0.8)
                                }
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 20))
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .accessibilityAddTraits(destination == item ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: destination)
        .padding(7)
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 28))
        .overlay {
            RoundedRectangle(cornerRadius: 28)
                .strokeBorder(VisionWorkspaceStyle.edgeGradient, lineWidth: 0.7)
                .allowsHitTesting(false)
        }
    }

    private var watchPage: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    watchStage(height: max(340, proxy.size.height - 104))
                    EvidenceSummary(english: false, wide: true)
                }
                .frame(minHeight: proxy.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func watchStage(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            stageToolbar
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            videoCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            stageFooter
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(VisionWorkspaceStyle.stageGradient)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(VisionWorkspaceStyle.edgeGradient, lineWidth: 0.8)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.15), radius: 18, x: 0, y: 10)
    }

    private var stageToolbar: some View {
        HStack(spacing: 12) {
            Image(systemName: "video")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(VisionWorkspaceStyle.accentBright)
            Text("现场视频").font(.headline)
            Text("窗口预览")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.white.opacity(0.055), in: Capsule())
            Spacer(minLength: 12)
            ToggleImmersiveSpaceButton()
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .foregroundStyle(.white)
    }

    private var videoCanvas: some View {
        WorkspaceVideoPreview {
            ZStack {
                RadialGradient(colors: [VisionWorkspaceStyle.accent.opacity(0.11), .clear],
                               center: .center, startRadius: 20, endRadius: 340)
                HStack(spacing: 28) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 28)
                            .fill(LinearGradient(colors: [.white.opacity(0.08), .white.opacity(0.015)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 102, height: 102)
                            .overlay {
                                RoundedRectangle(cornerRadius: 28)
                                    .strokeBorder(VisionWorkspaceStyle.edgeGradient, lineWidth: 0.8)
                            }
                        Image(systemName: "video.slash")
                            .font(.system(size: 37, weight: .ultraLight))
                            .foregroundStyle(VisionWorkspaceStyle.accentBright.opacity(0.8))
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("等待现场画面")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(.white.opacity(0.94))
                        Text("连接现场 Mac，开始查看共享画面。")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.65))
                        Button { destination = .connection } label: {
                            Label("连接现场", systemImage: "arrow.up.right")
                                .font(.callout.weight(.medium))
                                .frame(minHeight: 36)
                        }
                        .buttonStyle(.bordered)
                        .padding(.top, 5)
                    }
                }
                .padding(28)
            }
        }
    }

    private var stageFooter: some View { WorkspaceVideoStatus() }

    private var controlPage: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 18) {
                    HStack(alignment: .top, spacing: 18) {
                        modelOverviewCard
                            .frame(maxWidth: .infinity)
                        workbenchVideoCard
                            .frame(maxWidth: .infinity)
                    }
                    .frame(height: max(340, min(420, proxy.size.height - 230)))
                    EvidenceSummary(english: false, wide: proxy.size.width >= 900)
                    controlEntryCard
                }
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var modelOverviewCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("设备模型", systemImage: "cube.transparent").font(.headline)
                Spacer()
                Text(appModel.siteReceiver.cloud == nil ? "待接收":"静态点云").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.white.opacity(0.06), in: Capsule())
            }
            .padding(20)
            SceneDiorama(receiver:appModel.siteReceiver,compact:true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("现场模型").font(.headline)
                    Text("查看现场重建的静态点云")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button { destination = .model } label: {
                    Image(systemName: "arrow.up.right").frame(width: 38, height: 38)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .accessibilityLabel("查看模型展示区")
                .accessibilityIdentifier("workspace.model")
            }
            .padding(20)
        }
        .visionWorkspaceSurface(cornerRadius: 26)
    }

    private var workbenchVideoCard: some View {
        VStack(spacing: 0) {
            HStack {
                Label("现场画面", systemImage: "video").font(.headline)
                Spacer()
                Button { destination = .watch } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .accessibilityLabel("放大现场监看")
            }
            .padding(.horizontal, 20).padding(.vertical, 13)
            ZStack {
                VisionWorkspaceStyle.stageGradient
                WorkspaceVideoPreview {
                    VStack(spacing: 14) {
                        Image(systemName: "video.slash")
                            .font(.system(size: 36, weight: .ultraLight))
                            .foregroundStyle(VisionWorkspaceStyle.accentBright)
                        Text("等待现场画面").font(.title3.weight(.medium))
                        Button { destination = .connection } label: {
                            Label("连接现场", systemImage: "network")
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(20)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Insta360 · 现场视野").font(.system(size: 14, weight: .medium))
                    Text("窗口预览用于监看").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                ToggleImmersiveSpaceButton().buttonStyle(.bordered)
                    .font(.system(size: 14))
            }
            .padding(.horizontal, 18).padding(.vertical, 15)
        }
        .visionWorkspaceSurface(cornerRadius: 26)
        .clipShape(RoundedRectangle(cornerRadius: 26))
    }

    private var controlEntryCard: some View {
        HStack(spacing: 18) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 25, weight: .light))
                .foregroundStyle(VisionWorkspaceStyle.accentBright)
                .frame(width: 56, height: 56)
                .background(VisionWorkspaceStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
            VStack(alignment: .leading, spacing: 6) {
                Text("独立快捷控制").font(.headline)
                Text("泵站 · 行走 · 旋转，在旁侧小窗操作")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button { openWindow(id: "controlDetailsWindow") } label: {
                Label("授权与反馈", systemImage: "lock.shield").frame(minHeight: 38)
            }
            .buttonStyle(.bordered)
            Button { openWindow(id: "controlWindow") } label: {
                Label("打开控制台", systemImage: "arrow.up.forward.app").frame(minHeight: 38)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("workspace.openControls")
        }
        .padding(20)
        .visionWorkspaceSurface(cornerRadius: 24)
    }

    private var modelPage: some View {
        VStack(spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("现场模型").font(.title2.weight(.semibold))
                    Text("相对尺度 · 拖动旋转，滑动缩放").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("全沉浸与投射") { openWindow(id:"ringSpaceToolbar",value:"training") }
                    .accessibilityIdentifier("workspace.ringProjection")
                Button("掌上拼装") { openWindow(id:"siteRing",value:"assembly") }
                    .accessibilityIdentifier("workspace.siteRing")
                Button { openWindow(id: "assemblyReview",value:"trial-002") } label: {
                    Label("拼装沙盘", systemImage: "square.stack.3d.up")
                }
                .accessibilityIdentifier("workspace.assemblyReview")

                Button("返回工作台") { destination = .control }.buttonStyle(.bordered)
            }
            .padding(.horizontal, 4)
            SceneDiorama(receiver:appModel.siteReceiver)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .visionWorkspaceSurface(cornerRadius: 28)
            HStack {
                Button("空间沙盘") { openWindow(id:"siteVolume") }.disabled(appModel.siteReceiver.cloud == nil)
                Label("模型查看与机械控制分别操作", systemImage: "hand.draw")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { openWindow(id: "controlWindow") } label: {
                    Label("打开快捷控制", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 4)
        }
    }

    private var libraryPage: some View {
        let visible = showSavedOnly ? appModel.savedSources : appModel.sources
        let saving = appModel.panoramaCacheStatusBySourceID.values.filter { $0 == "保存中" }.count
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Picker("素材范围", selection: $showSavedOnly) {
                    Text("全部").tag(false)
                    Text("本机 · \(appModel.savedSources.count)").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 255)
                Spacer()
                if saving > 0 {
                    ProgressView().controlSize(.small)
                    Text("正在保存 \(saving) 项").font(.callout)
                }
                if appModel.canSaveMedia {
                    Button { appModel.prefetchPanoramaSourcesIfNeeded(includeFiles: true) } label: {
                        Label("保存到本机", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                }
            }
            Text("连接 Mac 后自动保存全景照片和视频。显示「已存本机」后，可断开 Mac 观看和同看。")
                .font(.callout).foregroundStyle(.secondary)
            if visible.isEmpty {
                VisionWorkspaceEmptyState(symbol: "square.stack", title: showSavedOnly ? "暂无本机素材" : "暂无内容",
                                          detail: "连接现场 Mac 获取素材，网页和实时视频需要保持在线。")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 310), spacing: 18)], spacing: 18) {
                        ForEach(visible) { source in
                            libraryCard(source)
                        }
                    }
                }
            }
        }
    }

    private func libraryCard(_ source: ContentSourceItem) -> some View {
        let status = showSavedOnly ? "已存本机" : (appModel.cacheStatusText(for: source.id)
            ?? (LocalMediaLibrary.downloadExtension(source) == nil ? "仅在线" : "可保存"))
        let saved = status == "已存本机"
        return Button { openSource(source, preferLocal: showSavedOnly) } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: source.type.symbolName)
                        .font(.title2).foregroundStyle(VisionWorkspaceStyle.accentBright)
                        .frame(width: 52, height: 52)
                        .background(VisionWorkspaceStyle.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
                    Spacer()
                    if source.defaultVisible == true {
                        Label("默认", systemImage: "star").font(.caption).foregroundStyle(.secondary)
                    }
                    Image(systemName: "arrow.up.forward").foregroundStyle(.secondary)
                }
                Text(source.name).font(.headline).lineLimit(2)
                Text(source.group).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Label(status, systemImage: saved ? "checkmark.circle.fill" : "arrow.down.circle")
                    .font(.caption).foregroundStyle(saved ? Color.mint : Color.secondary)
            }
            .padding(24)
            .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
            .visionWorkspaceSurface()
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .hoverEffect()
    }

    private var statusPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                EvidencePanel(english: $evidenceEnglish, wide: true)
                VisionWorkspaceCard("最近命令", symbol: "checklist") {
                    LabeledContent("动作请求", value: appModel.latestCommandActionText)
                    LabeledContent("当前阶段", value: appModel.latestCommandPhaseText)
                    LabeledContent("往返时延", value: appModel.latestCommandID == nil ? "—" : "\(appModel.latestCommandRoundTripMs) ms")
                    Text(appModel.latestCommandDetail).font(.callout).foregroundStyle(.secondary)
                }
                VisionWorkspaceCard("连接与最近消息", symbol: "network") {
                    LabeledContent("连接", value: appModel.connectionStatus)
                    LabeledContent("视频", value: appModel.videoStatus)
                    LabeledContent("控制", value: appModel.controlStatus)
                    Text(appModel.lastServerMessage).font(.callout).foregroundStyle(.secondary)
                    if let snapshot = appModel.latestSnapshot {
                        LabeledContent("网关", value: snapshot.gatewayName)
                        LabeledContent("现场", value: snapshot.siteStatus)
                        ForEach(snapshot.devices.filter { $0.id != "assembler" }) { device in
                            LabeledContent(device.name, value: device.summary)
                        }
                    }
                }
                VisionWorkspaceCard("诊断与试验", symbol: "waveform.path.ecg") {
                    DisclosureGroup("视频处理指标") {
                        VStack(alignment: .leading, spacing: 12) {
                            LabeledContent("画面类型", value: appModel.latestFrameType)
                            LabeledContent("画面比例", value: String(format: "%.3f", appModel.latestFrameAspectRatio))
                            LabeledContent("接收后处理", value: "\(appModel.latestFrameLatencyMs) ms")
                            LabeledContent("接收 / 解码 / 显示", value: "\(appModel.receivedFrameCount) / \(appModel.decodedFrameCount) / \(appModel.displayedFrameCount)")
                            LabeledContent("网络缺帧 / 解码丢帧", value: "\(appModel.networkMissingFrameCount) / \(appModel.decodeDroppedFrameCount)")
                            LabeledContent("本机解码 / 显示", value: "\(appModel.latestDecodeLatencyMs) / \(appModel.latestDisplayLatencyMs) ms")
                            Text("本机处理耗时不等同于跨端视频时延；画面时效见上方证据。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .monospacedDigit()
                        .padding(.top, 16)
                    }
                    if let monitoring = appModel.latestSnapshot?.monitoring, !monitoring.sessionID.isEmpty {
                        DisclosureGroup("当前试验记录") {
                            VStack(alignment: .leading, spacing: 12) {
                                LabeledContent("监测会话", value: monitoring.sessionID)
                                LabeledContent("试次编号", value: monitoring.trialID)
                                LabeledContent("命令 / 成功", value: "\(monitoring.commandCount) / \(monitoring.commandSuccessCount)")
                            }
                            .padding(.top, 16)
                        }
                    }
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("心跳与授权试验").font(.headline)
                            Text("在“授权与反馈”的“回执与试验”页中查看与执行。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("打开授权与反馈") { openWindow(id: "controlDetailsWindow") }
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    private var connectionPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                discoverySection
                    .disabled(VisionWorkspaceRuntime.isOfflinePreview)
                Label("页面切换保留当前连接；连接和断开仅由相应按钮执行。", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
    }

    private var discoverySection: some View {
        VisionWorkspaceCard("网关发现与连接", symbol: "network") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("连接模式", selection: Binding(
                    get: { appModel.connectionMode },
                    set: { appModel.connectionMode = $0 }
                )) {
                    ForEach(AppModel.ConnectionMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if appModel.connectionMode == .automatic {
                    Picker("可用网关", selection: Binding(
                        get: { appModel.selectedGateway },
                        set: { appModel.selectedGateway = $0 }
                    )) {
                        Text("请选择").tag(Optional<DiscoveredGateway>.none)
                        ForEach(appModel.discoveredGateways) { gateway in
                            Text("\(gateway.name) (\(gateway.host))").tag(Optional(gateway))
                        }
                    }
                    .pickerStyle(.menu)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("使用公网中继连接", isOn: Binding(
                            get: { appModel.useRelayServer },
                            set: { appModel.useRelayServer = $0 }
                        ))

                        if appModel.useRelayServer {
                            TextField("WSS 中继地址（如 wss://relay.example.com）", text: Binding(
                                get: { appModel.relayServerURL },
                                set: { appModel.relayServerURL = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                            TextField("现场编号（与 Mac 一致）", text: Binding(
                                get: { appModel.relayRoomID },
                                set: { appModel.relayRoomID = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                            SecureField("Vision Pro 远程密钥（consumer）", text: Binding(
                                get: { appModel.relayAccessToken },
                                set: { appModel.relayAccessToken = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                            Text("Mac 与 Vision Pro 使用相同的中继地址和现场编号，分别填写各自的现场端和远程端密钥。可通过不同 Wi-Fi 或移动网络连接，密钥在连接时保存到钥匙串。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            TextField("Mac 在头显所在局域网的主机名或 IP", text: Binding(
                                get: { appModel.manualGatewayHost },
                                set: { appModel.manualGatewayHost = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                            DisclosureGroup("高级直连地址") {
                                TextField("视频 WebSocket 地址（可选）", text: Binding(
                                    get: { appModel.manualVideoURLText },
                                    set: { appModel.manualVideoURLText = $0 }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()

                                TextField("控制 WebSocket 地址（可选）", text: Binding(
                                    get: { appModel.manualControlURLText },
                                    set: { appModel.manualControlURLText = $0 }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            }
                            Text("默认连接主机的 8800 视频端口和 8801 控制端口；主机地址支持 IPv4 与 IPv6。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Text(appModel.manualConnectionPreviewText)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Button(appModel.connectionMode == .automatic ? "连接网关" : "手动连接") {
                        if appModel.connectionMode == .automatic {
                            appModel.connectSelectedGateway()
                        } else {
                            appModel.connectManualGateway()
                        }
                    }
                    .buttonStyle(.bordered)

                    Button("断开连接") {
                        appModel.disconnect()
                    }
                }

                Text(appModel.connectionStatus)
                    .foregroundStyle(.secondary)
                Text("视频: \(appModel.videoStatus) | 控制: \(appModel.controlStatus)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }


    private func openSource(_ source: ContentSourceItem, preferLocal: Bool = false) {
        Task { @MainActor in
            appModel.openSource(id: source.id, preferLocal: preferLocal)
            if appModel.pendingOpen == .web {
                openWindow(id: "webViewWindow", value: source.id)
            } else if appModel.pendingOpen == .video {
                openWindow(id: "videoWindow", value: source.id)
            } else if appModel.pendingOpen == .immersivePanorama {
                await openImmersivePanoramaIfNeeded()
            }
        }
    }

    private func openImmersivePanoramaIfNeeded() async {
        guard appModel.immersiveSpaceState == .closed else { return }
        appModel.immersionStyle = appModel.immersivePanoramaSource == nil ? .mixed : .full
        appModel.immersiveSpaceState = .inTransition
        switch await openImmersiveSpace(id: appModel.immersiveSpaceID) {
        case .opened:
            break
        case .userCancelled, .error:
            fallthrough
        @unknown default:
            appModel.immersiveSpaceState = .closed
        }
    }
}

#Preview(windowStyle: .automatic) {
    ContentView().environment(AppModel())
}
