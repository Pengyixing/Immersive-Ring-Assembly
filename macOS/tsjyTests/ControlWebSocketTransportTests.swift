import Foundation
import Testing
@testable import tsjy

private nonisolated final class ControlTraffic: @unchecked Sendable {
    struct Snapshot {
        var port: UInt16?
        var texts: [String] = []
        var senders: [UUID] = []
        var disconnects: [UUID] = []
    }

    private let lock = NSLock()
    private var storage = Snapshot()

    var snapshot: Snapshot { lock.withLock { storage } }
    func listening(_ port: UInt16) { lock.withLock { storage.port = port } }
    func received(_ text: String, from peerID: UUID) {
        lock.withLock {
            storage.texts.append(text)
            storage.senders.append(peerID)
        }
    }
    func disconnected(_ peerID: UUID) { lock.withLock { storage.disconnects.append(peerID) } }
}

@MainActor
struct ControlWebSocketTransportTests {
    @Test func nativeKeepaliveDoesNotEnterControlJSONOrEndSession() async throws {
        let traffic = ControlTraffic()
        let server = ControlWebSocketServer()
        server.onMessage = { [weak server] text, peer in
            traffic.received(text, from: peer.id)
            guard let message = try? JSONDecoder().decode(ControlClientMessage.self, from: Data(text.utf8)) else { return }
            let reply = ControlServerMessage(type: message.type == "hello" ? "helloAck" : "heartbeatAck",
                                             accepted: true, message: "", sessionID: "loopback",
                                             snapshot: nil, commandID: message.commandID)
            try? server?.send(reply, to: peer)
        }
        server.onDisconnect = { traffic.disconnected($0) }
        try server.start(port: 0, loopbackOnly: true) { traffic.listening($0) }
        defer { server.stop() }

        try await waitFor { traffic.snapshot.port != nil }
        let port = try #require(traffic.snapshot.port)
        let endpoint = try #require(URL(string: "ws://127.0.0.1:\(port)/control"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        let socket = session.webSocketTask(with: endpoint)
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer {
            timeout.cancel()
            socket.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }
        socket.resume()
        // Keep a receive outstanding as the actual Vision Pro control client does.
        let incoming = Task {
            var types = [String]()
            while types.count < 5 {
                guard case .string(let text) = try await socket.receive() else { continue }
                let reply = try JSONDecoder().decode(ControlServerMessage.self, from: Data(text.utf8))
                types.append(reply.type)
            }
            return types
        }
        defer { incoming.cancel() }

        let hello = #"{"type":"hello","clientID":"loopback"}"#
        var expected = [hello]
        let start = ContinuousClock.now
        try await socket.send(.string(hello))
        for tick in 0..<4 {
            if tick > 0 { try await Task.sleep(for: .seconds(2)) }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                socket.sendPing { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                }
            }
            let heartbeat = #"{"type":"heartbeat","sessionID":"loopback","commandID":"\#(tick)"}"#
            expected.append(heartbeat)
            try await socket.send(.string(heartbeat))
        }
        let acknowledgements = try await incoming.value
        #expect(acknowledgements == ["helloAck", "heartbeatAck", "heartbeatAck", "heartbeatAck", "heartbeatAck"])
        let beforeClose = traffic.snapshot
        #expect(beforeClose.texts == expected)
        #expect(Set(beforeClose.senders).count == 1)
        #expect(beforeClose.disconnects.isEmpty)
        #expect(start.duration(to: .now) >= .seconds(6))

        socket.cancel(with: .normalClosure, reason: nil)
        try await waitFor { !traffic.snapshot.disconnects.isEmpty }
        server.stop()
        let afterClose = traffic.snapshot
        #expect(afterClose.texts == expected)
        #expect(afterClose.disconnects == Array(Set(beforeClose.senders)))
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
