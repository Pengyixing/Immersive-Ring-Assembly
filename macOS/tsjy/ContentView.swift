import AppKit
import SceneKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openWindow) private var openWindow
    var isOfflinePreview = false
    @State private var selectedPage: DashboardPage? = .overview
    @State private var sourceDraft = ContentSourceDraft()
    @State private var previewMode = 0
    @State private var logSearch = ""

    init(isOfflinePreview: Bool = false, previewControlPage: Bool = false) {
        self.isOfflinePreview = isOfflinePreview
        #if AR_FIELD_PREVIEW
        _selectedPage = State(initialValue: .ar)
        #else
        _selectedPage = State(initialValue: ProcessInfo.processInfo.arguments.contains("--ar-workspace") ? .ar : (previewControlPage ? .control : .overview))
        #endif
        if CommandLine.arguments.contains("--scene-workspace") { _selectedPage = State(initialValue: .rebuild) }
    }

    private var currentPage: DashboardPage { selectedPage ?? .overview }
    private var plcIsFresh: Bool { appModel.latestSnapshot.plcReportAgeMs.map { $0 <= 1000 } ?? false }
    private var plcStatusText: String {
        guard let age = appModel.latestSnapshot.plcReportAgeMs else { return "PLC 待上报" }
        return age <= 1000 ? "PLC 状态有效" : "PLC 状态超期"
    }
    private var leaseIsActive: Bool { appModel.latestSnapshot.leaseStatus == "active" }
    private var canGrantFieldLease: Bool {
        appModel.connectedControlClientName != nil && !leaseIsActive
            && appModel.latestSnapshot.softwareStopLatched != true
            && appModel.latestSnapshot.plcControlSource == "remote" && appModel.fieldPermissionEnabled
    }
    private var leaseColor: Color {
        if appModel.latestSnapshot.softwareStopLatched == true { return .red }
        return leaseIsActive ? .blue : .orange
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 196, ideal: 214, max: 250)
        } detail: {
            VStack(spacing: 0) {
                globalStatusBar
                Divider()
                GeometryReader { geometry in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            if currentPage != .review { pageHeading }
                            pageContent(isWide: geometry.size.width > (currentPage == .control ? 990 : 920), availableHeight: geometry.size.height)
                                .disabled(isOfflinePreview && currentPage != .control && currentPage != .ar && currentPage != .rebuild && currentPage != .review)
                        }
                        .padding(currentPage == .review ? 14 : 26)
                        .frame(maxWidth: 1440, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                    .id(currentPage)
                }
                Divider()
                recordingStatusBar
            }
            .background(Color(red: 0.955, green: 0.966, blue: 0.982))
        }
        .navigationSplitViewStyle(.balanced)
        .tint(.blue)
        .preferredColorScheme(.light)
        .frame(minWidth: 1040, minHeight: 720)
        .task {
            guard !isOfflinePreview else { return }
            await appModel.refreshCameras()
            syncDraftFromSelection()
        }
        .onChange(of: appModel.selectedCameraID) { _, _ in appModel.arWorkspace.cameraChanged() }
        .onChange(of: appModel.selectedContentSourceID) { _, _ in
            syncDraftFromSelection()
        }
        .onChange(of: appModel.contentSources) { _, _ in
            if appModel.selectedContentSourceID == nil {
                appModel.selectContentSource(id: appModel.contentSources.first?.id)
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("TSJY").font(.system(size: 29, weight: .bold, design: .rounded)).foregroundStyle(.blue)
                Text("远程管控").font(.title3.weight(.semibold))
            }
            .padding(.horizontal, 22)
            .padding(.top, 26)
            .padding(.bottom, 24)
            List(selection: $selectedPage) {
                Section("工作空间") {
                    ForEach(DashboardPage.workPages) { page in
                        navigationRow(page)
                    }
                }
                Section("管理与维护") {
                    ForEach(DashboardPage.managementPages) { page in
                        navigationRow(page)
                    }
                }
            }
            .listStyle(.sidebar)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                Label(isOfflinePreview ? "离线界面预览" : "Mac 现场网关", systemImage: isOfflinePreview ? "eye" : "desktopcomputer")
                    .font(.subheadline.weight(.medium))
                Text(isOfflinePreview ? "未连接设备 · 操作已禁用" : appModel.gatewayName)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(20)
        }
        .background(Color(red: 0.925, green: 0.945, blue: 0.975).opacity(0.7))
        .navigationTitle("远程管控")
    }

    private func navigationRow(_ page: DashboardPage) -> some View {
        Label(page.title, systemImage: page.symbol)
            .font(.system(size: 14, weight: .medium))
            .padding(.vertical, 7)
            .tag(page)
            .accessibilityIdentifier("navigation.\(page.rawValue)")
    }

    private var globalStatusBar: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    StatusPill(title: appModel.isGatewayRunning ? "网关运行中" : "网关未启动",
                               symbol: "network", color: appModel.isGatewayRunning ? .blue : .secondary)
                    StatusPill(title: plcStatusText, symbol: "cpu", color: plcIsFresh ? .blue : .orange)
                    StatusPill(title: "头显连接 \(appModel.connectedControlClients)", symbol: "visionpro",
                               color: appModel.connectedControlClients > 0 ? .blue : .secondary)
                }
                HStack(spacing: 8) {
                    Image(systemName: leaseIsActive ? "key.fill" : "lock.shield").foregroundStyle(leaseColor)
                    Text(leaseStatusText).font(.caption.weight(.medium)).lineLimit(2)
                    if leaseIsActive {
                        Button("收回准许") { appModel.revokeFieldLease() }
                            .font(.caption.weight(.semibold))
                            .disabled(isOfflinePreview)
                    }
                }
                .help(controlSourceText)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 5) {
                HStack(spacing: 10) {
                    openDeviceControlButton
                    Button(role: .destructive) { appModel.sendMockEmergencyStop() } label: {
                    Label("软件紧急停止", systemImage: "stop.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent).tint(.red)
                .disabled(isOfflinePreview)
                .accessibilityIdentifier("safety.softwareStop")
                }
                Text("清零全部命令 · 机械停止需现场确认")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 16)
        .background(.white.opacity(0.8))
    }

    private var openDeviceControlButton: some View {
        Button {
            openWindow(id: MacDeviceControlWindow.windowID)
        } label: {
            Label("独立管控窗口", systemImage: "rectangle.on.rectangle")
                .font(.system(size: 13, weight: .semibold))
                .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        .help("打开独立设备管控窗口；与主窗口共享连接和状态")
        .accessibilityIdentifier("navigation.deviceControlWindow")
    }

    private var pageHeading: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 5) {
                Text(currentPage.title).font(.system(size: 27, weight: .bold))
                Text(currentPage.subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if currentPage == .control {
                Label("本机操作", systemImage: "desktopcomputer")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else if currentPage == .connections {
                gatewayActions.disabled(isOfflinePreview)
            }
        }
    }

    @ViewBuilder
    private func pageContent(isWide: Bool, availableHeight: CGFloat) -> some View {
        switch currentPage {
        case .overview:
            if isWide {
                HStack(alignment: .top, spacing: 20) {
                    VStack(spacing: 20) { overviewPreview; recentEvents }
                    VStack(spacing: 20) { leaseSummary; operatingSummary }.frame(width: 300)
                }
            } else {
                overviewPreview
                HStack(alignment: .top, spacing: 16) { leaseSummary; operatingSummary }
                recentEvents
            }
        case .review:
            AssemblyReview().frame(height: max(545, availableHeight - 28))
        case .rebuild:
            SiteScenePage(offline:isOfflinePreview)
        case .ar:
            ARWorkspaceView(isOfflinePreview:isOfflinePreview)
        case .video:
            videoMonitor
            DisclosureGroup("输入与球面检查") { inspectionSection.padding(.top, 14) }
                .font(.subheadline.weight(.medium))
        case .control:
            if isWide {
                HStack(alignment: .top, spacing: 18) {
                    VStack(spacing: 18) {
                        MacAssemblerControls(isOfflinePreview: isOfflinePreview)
                        deviceSummary
                    }
                    .frame(maxWidth: .infinity)
                    VStack(spacing: 18) {
                        fieldLeaseSection
                        MacAssemblerFeedback()
                    }
                    .frame(width: 306)
                }
            } else {
                MacAssemblerControls(isOfflinePreview: isOfflinePreview)
                HStack(alignment: .top, spacing: 18) {
                    fieldLeaseSection
                    MacAssemblerFeedback()
                }
                deviceSummary
            }
        case .experiments:
            experimentRecordingSection
        case .sources:
            sourceManagementSection
        case .connections:
            if isWide {
                HStack(alignment: .top, spacing: 20) {
                    gatewaySection
                    siteSection.frame(width: 330)
                }
            } else { gatewaySection; siteSection }
        case .diagnostics:
            diagnosticStatus
            logSection
            trialToolsSection
        }
    }

    private var gatewayActions: some View {
        HStack(spacing: 10) {
            Button { Task { await appModel.refreshCameras() } } label: {
                Label("刷新摄像头", systemImage: "arrow.clockwise")
            }
            if appModel.isGatewayRunning {
                Button("停止网关", role: .destructive) { appModel.stopGateway() }.buttonStyle(.bordered)
            } else {
                Button("启动网关") { appModel.startGateway() }.buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.large)
    }

    private var overviewPreview: some View {
        DashboardPanel(title: "现场预览", systemImage: "video") {
            RawFramePane(image: appModel.rawPreviewImage)
                .frame(minHeight: 300)
            HStack {
                Text(appModel.selectedCameraName).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("打开视频监看") { selectedPage = .video }.buttonStyle(.link)
            }
            Text("原始采集画面；画面存在不代表已取得有效实时视野。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var leaseSummary: some View {
        DashboardPanel(title: "现场准许", systemImage: "key") {
            Label(leaseStatusText, systemImage: leaseIsActive ? "key.fill" : "exclamationmark.circle")
                .font(.headline).foregroundStyle(leaseColor).fixedSize(horizontal: false, vertical: true)
            Text(controlSessionText).font(.caption).foregroundStyle(.secondary)
            Button { appModel.grantFieldLease() } label: {
                Text("准许当前 Vision Pro").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!canGrantFieldLease)
            Button { selectedPage = .control } label: { Text("查看条件与设备").frame(maxWidth: .infinity) }
                .controlSize(.large)
            Text(controlSourceText).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var operatingSummary: some View {
        DashboardPanel(title: "运行状态", systemImage: "waveform.path") {
            summaryRow("视频", value: appModel.rawPreviewImage == nil ? "等待采集画面" : "已采集原始画面", symbol: "video")
            Divider()
            summaryRow("PLC", value: plcStatusText, symbol: "cpu")
            Divider()
            summaryRow("实际方向", value: "未确认", symbol: "arrow.left.arrow.right")
            Text("命令寄存器与共享状态不等于实际运动回读。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func summaryRow(_ title: String, value: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Label(title, systemImage: symbol).font(.subheadline)
            Spacer(minLength: 6)
            Text(value).font(.subheadline.weight(.medium)).multilineTextAlignment(.trailing)
        }
    }

    private var recentEvents: some View {
        DashboardPanel(title: "近期事件", systemImage: "clock") {
            if appModel.logEntries.isEmpty {
                Text("暂无运行事件").font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(appModel.logEntries.prefix(3)) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        Text(entry.timestamp).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Text(entry.message).font(.caption).lineLimit(2)
                        Spacer(minLength: 0)
                    }
                }
            }
            Button("查看完整日志") { selectedPage = .diagnostics }.buttonStyle(.link)
        }
    }

    private var videoMonitor: some View {
        DashboardPanel(title: "视频监看", systemImage: "play.rectangle") {
            HStack {
                Picker("画面", selection: $previewMode) {
                    Text("原始采集").tag(0)
                    Text("360° 球面检查").tag(1)
                }.pickerStyle(.segmented).frame(width: 300)
                Spacer()
                Button("摄像头与画质设置") { selectedPage = .connections }.buttonStyle(.link)
            }
            if previewMode == 0 {
                RawFramePane(image: appModel.rawPreviewImage).frame(minHeight: 420)
            } else if appModel.isSpherePreviewEnabled {
                PanoramaInspectorPanel(image: appModel.rawPreviewImage)
            } else {
                DisabledSpherePanel(message: "当前输入不是 2:1 全景候选，球面检查不可用。原始采集画面仍可查看。")
            }
            HStack(spacing: 20) {
                Label(appModel.selectedCameraName, systemImage: "camera")
                Text(appModel.lastFrameInfo)
                Spacer()
                Text(appModel.selectedVideoQualityMode.displayName)
            }.font(.caption).foregroundStyle(.secondary)
            Text("原始采集和球面检查来自同一视频源。此处为监看预览，不代表 Vision Pro 的有效实时视野。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var diagnosticStatus: some View {
        DashboardPanel(title: "连接与指标", systemImage: "waveform.path.ecg") {
            Grid(alignment: .leading, horizontalSpacing: 30, verticalSpacing: 12) {
                GridRow { LabeledContent("网关", value: appModel.gatewayStatus); LabeledContent("PLC", value: plcStatusText) }
                GridRow { LabeledContent("中继视频", value: appModel.relayVideoStatus); LabeledContent("中继控制", value: appModel.relayControlStatus) }
                GridRow { LabeledContent("命令时延", value: appModel.monitoringCommandLatencyText); LabeledContent("视频端到端时延", value: appModel.monitoringVideoLatencyText) }
            }.font(.subheadline)
            Text("实际方向未确认；时延无法计算时保留原始未知状态。")
                .font(.caption).foregroundStyle(.secondary)
            if appModel.relayLastError != "无" {
                Text(appModel.relayLastError).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
    }

    private var trialToolsSection: some View {
        @Bindable var model = appModel
        return DashboardPanel(title: "高级试验工具", systemImage: "wrench.and.screwdriver") {
            DisclosureGroup("监护条件、准许范围与指令延迟") {
                VStack(alignment: .leading, spacing: 16) {
                    Toggle("现场直视监护，允许失视时运动", isOn: $model.directSightOverride)
                    Toggle("下次准许使用 30 秒对照试验", isOn: $model.comparison30s)
                    Toggle("下次准许限制为行走动作（含泵、行走使能和停止）", isOn: $model.limitLeaseToTravel)
                    Picker("实验指令延迟", selection: $model.controlDelayMs) {
                        ForEach([0, 50, 100, 200], id: \.self) { delay in Text("\(delay) ms").tag(delay) }
                    }.frame(maxWidth: 360)
                    Text("这些选项用于受控试验。现场直视监护会改变失视时的运动准许条件。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 14)
            }
        }
    }

    private var recordingStatusBar: some View {
        HStack(spacing: 20) {
            Label("数据记录 · \(appModel.isTrialRecording ? "记录中" : "未记录")", systemImage: appModel.isTrialRecording ? "record.circle.fill" : "externaldrive")
                .foregroundStyle(appModel.isTrialRecording ? Color.blue : Color.secondary)
            Divider().frame(height: 16)
            Label("录像 · \(appModel.videoRecordingStatus)", systemImage: "video")
                .foregroundStyle(appModel.isVideoRecording && !videoIsWaitingForFrame ? Color.blue : Color.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("试验记录") { selectedPage = .experiments }.buttonStyle(.link)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 26).padding(.vertical, 13)
        .background(.white.opacity(0.8))
    }

    private var sourceManagementSection: some View {
        VStack(spacing: 18) {
            HStack(spacing: 10) {
                Menu {
                    Button("网页 URL") { appModel.addContentSource(type: .url) }
                    Button("视频 VIDEO") { appModel.addContentSource(type: .video) }
                } label: { Label("新增内容源", systemImage: "plus") }
                Menu {
                    Button("导入 360 文件") { importPanoramaFiles() }
                    Button("导入 360 目录") { importPanoramaDirectory() }
                    if appModel.suggestedPanoramaImportPath != nil {
                        Button("导入默认 360 素材") { appModel.importSuggestedPanoramaDirectory() }
                    }
                } label: { Label("导入全景", systemImage: "square.and.arrow.down") }
                Button { appModel.refreshContentSourceStatus() } label: { Image(systemName: "arrow.clockwise") }
                    .help("刷新所有内容源状态")
                Spacer(minLength: 8)
                Button("同步到 Vision Pro") { appModel.syncContentSourcesToVision() }
                    .buttonStyle(.borderedProminent)
                Button(role: .destructive) { appModel.removeSelectedContentSource() } label: {
                    Image(systemName: "trash")
                }
                .disabled(appModel.selectedContentSourceID == nil)
                .help(appModel.contentSources.first(where: { $0.id == appModel.selectedContentSourceID }).map { "删除所选源：" + $0.name } ?? "请先选择内容源")
            }
            .controlSize(.large)
            HStack(alignment: .top, spacing: 20) {
                sourceListPane
                sourceEditorPane
            }
        }
    }

    private var gatewaySection: some View {
        DashboardPanel(title: "网关配置", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 14) {
                Picker("摄像头", selection: Binding(
                    get: { appModel.selectedCameraID ?? "" },
                    set: { appModel.selectCamera(id: $0) }
                )) {
                    ForEach(appModel.availableCameras) { camera in
                        Text(camera.name).tag(camera.id)
                    }
                }
                .pickerStyle(.menu)

                Picker("传输画质", selection: Binding(
                    get: { appModel.selectedVideoQualityMode },
                    set: { appModel.updateVideoQualityMode($0) }
                )) {
                    ForEach(VideoQualityMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                Text("切换画质会重新配置视频采集；试验期间请留意录像状态。")
                    .font(.caption).foregroundStyle(.secondary)

                Divider()

                LabeledContent("当前摄像头", value: appModel.selectedCameraName)
                LabeledContent("传输画质", value: appModel.selectedVideoQualityMode.displayName)
                LabeledContent("视频连接", value: "\(appModel.connectedVideoClients)")
                LabeledContent("控制连接", value: "\(appModel.connectedControlClients)")
                LabeledContent("视频编码", value: appModel.lastFrameInfo)

                Divider()

                Text("Vision Pro 局域网直连地址")
                    .font(.subheadline.weight(.semibold))
                Text("如果在同一个 Wi-Fi 下，可以直接在 Vision Pro 输入下面的私网地址。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                
                if !appModel.gatewayReachableHosts.isEmpty {
                    ForEach(appModel.gatewayReachableHosts, id: \.self) { host in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(host)
                                .font(.caption.monospaced())
                            HStack(spacing: 8) {
                                copyButton(title: "复制视频", value: appModel.publishedVideoSocketURL(host: host))
                                copyButton(title: "复制控制", value: appModel.publishedControlSocketURL(host: host))
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                
                Divider()

                Text("跨网络公网连接")
                    .font(.subheadline.weight(.semibold))
                Text("Mac 和 Vision Pro 填写同一中继地址与现场编号。使用各自的现场密钥建立加密连接；密钥仅保存在本机钥匙串。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("WSS 基础地址，例如 https://relay.example.com", text: Binding(get: { appModel.relayServerHost }, set: { appModel.relayServerHost = $0 }))
                    .textFieldStyle(.roundedBorder)
                TextField("现场编号，例如 site-001", text: Binding(get: { appModel.relayRoomID }, set: { appModel.relayRoomID = $0 }))
                    .textFieldStyle(.roundedBorder)
                SecureField("Mac 现场密钥（provider）", text: Binding(get: { appModel.relayAccessToken }, set: { appModel.relayAccessToken = $0 }))
                    .textFieldStyle(.roundedBorder)
                Button(appModel.isGatewayRunning ? "应用并重新连接" : "保存连接配置") {
                    appModel.applyRelayConfiguration()
                }
                .buttonStyle(.borderedProminent)

                LabeledContent("中继目标", value: appModel.relayTargetDescription)
                LabeledContent("中继视频", value: appModel.relayVideoStatus)
                LabeledContent("中继控制", value: appModel.relayControlStatus)
                Text("首次跨网联调建议在传输画质中选择“跨网流畅”，再按现场上行带宽提升画质。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if appModel.relayLastError != "无" {
                    Text("最近中继错误: \(appModel.relayLastError)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var deviceSummary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("设备摘要", systemImage: "gearshape.2").font(.subheadline.weight(.semibold))
                Spacer()
                Text("管片拼装机").font(.caption).foregroundStyle(.secondary)
            }
            MacAssemblerCommandSummary()
            Divider()
            HStack(alignment: .center, spacing: 12) {
                Label(appModel.latestSnapshot.softwareStopLatched == true ? "软件紧急停止已闭锁" : "控制锁：" + appModel.latestSnapshot.lockState,
                      systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(appModel.latestSnapshot.softwareStopLatched == true ? Color.red : .secondary)
                Spacer(minLength: 0)
                Button("解除软件紧急停止") { appModel.releaseEmergencyStop() }
                    .disabled(isOfflinePreview)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("safety.releaseSoftwareStop")
            }
            DisclosureGroup("查看设备详情") {
                VStack(alignment: .leading, spacing: 10) {
                    if !plcIsFresh {
                        Text("尚无有效 PLC 周期状态，下方设备摘要可能为历史或模拟数据。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(appModel.latestSnapshot.devices) { device in
                        DeviceCard(device: device, isFresh: plcIsFresh)
                    }
                }
                .padding(.top, 12)
            }
            .font(.subheadline)
            .accessibilityIdentifier("control.deviceDetails")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color(red: 0.83, green: 0.86, blue: 0.91).opacity(0.85), lineWidth: 1)
        }
    }

    private var siteSection: some View {
        DashboardPanel(title: "现场接口 (Modbus TCP Server)", systemImage: "point.3.connected.trianglepath.dotted") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Windows 模拟 PLC 的现场连接目标为 192.0.2.10:5020，站号为 255。下方是 Mac 的监听设置。")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                TextField(SiteConnectionConfig.defaultModbusEndpoint, text: Binding(
                    get: { appModel.siteEndpointText },
                    set: { appModel.siteEndpointText = $0 }
                ))
                .textFieldStyle(.roundedBorder)

                HStack(spacing: 12) {
                    Button("启动现场接口") {
                        appModel.connectSite()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("断开现场接口") {
                        appModel.disconnectSite()
                    }
                    .buttonStyle(.bordered)
                }

                Divider()
                Text(appModel.siteStatus)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var fieldLeaseSection: some View {
        @Bindable var model = appModel
        return MacControlPanel(title: "现场远控准许") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 9) {
                    Circle().fill(leaseColor).frame(width: 7, height: 7).padding(.top, 5)
                    Text(leaseStatusText).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                }
                permissionStatus("PLC 控制权", value: controlSourceSummary, symbol: "cpu")
                    .help(controlSourceText)
                permissionStatus("Vision Pro", value: controlSessionText, symbol: "visionpro")
                if let notice = appModel.fieldGrantNotice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                Toggle("现场允许条件", isOn: $model.fieldPermissionEnabled)
                    .disabled(isOfflinePreview)
                    .help("现场允许条件（perm）；原有准许条件与联锁保持不变")
                    .accessibilityIdentifier("control.fieldPermission")
                VStack(spacing: 8) {
                    Button { appModel.grantFieldLease() } label: {
                        Label("准许当前 Vision Pro", systemImage: "key.fill")
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isOfflinePreview || !canGrantFieldLease)
                    .accessibilityIdentifier("control.grantFieldLease")
                    Button { appModel.revokeFieldLease() } label: {
                        Label("Mac 锁定远控", systemImage: "lock.fill")
                            .frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isOfflinePreview || !leaseIsActive)
                    .accessibilityIdentifier("control.revokeFieldLease")
                }
                DisclosureGroup("准许与接管说明") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(controlSourceText)
                        Text("现场遥控器接管后，远程行走和旋转回零，泵和使能保持。交还控制权后，需在 Mac 重新准许。对照试验设置见“诊断日志”。")
                    }
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                }
                .font(.caption)
            }
        }
    }

    private func permissionStatus(_ title: String, value: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 14).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
                Text(value).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var controlSessionText: String {
        if let name = appModel.connectedControlClientName { return name }
        if !appModel.isGatewayRunning { return "请先启动网关" }
        if appModel.connectedControlClients > 0 { return "控制通道已连接，等待头显握手" }
        return "等待头显连接控制通道"
    }

    private var controlSourceSummary: String {
        switch appModel.latestSnapshot.plcControlSource {
        case "remote": return "PLC 已交还，可申请远控"
        case "local": return "现场遥控器持有"
        case "awaitingNeutral": return "等待 PLC 确认方向回零"
        case "stale": return "PLC 状态超时，等待恢复"
        default: return plcIsFresh ? "等待 PLC 控制权上报" : "等待 PLC 状态与控制权"
        }
    }

    private var controlSourceText: String {
        switch appModel.latestSnapshot.plcControlSource {
        case "remote": return "PLC 已交还，可申请远控"
        case "local": return "现场遥控器持有"
        case "awaitingNeutral": return "现场已交还，等待 PLC 回读零方向并上报状态"
        case "stale": return "PLC 上报超时"
        default:
            if let age = appModel.latestSnapshot.plcReportAgeMs, age <= 1000 {
                return "已收到 PLC 周期状态，等待有效的 40121 控制来源和 40122 接管计数"
            }
            return "等待 PLC 周期状态及 40121、40122 控制权上报"
        }
    }

    private var leaseStatusText: String {
        let snapshot = appModel.latestSnapshot
        if snapshot.softwareStopLatched == true { return "软件紧急停止已闭锁，请先在 Mac 解除" }
        switch snapshot.leaseStatus {
        case "active":
            let term = snapshot.leaseMode == "continuous" ? "Mac 持续准许"
                : String(format: "对照试验剩余 %.1f 秒", (snapshot.leaseRemainingMs ?? 0) / 1000)
            return term + (snapshot.headsetLocked == true ? " · Vision Pro 已自锁" : " · Vision Pro 可操作")
        case "expired": return "对照准许已到期，需 Mac 重新准许"
        case "revoked": return snapshot.leaseRevokeReason ?? "现场准许已撤销"
        case "heartbeat_timeout": return "Vision Pro 心跳超时，需 Mac 重新准许"
        default: return "等待 Mac 准许"
        }
    }

    private var previewSection: some View {
        DashboardPanel(title: "原始帧预览", systemImage: "photo.on.rectangle") {
            VStack(alignment: .leading, spacing: 14) {
                Text("这里显示的是刚从 Mac 摄像头采集出来的原始帧，不做任何球面投影、不做拉伸判断。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                RawFramePane(image: appModel.rawPreviewImage)
            }
        }
    }

    private var experimentRecordingSection: some View {
        DashboardPanel(title: "试验记录 · 数据与全景录像", systemImage: "record.circle") {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: experimentCaptureReady ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(experimentReadinessMessage)
                            .font(.subheadline.weight(.semibold))
                        Text("每次控制试验前，确认下方两项均已开启；结束后保存数据与全景视频。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if appModel.experimentRecordingBusy {
                        ProgressView().controlSize(.small)
                    }
                }
                .foregroundStyle(experimentCaptureReady ? Color.green : Color.orange)
                .padding(12)
                .background((experimentCaptureReady ? Color.green : Color.orange).opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                HStack(alignment: .top, spacing: 12) {
                    recordingStatusCard(
                        title: "试验数据",
                        value: appModel.monitoringCurrentTrialState,
                        detail: appModel.isTrialRecording ? "正在记录指令、反馈与视频指标" : "等待开始本次试验",
                        systemImage: "waveform.path.ecg",
                        color: appModel.isTrialRecording ? .green : .secondary
                    )
                    recordingStatusCard(
                        title: "全景过程视频",
                        value: appModel.videoRecordingStatus,
                        detail: appModel.isVideoRecording ? "结束后与本次试验关联归档" : "请确认摄像头已连接并输出画面",
                        systemImage: "video.badge.waveform",
                        color: appModel.isVideoRecording ? (videoIsWaitingForFrame ? .orange : .green) : .secondary
                    )
                }

                HStack(spacing: 12) {
                    TextField("试验编号", text: experimentBinding(\.monitoringTrialID))
                    TextField("试验工况", text: experimentBinding(\.monitoringConditionName))
                }
                .textFieldStyle(.roundedBorder)
                .disabled(experimentContextLocked)

                HStack(spacing: 12) {
                    Button {
                        appModel.startExperimentCapture()
                    } label: {
                        Label("开始试验 · 数据＋全景录像", systemImage: "record.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(appModel.experimentRecordingBusy || (appModel.isTrialRecording && appModel.isVideoRecording))

                    Button {
                        Task { await appModel.finishExperimentCapture() }
                    } label: {
                        Label("结束试验并导出", systemImage: "stop.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(appModel.experimentRecordingBusy || (!appModel.isTrialRecording && !appModel.isVideoRecording))
                    Spacer(minLength: 0)
                }

                HStack(spacing: 12) {
                    Picker("试验结果", selection: experimentBinding(\.experimentResult)) {
                        Text("未判定").tag("pending")
                        Text("成功").tag("success")
                        Text("失败").tag("failure")
                        Text("无效").tag("invalid")
                    }
                    .frame(width: 220)
                    TextField("试验备注 / 异常说明", text: experimentBinding(\.monitoringNotes))
                        .textFieldStyle(.roundedBorder)
                }
                .disabled(appModel.experimentRecordingBusy)
                if appModel.experimentResult == "pending" {
                    Text("结果由操作者根据现场表现判定；未判定记录不会计为成功样本。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !appModel.experimentRecordingMessage.isEmpty {
                    Text(appModel.experimentRecordingMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                DisclosureGroup("试验配置、监测指标与归档") {
                    experimentDetails
                        .padding(.top, 10)
                }
                .font(.subheadline)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke((experimentCaptureReady ? Color.green : Color.orange).opacity(0.25), lineWidth: 1)
        )
    }

    private var experimentDetails: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                TextField("计划试验动作", text: experimentBinding(\.monitoringActionName))
                TextField("操作者", text: experimentBinding(\.monitoringOperatorID))
                Picker("试验模式", selection: experimentBinding(\.monitoringMode)) {
                    Text("待确认").tag("待确认")
                    Text("SIL").tag("SIL")
                    Text("HIL").tag("HIL")
                    Text("现场 PLC").tag("现场PLC")
                }
            }
            .textFieldStyle(.roundedBorder)
            .disabled(experimentContextLocked)

            HStack(spacing: 12) {
                Picker("网络工况", selection: Binding(
                    get: { ["局域网", "公网中继"].contains(appModel.monitoringNetworkCondition) ? appModel.monitoringNetworkCondition : "自定义" },
                    set: { appModel.monitoringNetworkCondition = $0 }
                )) {
                    Text("局域网").tag("局域网")
                    Text("公网中继").tag("公网中继")
                    Text("自定义").tag("自定义")
                }
                .frame(width: 250)
                if !["局域网", "公网中继"].contains(appModel.monitoringNetworkCondition) {
                    TextField("网络工况说明", text: experimentBinding(\.monitoringNetworkCondition))
                        .textFieldStyle(.roundedBorder)
                }
                Spacer(minLength: 0)
                Button("新建监测会话") { appModel.startNewMonitoringSession() }
                    .buttonStyle(.bordered)
            }
            .disabled(experimentContextLocked)

            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 8) {
                GridRow {
                    LabeledContent("命令时延", value: appModel.monitoringCommandLatencyText)
                    LabeledContent("视频端到端时延", value: appModel.monitoringVideoLatencyText)
                }
                GridRow {
                    LabeledContent("视频帧统计", value: "接收 \(appModel.monitoringReceivedFrameCount) / 解码 \(appModel.monitoringDecodedFrameCount) / 显示回调 \(appModel.monitoringDisplayedFrameCount)")
                    LabeledContent("会话编号", value: appModel.monitoringSessionID)
                }
            }
            .font(.caption)
            Text(appModel.monitoringLastBatchSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("保存位置", value: appModel.stateExportDirectoryPath.isEmpty ? "未设置" : appModel.stateExportDirectoryPath)
                if !appModel.experimentArchiveDirectoryPath.isEmpty {
                    LabeledContent("本次 / 最近试验归档", value: appModel.experimentArchiveDirectoryPath)
                }
                LabeledContent("录像文件", value: appModel.activeVideoRecordingFilePath)
                HStack(spacing: 10) {
                    Button("选择保存目录") { chooseStateExportDirectory() }
                        .disabled(experimentContextLocked)
                    Button("打开保存目录") { openStateExportDirectory() }
                        .disabled(appModel.stateExportDirectoryPath.isEmpty)
                    Button("打开试验归档") { openExperimentArchiveDirectory() }
                        .disabled(appModel.experimentArchiveDirectoryPath.isEmpty)
                    Button("打开录像目录") { openVideoRecordingDirectory() }
                        .disabled(appModel.videoRecordingDirectoryPath.isEmpty)
                    if appModel.monitoringCurrentTrialState.contains("失败") {
                        Button("重试导出") {
                            Task { await appModel.retryExperimentExport() }
                        }
                        .disabled(experimentContextLocked || appModel.experimentArchiveDirectoryPath.isEmpty)
                    }
                }
                .buttonStyle(.bordered)
            }
            .font(.caption)
            .textSelection(.enabled)

            DisclosureGroup("单独录制选项") {
                HStack(spacing: 10) {
                    Button("仅开始数据记录") { appModel.startMonitoringRecording() }
                        .disabled(appModel.isTrialRecording || appModel.experimentRecordingBusy)
                    Button("仅结束数据记录") { appModel.stopMonitoringRecording(notes: appModel.monitoringNotes) }
                        .disabled(!appModel.isTrialRecording || appModel.experimentRecordingBusy)
                    Button("仅开始录像") { appModel.startVideoRecording() }
                        .disabled(appModel.isVideoRecording || appModel.experimentRecordingBusy)
                    Button("仅结束录像") {
                        Task { await appModel.stopVideoRecording() }
                    }
                    .disabled(!appModel.isVideoRecording || appModel.experimentRecordingBusy)
                }
                .buttonStyle(.bordered)
                .padding(.top, 8)
            }
            .font(.caption)

            if !appModel.monitoringTrialHistory.isEmpty {
                Divider()
                Text("最近试验").font(.caption.weight(.semibold))
                ForEach(appModel.monitoringTrialHistory.suffix(5).reversed()) { record in
                    HStack(spacing: 12) {
                        Text(record.trialID).font(.caption.monospaced())
                        Text(record.conditionName).font(.caption)
                        Spacer()
                        Text(trialOutcomeText(record.outcome))
                            .font(.caption)
                            .foregroundStyle(record.outcome == "success" ? Color.green : Color.secondary)
                        Label(record.exported ? "已导出" : "导出未完成", systemImage: record.exported ? "checkmark.circle" : "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(record.exported ? Color.green : Color.orange)
                    }
                }
            }
        }
    }

    private var experimentContextLocked: Bool {
        appModel.isTrialRecording || appModel.isVideoRecording || appModel.experimentRecordingBusy
    }

    private var videoIsWaitingForFrame: Bool {
        appModel.videoRecordingStatus.contains("等待")
    }

    private var experimentCaptureReady: Bool {
        appModel.isTrialRecording && appModel.isVideoRecording && !videoIsWaitingForFrame
    }

    private var experimentReadinessMessage: String {
        if appModel.experimentRecordingBusy { return "正在整理试验数据与录像，请稍候" }
        if experimentCaptureReady { return "数据记录与全景录像均已开启" }
        if appModel.isTrialRecording && appModel.isVideoRecording { return "数据已开始记录，录像正在等待摄像头首帧" }
        if appModel.isTrialRecording { return "数据正在记录，请同时开启全景录像" }
        if appModel.isVideoRecording { return "全景录像已开启，请同时开启试验数据记录" }
        return "试验前请先开启：数据记录 ＋ 全景录像"
    }

    private func experimentBinding(_ keyPath: ReferenceWritableKeyPath<AppModel, String>) -> Binding<String> {
        Binding(get: { appModel[keyPath: keyPath] }, set: { appModel[keyPath: keyPath] = $0 })
    }

    private func trialOutcomeText(_ outcome: String) -> String {
        switch outcome {
        case "success": "成功"
        case "failure": "失败"
        case "invalid": "无效"
        default: "未判定"
        }
    }

    private func recordingStatusCard(title: String, value: String, detail: String, systemImage: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value).font(.headline).foregroundStyle(color)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }

    private var inspectionSection: some View {
        DashboardPanel(title: "输入判定与球面检查", systemImage: "scope") {
            VStack(alignment: .leading, spacing: 14) {
                LabeledContent("原始帧尺寸", value: "\(appModel.rawFrameWidth)x\(appModel.rawFrameHeight)")
                LabeledContent("原始帧比例", value: String(format: "%.3f", appModel.rawFrameAspectRatio))
                LabeledContent("判定类型", value: appModel.rawFrameType)
                LabeledContent("投影模式", value: appModel.projectionMode)
                LabeledContent("球面贴图", value: appModel.isSpherePreviewEnabled ? "已启用" : "已禁用")
                LabeledContent("原始帧保存", value: appModel.rawFramesDirectory)

                if !appModel.supportedFormats.isEmpty {
                    Divider()
                    Text("当前摄像头支持格式")
                        .font(.subheadline.weight(.semibold))
                    ForEach(appModel.supportedFormats.prefix(8)) { format in
                        Text(format.displayText)
                            .font(.caption.monospaced())
                            .foregroundStyle(format.isPanoramaCandidate ? .green : .secondary)
                    }
                }

                Divider()

                if appModel.isSpherePreviewEnabled {
                    PanoramaInspectorPanel(image: appModel.rawPreviewImage)
                } else {
                    DisabledSpherePanel(
                        message: "当前输入不是 2:1 全景候选，已禁止进入球面贴图，避免把普通 16:9 画面错误当成全景。"
                    )
                }
            }
        }
    }

    private var filteredLogEntries: [AppModel.LogEntry] {
        Array(appModel.logEntries.prefix(50)).filter {
            logSearch.isEmpty || $0.message.localizedCaseInsensitiveContains(logSearch) || $0.timestamp.contains(logSearch)
        }
    }

    private var logSection: some View {
        DashboardPanel(title: "运行日志", systemImage: "terminal") {
            TextField("筛选已有日志内容", text: $logSearch)
                .textFieldStyle(.roundedBorder)
            if filteredLogEntries.isEmpty {
                Text(logSearch.isEmpty ? "暂无运行日志" : "没有匹配的日志")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 18)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(filteredLogEntries) { entry in
                        HStack(alignment: .top, spacing: 10) {
                            Text(entry.timestamp)
                                .foregroundStyle(.secondary)
                            Text(entry.message)
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                        }
                        .font(.system(.caption, design: .monospaced))
                        .padding(.vertical, 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 280, maxHeight: 420)
        }
    }

    private var sourceListPane: some View {
        DashboardPanel(title: "源列表", systemImage: "list.bullet.rectangle") {
            VStack(alignment: .leading, spacing: 10) {
                List(selection: Binding(
                    get: { appModel.selectedContentSourceID },
                    set: { appModel.selectContentSource(id: $0) }
                )) {
                    ForEach(appModel.contentSources) { source in
                        HStack(spacing: 10) {
                            Image(systemName: source.type.symbolName)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.name)
                                Text("\(source.type.displayName) • \(source.group)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(source.lastStatus ?? "unknown")
                                .font(.caption2.monospaced())
                                .foregroundStyle((source.lastStatus ?? "") == "ok" ? .green : .secondary)
                        }
                        .tag(Optional(source.id))
                    }
                }
                .frame(minHeight: 520)

                HStack {
                    Button("上移") {
                        appModel.moveSelectedContentSourceUp()
                    }
                    .disabled(appModel.selectedContentSourceID == nil)
                    Button("下移") {
                        appModel.moveSelectedContentSourceDown()
                    }
                    .disabled(appModel.selectedContentSourceID == nil)
                }
            }
        }
        .frame(width: 280)
    }

    private var sourceEditorPane: some View {
        DashboardPanel(title: "源详情 / 编辑", systemImage: "square.and.pencil") {
            if appModel.selectedContentSourceID == nil {
                Text("请选择一个内容源")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 520)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("名称", text: $sourceDraft.name)
                        Picker("类型", selection: $sourceDraft.type) {
                            Text(ContentSourceType.url.displayName).tag(ContentSourceType.url)
                            Text(ContentSourceType.video.displayName).tag(ContentSourceType.video)
                            Text(ContentSourceType.panoramaPhoto.displayName).tag(ContentSourceType.panoramaPhoto)
                            Text(ContentSourceType.panoramaVideo.displayName).tag(ContentSourceType.panoramaVideo)
                        }
                        .pickerStyle(.menu)

                        TextField("分组", text: $sourceDraft.group)
                        TextField("图标", text: $sourceDraft.icon)
                        TextField("描述", text: $sourceDraft.description)

                        Toggle("启用", isOn: $sourceDraft.enabled)
                        Toggle("Vision Pro 显示", isOn: $sourceDraft.showOnVisionPro)
                        Toggle("默认显示", isOn: $sourceDraft.defaultVisible)

                        if sourceDraft.type == .url {
                            TextField("URL 地址", text: $sourceDraft.url)
                            Toggle("允许刷新", isOn: $sourceDraft.allowRefresh)
                            Toggle("需要认证", isOn: $sourceDraft.requiresAuth)
                            Toggle("通过 Mac 代理", isOn: $sourceDraft.proxyThroughMac)
                            if sourceDraft.requiresAuth {
                                TextField("用户名", text: $sourceDraft.username)
                                SecureField("密码", text: $sourceDraft.password)
                            }
                        } else if sourceDraft.type == .video {
                            TextField("视频流地址", text: $sourceDraft.streamUrl)
                            TextField("协议", text: $sourceDraft.streamProtocol)
                            Toggle("默认静音", isOn: $sourceDraft.muted)
                        } else {
                            LabeledContent("本地文件", value: sourceDraft.localFilePath.isEmpty ? "未绑定" : sourceDraft.localFilePath)
                            LabeledContent("发布 URL", value: sourceDraft.streamUrl.isEmpty ? "待生成" : sourceDraft.streamUrl)
                            LabeledContent("相对路径", value: sourceDraft.mediaRelativePath.isEmpty ? "未设置" : sourceDraft.mediaRelativePath)
                            if sourceDraft.type == .panoramaVideo {
                                Toggle("默认静音", isOn: $sourceDraft.muted)
                            }
                        }

                        TextField("宽度", value: $sourceDraft.width, format: .number)
                        TextField("高度", value: $sourceDraft.height, format: .number)

                        HStack(spacing: 10) {
                            Button("保存") {
                                saveCurrentDraft()
                            }
                            .buttonStyle(.borderedProminent)

                            Button("测试打开") {
                                appModel.refreshContentSourceStatus()
                            }
                            .buttonStyle(.bordered)

                            Button("复制 ID") {
                                if let id = appModel.selectedContentSourceID {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(id, forType: .string)
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.top, 6)
                }
                .frame(minHeight: 520)
            }
        }
    }

    private func syncDraftFromSelection() {
        guard let id = appModel.selectedContentSourceID,
              let source = appModel.contentSources.first(where: { $0.id == id }) else {
            sourceDraft = ContentSourceDraft()
            return
        }
        sourceDraft = ContentSourceDraft(source: source)
    }

    @ViewBuilder
    private func labeledSocketRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(value)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                copyButton(title: "复制", value: value)
            }
        }
    }

    @ViewBuilder
    private func copyButton(title: String, value: String) -> some View {
        Button(title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        }
        .buttonStyle(.bordered)
    }

    private func saveCurrentDraft() {
        guard let id = appModel.selectedContentSourceID else { return }
        let order = appModel.contentSources.firstIndex(where: { $0.id == id }).map { $0 + 1 } ?? 1
        appModel.upsertContentSource(sourceDraft.toSource(id: id, sortOrder: order))
    }

    private func importPanoramaFiles() {
        let panel = NSOpenPanel()
        panel.title = "选择全景照片或全景视频"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedFileTypes = ["jpg", "jpeg", "png", "heic", "webp", "mp4", "mov", "m4v"]
        guard panel.runModal() == .OK else { return }
        appModel.importPanoramaFiles(urls: panel.urls)
    }

    private func importPanoramaDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择包含 360 素材的目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        appModel.importPanoramaDirectory(url: url)
    }

    private func chooseStateExportDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择试验数据与录像保存目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        appModel.configureStateExportDirectory(url: url)
    }

    private func openStateExportDirectory() {
        guard !appModel.stateExportDirectoryPath.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: appModel.stateExportDirectoryPath, isDirectory: true))
    }

    private func openExperimentArchiveDirectory() {
        guard !appModel.experimentArchiveDirectoryPath.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: appModel.experimentArchiveDirectoryPath, isDirectory: true))
    }

    private func openVideoRecordingDirectory() {
        guard !appModel.videoRecordingDirectoryPath.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: appModel.videoRecordingDirectoryPath, isDirectory: true))
    }
}

extension ContentView {
    @ViewBuilder
    private func calibrationRow(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        format: String,
        action: @escaping (Double) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(String(format: format, value))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { value },
                    set: { action($0) }
                ),
                in: range
            )
        }
    }
}

private enum DashboardPage: String, CaseIterable, Identifiable {
    case overview, video, rebuild, review, ar, control, experiments, sources, connections, diagnostics
    var id: String { rawValue }
    static let workPages: [Self] = [.overview, .video, .rebuild, .review, .ar, .control, .experiments]
    static let managementPages: [Self] = [.sources, .connections, .diagnostics]
    var title: String {
        switch self {
        case .overview: "运行总览"
        case .rebuild: "模型重建"
        case .review: "拼装沙盘"
        case .ar: "现场 AR"
        case .video: "视频监看"
        case .control: "设备与远控"
        case .experiments: "试验记录"
        case .sources: "内容源"
        case .connections: "连接设置"
        case .diagnostics: "诊断日志"
        }
    }
    var symbol: String {
        switch self {
        case .overview: "house"
        case .rebuild: "cube.transparent"
        case .review: "square.stack.3d.up"
        case .ar: "viewfinder"
        case .video: "play.rectangle"
        case .control: "slider.horizontal.3"
        case .experiments: "doc.text"
        case .sources: "folder"
        case .connections: "link"
        case .diagnostics: "list.bullet.rectangle"
        }
    }
    var subtitle: String {
        switch self {
        case .overview: "现场状态，一目了然"
        case .rebuild: "X5 直连 Mac · 固定机位单帧重建与多机位建图"
        case .review: "单片拼装流程演示 · 历史请求只读复盘"
        case .ar: "图像轮廓 · 局部特征复定位"
        case .video: "聚焦当前画面，原始采集与球面检查分别查看"
        case .control: "泵、方向与使能集中操作；现场准许与共享反馈分别查看"
        case .experiments: "准备、记录与归档，数据和录像分别核验"
        case .sources: "管理网页、视频与全景素材，同步到 Vision Pro"
        case .connections: "连接现场设备，配置视频与远程通道"
        case .diagnostics: "查看原始事件、连接指标与高级试验选项"
        }
    }
}

private struct StatusPill: View {
    let title: String
    let symbol: String
    let color: Color
    var body: some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(color.opacity(0.07), in: Capsule())
            .fixedSize()
    }
}

private struct ContentSourceDraft {
    var name = ""
    var type: ContentSourceType = .url
    var enabled = true
    var showOnVisionPro = true
    var group = "默认"
    var icon = "globe"
    var description = ""
    var defaultVisible = false
    var url = "https://"
    var allowRefresh = true
    var requiresAuth = false
    var proxyThroughMac = false
    var username = ""
    var password = ""
    var streamUrl = "https://"
    var streamProtocol = "hls"
    var muted = true
    var width = 1280
    var height = 800
    var localFilePath = ""
    var mediaRelativePath = ""
    var mediaMimeType = ""

    init() {}

    init(source: ContentSourceItem) {
        name = source.name
        type = source.type
        enabled = source.enabled
        showOnVisionPro = source.showOnVisionPro
        group = source.group
        icon = source.icon
        description = source.description
        defaultVisible = source.defaultVisible == true
        url = source.url ?? "https://"
        allowRefresh = source.allowRefresh ?? true
        requiresAuth = source.requiresAuth ?? false
        proxyThroughMac = source.proxyThroughMac ?? false
        username = source.username ?? ""
        password = source.password ?? ""
        streamUrl = source.streamUrl ?? "https://"
        streamProtocol = source.streamProtocol ?? "hls"
        muted = source.muted ?? true
        width = source.width ?? (source.type == .video ? 960 : 1280)
        height = source.height ?? (source.type == .video ? 540 : 800)
        localFilePath = source.localFilePath ?? ""
        mediaRelativePath = source.mediaRelativePath ?? ""
        mediaMimeType = source.mediaMimeType ?? ""
    }

    func toSource(id: String, sortOrder: Int) -> ContentSourceItem {
        let timestamp = ContentSourceItem.nowISO()
        let isPanorama = type.isPanoramaScene
        return ContentSourceItem(
            id: id,
            name: name,
            type: type,
            enabled: enabled,
            showOnVisionPro: showOnVisionPro,
            sortOrder: sortOrder,
            group: group,
            icon: icon,
            description: description,
            displayMode: isPanorama ? "immersive" : "window",
            createdAt: timestamp,
            updatedAt: timestamp,
            url: type == .url ? url : nil,
            openMode: type == .url ? "embedded-webview" : nil,
            streamUrl: type == .url ? nil : streamUrl,
            streamProtocol: type == .video ? streamProtocol : (isPanorama ? "http-file" : nil),
            width: width,
            height: height,
            allowRefresh: type == .url ? allowRefresh : nil,
            requiresAuth: type == .url ? requiresAuth : nil,
            proxyThroughMac: type == .url ? proxyThroughMac : (isPanorama ? true : nil),
            defaultVisible: defaultVisible,
            username: type == .url ? (username.isEmpty ? nil : username) : nil,
            password: type == .url ? (password.isEmpty ? nil : password) : nil,
            muted: (type == .video || type == .panoramaVideo) ? muted : nil,
            lastStatus: "unknown",
            lastCheckedAt: nil,
            localFilePath: isPanorama ? (localFilePath.isEmpty ? nil : localFilePath) : nil,
            mediaRelativePath: isPanorama ? (mediaRelativePath.isEmpty ? nil : mediaRelativePath) : nil,
            mediaMimeType: isPanorama ? (mediaMimeType.isEmpty ? nil : mediaMimeType) : nil
        )
    }
}

struct DashboardPanel<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(red: 0.84, green: 0.87, blue: 0.91).opacity(0.8), lineWidth: 1)
        )
    }
}

private struct StatusTile: View {
    let title: String
    let value: String
    let detail: String
    let color: Color
    let systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
            Text(value)
                .font(.headline)
                .lineLimit(3)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(color.opacity(0.08))
        )
    }
}

private struct DeviceCard: View {
    let device: SiteDeviceState
    let isFresh: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: device.id == "auxPump" ? "drop.circle" : "gear.circle")
                .font(.system(size: 26))
                .foregroundStyle(isFresh && device.isRunning ? .blue : .secondary)

            VStack(alignment: .leading, spacing: 4) {
                Text(device.name)
                    .font(.headline)
                Text(device.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text(isFresh ? (device.isRunning ? "运行中" : "待机") : "待有效 PLC 状态")
                    .font(.subheadline.weight(.semibold))
                if isFresh, let rpm = device.rpm {
                    Text("\(rpm, specifier: "%.2f") rpm")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.025))
        )
    }
}

private struct PanoramaInspectorPanel: View {
    let image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("360° 拖拽检查")
                .font(.subheadline.weight(.semibold))
            Text("拖动画面，检查前后接缝、比例与地平线。")
                .font(.caption)
                .foregroundStyle(.secondary)
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black.opacity(0.9))
                if let image {
                    PanoramaInspectorView(image: image)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    Text("等待全景画面")
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .frame(minHeight: 320)
        }
    }
}

private struct RawFramePane: View {
    let image: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black.opacity(0.9))
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(10)
            } else {
                Text("等待原始帧")
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .frame(minHeight: 280)
    }
}

private struct DisabledSpherePanel: View {
    let message: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black.opacity(0.9))
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .padding(24)
        }
        .frame(minHeight: 320)
    }
}

private struct PanoramaInspectorView: NSViewRepresentable {
    let image: CGImage

    func makeNSView(context: Context) -> DraggablePanoramaSCNView {
        let view = DraggablePanoramaSCNView(frame: .zero)
        view.configure(with: image)
        return view
    }

    func updateNSView(_ nsView: DraggablePanoramaSCNView, context: Context) {
        nsView.configure(with: image)
    }
}

private final class DraggablePanoramaSCNView: SCNView {
    private let sphereNode = SCNNode()
    private let cameraNode = SCNNode()
    private let material = SCNMaterial()
    private var lastPoint: CGPoint = .zero
    private var currentImageID: UInt = 0

    override init(frame frameRect: NSRect, options: [String : Any]? = nil) {
        super.init(frame: frameRect, options: options)

        scene = SCNScene()
        backgroundColor = .black
        isPlaying = false
        rendersContinuously = false

        let sphere = SCNSphere(radius: 30)
        sphere.segmentCount = 96
        material.isDoubleSided = true
        sphere.materials = [material]

        sphereNode.geometry = sphere
        sphereNode.scale = SCNVector3(1, 1, -1)
        scene?.rootNode.addChildNode(sphereNode)

        let camera = SCNCamera()
        camera.fieldOfView = 75
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, 0)
        scene?.rootNode.addChildNode(cameraNode)
        pointOfView = cameraNode
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with image: CGImage) {
        let imageID = UInt(bitPattern: Unmanaged.passUnretained(image).toOpaque())
        guard imageID != currentImageID else { return }
        currentImageID = imageID
        material.diffuse.contents = image
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        lastPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let dx = point.x - lastPoint.x
        let dy = point.y - lastPoint.y
        let sensitivity: CGFloat = 0.005
        let halfPi: CGFloat = .pi / 2

        cameraNode.eulerAngles.y -= dx * sensitivity
        cameraNode.eulerAngles.x = max(-halfPi, min(halfPi, cameraNode.eulerAngles.x - dy * sensitivity))
        lastPoint = point
    }
}

#Preview {
    ContentView()
        .environment(AppModel())
}
