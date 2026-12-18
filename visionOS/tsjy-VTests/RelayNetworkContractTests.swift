import Foundation
import Testing
@testable import tsjy_V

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

    @Test func leases_rejectExpiredDuplicateAndWrongSession() throws {
        var time: TimeInterval = 100
        let guardrail = RemoteControlFreshnessGuard(now: { time })
        guardrail.reset(sessionID: "session")
        let first = try #require(guardrail.issueLease(sessionID: "session"))
        #expect(guardrail.validate(sessionID: "other", leaseID: first, commandID: "one").accepted == false)
        #expect(guardrail.validate(sessionID: "session", leaseID: first, commandID: "one").accepted)
        #expect(!guardrail.validate(sessionID: "session", leaseID: first, commandID: "one").accepted)
        time = 103
        #expect(!guardrail.validate(sessionID: "session", leaseID: first, commandID: "two").accepted)
        let second = try #require(guardrail.issueLease(sessionID: "session"))
        #expect(!guardrail.validate(sessionID: "session", leaseID: second, commandID: "one").accepted)
        #expect(guardrail.validate(sessionID: "session", leaseID: second, commandID: "two").accepted)
        guardrail.reset(sessionID: "new-session")
        #expect(!guardrail.validate(sessionID: "session", leaseID: second, commandID: "three").accepted)
    }

    @Test func boundedCommandHistoryRequiresANewSessionAndRecoversOnReset() throws {
        let guardrail = RemoteControlFreshnessGuard(commandLimit: 2)
        guardrail.reset(sessionID: "session")
        let lease = try #require(guardrail.issueLease(sessionID: "session"))
        #expect(guardrail.validate(sessionID: "session", leaseID: lease, commandID: "one").accepted)
        #expect(guardrail.validate(sessionID: "session", leaseID: lease, commandID: "two").accepted)
        #expect(guardrail.requiresNewSession)
        #expect(!guardrail.validate(sessionID: "session", leaseID: lease, commandID: "three").accepted)
        guardrail.reset(sessionID: "new")
        let fresh = try #require(guardrail.issueLease(sessionID: "new"))
        #expect(!guardrail.requiresNewSession)
        #expect(guardrail.validate(sessionID: "new", leaseID: fresh, commandID: "three").accepted)
    }

    @Test func previousLease_remainsValidWhileNewHeartbeatArrives() throws {
        var time: TimeInterval = 0
        let guardrail = RemoteControlFreshnessGuard(now: { time })
        guardrail.reset(sessionID: "session")
        let old = try #require(guardrail.issueLease(sessionID: "session"))
        time = 0.5
        _ = guardrail.issueLease(sessionID: "session")
        #expect(guardrail.validate(sessionID: "session", leaseID: old, commandID: "in-flight").accepted)
    }
}
