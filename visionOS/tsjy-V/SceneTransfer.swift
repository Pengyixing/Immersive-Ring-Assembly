import CryptoKit
import Foundation
import Observation

// Versioned static preview. No video frame, command or camera credentials.
nonisolated struct SceneTransfer: Codable, Sendable, Equatable {
    static let magic = Data("TSJY3D1\n".utf8)
    static let chunk = 18000
    static let maxBytes = chunk * 12
    let id: UUID
    let created: Date
    let imported: Bool
    let count: Int
    let digest: Data
    var index: Int
    var single: Bool? = nil

    static func packets(cloud: Data, created: Date, imported: Bool, single: Bool = false) -> [Data] {
        guard cloud.count >= 9, cloud.count % 9 == 0 else { return [] }
        // The worker shuffles samples uniformly before writing the preview.
        let payload = Data(cloud.prefix(maxBytes))
        var h = Self(
            id: UUID(), created: created, imported: imported, count: payload.count,
            digest: Data(SHA256.hash(data: payload)), index: 0, single: single ? true : nil)
        return stride(from: 0, to: payload.count, by: chunk).compactMap { start in
            h.index = start / chunk
            guard let header = try? JSONEncoder().encode(h) else { return nil }
            return magic + header + Data([10]) + payload.subdata(in: start..<min(payload.count, start + chunk))
        }
    }

    static func parse(_ data: Data) -> (Self, Data)? {
        guard data.count <= chunk + 600, data.starts(with: magic) else { return nil }
        let rest = data.dropFirst(magic.count)
        guard let end = rest.prefix(500).firstIndex(of: 10),
            let h = try? JSONDecoder().decode(Self.self, from: rest[..<end]),
            (9...maxBytes).contains(h.count), h.count % 9 == 0, h.digest.count == 32,
            h.created.timeIntervalSince1970.isFinite,
            (0...4_102_444_800).contains(h.created.timeIntervalSince1970),
            h.index >= 0, h.index <= (h.count - 1) / chunk
        else { return nil }
        let bytes = Data(rest[rest.index(after: end)...])
        guard bytes.count == min(chunk, h.count - h.index * chunk) else { return nil }
        return (h, bytes)
    }
}

@MainActor @Observable final class SceneReceiver {
    private(set) var cloud: Data?
    private(set) var header: SceneTransfer?
    private(set) var pending = 0
    private(set) var message = ""
    @ObservationIgnored private var parts = [Int: Data]()
    @ObservationIgnored private var incoming: SceneTransfer?
    @ObservationIgnored private var expired = [UUID]()
    @ObservationIgnored private var timer: Task<Void, Never>?

    func reset() {
        timer?.cancel()
        incoming = nil
        cloud = nil
        header = nil
        message = ""
        pending = 0
        parts = [:]
        expired = []
    }
    func receive(_ data: Data) {
        guard let (h, bytes) = SceneTransfer.parse(data), h.id != header?.id, !expired.contains(h.id) else {
            return
        }
        if incoming?.id != h.id {
            if let old = incoming?.id { expired.append(old) }
            if let old = header?.id { expired.append(old) }
            expired = Array(expired.suffix(16))
            header = nil
            cloud = nil
            incoming = h
            parts = [:]
            timer?.cancel()
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(18))
                guard !Task.isCancelled, let self, self.incoming?.id == h.id else { return }
                self.expired.append(h.id)
                self.incoming = nil
                self.pending = 0
                self.parts = [:]
                self.message = "模型接收不完整，请在 Mac 重新发送。"
            }
        }
        guard var expected = incoming else { return }
        expected.index = h.index
        guard expected == h else { return }
        parts[h.index] = bytes
        pending = parts.count
        let n = (h.count - 1) / SceneTransfer.chunk + 1
        message = "接收静态点云 \(pending) / \(n)"
        guard pending == n else { return }
        timer?.cancel()
        var result = Data()
        for i in 0..<n {
            guard let block = parts[i] else { return }
            result.append(block)
        }
        incoming = nil
        parts = [:]
        pending = 0
        guard result.count == h.count, Data(SHA256.hash(data: result)) == h.digest else {
            message = "点云校验失败，请重新发送。"
            return
        }
        header = h
        cloud = result
        message = ""
    }
}
