import AppKit
import SceneKit
import SwiftUI
import Testing
import simd

@testable import tsjy

@MainActor struct AssemblyReviewTests {
    @Test func verifySimulatedRegistration() throws {
        let features = try #require(AssemblyAR.Features.model)
        let track = try #require(AssemblyMotion.demo)
        for phase: AssemblyAR.Phase in [.pickup, .place] {
            let s = try #require(features.solve(phase))
            let t: Double = phase == .pickup ? 6.7 : 20.3
            let pose = try #require(track.matrices(at: t)["Segment"])
            #expect(simd_length(s.delta(t)) < 0.0001)
            #expect(abs(s.angularError(t)) < 0.005)
            for i in 0...3 { #expect(simd_length(s.transform[i] - pose[i]) < 0.0001) }
        }
        var faces = features.seams
        faces[5].x += 0.02
        #expect(AssemblyAR.Features.fromSeams(faces) == nil)
        var holes = features.bores
        holes[0] = holes[1]
        #expect(AssemblyAR.Features.fromBores(holes) == nil)
        let offset = SIMD3<Float>(0.05, -0.12, 0.02)
        let moved = try #require(AssemblyAR.Features.fromSeams(features.seams.map { $0 + offset }))
        let base = try #require(features.solve(.place))
        #expect(simd_length(moved.center - base.center - offset) < 0.00001)
    }
    @Test func guidanceRequiresBothConfirmations() throws {
        var ar = AssemblyAR()
        #expect(ar.seek(29.6) == 3.6)
        let refused0 = ar.confirm(3.6)
        #expect(!refused0)
        ar.occluded = true
        ar.scan(3.6)
        #expect(ar.failed && ar.visible(3.6) == nil)
        ar.clearObservation()
        ar.scan(3.6)
        #expect(ar.visible(3.6) == .pickup)
        let accepted0 = ar.confirm(3.6)
        #expect(accepted0)
        #expect(ar.seek(29.6) == 8.8)
        let refused1 = ar.confirm(8.8)
        #expect(!refused1)
        ar.scan(8.8)
        let accepted1 = ar.confirm(8.8)
        #expect(accepted1)
        #expect(ar.visible(20.3) == .place)
        #expect(ar.visible(29.6) == nil)
        #expect(ar.seek(0) == 0)
        #expect(ar.seek(29.6) == 3.6)
    }

    @Test func panelHasOneSupportAndNoJump() throws {
        let p = try #require(AssemblyMotion.demo)
        #expect(p.stops.count == 10)
        #expect(p.owner(at: 0) == .cart)
        #expect(p.owner(at: p.grip) == .clamp)
        #expect(p.owner(at: p.release) == .ring)
        let socket = SIMD4<Float>(4.22 * 0.05, (-1.56 + 0.55) * 0.05, 0, 1)
        let claw = SIMD4<Float>(0.67 * 0.05, (-2.50 + 0.55) * 0.05, 0, 1)
        let end = p.matrices(at: p.release)["Segment"]!
        for i in 0...888 {
            let t = Double(i) / 30
            let m = p.matrices(at: t)
            let panel = m["Segment"]!
            switch p.owner(at: t) {
            case .cart: #expect(simd_distance(panel * socket, m["Trolley"]! * socket) < 0.00001)
            case .clamp: #expect(simd_distance(panel * socket, m["Clamp"]! * claw) < 0.00001)
            case .ring: #expect(panel == end)
            }
        }
        for t in [p.grip, p.release] {
            let a = p.matrices(at: t - 0.001)["Segment"]!
            let b = p.matrices(at: t + 0.001)["Segment"]!
            #expect(simd_distance(a * socket, b * socket) < 0.00001)
        }
        #expect(p.matrices(at: p.duration)["Clamp"]! == p.matrices(at: 0)["Clamp"]!)
        #expect(p.matrices(at: p.duration)["Segment"]! != p.matrices(at: 0)["Segment"]!)
    }

    @Test func contextAndReview() throws {
        let events = ReviewItem.load()
        try #require(events.count == 22)
        #expect(events[7].n == 18 && events[7].latency == 245.0 && events[7].rtt == 95)
        let director = AssemblyStage.Director()
        let scn = SCNView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        try director.load(scn)
        var pose = AssemblyPose()
        pose.shell = false
        pose.highlight = "Turn"
        director.apply(pose)
        let jacket = try #require(director.root.childNode(withName: "Jacket", recursively: true))
        #expect(jacket.isHidden)
        pose.shell = true
        pose.highlight = "Slide"
        director.apply(pose)
        #expect(!jacket.isHidden)
        let slide = try #require(director.root.childNode(withName: "Slide_Ivory_Field", recursively: true))
        let paint = try #require(slide.geometry?.firstMaterial)
        #expect(paint.diffuse.contents != nil && !(paint.diffuse.contents is NSColor))
        #expect(paint.emission.contents as? NSColor != NSColor.black)
        pose.highlight = ""
        director.apply(pose)
        #expect(paint.emission.contents as? NSColor == NSColor.black)
        #expect(paint.diffuse.contents != nil && !(paint.diffuse.contents is NSColor))
        let root = director.root
        #expect(root.childNode(withName: "Clamp", recursively: true) != nil)
        #expect(root.boundingBox.max.x > 0.3)
        let piece = try #require(root.childNode(withName: "Segment", recursively: true))
        let clamp = try #require(root.childNode(withName: "Clamp", recursively: true))
        let bolts = try #require(root.childNode(withName: "Bolts", recursively: true))
        #expect(clamp.boundingBox.max.y < 0)
        #expect(piece.boundingBox.min.x > 0.15)
        #expect(bolts.isHidden)
        for stage: AssemblyAR.Phase? in [.pickup, .place, nil] {
            pose.ar = stage
            director.apply(pose)
            let preview = root.childNode(withName: "ARPreview", recursively: true)
            #expect((preview != nil) == (stage != nil))
        }
        let initial = piece.simdTransform
        pose.time = 14.7
        director.apply(pose)
        #expect(piece.simdTransform != initial)
        let mid = piece.simdTransform
        pose.time = 22.5
        director.apply(pose)
        #expect(!bolts.isHidden)
        let placed = piece.simdTransform
        pose.time = 29.6
        director.apply(pose)
        #expect(placed == piece.simdTransform)
        pose.time = 14.7
        director.apply(pose)
        #expect(mid == piece.simdTransform)
        pose.time = 0
        director.apply(pose)
        #expect(initial == piece.simdTransform)
        #expect(bolts.isHidden)
    }
    @Test func macPresentation() async throws {
        let size = CGSize(width: 1000, height: 768)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: AssemblyReview())
        window.contentView = host
        window.setContentSize(size)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(950))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        func find(_ v: NSView) -> SCNView? {
            if let s = v as? SCNView { return s }
            for c in v.subviews { if let s = find(c) { return s } }
            return nil
        }
        let scn = try #require(find(host))
        #expect(scn.scene != nil && scn.bounds.height > 325)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let rect = host.convert(scn.bounds, from: scn)
        let layer = scn.snapshot()
        #expect(abs(host.bounds.height - size.height) < 1)
        let img = NSImage(size: size, flipped: host.isFlipped) { bounds in
            bitmap.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            layer.draw(
                in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        let jpeg = try #require(
            img.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(
                using: .jpeg, properties: [.compressionFactor: 0.95]))
        try jpeg.write(to: Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Review.jpg"))
    }
}
