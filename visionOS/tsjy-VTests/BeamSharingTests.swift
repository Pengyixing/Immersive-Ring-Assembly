import Foundation
import simd
import Testing
@testable import tsjy_V

@MainActor struct BeamSharingTests {
  @Test func privateWiFiAndPinOnly() {
    for ip in ["192.168.2.30","172.16.0.9","172.31.5.2","10.20.42.13"] {
      #expect(BeamPacket.validAddress(ip))
    }
    for ip in ["172.32.1.1","100.64.0.1","127.0.0.1","example.com","10.0.0.1:9","224.0.0.1",""] {
      #expect(!BeamPacket.validAddress(ip))
    }
    #expect(BeamPacket.fingerprint(Data("abc".utf8))=="BA7816BF8F01")
    #expect(BeamPacket.validPin(BeamPacket.clean("ba78 16bf-8f01")))
    #expect(!BeamPacket.validPin("01234567"))
    #expect(!BeamPacket.validPin("0123456789XZ"))
    #expect(BeamPacket.pose.frame(Data([7,8])) == Data([1,0,0,0,2,7,8]))
  }
  @Test func fullPanoramaHonorsVisionSeamAndPitch() {
    var eye = matrix_identity_float4x4
    let a = BeamPose.panorama(eye: eye, center: .zero)
    #expect(a.forward == [1,0,0])
    eye = RingRegistration.rotate(-90,[0,1,0])
    let b = BeamPose.panorama(eye: eye, center: .zero)
    #expect(abs(b.forward[0]) < 0.001 && b.forward[2] < -0.999)
    let up = BeamPose.panorama(eye: RingRegistration.rotate(30,[1,0,0]), center: .zero)
    #expect(abs(up.forward[1] - 0.5) < 0.001)
    let leaned = BeamPose.panorama(eye: RingRegistration.shift([1,0,0]), center: .zero)
    #expect(leaned.forward[2] < -0.08)
  }
  @Test func galleryAndPhysicalLeanInMetres() throws {
    let eye = RingRegistration.shift([0,1.55,0])
    var p = RingPose()
    p.hand = RingHand()
    p.inside = true
    p.session = p.hand!.ring
    for station in RingStation.allCases {
      let site = station.placement(eye).transform
      let pose = try #require(BeamPose.model(p, site: site, eye: eye))
      let pos = SIMD3(pose.position[0],pose.position[1],-pose.position[2])
      #expect(simd_distance(pos,station.position)<0.0001)
      let moved = try #require(BeamPose.model(p, site: site, eye: eye*RingRegistration.shift([0.21,0,0])))
      let actual = SIMD3(moved.position[0],moved.position[1],-moved.position[2])
      #expect(abs(simd_distance(pos,actual) - 0.21) < 0.0001)
      let turned = try #require(BeamPose.model(p, site: site, eye: eye*RingRegistration.rotate(60,[0,1,0])))
      #expect(turned.position == pose.position && turned.forward != pose.forward)
      #expect(turned.parts.contains { $0.id=="Clamp" })
      #expect(turned.parts.contains { $0.id=="Trolley" })
      if station == .rightGallery {
        Attachment.record(try JSONEncoder().encode(pose), named:"beam-right.json")
      }
    }
  }
  @Test func everySeatAndKeyBlockAreDistinct() throws {
    var p=RingPose()
    p.inside=true
    p.demonstrating=true
    let eye=RingRegistration.shift([0,1.55,0])
    let site=RingStation.gallery.placement(eye).transform
    var recordedTarget=false
    for _ in 0..<111 {
      let pose=try #require(BeamPose.model(p,site:site,eye:eye))
      let nodes=pose.parts
      #expect(Set(nodes.map(\.id)).count == nodes.count)
      #expect(nodes.filter{$0.id.hasPrefix("Slot")}.count==p.session.filled.count)
      #expect(pose.count==p.session.filled.count)
      #expect(nodes.allSatisfy{$0.m.count==12 && $0.m.allSatisfy(\.isFinite)})
      let orthogonal = nodes.allSatisfy { node in
        let m = node.m
        let x = simd_normalize(SIMD3(m[0],m[1],m[2]))
        let y = simd_normalize(SIMD3(m[3],m[4],m[5]))
        let z = simd_normalize(SIMD3(m[6],m[7],m[8]))
        return simd_dot(simd_cross(x,y),z) > 0.99 && m.allSatisfy { abs($0) <= 100 }
      }
      #expect(orthogonal && nodes.count <= 68)
      let bytes=try JSONEncoder().encode(pose)
      #expect(bytes.count<131072)
      if !recordedTarget && nodes.contains(where: { $0.id == "Target" }) {
        recordedTarget=true
        Attachment.record(bytes, named:"beam-target.json")
      }
      if p.session.done {
        #expect(nodes.contains{$0.id=="Slot5" && $0.source=="SegmentK"})
        #expect(pose.count==10)
        Attachment.record(bytes, named:"beam-ring.json")
        break
      }
      p.session.advance(49)
    }
    #expect(p.session.done)
    #expect(recordedTarget)
  }
  @Test func shareOnlyFullPanoramaWithoutSiteName() throws {
    var c=VideoConfiguration(codec:"h264", width:1280, height:640, targetFPS:20, bitrate:8_000_000,
                             nalUnitHeaderLength:4, parameterSets:["Zw==","aA=="], streamName:"private-site")
    let bytes=try #require(BeamPose.configuration(c))
    let sent=try JSONDecoder().decode(VideoConfiguration.self,from:bytes)
    #expect(sent.streamName=="Beam" && sent.parameterSets==c.parameterSets)
    #expect(!String(decoding:bytes,as:UTF8.self).contains("private-site"))
    c.height=720
    #expect(BeamPose.configuration(c)==nil)
    c.height=640
    c.codec="hevc"
    #expect(BeamPose.configuration(c)==nil)
  }
  @Test func avccEnvelopeKeepsVideoPayloadAndNoControlData() throws {
    let bytes=Data([0,0,0,3,0x65,0x11,0x10])
    let frame=FrameSnapshot(sequence:18,timestamp:12.5,size:.init(width:1280,height:640),
                            codec:"h264",isKeyframe:true,payload:bytes)
    let data=try #require(BeamPose.video(frame))
    let separator=try #require(data.firstIndex(of:10))
    let header=try JSONDecoder().decode(VideoFrameHeader.self, from: data.prefix(upTo:separator))
    #expect(header.type=="videoFrame" && header.sequence==18 && header.isKeyframe)
    #expect(data.suffix(from:separator+1)==bytes)
    var invalid=frame
    invalid.codec="unknown"
    #expect(BeamPose.video(invalid)==nil)
  }
}
