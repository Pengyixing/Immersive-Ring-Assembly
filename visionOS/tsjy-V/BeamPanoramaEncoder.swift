import CoreImage
import Foundation
import VideoToolbox

/// One encoder per visible panorama. All VideoToolbox and image work runs off
/// the UI thread. A source change discards this session, including its last image.
nonisolated final class BeamPanoramaEncoder: @unchecked Sendable {
    struct Sample: Sendable {
        let config: VideoConfiguration
        let payload: Data
        let key: Bool
    }

    static let width = 1920, height = 960, fps = 20, bitrate = 6_000_000
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let queue = DispatchQueue(label: "tsjy.beam.panorama", qos: .userInitiated)
    private var session: VTCompressionSession?
    private var previous: CVPixelBuffer?

    // Passing nil repeats the last reduced library image, never a live frame.
    func encode(_ image: CIImage?, time: TimeInterval, forceKey: Bool,
                completion: @escaping @Sendable (Sample?) -> Void) {
        Self.queue.async { [self] in
            autoreleasepool {
                guard let session = self.session ?? prepare(),
                      let buffer = image.map({ render($0, session) }) ?? previous else {
                    completion(nil)
                    return
                }
                previous = buffer
                let properties = forceKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
                let pts = CMTime(seconds: time, preferredTimescale: 90_000)
                let result = VTCompressionSessionEncodeFrame(
                    session, imageBuffer: buffer, presentationTimeStamp: pts, duration: .invalid,
                    frameProperties: properties, infoFlagsOut: nil
                ) { status, flags, sample in
                    guard status == noErr, !flags.contains(.frameDropped), let sample else {
                        completion(nil)
                        return
                    }
                    completion(Self.read(sample))
                }
                guard result == noErr else {
                    VTCompressionSessionInvalidate(session)
                    self.session = nil
                    completion(nil)
                    return
                }
                // Static scenes and a paused player may never supply another
                // frame. Drain the current sample without waiting for a lookahead.
                VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: pts)
            }
        }
    }

    private func prepare() -> VTCompressionSession? {
        var created: VTCompressionSession?
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        guard VTCompressionSessionCreate(
            allocator: nil, width: Int32(Self.width), height: Int32(Self.height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created
        ) == noErr, let created else { return nil }
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AverageBitRate, value: Self.bitrate as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: Self.fps as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: Self.fps as CFNumber)
        guard VTCompressionSessionPrepareToEncodeFrames(created) == noErr else {
            VTCompressionSessionInvalidate(created)
            return nil
        }
        session = created
        return created
    }

    private func render(_ image: CIImage, _ session: VTCompressionSession) -> CVPixelBuffer? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite,
              let pool = VTCompressionSessionGetPixelBufferPool(session) else { return nil }
        var target: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target) == kCVReturnSuccess, let target else {
            return nil
        }
        let bounds = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        // Preserve the complete UV domain of the sphere, including both poles.
        let scaled = image.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: .init(scaleX: bounds.width / extent.width, y: bounds.height / extent.height))
        Self.context.render(scaled, to: target, bounds: bounds, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return target
    }

    private static func read(_ sample: CMSampleBuffer) -> Sample? {
        guard CMSampleBufferDataIsReady(sample), let format = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var count = 0
        var length: Int32 = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: &length
        ) == noErr, (2...8).contains(count) else { return nil }
        var sets: [String] = []
        for index in 0..<count {
            var address: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: index, parameterSetPointerOut: &address,
                parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            ) == noErr, let address, size > 0 else { return nil }
            sets.append(Data(bytes: address, count: size).base64EncodedString())
        }
        let size = CMBlockBufferGetDataLength(block)
        guard size > 0, size < BeamPacket.maximum else { return nil }
        var bytes = Data(count: size)
        let copied = bytes.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: raw.baseAddress!)
        }
        guard copied == noErr else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        let config = VideoConfiguration(codec: "h264", width: width, height: height,
                                        targetFPS: fps, bitrate: bitrate, nalUnitHeaderLength: Int(length),
                                        parameterSets: sets, streamName: "Beam")
        return Sample(config: config, payload: bytes, key: key)
    }

    deinit {
        if let session { VTCompressionSessionInvalidate(session) }
    }
}
