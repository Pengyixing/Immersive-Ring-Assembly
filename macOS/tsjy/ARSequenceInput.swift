@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

nonisolated struct ARSequenceFrame: @unchecked Sendable {
    let image: CGImage
    let time: Double
    let description: String
    let reading: ARSequenceReading
    var cameraEpoch: UUID? = nil
    var csv: String {
        String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), time)
            + ",\(image.width),\(image.height)," + reading.csv
    }
    static let columns = "时间_s,宽_px,高_px," + ARSequenceReading.columns
}

nonisolated enum ARInputError: LocalizedError {
    case invalid, empty
    var errorDescription: String? {
        switch self {
        case .invalid: "视频没有可用画面，或时长无效。请尝试本地 MP4 或 MOV。"
        case .empty: "未能读取七月样例。"
        }
    }
}

// Only decoded images and monotonically increasing presentation times enter
// process(). A different input gets its own actor and its own template.
actor ARSequenceInput {
    private var tracker = ARSequenceTracker()
    private var original: CGImage?
    private var generator: AVAssetImageGenerator?
    private var previousMovieTime = -Double.infinity
    static let rate = 8.0
    func open(_ url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, duration < 86400,
            try await !asset.loadTracks(withMediaType: .video).isEmpty
        else { throw ARInputError.invalid }
        let frames = AVAssetImageGenerator(asset: asset)
        frames.appliesPreferredTrackTransform = true
        frames.maximumSize = CGSize(width: 1920, height: 1920)
        frames.requestedTimeToleranceBefore = .zero
        frames.requestedTimeToleranceAfter = .zero
        generator = frames
        previousMovieTime = -.infinity
        tracker = ARSequenceTracker()
        return duration
    }
    func sample(_ index: Int) throws -> ARSequenceFrame {
        if original == nil, let url = Bundle.main.url(forResource: "AR七月泥水盾构", withExtension: "jpg") {
            original = ARImages.load(url, maximum: 2560)
        }
        guard let original else { throw ARInputError.empty }
        let f = try ARSequenceFixture.make(original, index: index)
        let t = Double(index) / ARSequenceFixture.fps
        let r = try tracker.process(f.image, time: t)
        return ARSequenceFrame(image: f.image, time: t, description: f.label, reading: r)
    }
    func movie(_ t: Double) async throws -> ARSequenceFrame? {
        guard let generator else { throw ARInputError.invalid }
        let (image, actual) = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 60000))
        try Task.checkCancellation()
        guard actual.seconds.isFinite, actual.seconds >= 0, actual.seconds > previousMovieTime else { return nil }
        let reading = try tracker.process(image, time: actual.seconds)
        previousMovieTime = actual.seconds
        return .init(image: image, time: actual.seconds, description: "本地视频 · 抽帧分析", reading: reading)
    }
    func camera(_ image: CGImage, captured: Double, epoch: UUID) throws -> ARSequenceFrame {
        let frame: CGImage
        if max(image.width, image.height) > 1920 {
            guard let small = ARImages.resize(image, maximum: 1920) else { throw ARStructureFailure.image }
            frame = small
        } else {
            frame = image
        }
        let reading = try tracker.process(frame, time: captured)
        return .init(
            image: frame, time: captured, description: "当前相机 · 二维观察", reading: reading, cameraEpoch: epoch)
    }
}
