import Foundation

/// Append-only raw evidence is written off the control/UI thread. An unfinished
/// manifest is intentionally retained if the application exits during a trial.
nonisolated final class ExperimentArchive: @unchecked Sendable {
    let directoryURL: URL
    private let queue = DispatchQueue(label: "tsjy.experiment.archive", qos: .utility)
    private let lock = NSLock()
    private var pendingWrites = 0
    private var firstError: String?
    private var handles: [String: FileHandle] = [:]

    init(root: URL, sessionID: String, trialID: String) throws {
        let session = root.appendingPathComponent(Self.safeComponent(sessionID), isDirectory: true)
        directoryURL = session.appendingPathComponent(
            "\(Self.safeComponent(trialID))_\(UUID().uuidString.prefix(8))", isDirectory: true
        )
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        // Fail before recording starts if the destination is not writable.
        try Data().write(to: directoryURL.appendingPathComponent("events.jsonl"), options: .withoutOverwriting)
    }

    static func safeComponent(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let result = String(text.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : "_" }.prefix(96))
        return result.isEmpty ? "trial" : result
    }

    static func encode<T: Encodable>(_ value: T, pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try encoder.encode(value)
    }

    func append<T: Encodable>(_ value: T, to filename: String) {
        do {
            var data = try Self.encode(value)
            data.append(0x0A)
            append(data: data, to: filename)
        } catch { remember(error.localizedDescription) }
    }

    func append(data: Data, to filename: String) {
        lock.lock()
        guard pendingWrites < 2048 else {
            if firstError == nil { firstError = "记录写入队列已满，原始数据不完整" }
            lock.unlock()
            return
        }
        pendingWrites += 1
        lock.unlock()
        queue.async {
            defer { self.lock.lock(); self.pendingWrites -= 1; self.lock.unlock() }
            do {
                let handle: FileHandle
                if let existing = self.handles[filename] { handle = existing }
                else {
                    let url = self.directoryURL.appendingPathComponent(filename)
                    if !FileManager.default.fileExists(atPath: url.path) {
                        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                    }
                    handle = try FileHandle(forWritingTo: url)
                    try handle.seekToEnd()
                    self.handles[filename] = handle
                }
                try handle.write(contentsOf: data)
            } catch { self.remember(error.localizedDescription) }
        }
    }

    func write<T: Encodable>(_ value: T, to filename: String) throws {
        try write(data: Self.encode(value, pretty: true), to: filename)
    }

    func write(data: Data, to filename: String) throws {
        try queue.sync {
            try data.write(to: directoryURL.appendingPathComponent(filename), options: .atomic)
        }
    }

    func enqueueWrite<T: Encodable>(_ value: T, to filename: String) throws {
        enqueueWrite(data: try Self.encode(value, pretty: true), to: filename)
    }

    func enqueueWrite(data: Data, to filename: String) {
        lock.lock()
        guard pendingWrites < 2048 else {
            if firstError == nil { firstError = "记录写入队列已满，导出不完整" }
            lock.unlock()
            return
        }
        pendingWrites += 1
        lock.unlock()
        queue.async {
            defer { self.lock.lock(); self.pendingWrites -= 1; self.lock.unlock() }
            do { try data.write(to: self.directoryURL.appendingPathComponent(filename), options: .atomic) }
            catch { self.remember(error.localizedDescription) }
        }
    }

    var errorDescription: String? {
        lock.lock(); defer { lock.unlock() }
        return firstError
    }

    func flush() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    for handle in self.handles.values { try handle.synchronize() }
                    if let error = self.errorDescription {
                        throw NSError(domain: "tsjy.experiment", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
                    }
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func remember(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        if firstError == nil { firstError = message }
    }

    deinit { for handle in handles.values { try? handle.close() } }
}

struct ExperimentManifest: Codable {
    var schemaVersion = 1
    var sessionID: String
    var trialID: String
    var condition: String
    var plannedAction: String
    var operatorID: String
    var mode: String
    var networkCondition: String
    var repeatIndex: Int
    var scenarioID: String
    var startedAt: Date
    var finishedAt: Date?
    var finalizedAt: Date? = nil
    var outcome = "pending"
    var status = "recording"
    var notes: String
    var videoFile: String?
    var videoRelativePath: String? = nil
    var videoMetadataFile: String? = nil
    var videoFrameIndexFile: String? = nil
    var videoStatus = "not_started"
    var videoWrittenFrames = 0
    var videoDroppedFrames = 0
    var softwareVersion: String
    var systemVersion: String
    var camera: String
    var videoWidth: Int
    var videoHeight: Int
    var targetFPS: Int
    var bitrate: Int
    var plcEndpoint: String
    var relayEndpoint: String
    var relayRoom: String
    var responseTimeoutMs: Int
    var exportError: String?
}

struct ExperimentObservation<T: Encodable>: Encodable {
    var macObservedAt: Date
    var elapsedSeconds: Double
    var clientID: String?
    var transport: String?
    var value: T
}

struct ExperimentDistribution: Codable {
    var count: Int
    var mean: Double?
    var median: Double?
    var p95: Double?
    var maximum: Double?

    init(_ samples: [Double]) {
        let sorted = samples.filter { $0.isFinite && $0 >= 0 }.sorted()
        count = sorted.count
        guard !sorted.isEmpty else { return }
        mean = sorted.reduce(0, +) / Double(sorted.count)
        let mid = sorted.count / 2
        median = sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
        p95 = sorted[max(0, Int(ceil(Double(sorted.count) * 0.95)) - 1)]
        maximum = sorted.last
    }
}

/// Millisecond histogram, so long trials do not retain an array of every frame.
struct ExperimentLatencyAccumulator {
    private var histogram: [Int: Int] = [:]
    private var sum = 0.0
    private(set) var count = 0
    mutating func add(_ milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds >= 0, milliseconds < Double(Int.max / 2) else { return }
        histogram[Int(milliseconds.rounded()), default: 0] += 1
        sum += milliseconds
        count += 1
    }
    var distribution: ExperimentDistribution {
        var result = ExperimentDistribution([])
        result.count = count
        guard count > 0 else { return result }
        result.mean = sum / Double(count)
        let keys = histogram.keys.sorted()
        func value(at rank: Int) -> Double {
            var total = 0
            for key in keys {
                total += histogram[key] ?? 0
                if total >= rank { return Double(key) }
            }
            return Double(keys.last ?? 0)
        }
        result.median = (value(at: (count + 1) / 2) + value(at: count / 2 + 1)) / 2
        result.p95 = value(at: Int(ceil(Double(count) * 0.95)))
        result.maximum = keys.last.map(Double.init)
        return result
    }
}
