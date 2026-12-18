import AVFoundation
import CoreImage
import Foundation
import simd
import Testing
@testable import tsjy_V

@Suite(.serialized) @MainActor struct BeamSceneRelayTests {
    private let pose = BeamPose.panorama(eye: matrix_identity_float4x4, center: .zero)

    private func photo() throws -> BeamLibraryPanorama {
        let image = CIImage(color: CIColor(red: 0.1, green: 0.4, blue: 0.8))
        let cg = try #require(CIContext().createCGImage(image, from: CGRect(x: 0, y: 0, width: 640, height: 320)))
        return BeamLibraryPanorama(photo: cg)
    }

    private func header(_ data: Data) throws -> VideoFrameHeader {
        let separator = try #require(data.firstIndex(of: 10))
        return try JSONDecoder().decode(VideoFrameHeader.self, from: data.prefix(upTo: separator))
    }

    @Test func photoReentersWithNewDecoderAndOldTaskCannotSend() async throws {
        var packets: [(BeamPacket, Data)] = []
        let relay = BeamSceneRelay(send: { packets.append(($0, $1)); return true }, status: { _ in })
        let picture = try photo()
        let previous = relay.enter()
        relay.library(picture, pose: pose, owner: previous)
        let token = relay.enter()
        relay.leave(previous)
        packets.removeAll()
        for _ in 0..<80 {
            relay.library(picture, pose: pose, owner: token)
            relay.pause(previous)
            try await Task.sleep(for: .milliseconds(50))
            if packets.filter({ $0.0 == .avcc }).count >= 3 { break }
        }
        #expect(packets.allSatisfy { $0.0 != .idle })
        let configs = packets.filter { $0.0 == .configuration }
        #expect(configs.count == 1)
        let config = try JSONDecoder().decode(VideoConfiguration.self, from: #require(configs.first?.1))
        #expect(config.streamName == "Beam" && config.width == 1920 && config.height == 960)
        #expect(config.parameterSets.count >= 2 && config.nalUnitHeaderLength == 4)
        let frames = try packets.filter { $0.0 == .avcc }.map { try header($0.1) }
        #expect(frames.map(\.sequence) == [1,2,3])
        #expect(frames.first?.isKeyframe == true)
        let p = try JSONDecoder().decode(BeamPose.self, from: #require(packets.first(where: { $0.0 == .pose })?.1))
        #expect(p.panoramaKind == "photo")
        relay.leave(token)
        #expect(packets.last?.0 == .idle)
        let count = packets.count
        relay.library(picture, pose: pose, owner: token)
        try await Task.sleep(for: .milliseconds(160))
        #expect(packets.count == count)
        let fresh = relay.enter()
        for _ in 0..<50 {
            relay.library(picture, pose: pose, owner: fresh)
            try await Task.sleep(for: .milliseconds(50))
            if packets.last?.0 == .avcc { break }
        }
        #expect(packets.filter { $0.0 == .configuration }.count == 2)
        let first = try header(#require(packets.last(where: { $0.0 == .avcc })?.1))
        #expect(first.sequence == 1 && first.isKeyframe)
        relay.close()
    }

    @Test func blockedKeyframeRetriesAndInactiveContentStaysPrivate() async throws {
        var frames: [Data] = []
        var messages: [BeamPacket] = []
        let relay = BeamSceneRelay(send: { packet, data in
            messages.append(packet)
            guard packet == .avcc else { return true }
            frames.append(data)
            return frames.count > 1
        }, status: { _ in })
        let owner = relay.enter()
        let picture = try photo()
        for _ in 0..<80 {
            relay.library(picture, pose: pose, owner: owner)
            try await Task.sleep(for: .milliseconds(50))
            if frames.count >= 2 { break }
        }
        #expect(frames.count == 2)
        for data in frames {
            let first = try header(data)
            #expect(first.sequence == 1 && first.isKeyframe)
        }
        let app = AppModel(userDefaults: UserDefaults(suiteName: "BeamTest-" + UUID().uuidString)!,
                           credentialAccount: "offline-beam-test")
        // Switching away from library while the site feed is missing retires
        // the picture, without re-labelling a library frame as live.
        relay.live(app, pose: pose, owner: owner)
        #expect(messages.last == .idle)
        let count = messages.count
        app.immersivePanoramaSourceID = "unrelated"
        relay.live(app, pose: pose, owner: owner)
        relay.close()
        relay.library(picture, pose: pose, owner: owner)
        relay.tick()
        try await Task.sleep(for: .milliseconds(400))
        #expect(messages.count == count)
    }

    @Test func videoTapDetachesWithoutSuppressingTheVisionPlayer() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        let source = BeamLibraryPanorama(movie: item)
        #expect(item.outputs.count == 1)
        #expect(item.outputs.first?.suppressesPlayerRendering == false)
        source.detach()
        #expect(item.outputs.isEmpty)
        #expect(source.failed)
    }
}
