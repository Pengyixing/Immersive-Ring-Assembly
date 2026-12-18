import Foundation
import CoreGraphics
import Testing
@testable import tsjy_V

struct ARRegistrationTests {
    let features = [ARPoint(x:0.12,y:0.165),ARPoint(x:0.88,y:0.165),ARPoint(x:0.88,y:0.835),
                    ARPoint(x:0.12,y:0.835),ARPoint(x:0.5,y:0.276),ARPoint(x:0.724,y:0.5),
                    ARPoint(x:0.5,y:0.724),ARPoint(x:0.276,y:0.5)]
    @Test func partialFeaturesRecoverWholePlanePerspective() throws {
        let expected=ARHomography(h:[0.7,0.13,0.08,-0.06,0.65,0.16,0.16,-0.09,1])
        let pairs=features.map{ARPair(model:$0,image:expected.project($0)!)}
        let (actual,error)=try ARHomography.validated(pairs,width:1000,height:700)
        #expect(error<0.001)
        for point in ARFixedPart.gripperMount.contours().flatMap({$0}) {
            #expect(actual.project(point)!.distance(to:expected.project(point)!)<0.00001)
        }
    }
    @Test func independentHoldoutCatchesWrongPair() {
        var pairs=features.map{ARPair(model:$0,image:$0)}
        pairs[pairs.count-1].image.x += 0.12
        #expect(throws:ARRegistrationError.self) {try ARHomography.validated(pairs,width:1000,height:700)}
    }
    @Test func collinearAndConcentratedFeaturesAreRejected() {
        let line=(0..<6).map{ARPoint(x:0.1+Double($0)*0.1,y:0.5)}
        #expect(throws:ARRegistrationError.self){try ARHomography.solve(line.map{ARPair(model:$0,image:$0)})}
        let tiny=features.map{ARPoint(x:0.5+$0.x*0.001,y:0.5+$0.y*0.001)}
        #expect(throws:ARRegistrationError.self){try ARHomography.solve(tiny.map{ARPair(model:$0,image:$0)})}
    }
    @Test func horizonCrossingAndNonfiniteTransformsRejected() {
        #expect(!ARHomography(h:[1,0,0,0,1,0,-2,0,1]).isBounded)
        #expect(ARHomography(h:[Double.nan,0,0,0,1,0,0,0,1]).project(.init(x:0.5,y:0.5))==nil)
    }
    @Test func localTextureTrackingRecoversTranslationAndRejectsOcclusion() throws {
        let w=240,h=240
        var seed: UInt32=123
        let pixels=(0..<w*h).map{_ -> UInt8 in seed=1664525 &* seed &+ 1013904223;return UInt8(truncatingIfNeeded:seed>>24)}
        let reference=ARGrayImage(width:w,height:h,pixels:pixels)
        let pairs=features.map{ARPair(model:$0,image:$0)}
        var tracker=ARPatchTracker(reference:reference,pairs:pairs)
        var moved=[UInt8](repeating:0,count:w*h)
        for y in 4..<h {for x in 6..<w {moved[y*w+x]=pixels[(y-4)*w+x-6]}}
        let (transform,count,_)=try tracker.track(ARGrayImage(width:w,height:h,pixels:moved))
        #expect(count==8)
        let middle=try #require(transform.project(ARPoint(x:0.5,y:0.5)))
        #expect(abs(middle.x-0.525)<0.007)
        #expect(abs(middle.y-(0.5+4.0/240))<0.007)
        #expect(throws:ARRegistrationError.self){try tracker.track(ARGrayImage(width:w,height:h,pixels:[UInt8](repeating:0,count:w*h)))}
    }
    @Test func imageCoordinateOriginAndJPEGPacketRoundTrip() throws {
        let context=try #require(CGContext(data:nil,width:100,height:80,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray:0,alpha:1));context.fill(CGRect(x:0,y:0,width:100,height:80))
        context.setFillColor(CGColor(gray:1,alpha:1));context.fill(CGRect(x:0,y:60,width:100,height:20))
        let image=try #require(context.makeImage()),gray=try #require(ARGrayImage(image:image))
        #expect(gray.pixels[5*100+10]>200)
        #expect(gray.pixels[70*100+10]<30)
        let jpeg=try #require(ARImages.jpeg(image))
        let h=ARInspectionHeader(sessionID:"test",sequence:1,sourceID:"fixture",captureTime:100,mode:"frozen",part:.gripperMount,width:100,height:80,
            transform:.identity,state:"test",note:"fixture only",matchedFeatures:6,opacity:0.8,showFill:false)
        let packet=try h.packet(jpeg:jpeg)
        let (decoded,payload)=try #require(ARInspectionHeader.decode(packet))
        #expect(decoded.part == .gripperMount)
        #expect(payload==jpeg)
        #expect(ARInspectionHeader.decode(Data(repeating:0,count:230_000))==nil)
    }
    @MainActor @Test func duplicatePacketsCannotRefreshStaleLiveOverlayAndDisconnectClearsIt() throws {
        let context=try #require(CGContext(data:nil,width:20,height:20,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        let image=try #require(context.makeImage())
        let jpeg=try #require(ARImages.jpeg(image))
        let h=ARInspectionHeader(sessionID:"test",sequence:1,sourceID:"camera",captureTime:100,mode:"live",part:.gripperMount,width:20,height:20,
            transform:.identity,state:"test",note:"fixture only",matchedFeatures:6,opacity:0.8,showFill:false)
        let data=try h.packet(jpeg:jpeg),review=ARReviewState()
        review.receive(data);let first=review.receivedAt
        review.receive(data)
        #expect(review.receivedAt==first)
        #expect(review.expired(at:first+3))
        review.reset();#expect(review.image==nil && review.header==nil)
    }
}

extension ARRegistrationTests {
    @Test func localObservationsCannotCarryAnUnverifiedTransform() throws {
        var header=ARInspectionHeader(sessionID:"gripper-test",sequence:1,sourceID:"gripper-review",captureTime:12,
            mode:"photo",part:.gripperMount,width:640,height:300,transform:nil,state:"局部弧边",note:"未定位总成",
            matchedFeatures:0,opacity:1,showFill:false,alignmentMethod:"observed-edge")
        #expect(header.valid)
        header.transform = .identity
        #expect(!header.valid)
        header.transform=nil;header.mode="live"
        #expect(!header.valid)
    }
}

extension ARRegistrationTests {
    @Test func otherProjectSampleIsStaticAndHasNoShanghaiDrawing() {
        var h=ARInspectionHeader(sessionID:"sample",sequence:1,sourceID:"photo-structure",captureTime:1,
            mode:"photo",part:.photoStructure,width:1280,height:1100,transform:nil,state:"观察",note:"静态",
            matchedFeatures:0,opacity:1,showFill:false,alignmentMethod:"photo-structure")
        #expect(h.valid && !h.part.source.contains("DEMO-RING") && h.part.contours().isEmpty)
        h.transform = .identity
        #expect(!h.valid)
        h.transform=nil;h.mode="live"
        #expect(!h.valid)
        h.mode="photo";h.part = .gripperMount
        #expect(!h.valid)
    }
}

extension ARRegistrationTests {
    @Test @MainActor func flattenedLiveFrameExpiresAsAWholeAndCannotCarryAPose() throws {
        let context = try #require(CGContext(data:nil,width:16,height:12,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let jpeg = try #require(ARImages.jpeg(image))
        var h=ARInspectionHeader(sessionID:"seq",sequence:1,sourceID:"camera-structure",captureTime:1,
            mode:"live",part:.photoStructure,width:16,height:12,transform:nil,state:"观察",note:"同帧",
            matchedFeatures:0,opacity:1,showFill:false,sourceProjection:"inspection-frame",
            ageAtSend:0.35,alignmentMethod:"tracked-structure",isSynthetic:false)
        #expect(h.valid)
        let review = ARReviewState()
        review.receive(try h.packet(jpeg:jpeg))
        let t = review.receivedAt
        #expect(review.visibleImage(at:t+0.80) != nil)
        #expect(review.visibleImage(at:t+0.95) == nil)
        h.isSynthetic = true
        #expect(!h.valid)
        h.isSynthetic = false
        h.transform = .identity
        #expect(!h.valid)
        h.transform = nil
        h.part = .tailFace
        #expect(!h.valid)
    }
}
