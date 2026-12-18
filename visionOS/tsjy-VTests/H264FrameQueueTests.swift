import Foundation
import Testing
@testable import tsjy_V

struct H264FrameQueueTests {
    @Test func shortBurstPreservesEveryPredictionReference() {
        var queue = H264FrameQueue<Int>()
        for number in 1...6 {
            let result = queue.enqueue(number, sequence: UInt64(number), isKeyframe: number == 1, now: 1)
            #expect(result.dropped.isEmpty)
        }
        var delivered: [Int] = []
        while let frame = queue.pop(now: 1.1).0 { delivered.append(frame) }
        #expect(delivered == Array(1...6))
    }

    @Test func sequenceGapDiscardsDependentFramesUntilFreshKeyframe() {
        var queue = H264FrameQueue<Int>()
        _ = queue.enqueue(1, sequence: 1, isKeyframe: true, now: 1)
        _ = queue.pop(now: 1)
        let gap = queue.enqueue(3, sequence: 3, isKeyframe: false, now: 1)
        #expect(gap.needsKeyframe)
        #expect(queue.waitingForKeyframe)
        #expect(queue.enqueue(4, sequence: 4, isKeyframe: false, now: 1).needsKeyframe)
        _ = queue.enqueue(5, sequence: 5, isKeyframe: true, now: 1)
        _ = queue.enqueue(6, sequence: 6, isKeyframe: false, now: 1)
        #expect(queue.pop(now: 1).0 == 5)
        #expect(queue.pop(now: 1).0 == 6)
    }

    @Test func overflowBoundsLatencyAndRestartsAtKeyframe() {
        var queue = H264FrameQueue<Int>(capacity: 3)
        for n in 1...3 { _ = queue.enqueue(n, sequence: UInt64(n), isKeyframe: n == 1, now: 1) }
        let update = queue.enqueue(4, sequence: 4, isKeyframe: false, now: 1)
        #expect(update.dropped == [1, 2, 3, 4])
        #expect(update.needsKeyframe)
        #expect(queue.count == 0)
        _ = queue.enqueue(8, sequence: 8, isKeyframe: true, now: 1.1)
        #expect(queue.pop(now: 1.1).0 == 8)
    }

    @Test func queuedFramesExpireUsingReceiverMonotonicTime() {
        var queue = H264FrameQueue<Int>(maximumAge: 0.2)
        _ = queue.enqueue(1, sequence: 1, isKeyframe: true, now: 10)
        let (frame, update) = queue.pop(now: 10.21)
        #expect(frame == nil)
        #expect(update.dropped == [1])
        #expect(update.needsKeyframe)
    }

    @Test func resetNeverReplaysPreviousConnection() {
        var queue = H264FrameQueue<Int>()
        _ = queue.enqueue(7, sequence: 7, isKeyframe: true, now: 1)
        _ = queue.reset()
        _ = queue.enqueue(8, sequence: 8, isKeyframe: false, now: 1)
        #expect(queue.pop(now: 1).0 == nil)
        _ = queue.enqueue(1, sequence: 1, isKeyframe: true, now: 1)
        #expect(queue.pop(now: 1).0 == 1)
    }

    @Test func keyframeCanRecoverImmediatelyAtOverflowOrSequenceRestart() {
        var queue = H264FrameQueue<Int>(capacity: 1)
        _ = queue.enqueue(100, sequence: 100, isKeyframe: true, now: 1)
        let update = queue.enqueue(1, sequence: 1, isKeyframe: true, now: 1)
        #expect(update.dropped == [100])
        #expect(!update.needsKeyframe)
        #expect(queue.pop(now: 1).0 == 1)
    }
}
