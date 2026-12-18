import Foundation
import Network

final class VideoPeer {
    let id = UUID()
    let connection: NWConnection
    var isSending = false
    var isSendingInspection = false
    var frames = H264FrameQueue<EncodedVideoFrame>()

    init(connection: NWConnection) {
        self.connection = connection
    }
}

final class ControlPeer: Hashable {
    let id = UUID()
    fileprivate let connection: NWConnection

    init(connection: NWConnection) {
        self.connection = connection
    }

    static func == (lhs: ControlPeer, rhs: ControlPeer) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

final class VideoWebSocketServer {
    var onKeyframeNeeded: (() -> Void)?
    var onClientCountChanged: ((Int) -> Void)?
    var onLog: ((String) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "tsjy.video.server")
    private var peers: [UUID: VideoPeer] = [:]
    private var currentConfiguration: VideoConfiguration?

    func start(port: UInt16, onReady: ((UInt16) -> Void)? = nil) throws {
        stop()
        let parameters = websocketParameters()
        listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        listener?.stateUpdateHandler = { [weak self] state in
            if case .ready = state, let port = self?.listener?.port { onReady?(port.rawValue) }
            self?.onLog?("视频 WebSocket 状态: \(state)")
        }
        listener?.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener?.start(queue: queue)
    }

    func stop() {
        peers.values.forEach { $0.connection.cancel() }
        peers.removeAll()
        listener?.cancel()
        listener = nil
    }

    func update(configuration: VideoConfiguration) {
        queue.async {
            self.currentConfiguration = configuration
            guard let data = try? JSONEncoder.tsjy.encode(configuration),
                  let text = String(data: data, encoding: .utf8) else {
                return
            }
            for peer in self.peers.values {
                _ = self.sendText(text, to: peer.connection)
            }
        }
    }

    func broadcast(frame: EncodedVideoFrame) {
        queue.async {
            for peer in self.peers.values { self.enqueue(frame, for: peer) }
        }
    }

    func broadcastInspection(_ data: Data) {
        guard data.count <= 220_000 else { return }
        queue.async {
            for peer in self.peers.values where !peer.isSendingInspection {
                peer.isSendingInspection = true
                let context = NWConnection.ContentContext(identifier: "arInspection",
                    metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
                peer.connection.send(content: data, contentContext: context, isComplete: true,
                    completion: .contentProcessed { [weak self] _ in
                        self?.queue.async { peer.isSendingInspection = false }
                    })
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        let peer = VideoPeer(connection: connection)
        peers[peer.id] = peer
        onClientCountChanged?(peers.count)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.onLog?("视频客户端已连接")
                if let config = self?.currentConfiguration,
                   let data = try? JSONEncoder.tsjy.encode(config),
                   let text = String(data: data, encoding: .utf8) {
                    _ = self?.sendText(text, to: connection)
                }
                self?.receiveLoop(peer)
            case .failed(let error):
                self?.onLog?("视频客户端断开: \(error.localizedDescription)")
                self?.peers.removeValue(forKey: peer.id)
                self?.onClientCountChanged?(self?.peers.count ?? 0)
            case .cancelled:
                self?.peers.removeValue(forKey: peer.id)
                self?.onClientCountChanged?(self?.peers.count ?? 0)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receiveLoop(_ peer: VideoPeer) {
        peer.connection.receiveMessage { [weak self] data, _, _, error in
            let arrivalMs = ProcessInfo.processInfo.systemUptime * 1000
            guard let self else { return }
            if error != nil {
                self.peers.removeValue(forKey: peer.id)
                self.onClientCountChanged?(self.peers.count)
                return
            }
            if let data, let probe = try? JSONDecoder().decode(VideoClockProbe.self, from: data),
               probe.type == "videoClockProbe" {
                let reply = VideoClockReply(id: probe.id, t2: arrivalMs,
                                            t3: ProcessInfo.processInfo.systemUptime * 1000)
                if let bytes = try? JSONEncoder().encode(reply) {
                    _ = self.sendText(String(decoding: bytes, as: UTF8.self), to: peer.connection)
                }
            } else if let data, let message = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                if message["type"] == "ping" {
                    _ = self.sendText(#"{"type":"pong","keyframeRequests":true,"videoClockProbes":true}"#, to: peer.connection)
                } else if message["type"] == "requestKeyframe" {
                    self.onKeyframeNeeded?()
                }
            }
            self.receiveLoop(peer)
        }
    }

    private func enqueue(_ frame: EncodedVideoFrame, for peer: VideoPeer) {
        let update = peer.frames.enqueue(frame, sequence: frame.sequence, isKeyframe: frame.isKeyframe)
        if update.needsKeyframe { onKeyframeNeeded?() }
        drain(peer)
    }

    private func drain(_ peer: VideoPeer) {
        guard !peer.isSending else { return }
        let (frame, update) = peer.frames.pop()
        if update.needsKeyframe { onKeyframeNeeded?() }
        guard let frame else { return }
        let header = VideoFrameHeader(sequence: frame.sequence, timestamp: frame.timestamp,
            width: frame.width, height: frame.height, codec: frame.codec, isKeyframe: frame.isKeyframe,
            frame_id: frame.sequence, t_capture_ms: frame.captureUptimeMs)
        guard var packet = try? JSONEncoder.tsjy.encode(header) else { return }
        packet.append(0x0A)
        packet.append(frame.payload)
        peer.isSending = true
        let metadata = NWProtocolWebSocket.Metadata(opcode: .binary)
        let context = NWConnection.ContentContext(identifier: "binary", metadata: [metadata])
        peer.connection.send(content: packet, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] error in
            self?.queue.async {
                guard let self, self.peers[peer.id] === peer else { return }
                peer.isSending = false
                if error != nil {
                    peer.connection.cancel()
                    self.peers.removeValue(forKey: peer.id)
                    self.onClientCountChanged?(self.peers.count)
                    return
                }
                self.drain(peer)
            }
        })
    }

    private func sendText(_ text: String, to connection: NWConnection) -> Bool {
        guard let data = text.data(using: .utf8) else { return false }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
        return true
    }
}

final class ControlWebSocketServer {
    var onMessage: ((String, ControlPeer) -> Void)?
    var onDisconnect: ((UUID) -> Void)?
    var onClientCountChanged: ((Int) -> Void)?
    var onLog: ((String) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "tsjy.control.server")
    private var peers: [UUID: ControlPeer] = [:]

    func start(port: UInt16, loopbackOnly: Bool = false, onReady: ((UInt16) -> Void)? = nil) throws {
        stop()
        let parameters = websocketParameters()
        let requestedPort = port == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: port)!
        if loopbackOnly {
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: requestedPort)
        }
        let listener = try NWListener(using: parameters, on: requestedPort)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            if case .ready = state, let boundPort = listener?.port { onReady?(boundPort.rawValue) }
            self?.onLog?("控制 WebSocket 状态: \(state)")
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
    }

    func stop() {
        queue.sync {
            for peer in peers.values {
                onDisconnect?(peer.id)
                peer.connection.cancel()
            }
            peers.removeAll()
            listener?.cancel()
            listener = nil
        }
    }

    func send(_ message: ControlServerMessage, to peer: ControlPeer) throws {
        let data = try JSONEncoder.tsjy.encode(message)
        _ = sendText(String(decoding: data, as: UTF8.self), to: peer.connection)
    }

    func send(_ message: ControlServerMessage, toPeerID id: UUID) {
        guard let data = try? JSONEncoder.tsjy.encode(message) else { return }
        let text = String(decoding: data, as: UTF8.self)
        queue.async { [weak self] in
            guard let self, let peer = self.peers[id] else { return }
            _ = self.sendText(text, to: peer.connection)
        }
    }

    func hasPeer(_ id: UUID) -> Bool {
        queue.sync { peers[id] != nil }
    }

    func broadcast(_ message: ControlServerMessage) {
        guard let data = try? JSONEncoder.tsjy.encode(message) else { return }
        let text = String(decoding: data, as: UTF8.self)
        queue.async { [weak self] in
            guard let self else { return }
            for peer in self.peers.values { _ = self.sendText(text, to: peer.connection) }
        }
    }

    private func remove(_ peer: ControlPeer) {
        guard peers.removeValue(forKey: peer.id) != nil else { return }
        onDisconnect?(peer.id)
        onClientCountChanged?(peers.count)
    }

    private func accept(_ connection: NWConnection) {
        let peer = ControlPeer(connection: connection)
        peers[peer.id] = peer
        onClientCountChanged?(peers.count)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.onLog?("控制客户端已连接")
                self?.receiveLoop(peer)
            case .failed(let error):
                self?.onLog?("控制客户端断开: \(error.localizedDescription)")
                self?.remove(peer)
            case .cancelled:
                self?.remove(peer)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receiveLoop(_ peer: ControlPeer) {
        peer.connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, self.peers[peer.id] != nil else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if error != nil || metadata?.opcode == .close || (context == nil && data == nil) {
                self.remove(peer)
                peer.connection.cancel()
                return
            }
            // The WebSocket framer handles ping/pong. Their payloads are opaque and
            // may contain UTF-8 bytes, including the bytes of a valid JSON command.
            if let opcode = metadata?.opcode, opcode == .text || opcode == .binary,
               let data, !data.isEmpty, let text = String(data: data, encoding: .utf8) {
                self.onMessage?(text, peer)
            }
            self.receiveLoop(peer)
        }
    }

    private func sendText(_ text: String, to connection: NWConnection) -> Bool {
        guard let data = text.data(using: .utf8) else { return false }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
        return true
    }
}

final class StaticFileHTTPServer {
    var onLog: ((String) -> Void)?

    private let queue = DispatchQueue(label: "tsjy.media.http")
    private var listener: NWListener?
    private var rootDirectory: URL?

    func start(port: UInt16, rootDirectory: URL) throws {
        stop()
        self.rootDirectory = rootDirectory.standardizedFileURL
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        listener?.stateUpdateHandler = { [weak self] state in
            self?.onLog?("素材 HTTP 服务状态: \(state)")
        }
        listener?.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener?.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.receiveRequest(on: connection, buffer: Data())
            case .failed(let error):
                self?.onLog?("素材 HTTP 客户端断开: \(error.localizedDescription)")
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var requestBuffer = buffer
            if let data {
                requestBuffer.append(data)
            }

            if let headerRange = requestBuffer.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = requestBuffer.subdata(in: 0..<headerRange.lowerBound)
                self.handleRequest(headerData, on: connection)
                return
            }

            if let error {
                self.onLog?("素材 HTTP 读取失败: \(error.localizedDescription)")
                connection.cancel()
                return
            }

            if isComplete || requestBuffer.count >= 64 * 1024 {
                self.sendSimpleResponse(
                    connection: connection,
                    status: 400,
                    reason: "Bad Request",
                    body: Data("Bad Request".utf8),
                    contentType: "text/plain; charset=utf-8"
                )
                return
            }

            self.receiveRequest(on: connection, buffer: requestBuffer)
        }
    }

    private func handleRequest(_ headerData: Data, on connection: NWConnection) {
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            sendSimpleResponse(
                connection: connection,
                status: 400,
                reason: "Bad Request",
                body: Data("Bad Request".utf8),
                contentType: "text/plain; charset=utf-8"
            )
            return
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimpleResponse(
                connection: connection,
                status: 400,
                reason: "Bad Request",
                body: Data("Bad Request".utf8),
                contentType: "text/plain; charset=utf-8"
            )
            return
        }

        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard requestParts.count >= 2 else {
            sendSimpleResponse(
                connection: connection,
                status: 400,
                reason: "Bad Request",
                body: Data("Bad Request".utf8),
                contentType: "text/plain; charset=utf-8"
            )
            return
        }

        let method = String(requestParts[0]).uppercased()
        let rawPath = String(requestParts[1])
        let headers: [String: String] = Dictionary(
            uniqueKeysWithValues: lines.dropFirst().compactMap { line in
                guard let separator = line.firstIndex(of: ":") else { return nil }
                let key = line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
                return (key, value)
            }
        )

        guard method == "GET" || method == "HEAD" else {
            sendSimpleResponse(
                connection: connection,
                status: 405,
                reason: "Method Not Allowed",
                body: Data("Method Not Allowed".utf8),
                contentType: "text/plain; charset=utf-8",
                extraHeaders: ["Allow: GET, HEAD"]
            )
            return
        }

        guard let fileURL = resolveFileURL(rawPath) else {
            sendSimpleResponse(
                connection: connection,
                status: 404,
                reason: "Not Found",
                body: Data("Not Found".utf8),
                contentType: "text/plain; charset=utf-8"
            )
            return
        }

        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let mimeType = Self.mimeType(for: fileURL.pathExtension)
            let range = Self.parseByteRange(headers["range"], fileSize: fileSize)
            try sendFile(
                at: fileURL,
                method: method,
                mimeType: mimeType,
                range: range,
                fileSize: fileSize,
                to: connection
            )
        } catch {
            sendSimpleResponse(
                connection: connection,
                status: 500,
                reason: "Internal Server Error",
                body: Data("Internal Server Error".utf8),
                contentType: "text/plain; charset=utf-8"
            )
        }
    }

    private func resolveFileURL(_ rawPath: String) -> URL? {
        guard let rootDirectory else { return nil }
        guard var components = URLComponents(string: "http://localhost\(rawPath)") else { return nil }
        guard let path = components.percentEncodedPath.removingPercentEncoding else { return nil }
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard normalized.hasPrefix("media/") else { return nil }
        let relativePath = String(normalized.dropFirst("media/".count))
        let resolved = rootDirectory.appendingPathComponent(relativePath).standardizedFileURL
        guard resolved.path.hasPrefix(rootDirectory.path) else { return nil }
        guard FileManager.default.fileExists(atPath: resolved.path) else { return nil }
        components = URLComponents()
        return resolved
    }

    private func sendFile(
        at fileURL: URL,
        method: String,
        mimeType: String,
        range: ClosedRange<Int64>?,
        fileSize: Int64,
        to connection: NWConnection
    ) throws {
        let responseRange: ClosedRange<Int64>
        let status: Int
        let reason: String
        var extraHeaders = ["Accept-Ranges: bytes"]

        if let range {
            responseRange = range
            status = 206
            reason = "Partial Content"
            extraHeaders.append("Content-Range: bytes \(range.lowerBound)-\(range.upperBound)/\(fileSize)")
        } else {
            responseRange = 0...max(0, fileSize - 1)
            status = 200
            reason = "OK"
        }

        let contentLength = fileSize == 0 ? 0 : max(0, responseRange.upperBound - responseRange.lowerBound + 1)
        let body: Data
        if method == "HEAD" || fileSize == 0 {
            body = Data()
        } else {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(responseRange.lowerBound))
            body = try handle.read(upToCount: Int(contentLength)) ?? Data()
        }

        sendSimpleResponse(
            connection: connection,
            status: status,
            reason: reason,
            body: body,
            contentType: mimeType,
            contentLengthOverride: contentLength,
            extraHeaders: extraHeaders
        )
    }

    private func sendSimpleResponse(
        connection: NWConnection,
        status: Int,
        reason: String,
        body: Data,
        contentType: String,
        contentLengthOverride: Int64? = nil,
        extraHeaders: [String] = []
    ) {
        var response = "HTTP/1.1 \(status) \(reason)\r\n"
        response += "Content-Type: \(contentType)\r\n"
        response += "Content-Length: \(contentLengthOverride ?? Int64(body.count))\r\n"
        response += "Connection: close\r\n"
        response += "Access-Control-Allow-Origin: *\r\n"
        for header in extraHeaders {
            response += "\(header)\r\n"
        }
        response += "\r\n"

        var payload = Data(response.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func parseByteRange(_ header: String?, fileSize: Int64) -> ClosedRange<Int64>? {
        guard let header,
              header.lowercased().hasPrefix("bytes="),
              fileSize > 0 else {
            return nil
        }

        let rangeText = header.dropFirst("bytes=".count)
        let parts = rangeText.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }

        let lowerText = String(parts[0])
        let upperText = String(parts[1])

        if lowerText.isEmpty, let suffixLength = Int64(upperText) {
            let clampedLength = min(max(1, suffixLength), fileSize)
            return (fileSize - clampedLength)...(fileSize - 1)
        }

        guard let lower = Int64(lowerText), lower >= 0, lower < fileSize else {
            return nil
        }

        let upper = Int64(upperText) ?? (fileSize - 1)
        let clampedUpper = min(max(lower, upper), fileSize - 1)
        return lower...clampedUpper
    }

    private static func mimeType(for pathExtension: String) -> String {
        switch pathExtension.lowercased() {
        case "jpg", "jpeg":
            return "image/jpeg"
        case "png":
            return "image/png"
        case "heic":
            return "image/heic"
        case "webp":
            return "image/webp"
        case "mp4":
            return "video/mp4"
        case "mov":
            return "video/quicktime"
        case "m4v":
            return "video/x-m4v"
        default:
            return "application/octet-stream"
        }
    }
}

private func websocketParameters() -> NWParameters {
    let tcp = NWProtocolTCP.Options()
    let parameters = NWParameters(tls: nil, tcp: tcp)
    parameters.allowLocalEndpointReuse = true
    let websocket = NWProtocolWebSocket.Options()
    websocket.autoReplyPing = true
    parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
    return parameters
}

/// A single authenticated relay socket. All lifecycle and callbacks are serialized
/// on the main actor; generation checks isolate stopped/replaced connections.
@MainActor
private final class RelayProviderConnection {
    var onLog: ((String) -> Void)?
    var onStatusChanged: ((String) -> Void)?
    var onConnected: (() -> Void)?
    var onDisconnected: (() -> Void)?
    var onMessage: ((String) -> Void)?

    private let channelName: String
    private let directSession = makeDirectWebSocketSession()
    private let publicSession = makeRelayWebSocketSession()
    private var request: URLRequest?
    private var socket: URLSessionWebSocketTask?
    private var generation: UInt64 = 0
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var pingDeadlineTask: Task<Void, Never>?
    private(set) var isConnected = false

    init(channelName: String) {
        self.channelName = channelName
    }

    func start(request: URLRequest) {
        stop(notify: false)
        self.request = request
        reconnectAttempt = 0
        connect()
    }

    func stop(notify: Bool = true) {
        generation &+= 1
        request = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        pingDeadlineTask?.cancel()
        pingDeadlineTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        let wasConnected = isConnected
        isConnected = false
        if wasConnected { onDisconnected?() }
        if notify {
            onStatusChanged?("已断开")
            onLog?("已断开\(channelName)中继服务")
        }
    }

    func send(_ message: URLSessionWebSocketTask.Message, completion: (@MainActor @Sendable (Bool) -> Void)? = nil) throws {
        guard isConnected, let socket else { throw RelayProviderError.disconnected }
        let currentGeneration = generation
        socket.send(message) { [weak self, weak socket] error in
            Task { @MainActor [weak self, weak socket] in
                guard let self, let socket,
                      self.generation == currentGeneration, self.socket === socket else { return }
                if let error {
                    self.fail(socket, generation: currentGeneration, detail: "发送失败: \(error.localizedDescription)")
                    completion?(false)
                } else {
                    completion?(true)
                }
            }
        }
    }

    private func connect() {
        guard let request else { return }
        generation &+= 1
        let currentGeneration = generation
        let session = request.url?.scheme?.lowercased() == "wss" ? publicSession : directSession
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 1024 * 1024
        self.socket = socket
        onStatusChanged?(reconnectAttempt == 0 ? "连接中" : "正在重连")
        // Deliberately omit headers and query strings from logs.
        onLog?("正在连接\(channelName)中继服务")
        socket.resume()
        ping(socket, generation: currentGeneration, first: true)
    }

    private func ping(_ socket: URLSessionWebSocketTask, generation currentGeneration: UInt64, first: Bool) {
        pingDeadlineTask?.cancel()
        pingDeadlineTask = Task { [weak self, weak socket] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, let socket else { return }
            self.fail(socket, generation: currentGeneration, detail: "心跳超时")
        }
        socket.sendPing { [weak self, weak socket] error in
            Task { @MainActor [weak self, weak socket] in
                guard let self, let socket,
                      self.generation == currentGeneration, self.socket === socket else { return }
                self.pingDeadlineTask?.cancel()
                self.pingDeadlineTask = nil
                if let error {
                    self.fail(socket, generation: currentGeneration, detail: "连接失败: \(error.localizedDescription)")
                    return
                }
                if first {
                    self.isConnected = true
                    self.reconnectAttempt = 0
                    self.onStatusChanged?("已连接")
                    self.onLog?("\(self.channelName)中继已连接")
                    self.onConnected?()
                    self.receive(socket, generation: currentGeneration)
                }
                self.heartbeatTask?.cancel()
                self.heartbeatTask = Task { [weak self, weak socket] in
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    guard let self, let socket,
                          self.generation == currentGeneration, self.socket === socket else { return }
                    self.ping(socket, generation: currentGeneration, first: false)
                }
            }
        }
    }

    private func receive(_ socket: URLSessionWebSocketTask, generation currentGeneration: UInt64) {
        socket.receive { [weak self, weak socket] result in
            Task { @MainActor [weak self, weak socket] in
                guard let self, let socket,
                      self.generation == currentGeneration, self.socket === socket else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message { self.onMessage?(text) }
                    self.receive(socket, generation: currentGeneration)
                case .failure(let error):
                    self.fail(socket, generation: currentGeneration, detail: "连接断开: \(error.localizedDescription)")
                }
            }
        }
    }

    private func fail(_ socket: URLSessionWebSocketTask, generation currentGeneration: UInt64, detail: String) {
        guard generation == currentGeneration, self.socket === socket else { return }
        generation &+= 1
        self.socket = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        pingDeadlineTask?.cancel()
        pingDeadlineTask = nil
        socket.cancel(with: .goingAway, reason: nil)
        let wasConnected = isConnected
        isConnected = false
        if wasConnected { onDisconnected?() }
        onLog?("\(channelName)中继\(detail)")
        guard request != nil else { return }
        let delay = RelayReconnectPolicy.delay(attempt: reconnectAttempt)
        reconnectAttempt += 1
        onStatusChanged?("已断开，\(Int(delay.rounded(.up))) 秒后重连")
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.request != nil else { return }
            self.connect()
        }
    }
}

enum RelayProviderError: LocalizedError {
    case disconnected
    var errorDescription: String? { "公网控制链路未连接，消息未发送" }
}

struct RelayReconnectPolicy {
    static func delay(attempt: Int, jitter: Double = Double.random(in: 0.8...1.2)) -> Double {
        min(15, 0.5 * pow(2, Double(min(max(attempt, 0), 5))) * min(1.2, max(0.8, jitter)))
    }
}

/// Dropping an H.264 inter-frame breaks every following dependent frame.
/// Recover at the next keyframe instead of replacing a queued P frame.
struct RelayVideoFrameGate {
    private(set) var isSending = false
    private(set) var waitingForKeyframe = true

    mutating func beginFrame(isKeyframe: Bool) -> Bool {
        guard !isSending else {
            waitingForKeyframe = true
            return false
        }
        guard !waitingForKeyframe || isKeyframe else { return false }
        waitingForKeyframe = false
        isSending = true
        return true
    }

    mutating func frameDidFinish() { isSending = false }

    mutating func requireKeyframe() { waitingForKeyframe = true }

    mutating func reset() {
        isSending = false
        waitingForKeyframe = true
    }
}

/// A small bounded batch absorbs main-actor scheduling jitter.
/// Expired batches and previous connection generations are never replayed.
nonisolated final class RelayVideoIngress: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var generation: UInt64 = 0
    private var scheduled = false
    private var pending: [(frame: EncodedVideoFrame, offeredAt: TimeInterval)] = []
    private var dropped = false

    func setEnabled(_ value: Bool) {
        lock.withLock {
            generation &+= 1
            enabled = value
            scheduled = false
            pending.removeAll(keepingCapacity: true)
            dropped = false
        }
    }

    func offer(_ frame: EncodedVideoFrame, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> UInt64? {
        lock.withLock {
            guard enabled else { return nil }
            if pending.count >= 8 {
                pending.removeAll(keepingCapacity: true)
                dropped = true
            }
            pending.append((frame, now))
            guard !scheduled else { return nil }
            scheduled = true
            return generation
        }
    }

    func take(generation expected: UInt64, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (frames: [EncodedVideoFrame], dropped: Bool)? {
        lock.withLock {
            guard enabled, generation == expected, scheduled else { return nil }
            if let oldest = pending.first, now - oldest.offeredAt > 0.25 {
                pending.removeAll(keepingCapacity: true)
                dropped = true
            }
            let result = (pending.map(\.frame), dropped)
            scheduled = false
            pending.removeAll(keepingCapacity: true)
            dropped = false
            return result
        }
    }
}

@MainActor
final class VideoRelayProvider {
    private var inspectionSending = false
    func broadcastInspection(_ data: Data) {
        guard connection.isConnected, !inspectionSending, data.count <= 220_000 else { return }
        inspectionSending = true
        do { try connection.send(.data(data)) { [weak self] _ in self?.inspectionSending = false } }
        catch { inspectionSending = false }
    }

    var onKeyframeNeeded: (() -> Void)?
    var onLog: ((String) -> Void)?
    var onStatusChanged: ((String) -> Void)?
    var onConnected: (() -> Void)?
    var onDisconnected: (() -> Void)?

    private let connection = RelayProviderConnection(channelName: "视频")
    private var currentConfiguration: VideoConfiguration?
    private var configurationReady = false
    private var configurationGeneration: UInt64 = 0
    private var frameGate = RelayVideoFrameGate()
    private var frames = H264FrameQueue<EncodedVideoFrame>()
    private nonisolated let ingress = RelayVideoIngress()

    init() {
        connection.onMessage = { [weak self] text in
            guard let data = text.data(using: .utf8),
                  let value = try? JSONSerialization.jsonObject(with: data) as? [String: String],
                  value["type"] == "requestKeyframe" else { return }
            self?.onKeyframeNeeded?()
        }
        connection.onLog = { [weak self] in self?.onLog?($0) }
        connection.onStatusChanged = { [weak self] in self?.onStatusChanged?($0) }
        connection.onConnected = { [weak self] in
            guard let self else { return }
            self.sendCurrentConfiguration()
            self.onConnected?()
        }
        connection.onDisconnected = { [weak self] in
            guard let self else { return }
            self.resetVideoState()
            self.onDisconnected?()
        }
    }

    func start(request: URLRequest) {
        resetVideoState()
        connection.start(request: request)
    }

    func stop(notify: Bool = true) {
        connection.stop(notify: notify)
        resetVideoState()
    }

    func update(configuration: VideoConfiguration) {
        currentConfiguration = configuration
        sendCurrentConfiguration()
    }

    nonisolated func broadcast(frame: EncodedVideoFrame) {
        guard let generation = ingress.offer(frame) else { return }
        Task { @MainActor [weak self] in
            guard let self, let item = self.ingress.take(generation: generation) else { return }
            if item.dropped {
                _ = self.frames.reset()
                self.frameGate.requireKeyframe()
                self.onKeyframeNeeded?()
            }
            for frame in item.frames { self.offerFrame(frame) }
        }
    }

    private func resetVideoState() {
        inspectionSending = false
        configurationGeneration &+= 1
        configurationReady = false
        ingress.setEnabled(false)
        frameGate.reset()
        _ = frames.reset()
    }

    private func sendCurrentConfiguration() {
        resetVideoState()
        guard connection.isConnected, let configuration = currentConfiguration,
              configuration.parameterSets.count >= 2,
              let data = try? JSONEncoder.tsjy.encode(configuration) else { return }
        let generation = configurationGeneration
        do {
            try connection.send(.string(String(decoding: data, as: UTF8.self))) { [weak self] sent in
                guard let self, self.configurationGeneration == generation else { return }
                self.configurationReady = sent
                self.ingress.setEnabled(sent)
                if sent { self.onKeyframeNeeded?() }
            }
        } catch {
            onLog?("视频中继配置发送失败")
        }
    }

    private func offerFrame(_ frame: EncodedVideoFrame) {
        guard connection.isConnected, configurationReady else { return }
        let update = frames.enqueue(frame, sequence: frame.sequence, isKeyframe: frame.isKeyframe)
        if update.needsKeyframe {
            frameGate.requireKeyframe()
            onKeyframeNeeded?()
        }
        drainFrames()
    }

    private func drainFrames() {
        guard connection.isConnected, configurationReady, !frameGate.isSending else { return }
        let (frame, update) = frames.pop()
        if update.needsKeyframe {
            frameGate.requireKeyframe()
            onKeyframeNeeded?()
        }
        guard let frame, frameGate.beginFrame(isKeyframe: frame.isKeyframe) else { return }
        let generation = configurationGeneration
        let header = VideoFrameHeader(sequence: frame.sequence, timestamp: frame.timestamp,
            width: frame.width, height: frame.height, codec: frame.codec, isKeyframe: frame.isKeyframe,
            frame_id: frame.sequence, t_capture_ms: frame.captureUptimeMs)
        do {
            var packet = try JSONEncoder.tsjy.encode(header)
            packet.append(0x0A)
            packet.append(frame.payload)
            try connection.send(.data(packet)) { [weak self] sent in
                guard let self, self.configurationGeneration == generation else { return }
                self.frameGate.frameDidFinish()
                if sent { self.drainFrames() }
                else { self.resetVideoState() }
            }
        } catch {
            resetVideoState()
            onLog?("视频中继发送失败")
        }
    }

}

@MainActor
final class ControlRelayProvider {
    var onMessage: ((String) -> Void)?
    var onLog: ((String) -> Void)?
    var onStatusChanged: ((String) -> Void)?
    var onConnected: (() -> Void)?
    var onDisconnected: (() -> Void)?

    private let connection = RelayProviderConnection(channelName: "控制")
    var isConnected: Bool { connection.isConnected }

    init() {
        connection.onMessage = { [weak self] in self?.onMessage?($0) }
        connection.onLog = { [weak self] in self?.onLog?($0) }
        connection.onStatusChanged = { [weak self] in self?.onStatusChanged?($0) }
        connection.onConnected = { [weak self] in self?.onConnected?() }
        connection.onDisconnected = { [weak self] in self?.onDisconnected?() }
    }

    func start(request: URLRequest) { connection.start(request: request) }

    func stop(notify: Bool = true) { connection.stop(notify: notify) }

    func send(_ message: ControlServerMessage) throws {
        guard connection.isConnected else { throw RelayProviderError.disconnected }
        let data = try JSONEncoder.tsjy.encode(message)
        try connection.send(.string(String(decoding: data, as: UTF8.self)))
    }
}
