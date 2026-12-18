import AVFoundation
import CoreImage
import CoreGraphics
import CoreMedia
import CoreVideo
import CoreVideo.CVPixelBuffer
import ImageIO
import UniformTypeIdentifiers

nonisolated struct VideoRecordingState {
    var directoryURL: URL
    var currentFileURL: URL?
    var lastCompletedFileURL: URL?
    var isRecording: Bool
    var statusText: String
    var writtenFrameCount = 0
    var droppedFrameCount = 0
    var isWaitingForFirstFrame = false
    var isFinishing = false
    var metadataURL: URL?
    var frameIndexURL: URL?
}

/// Local recording timing uses the Mac capture callback clock. It does not measure optical capture
/// latency, Vision Pro display time, or cross-device end-to-end latency.
nonisolated struct PanoramaRecordingMetadata: Codable {
    var schemaVersion = 1
    var recordingID: String
    var status: String
    var videoFileName: String
    var frameIndexFileName: String
    var requestedAtEpochSeconds: Double
    var firstFrameCaptureEpochSeconds: Double?
    var lastFrameCaptureEpochSeconds: Double?
    var finishedAtEpochSeconds: Double?
    var firstPresentationTimeSeconds: Double?
    var lastPresentationTimeSeconds: Double?
    var writtenFrameCount = 0
    var droppedBackpressureFrameCount = 0
    var droppedInvalidTimestampFrameCount = 0
    var droppedFormatChangeFrameCount = 0
    var width: Int?
    var height: Int?
    var errorDescription: String?
    var captureTimestampDefinition = "Mac wall clock at capture callback; not optical exposure time"
    var videoTimelineDefinition = "MP4 presentation time normalized to the first written frame"
}

// Mutable recording state is confined to queue; admission state is protected by admissionLock.
nonisolated final class PanoramaVideoRecorder: @unchecked Sendable {
    // Configure the callback before starting capture.
    var onStateChanged: ((VideoRecordingState) -> Void)?

    // Retain the capture buffer for the queued read. Capture providers must not mutate a
    // submitted buffer; AVCapture and the CVPixelBufferPool both respect retained ownership.
    private struct PendingFrame: @unchecked Sendable {
        let pixelBuffer: CVPixelBuffer
        let presentationTimeStamp: CMTime
        let captureTimestamp: Double?
    }

    private let fileManager: FileManager
    private let renderContext = CIContext()
    private let queue = DispatchQueue(label: "tsjy.video.recording")
    private let admissionLock = NSLock()
    private let pendingFrameSlots = DispatchSemaphore(value: 2)
    private var acceptsQueuedFrames = false
    private var droppedQueuedFrames = 0
    private let defaultOutputDirectory: URL
    private var outputDirectory: URL
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var armedOutputURL: URL?
    private var lastCompletedFileURL: URL?
    private var frameIndexURL: URL?
    private var metadataURL: URL?
    private var frameIndexHandle: FileHandle?
    private var metadata: PanoramaRecordingMetadata?
    private var lastPresentationTime: CMTime?
    private var isRecordingArmed = false
    private var hasStartedSession = false
    private var isFinishing = false
    private var statusText = "未录制"

    init(outputDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let directory = outputDirectory ?? Self.defaultRecordingDirectoryURL(fileManager: fileManager)
        self.defaultOutputDirectory = directory
        self.outputDirectory = directory
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var outputDirectoryURL: URL { queue.sync { outputDirectory } }
    var currentOutputURL: URL? { queue.sync { armedOutputURL } }
    var latestCompletedOutputURL: URL? { queue.sync { lastCompletedFileURL } }
    var isRecording: Bool { queue.sync { isRecordingArmed || writer != nil || isFinishing } }
    var recordingState: VideoRecordingState { queue.sync { stateLocked() } }

    func startRecording(filePrefix: String = "panorama-recording", outputDirectory: URL? = nil) throws -> URL {
        try queue.sync {
            guard !isRecordingArmed, writer == nil, !isFinishing else {
                throw recordingError(1, "录像已在进行中或正在结束")
            }
            let directory = outputDirectory ?? defaultOutputDirectory
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            self.outputDirectory = directory
            let timestamp = Self.fileTimestampFormatter.string(from: Date())
            let name = "\(Self.safeFilePrefix(filePrefix))_\(timestamp)_\(UUID().uuidString.prefix(8))"
            let fileURL = directory.appendingPathComponent(name).appendingPathExtension("mp4")
            let indexURL = directory.appendingPathComponent(name + "_frames.csv")
            let jsonURL = directory.appendingPathComponent(name + "_recording.json")
            let header = "frame_index,presentation_time_value,presentation_time_timescale,presentation_time_seconds,video_elapsed_seconds,mac_capture_epoch_seconds\n"
            try Data(header.utf8).write(to: indexURL, options: .withoutOverwriting)
            let handle: FileHandle
            do {
                handle = try FileHandle(forWritingTo: indexURL)
                try handle.seekToEnd()
            } catch {
                try? fileManager.removeItem(at: indexURL)
                throw error
            }
            frameIndexHandle = handle
            frameIndexURL = indexURL
            metadataURL = jsonURL
            metadata = PanoramaRecordingMetadata(
                recordingID: name,
                status: "waiting_for_frames",
                videoFileName: fileURL.lastPathComponent,
                frameIndexFileName: indexURL.lastPathComponent,
                requestedAtEpochSeconds: Date().timeIntervalSince1970
            )
            do { try persistMetadataLocked() } catch {
                try? handle.close()
                frameIndexHandle = nil
                try? fileManager.removeItem(at: indexURL)
                throw error
            }
            armedOutputURL = fileURL
            isRecordingArmed = true
            lastPresentationTime = nil
            hasStartedSession = false
            accountedQueuedDrops = 0
            statusText = "录制中 · 等待首帧"
            admissionLock.lock()
            droppedQueuedFrames = 0
            acceptsQueuedFrames = true
            admissionLock.unlock()
            publishStateLocked()
            return fileURL
        }
    }

    /// Synchronous compatibility entry point. Capture callbacks use enqueue instead so a slow
    /// encoder or disk cannot grow an unbounded queue or stall the capture callback.
    func append(pixelBuffer: CVPixelBuffer, at presentationTimeStamp: CMTime, captureTimestamp: Double? = nil) throws {
        try queue.sync {
            do { try appendLocked(pixelBuffer: pixelBuffer, at: presentationTimeStamp, captureTimestamp: captureTimestamp) }
            catch { failRecordingLocked(error); throw error }
        }
    }

    func enqueue(pixelBuffer: CVPixelBuffer, at presentationTimeStamp: CMTime, captureTimestamp: Double?) {
        admissionLock.lock()
        guard acceptsQueuedFrames else { admissionLock.unlock(); return }
        guard pendingFrameSlots.wait(timeout: .now()) == .success else {
            droppedQueuedFrames += 1
            admissionLock.unlock()
            return
        }
        let frame = PendingFrame(pixelBuffer: pixelBuffer, presentationTimeStamp: presentationTimeStamp, captureTimestamp: captureTimestamp)
        // Enqueue while holding the admission lock so stop is ordered after every accepted frame.
        queue.async {
            defer { self.pendingFrameSlots.signal() }
            do {
                try self.appendLocked(pixelBuffer: frame.pixelBuffer, at: frame.presentationTimeStamp, captureTimestamp: frame.captureTimestamp)
            } catch { self.failRecordingLocked(error) }
        }
        admissionLock.unlock()
    }

    func stopRecording() async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            admissionLock.lock()
            acceptsQueuedFrames = false
            queue.async {
                guard !self.isFinishing else {
                    continuation.resume(throwing: self.recordingError(8, "录像正在结束，请稍候"))
                    return
                }
                guard self.isRecordingArmed || self.writer != nil else {
                    continuation.resume(returning: nil)
                    return
                }
                self.isRecordingArmed = false
                self.isFinishing = true
                self.statusText = "正在结束录像"
                self.publishStateLocked()
                guard let finishWriter = self.writer, let input = self.writerInput,
                      let outputURL = self.armedOutputURL, (self.metadata?.writtenFrameCount ?? 0) > 0 else {
                    self.writer?.cancelWriting()
                    self.writer = nil
                    self.writerInput = nil
                    self.pixelBufferAdaptor = nil
                    if let url = self.armedOutputURL { try? self.fileManager.removeItem(at: url) }
                    self.metadata?.status = "no_frames"
                    self.metadata?.finishedAtEpochSeconds = Date().timeIntervalSince1970
                    self.refreshDroppedCountsLocked()
                    do {
                        try self.closeFrameIndexLocked()
                        try self.persistMetadataLocked()
                        self.armedOutputURL = nil
                        self.isFinishing = false
                        self.statusText = "已停止，未写入视频帧"
                        self.publishStateLocked()
                        continuation.resume(returning: nil)
                    } catch {
                        self.failRecordingLocked(error)
                        continuation.resume(throwing: error)
                    }
                    return
                }
                input.markAsFinished()
                finishWriter.finishWriting {
                    self.queue.async {
                        guard finishWriter.status == .completed else {
                            let error = finishWriter.error ?? self.recordingError(5, "结束录像失败")
                            self.failRecordingLocked(error)
                            continuation.resume(throwing: error)
                            return
                        }
                        self.writer = nil
                        self.writerInput = nil
                        self.pixelBufferAdaptor = nil
                        self.metadata?.status = "completed"
                        self.metadata?.finishedAtEpochSeconds = Date().timeIntervalSince1970
                        self.refreshDroppedCountsLocked()
                        do {
                            try self.closeFrameIndexLocked()
                            try self.persistMetadataLocked()
                            self.lastCompletedFileURL = outputURL
                            self.armedOutputURL = nil
                            self.isFinishing = false
                            self.statusText = "已结束: \(outputURL.lastPathComponent)"
                            self.publishStateLocked()
                            continuation.resume(returning: outputURL)
                        } catch {
                            self.failRecordingLocked(error, removeVideo: false)
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
            admissionLock.unlock()
        }
    }

    private func appendLocked(pixelBuffer: CVPixelBuffer, at pts: CMTime, captureTimestamp: Double?) throws {
        guard isRecordingArmed, !isFinishing else { return }
        let seconds = CMTimeGetSeconds(pts)
        guard pts.isValid, seconds.isFinite,
              lastPresentationTime.map({ CMTimeCompare(pts, $0) > 0 }) ?? true else {
            metadata?.droppedInvalidTimestampFrameCount += 1
            return
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        if let expectedWidth = metadata?.width, let expectedHeight = metadata?.height,
           width != expectedWidth || height != expectedHeight {
            metadata?.droppedFormatChangeFrameCount += 1
            return
        }
        if writer == nil { try prepareWriterIfNeeded(firstPixelBuffer: pixelBuffer) }
        guard let writer, let writerInput, let pixelBufferAdaptor else { return }
        guard writer.status != .failed else { throw writer.error ?? recordingError(2, "录像写入失败") }
        if writer.status == .unknown {
            guard writer.startWriting() else { throw writer.error ?? recordingError(2, "录像写入无法启动") }
        }
        guard writerInput.isReadyForMoreMediaData else {
            metadata?.droppedBackpressureFrameCount += 1
            return
        }
        guard let recordingBuffer = makeRecordingPixelBuffer(from: pixelBuffer, adaptor: pixelBufferAdaptor) else {
            throw recordingError(3, "无法创建录像缓冲区")
        }
        if !hasStartedSession {
            writer.startSession(atSourceTime: pts)
            hasStartedSession = true
        }
        guard pixelBufferAdaptor.append(recordingBuffer, withPresentationTime: pts) else {
            throw writer.error ?? recordingError(4, "无法写入录像帧")
        }
        let isFirstFrame = (metadata?.writtenFrameCount ?? 0) == 0
        let validCaptureTimestamp = captureTimestamp.flatMap { $0.isFinite ? $0 : nil }
        if isFirstFrame {
            metadata?.firstPresentationTimeSeconds = seconds
            metadata?.firstFrameCaptureEpochSeconds = validCaptureTimestamp
            metadata?.status = "recording"
            statusText = "录制中"
        }
        metadata?.writtenFrameCount += 1
        metadata?.lastPresentationTimeSeconds = seconds
        metadata?.lastFrameCaptureEpochSeconds = validCaptureTimestamp
        lastPresentationTime = pts
        let elapsed = seconds - (metadata?.firstPresentationTimeSeconds ?? seconds)
        let captureText = validCaptureTimestamp.map { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? ""
        let row = "\(metadata?.writtenFrameCount ?? 0),\(pts.value),\(pts.timescale),\(Self.number(seconds)),\(Self.number(elapsed)),\(captureText)\n"
        try frameIndexHandle?.write(contentsOf: Data(row.utf8))
        if isFirstFrame { try persistMetadataLocked() }
        if isFirstFrame || (metadata?.writtenFrameCount ?? 0) % 30 == 0 { publishStateLocked() }
    }

    private func prepareWriterIfNeeded(firstPixelBuffer: CVPixelBuffer) throws {
        guard let outputURL = armedOutputURL else { throw recordingError(6, "未设置录像输出路径") }
        let width = CVPixelBufferGetWidth(firstPixelBuffer)
        let height = CVPixelBufferGetHeight(firstPixelBuffer)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(width * height * 8, 8_000_000),
                AVVideoMaxKeyFrameIntervalKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw recordingError(7, "录像输入通道不可用") }
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
        )
        self.writer = writer
        self.writerInput = input
        self.pixelBufferAdaptor = adaptor
        metadata?.width = width
        metadata?.height = height
    }

    private func stateLocked() -> VideoRecordingState {
        refreshDroppedCountsLocked()
        let frameCount = metadata?.writtenFrameCount ?? 0
        return VideoRecordingState(
            directoryURL: outputDirectory,
            currentFileURL: armedOutputURL,
            lastCompletedFileURL: lastCompletedFileURL,
            isRecording: isRecordingArmed || writer != nil || isFinishing,
            statusText: statusText,
            writtenFrameCount: frameCount,
            droppedFrameCount: (metadata?.droppedBackpressureFrameCount ?? 0) + (metadata?.droppedInvalidTimestampFrameCount ?? 0) + (metadata?.droppedFormatChangeFrameCount ?? 0),
            isWaitingForFirstFrame: isRecordingArmed && frameCount == 0,
            isFinishing: isFinishing,
            metadataURL: metadataURL,
            frameIndexURL: frameIndexURL
        )
    }

    private func publishStateLocked() { onStateChanged?(stateLocked()) }

    private func refreshDroppedCountsLocked() {
        admissionLock.lock()
        let totalQueuedDrops = droppedQueuedFrames
        admissionLock.unlock()
        // Keep admission drops separate until computing snapshots so they are not counted twice.
        let priorQueuedDrops = accountedQueuedDrops
        if totalQueuedDrops >= priorQueuedDrops {
            metadata?.droppedBackpressureFrameCount += totalQueuedDrops - priorQueuedDrops
        }
        accountedQueuedDrops = totalQueuedDrops
    }
    private var accountedQueuedDrops = 0

    private func persistMetadataLocked() throws {
        guard let metadata, let metadataURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(metadata).write(to: metadataURL, options: .atomic)
    }

    private func closeFrameIndexLocked() throws {
        guard let handle = frameIndexHandle else { return }
        frameIndexHandle = nil
        try handle.synchronize()
        try handle.close()
    }

    private func failRecordingLocked(_ error: Error, removeVideo: Bool = true) {
        admissionLock.lock()
        acceptsQueuedFrames = false
        admissionLock.unlock()
        writer?.cancelWriting()
        writer = nil
        writerInput = nil
        pixelBufferAdaptor = nil
        isRecordingArmed = false
        isFinishing = false
        try? closeFrameIndexLocked()
        metadata?.status = "failed"
        metadata?.errorDescription = error.localizedDescription
        metadata?.finishedAtEpochSeconds = Date().timeIntervalSince1970
        refreshDroppedCountsLocked()
        try? persistMetadataLocked()
        if removeVideo, let url = armedOutputURL { try? fileManager.removeItem(at: url) }
        armedOutputURL = nil
        statusText = "录像失败: \(error.localizedDescription)"
        publishStateLocked()
    }

    private func makeRecordingPixelBuffer(from sourceBuffer: CVPixelBuffer, adaptor: AVAssetWriterInputPixelBufferAdaptor) -> CVPixelBuffer? {
        var targetBuffer: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool {
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &targetBuffer)
            guard status == kCVReturnSuccess else { return nil }
        } else {
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault, CVPixelBufferGetWidth(sourceBuffer), CVPixelBufferGetHeight(sourceBuffer),
                kCVPixelFormatType_32BGRA,
                [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &targetBuffer
            )
            guard status == kCVReturnSuccess else { return nil }
        }
        guard let targetBuffer else { return nil }
        renderContext.render(CIImage(cvPixelBuffer: sourceBuffer), to: targetBuffer)
        return targetBuffer
    }

    private func recordingError(_ code: Int, _ description: String) -> NSError {
        NSError(domain: "tsjy.recorder", code: code, userInfo: [NSLocalizedDescriptionKey: description])
    }

    private static func number(_ value: Double) -> String {
        String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func safeFilePrefix(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitized = String(value.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : "_" }.prefix(80))
        return sanitized.trimmingCharacters(in: CharacterSet(charactersIn: "_-")).isEmpty ? "panorama-recording" : sanitized
    }

    private static func defaultRecordingDirectoryURL(fileManager: FileManager) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("tsjy/video-recordings", isDirectory: true)
    }

    private static let fileTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        return formatter
    }()
}

final class CameraCaptureService: NSObject {
    var onEncodedFrame: ((EncodedVideoFrame) -> Void)?
    var onVideoConfiguration: ((VideoConfiguration) -> Void)?
    var onDevicesChanged: (([CameraDeviceInfo]) -> Void)?
    var onStatus: ((String) -> Void)?
    var onPreviewFrames: ((CGImage?, CGImage?) -> Void)?
    var onInspectionImage: (@MainActor (CGImage, TimeInterval) -> Void)?
    var onRecordingStateChanged: ((VideoRecordingState) -> Void)?

    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "tsjy.camera.capture")
    private let ffmpegQueue = DispatchQueue(label: "tsjy.camera.ffmpeg")
    private let preferredCaptureFPS = 30.0
    private var configuredDeviceID: String?
    private var onlySampling = false
    private(set) var sceneSource = ""
    private(set) var sceneCameraName = ""
    private var latestDevices: [CameraDeviceInfo] = []
    private var captureCadence = VideoCaptureCadence()
    private let encoder = H264VideoEncoder()
    private var lastPreviewEmission: CFTimeInterval = 0
    private let previewInterval: CFTimeInterval = 1.0 / 4.0
    private let ffmpegPreviewInterval: CFTimeInterval = 1.0 / 6.0
    private let context = CIContext()
    private var savedDebugFrameCount = 0
    private let debugFramesDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("tsjy-raw-frames", isDirectory: true)
    private var preferredOutputPixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    private var loggedFirstCaptureFrame = false
    private let inputPriorityPreset = AVCaptureSession.Preset(rawValue: "AVCaptureSessionPresetInputPriority")
    private var ffmpegProcess: Process?
    private var ffmpegFrameIndex: Int64 = 0
    private var currentCaptureMode = "AVCapture"
    private var ffmpegPixelBufferPool: CVPixelBufferPool?
    private var ffmpegOutputHandle: FileHandle?
    private var ffmpegErrorHandle: FileHandle?
    private var selectedQualityMode: VideoQualityMode = .fullHD
    private let recorder = PanoramaVideoRecorder()

    override init() {
        super.init()
        recorder.onStateChanged = { [weak self] state in
            DispatchQueue.main.async { self?.onRecordingStateChanged?(state) }
        }
        encoder.onEncodedFrame = { [weak self] frame in
            self?.onEncodedFrame?(frame)
        }
        encoder.onConfiguration = { [weak self] configuration in
            self?.onVideoConfiguration?(configuration)
        }
        publishRecordingState()
    }

    var recordingState: VideoRecordingState { recorder.recordingState }

    func requestKeyframe() { encoder.requestKeyframe() }

    func startRecording(filePrefix: String = "panorama-recording", outputDirectory: URL? = nil) throws -> URL {
        try recorder.startRecording(filePrefix: filePrefix, outputDirectory: outputDirectory)
    }

    func stopRecording() async throws -> URL? {
        try await recorder.stopRecording()
    }

    private func publishRecordingState() {
        DispatchQueue.main.async {
            self.onRecordingStateChanged?(self.recordingState)
        }
    }

    func refreshDevices() async throws -> [CameraDeviceInfo] {
        let authorized = await requestAccessIfNeeded()
        guard authorized else {
            throw NSError(domain: "tsjy.camera", code: 1, userInfo: [NSLocalizedDescriptionKey: "未授予摄像头权限"])
        }

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera],
            mediaType: .video,
            position: .unspecified
        )
        let devices = discovery.devices.map { CameraDeviceInfo(id: $0.uniqueID, name: $0.localizedName) }
        latestDevices = devices.sorted { lhs, rhs in
            if lhs.name.localizedCaseInsensitiveContains("insta360") { return true }
            if rhs.name.localizedCaseInsensitiveContains("insta360") { return false }
            return lhs.name < rhs.name
        }
        onDevicesChanged?(latestDevices)
        return latestDevices
    }

    func supportedFormats(deviceID: String?) -> [CameraFormatInfo] {
        guard let device = resolveDevice(deviceID: deviceID) else { return [] }
        return device.formats
            .map {
                let dimensions = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                let subtype = CMFormatDescriptionGetMediaSubType($0.formatDescription)
                let maxFPS = $0.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
                return CameraFormatInfo(
                    width: Int(dimensions.width),
                    height: Int(dimensions.height),
                    pixelFormat: fourCCString(subtype),
                    maxFPS: maxFPS
                )
            }
            .sorted { lhs, rhs in
                let lhsPixels = lhs.width * lhs.height
                let rhsPixels = rhs.width * rhs.height
                if lhsPixels != rhsPixels { return lhsPixels > rhsPixels }
                if lhs.isPanoramaCandidate != rhs.isPanoramaCandidate { return lhs.isPanoramaCandidate }
                return lhs.maxFPS > rhs.maxFPS
            }
    }

    func start(deviceID: String?, qualityMode: VideoQualityMode, sceneOnly: Bool = false) async throws {
        guard let device = resolveDevice(deviceID: deviceID) else {
            throw NSError(domain: "tsjy.camera", code: 2, userInfo: [NSLocalizedDescriptionKey: "未找到可用摄像头"])
        }
        stop()
        guard !sceneOnly || (device.uniqueID == deviceID && device.localizedName.localizedCaseInsensitiveContains("insta360")) else {
            throw NSError(domain:"tsjy.scene",code:1,userInfo:[NSLocalizedDescriptionKey:"请重新连接指定的 Insta360。"])
        }
        onlySampling = sceneOnly
        sceneSource = UUID().uuidString
        sceneCameraName = device.localizedName
        configuredDeviceID = device.uniqueID
        selectedQualityMode = qualityMode
        savedDebugFrameCount = 0
        loggedFirstCaptureFrame = false
        if !onlySampling { prepareDebugFramesDirectory() }
        encoder.setPreferredQualityMode(qualityMode)

        if device.localizedName.localizedCaseInsensitiveContains("insta360"),
           try startFFmpegCaptureIfPossible(deviceName: device.localizedName, qualityMode: qualityMode) {
            return
        }

        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw NSError(domain: "tsjy.camera", code: 3, userInfo: [NSLocalizedDescriptionKey: "无法添加摄像头输入"])
        }
        session.addInput(input)

        if session.canSetSessionPreset(inputPriorityPreset) {
            session.sessionPreset = inputPriorityPreset
            onStatus?("已启用输入优先采集模式")
        } else {
            onStatus?("当前系统不支持输入优先 preset，继续使用默认协商")
        }

        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
            throw NSError(domain: "tsjy.camera", code: 4, userInfo: [NSLocalizedDescriptionKey: "无法添加视频输出"])
        }
        session.addOutput(output)

        let selectedFormat = try selectPreferredFormat(for: device, targetMode: qualityMode)
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: preferredOutputPixelFormat
        ]

        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(0) {
            connection.videoRotationAngle = 0
        }
        session.commitConfiguration()

        if !session.isRunning {
            session.startRunning()
        }

        let activeDimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let dimensions = CMVideoFormatDescriptionGetDimensions(selectedFormat.formatDescription)
        let selectedSubtype = fourCCString(CMFormatDescriptionGetMediaSubType(selectedFormat.formatDescription))
        let activeSubtype = fourCCString(CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription))
        onStatus?("目标格式 \(dimensions.width)x\(dimensions.height) \(selectedSubtype)  档位 \(qualityMode.displayName)")
        onStatus?("实际 activeFormat \(activeDimensions.width)x\(activeDimensions.height) \(activeSubtype)")
        onStatus?("正在采集 \(device.localizedName)")
    }

    func stop(notify: Bool = true) {
        if recorder.isRecording {
            Task { [weak self] in
                _ = try? await self?.stopRecording()
            }
        }
        sceneSource = ""; sceneCameraName = ""
        stopFFmpegCapture()
        if session.isRunning {
            session.stopRunning()
        }
        encoder.stop()
        output.setSampleBufferDelegate(nil, queue: nil)
        if notify {
            onStatus?("摄像头已停止")
        }
    }

    private func requestAccessIfNeeded() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            return false
        }
    }

    private func resolveDevice(deviceID: String?) -> AVCaptureDevice? {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera],
            mediaType: .video,
            position: .unspecified
        )
        let devices = discovery.devices
        if let deviceID, let match = devices.first(where: { $0.uniqueID == deviceID }) {
            return match
        }
        if let insta = devices.first(where: { $0.localizedName.localizedCaseInsensitiveContains("insta360") }) {
            return insta
        }
        return devices.first
    }

    private func startFFmpegCaptureIfPossible(deviceName: String, qualityMode: VideoQualityMode) throws -> Bool {
        guard let ffmpegPath = resolveFFmpegPath() else {
            onStatus?("未找到 ffmpeg，回退到 AVCapture")
            return false
        }

        let inputWidth = qualityMode.captureWidth
        let inputHeight = qualityMode.captureHeight
        let outputWidth = qualityMode.outputWidth
        let outputHeight = qualityMode.outputHeight
        let bytesPerRow = outputWidth * 2
        let frameByteCount = bytesPerRow * outputHeight
        ffmpegFrameIndex = 0
        currentCaptureMode = "FFmpeg"
        captureCadence = VideoCaptureCadence()
        lastPreviewEmission = 0
        ffmpegPixelBufferPool = makePixelBufferPool(width: outputWidth, height: outputHeight)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        process.arguments = [
            "-nostdin",
            "-loglevel", "warning",
            "-fflags", "nobuffer",
            "-flags", "low_delay",
            "-f", "avfoundation",
            "-framerate", "30",
            "-video_size", "\(inputWidth)x\(inputHeight)",
            "-pixel_format", "uyvy422",
            "-i", "\(deviceName):none",
            "-an",
            "-vf", "fps=\(qualityMode.targetFPS),scale=\(outputWidth):\(outputHeight):flags=fast_bilinear,format=uyvy422",
            "-fps_mode", "passthrough",
            "-f", "rawvideo",
            "-pix_fmt", "uyvy422",
            "pipe:1"
        ]

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        ffmpegOutputHandle = stdout.fileHandleForReading
        ffmpegErrorHandle = stderr.fileHandleForReading

        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            DispatchQueue.main.async {
                self?.onStatus?("ffmpeg: \(trimmed)")
            }
        }

        try process.run()
        ffmpegProcess = process
        onStatus?("已切换为 ffmpeg 采集 \(inputWidth)x\(inputHeight) -> \(outputWidth)x\(outputHeight) uyvy422")

        let run = sceneSource
        let handle = stdout.fileHandleForReading
        ffmpegQueue.async { [weak self] in
            guard let self else { return }
            var frameBuffer = Data(capacity: frameByteCount)
            var shouldStop = false

            while process.isRunning && !shouldStop {
                autoreleasepool {
                    let remaining = frameByteCount - frameBuffer.count
                    guard remaining > 0 else {
                        self.handleFFmpegFrame(
                            frameBuffer, run: run,
                            width: outputWidth,
                            height: outputHeight,
                            bytesPerRow: bytesPerRow
                        )
                        frameBuffer.removeAll(keepingCapacity: true)
                        return
                    }

                    let chunkSize = min(remaining, 1_048_576)
                    guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                        shouldStop = true
                        return
                    }
                    frameBuffer.append(chunk)

                    if frameBuffer.count == frameByteCount {
                        self.handleFFmpegFrame(
                            frameBuffer, run: run,
                            width: outputWidth,
                            height: outputHeight,
                            bytesPerRow: bytesPerRow
                        )
                        frameBuffer.removeAll(keepingCapacity: true)
                    } else if frameBuffer.count > frameByteCount {
                        frameBuffer.removeAll(keepingCapacity: true)
                        DispatchQueue.main.async {
                            self.onStatus?("ffmpeg 帧缓冲错位，已重置")
                        }
                    }
                }
            }
        }

        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                self?.onStatus?("ffmpeg 采集结束 exit=\(proc.terminationStatus)")
            }
        }
        return true
    }

    private func stopFFmpegCapture() {
        ffmpegErrorHandle?.readabilityHandler = nil
        try? ffmpegOutputHandle?.close()
        try? ffmpegErrorHandle?.close()
        ffmpegOutputHandle = nil
        ffmpegErrorHandle = nil
        ffmpegProcess?.terminate()
        ffmpegProcess = nil
        ffmpegPixelBufferPool = nil
    }

    private func resolveFFmpegPath() -> String? {
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg",
            "/bin/ffmpeg"
        ]
        return candidates.first(where: { FileManager.default.fileExists(atPath: $0) })
    }

    private func handleFFmpegFrame(_ frameData: Data, run: String, width: Int, height: Int, bytesPerRow: Int) {
        let captureTimestamp = Date().timeIntervalSince1970
        let captureUptimeMs = ProcessInfo.processInfo.systemUptime * 1000
        let now = CACurrentMediaTime()
        guard run == sceneSource else {return}
        // FFmpeg has already selected the output cadence; pipe-read jitter must not drop frames.

        guard let pixelBuffer = makePixelBuffer(from: frameData, width: width, height: height, bytesPerRow: bytesPerRow) else {
            return
        }

        ffmpegFrameIndex += 1
        let pts = CMTime(value: ffmpegFrameIndex, timescale: CMTimeScale(selectedQualityMode.targetFPS))
        let duration = CMTime(value: 1, timescale: CMTimeScale(selectedQualityMode.targetFPS))

        if !loggedFirstCaptureFrame {
            loggedFirstCaptureFrame = true
            DispatchQueue.main.async {
                self.onStatus?("首帧捕获 \(width)x\(height) uyvy422 via ffmpeg")
            }
        }

        if now - lastPreviewEmission >= ffmpegPreviewInterval {
            lastPreviewEmission = now
            let rawCI = CIImage(cvPixelBuffer: pixelBuffer)
            let rawCG = context.createCGImage(rawCI, from: rawCI.extent)
            if let rawCG, !onlySampling {
                saveDebugFrameIfNeeded(rawCG)
            }
            DispatchQueue.main.async {
                guard self.sceneSource == run, !run.isEmpty else { return }
                self.onPreviewFrames?(rawCG, rawCG)
                if let rawCG { self.onInspectionImage?(rawCG, captureTimestamp) }
            }
        }

        guard !onlySampling else {return}
        encoder.encode(
            pixelBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            wallClockTimestamp: captureTimestamp, captureUptimeMs: captureUptimeMs
        )
        recorder.enqueue(pixelBuffer: pixelBuffer, at: pts, captureTimestamp: captureTimestamp)
    }

    private func makePixelBuffer(from frameData: Data, width: Int, height: Int, bytesPerRow: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        if let pool = ffmpegPixelBufferPool {
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
            guard status == kCVReturnSuccess else { return nil }
        } else {
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_422YpCbCr8,
                [
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:]
                ] as CFDictionary,
                &pixelBuffer
            )
            guard status == kCVReturnSuccess else { return nil }
        }
        guard let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        frameData.withUnsafeBytes { bytes in
            guard let source = bytes.baseAddress else { return }
            memcpy(baseAddress, source, min(frameData.count, bytesPerRow * height))
        }
        return pixelBuffer
    }

    private func makePixelBufferPool(width: Int, height: Int) -> CVPixelBufferPool? {
        var pool: CVPixelBufferPool?
        let attributes: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 6
        ]
        let pixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_422YpCbCr8,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let status = CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            attributes as CFDictionary,
            pixelAttributes as CFDictionary,
            &pool
        )
        return status == kCVReturnSuccess ? pool : nil
    }

    private func selectPreferredFormat(for device: AVCaptureDevice, targetMode: VideoQualityMode) throws -> AVCaptureDevice.Format {
        let formats = device.formats
        guard let preferred = formats.max(by: { formatScore($0, targetMode: targetMode) < formatScore($1, targetMode: targetMode) }) else {
            throw NSError(domain: "tsjy.camera", code: 5, userInfo: [NSLocalizedDescriptionKey: "摄像头没有可用格式"])
        }

        try device.lockForConfiguration()
        device.activeFormat = preferred
        device.unlockForConfiguration()

        preferredOutputPixelFormat = CMFormatDescriptionGetMediaSubType(preferred.formatDescription)
        return preferred
    }

    private func formatScore(_ format: AVCaptureDevice.Format, targetMode: VideoQualityMode) -> Int {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let width = Int(dimensions.width)
        let height = Int(dimensions.height)
        let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
        let fps = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        let pixels = width * height
        let aspectRatio = height > 0 ? Double(width) / Double(height) : 0
        let widthDelta = abs(width - targetMode.captureWidth)
        let heightDelta = abs(height - targetMode.captureHeight)
        let exactMatch = width == targetMode.captureWidth && height == targetMode.captureHeight

        var score = pixels
        if exactMatch {
            score += 2_000_000_000
        } else {
            score -= widthDelta * 200_000
            score -= heightDelta * 200_000
        }
        if abs(aspectRatio - 2.0) < 0.05 {
            score += 1_000_000_000
        }
        if subtype == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange {
            score += 100_000_000
        } else if subtype == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange {
            score += 80_000_000
        }
        if fps >= preferredCaptureFPS {
            score += 10_000_000
        } else {
            score += Int(fps * 100_000)
        }
        return score
    }

    private func prepareDebugFramesDirectory() {
        try? FileManager.default.createDirectory(at: debugFramesDirectory, withIntermediateDirectories: true)
        let existingFiles = (try? FileManager.default.contentsOfDirectory(at: debugFramesDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in existingFiles {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func saveDebugFrameIfNeeded(_ image: CGImage) {
        guard savedDebugFrameCount < 3 else { return }
        savedDebugFrameCount += 1
        let url = debugFramesDirectory.appendingPathComponent(String(format: "raw_frame_%03d.png", savedDebugFrameCount))
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        if CGImageDestinationFinalize(destination) {
            onStatus?("已保存原始帧 \(url.lastPathComponent)")
        }
    }

    private func fourCCString(_ value: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff)
        ]
        let string = String(bytes: bytes, encoding: .macOSRoman) ?? "\(value)"
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "\(value)" : trimmed
    }
}

extension CameraCaptureService: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let captureTimestamp = Date().timeIntervalSince1970
        let captureUptimeMs = ProcessInfo.processInfo.systemUptime * 1000
        let now = CACurrentMediaTime()
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard captureCadence.shouldEmit(at: pts.isValid && pts.isNumeric ? pts.seconds : now,
                                        framesPerSecond: selectedQualityMode.targetFPS) else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if !loggedFirstCaptureFrame {
            loggedFirstCaptureFrame = true
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            let pixelFormat = fourCCString(CVPixelBufferGetPixelFormatType(pixelBuffer))
            DispatchQueue.main.async {
                self.onStatus?("首帧捕获 \(width)x\(height) \(pixelFormat)")
            }
        }

        let run = sceneSource
        if now - lastPreviewEmission >= previewInterval {
            lastPreviewEmission = now
            let rawCI = CIImage(cvPixelBuffer: pixelBuffer)
            let rawCG = context.createCGImage(rawCI, from: rawCI.extent)
            if let rawCG, !onlySampling {
                saveDebugFrameIfNeeded(rawCG)
            }
            
            DispatchQueue.main.async {
                guard self.sceneSource == run, !run.isEmpty else { return }
                self.onPreviewFrames?(rawCG, rawCG)
                if let rawCG { self.onInspectionImage?(rawCG, captureTimestamp) }
            }
        }

        guard !onlySampling else {return}
        encoder.encode(
            pixelBuffer: pixelBuffer,
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            duration: CMSampleBufferGetDuration(sampleBuffer),
            wallClockTimestamp: captureTimestamp, captureUptimeMs: captureUptimeMs
        )
        recorder.enqueue(pixelBuffer: pixelBuffer, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer), captureTimestamp: captureTimestamp)
    }
}
