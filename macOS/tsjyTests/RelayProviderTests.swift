import Foundation
import Testing
@testable import tsjy

@MainActor
struct RelayProviderTests {
    @Test func videoWaitsForKeyframeAtStartAndAfterReset() {
        var gate = RelayVideoFrameGate()
        let accepted1 = gate.beginFrame(isKeyframe: false)
        #expect(!accepted1)
        let accepted2 = gate.beginFrame(isKeyframe: true)
        #expect(accepted2)
        gate.frameDidFinish()
        let accepted3 = gate.beginFrame(isKeyframe: false)
        #expect(accepted3)
        gate.frameDidFinish()
        gate.reset()
        let accepted4 = gate.beginFrame(isKeyframe: false)
        #expect(!accepted4)
        let accepted5 = gate.beginFrame(isKeyframe: true)
        #expect(accepted5)
    }

    @Test func droppingDependentFrameRequiresNextKeyframe() {
        var gate = RelayVideoFrameGate()
        let accepted6 = gate.beginFrame(isKeyframe: true)
        #expect(accepted6)
        let accepted7 = gate.beginFrame(isKeyframe: false)
        #expect(!accepted7)
        gate.frameDidFinish()
        let accepted8 = gate.beginFrame(isKeyframe: false)
        #expect(!accepted8)
        let accepted9 = gate.beginFrame(isKeyframe: false)
        #expect(!accepted9)
        let accepted10 = gate.beginFrame(isKeyframe: true)
        #expect(accepted10)
        gate.frameDidFinish()
        let accepted11 = gate.beginFrame(isKeyframe: false)
        #expect(accepted11)
    }

    @Test func reconnectBackoffIsBoundedAndGrowsExponentially() {
        #expect(RelayReconnectPolicy.delay(attempt: 0, jitter: 1) == 0.5)
        #expect(RelayReconnectPolicy.delay(attempt: 1, jitter: 1) == 1)
        #expect(RelayReconnectPolicy.delay(attempt: 4, jitter: 1) == 8)
        #expect(RelayReconnectPolicy.delay(attempt: 100, jitter: 1) == 15)
        #expect(RelayReconnectPolicy.delay(attempt: 100, jitter: 1.2) <= 15)
        #expect(RelayReconnectPolicy.delay(attempt: -1, jitter: 1) == 0.5)
    }

    @Test func videoIngressDropsOfflineFramesAndInvalidatesOldGeneration() {
        let ingress = RelayVideoIngress()
        let frame = makeFrame(sequence: 1)
        #expect(ingress.offer(frame) == nil)
        ingress.setEnabled(true)
        let oldGeneration = ingress.offer(frame)!
        ingress.setEnabled(false)
        ingress.setEnabled(true)
        #expect(ingress.take(generation: oldGeneration) == nil)
        let generation = ingress.offer(makeFrame(sequence: 2))!
        #expect(ingress.take(generation: generation)?.frames.first?.sequence == 2)
    }

    @Test func videoIngressAbsorbsShortSchedulingBurstWithoutDroppingReferences() {
        let ingress = RelayVideoIngress()
        ingress.setEnabled(true)
        let generation = ingress.offer(makeFrame(sequence: 1))!
        #expect(ingress.offer(makeFrame(sequence: 2)) == nil)
        #expect(ingress.offer(makeFrame(sequence: 3)) == nil)
        let result = ingress.take(generation: generation)
        #expect(result?.frames.map(\.sequence) == [1, 2, 3])
        #expect(result?.dropped == false)
        #expect(ingress.take(generation: generation) == nil)
    }

    @Test func videoIngressOverflowStaysBoundedAndReportsReferenceLoss() {
        let ingress = RelayVideoIngress()
        ingress.setEnabled(true)
        let token = ingress.offer(makeFrame(sequence: 1))!
        for sequence in 2...20 { _ = ingress.offer(makeFrame(sequence: UInt64(sequence))) }
        let result = ingress.take(generation: token)
        #expect(result?.dropped == true)
        #expect((result?.frames.count ?? 0) <= 8)
    }

    @Test func staleActorIngressIsDiscardedAfterUiStall() {
        let ingress = RelayVideoIngress()
        ingress.setEnabled(true)
        let token = ingress.offer(makeFrame(sequence: 1), now: 10)!
        let result = ingress.take(generation: token, now: 10.3)
        #expect(result?.frames.isEmpty == true)
        #expect(result?.dropped == true)
    }

    private func makeFrame(sequence: UInt64) -> EncodedVideoFrame {
        EncodedVideoFrame(sequence: sequence, timestamp: 0, width: 1280, height: 720,
                          codec: "h264", isKeyframe: true, payload: Data([1]))
    }

    @Test func disconnectedControlDoesNotSilentlyAcceptMessages() {
        let relay = ControlRelayProvider()
        let message = ControlServerMessage(
            type: "status", accepted: true, message: "test", sessionID: nil,
            snapshot: nil, commandID: nil
        )
        #expect(throws: RelayProviderError.self) { try relay.send(message) }
        relay.stop(notify: false)
        #expect(throws: RelayProviderError.self) { try relay.send(message) }
    }
}
