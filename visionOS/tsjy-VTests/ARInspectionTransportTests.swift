import Foundation
import CoreGraphics
import Testing
@testable import tsjy_V

@MainActor struct ARInspectionTransportTests {
    @Test func inspectionIsReceivedWithoutTouchingLiveVideoOrControl() throws {
        let client=VideoStreamClient(),model=AppModel()
        var received=0,videoFrames=0,configs=0
        client.onInspection={received += 1;model.arReview.receive($0)}
        client.onFrame={_ in videoFrames += 1}
        client.onConfiguration={_ in configs += 1}
        let context=try #require(CGContext(data:nil,width:24,height:16,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        let image=try #require(context.makeImage()),jpeg=try #require(ARImages.jpeg(image))
        var h=ARInspectionHeader(sessionID:"test",sequence:1,sourceID:"test",captureTime:100,mode:"photo",part:.gripperMount,
            width:24,height:16,transform:.identity,state:"fixture",note:"test",matchedFeatures:6,opacity:0.8,showFill:false)
        client.applyMessageForTesting(.data(try h.packet(jpeg:jpeg)))
        #expect(received==1 && videoFrames==0 && configs==0)
        #expect(model.arReview.image?.width==24)
        #expect(model.receivedFrameCount==0 && model.displayedFrameCount==0)
        h.mode="cleared";h.sequence=2
        client.applyMessageForTesting(.data(try h.packet(jpeg:jpeg)))
        #expect(model.arReview.expired(at:ProcessInfo.processInfo.systemUptime))
        model.disconnect()
        #expect(model.arReview.header==nil)
    }
}
