import Foundation
import RealityKit
import Testing
import simd

@testable import tsjy_V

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

    @Test func reviewIsBasedOnRecordedRequests() throws {
        let entries = ReviewItem.load()
        try #require(entries.count == 22)
        #expect(entries[7].name == "顺时针回转")
        #expect(entries[7].rtt == 95 && entries[7].latency == 245.0 && entries[7].n == 18)
        #expect(entries.allSatisfy { $0.result == "TIMEOUT" })
    }
    @Test func assetAndContext() async throws {
        let url = try #require(Bundle.main.url(forResource: "Assembly", withExtension: "usdz"))
        let model = try await Entity(contentsOf: url)
        let d = ReviewStageDirector()
        try d.prepare(model)
        let size = model.visualBounds(relativeTo: model).extents
        print("VOLUME EXTENTS", size)
        #expect(size.x > 0.63 && size.x < 0.66 && size.y > 0.25 && size.y < 0.35)
        let jacket = try #require(model.findEntity(named: "Jacket"))
        let clamp = try #require(model.findEntity(named: "Clamp_Ochre_Field") as? ModelEntity)
        var p = AssemblyPose()
        let space = BoundingBox(min: [-0.37, -0.23, -0.39], max: [0.37, 0.23, 0.39])
        let piece = try #require(model.findEntity(named: "Segment"))
        let bolt = try #require(model.findEntity(named: "Bolts"))
        let schedule = try #require(AssemblyMotion.demo)
        for t in [0.0, 3.6, 7.5, 9.0, 14.7, 21.4, 29.6, 3.6, 0.0] {
            p.time = t
            d.apply(p, to: model, space: space)
            let expected = schedule.matrices(at: t)["Segment"]!
            let actual = piece.transform.matrix
            for j in 0...3 { #expect(simd_distance(actual[j], expected[j]) < 0.00001) }
            #expect(bolt.isEnabled == (t >= schedule.release))
        }
        for stage: AssemblyAR.Phase? in [.pickup, .place, nil] {
            p.ar = stage
            p.time = stage == .pickup ? 3.6 : 8.8
            d.apply(p, to: model, space: space)
            let preview = model.findEntity(named: "ARPreview")
            #expect((preview != nil) == (stage != nil))
            if let phase = stage {
                let mesh = try #require(preview?.findEntity(named: "PreviewSurface"))
                let expected = try #require(AssemblyAR.Features.model?.solve(phase))
                #expect(simd_distance(mesh.transform.matrix.columns.3, expected.transform.columns.3) < 0.00001)
            }
        }
        for name in ["Turn", "Lift", "Slide", "Clamp", "System"] {
            p.highlight = name
            p.shell = name == "System"
            d.apply(p, to: model, space: space)
            #expect(jacket.isEnabled == p.shell)
            let paint = try #require(clamp.model?.materials.first as? PhysicallyBasedMaterial)
            #expect(paint.baseColor.texture != nil)
            #expect(paint.roughness.texture != nil)
            if name == "Clamp" { #expect(paint.emissiveIntensity > 0) }
            let bounds = model.visualBounds(relativeTo: nil)
            #expect(bounds.extents.x > 0.4 && bounds.extents.x < 0.75)
        }
    }
}
