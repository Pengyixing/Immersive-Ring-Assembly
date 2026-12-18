import Testing
@testable import tsjy_V

@MainActor
struct HeartbeatPauseTrialTests {
    @Test func pauseDoesNotExtendOnRepeatedClicksAndResumesAfterSixSeconds() {
        var trial = HeartbeatPauseTrial()
        let started = trial.start(at: 0)
        let restarted = trial.start(at: 3)
        let beforeDeadline = trial.suppressPeriodicBeat(at: 5.999)
        let atDeadline = trial.suppressPeriodicBeat(at: 6)
        #expect(started)
        #expect(!restarted)
        #expect(beforeDeadline)
        #expect(!atDeadline)
        #expect(trial.awaitingTrialReply(at: 6.5))
        #expect(!trial.awaitingTrialReply(at: 8))
    }

    @Test func disconnectOrSightTransitionClearsPauseAndReplyGrace() {
        var trial = HeartbeatPauseTrial()
        _ = trial.start(at: 10)
        trial.interrupt()
        let suppress = trial.suppressPeriodicBeat(at: 10.1)
        #expect(!suppress)
        #expect(!trial.awaitingTrialReply(at: 10.1))
        #expect(trial.deadline == nil)
    }
}
