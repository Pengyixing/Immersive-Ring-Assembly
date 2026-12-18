import CoreImage
import CoreMedia
import Foundation
import VideoToolbox

final class FrameDecodeService {
    struct DecodedFrame {
        let sequence: UInt64
        let frameTimestamp: TimeInterval
        let latency: TimeInterval
        let receiveTimestamp: TimeInterval
        let decodeFinishTimestamp: TimeInterval
        let size: CGSize
        let pixelBuffer: CVPixelBuffer
        var captureUptimeMs: Double? = nil
        var decodeUptimeMs: Double = ProcessInfo.processInfo.systemUptime * 1000
    }

    var onDecodedFrame: ((DecodedFrame) -> Void)?
    var onPreviewFrame: ((DecodedFrame, CGImage) -> Void)?
    var onFrameDropped: ((UInt64) -> Void)?
    var onKeyframeNeeded: (() -> Void)?

    private let queue = DispatchQueue(label: "tsjy.frame.decode", qos: .userInitiated)
    private let ciContext = CIContext()
    private let previewQueue = DispatchQueue(label: "tsjy.frame.preview", qos: .utility)
    private var previewInFlight = false
    private var frames = H264FrameQueue<FrameSnapshot>()
    private var inFlightSequence: UInt64?
    private let generationLock = NSLock()
    private var generation = UUID()
    private var decoderGeneration: UUID?
    private var lastPreviewTime: TimeInterval = 0
    private var currentConfiguration: VideoConfiguration?
    private var formatDescription: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?

    private func currentGeneration() -> UUID {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generation
    }

    private func advanceGeneration() -> UUID {
        generationLock.lock()
        defer { generationLock.unlock() }
        generation = UUID()
        return generation
    }

    func reset() {
        let token = advanceGeneration()
        queue.async {
            guard self.currentGeneration() == token else { return }
            self.decoderGeneration = token
            self.inFlightSequence = nil
            _ = self.frames.reset()
            self.currentConfiguration = nil
            self.invalidateDecoder()
        }
    }

    func update(configuration: VideoConfiguration) {
        let token = advanceGeneration()
        queue.async {
            guard self.currentGeneration() == token else { return }
            self.decoderGeneration = token
            self.inFlightSequence = nil
            self.reportDrops(self.frames.reset())
            self.currentConfiguration = configuration
            self.rebuildDecoder(configuration: configuration)
            self.onKeyframeNeeded?()
        }
    }

    func enqueue(frame: FrameSnapshot) {
        let token = currentGeneration()
        queue.async {
            guard self.currentGeneration() == token else { return }
            self.handle(self.frames.enqueue(frame, sequence: frame.sequence, isKeyframe: frame.isKeyframe))
            self.processNext()
        }
    }

    private func reportDrops(_ dropped: [FrameSnapshot]) {
        for frame in dropped { onFrameDropped?(frame.sequence) }
    }

    private func handle(_ update: H264FrameQueue<FrameSnapshot>.Update) {
        reportDrops(update.dropped)
        if update.needsKeyframe { onKeyframeNeeded?() }
    }

    private func processNext() {
        guard let decoderGeneration, decoderGeneration == currentGeneration(),
              inFlightSequence == nil, let session = decompressionSession,
              let formatDescription else { return }
        let (next, update) = frames.pop()
        handle(update)
        guard let frame = next else { return }
        guard frame.codec == "h264",
              let sampleBuffer = makeSampleBuffer(from: frame, formatDescription: formatDescription) else {
            onFrameDropped?(frame.sequence)
            reportDrops(frames.reset())
            onKeyframeNeeded?()
            return
        }
        inFlightSequence = frame.sequence
        let context = Unmanaged.passRetained(DecodeContext(frame: frame, generation: decoderGeneration, decoder: self))
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sampleBuffer, flags: [._EnableAsynchronousDecompression],
            frameRefcon: context.toOpaque(), infoFlagsOut: nil
        )
        if status != noErr {
            context.release()
            inFlightSequence = nil
            onFrameDropped?(frame.sequence)
            reportDrops(frames.reset())
            onKeyframeNeeded?()
        }
        // Release the slot only from the decode completion, never from a defer here.
    }

    private func rebuildDecoder(configuration: VideoConfiguration) {
        invalidateDecoder()
        guard configuration.codec == "h264",
              configuration.parameterSets.count >= 2,
              let sps = Data(base64Encoded: configuration.parameterSets[0]),
              let pps = Data(base64Encoded: configuration.parameterSets[1]),
              !sps.isEmpty, !pps.isEmpty else {
            return
        }

        var formatDescription: CMFormatDescription?
        let status = sps.withUnsafeBytes { spsBytes in
            pps.withUnsafeBytes { ppsBytes in
                let parameterSetPointers: [UnsafePointer<UInt8>] = [
                    spsBytes.bindMemory(to: UInt8.self).baseAddress!,
                    ppsBytes.bindMemory(to: UInt8.self).baseAddress!
                ]
                let parameterSetSizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: parameterSetPointers,
                    parameterSetSizes: parameterSetSizes,
                    nalUnitHeaderLength: Int32(configuration.nalUnitHeaderLength),
                    formatDescriptionOut: &formatDescription
                )
            }
        }
        guard status == noErr, let formatDescription else {
            return
        }

        var callback = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: decompressionOutputCallback,
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        let pixelBufferAttributes: [NSString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]

        var session: VTDecompressionSession?
        let sessionStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: nil,
            imageBufferAttributes: pixelBufferAttributes as CFDictionary,
            outputCallback: &callback,
            decompressionSessionOut: &session
        )
        guard sessionStatus == noErr else { return }
        self.formatDescription = formatDescription
        self.decompressionSession = session
    }

    private func invalidateDecoder() {
        if let decompressionSession {
            VTDecompressionSessionWaitForAsynchronousFrames(decompressionSession)
            VTDecompressionSessionInvalidate(decompressionSession)
        }
        decompressionSession = nil
        formatDescription = nil
    }

    private func makeSampleBuffer(from frame: FrameSnapshot, formatDescription: CMVideoFormatDescription) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: frame.payload.count,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: frame.payload.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        let copyStatus = frame.payload.withUnsafeBytes { payloadBytes in
            guard let baseAddress = payloadBytes.baseAddress else { return kCMBlockBufferBadCustomBlockSourceErr }
            return CMBlockBufferReplaceDataBytes(with: baseAddress, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: frame.payload.count)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var timingInfo = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(max(currentConfiguration?.targetFPS ?? 20, 1))),
            presentationTimeStamp: CMTime(seconds: frame.timestamp, preferredTimescale: 1000),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        var sampleSize = frame.payload.count
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timingInfo,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        return sampleStatus == noErr ? sampleBuffer : nil
    }

    fileprivate func complete(imageBuffer: CVImageBuffer?, context: DecodeContext, status: OSStatus) {
        queue.async {
            guard context.generation == self.currentGeneration(),
                  self.inFlightSequence == context.frame.sequence else { return }
            guard status == noErr, let imageBuffer else {
                self.inFlightSequence = nil
                self.onFrameDropped?(context.frame.sequence)
                self.reportDrops(self.frames.reset())
                self.onKeyframeNeeded?()
                return
            }
            let decodeFinish = Date().timeIntervalSince1970
            let decoded = DecodedFrame(
                sequence: context.frame.sequence, frameTimestamp: context.frame.timestamp,
                latency: max(0, decodeFinish - context.frame.receiveTimestamp),
                receiveTimestamp: context.frame.receiveTimestamp, decodeFinishTimestamp: decodeFinish,
                size: CGSize(width: CVPixelBufferGetWidth(imageBuffer), height: CVPixelBufferGetHeight(imageBuffer)),
                pixelBuffer: imageBuffer, captureUptimeMs: context.frame.captureUptimeMs,
                decodeUptimeMs: ProcessInfo.processInfo.systemUptime * 1000
            )
            // At most one presentation callback is queued on the main thread.
            DispatchQueue.main.async {
                guard context.generation == self.currentGeneration() else { return }
                self.onDecodedFrame?(decoded)
                self.queue.async {
                    guard context.generation == self.currentGeneration() else { return }
                    self.inFlightSequence = nil
                    self.processNext()
                }
            }
            self.schedulePreview(decoded, generation: context.generation)
        }
    }

    private func schedulePreview(_ frame: DecodedFrame, generation: UUID) {
        let now = ProcessInfo.processInfo.systemUptime
        guard !previewInFlight, now - lastPreviewTime >= 1.0 / 6.0 else { return }
        previewInFlight = true
        lastPreviewTime = now
        previewQueue.async {
            let source = CIImage(cvPixelBuffer: frame.pixelBuffer)
            let scale = min(1, 960 / source.extent.width)
            let image = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            if let preview = self.ciContext.createCGImage(image, from: image.extent) {
                DispatchQueue.main.async {
                    guard self.currentGeneration() == generation else { return }
                    self.onPreviewFrame?(frame, preview)
                }
            }
            self.queue.async { self.previewInFlight = false }
        }
    }
}

private final class DecodeContext {
    let frame: FrameSnapshot
    let generation: UUID
    let decoder: FrameDecodeService

    init(frame: FrameSnapshot, generation: UUID, decoder: FrameDecodeService) {
        self.frame = frame
        self.generation = generation
        self.decoder = decoder
    }
}

private let decompressionOutputCallback: VTDecompressionOutputCallback = { decoderRef, frameRef, status, _, imageBuffer, _, _ in
    guard let frameRef else { return }
    let context = Unmanaged<DecodeContext>.fromOpaque(frameRef).takeRetainedValue()
    let decoder = context.decoder
    decoder.complete(imageBuffer: imageBuffer, context: context, status: status)
}
