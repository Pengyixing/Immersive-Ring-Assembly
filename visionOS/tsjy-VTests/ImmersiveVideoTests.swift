import CoreVideo
import CoreImage
import Foundation
import Metal
import RealityKit
import Testing
@testable import tsjy_V

@MainActor
struct ImmersiveVideoTests {
    private func buffer(width: Int = 64, height: Int = 32) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &result)
        #expect(status == kCVReturnSuccess)
        return try #require(result)
    }

    private func frame(_ sequence: UInt64) throws -> FrameDecodeService.DecodedFrame {
        let now = Date().timeIntervalSince1970
        // Lifecycle tests only inspect metadata; ordinary memory is sufficient.
        var surface: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, 64, 32, kCVPixelFormatType_32BGRA, nil, &surface)
        #expect(status == kCVReturnSuccess)
        let pixels = try #require(surface)
        return FrameDecodeService.DecodedFrame(sequence: sequence, frameTimestamp: now,
            latency: 0, receiveTimestamp: now, decodeFinishTimestamp: now,
            size: CGSize(width: 64, height: 32), pixelBuffer: pixels)
    }

    @Test func decodedFramesAreNotCountedAsDisplayedBeforeSubmission() throws {
        let model = AppModel()
        let decoded = try frame(1)
        model.receiveDecodedFrame(decoded)
        #expect(model.decodedFrameCount == 1)
        #expect(model.displayedFrameCount == 0)
        model.recordVideoFrameSubmitted(decoded)
        model.recordVideoFrameSubmitted(decoded)
        #expect(model.displayedFrameCount == 1)
    }

    @Test func undisplayedFramesAreRetiredWithoutGrowingMetricsForever() throws {
        let model = AppModel()
        for sequence in 1...20 { model.receiveDecodedFrame(try frame(UInt64(sequence))) }
        #expect(model.decodedFrameCount == 20)
        #expect(model.displayedFrameCount == 0)
        #expect(model.displayDroppedFrameCount == 11)
        #expect(model.latestDecodedFrame?.sequence == 20)
        model.disconnect()
        #expect(model.latestDecodedFrame == nil)
    }

    @Test func pendingGpuFrameIsNotCountedAsDroppedDuringLaterDecodes() throws {
        let model = AppModel()
        let first = try frame(1)
        model.receiveDecodedFrame(first)
        model.markVideoFramePending(first.sequence)
        for sequence in 2...20 { model.receiveDecodedFrame(try frame(UInt64(sequence))) }
        #expect(model.displayDroppedFrameCount == 10)
        model.recordVideoFrameSubmitted(first)
        #expect(model.displayedFrameCount == 1)
    }

    @Test func gpuTextureIsReusedUntilResolutionChanges() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = ImmersiveVideoRenderer()
        let source = try buffer()
        for _ in 0..<12 {
            let succeeded = try await render(source, using: renderer)
            #expect(succeeded)
        }
        #expect(renderer.textureCreationCount == 1)
        let original = renderer.textureResource
        #expect(try await render(buffer(width: 128, height: 64), using: renderer))
        #expect(renderer.textureCreationCount == 2)
        #expect(renderer.textureResource !== original)
    }

    @Test func gpuTextureKeepsOriginalImageOrientationAndColors() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let source = try buffer()
        CVPixelBufferLockBaseAddress(source, [])
        let bytes = CVPixelBufferGetBaseAddress(source)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(source)
        for y in 0..<32 {
            for x in 0..<64 {
                let offset = y * stride + x * 4
                bytes[offset] = y < 16 ? 0 : 255
                bytes[offset + 1] = 0
                bytes[offset + 2] = y < 16 ? 255 : 0
                bytes[offset + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(source, [])
        let image = CIImage(cvPixelBuffer: source)
        let cgImage = try #require(CIContext().createCGImage(image, from: image.extent))
        let reference = try referenceTexture(cgImage)
        let renderer = ImmersiveVideoRenderer()
        #expect(try await render(source, using: renderer))
        let actual = try #require(renderer.textureResource)
        let referenceSamples = try samples(reference, device: device)
        let actualSamples = try samples(actual, device: device)
        // The old image importer may compress/color-convert its texture. Compare
        // orientation and dominant color rather than demanding identical quantization.
        func dominantChannels(_ pixels: [UInt8]) -> [Int] {
            [0, 3].map { start in
                (0..<3).max(by: { pixels[start + $0] < pixels[start + $1] })!
            }
        }
        #expect(dominantChannels(actualSamples) == dominantChannels(referenceSamples))
        #expect(actualSamples[0] > 240 && actualSamples[5] > 240)
        #expect(actualSamples[2] < 16 && actualSamples[3] < 16)
    }

    @Test func calibrationRequiresTwentyValidExchangesAndSelectsMinimumNetDelay() throws {
        var calibration = VideoClockCalibration()
        let invalid = calibration.observe(t1: 1, t2: 2, t3: 9, t4: 2)
        #expect(invalid == nil)
        for n in 0..<19 {
            let t = Double(n * 100)
            // The narrowest round trip is 2 ms, after subtracting 3 ms of server work.
            let oneWay = n == 0 ? 1.0 : 10.0
            let partial = calibration.observe(t1: t, t2: t + 80 + oneWay, t3: t + 83 + oneWay,
                                              t4: t + 3 + 2 * oneWay)
            #expect(partial == nil)
        }
        let completed = calibration.observe(t1: 2000, t2: 2090, t3: 2093, t4: 2023)
        let clock = try #require(completed)
        #expect(clock.offsetMs == 80)
        #expect(clock.boundMs == 1)
        #expect(clock.isFresh(at: 2024))
        #expect(!clock.isFresh(at: 2023 + 180_001))
    }

    @Test func previewAndThrottleDropCannotRestoreLiveSight() throws {
        let model = AppModel()
        let first = try frame(1)
        model.receiveDecodedFrame(first)
        model.recordVideoFrameSubmitted(first, immersive: false)
        #expect(model.visualEvidence(at: ProcessInfo.processInfo.systemUptime).hardLost)
        let second = try frame(2)
        model.receiveDecodedFrame(second)
        model.recordThrottleDrop(second)
        #expect(model.visualEvidence(at: ProcessInfo.processInfo.systemUptime).hardLost)
        let third = try frame(3)
        model.receiveDecodedFrame(third)
        model.recordVideoFrameSubmitted(third)
        let now = ProcessInfo.processInfo.systemUptime
        #expect(!model.visualEvidence(at: now).hardLost)
        #expect(model.visualEvidence(at: now).frameAgeMs == nil)
        #expect(model.visualEvidence(at: now + 1.01).hardLost)
        model.liveViewportHidden()
        #expect(model.visualEvidence(at: now).hardLost)
    }

    private func referenceTexture(_ image: CGImage) throws -> TextureResource {
        try TextureResource(image: image, options: .init(semantic: .color, mipmapsMode: .none))
    }

    private func samples(_ resource: TextureResource, device: MTLDevice) throws -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: resource.pixelFormat,
            width: resource.width, height: resource.height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        try resource.copy(to: texture)
        #expect([MTLPixelFormat.bgra8Unorm_srgb, .rgba8Unorm_srgb, .bgra8Unorm, .rgba8Unorm].contains(resource.pixelFormat))
        var result: [UInt8] = []
        for y in [8, 24] {
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { buffer in
                texture.getBytes(buffer.baseAddress!, bytesPerRow: 4,
                    from: MTLRegionMake2D(16, y, 1, 1), mipmapLevel: 0)
            }
            if resource.pixelFormat == .bgra8Unorm_srgb || resource.pixelFormat == .bgra8Unorm {
                result += [pixel[2], pixel[1], pixel[0]]
            } else { result += Array(pixel.prefix(3)) }
        }
        return result
    }

    private func render(_ buffer: CVPixelBuffer, using renderer: ImmersiveVideoRenderer) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            do {
                if try !renderer.submit(buffer, completion: { succeeded, _ in continuation.resume(returning: succeeded) }) {
                    continuation.resume(returning: false)
                }
            } catch { continuation.resume(throwing: error) }
        }
    }
}
