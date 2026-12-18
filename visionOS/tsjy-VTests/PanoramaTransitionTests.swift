import CoreVideo
import Metal
import RealityKit
import Testing
import simd
@testable import tsjy_V

struct PanoramaTransitionTimelineTests {
    @Test func waitsForAuthorizationSceneAndActualGPUFrame() {
        var state = PanoramaTransitionTimeline()
        state.begin(reducedMotion: false)
        state.advance(at: 100, frameIsFresh: true)
        #expect(state.phase == .preparing)
        state.scenePrepared(at: 101)
        state.advance(at: 101, frameIsFresh: false)
        #expect(state.phase == .preparing)
        state.advance(at: 102, frameIsFresh: true)
        #expect(state.phase == .scanning)
        state.advance(at: 103, frameIsFresh: true)
        #expect(state.phase == .revealing)
        state.advance(at: 104.5, frameIsFresh: true)
        #expect(state.phase == .committing)
        state.completeMask(generation: state.generation, frameIsFresh: true)
        #expect(state.phase == .visible)
    }

    @Test func noVideoTimesOutWithoutStartingOrLoopingEffects() {
        var state = PanoramaTransitionTimeline()
        state.begin(reducedMotion: false)
        state.scenePrepared(at: 1)
        state.advance(at: 9, frameIsFresh: false)
        #expect(state.phase == .failed)
        #expect(state.startedAt == nil)
        state.advance(at: 10, frameIsFresh: true)
        #expect(state.phase == .failed)
    }

    @Test func cancellationAndRetryRejectOldGPUCompletions() {
        var state = PanoramaTransitionTimeline()
        state.begin(reducedMotion: false)
        let old = state.generation
        state.scenePrepared(at: 0)
        state.advance(at: 0, frameIsFresh: true)
        state.advance(at: 2.5, frameIsFresh: true)
        state.cancel()
        state.completeMask(generation: old, frameIsFresh: true)
        #expect(state.phase == .inactive)
        state.begin(reducedMotion: false)
        state.completeMask(generation: old, frameIsFresh: true)
        #expect(state.phase == .preparing)
        #expect(state.generation != old)
    }

    @Test func staleInputDuringRevealReturnsToFailureInsteadOfShowingOldVideo() {
        var state = PanoramaTransitionTimeline()
        state.begin(reducedMotion: false)
        state.scenePrepared(at: 0)
        state.advance(at: 0, frameIsFresh: true)
        state.advance(at: 1.2, frameIsFresh: true)
        let token = state.generation
        state.advance(at: 1.3, frameIsFresh: false)
        #expect(state.phase == .failed)
        state.completeMask(generation: token, frameIsFresh: true)
        #expect(state.phase == .failed)
    }

    @Test func reducedMotionUsesShortFadeAndStillRequiresCompletion() {
        var state = PanoramaTransitionTimeline()
        state.begin(reducedMotion: true)
        state.scenePrepared(at: 0)
        state.advance(at: 0, frameIsFresh: true)
        #expect(state.phase == .revealing)
        #expect(state.duration == 0.4)
        state.advance(at: 0.41, frameIsFresh: true)
        #expect(state.phase == .committing)
        state.completeMask(generation: state.generation, frameIsFresh: false)
        #expect(state.phase == .failed)
    }

    @Test func freshnessRejectsFutureMissingAndExpiredFrames() {
        #expect(!PanoramaTransitionTimeline.isFresh(decodeUptimeMs: nil, now: 5))
        #expect(!PanoramaTransitionTimeline.isFresh(decodeUptimeMs: 5_001, now: 5))
        #expect(!PanoramaTransitionTimeline.isFresh(decodeUptimeMs: 4_000, now: 5))
        #expect(PanoramaTransitionTimeline.isFresh(decodeUptimeMs: 4_999, now: 5))
    }
}

@MainActor
struct PanoramaTransitionIntegrationTests {
    private func frame(_ sequence: UInt64) throws -> FrameDecodeService.DecodedFrame {
        var surface: CVPixelBuffer?
        #expect(CVPixelBufferCreate(kCFAllocatorDefault, 64, 32, kCVPixelFormatType_32BGRA,
                                   nil, &surface) == kCVReturnSuccess)
        let now = Date().timeIntervalSince1970
        return .init(sequence: sequence, frameTimestamp: now, latency: 0, receiveTimestamp: now,
                     decodeFinishTimestamp: now, size: CGSize(width: 64, height: 32),
                     pixelBuffer: try #require(surface))
    }

    @Test func hiddenUploadsCannotEstablishLiveSightOrDisplayedMetrics() throws {
        let model = AppModel()
        model.setPanoramaTransitionActive(true)
        let hidden = try frame(1)
        model.receiveDecodedFrame(hidden)
        model.markVideoFramePending(hidden.sequence)
        #expect(!model.recordVideoFrameSubmitted(hidden))
        #expect(model.displayedFrameCount == 0)
        #expect(model.visualEvidence(at: ProcessInfo.processInfo.systemUptime).hardLost)
        model.setPanoramaTransitionActive(false)
        #expect(model.visualEvidence(at: ProcessInfo.processInfo.systemUptime).hardLost)
        let visible = try frame(2)
        model.receiveDecodedFrame(visible)
        #expect(model.recordVideoFrameSubmitted(visible))
        #expect(model.displayedFrameCount == 1)
        #expect(!model.visualEvidence(at: ProcessInfo.processInfo.systemUptime).hardLost)
        model.setPanoramaTransitionActive(true)
        #expect(model.visualEvidence(at: ProcessInfo.processInfo.systemUptime).hardLost)
    }

    @Test func retiredFrameAfterUncoverDoesNotCountAsFirstVisibleSubmission() throws {
        let model = AppModel()
        model.setPanoramaTransitionActive(true)
        let retired = try frame(1)
        model.receiveDecodedFrame(retired)
        model.recordThrottleDrop(retired)
        model.setPanoramaTransitionActive(false)
        #expect(!model.recordVideoFrameSubmitted(retired))
        #expect(model.visualEvidence(at: ProcessInfo.processInfo.systemUptime).hardLost)
        let fresh = try frame(2)
        model.receiveDecodedFrame(fresh)
        #expect(model.recordVideoFrameSubmitted(fresh))
        #expect(!model.visualEvidence(at: ProcessInfo.processInfo.systemUptime).hardLost)
    }

    @Test func GPURevealOpensAtGazeAndFinishesWithoutResidualMask() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let samples: [SpatialScanPoint] = [0.02, 0.2, 0.7].map {
            .init(positionSeed: [0, 0, -2, $0], normal: [0, 0, 1, 0])
        }
        let renderer = try PanoramaTransitionRenderer(capture: .init(points: samples,
            headTransform: matrix_identity_float4x4, usesRoomGeometry: true))
        #expect(await renderer.initialize())
        #expect(try opacity(renderer.opacityTexture, x: 768, device: device) == 0)
        #expect(try await draw(renderer, time: 1.65))
        #expect(try opacity(renderer.opacityTexture, x: 768, device: device) > 250)
        #expect(try opacity(renderer.opacityTexture, x: 256, device: device) < 5)
        #expect(try await draw(renderer, time: 2.4))
        for x in [0, 128, 256, 512, 768, 1023] {
            #expect(try opacity(renderer.opacityTexture, x: x, device: device) == 255)
        }
        #expect(try await draw(renderer, time: 0.2, reduced: true))
        let faded = try opacity(renderer.opacityTexture, x: 256, device: device)
        #expect(faded >= 120 && faded <= 135)
        #expect(try opacity(renderer.opacityTexture, x: 768, device: device) == faded)
    }

    @Test func fallbackPointFieldIsBoundedDenseAndNotAtTheEye() {
        let points = SpatialScanPoints.surroundingField(around: matrix_identity_float4x4, count: 100_000)
        #expect(points.count == SpatialScanPoints.maximumCount)
        #expect(points.allSatisfy {
            let length = simd_length(SIMD3($0.positionSeed.x, $0.positionSeed.y, $0.positionSeed.z))
            return length >= 1.79 && length <= 2.71
        })
    }

    @Test func GPUAtmosphereDarkensScanButNeverTintsRevealedVideo() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = try PanoramaTransitionRenderer(capture: .init(points: [],
            headTransform: matrix_identity_float4x4, usesRoomGeometry: false))
        #expect(await renderer.initialize())
        #expect(try pixel(renderer.atmosphereTexture, x: 768, device: device)[3] == 0)
        #expect(try await draw(renderer, time: 1.18))
        // Sample outside the tiny central aperture/noisy reveal frontier.
        let scan = try pixel(renderer.atmosphereTexture, x: 700, device: device)
        #expect(scan[3] > 245)
        #expect(scan[2] > scan[1] && scan[1] > scan[0])
        #expect(try opacity(renderer.opacityTexture, x: 700, device: device) < 10)
        #expect(try await draw(renderer, time: 1.65))
        #expect(try pixel(renderer.atmosphereTexture, x: 768, device: device)[3] == 0)
        #expect(try pixel(renderer.atmosphereTexture, x: 256, device: device)[3] > 245)
        #expect(try await draw(renderer, time: 2.4))
        for x in [0, 128, 256, 512, 768, 1023] {
            #expect(try pixel(renderer.atmosphereTexture, x: x, device: device)[3] == 0)
            #expect(try pixel(renderer.rimTexture, x: x, device: device)[3] == 0)
        }
        #expect(try await draw(renderer, time: 0.2, reduced: true))
        #expect(try pixel(renderer.atmosphereTexture, x: 768, device: device)[3] == 0)
    }

    private func draw(_ renderer: PanoramaTransitionRenderer, time: Float, reduced: Bool = false) async throws -> Bool {
        await withCheckedContinuation { continuation in
            if !renderer.draw(elapsed: time, reducedMotion: reduced, eye: matrix_identity_float4x4,
                              completion: { continuation.resume(returning: $0) }) {
                continuation.resume(returning: false)
            }
        }
    }

    private func opacity(_ resource: TextureResource, x: Int, device: MTLDevice) throws -> UInt8 {
        try pixel(resource, x: x, device: device)[0]
    }

    private func pixel(_ resource: TextureResource, x: Int, device: MTLDevice) throws -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: resource.pixelFormat,
            width: resource.width, height: resource.height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        try resource.copy(to: texture)
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: 4,
                             from: MTLRegionMake2D(x, 256, 1, 1), mipmapLevel: 0)
        }
        return pixel
    }
}
