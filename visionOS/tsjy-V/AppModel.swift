import Foundation
import CoreVideo
import Observation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    let siteReceiver = SceneReceiver()
    let arReview = ARReviewState()
    enum ControlAction {
        case startPump
        case stopPump
        case moveForward
        case moveBackward
        case stopTravel
        case rotateClockwise
        case rotateCounterclockwise
        case stopRotation
        case setTravelEnable(Bool)
        case setCylinderEnable(Bool)

        var title: String {
            switch self {
            case .startPump: return "启动辅助泵"
            case .stopPump: return "停止辅助泵"
            case .moveForward: return "前进"
            case .moveBackward: return "后退"
            case .stopTravel: return "停止行走"
            case .rotateClockwise: return "顺时针"
            case .rotateCounterclockwise: return "逆时针"
            case .stopRotation: return "停止旋转"
            case .setTravelEnable(let enabled): return enabled ? "打开旋转/行走允许" : "关闭旋转/行走允许"
            case .setCylinderEnable(let enabled): return enabled ? "打开伸缩油缸允许" : "关闭伸缩油缸允许"
            }
        }

    }

    enum ImmersiveSpaceState {
        case closed
        case inTransition
        case open
    }

    enum ConnectionMode: String, CaseIterable, Identifiable {
        case automatic
        case manual

        var id: String { rawValue }

        var title: String {
            switch self {
            case .automatic:
                "自动发现"
            case .manual:
                "手动输入"
            }
        }
    }

    let immersiveSpaceID = "ImmersiveSpace"
    var immersiveSpaceState = ImmersiveSpaceState.closed
    var immersionStyle: ImmersionStyle = .mixed
    private(set) var isPanoramaTransitionActive = false

    var discoveredGateways: [DiscoveredGateway] = []
    var selectedGateway: DiscoveredGateway?
    var connectionStatus = "未连接"
    var controlStatus = "未连接"
    private(set) var hasControlSession = false
    var videoStatus = "未连接"
    var latestSnapshot: GatewaySnapshot?
    var videoConfiguration: VideoConfiguration?
    var latestFrameImage: CGImage?
    @ObservationIgnored private(set) var latestDecodedFrame: FrameDecodeService.DecodedFrame?
    @ObservationIgnored private var latestPreviewFrame: FrameDecodeService.DecodedFrame?
    var latestPreviewSequence: UInt64 = 0
    var videoStreamID = UUID()
    private var clockEstimate: VideoClockEstimate?
    private var liveDisplayUptime: TimeInterval?
    private var liveSubmitLatencyMs: Int?
    private var liveCaptureMs: Double?
    private var visionWatchdog: Task<Void, Never>?
    private var reportedSightLost = true
    @ObservationIgnored private var framesAwaitingGPU: Set<UInt64> = []
    var latestFrameSequence: UInt64 = 0
    var latestFrameLabel = "暂无视频画面"
    var latestFrameLatencyMs: Int = 0
    var latestFrameAspectRatio: Double = 0
    var latestFrameType = "未知"
    var isPanoramaEligible = false
    private(set) var heartbeatTrialDeadline: TimeInterval?
    private(set) var heartbeatTrialStatus = ""
    private(set) var gatewayWriteShadow = GatewayWriteShadow()
    private(set) var plcStatusShadow = PLCStatusShadow()
    private(set) var leaseEvidence = LeaseEvidence()
    var hasSiteGrant: Bool { leaseEvidence.displayStatus(at: ProcessInfo.processInfo.systemUptime) == "active" }
    var isSessionArmed: Bool { leaseEvidence.canOperate(at: ProcessInfo.processInfo.systemUptime) }
    var canLockHeadset: Bool { leaseEvidence.canRequestLock(at: ProcessInfo.processInfo.systemUptime) }
    var canUnlockHeadset: Bool { leaseEvidence.canRequestUnlock(at: ProcessInfo.processInfo.systemUptime) }
    func authorizationText(at now: TimeInterval, english: Bool = false) -> String {
        func label(_ zh: String, _ en: String) -> String { english ? en : zh }
        guard hasControlSession else {
            return label("控制会话未建立 · 请连接 Mac 控制网关", "No control session · connect to the Mac control gateway")
        }
        if leaseEvidence.revision == nil {
            return label("控制会话已连接 · 未收到双层准许状态，请核对 Mac 软件版本", "Control session connected · check the Mac version for two-level authorization support")
        }
        if leaseEvidence.plcControlSource == "local" {
            return label("现场遥控器已接管 · 交还后需 Mac 准许", "On-site handheld in control · new Mac grant required")
        }
        if leaseEvidence.plcControlSource == "awaitingNeutral" {
            return label("遥控器已交还 · 等待 PLC 回读运动零指令并更新反馈", "Handheld released · awaiting PLC read of neutral motion commands and fresh feedback")
        }
        if leaseEvidence.plcControlSource == "stale" || leaseEvidence.plcControlSource == "unknown" {
            return label("等待 PLC 确认控制来源", "Awaiting PLC control-source confirmation")
        }
        switch leaseEvidence.displayStatus(at: now) {
        case "active":
            let field: String
            if leaseEvidence.mode == "trial30s" {
                let seconds = String(format: "%.1f", leaseEvidence.remaining(at: now))
                field = label("试验准许剩余 " + seconds + " s", "Trial grant " + seconds + " s")
            } else {
                field = label("现场持续准许", "Continuous site grant")
            }
            if leaseEvidence.waitingForLockReply { return field + label(" · 等待头显锁回执", " · awaiting lock confirmation") }
            if leaseEvidence.locallyLocked && !leaseEvidence.headsetLocked {
                return field + label(" · 请先重试红色锁定键", " · retry the red lock button")
            }
            return field + (leaseEvidence.locallyLocked ? label(" · 本头显已锁定", " · headset locked") : label(" · 本头显已解锁", " · headset unlocked"))
        case "revoked":
            if let reason = leaseEvidence.revokeReason {
                if reason.contains("遥控") {
                    return label("遥控器接管后需 Mac 重新准许", "Handheld takeover · new Mac grant required")
                }
                if reason.hasPrefix("Mac ") {
                    return label("Mac 已锁定 · 需 Mac 重新准许", "Mac locked · new Mac grant required")
                }
            }
            return label("现场已收回 · 需 Mac 重新准许", "Site grant revoked · new Mac grant required")
        case "expired":
            return label("试验租约到期 · 需 Mac 重新准许", "Trial expired · new Mac grant required")
        case "heartbeat_timeout":
            return label("心跳超时 · 需 Mac 重新准许", "Heartbeat timeout · new Mac grant required")
        default:
            return label("等待 Mac 现场准许", "Awaiting on-site Mac grant")
        }
    }

    var shouldShowUnlockPrompt = false
    var pendingUnlockActionTitle: String?
    
    // 管片拼装机状态 (Phase 1)
    var assemblerRunning: Bool = false
    var vacuumBoxReady: Bool = false
    var vacuumFault: Bool = false
    var pumpFault: Bool = false
    var heartbeatPLC: Int = 0
    var travelDirectionAN1: Int = 0
    var rotationDirectionAN2: Int = 0
    
    // 管片拼装机控制 (Phase 2)
    var travelEnable: Bool = false
    var cylinderEnable: Bool = false

    var lastServerMessage = "等待连接"
    var latestCommandID: String?
    var latestCommandActionText = "无"
    var latestCommandPhaseText = "等待命令"
    var latestCommandDetail = "尚未发送"
    var latestCommandRoundTripMs = 0
    var isUIFixed = false
    var sources: [ContentSourceItem] = []
    private(set) var savedSources: [ContentSourceItem] = []
    private var onlineSources: [ContentSourceItem] = []
    private let localMedia: LocalMediaLibrary
    var sourceDetails: [String: ContentSourceItem] = [:]
    var defaultSourceIDs: [String] = []
    var selectedSource: ContentSourceItem?
    var immersivePanoramaSourceID: String?
    var sourceWindowPrefs: [String: WindowPreference] = [:]
    var connectionMode: ConnectionMode = .automatic
    var manualGatewayHost = ""
    var useRelayServer = false {
        didSet { connectionPreferences.set(useRelayServer, forKey: "connection.useRelayServer") }
    }
    var relayServerURL = "" {
        didSet { connectionPreferences.set(relayServerURL, forKey: "connection.relayServerURL") }
    }
    var relayRoomID = "site-001" {
        didSet { connectionPreferences.set(relayRoomID, forKey: "connection.relayRoomID") }
    }
    var relayAccessToken = ""
    var manualVideoURLText = ""
    var manualControlURLText = ""
    var lastConnectionAttempt = ""
    var panoramaCacheStatusBySourceID: [String: String] = [:]
    var monitoringSessionID = ""
    var monitoringTrialID = ""
    var receivedFrameCount = 0
    var decodedFrameCount = 0
    var displayedFrameCount = 0
    var networkMissingFrameCount = 0
    var decodeDroppedFrameCount = 0
    var displayDroppedFrameCount = 0
    var latestNetworkLatencyMs = 0
    var latestDecodeLatencyMs = 0
    var latestDisplayLatencyMs = 0
    var latestEndToEndLatencyMs = 0

    enum PendingOpen {
        case web
        case video
        case immersivePanorama
    }

    struct WindowPreference: Codable, Hashable {
        var pinned: Bool
        var scale: Double
    }

    private struct PendingCommandMetric {
        var action: String
        var sendTime: TimeInterval
    }

    var pendingOpen: PendingOpen?

    private let connectionPreferences: UserDefaults
    private let relayCredentialAccount: String
    private let discoveryClient = DiscoveryClient()
    private let videoClient = VideoStreamClient()
    private let controlClient: ControlClient
    private let frameDecoder = FrameDecodeService()
    private struct Download {
        let token: UUID
        let source: ContentSourceItem
        let task: Task<URL?, Never>
    }
    @ObservationIgnored private var panoramaDownloadTasks: [String: Download] = [:]
    private var pendingCommandMetrics: [String: PendingCommandMetric] = [:]
    private var pendingVideoMetricsBySequence: [UInt64: VideoReceiverFrameMetric] = [:]
    private var queuedVideoMetrics: [VideoReceiverFrameMetric] = []
    private var lastReceivedFrameSequence: UInt64?
    private var videoMetricFlushTask: Task<Void, Never>?
    init(
        userDefaults: UserDefaults = .standard,
        credentialAccount: String = "vision-relay",
        controlClient injectedControlClient: ControlClient? = nil,
        mediaDirectory: URL? = nil
    ) {
        localMedia = LocalMediaLibrary(directory: mediaDirectory ?? LocalMediaLibrary.defaultDirectory)
        self.controlClient = injectedControlClient ?? ControlClient()
        connectionPreferences = userDefaults
        relayCredentialAccount = credentialAccount
        useRelayServer = userDefaults.bool(forKey: "connection.useRelayServer")
        relayServerURL = userDefaults.string(forKey: "connection.relayServerURL") ?? ""
        relayRoomID = userDefaults.string(forKey: "connection.relayRoomID") ?? "site-001"
        relayAccessToken = (try? RelayCredentialStore.load(account: credentialAccount)) ?? ""
        rebuildLibrary()
        let frameDecoder = frameDecoder
        discoveryClient.onGatewaysChanged = { [weak self] gateways in
            self?.discoveredGateways = gateways
            if self?.selectedGateway == nil {
                self?.selectedGateway = gateways.first
            }
        }
        videoClient.onSceneBlock = { [weak self] data in self?.siteReceiver.receive(data) }
        videoClient.onInspection = { [weak self] data in self?.arReview.receive(data) }
        videoClient.onStatus = { [weak self] status in
            self?.videoStatus = status
            self?.refreshConnectionStatus()
        }
        videoClient.onConnectionLost = { [weak self] in
            self?.videoConnectionDidDisconnect()
        }
        videoClient.onConfiguration = { [weak self] configuration in
            guard let self else { return }
            self.liveViewportHidden()
            self.videoStreamID = UUID()
            self.framesAwaitingGPU.removeAll()
            self.latestDecodedFrame = nil
            self.isPanoramaEligible = false
            self.videoConfiguration = configuration
            frameDecoder.update(configuration: configuration)
        }
        videoClient.onClockEstimate = { [weak self] estimate in
            self?.clockEstimate = estimate
        }
        videoClient.onFrame = { [weak self] frame in
            self?.recordReceivedFrame(frame)
            frameDecoder.enqueue(frame: frame)
        }
        controlClient.onHeartbeatPauseChange = { [weak self] deadline, status in
            self?.heartbeatTrialDeadline = deadline
            self?.heartbeatTrialStatus = status
        }
        controlClient.visualHardLostNow = { [weak self] in
            self?.visualEvidence(at: ProcessInfo.processInfo.systemUptime).hardLost ?? true
        }
        controlClient.authority = { [weak self] in self?.leaseEvidence ?? LeaseEvidence() }
        controlClient.onStatus = { [weak self] status in
            self?.controlStatus = status
            self?.refreshConnectionStatus()
        }
        controlClient.onConnectionLost = { [weak self] in
            self?.controlConnectionDidDisconnect()
        }
        controlClient.onServerMessage = { [weak self] message in
            self?.handle(serverMessage: message)
        }
        controlClient.onCommandSent = { [weak self] commandID, action in
            self?.recordCommandSent(commandID: commandID, action: action)
        }
        frameDecoder.onDecodedFrame = { [weak self] decoded in
            self?.receiveDecodedFrame(decoded)
        }
        frameDecoder.onPreviewFrame = { [weak self] frame, image in
            self?.latestFrameImage = image
            self?.latestPreviewFrame = frame
            self?.latestPreviewSequence = frame.sequence
        }
        frameDecoder.onKeyframeNeeded = { [weak self] in
            Task { @MainActor in self?.videoClient.requestKeyframe() }
        }
        frameDecoder.onFrameDropped = { [weak self] sequence in
            Task { @MainActor in
                guard let self else { return }
                self.decodeDroppedFrameCount += 1
                if let metric = self.pendingVideoMetricsBySequence.removeValue(forKey: sequence) {
                    self.queuedVideoMetrics.append(metric)
                    self.flushVideoMetricsIfNeeded()
                }
            }
        }
    }

    func receiveDecodedFrame(_ decoded: FrameDecodeService.DecodedFrame) {
        latestDecodedFrame = decoded
        latestFrameLabel = "帧 #\(decoded.sequence)  \(Int(decoded.size.width))x\(Int(decoded.size.height))"
        latestFrameLatencyMs = max(0, Int((Date().timeIntervalSince1970 - decoded.receiveTimestamp) * 1000))
        let ratio = decoded.size.height > 0 ? Double(decoded.size.width / decoded.size.height) : 0
        latestFrameAspectRatio = ratio
        if abs(ratio - 2.0) < 0.05 {
            latestFrameType = "2:1 全景候选"
            isPanoramaEligible = true
        } else if abs(ratio - (16.0 / 9.0)) < 0.05 {
            latestFrameType = "普通 16:9 / 非360"
            isPanoramaEligible = false
        } else {
            latestFrameType = "未识别输入"
            isPanoramaEligible = false
        }
        if !isPanoramaEligible { liveViewportHidden() }
        latestFrameSequence = decoded.sequence
        recordDecodedFrame(decoded)
    }

    func startDiscovery() {
        discoveryClient.start()
    }

    func stopDiscovery() {
        discoveryClient.stop()
    }

    func connectSelectedGateway() {
        guard let gateway = selectedGateway,
              let videoURL = gateway.videoURL,
              let controlURL = gateway.controlURL else {
            connectionStatus = "请选择可用网关"
            return
        }

        connect(videoURL: videoURL, controlURL: controlURL, description: "\(gateway.name) \(gateway.host)")
    }

    func connectManualGateway() {
        if useRelayServer {
            do {
                let configuration = RelayConnectionConfiguration(baseURL: relayServerURL, roomID: relayRoomID, token: relayAccessToken)
                let videoRequest = try configuration.request(channel: "video", role: "consumer")
                let controlRequest = try configuration.request(channel: "control", role: "consumer")
                try RelayCredentialStore.save(relayAccessToken, account: relayCredentialAccount)
                connect(videoRequest: videoRequest, controlRequest: controlRequest, description: "公网现场 \(relayRoomID)")
            } catch {
                connectionStatus = "公网连接配置无效: \(error.localizedDescription)"
            }
            return
        }
        guard let resolved = resolveManualConnection() else {
            connectionStatus = "请输入主机/IP，或完整的视频/控制 WebSocket 地址"
            return
        }

        connect(
            videoURL: resolved.videoURL,
            controlURL: resolved.controlURL,
            description: resolved.description
        )
    }

    private func connect(videoURL: URL, controlURL: URL, description: String) {
        connect(videoRequest: URLRequest(url: videoURL), controlRequest: URLRequest(url: controlURL), description: description)
    }

    private func connect(videoRequest: URLRequest, controlRequest: URLRequest, description: String) {
        disconnect()
        latestFrameImage = nil
        latestFrameSequence = 0
        latestFrameLabel = "正在等待视频画面"
        latestFrameLatencyMs = 0
        latestFrameAspectRatio = 0
        latestFrameType = "未知"
        isPanoramaEligible = false
        videoClient.connect(request: videoRequest)
        controlClient.connect(request: controlRequest)
        lastConnectionAttempt = description
        connectionStatus = "正在连接 \(description)"
    }

    func disconnect() {
        videoClient.disconnect()
        controlClient.disconnect()
        latestSnapshot = nil
        goOffline()
        lastConnectionAttempt = ""
        latestCommandID = nil
        latestCommandActionText = "无"
        latestCommandPhaseText = "等待命令"
        latestCommandDetail = "尚未发送"
        latestCommandRoundTripMs = 0
        pendingCommandMetrics = [:]
        pendingVideoMetricsBySequence = [:]
        queuedVideoMetrics = []
        lastReceivedFrameSequence = nil
        receivedFrameCount = 0
        decodedFrameCount = 0
        displayedFrameCount = 0
        networkMissingFrameCount = 0
        decodeDroppedFrameCount = 0
        displayDroppedFrameCount = 0
        latestNetworkLatencyMs = 0
        latestDecodeLatencyMs = 0
        latestDisplayLatencyMs = 0
        latestEndToEndLatencyMs = 0
        monitoringSessionID = ""
        monitoringTrialID = ""
        videoMetricFlushTask?.cancel()
        videoMetricFlushTask = nil
        refreshConnectionStatus()
    }

    func reportVisualTransition() {
        controlClient.updateVisualHardLost(visualEvidence(at: ProcessInfo.processInfo.systemUptime).hardLost)
    }

    func controlConnectionDidDisconnect() {
        goOffline()
        hasControlSession = false
        leaseEvidence = LeaseEvidence()
        plcStatusShadow = PLCStatusShadow()
        gatewayWriteShadow = GatewayWriteShadow()
        travelEnable = false
        cylinderEnable = false
        latestSnapshot = nil
        pendingUnlockActionTitle = nil
        shouldShowUnlockPrompt = false
        pendingCommandMetrics.removeAll()
        latestCommandID = nil
        latestCommandRoundTripMs = 0
        latestCommandPhaseText = "控制连接已断开"
        latestCommandDetail = "连接恢复后，请由 Mac 现场签发新租约"
    }

    private func videoConnectionDidDisconnect() {
        siteReceiver.reset()
        arReview.reset()
        flushVideoMetrics()
        liveViewportHidden()
        clockEstimate = nil
        frameDecoder.reset()
        videoStreamID = UUID()
        framesAwaitingGPU.removeAll()
        latestDecodedFrame = nil
        latestPreviewFrame = nil
        latestPreviewSequence = 0
        videoConfiguration = nil
        latestFrameImage = nil
        latestFrameSequence = 0
        latestFrameLabel = "等待重新连接并接收关键帧"
        latestFrameLatencyMs = 0
        latestFrameAspectRatio = 0
        latestFrameType = "未知"
        isPanoramaEligible = false
        pendingVideoMetricsBySequence.removeAll()
        queuedVideoMetrics.removeAll()
        lastReceivedFrameSequence = nil
        videoMetricFlushTask?.cancel()
        videoMetricFlushTask = nil
    }

    func armControl() {
        if hasControlSession {
            controlClient.arm()
            return
        }
        if controlClient.hasConnectionRequest {
            // Retry the configured control endpoint without interrupting its paired video feed.
            controlClient.retryControlConnection()
            latestCommandDetail = controlStatus
        } else {
            if connectionMode == .automatic { connectSelectedGateway() }
            else { connectManualGateway() }
            latestCommandDetail = connectionStatus
        }
    }

    func pauseControlHeartbeatForTrial() {
        guard leaseEvidence.remaining(at: ProcessInfo.processInfo.systemUptime) > 8 else { return }
        controlClient.pausePeriodicHeartbeatsForTrial()
    }

    func submitHeartbeatTrialStop() {
        controlClient.sendHeartbeatTrialStop()
    }

    func setHeadsetLocked(_ locked: Bool) {
        let id = UUID().uuidString
        guard leaseEvidence.beginHeadsetChange(locked: locked, commandID: id, now: ProcessInfo.processInfo.systemUptime),
              let token = leaseEvidence.token else { return }
        pendingUnlockActionTitle = nil
        shouldShowUnlockPrompt = false
        latestCommandPhaseText = locked ? "本头显已禁止操作" : "等待头显解锁确认"
        latestCommandDetail = locked ? "等待 Mac 确认头显锁定及运动指令归零" : "确认后可重新操作"
        controlClient.setHeadsetLocked(locked, commandID: id, token: token)
    }

    func startPump() {
        requestControlAction(.startPump)
    }

    func stopPump() {
        requestControlAction(.stopPump)
    }

    func moveForward() {
        requestControlAction(.moveForward)
    }

    func moveBackward() {
        requestControlAction(.moveBackward)
    }

    func stopTravel() {
        requestControlAction(.stopTravel)
    }

    func rotateClockwise() {
        requestControlAction(.rotateClockwise)
    }

    func rotateCounterclockwise() {
        requestControlAction(.rotateCounterclockwise)
    }

    func stopRotation() {
        requestControlAction(.stopRotation)
    }

    func setTravelEnable(_ enable: Bool) {
        requestControlAction(.setTravelEnable(enable))
    }

    func setCylinderEnable(_ enable: Bool) {
        requestControlAction(.setCylinderEnable(enable))
    }

    func connectToGateway(url: String) {
        controlClient.connect(to: url)
    }

    func requestControlAction(_ action: ControlAction) {
        guard isSessionArmed else {
            pendingUnlockActionTitle = action.title
            shouldShowUnlockPrompt = true
            return
        }
        performControlAction(action)
    }

    func confirmUnlockPrompt() {
        shouldShowUnlockPrompt = false
        pendingUnlockActionTitle = nil
        latestCommandPhaseText = "等待重新解锁"
        latestCommandDetail = hasSiteGrant ? "请在安全控制页解锁本头显" : "已查询授权状态，请由 Mac 现场签发租约"
        armControl()
    }

    func cancelUnlockPrompt() {
        shouldShowUnlockPrompt = false
        pendingUnlockActionTitle = nil
    }

    func travelDirectionText(value: Int) -> String {
        switch value {
        case 1: return "前进"
        case 2: return "后退"
        default: return "停止"
        }
    }

    func rotationDirectionText(value: Int) -> String {
        switch value {
        case 1: return "顺时针"
        case 2: return "逆时针"
        default: return "停止"
        }
    }

    func recordCommandSentForTesting(commandID: String, action: String) {
        recordCommandSent(commandID: commandID, action: action)
    }

    func applyServerMessageForTesting(_ message: ControlServerMessage) {
        handle(serverMessage: message)
    }

    func openSource(id: String, preferLocal: Bool = false) {
        let catalog = preferLocal ? savedSources : sources
        guard let source = catalog.first(where: { $0.id == id }) else { return }
        sourceDetails[id] = source
        selectedSource = source
        if source.type.isPanoramaScene {
            immersivePanoramaSourceID = source.id
            pendingOpen = .immersivePanorama
        } else {
            pendingOpen = source.type == .url ? .web : .video
        }
    }

    func useLivePanoramaFeed() {
        immersivePanoramaSourceID = nil
        pendingOpen = nil
    }

    func sourceURLWithAuth(_ source: ContentSourceItem) -> URL? {
        if source.type == .url, let raw = source.url, var components = URLComponents(string: raw) {
            if source.requiresAuth == true, let user = source.username, !user.isEmpty {
                components.user = user
                if let password = source.password, !password.isEmpty {
                    components.password = password
                }
            }
            return components.url
        }
        if source.type == .video, let file = localMedia.url(for: source) { return file }
        if source.type == .video || source.type.isPanoramaScene, let raw = source.streamUrl {
            return URL(string: raw)
        }
        return nil
    }

    private func rebuildLibrary() {
        savedSources = localMedia.items
        let onlineIDs = Set(onlineSources.map(\.id))
        sources = onlineSources + savedSources.filter { !onlineIDs.contains($0.id) }
        sourceDetails = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for item in sources where localMedia.url(for: item) != nil {
            panoramaCacheStatusBySourceID[item.id] = "已存本机"
        }
        if let id = immersivePanoramaSourceID, sourceDetails[id]?.type.isPanoramaScene != true {
            immersivePanoramaSourceID = nil
        }
        if let selectedSource {
            self.selectedSource = sourceDetails[selectedSource.id]
            if self.selectedSource == nil { pendingOpen = nil }
        }
    }

    private func goOffline() {
        for download in panoramaDownloadTasks.values { download.task.cancel() }
        panoramaDownloadTasks.removeAll()
        onlineSources = []
        defaultSourceIDs = []
        panoramaCacheStatusBySourceID = [:]
        rebuildLibrary()
    }

    func updateSharedLibrary(_ incoming: [ContentSourceItem]) {
        var ids = Set<String>()
        let visible = incoming.filter { $0.enabled && $0.showOnVisionPro && ids.insert($0.id).inserted }
            .sorted { $0.sortOrder < $1.sortOrder }
        // Status snapshots repeat at control frequency. Only resync on catalog changes.
        guard visible != onlineSources else { return }
        for (id, download) in panoramaDownloadTasks where !visible.contains(download.source) {
            download.task.cancel()
            panoramaDownloadTasks[id] = nil
        }
        onlineSources = visible
        panoramaCacheStatusBySourceID = [:]
        localMedia.refreshLabels(from: visible)
        rebuildLibrary()
        prefetchPanoramaSourcesIfNeeded()
    }

    func localPlaybackURL(for source: ContentSourceItem) async -> URL? {
        if let saved = localMedia.url(for: source) { return saved }
        guard LocalMediaLibrary.downloadExtension(source) != nil,
              let remote = sourceURLWithAuth(source), onlineSources.contains(source)
        else { return source.type.isPanoramaScene ? nil : sourceURLWithAuth(source) }
        if let download = panoramaDownloadTasks[source.id], download.source == source {
            return await download.task.value
        }
        let token = UUID()
        panoramaCacheStatusBySourceID[source.id] = "保存中"
        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            defer {
                if panoramaDownloadTasks[source.id]?.token == token { panoramaDownloadTasks[source.id] = nil }
            }
            do {
                try Task.checkCancellation()
                let (temp, response) = try await URLSession.shared.download(from: remote)
                defer { try? FileManager.default.removeItem(at: temp) }
                try Task.checkCancellation()
                let file = try await localMedia.save(temp, response: response, source: source)
                if panoramaDownloadTasks[source.id]?.token == token { rebuildLibrary() }
                return file
            } catch {
                guard !Task.isCancelled, panoramaDownloadTasks[source.id]?.token == token else { return nil }
                panoramaCacheStatusBySourceID[source.id] = "保存失败，可重试"
                if let old = savedSources.first(where: { $0.id == source.id && $0.type == source.type }),
                   let file = localMedia.url(for: old) {
                    panoramaCacheStatusBySourceID[source.id] = "更新失败，保留本机版本"
                    return file
                }
                return nil
            }
        }
        panoramaDownloadTasks[source.id] = Download(token: token, source: source, task: task)
        return await task.value
    }

    var canSaveMedia: Bool {
        onlineSources.contains { source in
            LocalMediaLibrary.downloadExtension(source) != nil &&
            panoramaCacheStatusBySourceID[source.id] != "已存本机" &&
            panoramaCacheStatusBySourceID[source.id] != "保存中"
        }
    }

    func prefetchPanoramaSourcesIfNeeded(includeFiles: Bool = false) {
        for source in onlineSources where source.type.isPanoramaScene || includeFiles {
            guard LocalMediaLibrary.downloadExtension(source) != nil,
                  localMedia.url(for: source) == nil else { continue }
            panoramaCacheStatusBySourceID[source.id] = "保存中"
            Task { _ = await localPlaybackURL(for: source) }
        }
    }

    func cacheStatusText(for sourceID: String) -> String? {
        panoramaCacheStatusBySourceID[sourceID]
    }

    var immersivePanoramaSource: ContentSourceItem? {
        guard let immersivePanoramaSourceID else { return nil }
        return sourceDetails[immersivePanoramaSourceID] ?? sources.first(where: { $0.id == immersivePanoramaSourceID })
    }

    func setWindowPreference(sourceID: String, pinned: Bool, scale: Double) {
        sourceWindowPrefs[sourceID] = WindowPreference(pinned: pinned, scale: scale)
    }

    func windowPreference(sourceID: String) -> WindowPreference {
        sourceWindowPrefs[sourceID] ?? WindowPreference(pinned: false, scale: 1.0)
    }

    private func handle(serverMessage: ControlServerMessage) {
        if serverMessage.type == "helloAck", serverMessage.accepted, let id = serverMessage.sessionID, !id.isEmpty {
            hasControlSession = true
        }
        lastServerMessage = serverMessage.message
        updateCommandReceipt(using: serverMessage)
        gatewayWriteShadow.receive(serverMessage)
        if let snapshot = serverMessage.snapshot {
            let now = ProcessInfo.processInfo.systemUptime
            let matchesLockRequest = serverMessage.commandID != nil && serverMessage.commandID == leaseEvidence.pendingCommandID
            let current = leaseEvidence.receive(serverMessage, now: now)
            if current && serverMessage.type == "headsetLockResult" && matchesLockRequest {
                latestCommandPhaseText = serverMessage.accepted ? "已收到头显锁定状态" : "头显锁定请求被拒"
                latestCommandDetail = serverMessage.message
            }
            if current && leaseEvidence.needsRelock { setHeadsetLocked(true) }
            plcStatusShadow.receive(snapshot, now: now)
            guard current || leaseEvidence.revision == nil else { return }
            latestSnapshot = snapshot
            updateSharedLibrary(snapshot.contentSources)
            defaultSourceIDs = snapshot.defaultSourceIDs
            if let monitoring = snapshot.monitoring {
                monitoringSessionID = monitoring.sessionID
                monitoringTrialID = monitoring.trialID
            }
            if let assembler = snapshot.devices.first(where: { $0.id == "assembler" }),
               let props = assembler.properties {
                heartbeatPLC = Int(props["heartbeatPLC"] ?? 0)
                assemblerRunning = props["assemblerRunning"] == 1.0
                vacuumBoxReady = props["vacuumBoxReady"] == 1.0
                vacuumFault = props["vacuumFault"] == 1.0
                pumpFault = props["pumpFault"] == 1.0
                travelEnable = props["travelEnable"] == 1.0
                cylinderEnable = props["cylinderEnable"] == 1.0
                travelDirectionAN1 = Int(props["travelDirectionAN1"] ?? 0)
                rotationDirectionAN2 = Int(props["rotationDirectionAN2"] ?? 0)
            }
        }
        refreshConnectionStatus()
    }

    private func performControlAction(_ action: ControlAction) {
        switch action {
        case .startPump:
            controlClient.startPump()
        case .stopPump:
            controlClient.stopPump()
        case .moveForward:
            controlClient.moveForward()
        case .moveBackward:
            controlClient.moveBackward()
        case .stopTravel:
            controlClient.stopTravel()
        case .rotateClockwise:
            controlClient.rotateClockwise()
        case .rotateCounterclockwise:
            controlClient.rotateCounterclockwise()
        case .stopRotation:
            controlClient.stopRotation()
        case .setTravelEnable(let enable):
            controlClient.setTravelEnable(enable)
        case .setCylinderEnable(let enable):
            controlClient.setCylinderEnable(enable)
        }
    }

    private func recordCommandSent(commandID: String, action: String) {
        let now = ProcessInfo.processInfo.systemUptime
        pendingCommandMetrics = pendingCommandMetrics.filter { now - $0.value.sendTime < 30 }
        pendingCommandMetrics[commandID] = PendingCommandMetric(
            action: action,
            sendTime: ProcessInfo.processInfo.systemUptime
        )
        latestCommandID = commandID
        latestCommandActionText = commandDisplayName(for: action)
        latestCommandPhaseText = "命令已发送"
        latestCommandDetail = "等待 Mac 回执"
    }

    private func updateCommandReceipt(using serverMessage: ControlServerMessage) {
        guard let commandID = serverMessage.commandID else { return }
        if serverMessage.type == "commandResult" {
            // Report every matching acknowledgement, including older commands whose
            // replies arrive after a newer command. UI selection cannot discard data.
            let metric = pendingCommandMetrics.removeValue(forKey: commandID)
            let roundTripMs = metric.map {
                max(0, Int((ProcessInfo.processInfo.systemUptime - $0.sendTime) * 1000))
            }
            controlClient.sendFeedbackRendered(for: commandID, roundTripMs: roundTripMs)
            guard commandID == latestCommandID else { return }
            latestCommandPhaseText = serverMessage.accepted ? "Mac 已回执" : "请求被拒"
            if let roundTripMs {
                latestCommandRoundTripMs = roundTripMs
                latestCommandDetail = "\(serverMessage.message) | 往返 \(roundTripMs) ms"
            } else {
                latestCommandDetail = serverMessage.message
            }
            return
        }

        guard commandID == latestCommandID else { return }
        if serverMessage.type == "alarm" {
            latestCommandPhaseText = "已收到网关锁定事件"
            latestCommandDetail = serverMessage.message
        } else if serverMessage.type == "error" {
            latestCommandPhaseText = "执行失败"
            latestCommandDetail = serverMessage.message
        }
    }

    private func recordReceivedFrame(_ frame: FrameSnapshot) {
        if let lastReceivedFrameSequence, frame.sequence > lastReceivedFrameSequence + 1 {
            networkMissingFrameCount += Int(frame.sequence - lastReceivedFrameSequence - 1)
        }
        self.lastReceivedFrameSequence = frame.sequence
        receivedFrameCount += 1
        pendingVideoMetricsBySequence[frame.sequence] = VideoReceiverFrameMetric(
            sequence: frame.sequence,
            captureTimestamp: frame.timestamp,
            receiveTimestamp: frame.receiveTimestamp,
            decodeFinishTimestamp: nil,
            displayTimestamp: nil
        )

    }

    private func recordDecodedFrame(_ decoded: FrameDecodeService.DecodedFrame) {
        decodedFrameCount += 1

        latestDecodeLatencyMs = max(0, Int((decoded.decodeFinishTimestamp - decoded.receiveTimestamp) * 1000))
        var metric = pendingVideoMetricsBySequence[decoded.sequence] ?? VideoReceiverFrameMetric(
            sequence: decoded.sequence, captureTimestamp: decoded.frameTimestamp, receiveTimestamp: decoded.receiveTimestamp,
            decodeFinishTimestamp: nil, displayTimestamp: nil
        )
        metric.decodeFinishTimestamp = decoded.decodeFinishTimestamp
        pendingVideoMetricsBySequence[decoded.sequence] = metric
        // Keep a small window for GPU completions; retire frames never submitted to a surface.
        for sequence in pendingVideoMetricsBySequence.keys.filter({ $0 < decoded.sequence && decoded.sequence - $0 > 8 && !framesAwaitingGPU.contains($0) }) {
            if let retired = pendingVideoMetricsBySequence.removeValue(forKey: sequence) {
                if retired.decodeFinishTimestamp != nil { displayDroppedFrameCount += 1 }
                queuedVideoMetrics.append(retired)
            }
        }
        flushVideoMetricsIfNeeded()
    }

    func recordPreviewFrameSubmitted() {
        guard immersiveSpaceState != .open || immersivePanoramaSource != nil,
              let frame = latestPreviewFrame else { return }
        recordVideoFrameSubmitted(frame, immersive: false)
    }

    func markVideoFramePending(_ sequence: UInt64) { framesAwaitingGPU.insert(sequence) }

    func cancelVideoFramePending(_ sequence: UInt64) { framesAwaitingGPU.remove(sequence) }

    /// GPU completion is a submission milestone, not a measurement of panel scan-out.
    @discardableResult
    func recordVideoFrameSubmitted(_ decoded: FrameDecodeService.DecodedFrame, immersive: Bool = true) -> Bool {
        framesAwaitingGPU.remove(decoded.sequence)
        // Uploads behind the scan/reveal mask do not establish a usable live viewport.
        guard !immersive || !isPanoramaTransitionActive else { return false }
        guard var metric = pendingVideoMetricsBySequence.removeValue(forKey: decoded.sequence),
              metric.decodeFinishTimestamp != nil else { return false }
        let displayTime = Date().timeIntervalSince1970
        displayedFrameCount += 1
        latestDisplayLatencyMs = max(0, Int((displayTime - decoded.decodeFinishTimestamp) * 1000))
        if immersive {
            let now = ProcessInfo.processInfo.systemUptime
            metric.frameAoI = syncedSample(for: decoded, displayUptimeMs: now * 1000)
            metric.endToEndLatencyMs = metric.frameAoI?.latencyMs.map { Int($0.rounded()) }
            liveSubmitLatencyMs = metric.endToEndLatencyMs
            if let latency = liveSubmitLatencyMs { latestEndToEndLatencyMs = latency }
            liveCaptureMs = decoded.captureUptimeMs
            liveDisplayUptime = now
            if reportedSightLost {
                reportedSightLost = false
                reportVisualTransition()
            }
            startVisionWatchdog()
        }
        metric.displayTimestamp = displayTime
        queuedVideoMetrics.append(metric)
        flushVideoMetricsIfNeeded()
        return true
    }

    // The software observation ends when the live sphere material has accepted the
    // completed GPU texture. Preview windows and prerecorded panoramas have no C1 evidence.
    func visualEvidence(at uptime: TimeInterval) -> VisualFrameEvidence {
        guard !isPanoramaTransitionActive, let deadline = liveSightDeadline, uptime < deadline,
              isPanoramaEligible, immersivePanoramaSourceID == nil else {
            return VisualFrameEvidence(hardLost: true, frameAgeMs: nil)
        }
        let age = clockEstimate.flatMap { clock -> Double? in
            guard clock.isFresh(at: uptime * 1000), let capture = liveCaptureMs else { return nil }
            let value = uptime * 1000 + clock.offsetMs - capture
            return value >= 0 ? value : nil
        }
        return VisualFrameEvidence(hardLost: false, frameAgeMs: age)
    }

    private var liveSightDeadline: TimeInterval? {
        guard let shown = liveDisplayUptime, let decoded = latestDecodedFrame else { return nil }
        return min(shown, decoded.decodeUptimeMs / 1000) + 1
    }

    private func startVisionWatchdog() {
        guard visionWatchdog == nil else { return }
        visionWatchdog = Task { [weak self] in
            while let deadline = self?.liveSightDeadline {
                let wait = max(0, deadline - ProcessInfo.processInfo.systemUptime)
                if wait == 0 {
                    self?.liveViewportHidden()
                    return
                }
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
        }
    }

    func liveViewportHidden() {
        visionWatchdog?.cancel()
        visionWatchdog = nil
        liveDisplayUptime = nil
        liveCaptureMs = nil
        liveSubmitLatencyMs = nil
        if !reportedSightLost {
            reportedSightLost = true
            reportVisualTransition()
        }
    }

    func setPanoramaTransitionActive(_ active: Bool) {
        isPanoramaTransitionActive = active
        if active { liveViewportHidden() }
    }

    private func syncedSample(for frame: FrameDecodeService.DecodedFrame,
                              displayUptimeMs: Double?) -> SyncedFrameAoISample? {
        let uptimeMs = displayUptimeMs ?? ProcessInfo.processInfo.systemUptime * 1000
        guard let clock = clockEstimate, clock.isFresh(at: uptimeMs),
              let capture = frame.captureUptimeMs, (0...1.0e13).contains(capture) else { return nil }
        let display = displayUptimeMs.map { $0 + clock.offsetMs }
        let latency = display.map { $0 - capture }
        // A negative estimate within the clock bound is unresolved. Keep the raw
        // timing evidence but leave the latency and UI value unknown.
        let previousPeak = display.flatMap { current in
            liveCaptureMs.flatMap { previous in current >= previous ? current - previous : nil }
        }
        return SyncedFrameAoISample(frameID: frame.sequence, captureMs: capture,
            decodeDoneMs: frame.decodeUptimeMs + clock.offsetMs, displayMs: display,
            throttleDropped: display == nil, latencyMs: latency.flatMap { $0 >= 0 ? $0 : nil },
            previousPeakMs: previousPeak, clockOffsetMs: clock.offsetMs, clockBoundMs: clock.boundMs)
    }

    func recordThrottleDrop(_ decoded: FrameDecodeService.DecodedFrame) {
        guard var metric = pendingVideoMetricsBySequence.removeValue(forKey: decoded.sequence) else { return }
        displayDroppedFrameCount += 1
        metric.frameAoI = syncedSample(for: decoded, displayUptimeMs: nil)
        queuedVideoMetrics.append(metric)
        flushVideoMetricsIfNeeded()
    }

    private func flushVideoMetricsIfNeeded() {
        if queuedVideoMetrics.count >= 8 {
            flushVideoMetrics()
            return
        }
        guard videoMetricFlushTask == nil else { return }
        videoMetricFlushTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            await MainActor.run {
                self?.flushVideoMetrics()
            }
        }
    }

    private func flushVideoMetrics() {
        videoMetricFlushTask?.cancel()
        videoMetricFlushTask = nil
        guard !queuedVideoMetrics.isEmpty else { return }
        let sessionID = monitoringSessionID.isEmpty ? "vision-session-\(UUID().uuidString.prefix(8))" : monitoringSessionID
        let estimate = clockEstimate.flatMap { $0.isFresh(at: ProcessInfo.processInfo.systemUptime * 1000) ? $0 : nil }
        let batch = VideoMetricBatchPayload(
            sessionID: sessionID,
            frames: queuedVideoMetrics,
            receivedFrameCount: receivedFrameCount,
            decodedFrameCount: decodedFrameCount,
            displayedFrameCount: displayedFrameCount,
            networkMissingFrameCount: networkMissingFrameCount,
            decodeDroppedFrameCount: decodeDroppedFrameCount,
            displayDroppedFrameCount: displayDroppedFrameCount,
            latestEndToEndLatencyMs: latestEndToEndLatencyMs,
            clockOffsetMs: estimate.map { Int($0.offsetMs.rounded()) },
            clockRoundTripMs: estimate.map { Int(($0.boundMs * 2).rounded()) },
            clockSyncValid: estimate != nil && liveSubmitLatencyMs != nil
        )
        controlClient.sendVideoMetricBatch(batch)
        queuedVideoMetrics.removeAll(keepingCapacity: true)
    }

    private func commandDisplayName(for action: String) -> String {
        switch action {
        case "emergencyStop": return "请求运动归零并锁定"
        case "startPump": return "启动拼装机泵"
        case "stopPump": return "停止拼装机泵"
        case "moveForward": return "前进"
        case "moveBackward": return "后退"
        case "stopTravel": return "停止行走"
        case "rotateClockwise": return "顺时针旋转"
        case "rotateCounterclockwise": return "逆时针旋转"
        case "stopRotation": return "停止旋转"
        case "setParameter": return "参数下发"
        default: return action
        }
    }

    private func refreshConnectionStatus() {
        if controlStatus.contains("断开") || controlStatus.contains("失败")
            || videoStatus.contains("断开") || videoStatus.contains("失败") {
            if lastConnectionAttempt.isEmpty {
                connectionStatus = "连接失败 | 视频: \(videoStatus) | 控制: \(controlStatus)"
            } else {
                connectionStatus = "连接失败 | \(lastConnectionAttempt)"
            }
        } else if controlStatus.contains("连接中") || videoStatus.contains("连接中") {
            if lastConnectionAttempt.isEmpty {
                connectionStatus = "连接中 | 视频: \(videoStatus) | 控制: \(controlStatus)"
            } else {
                connectionStatus = "连接中 | \(lastConnectionAttempt)"
            }
        } else if controlStatus.contains("已连接") || videoStatus.contains("已连接") {
            connectionStatus = "视频: \(videoStatus) | 控制: \(controlStatus)"
        } else {
            connectionStatus = "未连接"
        }
    }

    var manualConnectionPreviewText: String {
        if useRelayServer {
            let configuration = RelayConnectionConfiguration(baseURL: relayServerURL, roomID: relayRoomID, token: relayAccessToken)
            guard let videoURL = try? configuration.endpoint(channel: "video", role: "consumer"),
                  let controlURL = try? configuration.endpoint(channel: "control", role: "consumer") else {
                return "请输入 WSS 中继地址与现场编号"
            }
            return "视频: \(videoURL.absoluteString)\n控制: \(controlURL.absoluteString)"
        }
        guard let resolved = resolveManualConnection() else {
            return "待生成 WebSocket 地址"
        }
        return "视频: \(resolved.videoURL.absoluteString)\n控制: \(resolved.controlURL.absoluteString)"
    }

    private func resolveManualConnection() -> (videoURL: URL, controlURL: URL, description: String)? {
        let host = manualGatewayHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let videoText = manualVideoURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        let controlText = manualControlURLText.trimmingCharacters(in: .whitespacesAndNewlines)

        let videoURL = !videoText.isEmpty
            ? normalizeSocketURL(videoText, defaultPort: TSJYNetwork.videoPort)
            : (!host.isEmpty ? makeSocketURL(host: host, port: TSJYNetwork.videoPort) : nil)
        let controlURL = !controlText.isEmpty
            ? normalizeSocketURL(controlText, defaultPort: TSJYNetwork.controlPort)
            : (!host.isEmpty ? makeSocketURL(host: host, port: TSJYNetwork.controlPort) : nil)

        guard let videoURL, let controlURL else { return nil }
        let description = host.isEmpty ? (videoURL.host ?? videoURL.absoluteString) : host
        return (videoURL, controlURL, description)
    }

    private func normalizeSocketURL(_ text: String, defaultPort: Int) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") {
            let normalizedText = normalizedSocketURLString(trimmed)
            guard var components = URLComponents(string: normalizedText) else { return nil }
            if components.scheme == nil {
                components.scheme = "ws"
            }
            if components.port == nil {
                components.port = defaultPort
            }
            return components.url
        }
        return makeSocketURL(host: trimmed, port: defaultPort)
    }

    private func makeSocketURL(host: String, port: Int) -> URL? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let hostOnly = normalizedURLHost(trimmed)
        if let components = URLComponents(string: trimmed), components.host != nil {
            var normalized = components
            normalized.scheme = normalized.scheme ?? "ws"
            normalized.port = normalized.port ?? port
            return normalized.url
        }

        var components = URLComponents()
        components.scheme = "ws"
        applyNormalizedHost(hostOnly, to: &components)
        components.port = port
        return components.url
    }

    private func normalizedURLHost(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private func applyNormalizedHost(_ host: String, to components: inout URLComponents) {
        if looksLikeIPv6Literal(host) {
            components.percentEncodedHost = "[\(host)]"
        } else {
            components.host = host
        }
    }

    private func looksLikeIPv6Literal(_ host: String) -> Bool {
        host.filter { $0 == ":" }.count >= 2
    }

    private func normalizedSocketURLString(_ value: String) -> String {
        guard let schemeRange = value.range(of: "://") else {
            return value
        }
        let prefix = value[..<schemeRange.upperBound]
        let suffix = value[schemeRange.upperBound...]
        guard !suffix.hasPrefix("["),
              let slashIndex = suffix.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) else {
            let authority = String(suffix)
            if authority.filter({ $0 == ":" }).count >= 2 {
                return "\(prefix)[\(authority)]"
            }
            return value
        }

        let authority = String(suffix[..<slashIndex])
        let remainder = String(suffix[slashIndex...])
        if authority.filter({ $0 == ":" }).count >= 2 {
            return "\(prefix)[\(authority)]\(remainder)"
        }
        return value
    }
}
