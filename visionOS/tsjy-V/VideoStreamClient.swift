import CoreGraphics
import Foundation

@MainActor
final class VideoStreamClient {
    var onClockEstimate: ((VideoClockEstimate) -> Void)?
    var onFrame: ((FrameSnapshot) -> Void)?
    var onStatus: ((String) -> Void)?
    var onSceneBlock: ((Data) -> Void)?
    var onInspection: ((Data) -> Void)?
    var onConfiguration: ((VideoConfiguration) -> Void)?
    var onConnectionLost: (() -> Void)?

    private let session = makeDirectWebSocketSession()
    private let publicSession = makeRelayWebSocketSession()
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var connectionRequest: URLRequest?
    private var generation = UUID()
    private var retryAttempt = 0
    private var hasConfirmedConnection = false
    private var hasConfiguration = false
    private var waitingForKeyframe = true
    private var pingPendingSince: TimeInterval?
    private var lastKeyframeRequest: TimeInterval = 0
    private var supportsKeyframeRequests = false
    private var clockTask: Task<Void, Never>?
    private var pendingProbe: (id: UUID, t1: Double)?
    private var calibration = VideoClockCalibration()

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
        onStatus?("视频通道未连接")
    }

    private func closeCurrentConnection() {
        generation = UUID()
        clockTask?.cancel()
        clockTask = nil
        pendingProbe = nil
        calibration = VideoClockCalibration()
        receiveTask?.cancel()
        receiveTask = nil
        healthTask?.cancel()
        healthTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        hasConfirmedConnection = false
        hasConfiguration = false
        waitingForKeyframe = true
        pingPendingSince = nil
        lastKeyframeRequest = 0
        supportsKeyframeRequests = false
    }

    private func openConnection() {
        guard let request = connectionRequest else { return }
        let task = (request.url?.scheme?.lowercased() == "wss" ? publicSession : session).webSocketTask(with: request)
        self.task = task
        let currentGeneration = generation
        task.resume()
        onStatus?("视频通道连接中")
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self, self.generation == currentGeneration else { return }
                    self.handle(message)
                } catch {
                    self?.connectionFailed(generation: currentGeneration)
                    return
                }
            }
        }
        healthTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, self.generation == currentGeneration else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if let pendingSince = self.pingPendingSince {
                    if now - pendingSince >= 3 {
                        self.connectionFailed(generation: currentGeneration)
                        return
                    }
                    continue
                }
                self.pingPendingSince = now
                task.sendPing { [weak self] error in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == currentGeneration else { return }
                        if error != nil { self.connectionFailed(generation: currentGeneration) }
                        else { self.pingPendingSince = nil }
                    }
                }
            }
        }
    }

    private func connectionFailed(generation failedGeneration: UUID) {
        guard generation == failedGeneration, connectionRequest != nil else { return }
        closeCurrentConnection()
        onConnectionLost?()
        let delay = ControlClient.retryDelay(attempt: retryAttempt)
        retryAttempt += 1
        let retryGeneration = generation
        onStatus?("视频通道断开，\(String(format: "%.1f", delay)) 秒后重连")
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.generation == retryGeneration, self.connectionRequest != nil else { return }
            self.openConnection()
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        let receivedMs = ProcessInfo.processInfo.systemUptime * 1000
        switch message {
        case .string(let text):
            if let data = text.data(using: .utf8),
               let configuration = try? JSONDecoder.tsjy.decode(VideoConfiguration.self, from: data) {
                confirmConnectedIfNeeded()
                hasConfiguration = true
                waitingForKeyframe = true
                onConfiguration?(configuration)
                // Old relays accept ping but reject unknown messages. Negotiate recovery first.
                if let task { Task { try? await task.send(.string("{\"type\":\"ping\"}")) } }
            } else if let data = text.data(using: .utf8),
                      let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      value["type"] as? String == "pong", value["keyframeRequests"] as? Bool == true {
                if value["videoClockProbes"] as? Bool == true { startClockProbes() }
                supportsKeyframeRequests = true
                requestKeyframe()
            } else if let reply = try? JSONDecoder().decode(VideoClockReply.self, from: Data(text.utf8)),
                      reply.type == "videoClockReply", let probe = pendingProbe, probe.id == reply.id {
                pendingProbe = nil
                if let estimate = calibration.observe(t1: probe.t1, t2: reply.t2, t3: reply.t3, t4: receivedMs) {
                    onClockEstimate?(estimate)
                }
            }
        case .data(let data):
            handleBinaryFrame(data)
        @unknown default: break
        }
    }

    private func confirmConnectedIfNeeded() {
        guard !hasConfirmedConnection else { return }
        hasConfirmedConnection = true
        retryAttempt = 0
        onStatus?("视频通道已连接，等待关键帧")
    }

    private func handleBinaryFrame(_ data: Data) {
        if data.starts(with: SceneTransfer.magic) {
            onSceneBlock?(data)
            return
        }
        if ARInspectionHeader.decode(data) != nil {
            onInspection?(data)
            return // An inspection never changes H.264 configuration, keyframe or live-sight state.
        }

        guard hasConfiguration,
              let separatorIndex = data.firstIndex(of: 0x0A) else { return }
        let headerData = data.prefix(upTo: separatorIndex)
        let payload = data.suffix(from: data.index(after: separatorIndex))
        guard !payload.isEmpty,
              let header = try? JSONDecoder.tsjy.decode(VideoFrameHeader.self, from: headerData),
              !waitingForKeyframe || header.isKeyframe else { return }
        if waitingForKeyframe {
            waitingForKeyframe = false
            onStatus?("视频通道已连接")
        }
        onFrame?(FrameSnapshot(
            sequence: header.sequence,
            timestamp: header.timestamp,
            receiveTimestamp: Date().timeIntervalSince1970,
            size: CGSize(width: header.width, height: header.height),
            codec: header.codec,
            isKeyframe: header.isKeyframe,
            payload: Data(payload),
            captureUptimeMs: header.t_capture_ms.flatMap { value in
                header.frame_id == header.sequence && (0...1.0e13).contains(value) ? value : nil
            }
        ))
    }

    private func startClockProbes() {
        guard clockTask == nil, connectionRequest?.url?.scheme?.lowercased() == "ws",
              let task else { return }
        let token = generation
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == token else { return }
                let now = ProcessInfo.processInfo.systemUptime * 1000
                if self.calibration.count == VideoClockCalibration.requiredSamples {
                    do { try await Task.sleep(for: .seconds(120)) } catch { return }
                    guard self.generation == token else { return }
                    self.calibration = VideoClockCalibration()
                } else if self.pendingProbe.map({ now - $0.t1 < 2_000 }) != true {
                    let id = UUID()
                    guard let data = try? JSONEncoder().encode(VideoClockProbe(id: id)) else { return }
                    self.pendingProbe = (id, ProcessInfo.processInfo.systemUptime * 1000)
                    do { try await task.send(.string(String(decoding: data, as: UTF8.self))) }
                    catch { return } // The normal socket health task owns reconnection.
                }
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            }
        }
    }

    func requestKeyframe() {
        let now = ProcessInfo.processInfo.systemUptime
        guard supportsKeyframeRequests, now - lastKeyframeRequest >= 0.5, let task else { return }
        lastKeyframeRequest = now
        Task { try? await task.send(.string("{\"type\":\"requestKeyframe\"}")) }
    }

    // Pure packet injection keeps reconnect resynchronization testable without a live gateway.
    func applyMessageForTesting(_ message: URLSessionWebSocketTask.Message) {
        handle(message)
    }
}
