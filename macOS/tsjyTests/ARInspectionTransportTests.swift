import Foundation
import CoreGraphics
import Testing
@testable import tsjy

@MainActor struct ARInspectionTransportTests {
    @Test(.timeLimit(.minutes(1))) func realWebSocketTransportsInspectionWithoutVideoConfiguration() async throws {
        let server=VideoWebSocketServer()
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            do {try server.start(port:0,onReady:{continuation.resume(returning:$0)})}
            catch {continuation.resume(throwing:error)}
        }
        defer{server.stop()}
        let session=makeDirectWebSocketSession()
        let socket=session.webSocketTask(with:URL(string:"ws://127.0.0.1:\(port)")!)
        socket.resume()
        defer{socket.cancel(with:.normalClosure,reason:nil);session.invalidateAndCancel()}
        try await socket.send(.string("{\"type\":\"ping\"}"))
        _ = try await socket.receive() // handshake / pong establishes the receiver.
        let context=try #require(CGContext(data:nil,width:24,height:16,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        let image=try #require(context.makeImage()),jpeg=try #require(ARImages.jpeg(image))
        let h=ARInspectionHeader(sessionID:"network-test",sequence:1,sourceID:"test",captureTime:100,mode:"photo",part:.gripperMount,
            width:24,height:16,transform:.identity,state:"fixture",note:"no PLC or camera",matchedFeatures:6,opacity:0.8,showFill:false)
        let packet=try h.packet(jpeg:jpeg)
        server.broadcastInspection(packet)
        guard case .data(let received)=try await socket.receive() else{Issue.record("expected binary packet");return}
        #expect(received==packet)
        let state=ARReviewState();state.receive(received)
        #expect(state.header?.part == .gripperMount && state.image?.width == 24)
    }
}
