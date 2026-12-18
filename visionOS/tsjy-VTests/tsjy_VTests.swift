//
//  tsjy_VTests.swift
//  tsjy-VTests
//
//

import CoreFoundation
import Foundation
import Testing
@testable import tsjy_V

struct tsjy_VTests {
    @MainActor
    @Test func manualConnectionPreviewText_usesSecureUnifiedIPv6RelayEndpoints() async throws {
        let preferences = UserDefaults(suiteName: "relay-preview-\(UUID().uuidString)")!
        let appModel = AppModel(userDefaults: preferences, credentialAccount: "relay-preview-test")
        appModel.relayServerURL = "wss://[2001:da8:8002:1bd1:c00a:6b69:f681:ea80]"
        appModel.relayRoomID = "site-001"
        appModel.useRelayServer = true

        #expect(appModel.manualConnectionPreviewText.contains("wss://[2001:da8:8002:1bd1:c00a:6b69:f681:ea80]/v1/relay/site-001/video/consumer"))
        #expect(appModel.manualConnectionPreviewText.contains("wss://[2001:da8:8002:1bd1:c00a:6b69:f681:ea80]/v1/relay/site-001/control/consumer"))
    }

    @Test func directWebSocketSessionConfiguration_disablesSystemProxy() async throws {
        let configuration = makeDirectWebSocketSessionConfiguration()
        let proxy = configuration.connectionProxyDictionary as? [AnyHashable: Any]

        #expect(proxy?.isEmpty == true)
    }

    @MainActor
    @Test func assemblerDirectionStateText_uses新的AN枚举语义() async throws {
        let appModel = AppModel()

        #expect(appModel.travelDirectionText(value: 0) == "停止")
        #expect(appModel.travelDirectionText(value: 1) == "前进")
        #expect(appModel.travelDirectionText(value: 2) == "后退")
        #expect(appModel.rotationDirectionText(value: 0) == "停止")
        #expect(appModel.rotationDirectionText(value: 1) == "顺时针")
        #expect(appModel.rotationDirectionText(value: 2) == "逆时针")
    }

    @MainActor
    @Test func commandReceipt_keepsUncorrelatedPLCReportSeparate() async throws {
        let appModel = AppModel()

        appModel.recordCommandSentForTesting(commandID: "cmd-1", action: "moveForward")
        #expect(appModel.latestCommandPhaseText == "命令已发送")

        appModel.applyServerMessageForTesting(
            ControlServerMessage(
                type: "commandResult",
                accepted: true,
                message: "拼装机指令已写入本地 Modbus Server",
                sessionID: "session-1",
                snapshot: nil,
                commandID: "cmd-1"
            )
        )
        #expect(appModel.latestCommandPhaseText == "Mac 已回执")

        appModel.applyServerMessageForTesting(
            ControlServerMessage(
                type: "status",
                accepted: true,
                message: "PLC 已反馈: PLC 写入本地 Modbus 寄存器: 100=9, 101=1",
                sessionID: "session-1",
                snapshot: nil,
                commandID: nil
            )
        )
        #expect(appModel.latestCommandPhaseText == "Mac 已回执")
    }

    @MainActor
    @Test func commandReceipt_includesRoundTripLatencyAfterGatewayAck() async throws {
        let appModel = AppModel()

        appModel.recordCommandSentForTesting(commandID: "cmd-latency", action: "moveForward")
        try await Task.sleep(for: .milliseconds(20))

        appModel.applyServerMessageForTesting(
            ControlServerMessage(
                type: "commandResult",
                accepted: true,
                message: "拼装机指令已写入本地 Modbus Server",
                sessionID: "session-1",
                snapshot: nil,
                commandID: "cmd-latency"
            )
        )

        #expect(appModel.latestCommandPhaseText == "Mac 已回执")
        #expect(appModel.latestCommandDetail.contains("往返"))
        #expect(appModel.latestCommandDetail.contains("ms"))
    }

    @MainActor
    @Test func lockedControlAction_promptsUnlockConfirmation_afterEmergencyStop() async throws {
        let appModel = AppModel()

        appModel.applyServerMessageForTesting(
            ControlServerMessage(
                type: "alarm",
                accepted: true,
                message: "已触发急停",
                sessionID: "session-1",
                snapshot: GatewaySnapshot(
                    gatewayName: "tsjy",
                    gatewayStatus: "运行中",
                    videoStatus: "",
                    siteStatus: "",
                    videoPort: 8800,
                    controlPort: 8801,
                    videoClientCount: 0,
                    controlClientCount: 0,
                    lockState: "未授权",
                    devices: [],
                    contentSources: [],
                    defaultSourceIDs: []
                ),
                commandID: "stop-1"
            )
        )

        appModel.requestControlAction(.moveForward)

        #expect(appModel.shouldShowUnlockPrompt == true)
        #expect(appModel.pendingUnlockActionTitle == "前进")
    }

    @MainActor
    @Test func confirmUnlockRequest_clearsPromptAndRequestsArm() async throws {
        let appModel = AppModel()

        appModel.requestControlAction(.rotateClockwise)
        #expect(appModel.shouldShowUnlockPrompt == true)

        appModel.confirmUnlockPrompt()

        #expect(appModel.shouldShowUnlockPrompt == false)
        #expect(appModel.pendingUnlockActionTitle == nil)
        #expect(appModel.latestCommandDetail == "请选择可用网关")
    }

    @MainActor
    @Test func headsetUnlockWithoutSiteGrantKeepsAllMachineWritesLocked() {
        let appModel = AppModel()
        appModel.setHeadsetLocked(false)
        appModel.stopPump()
        #expect(!appModel.isSessionArmed)
        #expect(appModel.shouldShowUnlockPrompt)
        #expect(appModel.latestCommandID == nil)
    }

    @Test func immersiveWristMenu_staysVisibleDuringReentryGracePeriod() async throws {
        #expect(ImmersiveView.wristMenuVisibility(isUIFixed: false, isWristVisible: false, forceVisible: true) == 1.0)
        #expect(ImmersiveView.wristMenuVisibility(isUIFixed: false, isWristVisible: true, forceVisible: false) == 1.0)
        #expect(ImmersiveView.wristMenuVisibility(isUIFixed: false, isWristVisible: false, forceVisible: false) == 0.0)
        #expect(ImmersiveView.wristMenuVisibility(isUIFixed: true, isWristVisible: false, forceVisible: false) == 1.0)
    }

    @Test func wristMenuActionRail_containsHeadsetLockShortcut() async throws {
        #expect(WristMenuView.actionRailItemIDs.contains("headsetLock"))
    }

    @Test func wristMenuActionRail_containsHeadsetUnlockShortcut() async throws {
        #expect(WristMenuView.actionRailItemIDs.contains("headsetUnlock"))
    }

    @Test func wristMenuActionRail_prioritizesSafetyActions() async throws {
        #expect(WristMenuView.actionRailItemIDs == ["armControl", "headsetLock", "headsetUnlock", "controlWindow", "livePanorama"])
    }

}
