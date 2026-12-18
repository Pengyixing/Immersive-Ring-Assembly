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
