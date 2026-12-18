import Foundation
import CoreGraphics
import Testing
@testable import tsjy

struct ARReferenceMatchingTests {
    private func profile() throws -> ARReferenceProfile {
        let image=try #require(ARDemoFixture.image())
        return try ARReferenceProfile.make(image:image,part:.gripperMount,transform:ARDemoFixture.transform,
            pairs:ARDemoFixture.features.map{ARPair(model:$0,image:ARDemoFixture.transform.project($0)!)},name:"test reference",isDemo:true)
    }
    @Test func learnedReferenceAutomaticallyRecoversTranslation() throws {
        let saved=try profile(),current=try #require(ARDemoFixture.image(shiftX:24,shiftY:14))
        let match=try ARReferenceMatcher.locate(profile:saved,in:current)
        #expect(match.matched>=12 && match.correlation>=0.82)
        for point in ARDemoFixture.features {
            let p=try #require(match.transform.project(point)),q=try #require(ARDemoFixture.transform.project(point))
            #expect(abs(p.x-q.x-24.0/640)<0.006)
            #expect(abs(p.y-q.y-14.0/640)<0.006)
        }
    }
    @Test func partialOcclusionKeepsEnoughIndependentRegions() throws {
        let saved=try profile(),current=try #require(ARDemoFixture.image(shiftX:16,shiftY:8))
        let c=try #require(CGContext(data:nil,width:640,height:640,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(current,in:CGRect(x:0,y:0,width:640,height:640))
        c.setFillColor(CGColor(gray:0.2,alpha:1));c.fill(CGRect(x:370,y:370,width:100,height:110))
        let occluded=try #require(c.makeImage()),match=try ARReferenceMatcher.locate(profile:saved,in:occluded)
        #expect(match.matched>=12 && match.matched<match.total)
        let p=try #require(match.transform.project(.init(x:0.5,y:0.5)))
        let q=try #require(ARDemoFixture.transform.project(.init(x:0.5,y:0.5)))
        #expect(abs(p.x-q.x-16.0/640)<0.008)
    }
    @Test func blankAndWrongAspectDoNotProduceAnOverlay() throws {
        let saved=try profile()
        let c=try #require(CGContext(data:nil,width:640,height:640,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        let blank=try #require(c.makeImage())
        #expect(throws:(any Error).self){try ARReferenceMatcher.locate(profile:saved,in:blank)}
        let wide=try #require(CGContext(data:nil,width:640,height:320,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        #expect(throws:ARReferenceError.self){try ARReferenceMatcher.locate(profile:saved,in:wide)}
    }
    @Test func profileRoundTripAndVersionValidation() throws {
        let saved=try profile(),data=try JSONEncoder().encode(saved)
        var loaded=try JSONDecoder().decode(ARReferenceProfile.self,from:data)
        try loaded.validate()
        #expect(loaded.samples.count==saved.samples.count && loaded.isDemo)
        loaded.modelID="wrong model"
        #expect(throws:ARReferenceError.self){try loaded.validate()}
    }
    @Test func sameOutlineWithDifferentTextureIsRejected() throws {
        let saved=try profile(),wrong=try #require(ARDemoFixture.image(textureSeed:9001))
        #expect(throws:(any Error).self){try ARReferenceMatcher.locate(profile:saved,in:wrong)}
    }
    @Test func smallRotationAndScaleRecoverTheWholePlane() throws {
        let saved=try profile(),base=try #require(ARDemoFixture.image())
        let c=try #require(CGContext(data:nil,width:640,height:640,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(gray:0.1,alpha:1));c.fill(CGRect(x:0,y:0,width:640,height:640))
        c.translateBy(x:332,y:311);c.rotate(by:2 * .pi/180);c.scaleBy(x:1.01,y:1.01);c.translateBy(x:-320,y:-320)
        let actual=c.ctm
        c.draw(base,in:CGRect(x:0,y:0,width:640,height:640))
        let current=try #require(c.makeImage()),match=try ARReferenceMatcher.locate(profile:saved,in:current)
        for p in ARDemoFixture.features {
            let initial=try #require(ARDemoFixture.transform.project(p))
            let target=CGPoint(x:initial.x*640,y:(1-initial.y)*640).applying(actual)
            let estimated=try #require(match.transform.project(p))
            #expect(hypot(estimated.x*640-target.x,(1-estimated.y)*640-target.y)<6)
        }
    }
    @MainActor @Test func candidateRequiresConfirmationAndSurvivesExport() async throws {
        let work=ARWorkspace();work.loadDemo();work.learnReference()
        #expect(work.profile != nil)
        work.moveDemo();work.locateAutomatically()
        for _ in 0..<500 {if !work.locating{break};try await Task.sleep(for:.milliseconds(20))}
        #expect(!work.locating && work.candidate != nil && work.transform==nil)
        let pending=try #require(work.packetForTransmission())
        #expect(ARInspectionHeader.decode(pending)?.0.transform==nil)
        work.confirmCandidate()
        #expect(work.transform != nil && work.candidate==nil)
        let packet=try #require(work.packetForTransmission())
        #expect(ARInspectionHeader.decode(packet)?.0.state.contains("合成演示")==true)
        #expect(ARInspectionHeader.decode(packet)?.0.alignmentMethod=="learned-reference")
        #expect(ARInspectionHeader.decode(packet)?.0.referenceID==work.profile?.id)
        let output=URL(fileURLWithPath:"/tmp/field_ar_v2/自动复定位演示")
        try work.exportEvidence(to:output)
        #expect(FileManager.default.fileExists(atPath:output.appendingPathComponent("虚影对照.png").path))
    }
    @MainActor @Test func unconfirmedIdentityAndCancelledWorkCannotLeaveAnOverlay() async throws {
        let work=ARWorkspace();work.loadDemo();work.learnReference();work.moveDemo();work.locateAutomatically()
        work.setIdentity("different")
        try await Task.sleep(for:.milliseconds(700))
        #expect(work.transform==nil && work.candidate==nil && !work.locating)
        work.chooseModelPoint(.init(x:0.2,y:0.2));work.chooseImagePoint(.init(x:0.3,y:0.3))
        #expect(work.pairs.isEmpty && work.pendingModelPoint==nil)
    }
    @MainActor @Test func demoCannotOverwriteSavedEquipmentReference() throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:directory)}
        let url=directory.appendingPathComponent("saved.arref"),existing=Data("existing equipment reference".utf8)
        try existing.write(to:url)
        let work=ARWorkspace(profileURL:url);work.loadDemo();work.learnReference()
        #expect(work.profile?.isDemo==true)
        #expect(try Data(contentsOf:url)==existing)
    }
    @MainActor @Test func withdrawingPlaneConfirmationClearsTheSharedOverlay() throws {
        let work=ARWorkspace();work.loadDemo()
        #expect(work.transform != nil)
        work.confirmedPlane=false
        #expect(work.transform==nil && !work.canLearn)
        let packet=try #require(work.packetForTransmission())
        #expect(ARInspectionHeader.decode(packet)?.0.transform==nil)
    }
}
