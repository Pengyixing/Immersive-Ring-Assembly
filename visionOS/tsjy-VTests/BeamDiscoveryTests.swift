import Darwin
import Foundation
import Testing
@testable import tsjy_V

@MainActor struct BeamDiscoveryTests {
  private let proof = BeamIdentityProof(Data("abc".utf8))
  private let other = BeamIdentityProof(Data("another certificate".utf8))

  private func ipv4(_ text: String) -> Data {
    var endpoint = sockaddr_in()
    endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    endpoint.sin_family = sa_family_t(AF_INET)
    endpoint.sin_addr.s_addr = inet_addr(text)
    return withUnsafeBytes(of: &endpoint) { Data($0) }
  }

  @Test func discoveryIdentityDoesNotExposePairCode() {
    #expect(proof.code == "BA7816BF8F01")
    #expect(proof.groupedCode == "BA78  16BF  8F01")
    #expect(proof.id == "63EDCF3598339388BED7E4593C30DFE82CCDA6522C684EDA3D51C75F34F47AD3")
    #expect(!proof.id.hasPrefix(proof.code))
    #expect(!BeamPacket.validID(proof.code))
    #expect(!BeamPacket.validID(proof.id.lowercased()))
    #expect(!BeamPacket.validID(String(repeating: "Z", count: 64)))
    #expect(BeamTrust.nearby(proof.id).needsComparison)
    #expect(!BeamTrust.paired(proof.id).needsComparison)
    #expect(!BeamTrust.manual(proof.code).needsComparison)
  }

  @Test func filtersBonjourRecordsAndRejectsWrongServiceParameters() {
    var txt = ["v": Data("1".utf8), "id": Data(proof.id.utf8)]
    let local = ipv4("192.168.1.71")
    let invalid = [Data(), Data([1]), ipv4("127.0.0.1"), ipv4("203.0.113.16")]
    let receiver = BeamReceiver(port: 48166, txt: txt, addresses: invalid + [local])
    #expect(receiver?.address == "192.168.1.71")
    #expect(receiver?.name == "Beam Pro  63EDCF")
    #expect(BeamReceiver(port: 48166, txt: txt, addresses: invalid) == nil)
    #expect(BeamReceiver(port: 48165, txt: txt, addresses: [local]) == nil)
    #expect(BeamReceiver(port: 48166, txt: [:], addresses: [local]) == nil)
    txt["v"] = Data("2".utf8)
    #expect(BeamReceiver(port: 48166, txt: txt, addresses: [local]) == nil)
    txt["v"] = Data("1".utf8)
    txt["id"] = Data(proof.code.utf8)
    #expect(BeamReceiver(port: 48166, txt: txt, addresses: [local]) == nil)
  }

  @Test func addressChangesRetainPairingAndForgetSurvivesReload() throws {
    let suite = "BeamTest-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let before = try #require(BeamReceiver(id: proof.id, address: "10.10.0.3"))
    let after = try #require(BeamReceiver(id: proof.id, address: "192.168.1.70"))
    let stranger = try #require(BeamReceiver(id: other.id, address: before.address))
    let book = BeamPairings(defaults: defaults)
    #expect(book.saved.isEmpty)
    book.remember(before)
    let reopened = BeamPairings(defaults: defaults)
    #expect(reopened.contains(after.id))
    #expect(!reopened.contains(stranger.id))
    #expect(reopened.nearby([stranger, after, after]) == [after, stranger])
    #expect(reopened.recent(excluding: [after]).isEmpty)
    #expect(reopened.recent(excluding: [stranger]).isEmpty)
    #expect(reopened.recent(excluding: []) == [before])
    reopened.remember(after)
    #expect(BeamPairings(defaults: defaults).saved == [after])
    reopened.forget(proof.id)
    #expect(BeamPairings(defaults: defaults).saved.isEmpty)
  }

  @Test func identityIsCheckedAgainstCertificateEvenWithMatchingDisplayName() throws {
    let fake = String(proof.id.prefix(6)) + String(other.id.dropFirst(6))
    #expect(BeamPacket.validID(fake))
    #expect(!BeamTrust.paired(fake).matches(proof))
    let wrong = BeamVerifier(.paired(proof.id))
    #expect(!wrong.verify(Data("different".utf8)))
    #expect(wrong.rejected)
    #expect(wrong.proof == nil)
    let fresh = BeamVerifier(.nearby(proof.id))
    #expect(fresh.verify(Data("abc".utf8)))
    #expect(fresh.proof == proof)
    let manual = BeamVerifier(.manual(BeamPacket.clean("ba78 16bf-8f01")))
    #expect(manual.verify(Data("abc".utf8)))
    #expect(!manual.verify(Data("other".utf8)))
    #expect(manual.proof == nil)
  }

  @Test func closingPickerDiscardsStaleSearches() {
    let scanner = BeamDiscovery()
    scanner.start()
    scanner.stop()
    scanner.start()
    scanner.stop()
    #expect(scanner.devices.isEmpty)
    #expect(!scanner.searching)
  }

  @Test func onlyRecognizedServiceIsDeclared() {
    let types = Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String] ?? []
    #expect(types.contains("_tsjy._tcp"))
    #expect(types.contains(String(BeamReceiver.serviceType.dropLast())))
  }
}
