import Foundation
import Testing

@testable import tsjy_V

@MainActor struct SiteSceneTests {
    @Test func staticPreviewMustNotCountAsSight() throws {
        let r = SceneReceiver()
        let client = VideoStreamClient()
        var video = 0
        var inspections = 0
        client.onSceneBlock = { r.receive($0) }
        client.onFrame = { _ in video += 1 }
        client.onInspection = { _ in inspections += 1 }
        let data = Data((0..<216000).map { UInt8(truncatingIfNeeded: $0) })
        let blocks = SceneTransfer.packets(cloud: data, created: Date(), imported: true, single: true)
        #expect(blocks.count == 12)
        for item in blocks.reversed() { client.applyMessageForTesting(.data(item)) }
        #expect(r.cloud == data)
        #expect(r.header?.imported == true && r.header?.single == true)
        #expect(video == 0 && inspections == 0)
        let mesh = PointSurface(bytes: data, cut: false)
        #expect(mesh.vertices.count == 96000 && mesh.faces.count == 288000)
        #expect(mesh.faces.max() == 95999)
        r.reset()
        #expect(r.cloud == nil)
    }
    @Test func partialOrCorruptFailsClosed() {
        let r = SceneReceiver()
        var blocks = SceneTransfer.packets(
            cloud: Data(repeating: 80, count: 54000), created: Date(), imported: false)
        blocks[0][blocks[0].count - 1] ^= 1
        r.receive(blocks[0])
        r.receive(blocks[0])
        r.receive(blocks[1])
        #expect(r.pending == 2 && r.cloud == nil)
        r.receive(blocks[2])
        #expect(r.cloud == nil && r.pending == 0)
        #expect(SceneTransfer.parse(Data([0])) == nil)
    }
}
