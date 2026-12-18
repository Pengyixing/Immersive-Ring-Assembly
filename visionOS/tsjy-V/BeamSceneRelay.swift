import AVFoundation
import CoreImage
import Foundation
import simd

/// These references are populated only when the corresponding material has
/// been bound to the sphere. They never contain a URL or an account.
@MainActor final class BeamLibraryPanorama {
    let scene: BeamSceneRelay.Scene
    private let image: CIImage?
    private let output: AVPlayerItemVideoOutput?
    private weak var item: AVPlayerItem?
    private var last: CIImage?

    init(photo: CGImage) {
        scene = .photo(UUID())
        image = CIImage(cgImage: photo)
        output = nil
    }

    init(movie: AVPlayerItem) {
        scene = .movie(UUID())
        image = nil
        item = movie
        let tap = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])
        tap.suppressesPlayerRendering = false
        movie.add(tap)
        output = tap
    }

    func detach() {
        if let item, let output, item.outputs.contains(output) { item.remove(output) }
        item = nil
        last = nil
    }

    var failed: Bool { output != nil && (item == nil || item?.status == .failed) }

    func frame(first: Bool) -> CIImage? {
        if let image { return first ? image : nil }
        guard let output, let item, item.status == .readyToPlay else { return nil }
        // Read the time of the actual player, including pauses and seeks.
        let time = item.currentTime()
        guard time.isNumeric else { return nil }
        if output.hasNewPixelBuffer(forItemTime: time) || last == nil,
           let pixels = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            let image = CIImage(cvPixelBuffer: pixels)
            last = image
            return image
        }
        return first ? last : nil
    }
}

/// One approved connection, with a separate ownership token for each view
/// task. A late disappearance or encoder callback cannot retire a newer view.
@MainActor final class BeamSceneRelay {
    enum Scene: Equatable {
        case model, live(UUID), photo(UUID), movie(UUID)

        var title: String {
            switch self {
            case .model: "拼装模型"
            case .live: "现场全景"
            case .photo: "资源库全景照片"
            case .movie: "资源库全景视频"
            }
        }
        var library: Bool {
            switch self { case .movie, .photo: true; default: false }
        }
    }

    typealias Send = @MainActor (BeamPacket, Data) -> Bool
    let id = UUID()
    private let send: Send
    private let status: (String) -> Void
    private var owner: UUID?
    private var scene: Scene?
    private var track: Track?
    private var lastPose = ContinuousClock.now
    private let json = JSONEncoder()
    private var closed = false

    private final class Track {
        let encoder = BeamPanoramaEncoder()
        var pending = false
        var sequence: UInt64 = 0
        var lastVideo = -Double.infinity
        var lastKey = -Double.infinity
        var sets: [String] = []
        var nextAttempt = 0.0
        var started = 0.0
        var lastLiveFrame: UInt64?
    }

    init(send: @escaping Send, status: @escaping (String) -> Void) {
        self.send = send
        self.status = status
    }

    func enter() -> UUID {
        reset()
        let token = UUID()
        owner = token
        return token
    }

    func leave(_ token: UUID) {
        guard owner == token else { return }
        owner = nil
        reset()
    }

    func close() {
        closed = true
        owner = nil
        track = nil
        scene = nil
    }

    func tick() {
        guard !closed else { return }
        if scene == nil { _ = send(.idle, Data()) }
        else if lastPose.duration(to: .now) > .seconds(1) { reset() }
    }

    func pause(_ token: UUID) {
        if owner == token { reset() }
    }

    private func reset() {
        guard scene != nil else { return }
        scene = nil
        track = nil
        _ = send(.idle, Data())
        status("已连接，等待进入沉浸空间")
    }

    private func present(_ source: Scene, pose: BeamPose, owner token: UUID) -> Bool {
        guard !closed, owner == token else { return false }
        if source != scene {
            reset()
            scene = source
            if source != .model { track = Track() }
            status(source == .model ? "正在共享拼装模型" : "正在准备" + source.title)
        }
        guard let data = try? json.encode(pose), send(.pose, data) else { return false }
        lastPose = .now
        return true
    }

    func model(_ state: RingProjection, eye: simd_float4x4?, owner token: UUID) {
        // The virtual station exists as soon as the training scene is ready.
        // During ARKit startup use the same baseline as RingWalk. The active
        // scene task still owns the token and stops sharing on disappearance.
        guard state.inTunnel, owner == token, !closed else { pause(token); return }
        let site = state.displayPlacement.transform
        let baseline = state.demo.map { $0.baseline } ?? state.interiorEye
        let station = baseline ?? RingRegistration.shift([0, 1.55, 0])
        let current = state.pose
        guard let pose = eye.flatMap({ BeamPose.model(current, site: site, eye: $0) })
            ?? BeamPose.model(current, site: site, eye: station)
        else { pause(token); return }
        _ = present(.model, pose: pose, owner: token)
    }

    func library(_ library: BeamLibraryPanorama, pose: BeamPose, owner token: UUID) {
        guard !library.failed else { pause(token); return }
        panorama(library.scene, pose: pose, owner: token) { first in library.frame(first: first) }
    }

    func live(_ app: AppModel, pose: BeamPose, owner token: UUID) {
        let now = ProcessInfo.processInfo.systemUptime
        guard app.immersivePanoramaSourceID == nil, app.isPanoramaEligible,
              !app.visualEvidence(at: now).hardLost, let frame = app.latestDecodedFrame,
              now * 1000 - frame.decodeUptimeMs < 1000 else { pause(token); return }
        panorama(.live(app.videoStreamID), pose: pose, owner: token) { _ in
            guard self.track?.lastLiveFrame != frame.sequence else { return nil }
            self.track?.lastLiveFrame = frame.sequence
            return CIImage(cvPixelBuffer: frame.pixelBuffer)
        }
    }

    private func panorama(_ source: Scene, pose: BeamPose, owner token: UUID,
                          frame: (Bool) -> CIImage?) {
        var direction = pose
        switch source {
        case .movie: direction.panoramaKind = "movie"
        case .photo: direction.panoramaKind = "photo"
        case .live: direction.panoramaKind = "live"
        case .model: return
        }
        guard present(source, pose: direction, owner: token), let track else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= track.nextAttempt else { return }
        if track.pending {
            if now - track.started > 1.5 { reset() }
            return
        }
        let image = frame(track.sequence == 0)
        // Only library content may stand still. Never keep a stale site image alive.
        guard image != nil || (source.library && track.sequence > 0 && now - track.lastVideo >= 0.28)
        else { return }
        track.pending = true
        track.started = now
        let key = now - track.lastKey >= 0.9
        track.encoder.encode(image, time: now, forceKey: key) { [weak self, weak track] sample in
            Task { @MainActor [weak self, weak track] in
                guard let self, let track, self.track === track, self.owner == token,
                      self.scene == source, !self.closed else { return }
                track.pending = false
                guard self.lastPose.duration(to: .now) < .milliseconds(350),
                      ProcessInfo.processInfo.systemUptime - now < 1 else {
                    track.lastKey = -.infinity
                    return
                }
                guard let sample else {
                    track.lastKey = -.infinity
                    track.nextAttempt = now + 0.3
                    self.status("全景编码暂不可用，正在重试")
                    return
                }
                self.submit(sample, source: source, pose: direction, track: track, time: now)
            }
        }
    }

    private func submit(_ sample: BeamPanoramaEncoder.Sample, source: Scene,
                        pose: BeamPose, track: Track, time: TimeInterval) {
        // A new configuration resets the Beam decoder AND clears queued poses.
        // Re-send the bearing immediately after it, then an independent first frame.
        if sample.config.parameterSets != track.sets {
            guard sample.key, let config = BeamPose.configuration(sample.config),
                  send(.configuration, config) else { track.lastKey = -.infinity; return }
            track.sets = sample.config.parameterSets
            if let data = try? json.encode(pose) { _ = send(.pose, data) }
        }
        guard sample.key || track.lastKey.isFinite else { return }
        let next = track.sequence + 1
        let frame = FrameSnapshot(sequence: next, timestamp: time,
                                  size: CGSize(width: sample.config.width, height: sample.config.height),
                                  codec: "h264", isKeyframe: sample.key, payload: sample.payload)
        guard let bytes = BeamPose.video(frame), send(.avcc, bytes) else {
            // A rejected delta invalidates every later dependent picture.
            track.lastKey = -.infinity
            return
        }
        if sample.key { track.lastKey = time }
        if track.sequence == 0 || time - track.lastVideo > 0.6 { status("正在共享" + source.title) }
        track.lastVideo = time
        track.sequence = next
    }
}
