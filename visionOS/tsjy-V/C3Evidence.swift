import Foundation

struct GatewayWriteShadow {
    struct Write {
        let register: Int
        let value: UInt16
        let gatewayTimestamp: TimeInterval
    }

    private(set) var lastWrite: Write?
    private(set) var rejection: String?

    mutating func receive(_ receipt: ControlServerMessage) {
        guard receipt.type == "commandResult", receipt.commandID != nil else { return }
        if !receipt.accepted {
            rejection = receipt.message
            return
        }
        guard let register = receipt.writtenRegister, let value = receipt.writtenValue,
              let time = receipt.registerWriteTimestamp, time.isFinite, time > 0 else { return }
        guard lastWrite.map({ time >= $0.gatewayTimestamp }) ?? true else { return }
        lastWrite = Write(register: register, value: value, gatewayTimestamp: time)
        rejection = nil
    }
}

// The shared running bit cannot disambiguate travel direction, even alongside a command.
enum DirectionEvidence {
    static let english = "Travel direction: unconfirmed"
    static let chinese = "行走方向未确认"
}

struct PLCStatusShadow {
    enum Claim: Equatable { case awaiting, stale, running, word(UInt16) }

    struct Report {
        let sequence: UInt64
        let heartbeat: UInt16
        let running: UInt16
        let vacuum: UInt16
        let receivedUptime: TimeInterval
        let ageAtReceipt: TimeInterval

        func age(at now: TimeInterval) -> TimeInterval {
            ageAtReceipt + max(0, now - receivedUptime)
        }
    }

    private(set) var report: Report?
    private var sourceID: String?

    mutating func receive(_ snapshot: GatewaySnapshot, now: TimeInterval) {
        if sourceID != snapshot.plcReportSourceID {
            sourceID = snapshot.plcReportSourceID
            report = nil
        }
        guard let sequence = snapshot.plcReportSequence, let age = snapshot.plcReportAgeMs,
              age.isFinite, age >= 0, let heartbeat = snapshot.plcHeartbeat,
              let running = snapshot.plcRunning, let vacuum = snapshot.plcVacuum else { return }
        // A repeated WebSocket snapshot does not represent a new Modbus write.
        if let previous = report {
            guard sequence >= previous.sequence else { return }
            if sequence == previous.sequence, age / 1000 <= previous.age(at: now) { return }
        }
        report = Report(sequence: sequence, heartbeat: heartbeat, running: running, vacuum: vacuum,
                        receivedUptime: now, ageAtReceipt: age / 1000)
    }

    func claim(at now: TimeInterval) -> Claim {
        guard let report else { return .awaiting }
        guard isFresh(at: now) else { return .stale }
        return report.running == 1 ? .running : .word(report.running)
    }

    func isFresh(at now: TimeInterval) -> Bool { report.map { $0.age(at: now) <= 1 } ?? false }
}

struct VisualFrameEvidence: Equatable {
    var hardLost: Bool
    var frameAgeMs: Double?
    var seamWarning: Bool = false

    var validAge: Double? {
        guard !hardLost, let frameAgeMs, frameAgeMs.isFinite, frameAgeMs >= 0 else { return nil }
        return frameAgeMs
    }
    var softDegraded: Bool {
        !hardLost && (seamWarning || validAge.map { $0 > 250 } ?? true)
    }
}

struct LeaseEvidence {
    private struct LockRequest {
        let locked: Bool
        let commandID: String
        let previousToken: String
        let revision: UInt64
        let sentAt: TimeInterval
    }

    private(set) var status = "none"
    private(set) var mode: String?
    private(set) var plcControlSource: String?
    private(set) var revokeReason: String?
    private(set) var headsetLocked = true
    private(set) var token: String?
    private(set) var revision: UInt64?
    private var sessionID: String?
    private var invalidRevision: UInt64?
    private var deadline: TimeInterval?
    private var pending: LockRequest?
    private var localHold = false
    private var relockRequested = false

    // The transport has already matched this reply to the live WebSocket session.
    // Only the owner's status and lock replies carry credentials; a broadcast or
    // command receipt can withdraw authority but cannot supply a new bearer.
    @discardableResult
    mutating func receive(_ reply: ControlServerMessage, now: TimeInterval) -> Bool {
        guard let snapshot = reply.snapshot, let incoming = snapshot.controlStateRevision,
              let session = reply.sessionID, !session.isEmpty, sessionID == nil || sessionID == session,
              revision.map({ incoming >= $0 }) ?? true else { return false }
        sessionID = session
        if revision != incoming {
            token = nil
            deadline = nil
        }
        revision = incoming
        status = snapshot.leaseStatus ?? "none"
        mode = snapshot.leaseMode
        plcControlSource = snapshot.plcControlSource
        revokeReason = snapshot.leaseRevokeReason
        guard status == "active", plcControlSource == "remote",
              mode == "continuous" || mode == "trial30s",
              let locked = snapshot.headsetLocked else {
            invalidRevision = incoming
            token = nil
            headsetLocked = true
            pending = nil
            localHold = false
            relockRequested = false
            deadline = nil
            return true
        }
        guard incoming != invalidRevision else { return false }
        headsetLocked = locked
        if reply.accepted, ["status", "headsetLockResult"].contains(reply.type),
           let bearer = reply.controlLeaseID, !bearer.isEmpty {
            token = bearer
        }
        if mode == "trial30s" {
            if let ms = snapshot.leaseRemainingMs, ms.isFinite, ms >= 0 {
                let estimate = now + min(ms, 30_000) / 1000
                deadline = min(deadline ?? estimate, estimate)
            } else {
                deadline = nil
                token = nil
            }
        }
        if let pending {
            if reply.type == "headsetLockResult", reply.commandID == pending.commandID {
                let confirmed = reply.accepted && incoming > pending.revision &&
                    reply.controlLeaseID == token && token != nil &&
                    token != pending.previousToken && locked == pending.locked
                localHold = !confirmed || relockRequested
                self.pending = nil
            } else if now - pending.sentAt >= 3 {
                // A missing acknowledgement never opens the local controls.
                self.pending = nil
                localHold = true
            }
        }
        return true
    }

    func remaining(at now: TimeInterval) -> TimeInterval {
        guard mode == "trial30s" else { return 0 }
        return max(0, (deadline ?? now) - now)
    }

    func displayStatus(at now: TimeInterval) -> String {
        guard status == "active" else { return status }
        guard token != nil, plcControlSource == "remote" else { return "none" }
        if mode == "continuous" { return "active" }
        guard deadline != nil else { return "none" }
        return remaining(at: now) > 0 ? "active" : "expired"
    }

    var pendingCommandID: String? { pending?.commandID }
    var waitingForLockReply: Bool { pending != nil }
    var locallyLocked: Bool { headsetLocked || localHold || pending != nil }

    func canOperate(at now: TimeInterval) -> Bool {
        displayStatus(at: now) == "active" && !locallyLocked
    }

    func canRequestLock(at now: TimeInterval) -> Bool {
        guard displayStatus(at: now) == "active" else { return false }
        if let pending { return !pending.locked && !relockRequested }
        return !headsetLocked
    }

    func canRequestUnlock(at now: TimeInterval) -> Bool {
        displayStatus(at: now) == "active" && pending == nil && headsetLocked
    }

    var needsRelock: Bool { relockRequested && pending == nil && !headsetLocked }

    mutating func beginHeadsetChange(locked: Bool, commandID: String, now: TimeInterval) -> Bool {
        guard locked ? canRequestLock(at: now) : canRequestUnlock(at: now),
              let token, let revision else { return false }
        localHold = true
        if pending != nil {
            // Red pressed during an unlock. Fence all operator writes while we
            // wait for the rotated bearer, then submit only the new lock request.
            relockRequested = true
            return false
        }
        relockRequested = false
        pending = LockRequest(locked: locked, commandID: commandID, previousToken: token,
                              revision: revision, sentAt: now)
        return true
    }
}
