import Foundation

/// Actions with distinct authorization. Raw 4x addresses never come from the headset.
enum PLCAction: String, CaseIterable {
    case startPump, stopPump, moveForward, moveBackward, stopTravel
    case rotateClockwise, rotateCounterclockwise, stopRotation
    case travelEnable, cylinderEnable, emergencyStop

    static func decode(_ message: ControlClientMessage) -> (PLCAction, [RegisterWriteEvent])? {
        let name = message.type == "emergencyStop" ? "emergencyStop" : message.action
        guard message.deviceID == "assembler" || message.type == "emergencyStop" else { return nil }
        let parameters = message.parameters ?? [:]
        if name == "setParameter" {
            guard parameters.count == 1, let (key, value) = parameters.first,
                  value == 0 || value == 1, key == "travelEnable" || key == "cylinderEnable",
                  let action = PLCAction(rawValue: key) else { return nil }
            return (action, [.init(address: key == "travelEnable" ? 12 : 13, value: UInt16(value))])
        }
        guard parameters.isEmpty, let name, let action = PLCAction(rawValue: name) else { return nil }
        func write(_ offset: Int, _ value: UInt16) -> RegisterWriteEvent { .init(address: offset, value: value) }
        switch action {
        case .startPump: return (action, [write(10, 1), write(11, 0)])
        case .stopPump: return (action, [write(10, 0), write(11, 1)])
        case .moveForward: return (action, [write(14, 1)])
        case .moveBackward: return (action, [write(14, 2)])
        case .stopTravel: return (action, [write(14, 0)])
        case .rotateClockwise: return (action, [write(15, 1)])
        case .rotateCounterclockwise: return (action, [write(15, 2)])
        case .stopRotation: return (action, [write(15, 0)])
        case .emergencyStop:
            guard message.type == "emergencyStop" else { return nil }
            return (action, (10...15).map { write($0, 0) })
        case .travelEnable, .cylinderEnable: return nil
        }
    }
}

struct ControlLease {
    var leaseId: String
    let sessionId: String
    let allowedActions: Set<PLCAction>
    let issuedAtNs: UInt64
    let absoluteExpiresAtNs: UInt64
    var isContinuous: Bool { absoluteExpiresAtNs == UInt64.max }
    var lastHeartbeatAtNs: UInt64
    var isRevoked = false
    var revokedAtNs: UInt64?
}

struct GateDecision {
    let writes: [RegisterWriteEvent]
    let valid, live, inScope, permitted, mapped, visualHardLost: Bool
    let rejection: String?
    let gateCheckUs: Double
    var accepted: Bool { rejection == nil }

    static let csvHeader = "req_seq,client_send_ms,gateway_recv_ms,lease_id,action_code,target_reg,target_val,lease_valid,heartbeat_live,in_scope,perm_ok,c2_map_ok,visual_hard_lost,decision,reject_reason,reg_written,gate_check_us\n"
    func csvRow(sequence: UInt64, message: ControlClientMessage, received: TimeInterval) -> String {
        let clientTime = message.clientSendTimestamp.map { String($0 * 1000.0) } ?? ""
        let address = writes.first.map { String(40001 + $0.address) } ?? ""
        let value = writes.first.map { String($0.value) } ?? ""
        let fields: [String] = [String(sequence), clientTime, String(received * 1000.0),
                                message.controlLeaseID ?? "", message.action ?? message.type, address, value]
        let flags = [valid, live, inScope, permitted, mapped, visualHardLost].map { $0 ? "1" : "0" }
        let outcome = [accepted ? "ADMIT" : "REJECT", rejection ?? "", accepted ? "1" : "0",
                       String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), gateCheckUs)]
        return (fields + flags + outcome).map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",") + "\n"
    }
}

final class FieldLeaseAuthority {
    private let now: () -> UInt64
    private(set) var lease: ControlLease?
    private var seen = Set<String>()
    private let requestWindowSize: Int
    private var heartbeatTimedOut = false
    private(set) var visualHardLost = true
    private(set) var headsetLocked = true
    private(set) var revokeReason: String?
    private(set) var revision: UInt64 = 0
    private var lastSource: String?

    func observeSource(_ source: String) {
        if lastSource != source { lastSource = source; revision &+= 1 }
    }

    func noteLoss(_ reason: String) {
        guard revokeReason == nil else { return }
        revokeReason = reason
        headsetLocked = true
        revision &+= 1
    }
    var fieldPermission = true
    var directSightOverride = false

    init(now: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }, requestWindowSize: Int = 65_536) {
        self.now = now
        self.requestWindowSize = requestWindowSize
    }

    func sessionChanged() {
        revoke()
        seen.removeAll()
        lease = nil
        headsetLocked = true
        revision &+= 1
        visualHardLost = true
        directSightOverride = false
    }

    func grant(sessionID: String, scope: Set<PLCAction>, trial30s: Bool = false) {
        let stamp = now()
        visualHardLost = true
        headsetLocked = false
        revokeReason = nil
        seen.removeAll(keepingCapacity: true)
        revision &+= 1
        lease = ControlLease(leaseId: UUID().uuidString, sessionId: sessionID, allowedActions: scope,
                             issuedAtNs: stamp, absoluteExpiresAtNs: trial30s ? stamp + 30_000_000_000 : .max, lastHeartbeatAtNs: stamp)
        heartbeatTimedOut = false
    }

    func revoke(reason: String = "现场已撤销准许") {
        guard lease != nil, lease?.isRevoked == false else { return }
        headsetLocked = true
        revokeReason = reason
        revision &+= 1
        lease?.isRevoked = true
        lease?.revokedAtNs = now()
    }

    func setHeadsetLocked(_ locked: Bool, message: ControlClientMessage) -> Bool {
        guard status == "active", fieldPermission, headsetLocked != locked,
              lease?.sessionId == message.sessionID, lease?.leaseId == message.controlLeaseID,
              reserveRequest(message.commandID) else { return false }
        headsetLocked = locked
        lease?.leaseId = UUID().uuidString
        seen.removeAll(keepingCapacity: true)
        revision &+= 1
        return true
    }

    func heartbeat(sessionID: String, hardLost: Bool?) {
        let stamp = now()
        guard let current = lease, current.sessionId == sessionID,
              status(at: stamp) == "active" else { return }
        visualHardLost = hardLost ?? true
        lease?.lastHeartbeatAtNs = stamp
    }

    private func status(at stamp: UInt64) -> String {
        guard let lease else { return "none" }
        if lease.isRevoked { return "revoked" }
        if stamp >= lease.absoluteExpiresAtNs { return "expired" }
        if stamp - lease.lastHeartbeatAtNs > 5_000_000_000 { heartbeatTimedOut = true }
        return heartbeatTimedOut ? "heartbeat_timeout" : "active"
    }

    var status: String { status(at: now()) }
    var remainingMs: Double {
        let stamp = now()
        guard let lease, !lease.isContinuous, status(at: stamp) == "active" else { return 0 }
        return Double(lease.absoluteExpiresAtNs - stamp) / 1_000_000
    }

    var heartbeatRemainingNs: UInt64 {
        guard let lease else { return 0 }
        let elapsed = now() - lease.lastHeartbeatAtNs
        return elapsed >= 5_000_000_000 ? 0 : 5_000_000_000 - elapsed
    }

    func rotateFullRequestWindow(for message: ControlClientMessage) -> Bool {
        guard seen.count >= requestWindowSize, status == "active",
              message.controlLeaseID == lease?.leaseId, message.sessionID == lease?.sessionId else { return false }
        lease?.leaseId = UUID().uuidString
        seen.removeAll(keepingCapacity: true)
        revision &+= 1
        return true
    }

    private func reserveRequest(_ id: String?) -> Bool {
        guard let id, !id.isEmpty, id.utf8.count <= 128 else { return false }
        return seen.insert(id).inserted
    }

    /// Called under the register-bank transaction, with the main actor serialized until commit.
    func decide(_ message: ControlClientMessage, sessionAllowed: Bool,
                sitePermits: (PLCAction, [RegisterWriteEvent]) -> Bool) -> GateDecision {
        let start = DispatchTime.now().uptimeNanoseconds
        let stamp = now()
        let state = status(at: stamp)
        let mapping = PLCAction.decode(message)
        let writes = mapping?.1 ?? []
        let tokenOK = lease != nil && lease?.leaseId == message.controlLeaseID && lease?.sessionId == message.sessionID
        let valid = tokenOK && lease?.isRevoked == false && stamp < (lease?.absoluteExpiresAtNs ?? 0)
        let live = lease.map { stamp - $0.lastHeartbeatAtNs <= 5_000_000_000 && !heartbeatTimedOut } ?? false
        let inScope = mapping.map { lease?.allowedActions.contains($0.0) == true } ?? false
        let permitted = sessionAllowed && fieldPermission && (mapping.map { sitePermits($0.0, $0.1) } ?? false)
        // A lost report is sticky until cleared by a subsequent heartbeat from this session.
        let hardLost = visualHardLost || message.visualHardLost != false
        let moving = writes.contains { (14...15).contains($0.address) && $0.value != 0 }
        let rejection: String?
        if !tokenOK || state == "revoked" { rejection = "ERR_LEASE_REVOKED" }
        else if state == "expired" { rejection = "ERR_LEASE_EXPIRED" }
        else if !live { rejection = "ERR_HEARTBEAT_TIMEOUT" }
        else if headsetLocked { rejection = "ERR_HEADSET_LOCKED" }
        else if !reserveRequest(message.commandID) { rejection = "ERR_REQUEST_ID" }
        else if mapping == nil { revoke(); rejection = "ERR_UNMAPPED_C2" }
        else if !inScope { rejection = "ERR_OUT_OF_SCOPE" }
        else if !permitted { rejection = "ERR_PERM_FALSE" }
        else if hardLost && moving && !directSightOverride { rejection = "ERR_VISUAL_HARD_LOST" }
        else { rejection = nil }
        return GateDecision(writes: writes, valid: valid, live: live, inScope: inScope, permitted: permitted,
                            mapped: mapping != nil, visualHardLost: hardLost, rejection: rejection,
                            gateCheckUs: Double(DispatchTime.now().uptimeNanoseconds - start) / 1000)
    }
}
