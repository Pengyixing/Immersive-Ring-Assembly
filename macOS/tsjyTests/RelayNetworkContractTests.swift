import Foundation
import Testing
@testable import tsjy

@MainActor
struct RelayNetworkContractTests {
    let token = String(repeating: "a", count: 43)

    @Test func publicEndpoint_usesTLSAndSinglePort() throws {
        let c = RelayConnectionConfiguration(baseURL: "relay.example.com", roomID: "site-001", token: token)
        let request = try c.request(channel: "control", role: "consumer")
        #expect(request.url?.absoluteString == "wss://relay.example.com/v1/relay/site-001/control/consumer")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
        #expect(!c.displayEndpoint.contains(token))
    }

    @Test func publicPlaintextAndCredentialsInURL_areRejected() {
        for address in ["ws://relay.example.com", "http://192.0.2.42", "wss://name:password@relay.example.com", "wss://relay.example.com?token=secret", "wss://relay.example.com#secret"] {
            #expect(throws: (any Error).self) {
                try RelayConnectionConfiguration(baseURL: address, roomID: "site-001", token: token).request(channel: "control", role: "provider")
            }
        }
    }

    @Test func loopbackAndHTTPSPrefix_areSupported() throws {
        let local = RelayConnectionConfiguration(baseURL: "ws://[::1]:49184", roomID: "test", token: token)
        #expect(try local.endpoint(channel: "video", role: "provider").absoluteString == "ws://[::1]:49184/v1/relay/test/video/provider")
        let secure = RelayConnectionConfiguration(baseURL: "https://relay.example.com/gateway/", roomID: "test", token: token)
        #expect(try secure.endpoint(channel: "video", role: "consumer").absoluteString == "wss://relay.example.com/gateway/v1/relay/test/video/consumer")
    }

    @Test func invalidRoomTokenAndChannel_areRejected() {
        for room in ["", "../other", "room/name", "现场", String(repeating: "x", count: 65)] {
            #expect(throws: (any Error).self) {
                try RelayConnectionConfiguration(baseURL: "relay.example.com", roomID: room, token: token).request(channel: "control", role: "provider")
            }
        }
        for secret in ["", "short", String(repeating: "a", count: 257), token + "\n", token + " ", token + "="] {
            #expect(throws: (any Error).self) {
                try RelayConnectionConfiguration(baseURL: "relay.example.com", roomID: "test", token: secret).request(channel: "control", role: "provider")
            }
        }
    }

    @Test func fieldLeaseTokenIsStableAcrossHeartbeatsAndBoundToSession() throws {
        var now: UInt64 = 100_000_000_000
        let guardrail = FieldLeaseAuthority(now: { now })
        guardrail.grant(sessionID: "session", scope: Set(PLCAction.allCases))
        let original = try #require(guardrail.lease)
        now += 500_000_000
        guardrail.heartbeat(sessionID: "session", hardLost: false)
        #expect(guardrail.lease?.leaseId == original.leaseId)
        #expect(guardrail.lease?.absoluteExpiresAtNs == original.absoluteExpiresAtNs)
        var message = ControlClientMessage(type: "command", clientID: "relay", sessionID: "other", commandID: "1",
            deviceID: "assembler", action: "stopTravel", parameters: nil, reason: nil, controlLeaseID: original.leaseId)
        #expect(guardrail.decide(message, sessionAllowed: true) { _, _ in true }.rejection == "ERR_LEASE_REVOKED")
        message.sessionID = "session"
        #expect(guardrail.decide(message, sessionAllowed: true) { _, _ in true }.accepted)
        #expect(guardrail.decide(message, sessionAllowed: true) { _, _ in true }.rejection == "ERR_REQUEST_ID")
        guardrail.sessionChanged()
        #expect(guardrail.decide(message, sessionAllowed: true) { _, _ in true }.rejection == "ERR_LEASE_REVOKED")
    }
}
