import CoreGraphics
import CryptoKit
import Foundation
import Testing

@testable import tsjy

struct ARStructureTests {
    private func sample() throws -> CGImage {
        let url = try #require(Bundle.main.url(forResource: "AR七月泥水盾构", withExtension: "jpg"))
        let hash = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        #expect(hash == "255d8009a8e692dc2145c773812cdeeaaf5b9e7224a28f2cebf1d31e969c3a5f")
        return try #require(ARImages.load(url, maximum: 2560))
    }
    @Test func julyArcIsNotTheShoeAndTheCenterIsNotThePhotoCenter() throws {
        let image = try sample()
        let r = try ARStructureDetector(image).detect()
        #expect(r.width == 1706 && r.height == 1280)
        let upper = try #require(r.upper)
        #expect(upper.observations.count > 750 && r.shoe.observations.count > 750)
        #expect(upper.path[40].y < 415 && r.shoe.path[40].y > 770)
        #expect(r.housing[0].distance(to: .init(x: 570, y: 438)) < 9)
        #expect(r.housing[1].distance(to: .init(x: 930, y: 439)) < 9)
        #expect(r.seamScores.min()! > 0.55)
        #expect((r.left + r.right).allSatisfy { $0.support > 0.58 })
        #expect(r.offset < -85 && r.offset > -120)
    }
    @Test func phoneCropAndIsolatedArcDoNotGetBorrowedOutlines() throws {
        let oldURL = try #require(Bundle.main.url(forResource: "AR现场参考", withExtension: "jpg"))
        let phone = try #require(ARImages.load(oldURL, maximum: 2560))
        let jpg = try sample()
        let top = try #require(jpg.cropping(to: CGRect(x: 0, y: 0, width: 1706, height: 410)))
        #expect(throws: ARStructureFailure.self) { try ARStructureDetector(phone).detect() }
        #expect(throws: ARStructureFailure.self) { try ARStructureDetector(top).detect() }
        let blank = try #require(
            CGContext(
                data: nil, width: 650, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .makeImage())
        #expect(throws: ARStructureFailure.self) { try ARStructureDetector(blank).detect() }
    }
    @Test func heldOutLowerArcMovesWithUpperCornersUnderRotationAndCrop() throws {
        let jpg = try sample()
        let r = try ARStructureDetector(jpg).detect()
        for (angle, zoom) in [(12.0, 1.0), (-10.0, 1.0), (5.0, 1.08)] {
            let pair = try ARStructureTrial.run(jpg, sample: r, rotationLeft: angle, scale: zoom)
            let stats = pair.stats
            #expect(stats.sourceCut < Int(r.shoe.path.map(\.y).min()!))
            #expect(stats.width < r.width && stats.height < r.height)
            #expect(abs(stats.estimatedLeft - angle) < 0.5 && abs(stats.estimatedScale - zoom) < 0.02)
            #expect(stats.visibleSamples > 65 && stats.mean < 4 && stats.maximum < 7)
            #expect(stats.projectedOutlines.count >= 5)
            // The masked frame may support the two image anchors but has no
            // direct evidence for the lower plate on its own.
            if angle == 12 {
                #expect(throws: ARStructureFailure.self) { try ARStructureDetector(pair.masked).detect() }
                let again = try ARStructureDetector(pair.reveal).detect()
                #expect(abs(again.tilt - r.tilt + angle) < 1)
                #expect(again.housing[0].distance(to: stats.anchors[0]) < 8)
                #expect(again.shoe.path[40].distance(to: stats.projectedShoe[40]) < 100)
            }
        }
    }
    @Test @MainActor func onlyStaticStructurePhotoCanBeSharedAndCleared() async throws {
        let jpg = try sample()
        let result = try await Task.detached(priority: .userInitiated) { try ARStructureDetector(jpg).detect() }.value
        let workspace = ARWorkspace()
        let report = try ARStructureExport.render(ARStructureReport(image: jpg, result: result))
        try workspace.shareStructure(report, captured: 10, example: true)
        let data = try #require(workspace.packetForTransmission())
        var h = try #require(ARInspectionHeader.decode(data)?.0)
        #expect(h.part == .photoStructure && h.alignmentMethod == "photo-structure")
        #expect(h.mode == "photo" && h.matchedFeatures == 0 && h.transform == nil && h.referenceID == nil)
        #expect(!workspace.canTrack && !workspace.canLearn && workspace.review.header?.part == .photoStructure)
        #expect(!h.part.source.contains("DEMO-RING"))
        h.transform = .identity
        #expect(!h.valid)
        workspace.endFieldShare()
        let cleared = try #require(workspace.packetForTransmission())
        #expect(ARInspectionHeader.decode(cleared)?.0.mode == "cleared" && !workspace.sharing)
    }
}
