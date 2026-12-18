import Foundation
import Testing
@testable import tsjy

@MainActor
struct RemoteSessionSafetyTests {
    @Test func remoteVideoProfilePreservesPanoramaRatioAtLowerBitrate() {
        let profile = VideoQualityMode.remoteSmooth
        #expect(profile.outputWidth == profile.outputHeight * 2)
        #expect(profile.targetBitrate < VideoQualityMode.fullHD.targetBitrate)
        #expect(profile.targetFPS == 20)
        #expect(VideoQualityMode.matchingOutputDimensions(width: 1280, height: 640) == profile)
    }
    @Test func missingHeartbeatExpiresOnceAndLateHeartbeatCannotReviveSession() {
        var time: TimeInterval = 100
        let manager = ControlSafetyManager(monotonicNow: { time })
        let session = manager.register(clientID: "remote")
        #expect(manager.arm(sessionID: session.sessionID).accepted)
        var expiredIDs: [String] = []
        manager.onSessionExpired = { expiredIDs.append($0.sessionID) }
        time = 106
        manager.expireIfNeeded()
        manager.expireIfNeeded()
        manager.heartbeat(sessionID: session.sessionID)
        #expect(manager.activeSessionID == nil)
        #expect(expiredIDs == [session.sessionID])
        #expect(!manager.arm(sessionID: session.sessionID).accepted)
    }

    @Test func invalidationCannotRemoveAnotherControllersSession() {
        let manager = ControlSafetyManager()
        let local = manager.register(clientID: "local")
        #expect(!manager.invalidate(sessionID: "old-remote"))
        #expect(manager.activeSessionID == local.sessionID)
        #expect(manager.invalidate(sessionID: local.sessionID))
        let reconnected = manager.register(clientID: "local")
        #expect(reconnected.sessionID != local.sessionID)
        #expect(!reconnected.isArmed)
    }

    @Test func emergencyStopSurvivesDisconnectAndRequiresExplicitRelease() {
        let manager = ControlSafetyManager()
        let old = manager.register(clientID: "remote")
        manager.forceEmergencyStop(reason: "test")
        _ = manager.invalidate(sessionID: old.sessionID)
        let restored = manager.register(clientID: "remote")
        #expect(restored.emergencyStopped)
        #expect(!manager.arm(sessionID: restored.sessionID).accepted)
        #expect(manager.releaseEmergencyStop(sessionID: restored.sessionID).accepted)
    }

    private func request(_ action: String, _ authority: FieldLeaseAuthority) -> ControlClientMessage {
        var message = ControlClientMessage(type: "command", clientID: "lab", sessionID: "session", commandID: UUID().uuidString,
            deviceID: "assembler", action: action, parameters: nil, reason: nil, controlLeaseID: authority.lease?.leaseId)
        message.visualHardLost = false
        return message
    }

    @Test func absoluteDeadlineAndHeartbeatTimeoutNeverRenew() {
        var now: UInt64 = 1
        let authority = FieldLeaseAuthority(now: { now })
        authority.grant(sessionID: "session", scope: [.stopTravel], trial30s: true)
        for _ in 0..<60 {
            now += 500_000_000
            authority.heartbeat(sessionID: "session", hardLost: false)
        }
        let expired = authority.decide(request("stopTravel", authority), sessionAllowed: true) { _, _ in true }
        #expect(expired.rejection == "ERR_LEASE_EXPIRED")
        authority.grant(sessionID: "session", scope: [.stopTravel])
        now += 5_000_000_001
        authority.heartbeat(sessionID: "session", hardLost: false)
        #expect(authority.status == "heartbeat_timeout")
        #expect(authority.decide(request("stopTravel", authority), sessionAllowed: true) { _, _ in true }.rejection == "ERR_HEARTBEAT_TIMEOUT")
    }

    private func report(_ server: ModbusTCPServer, offset: Int, words: [UInt16]) {
        let n = words.count
        var frame: [UInt8] = [0, 1, 0, 0, 0, UInt8(7 + 2 * n), 1, 16, 0, UInt8(offset), 0, UInt8(n), UInt8(2 * n)]
        for word in words { frame += [UInt8(word >> 8), UInt8(truncatingIfNeeded: word)] }
        #expect(server.handleModbusRequest(data: Data(frame))?.count == 12)
    }

    private func consumeNeutral(_ server: ModbusTCPServer) {
        let read = Data([0,2,0,0,0,6,1,3,0,14,0,2])
        #expect(server.handleModbusRequest(data: read)?.suffix(4) == Data([0,0,0,0]))
        report(server, offset: 100, words: [1, 1, 1, 0, 0])
    }

    private func permit(_ server: ModbusTCPServer, _ authority: FieldLeaseAuthority,
                        scope: Set<PLCAction> = Set(PLCAction.allCases)) -> Bool {
        report(server, offset: 120, words: [0, 0])
        consumeNeutral(server)
        return server.grantFieldControl(authority: authority, sessionID: "session", scope: scope)
    }

    @Test func hardLossScopePermissionAndRevocationPreservePumpAndReleaseMotion() {
        let authority = FieldLeaseAuthority()
        let server = ModbusTCPServer(port: 0, registerCount: 200, listen: false)
        #expect(permit(server, authority, scope: [.moveForward, .stopTravel]))
        server.setRegister(address: 12, value: 1)
        func submit(_ action: String) -> GateDecision {
            server.commitRemote(request(action, authority), authority: authority, sessionAllowed: true)
        }
        #expect(submit("rotateClockwise").rejection == "ERR_OUT_OF_SCOPE")
        authority.heartbeat(sessionID: "session", hardLost: true)
        #expect(submit("moveForward").rejection == "ERR_VISUAL_HARD_LOST")
        #expect(submit("stopTravel").accepted)
        authority.directSightOverride = true
        #expect(submit("moveForward").accepted)
        authority.fieldPermission = false
        let refused = request("stopTravel", authority)
        #expect(server.commitRemote(refused, authority: authority, sessionAllowed: true).rejection == "ERR_PERM_FALSE")
        authority.fieldPermission = true
        #expect(server.commitRemote(refused, authority: authority, sessionAllowed: true).rejection == "ERR_REQUEST_ID")
        server.revokeFieldControl(authority: authority, reason: "Mac 已锁定")
        #expect(submit("stopTravel").rejection == "ERR_LEASE_REVOKED")
        #expect(server.getRegister(address: 14) == 0)
        #expect(!submit("moveForward").accepted)
        authority.fieldPermission = true
        #expect(permit(server, authority))
        #expect(submit("setUnknown").rejection == "ERR_UNMAPPED_C2")
        #expect(authority.status == "revoked")
        authority.sessionChanged()
        #expect(authority.lease == nil)
        #expect(!authority.directSightOverride)
    }

    @Test func repeatedHeartbeatKeepsContinuousGrantBeyondThirtySeconds() {
        var stamp: UInt64 = 1
        let authority = FieldLeaseAuthority(now: { stamp })
        let server = ModbusTCPServer(port: 0, registerCount: 200, listen: false, now: { stamp })
        #expect(permit(server, authority))
        let original = authority.lease?.leaseId
        for _ in 0..<120 {
            stamp += 500_000_000
            report(server, offset: 100, words: [9, 1, 1, 0, 0])
            report(server, offset: 120, words: [0, 0])
            authority.heartbeat(sessionID: "session", hardLost: false)
            server.refreshFieldLease(authority: authority)
        }
        #expect(authority.lease?.leaseId == original)
        #expect(authority.lease?.isContinuous == true)
        #expect(authority.status == "active")
    }

    @Test func localTakeoverAndQuickHandbackFenceQueuedCommandsThroughRegrant() {
        let authority = FieldLeaseAuthority()
        let bank = ModbusTCPServer(port: 0, registerCount: 200, listen: false)
        #expect(permit(bank, authority))
        authority.heartbeat(sessionID: "session", hardLost: false)
        bank.setRegister(address: 10, value: 1)
        bank.setRegister(address: 12, value: 1)
        bank.setRegister(address: 13, value: 1)
        bank.setRegister(address: 18, value: 77)
        let old = request("moveForward", authority)
        #expect(bank.commitRemote(old, authority: authority, sessionAllowed: true).accepted)
        // A single FC23 reports an entire acquisition/release between scans and reads the
        // six command words back. Its own reply must already contain the stopped travel.
        let exchange = Data([0,9,0,0,0,15,1,23,0,10,0,6,0,120,0,2,4,0,0,0,1])
        #expect(bank.handleModbusRequest(data: exchange)?.suffix(12) == Data([0,1,0,0,0,1,0,1,0,0,0,0]))
        #expect(bank.getRegister(address: 18) == 77)
        #expect(!bank.commitRemote(old, authority: authority, sessionAllowed: true).accepted)
        #expect(authority.status == "revoked")
        report(bank, offset: 120, words: [1, 2])
        #expect(!bank.grantFieldControl(authority: authority, sessionID: "session", scope: [.moveForward]))
        report(bank, offset: 120, words: [0, 2])
        #expect(bank.plcControlSource == "awaitingNeutral")
        #expect(!bank.grantFieldControl(authority: authority, sessionID: "session", scope: [.moveForward]))
        consumeNeutral(bank)
        #expect(!bank.setHeadsetLocked(false, message: old, authority: authority).accepted)
        #expect(bank.grantFieldControl(authority: authority, sessionID: "session", scope: [.moveForward]))
        #expect(authority.lease?.leaseId != old.controlLeaseID)
        #expect(!bank.commitRemote(old, authority: authority, sessionAllowed: true).accepted)
        #expect(bank.getRegister(address: 14) == 0)
    }

    @Test func headsetLockRotatesCredentialAndOnlyMacCanRestoreFieldRevocation() {
        let authority = FieldLeaseAuthority()
        let bank = ModbusTCPServer(port: 0, registerCount: 200, listen: false)
        #expect(permit(bank, authority))
        authority.heartbeat(sessionID: "session", hardLost: false)
        bank.setRegister(address: 12, value: 1)
        let delayed = request("moveForward", authority)
        #expect(bank.commitRemote(request("rotateClockwise", authority), authority: authority, sessionAllowed: true).accepted)
        let lock = bank.setHeadsetLocked(true, message: request("lock", authority), authority: authority)
        #expect(lock.accepted && lock.writes.map(\.address) == [15])
        #expect(authority.status == "active")
        #expect(!bank.commitRemote(delayed, authority: authority, sessionAllowed: true).accepted)
        #expect(!bank.setHeadsetLocked(false, message: delayed, authority: authority).accepted)
        #expect(bank.setHeadsetLocked(false, message: request("unlock", authority), authority: authority).accepted)
        #expect(!bank.commitRemote(delayed, authority: authority, sessionAllowed: true).accepted)
        #expect(bank.getRegister(address: 15) == 0)
        bank.revokeFieldControl(authority: authority, reason: "Mac 锁定")
        #expect(!bank.setHeadsetLocked(false, message: request("unlock", authority), authority: authority).accepted)
    }

    @Test func staleFaultOrSourceReportCannotBeHiddenByLateReplacement() {
        var stamp: UInt64 = 1
        let authority = FieldLeaseAuthority(now: { stamp })
        let bank = ModbusTCPServer(port: 0, registerCount: 200, listen: false, now: { stamp })
        report(bank, offset: 100, words: [1, 1, 1])
        report(bank, offset: 120, words: [0, 0])
        #expect(!bank.grantFieldControl(authority: authority, sessionID: "session", scope: [.stopTravel]))
        #expect(permit(bank, authority))
        stamp += 900_000_000
        report(bank, offset: 120, words: [0, 0])
        report(bank, offset: 100, words: [2, 1, 1])
        stamp += 200_000_000
        report(bank, offset: 103, words: [0, 0])
        bank.refreshFieldLease(authority: authority)
        #expect(authority.status == "revoked")
        #expect(permit(bank, authority))
        stamp += 1_000_000_001
        report(bank, offset: 120, words: [0, 0])
        report(bank, offset: 100, words: [3, 1, 1, 0, 0])
        bank.refreshFieldLease(authority: authority)
        #expect(authority.status == "revoked")
        #expect(permit(bank, authority))
        let partial = Data([0,1,0,0,0,6,1,6,0,120,0,1])
        #expect(bank.handleModbusRequest(data: partial)?.suffix(2) == Data([0x86, 2]))
        bank.refreshFieldLease(authority: authority)
        #expect(authority.status == "revoked")
    }

    @Test func noFurtherTrafficStillNeutralizesMotionOnSourceTimeout() async throws {
        let bank = ModbusTCPServer(port: 0, registerCount: 200, listen: false)
        let authority = FieldLeaseAuthority()
        #expect(permit(bank, authority))
        authority.heartbeat(sessionID: "session", hardLost: false)
        bank.setRegister(address: 10, value: 1)
        bank.setRegister(address: 12, value: 1)
        #expect(bank.commitRemote(request("moveForward", authority), authority: authority, sessionAllowed: true).accepted)
        try await Task.sleep(for: .milliseconds(1300))
        // getRegister reads memory without driving the watchdog.
        #expect(bank.getRegister(address: 14) == 0)
        #expect(bank.getRegister(address: 10) == 1)
        #expect(bank.getRegister(address: 12) == 1)
        bank.refreshFieldLease(authority: authority)
        #expect(authority.status == "revoked")
    }

    @Test func counterMustAdvanceWhenLocalTakesOverAndMayWrapAt65535() {
        let bank = ModbusTCPServer(port: 0, registerCount: 200, listen: false)
        let authority = FieldLeaseAuthority()
        report(bank, offset: 100, words: [1, 1, 1, 0, 0])
        report(bank, offset: 120, words: [0, 65_535])
        consumeNeutral(bank)
        #expect(bank.grantFieldControl(authority: authority, sessionID: "session", scope: [.stopTravel]))
        report(bank, offset: 120, words: [1, 65_535])
        report(bank, offset: 120, words: [0, 65_535])
        #expect(!bank.grantFieldControl(authority: authority, sessionID: "session", scope: [.stopTravel]))
        report(bank, offset: 120, words: [1, 0])
        #expect(bank.plcControlSource == "local")
        report(bank, offset: 120, words: [0, 0])
        consumeNeutral(bank)
        #expect(bank.grantFieldControl(authority: authority, sessionID: "session", scope: [.stopTravel]))
    }

    @Test func grantNeedsBothNeutralAxesAndSubsequentCompletePLCScan() {
        let authority = FieldLeaseAuthority()
        let bank = ModbusTCPServer(port: 0, registerCount: 200, listen: false)
        func grant() -> Bool {
            bank.grantFieldControl(authority: authority, sessionID: "session", scope: [.moveForward])
        }
        report(bank, offset: 120, words: [0, 3])
        report(bank, offset: 100, words: [1, 1, 1, 0, 0])
        #expect(!grant())
        let onlyTravel = Data([0,1,0,0,0,6,1,3,0,14,0,1])
        _ = bank.handleModbusRequest(data: onlyTravel)
        report(bank, offset: 100, words: [2, 1, 1, 0, 0])
        #expect(!grant())
        let bothAxes = Data([0,1,0,0,0,6,1,3,0,10,0,6])
        _ = bank.handleModbusRequest(data: bothAxes)
        #expect(!grant())
        report(bank, offset: 100, words: [3, 1, 1, 0])
        #expect(!grant())
        report(bank, offset: 104, words: [0])
        #expect(grant())
        // A new takeover between the neutral read and feedback invalidates that read.
        report(bank, offset: 120, words: [1, 4])
        report(bank, offset: 120, words: [0, 4])
        _ = bank.handleModbusRequest(data: bothAxes)
        report(bank, offset: 120, words: [0, 5])
        report(bank, offset: 100, words: [4, 1, 1, 0, 0])
        #expect(!grant())
        consumeNeutral(bank)
        #expect(grant())
    }

    @Test func fullRequestWindowKeepsFieldGrantAndFencesOldIDs() {
        let bank = ModbusTCPServer(port: 0, registerCount: 200, listen: false)
        let authority = FieldLeaseAuthority(requestWindowSize: 2)
        #expect(permit(bank, authority))
        authority.heartbeat(sessionID: "session", hardLost: false)
        bank.setRegister(address: 12, value: 1)
        let old = request("moveForward", authority)
        #expect(bank.commitRemote(old, authority: authority, sessionAllowed: true).accepted)
        #expect(bank.commitRemote(request("moveForward", authority), authority: authority, sessionAllowed: true).accepted)
        #expect(!bank.commitRemote(old, authority: authority, sessionAllowed: true).accepted)
        #expect(authority.status == "active")
        #expect(authority.lease?.leaseId != old.controlLeaseID)
        #expect(bank.getRegister(address: 14) == 0)
        #expect(bank.commitRemote(request("moveForward", authority), authority: authority, sessionAllowed: true).accepted)
    }

    @Test func benchmarkTenThousandCompleteCommandGates() {
        let authority = FieldLeaseAuthority()
        let server = ModbusTCPServer(port: 0, registerCount: 200, listen: false)
        #expect(permit(server, authority))
        authority.heartbeat(sessionID: "session", hardLost: false)
        let report = Data([0,1,0,0,0,17,1,16,0,100,0,5,10,0,1,0,1,0,1,0,0,0,0])
        _ = server.handleModbusRequest(data: report)
        server.setRegister(address: 12, value: 1)
        var samples: [Double] = []
        samples.reserveCapacity(10_000)
        for index in 0..<10_000 {
            if index.isMultiple(of: 1000) {
                _ = server.handleModbusRequest(data: report)
                self.report(server, offset: 120, words: [0, 0])
                authority.heartbeat(sessionID: "session", hardLost: false)
            }
            let sample = server.commitRemote(request("moveForward", authority), authority: authority, sessionAllowed: true)
            if sample.accepted { samples.append(sample.gateCheckUs) }
        }
        #expect(samples.count == 10_000)
        guard samples.count == 10_000 else { return }
        samples.sort()
        let mean = samples.reduce(0, +) / Double(samples.count)
        print(String(format: "S6_GATE_BENCH n=10000 unit=us mean=%.2f median=%.2f p95=%.2f p99=%.2f max=%.2f",
                     mean, (samples[4999] + samples[5000]) / 2, samples[9499], samples[9899], samples[9999]))
    }
}
