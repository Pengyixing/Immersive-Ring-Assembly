import Testing
@testable import tsjy

struct VideoCaptureCadenceTests {
    @Test func nominalThirtyFpsDoesNotLoseEveryOtherFrameToRoundingOrJitter() {
        var cadence = VideoCaptureCadence()
        var accepted = 0
        for index in 0..<300 {
            let jitter = index.isMultiple(of: 2) ? 0.0005 : -0.0005
            if cadence.shouldEmit(at: Double(index) / 30 + jitter, framesPerSecond: 30) { accepted += 1 }
        }
        #expect(accepted == 300)
    }

    @Test func twentyFpsModeSelectsTwoOfEveryThreeCaptureFrames() {
        var cadence = VideoCaptureCadence()
        let count = (0..<300).filter { cadence.shouldEmit(at: Double($0) / 30, framesPerSecond: 20) }.count
        #expect(count == 200)
    }

    @Test func reconnectAndRateChangesResetTheTimeline() {
        var cadence = VideoCaptureCadence()
        let first = cadence.shouldEmit(at: 100, framesPerSecond: 30)
        let restarted = cadence.shouldEmit(at: 0, framesPerSecond: 30)
        let changedRate = cadence.shouldEmit(at: 0.01, framesPerSecond: 20)
        let duplicate = cadence.shouldEmit(at: 0.01, framesPerSecond: 20)
        #expect(first && restarted && changedRate)
        #expect(!duplicate)
    }
}
