import Foundation

/// Only outbound periodic application heartbeats can be paused. The response grace
/// covers the first normal heartbeat and its reply after that six-second interval.
struct HeartbeatPauseTrial {
    private(set) var deadline: TimeInterval?
    private(set) var replyGraceEnd: TimeInterval?

    mutating func start(at now: TimeInterval) -> Bool {
        guard deadline == nil else { return false }
        deadline = now + 6
        replyGraceEnd = now + 8
        return true
    }

    mutating func suppressPeriodicBeat(at now: TimeInterval) -> Bool {
        guard let deadline else { return false }
        if now < deadline { return true }
        self.deadline = nil
        return false
    }

    func awaitingTrialReply(at now: TimeInterval) -> Bool {
        replyGraceEnd.map { now < $0 } ?? false
    }

    mutating func interrupt() { self = HeartbeatPauseTrial() }
}
