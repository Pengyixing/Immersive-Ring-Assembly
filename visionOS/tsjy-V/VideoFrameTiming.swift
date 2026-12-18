import Foundation

// All four clock readings are milliseconds since each participant's own boot.
// The file archive also retains the original wall-clock capture time for trial selection.
nonisolated struct VideoClockProbe: Codable {
    var type = "videoClockProbe"
    var id: UUID
}

nonisolated struct VideoClockReply: Codable {
    var type = "videoClockReply"
    var id: UUID
    var t2: Double
    var t3: Double
}

nonisolated struct SyncedFrameAoISample: Codable, Hashable {
    var frameID: UInt64
    var captureMs: Double
    var decodeDoneMs: Double
    var displayMs: Double?
    var throttleDropped: Bool
    var latencyMs: Double?
    var previousPeakMs: Double?
    var clockOffsetMs: Double
    var clockBoundMs: Double
}

nonisolated struct VideoClockEstimate {
    // Add offsetMs to a Vision Pro uptime timestamp to express it on the Mac clock.
    var offsetMs: Double
    var boundMs: Double
    var calibratedAtMs: Double

    func isFresh(at uptimeMs: Double) -> Bool {
        (0...180_000).contains(uptimeMs - calibratedAtMs)
    }
}

nonisolated struct VideoClockCalibration {
    private(set) var count = 0
    private var best: VideoClockEstimate?
    static let requiredSamples = 20

    mutating func observe(t1: Double, t2: Double, t3: Double, t4: Double) -> VideoClockEstimate? {
        let delay = (t4 - t1) - (t3 - t2)
        guard count < Self.requiredSamples, [t1, t2, t3, t4].allSatisfy({ (0...1.0e13).contains($0) }),
              t3 >= t2, t4 >= t1, delay >= 0, t4 - t1 < 2_000 else { return nil }
        let candidate = VideoClockEstimate(offsetMs: ((t2 - t1) + (t3 - t4)) / 2,
                                          boundMs: delay / 2, calibratedAtMs: t4)
        count += 1
        if best == nil || candidate.boundMs < best!.boundMs { best = candidate }
        guard count == Self.requiredSamples else { return nil }
        best?.calibratedAtMs = t4
        return best
    }
}
