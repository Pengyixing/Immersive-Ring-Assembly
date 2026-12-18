import AppKit
import CryptoKit
import SwiftUI
import Testing

@testable import tsjy

struct ARFieldTests {
    private func inputs() throws -> (CGImage, ARGripperMesh) {
        let url = try #require(Bundle.main.url(forResource: "AR现场参考", withExtension: "jpg"))
        let hash = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        #expect(hash == "5d51646d8dc16dfb55541f55679f20ef7ec4eccc01d13759b6ea127972d591fe")
        let input = try #require(ARImages.load(url, maximum: 2560))
        let model = try ARGripperMesh.read(Bundle.main.url(forResource: "ARGripper", withExtension: "json"))
        #expect(model.parts.count == 14 && model.drawing == "DEMO-GRIP")
        return (input, model)
    }
    @Test @MainActor func originalPhotoHasAnAmbiguousRailAndCannotShareAPose() async throws {
        let (photo, mesh) = try inputs()
        let r = try await Task.detached { try ARFieldInspection(photo).analyze(mesh) }.value
        #expect(r.width == 1080 && r.height == 2354)
        #expect(r.measured.count > 500 && r.spots.count == 2)
        #expect(r.spots.first?.distance(to: .init(x: 499, y: 1024)) ?? 100 < 3)
        #expect(r.spots.last?.distance(to: .init(x: 616, y: 1024)) ?? 100 < 3)
        #expect(r.tested == 19635 && r.nearCount > 2)
        #expect(r.first.rms < 2 && (r.alternative?.rms ?? 20) < 2)
        #expect((r.separation ?? 0) > 55 && !r.fullOutlineSupported)
        #expect(r.supportHistogram.reduce(0, +) == r.nearCount && r.supportHistogram[3] == 0)
        let card = ARFieldCard(image: photo, result: r, mesh: mesh, shareOnly: true)
        let work = ARWorkspace()
        try work.shareFieldSnapshot(card.raster(), result: r, captured: 123)
        let packet = try #require(work.packetForTransmission())
        let (header, jpeg) = try #require(ARInspectionHeader.decode(packet))
        #expect(header.mode == "photo" && header.alignmentMethod == "observed-edge")
        #expect(header.transform == nil && header.holdoutPixels == nil && header.matchedFeatures == 0)
        #expect(ARImages.decode(jpeg)?.width == 1080 && work.review.image != nil)
        #expect(!work.canLearn && !work.canTrack)
        work.endFieldShare()
        let clear = try #require(work.packetForTransmission())
        #expect(!work.sharing && ARInspectionHeader.decode(clear)?.0.mode == "cleared")
    }
    @Test func translatedPhotoMovesObservedFeaturesAndBlankFrameHasNoResult() throws {
        let (photo, mesh) = try inputs()
        let ctxt = try #require(
            CGContext(
                data: nil, width: 1080, height: 2354, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let blank = try #require(ctxt.makeImage())
        #expect(throws: ARFieldError.self) { try ARFieldInspection(blank).analyze(mesh) }
        ctxt.draw(photo, in: CGRect(x: -43, y: -153, width: 1080, height: 2354))
        let changed = try #require(ctxt.makeImage())
        let result = try ARFieldInspection(changed).analyze(mesh)
        #expect(result.spots.contains { $0.distance(to: .init(x: 456, y: 1177)) < 3 })
        #expect(result.spots.contains { $0.distance(to: .init(x: 573, y: 1177)) < 3 })
        #expect(!result.fullOutlineSupported)
    }
    @Test func independentEdgesHaveToAgreeWithTheModel() throws {
        let ctxt = try #require(
            CGContext(
                data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctxt.setFillColor(CGColor(gray: 1, alpha: 1))
        ctxt.fill(CGRect(x: 90, y: 230, width: 200, height: 150))
        let e = try ARFieldInspection(#require(ctxt.makeImage()))
        let shape = [ARPoint(x: 90, y: 100), ARPoint(x: 290, y: 100), ARPoint(x: 290, y: 250), ARPoint(x: 90, y: 250)]
        #expect(e.edgeSupport(shape) > 0.95)
        #expect(e.edgeSupport(shape.map { ARPoint(x: $0.x + 20, y: $0.y + 20) }) < 0.10)
    }
    @Test @MainActor func samePictureAndOutOfPlaneLearningAreBlocked() throws {
        let work = ARWorkspace()
        work.loadDemo()
        work.learnReference()
        let profile = try #require(work.profile)
        let photo = try #require(work.reference)
        #expect(throws: ARReferenceError.sameImage) { try ARReferenceMatcher.locate(profile: profile, in: photo) }
        work.confirmedPlane = false
        #expect(!work.canRelocate && !work.canLearn && work.transform == nil)
        work.locateAutomatically()
        #expect(!work.confirmedPlane && !work.locating)
        var broken = profile
        broken.samples[1] = broken.samples[0]
        #expect(throws: ARReferenceError.invalidProfile) { try broken.validate() }
        broken = profile
        broken.pairs[1].image.x += 0.12
        #expect(throws: ARReferenceError.invalidProfile) { try broken.validate() }
        broken = profile
        broken.samples[0].point = ARDemoFixture.transform.project(.init(x: 0.5, y: 0.5))!
        #expect(throws: ARReferenceError.invalidProfile) { try broken.validate() }
        #expect(!ARReferenceProfile.onSurface(.init(x: 0.5, y: 0.5), part: .installedRing))
        #expect(!ARReferenceProfile.onSurface(.init(x: 0.7, y: 0.7), part: .tailFace))
    }
    @Test @MainActor func automaticPredictionsCannotBeReusedAsMeasurements() async throws {
        let work = ARWorkspace()
        work.loadDemo()
        work.learnReference()
        work.moveDemo()
        work.locateAutomatically()
        for _ in 0..<500 {
            if !work.locating { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let match = try #require(work.candidate)
        let previous = try #require(work.profile).id
        work.confirmCandidate()
        #expect(work.transform != nil && work.pairs.isEmpty && !work.canLearn)
        work.align()
        work.learnReference()
        #expect(work.profile?.id == previous)
        let packet = try #require(work.packetForTransmission())
        let h = try #require(ARInspectionHeader.decode(packet)?.0)
        #expect(
            h.matchedFeatures == match.matched && h.holdoutPixels == nil && h.alignmentMethod == "learned-reference")
        work.chooseModelPoint(.init(x: 0.12, y: 0.165))
        #expect(work.transform == nil && !work.canLearn)
    }
    @Test @MainActor func switchingCameraAndUndoCannotResurrectOldWork() async throws {
        let work = ARWorkspace()
        work.loadDemo()
        work.learnReference()
        work.cameraChanged()
        #expect(work.transform != nil)
        work.moveDemo()
        work.locateAutomatically()
        work.undo()
        try await Task.sleep(for: .milliseconds(600))
        #expect(work.candidate == nil && !work.locating && work.transform == nil)
        let frame = try #require(ARDemoFixture.image())
        work.receiveLive(frame, time: Date().timeIntervalSince1970, source: "input1")
        work.freezeLive()
        #expect(work.sourceProjection == "unknown" && !work.confirmedPlane && !work.isDemo)
        #expect(work.profile?.isDemo != true)
        work.cameraChanged()
        #expect(work.reference == nil && work.latestLive == nil)
    }
}

extension ARFieldTests {
    @Test @MainActor func offlineARWorkspaceFitsSmallWindowAndLoadsItsOwnPhoto() async throws {
        let model = AppModel(prepareServices: false)
        let screen = ScrollView {
            ARWorkspaceView(isOfflinePreview: true).environment(model).padding(18).frame(
                maxWidth: .infinity, alignment: .leading)
        }.frame(width: 784, height: 780).background(Color(white: 0.96)).preferredColorScheme(.light)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 784, height: 780), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: screen)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("TSJY-AR-Workspace.png")
        var screenshot = Data()
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            #expect(abs(host.bounds.width - 784) < 1)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            screenshot = try #require(bitmap.representation(using: .png, properties: [:]))
            // A rendered photograph takes substantially more than the loading state.
            if screenshot.count > 180000 { break }
        }
        try screenshot.write(to: path, options: .atomic)
        #expect(screenshot.count > 180000)
        #expect(!model.arWorkspace.sharing && model.arWorkspace.transform == nil)
    }
}

extension ARFieldTests {
    // Positive control with the extracted geometry. Only the orange seat is fitted.
    // Separately drawn arms and head test whether the other outlines disambiguate it.
    @Test func syntheticWholeMeshHasIndependentSupport() throws {
        let (_, mesh) = try inputs()
        let w = 1080
        let h = 760
        let ctxt = try #require(
            CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let rails = try mesh.rails()
        let span = rails[1].last!.x - rails[0].first!.x
        let known = ARFieldPose(
            yaw: 0, pitch: -15, scale: Double(w) * 0.36 / span, tx: 540, ty: 560, rms: 0, samples: 0)
        ctxt.setFillColor(CGColor(gray: 0, alpha: 1))
        ctxt.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctxt.translateBy(x: 0, y: Double(h))
        ctxt.scaleBy(x: 1, y: -1)
        for rail in rails {
            let pts = rail.map { known.project([$0.x, $0.y, 2135]) }
            ctxt.beginPath()
            let bottom = pts.map { CGPoint(x: $0.x, y: $0.y) }
            let top = pts.reversed().map { CGPoint(x: $0.x, y: $0.y - 36) }
            ctxt.addLines(between: bottom + top)
            ctxt.closePath()
            ctxt.setFillColor(CGColor(red: 0.8, green: 0.5, blue: 0.1, alpha: 1))
            ctxt.fillPath()
        }
        for part in mesh.parts where ["draw_arm_L", "draw_arm_R", "draw_head"].contains(part.id) {
            let outline = ARReferenceMatcher.hull(part.vertices.map(known.project))
            ctxt.beginPath()
            ctxt.addLines(between: outline.map { CGPoint(x: $0.x, y: $0.y) })
            ctxt.closePath()
            ctxt.setFillColor(CGColor(gray: 1, alpha: 1))
            ctxt.fillPath()
        }
        let input = try #require(ctxt.makeImage())
        let r = try ARFieldInspection(input).analyze(mesh)
        #expect(r.supportHistogram[3] > 0 && r.fullOutlineSupported)
        #expect(r.first.checks == 3 && r.first.rms < 2)
        #expect(abs(r.first.tx - known.tx) < 6 && abs(r.first.ty - known.ty) < 6)
    }
}

extension ARFieldTests {
    @Test @MainActor func projectionSelectorKeepsMeasurementsAndSamePhotoIsNotASecondTest() throws {
        let work = ARWorkspace()
        work.loadDemo()
        work.learnReference()
        let count = work.pairs.count
        work.locateAutomatically()
        #expect(!work.locating && work.pairs.count == count && work.canLearn)
        #expect(work.message.contains("原图"))
        work.sourceProjection = "unknown"
        #expect(!work.confirmedPlane && work.transform == nil && !work.canRelocate)
        #expect(work.pairs.count == count)
        work.sourceProjection = "perspective"
        #expect(work.pairs.count == count && !work.confirmedPlane)
    }
}
