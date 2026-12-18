import Foundation
import Testing
@testable import tsjy_V

@MainActor
struct RelayConnectionTests {
    private func model() -> AppModel {
        AppModel(userDefaults: UserDefaults(suiteName: "relay-model-\(UUID().uuidString)")!, credentialAccount: "relay-test-no-secret")
    }

    @Test func relayPreviewIgnoresAdvancedDirectURLsAndDoesNotExposeCredential() {
        let app = model()
        app.useRelayServer = true
        app.relayServerURL = "relay.example.com"
        app.relayRoomID = "tunnel_01"
        app.relayAccessToken = String(repeating: "s", count: 43)
        app.manualVideoURLText = "ws://192.168.1.1:8800"
        app.manualControlURLText = "ws://192.168.1.1:8801"
        #expect(app.manualConnectionPreviewText.contains("wss://relay.example.com/v1/relay/tunnel_01/video/consumer"))
        #expect(app.manualConnectionPreviewText.contains("wss://relay.example.com/v1/relay/tunnel_01/control/consumer"))
        #expect(!app.manualConnectionPreviewText.contains(app.relayAccessToken))
        #expect(!app.manualConnectionPreviewText.contains("192.168.1.1"))
    }

    @Test func directIPv6ConnectionKeepsOriginalLANPorts() {
        let app = model()
        app.useRelayServer = false
        app.manualGatewayHost = "2001:db8::10"
        #expect(app.manualConnectionPreviewText.contains("ws://[2001:db8::10]:8800"))
        #expect(app.manualConnectionPreviewText.contains("ws://[2001:db8::10]:8801"))
    }

    @Test func connectionSettingsPersistWithoutSavingTokenToPreferences() {
        let preferences = UserDefaults(suiteName: "relay-settings-\(UUID().uuidString)")!
        let app = AppModel(userDefaults: preferences, credentialAccount: "relay-test-no-secret")
        app.useRelayServer = true
        app.relayServerURL = "wss://relay.example.com"
        app.relayRoomID = "site-002"
        app.relayAccessToken = "not-persisted-in-preferences"
        let restored = AppModel(userDefaults: preferences, credentialAccount: "relay-test-no-secret")
        #expect(restored.useRelayServer)
        #expect(restored.relayServerURL == "wss://relay.example.com")
        #expect(restored.relayRoomID == "site-002")
        #expect(!preferences.dictionaryRepresentation().values.contains { ($0 as? String) == app.relayAccessToken })
    }

    @Test func firstHandshakeAllowsSetupTimeWhileLiveSessionKeepsItsShortWatchdog() {
        #expect(!ControlClient.gatewayResponseTimedOut(silence: 14.9, hasSession: false, trialReplyExpected: false))
        #expect(ControlClient.gatewayResponseTimedOut(silence: 15, hasSession: false, trialReplyExpected: true))
        #expect(!ControlClient.gatewayResponseTimedOut(silence: 2.9, hasSession: true, trialReplyExpected: false))
        #expect(ControlClient.gatewayResponseTimedOut(silence: 3, hasSession: true, trialReplyExpected: false))
        #expect(!ControlClient.gatewayResponseTimedOut(silence: 6, hasSession: true, trialReplyExpected: true))
    }

    @Test func displaysHandshakeAndGatewayCompatibilitySeparatelyFromSiteAuthorization() {
        let app = model()
        app.videoStatus = "已连接"
        #expect(app.authorizationText(at: 1).contains("控制会话未建立"))
        app.armControl()
        #expect(app.latestCommandDetail == "请选择可用网关")
        app.applyServerMessageForTesting(ControlServerMessage(type: "helloAck", accepted: true, message: "",
            sessionID: "current", snapshot: nil, commandID: nil))
        #expect(app.hasControlSession)
        #expect(app.authorizationText(at: 1).contains("核对 Mac 软件版本"))
        #expect(!app.isSessionArmed)
        app.controlConnectionDidDisconnect()
        #expect(!app.hasControlSession)
    }

    @Test func reconnectSnapshotNeverAutomaticallyArmsControl() {
        let app = model()
        let snapshot = GatewaySnapshot(
            gatewayName: "test", gatewayStatus: "运行中", videoStatus: "", siteStatus: "",
            videoPort: 8800, controlPort: 8801, videoClientCount: 1, controlClientCount: 1,
            lockState: "已授权", devices: [], contentSources: [], defaultSourceIDs: []
        )
        app.controlConnectionDidDisconnect()
        app.applyServerMessageForTesting(ControlServerMessage(
            type: "helloAck", accepted: true, message: "connected", sessionID: "new",
            snapshot: snapshot, commandID: nil
        ))
        #expect(!app.isSessionArmed)
        #expect(app.latestCommandID == nil)
        app.applyServerMessageForTesting(ControlServerMessage(
            type: "status", accepted: true, message: "heartbeat", sessionID: "new",
            snapshot: snapshot, commandID: nil
        ))
        #expect(!app.isSessionArmed)
    }

    @Test func disconnectionClearsPendingCommandAndUnlockPrompt() {
        let app = model()
        app.recordCommandSentForTesting(commandID: "stale-command", action: "moveForward")
        app.requestControlAction(.moveForward)
        var grant = GatewaySnapshot(gatewayName: "test", gatewayStatus: "", videoStatus: "", siteStatus: "",
                                    videoPort: 8800, controlPort: 8801, videoClientCount: 0, controlClientCount: 1,
                                    lockState: "已授权", devices: [], contentSources: [], defaultSourceIDs: [])
        grant.controlStateRevision = 1
        grant.leaseMode = "trial30s"
        grant.plcControlSource = "remote"
        grant.headsetLocked = false
        grant.leaseStatus = "active"
        grant.leaseRemainingMs = 30_000
        app.applyServerMessageForTesting(ControlServerMessage(type: "status", accepted: true, message: "heartbeat",
            sessionID: "session", snapshot: grant, commandID: nil, controlLeaseID: "grant"))
        #expect(app.isSessionArmed)
        app.controlConnectionDidDisconnect()
        #expect(!app.isSessionArmed)
        #expect(!app.shouldShowUnlockPrompt)
        #expect(app.pendingUnlockActionTitle == nil)
        #expect(app.latestCommandID == nil)
        app.applyServerMessageForTesting(ControlServerMessage(
            type: "commandResult", accepted: true, message: "old result", sessionID: "old",
            snapshot: nil, commandID: "stale-command"
        ))
        #expect(app.latestCommandPhaseText == "控制连接已断开")
    }

    @Test func commandRTTUsesLocalClockDespiteGatewayClockSkew() async throws {
        let app = model()
        app.recordCommandSentForTesting(commandID: "clock-skew", action: "moveForward")
        try await Task.sleep(for: .milliseconds(20))
        app.applyServerMessageForTesting(ControlServerMessage(
            type: "commandResult", accepted: true, message: "done", sessionID: "s",
            snapshot: nil, commandID: "clock-skew", resultSendTimestamp: Date().timeIntervalSince1970 + 86_400
        ))
        #expect(app.latestCommandRoundTripMs >= 10)
        #expect(app.latestCommandRoundTripMs < 2_000)
    }

    @Test func retryDelayIsBoundedAndExponential() {
        #expect(ControlClient.retryDelay(attempt: 0) == 0.5)
        #expect(ControlClient.retryDelay(attempt: 1) == 1)
        #expect(ControlClient.retryDelay(attempt: 2) == 2)
        #expect(ControlClient.retryDelay(attempt: 20) == 8)
    }

    @Test func videoReconnectRequiresFreshConfigurationAndKeyframe() throws {
        let client = VideoStreamClient()
        var sequences: [UInt64] = []
        client.onFrame = { sequences.append($0.sequence) }
        let configuration = VideoConfiguration(codec: "h264", width: 1280, height: 720,
            targetFPS: 20, bitrate: 2_000_000, nalUnitHeaderLength: 4, parameterSets: [], streamName: "test")
        let encoded = try JSONEncoder().encode(configuration)
        let text = String(decoding: encoded, as: UTF8.self)
        func frame(_ sequence: UInt64, keyframe: Bool) throws -> URLSessionWebSocketTask.Message {
            let header = VideoFrameHeader(type: "frame", sequence: sequence, timestamp: 0,
                width: 1280, height: 720, codec: "h264", isKeyframe: keyframe)
            var data = try JSONEncoder().encode(header)
            data.append(0x0A)
            data.append(contentsOf: [0, 0, 0, 1, 0x65])
            return .data(data)
        }
        client.applyMessageForTesting(try frame(1, keyframe: true))
        #expect(sequences.isEmpty)
        client.applyMessageForTesting(.string(text))
        client.applyMessageForTesting(try frame(2, keyframe: false))
        #expect(sequences.isEmpty)
        client.applyMessageForTesting(try frame(3, keyframe: true))
        client.applyMessageForTesting(try frame(4, keyframe: false))
        #expect(sequences == [3, 4])
        client.disconnect()
        client.applyMessageForTesting(try frame(5, keyframe: true))
        #expect(sequences == [3, 4])
        client.applyMessageForTesting(.string(text))
        client.applyMessageForTesting(try frame(6, keyframe: false))
        client.applyMessageForTesting(try frame(7, keyframe: true))
        #expect(sequences == [3, 4, 7])
    }
}
