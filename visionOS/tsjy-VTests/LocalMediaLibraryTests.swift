import Foundation
import Testing
@testable import tsjy_V

@MainActor struct LocalMediaLibraryTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func source(_ id: String, type: ContentSourceType = .panoramaPhoto) -> ContentSourceItem {
        ContentSourceItem(id: id, name: "取片区", type: type, enabled: true, showOnVisionPro: true,
            sortOrder: 2, group: "现场 A", icon: "", description: "", displayMode: "",
            createdAt: "", updatedAt: "2026-12-10T12:34:56Z",
            streamUrl: "https://example.invalid/scene.jpg?token=do-not-persist",
            requiresAuth: true, username: "private-user", password: "private-password")
    }

    @Test func restoresLegacyCatalogBeforeConnectingAndAfterBothDisconnects() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 1...3 {
            try Data([1,2,3]).write(to: dir.appendingPathComponent("panorama-360素材-全景-场景\(i)-mp4-2026-12-10T12-34-56Z.mp4"))
        }
        try Data().write(to: dir.appendingPathComponent("empty-2026-12-10T12-34-56Z.mp4"))
        try Data([1]).write(to: dir.appendingPathComponent("misc.mp4"))
        let app = AppModel(mediaDirectory: dir)
        #expect(app.savedSources.map(\.name) == ["场景1", "场景2", "场景3"])
        let first = try #require(app.sources.first)
        #expect(first.type == .panoramaVideo)
        var remote = source(first.id, type: .panoramaVideo)
        remote.streamUrl = "https://example.invalid/scene.mp4"
        let online = source("page", type: .url)
        var disabled = source("hidden")
        disabled.showOnVisionPro = false
        app.updateSharedLibrary([remote, remote, online, disabled])
        #expect(app.sources.count == 4)
        #expect(app.sources.filter { $0.id == first.id }.count == 1)
        #expect(app.cacheStatusText(for: first.id) == "已存本机")
        app.openSource(id: first.id, preferLocal: true)
        #expect(app.immersivePanoramaSource?.streamUrl == nil)
        app.controlConnectionDidDisconnect()
        #expect(app.sources.count == 3)
        #expect(app.sourceDetails["page"] == nil)
        #expect(app.immersivePanoramaSource?.name == "取片区")
        app.disconnect()
        #expect(app.immersivePanoramaSourceID == first.id)
        let relaunched = AppModel(mediaDirectory: dir)
        #expect(relaunched.sources.count == 3)
        relaunched.openSource(id: first.id)
        let offline = try #require(relaunched.immersivePanoramaSource)
        #expect(offline.group == "现场 A")
        let url = await relaunched.localPlaybackURL(for: offline)
        #expect(url?.isFileURL == true)
        let index = try String(contentsOf: dir.appendingPathComponent("index-v1.json"), encoding: .utf8)
        for forbidden in ["https:", "streamUrl", "token", "username", "password", "private-", "example.invalid"] {
            #expect(!index.contains(forbidden))
        }
        try FileManager.default.removeItem(at: #require(url))
        #expect(AppModel(mediaDirectory: dir).sources.count == 2)
    }

    @Test func validatedReplacementKeepsPreviousFileOnFailure() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = LocalMediaLibrary(directory: dir)
        let initial = source("file-1")
        let photo = try #require(Bundle.main.url(forResource: "RingFace", withExtension: "jpg"))
        let temporary = dir.appendingPathComponent("incoming")
        let response = try #require(HTTPURLResponse(url: URL(string: initial.streamUrl!)!,
            statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/jpeg"]))
        try FileManager.default.copyItem(at: photo, to: temporary)
        let old = try await library.save(temporary, response: response, source: initial)
        var changed = initial
        changed.updatedAt = "2026-12-11T12:34:56Z"
        try Data("not a photo".utf8).write(to: temporary)
        do {
            _ = try await library.save(temporary, response: response, source: changed)
            Issue.record("Rejected media was committed")
        } catch { }
        let restarted = LocalMediaLibrary(directory: dir)
        #expect(restarted.url(for: initial)?.lastPathComponent == old.lastPathComponent)
        #expect(restarted.url(for: changed) == nil)
        try FileManager.default.copyItem(at: photo, to: temporary)
        let new = try await restarted.save(temporary, response: response, source: changed)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(LocalMediaLibrary(directory: dir).url(for: changed)?.lastPathComponent == new.lastPathComponent)
    }

    @Test func excludesLiveAndWebEndpoints() {
        var file = source("clip", type: .video)
        file.streamUrl = "https://example.invalid/clip.MOV?token=secret"
        #expect(LocalMediaLibrary.downloadExtension(file) == "mov")
        for value in ["https://example.invalid/live.m3u8", "rtsp://example.invalid/clip.mp4", "file:///video.mp4", "https://example.invalid/live"] {
            file.streamUrl = value
            #expect(LocalMediaLibrary.downloadExtension(file) == nil)
        }
        #expect(LocalMediaLibrary.downloadExtension(source("web", type: .url)) == nil)
    }
}
