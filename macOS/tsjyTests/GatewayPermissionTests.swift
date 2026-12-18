import Foundation
import Testing
@testable import tsjy

@MainActor
struct GatewayPermissionTests {
    @Test func grantNeedsConnectedHeadsetAndDefaultsToContinuous() {
        let model = AppModel(prepareServices: false)
        #expect(!model.comparison30s)
        model.grantFieldLease()
        #expect(model.fieldGrantNotice == "请先连接需要准许的 Vision Pro")
        #expect(model.latestSnapshot.leaseStatus != "active")
    }

    @Test func softwareStopFencesQueuedAndLockedMacRequestsUntilFreshInput() async throws {
        let model = AppModel(prepareServices: false)
        model.executeLocalSiteCommand(deviceID: "assembler", action: "moveForward")
        model.sendMockEmergencyStop()
        #expect(model.latestSnapshot.softwareStopLatched == true)
        model.executeLocalSiteCommand(deviceID: "assembler", action: "moveForward")
        model.releaseEmergencyStop()
        #expect(model.latestSnapshot.softwareStopLatched == false)
        #expect(model.latestSnapshot.leaseStatus != "active")

        func travelWord() -> Double? {
            model.latestSnapshot.devices.first { $0.id == "assembler" }?.properties?["travelDirectionAN1"]
        }
        func blockedCount() -> Int {
            model.logEntries.filter { $0.message.contains("软件紧急停止已拦截这次 Mac 操作") }.count
        }
        for _ in 0..<100 where blockedCount() < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(blockedCount() == 2)
        #expect(travelWord() == 0)
        model.executeLocalSiteCommand(deviceID: "assembler", action: "moveBackward")
        for _ in 0..<100 where travelWord() != 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(travelWord() == 2)
    }
}
