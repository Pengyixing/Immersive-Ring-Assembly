import Foundation
import simd
import Testing
@testable import tsjy_V

@MainActor struct BeamTrainingTransitionTests {
    @Test func bothTrainingModesShareTheirStationWhileTrackingWarmsUp() throws {
        let space = RingProjection()
        space.stage = .ready
        space.experience = .interior
        space.resetView()
        var frames: [BeamPose] = []
        let relay = BeamSceneRelay(send: { kind, data in
            if kind == .pose, let pose = try? JSONDecoder().decode(BeamPose.self, from: data) {
                frames.append(pose)
            }
            return true
        }, status: { _ in })
        let first = relay.enter()
        relay.model(space, eye: nil, owner: first)
        let station = try #require(frames.first)
        #expect(station.mode == "model")
        #expect(station.parts.contains { $0.id == "Clamp" })
        relay.model(space, eye: RingRegistration.shift([500, 0, 0]), owner: first)
        #expect(frames.last?.position == station.position)
        relay.model(space, eye: RingRegistration.shift([0.35, 1.55, 0]), owner: first)
        #expect(frames.last?.position != station.position)
        let next = relay.enter()
        space.beginDemo()
        #expect(space.demo != nil)
        relay.leave(first)
        relay.model(space, eye: nil, owner: next)
        #expect(frames.count == 4)
        space.stage = .closing
        relay.model(space, eye: nil, owner: next)
        relay.leave(next)
        space.stage = .ready
        relay.model(space, eye: nil, owner: next)
        #expect(frames.count == 4)
    }
}
