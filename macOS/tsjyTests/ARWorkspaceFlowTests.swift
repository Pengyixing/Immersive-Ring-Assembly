import AppKit
import Testing
@testable import tsjy

@MainActor struct ARWorkspaceFlowTests {
    @Test func photoAlignmentExportsReviewedPixelsAndInvalidatesAfterEdits() throws {
        let directory=URL(fileURLWithPath:"/tmp/field_ar_v1/workflow-fixture",isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let expected=ARHomography(h:[0.7,0.13,0.08,-0.06,0.65,0.16,0.16,-0.09,1])
        let context=try #require(CGContext(data:nil,width:1000,height:1000,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray:0.12,alpha:1));context.fill(CGRect(x:0,y:0,width:1000,height:1000))
        context.setStrokeColor(CGColor(gray:0.85,alpha:1));context.setLineWidth(4)
        for contour in ARFixedPart.gripperMount.contours() {
            let points=contour.compactMap{expected.project($0)}.map{CGPoint(x:$0.x*1000,y:(1-$0.y)*1000)}
            context.beginPath();context.addLines(between:points);context.strokePath()
        }
        let image=try #require(context.makeImage()),jpeg=try #require(ARImages.jpeg(image))
        let input=directory.appendingPathComponent("合成透视端面.jpg")
        try jpeg.write(to:input)
        let workspace=ARWorkspace();workspace.loadPhoto(input)
        workspace.setIdentity("matched")
        for feature in ARRegistrationTests().features {
            workspace.chooseModelPoint(feature);workspace.chooseImagePoint(expected.project(feature)!)
        }
        workspace.align() // Identity / planar confirmation must precede alignment.
        #expect(workspace.transform==nil)
        workspace.confirmedSamePart=true;workspace.confirmedPlane=true;workspace.align()
        #expect(workspace.transform != nil)
        try workspace.exportEvidence(to:directory)
        let exported=try #require(ARImages.load(directory.appendingPathComponent("虚影对照.png")))
        #expect(exported.width==1000 && exported.height==1000)
        let record=try JSONDecoder().decode(ARInspectionHeader.self,from:Data(contentsOf:directory.appendingPathComponent("定位记录.json")))
        #expect(record.part == .gripperMount && record.transform != nil && record.sourceProjection=="perspective")
        let receiver=ARReviewState()
        workspace.sharing=true
        receiver.receive(try #require(workspace.packetForTransmission()))
        workspace.sharing=false
        let clear=try #require(workspace.clearSharePacket())
        #expect(clear.count<3000)
        receiver.receive(clear)
        #expect(receiver.expired(at:ProcessInfo.processInfo.systemUptime))
        workspace.sharing=true
        receiver.receive(try #require(workspace.packetForTransmission()))
        #expect(receiver.header?.mode=="photo" && receiver.header?.transform != nil)
        #expect(!receiver.expired(at:ProcessInfo.processInfo.systemUptime))
        // New point editing cannot leave the previous overlay visible to the headset.
        workspace.chooseModelPoint(.init(x:0.5,y:0.5));workspace.chooseImagePoint(.init(x:0.5,y:0.5))
        let edited=try #require(workspace.packetForTransmission())
        #expect(ARInspectionHeader.decode(edited)?.0.transform==nil)
        workspace.part = .tailFace
        let cleared=try #require(workspace.packetForTransmission())
        #expect(ARInspectionHeader.decode(cleared)?.0.mode=="cleared")
        #expect(workspace.pairs.isEmpty && !workspace.tracking)
    }
}
