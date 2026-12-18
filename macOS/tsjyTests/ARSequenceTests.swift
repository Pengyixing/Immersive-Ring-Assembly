import AppKit
import Foundation
import SwiftUI
import Testing

@testable import tsjy

struct ARSequenceTests {
    private func sample() throws -> CGImage {
        let path = try #require(Bundle.main.url(forResource: "AR七月泥水盾构", withExtension: "jpg"))
        return try #require(ARImages.load(path, maximum: 2560))
    }
    @Test func refitRejectsOneRegionClusterAndContradictoryArm() throws {
        let t = ARFrameMotion(a: 1.03, b: 0.08, tx: 19, ty: -13)
        var votes = [ARFrameMatch]()
        for i in 0..<12 {
            let p = ARPoint(x: Double(40 + i * 65), y: Double(110 + (i % 4) * 27))
            let zone: ARFrameMatch.Zone = i < 4 ? .left : (i < 8 ? .center : .right)
            var target = t.map(p)
            if i == 9 { target.x += 70 }
            votes.append(.init(zone: zone, ref: p, observed: target))
        }
        let result = try #require(ARSequenceTracker.consensus(votes, width: 850, unit: 1.5))
        #expect(result.1.count == 11 && abs(result.0.degrees - t.degrees) < 0.001)
        let cluster = votes.map { ARFrameMatch(zone: .left, ref: $0.ref, observed: $0.observed) }
        #expect(ARSequenceTracker.consensus(cluster, width: 850, unit: 1.5) == nil)
        #expect(ARSequenceTracker.consensus(votes, width: 4000, unit: 1.5) == nil)
        let conflict = votes.map { m in
            ARFrameMatch(
                zone: m.zone, ref: m.ref,
                observed: m.zone == .right ? .init(x: m.observed.x + 45, y: m.observed.y) : m.observed)
        }
        #expect(ARSequenceTracker.consensus(conflict, width: 850, unit: 1.5) == nil)
    }
    @Test func occlusionJumpAndIndependentShoe() throws {
        let photo = try sample()
        var engine = ARSequenceTracker()
        let indices = [0, 1, 4, 7, 10, 12, 14, 16, 17, 19, 21, 25, 29, 31, 33, 35, 36, 39, 43, 47, 49, 53, 56, 60]
        for i in indices {
            let f = try ARSequenceFixture.make(photo, index: i)
            let r = try engine.process(f.image, time: Double(i) / 8)
            switch i {
            case 0, 35:
                #expect(r.status == .pending && r.motion == nil)
                if i == 35 { #expect(r.reseeded) }
            case 31, 33: #expect(r.status == .lost && r.motion == nil)
            case 17, 19: #expect(r.status == .predicted && r.shoeChecks.isEmpty && !r.canShare)
            case 21: #expect(r.status == .unsupported && !r.shoeVisible)
            case 49, 53: #expect(r.status == .conflict && !r.shoeVisible && !r.canShare)
            default: #expect(r.status == .locked, "index \(i) status \(r.status)")
            }
            if i == 7 { #expect(r.inferred.contains(.left) && !r.canShare) }
            if i == 12 { #expect(r.hidden.contains(.left) && !r.canShare) }
            if r.shoeVisible, let shape = r.reference, let t = r.motion {
                let errors = shape.shoe.path.map { t.map($0).distance(to: f.truth.map($0)) }
                #expect(errors.count == 81 && errors.max()! < 4)
            }
        }
    }
    @Test func mismatchedPhoneAndTimeGapsMustNotReuseLastFrame() throws {
        let image = try sample()
        var tracker = ARSequenceTracker()
        _ = try tracker.process(image, time: 1)
        let first = try tracker.process(image, time: 1.125)
        #expect(first.canShare)
        let duplicate = try tracker.process(image, time: 1.125)
        #expect(duplicate.motion == nil)
        let afterGap = try tracker.process(image, time: 4)
        #expect(afterGap.status == .pending && afterGap.motion == nil)
        let old = try #require(Bundle.main.url(forResource: "AR现场参考", withExtension: "jpg"))
        let other = try #require(ARImages.load(old, maximum: 2560))
        let phone = try tracker.process(other, time: 4.2)
        #expect(phone.status == .searching && phone.reference == nil)
        let again = try tracker.process(image, time: 5)
        #expect(again.motion == nil)
    }
    @Test @MainActor func onlyVerifiedCameraFrameAndEpochMayBeSent() async throws {
        let image = try sample()
        let reader = ARSequenceInput()
        let work = ARWorkspace()
        // Replay fixed presentation times independently of Debug build speed.
        // Rebase the verified camera packet at the instant of transport.
        work.receiveLive(image, time: 10, source: "test-camera")
        let epoch = work.cameraEpoch
        _ = try await reader.camera(image, captured: 10, epoch: epoch)
        let decoded = try await reader.camera(image, captured: 10.125, epoch: epoch)
        try work.shareSequence(decoded)
        #expect(!work.sharing)
        let now = Date().timeIntervalSince1970
        let frame = ARSequenceFrame(
            image: decoded.image, time: now, description: decoded.description,
            reading: decoded.reading, cameraEpoch: epoch)
        #expect(frame.reading.canShare)
        work.receiveLive(image, time: now, source: "test-camera")
        var local = frame
        local.cameraEpoch = nil
        try work.shareSequence(local)
        #expect(!work.sharing)
        try work.shareSequence(frame)
        let packet = try #require(work.packetForTransmission())
        let h = try #require(ARInspectionHeader.decode(packet)?.0)
        #expect(h.mode == "live" && h.alignmentMethod == "tracked-structure" && h.part == .photoStructure)
        #expect(h.transform == nil && h.referenceID == nil && work.sharing)
        #expect(work.review.visibleImage(at: work.review.receivedAt + 1.26) == nil)
        work.cameraChanged()
        #expect(!work.sharing && work.review.image == nil)
        try work.shareSequence(frame)
        let clear = try #require(work.packetForTransmission())
        #expect(ARInspectionHeader.decode(clear)?.0.mode == "cleared")
    }
    @Test @MainActor func playerCanPauseStepRestartAndDropOldSource() async throws {
        let player = ARSequencePlayer()
        let work = ARWorkspace()
        defer { player.close(work) }
        player.start(.sample, work, pauseAfter: 6)
        player.start(.sample, work, pauseAfter: 2)
        for _ in 0..<120 {
            if !player.running { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(player.count == 2 && player.frame?.reading.status == .locked)
        player.step()
        for _ in 0..<40 {
            if !player.running { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(player.count == 3 && player.rows.count == 3 && !player.running)
        player.share(true, work)
        #expect(!player.sharing && !work.sharing)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: path) }
        try player.writeCSV(path)
        let lines = try String(contentsOf: path, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 4 && Set(lines.map { $0.components(separatedBy: ",").count }).count == 1)
        player.start(.camera, work)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(100))
        work.cameraChanged()
        try await Task.sleep(for: .milliseconds(250))
        #expect(!player.running && player.frame == nil && !work.sharing)
    }
    @Test @MainActor func smallWindowLoadsPreviewWithoutServices() async throws {
        let work = ARWorkspace()
        let screen = ScrollView {
            ARSequenceView(work: work, isOfflinePreview: true).padding(18).frame(
                maxWidth: .infinity, alignment: .leading)
        }.frame(width: 784, height: 750).background(Color(white: 0.96)).preferredColorScheme(.light)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 784, height: 750), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: screen)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        var bytes = Data()
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            #expect(abs(host.bounds.width - 784) < 1)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            bytes = try #require(bitmap.representation(using: .png, properties: [:]))
            if bytes.count > 180000 { break }
        }
        try bytes.write(
            to: FileManager.default.temporaryDirectory.appendingPathComponent("TSJY-AR-Sequence.png"),
            options: .atomic)
        #expect(bytes.count > 180000 && !work.sharing && work.transform == nil)
    }
}
