import Foundation

@MainActor
final class ControlClient {
    var onStatus: ((String) -> Void)?
    var onServerMessage: ((ControlServerMessage) -> Void)?
    var onCommandSent: ((String, String) -> Void)?
    var onConnectionLost: (() -> Void)?
    private let feedbackReportObserver: ((ControlClientMessage) -> Void)?

    private let session = makeDirectWebSocketSession()
    private let publicSession = makeRelayWebSocketSession()
    private let clientID = UUID().uuidString
    private var task: URLSessionWebSocketTask?
    private var heartbeatTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private(set) var sessionID: String?
    var authority: (() -> LeaseEvidence)?
    private var trialToken: String?
    var onHeartbeatPauseChange: ((TimeInterval?, String) -> Void)?
    private var heartbeatPause = HeartbeatPauseTrial()
    private var visualHardLost = true
    var visualHardLostNow: (() -> Bool)?
    private var connectionRequest: URLRequest?
    private var generation = UUID()
    private var retryAttempt = 0
    private var lastMessageUptime: TimeInterval = 0
    private var pingPendingSince: TimeInterval?
    private var lastPingUptime: TimeInterval = 0

    init(feedbackReportObserver: ((ControlClientMessage) -> Void)? = nil) {
        self.feedbackReportObserver = feedbackReportObserver
    }

    func connect(url: URL) {
        connect(request: URLRequest(url: url))
    }

    func connect(request: URLRequest) {
        disconnect()
        connectionRequest = request
        openConnection()
    }

    func disconnect() {
        connectionRequest = nil
        retryTask?.cancel()
        retryTask = nil
        closeCurrentConnection()
        retryAttempt = 0
        onConnectionLost?()
        onStatus?("控制通道未连接")
    }

    private func closeCurrentConnection() {
        generation = UUID()
        heartbeatTask?.cancel()
        heartbeatTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        sessionID = nil
        trialToken = nil
        heartbeatPause.interrupt()
        onHeartbeatPauseChange?(nil, "")
        pingPendingSince = nil
    }

    private func openConnection() {
        guard let request = connectionRequest else { return }
        let task = (request.url?.scheme?.lowercased() == "wss" ? publicSession : session).webSocketTask(with: request)
        self.task = task
        let currentGeneration = generation
        lastMessageUptime = ProcessInfo.processInfo.systemUptime
        lastPingUptime = lastMessageUptime
        task.resume()
        onStatus?("控制通道连接中，等待 Mac 握手确认")
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self, self.generation == currentGeneration else { return }
                    switch message {
                    case .string(let text): self.handleText(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) { self.handleText(text) }
                    @unknown default: break
                    }
                } catch {
                    self?.connectionFailed(generation: currentGeneration, reason: error.localizedDescription)
                    return
                }
            }
        }
        send(ControlClientMessage(
            type: "hello", clientID: clientID, sessionID: nil, commandID: nil,
            deviceID: nil, action: nil, parameters: nil, reason: nil,
            clientSendTimestamp: Date().timeIntervalSince1970
        ), requiresSession: false)
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, self.generation == currentGeneration else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let hasSession = self.sessionID != nil
                if Self.gatewayResponseTimedOut(silence: now - self.lastMessageUptime, hasSession: hasSession,
                                                trialReplyExpected: self.heartbeatPause.awaitingTrialReply(at: now)) {
                    self.connectionFailed(generation: currentGeneration,
                                          reason: hasSession ? "未收到 Mac 控制回报" : "等待 Mac 控制握手超时")
                    return
                }
                guard hasSession else { continue }
                // A relay pong proves transport reachability. The Mac response above is checked independently.
                if let since = self.pingPendingSince, now - since >= 3 {
                    self.connectionFailed(generation: currentGeneration, reason: "控制通道 ping 超时")
                    return
                }
                if now - self.lastPingUptime >= 2, self.pingPendingSince == nil {
                    self.lastPingUptime = now
                    self.pingPendingSince = now
                    task.sendPing { [weak self] error in
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == currentGeneration else { return }
                            if error != nil { self.connectionFailed(generation: currentGeneration) }
                            else { self.pingPendingSince = nil }
                        }
                    }
                }
                let wasPaused = self.heartbeatPause.deadline != nil
                guard !self.heartbeatPause.suppressPeriodicBeat(at: now) else { continue }
                if wasPaused {
                    self.onHeartbeatPauseChange?(nil, "心跳已恢复。超时租约需由 Mac 现场重新签发。")
                }
                self.sendHeartbeat()
            }
        }
    }

    func pausePeriodicHeartbeatsForTrial() {
        guard sessionID != nil, let lease = authority?(), let token = lease.token, lease.mode == "trial30s",
              lease.canOperate(at: ProcessInfo.processInfo.systemUptime),
              heartbeatPause.start(at: ProcessInfo.processInfo.systemUptime) else { return }
        trialToken = token
        onHeartbeatPauseChange?(heartbeatPause.deadline, "")
    }

    func updateVisualHardLost(_ hardLost: Bool) {
        guard hardLost != visualHardLost else { return }
        visualHardLost = hardLost
        if heartbeatPause.deadline != nil {
            heartbeatPause.interrupt()
            onHeartbeatPauseChange?(nil, "视觉状态变化，已中止试验并立即上报。")
        }
        sendHeartbeat()
    }

    private func sendHeartbeat() {
        send(ControlClientMessage(
            type: "heartbeat", clientID: clientID, sessionID: sessionID,
            commandID: nil, deviceID: nil, action: nil, parameters: nil, reason: nil,
            clientSendTimestamp: Date().timeIntervalSince1970
        ))
    }

    static func gatewayResponseTimedOut(silence: TimeInterval, hasSession: Bool, trialReplyExpected: Bool) -> Bool {
        // DNS, connection setup and local-network permission precede the first Mac reply.
        if !hasSession { return silence >= 15 }
        return !trialReplyExpected && silence >= 3
    }

    static func retryDelay(attempt: Int) -> TimeInterval {
        min(8, 0.5 * pow(2, Double(min(max(0, attempt), 4))))
    }

    private func connectionFailed(generation failedGeneration: UUID, reason: String? = nil) {
        guard generation == failedGeneration, connectionRequest != nil else { return }
        let phase = sessionID == nil ? "控制握手未完成" : "控制会话断开"
        closeCurrentConnection()
        onConnectionLost?()
        let delay = Self.retryDelay(attempt: retryAttempt)
        retryAttempt += 1
        let retryGeneration = generation
        let detail = reason.map { "（" + $0 + "）" } ?? ""
        onStatus?("\(phase)\(detail)，\(String(format: "%.1f", delay)) 秒后重连")
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.generation == retryGeneration, self.connectionRequest != nil else { return }
            self.retryTask = nil
            self.openConnection()
        }
    }

    var hasConnectionRequest: Bool { connectionRequest != nil }

    func retryControlConnection() {
        guard connectionRequest != nil, task == nil else { return }
        retryTask?.cancel()
        retryTask = nil
        openConnection()
    }

    func arm() {
        send(ControlClientMessage(
            type: "arm", clientID: clientID, sessionID: sessionID,
            commandID: UUID().uuidString, deviceID: nil, action: nil,
            parameters: nil, reason: nil, clientSendTimestamp: Date().timeIntervalSince1970
        ))
    }

    func setHeadsetLocked(_ locked: Bool, commandID: String, token: String) {
        send(ControlClientMessage(
            type: locked ? "headsetLock" : "headsetUnlock", clientID: clientID, sessionID: sessionID,
            commandID: commandID, deviceID: nil, action: nil, parameters: nil, reason: nil,
            clientSendTimestamp: Date().timeIntervalSince1970, controlLeaseID: token
        ))
    }

    // Keep this single trial action bound to the original, expiring credential.
    // The ordinary stop buttons use the same two authorization levels as all writes.
    func sendHeartbeatTrialStop() {
        guard let deadline = heartbeatPause.deadline, let trialToken else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= deadline - 1, now < deadline else { return }
        send(ControlClientMessage(type: "command", clientID: clientID, sessionID: sessionID,
             commandID: UUID().uuidString, deviceID: "assembler", action: "stopTravel", parameters: nil,
             reason: nil, clientSendTimestamp: Date().timeIntervalSince1970, controlLeaseID: trialToken),
             commandAction: "stopTravel", trialProbe: true)
    }

    func startPump() {
        sendCommand(deviceID: "assembler", action: "startPump", parameters: nil)
    }

    func stopPump() {
        sendCommand(deviceID: "assembler", action: "stopPump", parameters: nil)
    }

    func moveForward() {
        sendCommand(deviceID: "assembler", action: "moveForward", parameters: nil)
    }

    func moveBackward() {
        sendCommand(deviceID: "assembler", action: "moveBackward", parameters: nil)
    }

    func stopTravel() {
        sendCommand(deviceID: "assembler", action: "stopTravel", parameters: nil)
    }

    func rotateClockwise() {
        sendCommand(deviceID: "assembler", action: "rotateClockwise", parameters: nil)
    }

    func rotateCounterclockwise() {
        sendCommand(deviceID: "assembler", action: "rotateCounterclockwise", parameters: nil)
    }

    func stopRotation() {
        sendCommand(deviceID: "assembler", action: "stopRotation", parameters: nil)
    }

    func setTravelEnable(_ enable: Bool) {
        sendCommand(deviceID: "assembler", action: "setParameter", parameters: ["travelEnable": enable ? 1.0 : 0.0])
    }

    func setCylinderEnable(_ enable: Bool) {
        sendCommand(deviceID: "assembler", action: "setParameter", parameters: ["cylinderEnable": enable ? 1.0 : 0.0])
    }

    func connect(to urlString: String) {
        guard let url = URL(string: urlString) else { return }
        connect(url: url)
    }

    func sendVideoMetricBatch(_ batch: VideoMetricBatchPayload) {
        send(
            ControlClientMessage(
                type: "videoMetricBatch",
                clientID: clientID,
                sessionID: sessionID,
                commandID: nil,
                deviceID: nil,
                action: nil,
                parameters: nil,
                reason: nil,
                clientSendTimestamp: Date().timeIntervalSince1970,
                videoMetricBatch: batch
            )
        )
    }

    func sendFeedbackRendered(for commandID: String, roundTripMs: Int? = nil) {
        let measuredRoundTrip = roundTripMs.flatMap { $0 >= 0 ? $0 : nil }
        let report = ControlClientMessage(
            type: "vpFeedbackRendered",
            clientID: clientID,
            sessionID: sessionID,
            commandID: commandID,
            deviceID: nil,
            action: nil,
            parameters: nil,
            reason: nil,
            clientSendTimestamp: Date().timeIntervalSince1970,
            clientMeasuredRoundTripMs: measuredRoundTrip,
            roundTripClock: measuredRoundTrip == nil ? nil : "vp_monotonic"
        )
        feedbackReportObserver?(report)
        send(report)
    }

    private func sendCommand(deviceID: String, action: String, parameters: [String: Double]?) {
        guard task != nil, sessionID != nil else {
            onConnectionLost?()
            onStatus?("控制会话未就绪，指令未发送")
            return
        }
        let commandID = UUID().uuidString
        send(ControlClientMessage(
            type: "command", clientID: clientID, sessionID: sessionID,
            commandID: commandID, deviceID: deviceID, action: action,
            parameters: parameters, reason: nil, clientSendTimestamp: Date().timeIntervalSince1970
        ), commandAction: action)
    }

    private func send(_ message: ControlClientMessage, requiresSession: Bool = true, commandAction: String? = nil, trialProbe: Bool = false) {
        guard let task, !requiresSession || sessionID != nil else { return }
        var message = message
        if message.controlLeaseID == nil { message.controlLeaseID = authority?().token }
        if message.type == "command" || message.type == "heartbeat" || message.type == "hello" {
            message.visualHardLost = visualHardLostNow?() ?? visualHardLost
        }
        guard let data = try? JSONEncoder.tsjy.encode(message) else { return }
        let currentGeneration = generation
        Task { [weak self] in
            guard let self, self.generation == currentGeneration else { return }
            if message.type == "command" {
                let now = ProcessInfo.processInfo.systemUptime
                guard let lease = self.authority?(), let token = message.controlLeaseID else { return }
                if trialProbe {
                    guard let deadline = self.heartbeatPause.deadline, now >= deadline - 1, now < deadline,
                          self.trialToken == token, (lease.canOperate(at: now) && lease.token == token) ||
                              lease.status == "heartbeat_timeout" else { return }
                } else {
                    let stoppingInTrial = self.heartbeatPause.awaitingTrialReply(at: now) &&
                        (message.action == "stopTravel" || message.action == "stopRotation")
                    guard now - self.lastMessageUptime < 3 || stoppingInTrial,
                          lease.token == token, lease.canOperate(at: now) else { return }
                }
            }
            if let commandID = message.commandID, let commandAction {
                self.onCommandSent?(commandID, commandAction)
            }
            do {
                try await task.send(.string(String(decoding: data, as: UTF8.self)))
            } catch {
                self.connectionFailed(generation: currentGeneration)
            }
        }
    }

    private func handleText(_ text: String) {
        guard let data = text.data(using: .utf8),
              let message = try? JSONDecoder.tsjy.decode(ControlServerMessage.self, from: data) else {
            return
        }
        if message.type == "error", message.sessionID == nil {
            connectionFailed(generation: generation, reason: message.message)
            return
        }
        if message.type == "helloAck" {
            guard sessionID == nil else { return }
            guard message.accepted, let newSessionID = message.sessionID, !newSessionID.isEmpty else {
                connectionFailed(generation: generation)
                return
            }
            // Only a new handshake may establish a session. Status/command replies cannot
            // silently switch to an old session after a reconnect.
            sessionID = newSessionID
            retryAttempt = 0
            onStatus?("控制通道已连接，Mac 已确认握手")
        } else {
            guard let sessionID, message.sessionID == sessionID else { return }
        }
        lastMessageUptime = ProcessInfo.processInfo.systemUptime
        onServerMessage?(message)
    }
}
