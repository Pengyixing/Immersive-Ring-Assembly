import AVFoundation
import Foundation
import ImageIO

/// Only the display fields of a downloaded file cross a launch boundary.
/// No server snapshot, source URL, credentials or live state belongs in this index.
@MainActor final class LocalMediaLibrary {
    static let defaultDirectory = URL.applicationSupportDirectory
        .appendingPathComponent("tsjy-V/panorama-cache", isDirectory: true)

    private struct Entry: Codable, Equatable {
        var id, name, group, updatedAt, filename: String
        var type: ContentSourceType
        var sortOrder: Int
        var muted: Bool?

        init(_ source: ContentSourceItem, filename: String) {
            id = source.id
            name = source.name
            group = source.group
            updatedAt = source.updatedAt
            type = source.type
            sortOrder = source.sortOrder
            muted = source.muted
            self.filename = filename
        }

        var item: ContentSourceItem {
            ContentSourceItem(id: id, name: name, type: type, enabled: true,
                showOnVisionPro: true, sortOrder: sortOrder, group: group, icon: type.symbolName,
                description: "", displayMode: "", createdAt: updatedAt, updatedAt: updatedAt, muted: muted)
        }
    }

    private static let photos: Set<String> = ["jpg", "jpeg", "heic", "png", "webp"]
    private static let movies: Set<String> = ["mp4", "mov", "m4v"]
    private let directory: URL
    private var index: URL { directory.appendingPathComponent("index-v1.json") }
    private var entries: [String: Entry] = [:]
    private let files = FileManager.default

    init(directory: URL) {
        self.directory = directory
        try? prepareDirectory()
        let records = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: index))) ?? []
        for entry in records where !entry.id.isEmpty && file(entry) != nil {
            entries[entry.id] = entry
        }
        // Build 3 and earlier wrote full media but kept titles only in RAM.
        let names = (try? files.contentsOfDirectory(atPath: directory.path)) ?? []
        for filename in names {
            guard let entry = Self.legacy(filename), file(entry) != nil else { continue }
            if let indexed = entries[entry.id], indexed.updatedAt >= entry.updatedAt { continue }
            entries[entry.id] = entry
        }
        if records.count != entries.count || records.contains(where: { entries[$0.id] != $0 }) {
            try? write(entries)
        }
    }

    private func prepareDirectory() throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try? folder.setResourceValues(options)
    }

    private func write(_ next: [String: Entry]) throws {
        let data = try JSONEncoder().encode(next.values.sorted { $0.id < $1.id })
        try data.write(to: index, options: .atomic)
    }

    private func file(_ entry: Entry) -> URL? {
        let filename = entry.filename
        guard !filename.isEmpty, !filename.contains("/"), !filename.hasPrefix("."),
              entry.type != .url else { return nil }
        let url = directory.appendingPathComponent(filename)
        let allowed = entry.type == .panoramaPhoto ? Self.photos : Self.movies
        guard allowed.contains(url.pathExtension.lowercased()),
              let metadata = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              metadata.isRegularFile == true, metadata.isSymbolicLink != true,
              (metadata.fileSize ?? 0) > 0 else { return nil }
        return url
    }

    private static func legacy(_ filename: String) -> Entry? {
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension.lowercased()
        guard movies.contains(ext) || photos.contains(ext),
              let range = stem.range(of: #"-[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}(-[0-9]+)?Z$"#,
                                     options: .regularExpression) else { return nil }
        let id = String(stem[..<range.lowerBound])
        guard !id.isEmpty else { return nil }
        let raw = String(stem[range].dropFirst().dropLast())
        let time = raw.dropFirst(11).split(separator: "-")
        let date = String(raw.prefix(11)) + time.prefix(3).joined(separator: ":")
            + (time.count == 4 ? "." + String(time[3]) : "") + "Z"
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "panorama" { parts.removeFirst() }
        if parts.last?.lowercased() == ext { parts.removeLast() }
        let title = parts.popLast() ?? id
        let source = ContentSourceItem(id: id, name: title,
            type: movies.contains(ext) ? .panoramaVideo : .panoramaPhoto, enabled: true,
            showOnVisionPro: true, sortOrder: 0, group: parts.last ?? "本机素材", icon: "",
            description: "", displayMode: "", createdAt: date, updatedAt: date)
        return Entry(source, filename: filename)
    }

    var items: [ContentSourceItem] {
        entries.values.compactMap { file($0) == nil ? nil : $0.item }.sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            let c = $0.name.localizedStandardCompare($1.name)
            return c == .orderedSame ? $0.id < $1.id : c == .orderedAscending
        }
    }

    func url(for source: ContentSourceItem) -> URL? {
        guard let entry = entries[source.id], entry.updatedAt == source.updatedAt,
              entry.type == source.type else { return nil }
        return file(entry)
    }

    // Online metadata can restore the precise original name of a legacy download.
    func refreshLabels(from sources: [ContentSourceItem]) {
        var next = entries
        for source in sources {
            guard let entry = entries[source.id], url(for: source) != nil else { continue }
            next[source.id] = Entry(source, filename: entry.filename)
        }
        if next != entries {
            try? write(next)
            entries = next
        }
    }

    static func downloadExtension(_ source: ContentSourceItem) -> String? {
        guard let address = source.streamUrl, let url = URL(string: address),
              let scheme = url.scheme?.lowercased(), ["http","https"].contains(scheme),
              url.host != nil, source.type != .url else { return nil }
        let remote = url.pathExtension.lowercased()
        let relative = ((source.mediaRelativePath ?? "") as NSString).pathExtension.lowercased()
        let ext = relative.isEmpty ? remote : relative
        if ["m3u8","mpd","m3u"].contains(remote) { return nil }
        if source.type == .video { return movies.contains(remote) ? remote : nil }
        if source.type == .panoramaPhoto { return photos.contains(ext) ? ext : "jpg" }
        return movies.contains(ext) ? ext : "mp4"
    }

    // Only a completed and readable download is committed. Keep the previous
    // version intact through transfer, validation and atomic index replacement.
    func save(_ temporary: URL, response: URLResponse, source: ContentSourceItem) async throws -> URL {
        guard let ext = Self.downloadExtension(source), let http = response as? HTTPURLResponse,
              http.statusCode == 200, http.mimeType != "text/html",
              let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, response.expectedContentLength < 0 || Int64(size) == response.expectedContentLength
        else { throw URLError(.badServerResponse) }
        try prepareDirectory()
        let name = UUID().uuidString + "." + ext
        let destination = directory.appendingPathComponent(name)
        try files.moveItem(at: temporary, to: destination)
        do {
            try await Self.checkMedia(destination, photo: source.type == .panoramaPhoto)
            try Task.checkCancellation()
            let old = entries[source.id]
            var next = entries
            next[source.id] = Entry(source, filename: name)
            try write(next)
            entries = next
            if let old, let previous = file(old), !next.values.contains(where: { $0.filename == old.filename }) {
                try? files.removeItem(at: previous)
            }
            return destination
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
    }

    @concurrent private static func checkMedia(_ url: URL, photo: Bool) async throws {
        if photo {
            guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetStatus(image) == .statusComplete,
                  CGImageSourceCopyPropertiesAtIndex(image, 0, nil) != nil else {
                throw URLError(.cannotDecodeContentData)
            }
        } else {
            let asset = AVURLAsset(url: url)
            guard try await asset.load(.isPlayable), try await !asset.loadTracks(withMediaType: .video).isEmpty
            else { throw URLError(.cannotDecodeContentData) }
        }
    }
}
