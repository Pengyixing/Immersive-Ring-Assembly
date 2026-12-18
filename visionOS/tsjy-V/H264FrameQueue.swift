import Foundation

/// Keeps the reference chain intact. Once a frame is missing, resume at a keyframe.
struct H264FrameQueue<Frame> {
    struct Update {
        var dropped: [Frame] = []
        var needsKeyframe = false
    }

    private struct Entry {
        var frame: Frame
        var enqueuedAt: TimeInterval
    }

    private var entries: [Entry] = []
    private var lastSequence: UInt64?
    private(set) var waitingForKeyframe = true
    let capacity: Int
    let maximumAge: TimeInterval

    init(capacity: Int = 8, maximumAge: TimeInterval = 0.25) {
        self.capacity = max(1, capacity)
        self.maximumAge = maximumAge
    }

    var count: Int { entries.count }

    mutating func reset() -> [Frame] {
        let dropped = entries.map(\.frame)
        entries.removeAll(keepingCapacity: true)
        lastSequence = nil
        waitingForKeyframe = true
        return dropped
    }

    mutating func enqueue(_ frame: Frame, sequence: UInt64, isKeyframe: Bool,
                          now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Update {
        var update = Update()
        if let lastSequence, sequence == lastSequence {
            update.dropped = [frame]
            return update
        }
        let discontinuity = lastSequence.map { $0 == UInt64.max || sequence != $0 + 1 } ?? false
        let expired = entries.first.map { now - $0.enqueuedAt > maximumAge } ?? false
        if discontinuity || expired || entries.count >= capacity {
            update.dropped = reset()
        }

        if waitingForKeyframe && !isKeyframe {
            update.dropped.append(frame)
            update.needsKeyframe = true
            return update
        }
        waitingForKeyframe = false
        lastSequence = sequence
        entries.append(Entry(frame: frame, enqueuedAt: now))
        return update
    }

    mutating func pop(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (Frame?, Update) {
        guard let first = entries.first else { return (nil, Update()) }
        guard now - first.enqueuedAt <= maximumAge else {
            return (nil, Update(dropped: reset(), needsKeyframe: true))
        }
        entries.removeFirst()
        return (first.frame, Update())
    }
}
