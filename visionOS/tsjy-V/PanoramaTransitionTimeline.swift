import Foundation

/// The effect clock is independent of the video cadence. A fully uploaded frame
/// is required before starting, and another visible submission establishes C1.
nonisolated struct PanoramaTransitionTimeline {
    enum Phase: Equatable, Sendable {
        case inactive, preparing, scanning, revealing, committing, visible, failed
    }

    private(set) var phase = Phase.inactive
    private(set) var generation = UUID()
    private(set) var startedAt: TimeInterval?
    private var preparedAt: TimeInterval?
    private(set) var reducedMotion = false
    private(set) var failure: String?
    var duration: TimeInterval { reducedMotion ? 0.4 : 2.4 }

    mutating func begin(reducedMotion: Bool) {
        generation = UUID()
        phase = .preparing
        startedAt = nil
        preparedAt = nil
        failure = nil
        self.reducedMotion = reducedMotion
    }

    /// Start the video wait deadline after the system authorization prompt closes.
    mutating func scenePrepared(at now: TimeInterval) {
        guard phase == .preparing else { return }
        preparedAt = now
    }

    mutating func advance(at now: TimeInterval, frameIsFresh: Bool) {
        switch phase {
        case .preparing:
            guard let preparedAt else { return }
            if frameIsFresh {
                startedAt = now
                phase = reducedMotion ? .revealing : .scanning
            } else if now - preparedAt >= 8 {
                fail("未收到可用的 Insta360 全景画面，请检查连接后重试。")
            }
        case .scanning, .revealing:
            guard frameIsFresh else {
                fail("现场画面已中断，请检查 Insta360 连接后重试。")
                return
            }
            let elapsed = elapsed(at: now)
            if elapsed >= duration {
                phase = .committing
            } else if elapsed >= 0.9 {
                phase = .revealing
            }
        default:
            break
        }
    }

    func elapsed(at now: TimeInterval) -> TimeInterval {
        guard let startedAt else { return -1 }
        return max(0, min(duration, now - startedAt))
    }

    mutating func completeMask(generation: UUID, frameIsFresh: Bool) {
        guard generation == self.generation, phase == .committing else { return }
        if frameIsFresh {
            phase = .visible
        } else {
            fail("切换时现场画面已失效，请重试。")
        }
    }

    mutating func fail(_ message: String) {
        guard phase != .inactive else { return }
        phase = .failed
        failure = message
        // Outstanding preparation and GPU callbacks must not revive this entry.
        generation = UUID()
    }

    mutating func cancel() {
        generation = UUID()
        phase = .inactive
        startedAt = nil
        preparedAt = nil
        failure = nil
    }

    static func isFresh(decodeUptimeMs: Double?, now: TimeInterval) -> Bool {
        guard let decodeUptimeMs else { return false }
        let age = now * 1000 - decodeUptimeMs
        return age >= 0 && age < 1_000
    }
}
