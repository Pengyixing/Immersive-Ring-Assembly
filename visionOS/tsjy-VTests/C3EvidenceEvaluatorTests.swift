import Foundation
import Testing
@testable import tsjy_V

@MainActor
struct C3EvidenceEvaluatorTests {
    private func snapshot(sequence: UInt64? = nil, age: Double? = nil, running: UInt16? = nil) -> GatewaySnapshot {
        var snapshot = GatewaySnapshot(gatewayName: "Mac", gatewayStatus: "", videoStatus: "", siteStatus: "",
                                       videoPort: 8800, controlPort: 8801, videoClientCount: 1, controlClientCount: 1,
                                       lockState: "", devices: [], contentSources: [], defaultSourceIDs: [])
        snapshot.plcReportSequence = sequence
        snapshot.plcReportAgeMs = age
        snapshot.plcHeartbeat = 123
        snapshot.plcRunning = running
        snapshot.plcVacuum = 0
        return snapshot
    }

    private func receipt(for word: UInt16) -> ControlServerMessage {
        var receipt = ControlServerMessage(type: "commandResult", accepted: true, message: "ok", sessionID: "s",
                                           snapshot: nil, commandID: "cmd", registerWriteTimestamp: 1_811_000)
        receipt.writtenRegister = 40015
        receipt.writtenValue = word
        return receipt
    }

    @Test func missingSourcesNeverEstablishAClaim() {
        var writes = GatewayWriteShadow()
        var plc = PLCStatusShadow()
        var acceptedWithoutWrite = receipt(for: 1)
        acceptedWithoutWrite.registerWriteTimestamp = nil
        writes.receive(acceptedWithoutWrite)
        plc.receive(snapshot(), now: 10)
        #expect(writes.lastWrite == nil)
        #expect(plc.claim(at: 10) == .awaiting)
        #expect(DirectionEvidence.english == "Travel direction: unconfirmed")
    }

    @Test(arguments: [UInt16(0), UInt16(1), UInt16(2)])
    func sharedBitCannotConfirmForwardReverseOrStopped(_ word: UInt16) {
        var writes = GatewayWriteShadow()
        var plc = PLCStatusShadow()
        writes.receive(receipt(for: word))
        #expect(writes.lastWrite?.register == 40015)
        #expect(writes.lastWrite?.value == word)
        #expect(writes.lastWrite?.gatewayTimestamp == 1_811_000)
        #expect(plc.claim(at: 10) == .awaiting)
        plc.receive(snapshot(sequence: 1, age: 0, running: 1), now: 10)
        #expect(plc.claim(at: 10) == .running)
        #expect(DirectionEvidence.english == "Travel direction: unconfirmed")
    }

    @Test func repeatedOrReorderedSnapshotsNeverRefreshThePLCReport() {
        var plc = PLCStatusShadow()
        plc.receive(snapshot(sequence: 8, age: 250, running: 1), now: 0)
        plc.receive(snapshot(sequence: 8, age: 0, running: 1), now: 0.5)
        plc.receive(snapshot(sequence: 7, age: 0, running: 0), now: 0.75)
        #expect(plc.claim(at: 0.75) == .running)
        #expect(plc.claim(at: 0.751) == .stale)
        plc.receive(snapshot(sequence: 9, age: 1250, running: 0), now: 1)
        #expect(plc.claim(at: 1) == .stale)
        plc.receive(snapshot(sequence: 10, age: 0, running: 0), now: 2)
        #expect(plc.claim(at: 2) == .word(0))
    }

    @Test func newRegisterBankClearsPriorStateAndAcceptsRestartedSequence() {
        var plc = PLCStatusShadow()
        var old = snapshot(sequence: 9_000, age: 0, running: 1)
        old.plcReportSourceID = "first-bank"
        plc.receive(old, now: 0)
        var reset = snapshot()
        reset.plcReportSourceID = "second-bank"
        plc.receive(reset, now: 0.1)
        #expect(plc.claim(at: 0.1) == .awaiting)
        var next = snapshot(sequence: 1, age: 0, running: 0)
        next.plcReportSourceID = "second-bank"
        plc.receive(next, now: 0.2)
        #expect(plc.claim(at: 0.2) == .word(0))
        plc.receive(snapshot(), now: 0.3)
        #expect(plc.claim(at: 0.3) == .awaiting)
    }

    @Test func rejectedWritePreservesLastConfirmedRegisterAndCannotUpdatePLC() {
        var writes = GatewayWriteShadow()
        writes.receive(receipt(for: 2))
        var denied = receipt(for: 1)
        denied.accepted = false
        denied.message = "ERR_LEASE_REVOKED"
        writes.receive(denied)
        #expect(writes.rejection == "ERR_LEASE_REVOKED")
        #expect(writes.lastWrite?.value == 2)
        #expect(PLCStatusShadow().claim(at: 1) == .awaiting)
    }

    private func grant(_ revision: UInt64, token: String?, locked: Bool = false, status: String = "active",
                       source: String = "remote", trial: Bool = false, id: String? = nil) -> ControlServerMessage {
        var state = snapshot()
        state.controlStateRevision = revision
        state.leaseStatus = status
        state.leaseMode = trial ? "trial30s" : "continuous"
        state.leaseRemainingMs = trial ? 30_000 : nil
        state.headsetLocked = locked
        state.plcControlSource = source
        return ControlServerMessage(type: id == nil ? "status" : "headsetLockResult", accepted: true,
                                   message: "", sessionID: "s", snapshot: state, commandID: id, controlLeaseID: token)
    }

    @Test func heartbeatCannotExtendDeadlineOrReactivateARevokedRevision() {
        var lease = LeaseEvidence()
        lease.receive(grant(1, token: nil, trial: true), now: 1)
        #expect(lease.displayStatus(at: 1) == "none")
        lease.receive(grant(1, token: "a", trial: true), now: 1)
        lease.receive(grant(1, token: "a", trial: true), now: 20)
        #expect(lease.remaining(at: 30) == 1)
        #expect(lease.displayStatus(at: 31) == "expired")
        lease.receive(grant(2, token: nil, status: "revoked", trial: true), now: 32)
        #expect(lease.displayStatus(at: 32) == "revoked")
        lease.receive(grant(1, token: "a", trial: true), now: 33)
        #expect(!lease.canOperate(at: 33))
        lease.receive(grant(3, token: "b", trial: true), now: 34)
        #expect(lease.canOperate(at: 34))
    }

    @Test func continuousGrantSelfLockAndUnlockRequireMatchingAcknowledgementAndRotatedToken() {
        var lease = LeaseEvidence()
        lease.receive(grant(1, token: "grant"), now: 0)
        #expect(lease.canOperate(at: 3600))
        let submittedRed = lease.beginHeadsetChange(locked: true, commandID: "red", now: 3600)
        #expect(submittedRed)
        #expect(!lease.canOperate(at: 3600))
        lease.receive(grant(2, token: "locked", locked: true, id: "red"), now: 3601)
        #expect(lease.canRequestUnlock(at: 3601))
        let submittedBlue = lease.beginHeadsetChange(locked: false, commandID: "blue", now: 3601)
        #expect(submittedBlue)
        lease.receive(grant(3, token: "unlocked"), now: 3601.1)
        #expect(!lease.canOperate(at: 3601.1))
        lease.receive(grant(3, token: "unlocked", id: "wrong"), now: 3601.2)
        #expect(!lease.canOperate(at: 3601.2))
        lease.receive(grant(3, token: "unlocked", id: "blue"), now: 3601.3)
        #expect(lease.canOperate(at: 3601.3))
    }

    @Test func siteTakeoverBeatsPendingUnlockAndDelayedGrant() {
        var lease = LeaseEvidence()
        lease.receive(grant(8, token: "locked", locked: true), now: 1)
        let submittedBlue = lease.beginHeadsetChange(locked: false, commandID: "blue", now: 1)
        #expect(submittedBlue)
        lease.receive(grant(10, token: nil, status: "revoked", source: "local"), now: 2)
        lease.receive(grant(9, token: "unlocked", id: "blue"), now: 3)
        #expect(lease.plcControlSource == "local")
        #expect(!lease.canRequestUnlock(at: 3))
        var otherSession = grant(42, token: "different-headset")
        otherSession.sessionID = "other"
        lease.receive(otherSession, now: 3.5)
        #expect(!lease.canOperate(at: 3.5))
        lease.receive(grant(11, token: nil, status: "revoked"), now: 4)
        #expect(!lease.canOperate(at: 4))
        var observer = grant(12, token: "not-for-this-client")
        observer.type = "commandResult"
        lease.receive(observer, now: 5)
        #expect(!lease.canOperate(at: 5))
        lease.receive(grant(12, token: "new-site-grant"), now: 6)
        #expect(lease.canOperate(at: 6))
    }

    @Test func handheldReleaseAwaitsNeutralAndFreshFeedbackBeforeAnyNewMacGrant() {
        let model = AppModel()
        model.applyServerMessageForTesting(ControlServerMessage(type: "helloAck", accepted: true, message: "",
            sessionID: "s", snapshot: nil, commandID: nil))
        model.applyServerMessageForTesting(grant(1, token: "old-grant"))
        model.applyServerMessageForTesting(grant(2, token: nil, status: "revoked", source: "local"))
        model.applyServerMessageForTesting(grant(2, token: "old-grant", source: "awaitingNeutral"))
        #expect(model.authorizationText(at: 2).contains("等待 PLC 回读运动零指令"))
        #expect(!model.canUnlockHeadset)
        #expect(!model.isSessionArmed)
        model.applyServerMessageForTesting(grant(2, token: nil, status: "revoked"))
        #expect(!model.isSessionArmed)
        model.applyServerMessageForTesting(grant(3, token: "new-site-grant"))
        #expect(model.isSessionArmed)
    }

    @Test func redDuringUnlockFencesBothQueuedAndNewMotionUntilRelocked() {
        var lease = LeaseEvidence()
        lease.receive(grant(1, token: "a", locked: true), now: 1)
        let submittedBlue = lease.beginHeadsetChange(locked: false, commandID: "blue", now: 1)
        #expect(submittedBlue)
        let submittedRed = lease.beginHeadsetChange(locked: true, commandID: "red", now: 1.1)
        #expect(!submittedRed)
        lease.receive(grant(2, token: "b", id: "blue"), now: 2)
        #expect(lease.needsRelock)
        #expect(!lease.canOperate(at: 2))
        let submittedRedAgain = lease.beginHeadsetChange(locked: true, commandID: "red-again", now: 2)
        #expect(submittedRedAgain)
        lease.receive(grant(3, token: "c", locked: true, id: "red-again"), now: 3)
        #expect(!lease.needsRelock)
        #expect(lease.canRequestUnlock(at: 3))
    }

    @Test func lostUnlockAcknowledgementLeavesControlsLocallyBlocked() {
        var lease = LeaseEvidence()
        lease.receive(grant(1, token: "a", locked: true), now: 0)
        let submittedBlue = lease.beginHeadsetChange(locked: false, commandID: "blue", now: 1)
        #expect(submittedBlue)
        lease.receive(grant(2, token: "b"), now: 5)
        #expect(!lease.waitingForLockReply)
        #expect(!lease.canOperate(at: 5))
        #expect(lease.canRequestLock(at: 5))
    }

    @Test func hardLossAndSoftFrameAgeUseSeparateClaims() {
        let healthy = VisualFrameEvidence(hardLost: false, frameAgeMs: 250)
        #expect(!healthy.softDegraded)
        #expect(VisualFrameEvidence(hardLost: false, frameAgeMs: 251).softDegraded)
        #expect(VisualFrameEvidence(hardLost: false, frameAgeMs: nil).softDegraded)
        #expect(VisualFrameEvidence(hardLost: false, frameAgeMs: 10, seamWarning: true).softDegraded)
        let lost = VisualFrameEvidence(hardLost: true, frameAgeMs: 100)
        #expect(lost.validAge == nil)
        #expect(!lost.softDegraded)
    }
}
