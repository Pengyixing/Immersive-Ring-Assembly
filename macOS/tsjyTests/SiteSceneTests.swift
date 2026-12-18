@preconcurrency import AVFoundation
import AppKit
import SceneKit
import SwiftUI
import Testing

@testable import tsjy

@MainActor struct SiteSceneTests {
    private func untilDone(_ store: SiteSceneStore) async throws {
        for _ in 0..<1500 {
            if !store.busy { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        store.cancel()
        throw SceneError("timeout")
    }
    @Test func invalidAndOldInputsStayOutOfCollection() throws {
        let store = SiteSceneStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let ctx = try #require(
            CGContext(
                data: nil, width: 1024, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let frame = try #require(ctx.makeImage())
        store.receive(frame, at: Date().timeIntervalSince1970 - 5, key: "A", name: "test")
        #expect(!store.fresh)
        store.receive(frame, at: Date().timeIntervalSince1970, key: "A", name: "test")
        store.collect(.multiple)
        #expect(store.collecting)
        store.receive(frame, at: Date().timeIntervalSince1970, key: "B", name: "test")
        #expect(!store.collecting && store.failed && store.maps.isEmpty)
        store.collect(.multiple)
        store.cancel()
        #expect(!store.busy)
        store.clearCamera()
        #expect(!store.fresh)
    }
    @Test func localVideoChannelCarriesVerifiedBlocks() async throws {
        let server = VideoWebSocketServer()
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            do { try server.start(port: 0, onReady: { cont.resume(returning: $0) }) } catch {
                cont.resume(throwing: error)
            }
        }
        defer { server.stop() }
        let session = makeDirectWebSocketSession()
        let socket = session.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)")!)
        socket.resume()
        defer {
            socket.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }
        try await socket.send(.string("{\"type\":\"ping\"}"))
        _ = try await socket.receive()
        let bytes = Data(repeating: 72, count: 216000)
        let r = SceneReceiver()
        for packet in SceneTransfer.packets(cloud: bytes, created: Date(), imported: false) {
            server.broadcastInspection(packet)
            guard case .data(let received) = try await socket.receive() else { throw SceneError("lost block") }
            r.receive(received)
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(r.cloud == bytes && r.header?.imported == false)
        r.reset()
    }
    nonisolated static var media: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("SceneTestMedia")
    }
    @Test(.enabled(if: FileManager.default.fileExists(atPath: SiteSceneTests.media.path)), .timeLimit(.minutes(3)))
    func buildCheckAndReload() async throws {
        let media = Self.media
        let clip = media.appendingPathComponent("360视频素材/场景2.mp4")
        guard FileManager.default.fileExists(atPath: clip.path) else { throw SceneError("缺少项目试验素材") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SiteSceneStore(root: root)
        store.start(check: false, input: SceneInputs(files: [clip], captures: []), mode: .multiple)
        try await untilDone(store)
        print("TSJY TEST BUILD", store.status)
        let saved = try #require(store.current)
        #expect(saved.points > 18000 && saved.imported && saved.views >= 3)
        let loaded = SiteSceneStore(root: root)
        #expect(loaded.current?.id == saved.id && loaded.cloud == store.cloud)
        for i in [3, 4] {
            let photo = media.appendingPathComponent("360照片素材/场景\(i).mp4")
            loaded.start(check: true, input: SceneInputs(files: [photo], captures: []))
            try await untilDone(loaded)
            print("TSJY TEST CHECK", i, loaded.status)
            #expect((loaded.fit != nil) == (i == 3))
            #expect(loaded.failed == (i == 4))
            #expect(loaded.current?.id == saved.id)
        }
        let frame = try #require(
            ARImages.load(root.appendingPathComponent(saved.id.uuidString + "/reference.jpg"), maximum: 2048))
        loaded.receive(frame, at: Date().timeIntervalSince1970, key: "sim", name: "模拟输入")
        loaded.checkCurrent()
        while loaded.busy {
            try await Task.sleep(for: .milliseconds(200))
            loaded.receive(frame, at: Date().timeIntervalSince1970, key: "sim", name: "模拟输入")
        }
        print("TSJY TEST CALLBACK", loaded.status)
        #expect(loaded.fit != nil)
        loaded.clearCamera()
        #expect(loaded.fit == nil)
        loaded.start(check: false, input: SceneInputs(files: [clip], captures: []), mode: .multiple)
        loaded.cancel()
        #expect(!loaded.busy && loaded.current?.id == saved.id)
    }

    @Test(
        .enabled(
            if: FileManager.default.fileExists(
                atPath: SiteSceneTests.media.appendingPathComponent("360视频素材/场景1.mp4").path)),
        .timeLimit(.minutes(3)))
    func cameraSequenceAndFixedView() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SiteSceneStore(root: root)
        let clip = Self.media.appendingPathComponent("360视频素材/场景1.mp4")
        let asset = AVURLAsset(url: clip)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 2048, height: 2048)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let duration = try await asset.load(.duration).seconds
        var images = [CGImage]()
        for i in 0..<8 {
            let t = 0.3 + (min(30, duration) - 0.6) * Double(i) / 7
            let sample = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 60000))
            images.append(sample.image)
        }
        // Replay on the normal camera input, without any connected device.
        for (i, img) in images.enumerated() {
            if i > 0 {
                for _ in 0..<5 {
                    try await Task.sleep(for: .milliseconds(200))
                    store.receive(img, at: Date().timeIntervalSince1970, key: "replay", name: "素材回放")
                }
            } else {
                store.receive(img, at: Date().timeIntervalSince1970, key: "replay", name: "素材回放")
                store.collect(.multiple)
            }
        }
        #expect(store.running && !store.collecting)
        try await untilDone(store)
        print("TSJY TEST SEQUENCE", store.status)
        let saved = try #require(store.current)
        #expect(!saved.imported && saved.views >= 3 && saved.points >= 18000)
        let fixed = Self.media.appendingPathComponent("360视频素材/场景5.mp4")
        store.start(check: false, input: SceneInputs(files: [fixed], captures: []), mode: .multiple)
        try await untilDone(store)
        print("TSJY TEST STATIC", store.status)
        #expect(store.failed && store.maps.count == 1 && store.current?.id == saved.id)
        #expect(store.status.contains("视差") || store.status.contains("补拍"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
    }

    @Test(
        .enabled(
            if: FileManager.default.fileExists(atPath: SiteSceneTests.media.appendingPathComponent("样例地图").path)))
    func offlineToolLayout() async throws {
        let model = AppModel(prepareServices: false, sceneMapRoot: Self.media.appendingPathComponent("样例地图"))
        #expect(model.siteScenes.maps.count >= 2)
        let size = NSSize(width: 1160, height: 730)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: SiteSceneTool(offline: true).environment(model))
        window.contentView = host
        window.setContentSize(size)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(750))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        #expect(abs(host.bounds.width - size.width) < 2 && abs(host.bounds.height - size.height) < 2)
        func renderer(_ view: NSView) -> SCNView? {
            if let scn = view as? SCNView { return scn }
            for subview in view.subviews { if let r = renderer(subview) { return r } }
            return nil
        }
        let scn = try #require(renderer(host))
        #expect(scn.bounds.width > 500 && scn.bounds.height > 340)
        #expect(scn.scene?.rootNode.childNodes.first?.geometry?.firstMaterial != nil)
        if model.siteScenes.current?.single == true {
            let element = try #require(scn.scene?.rootNode.childNodes.first?.geometry?.elements.first)
            #expect(element.primitiveType == .triangles && element.primitiveCount > 1000)
            if model.siteScenes.current?.photo == false {
                #expect(scn.scene?.rootNode.childNodes.first?.geometry?.firstMaterial?.isDoubleSided == false)
            }
        }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        // Metal is a separate layer. Render its native snapshot into the same rectangle.
        let rect = host.convert(scn.bounds, from: scn)
        let layer = scn.snapshot()
        let output = NSImage(size: size, flipped: host.isFlipped) { bounds in
            bitmap.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            NSBezierPath(roundedRect: rect, xRadius: 13, yRadius: 13).addClip()
            layer.draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        let tiff = try #require(output.tiffRepresentation)
        let image = try #require(NSBitmapImageRep(data: tiff))
        let jpg = try #require(image.representation(using: .jpeg, properties: [.compressionFactor: 0.94]))
        try jpg.write(to: Self.media.appendingPathComponent("模型重建.jpg"))
    }

    @Test(
        .enabled(
            if: FileManager.default.fileExists(atPath: SiteSceneTests.media.appendingPathComponent("样例地图").path)),
        .timeLimit(.minutes(2)))
    func checkBundledExample() async throws {
        let store = SiteSceneStore(root: Self.media.appendingPathComponent("样例地图"))
        let sample = try #require(store.maps.first { $0.name.contains("场景 2") })
        store.select(sample)
        for i in [3, 4] {
            let clip = Self.media.appendingPathComponent("360照片素材/场景\(i).mp4")
            store.start(check: true, input: SceneInputs(files: [clip], captures: []), mode: .multiple)
            try await untilDone(store)
            print("TSJY TEST DEMO", i, store.status)
            #expect((store.fit != nil) == (i == 3))
            #expect(store.failed == (i == 4))
            #expect(store.current?.id == sample.id)
        }
    }
    @Test(
        .enabled(
            if: FileManager.default.fileExists(
                atPath: SiteSceneTests.media.appendingPathComponent("RewriteSource").path)),
        .timeLimit(.minutes(3)))
    func rebuildLocalPanorama() async throws {
        let root = Self.media.appendingPathComponent("RewriteSource")
        let store = SiteSceneStore(root: root)
        let original = try #require(store.maps.last)
        store.select(original)
        let folder = try #require(store.folder)
        let ref = try Data(contentsOf: folder.appendingPathComponent("reference.jpg"))
        let prev = try Data(contentsOf: folder.appendingPathComponent("cloud.bin"))
        let count = store.maps.count
        store.rebuildCurrent()
        try await untilDone(store)
        let saved = try #require(store.current)
        let dir = try #require(store.folder)
        print("TSJY SINGLE REBUILD", dir.path, store.status)
        #expect(saved.id != original.id && saved.jointDepth && saved.single && store.maps.count == count + 1)
        let newRef = try Data(contentsOf: dir.appendingPathComponent("reference.jpg"))
        let oldCloud = try Data(contentsOf: folder.appendingPathComponent("cloud.bin"))
        #expect(newRef == ref && prev == oldCloud)
        let loaded = SiteSceneStore(root: root)
        #expect(loaded.current?.id == saved.id && loaded.current?.heading == saved.heading)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: SiteSceneTests.media.path)), .timeLimit(.minutes(4)))
    func fixedX5SingleFrame() async throws {
        let media = Self.media
        let root = media.appendingPathComponent("Single_" + UUID().uuidString)
        let store = SiteSceneStore(root: root)
        let fixed = media.appendingPathComponent("360视频素材/场景5.mp4")
        store.start(check: false, input: SceneInputs(files: [fixed], captures: []))
        try await untilDone(store)
        print("TSJY SINGLE FIRST", store.status)
        let saved = try #require(store.current)
        let dir = try #require(store.folder)
        #expect(saved.jointDepth && saved.heading?.isFinite == true)
        #expect(saved.views == 1 && saved.points > 500000 && saved.single && !saved.photo && saved.canCheck)
        for name in ["reference.jpg", "cloud.bin", "scene.ply", "surface.bin", "scene.gltf", "map.json"] {
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
        }
        for name in ["sphere.bgra", "range.f16", "views.bgra", "estimates.f16", "sample-0.jpg"] {
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
        }
        let loaded = SiteSceneStore(root: root)
        #expect(loaded.current?.id == saved.id && loaded.current?.single == true)
        let frame = try #require(ARImages.load(dir.appendingPathComponent("reference.jpg"), maximum: 2048))
        loaded.receive(frame, at: Date().timeIntervalSince1970, key: "simulation", name: "X5 回放")
        loaded.collect()
        #expect(!loaded.collecting && loaded.running)
        try await untilDone(loaded)
        print("TSJY SINGLE CAMERA", loaded.status)
        #expect(loaded.current?.imported == false && loaded.current?.views == 1 && loaded.maps.count == 2)
        loaded.clearCamera()
        let photo = dir.appendingPathComponent("reference.jpg")
        loaded.start(check: false, input: SceneInputs(files: [photo], captures: []))
        try await untilDone(loaded)
        print("TSJY SINGLE JPG", loaded.status)
        #expect(loaded.current?.views == 1 && loaded.maps.count == 3)
        loaded.start(check: true, input: SceneInputs(files: [fixed], captures: []))
        try await untilDone(loaded)
        print("TSJY SINGLE CHECK", loaded.status)
        #expect(loaded.fit != nil)
        let crop = try #require(frame.cropping(to: CGRect(x: 512, y: 170, width: 1024, height: 680)))
        loaded.receive(crop, at: Date().timeIntervalSince1970, key: "wrong", name: "错误比例")
        #expect(!loaded.fresh)
        let normal = media.appendingPathComponent("Ordinary.jpg")
        try LocalSceneJob.writeFrame(crop, to: normal)
        loaded.start(check: false, input: SceneInputs(files: [normal], captures: []))
        try await untilDone(loaded)
        print("TSJY SINGLE PHOTO", loaded.status)
        #expect(loaded.current?.photo == true && loaded.current?.canCheck == false && loaded.maps.count == 4)
        let id = loaded.current?.id
        loaded.start(check: false, input: SceneInputs(files: [photo], captures: []))
        loaded.cancel()
        #expect(!loaded.busy && loaded.current?.id == id)
        let manifest = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("scene.gltf")))
                as? [String: Any])
        let materials = try #require(manifest["materials"] as? [[String: Any]])
        #expect(materials.first?["doubleSided"] as? Bool == false)
        let details = try #require(manifest["extras"] as? [String: NSNumber])
        #expect(details["heading"]?.doubleValue == saved.heading)
        let all = try #require(details["indices"]).intValue
        let front = try #require(details["front"]).intValue
        let desk = try #require(details["desk"]).intValue
        #expect(all > front && front > desk && desk > 0)
        print("TSJY SINGLE GLTF", all / 3, "triangles", desk / 3, "in cutaway")
        try FileManager.default.removeItem(at: root)
    }
}
