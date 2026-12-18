import Foundation
import Observation

nonisolated struct BeamReceiver: Equatable, Identifiable, Sendable {
  static let serviceType = "_tsjy-beam._tcp."
  let id: String
  let address: String
  var name: String { "Beam Pro  " + id.prefix(6) }

  init?(id: String, address: String) {
    guard BeamPacket.validID(id), BeamPacket.validAddress(address) else { return nil }
    self.id = id
    self.address = address
  }

  init?(port: Int, txt: [String: Data], addresses: [Data]) {
    guard port == 48166, txt["v"] == Data("1".utf8),
          let bytes = txt["id"], bytes.count == 64,
          let id = String(data: bytes, encoding: .ascii) else { return nil }
    for data in addresses where data.count >= MemoryLayout<sockaddr_in>.size {
      var addr = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
      guard addr.sin_family == sa_family_t(AF_INET),
            let ip = withUnsafePointer(to: &addr.sin_addr, { ptr -> String? in
              var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
              guard inet_ntop(AF_INET, ptr, &buffer, socklen_t(buffer.count)) != nil else { return nil }
              return String(cString: buffer)
            }), BeamPacket.validAddress(ip) else { continue }
      self.init(id: id, address: ip)
      return
    }
    return nil
  }
}

// The remembered value is the full, domain-separated certificate identifier, never a
// six-character display suffix, address alone or pairing code. An ID from DNS-SD
// can locate a record but the TLS certificate must independently match that ID.
@MainActor @Observable final class BeamPairings {
  private static let key = "beam.receivers.v1"
  private let defaults: UserDefaults
  private(set) var saved: [BeamReceiver]
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let records = defaults.array(forKey: Self.key) as? [[String:String]] ?? []
    saved = records.prefix(12).compactMap { record in
      BeamReceiver(id: record["id"] ?? "", address: record["address"] ?? "")
    }
  }

  func contains(_ id: String) -> Bool { saved.contains { $0.id == id } }
  func remember(_ receiver: BeamReceiver) {
    saved.removeAll { $0.id == receiver.id }
    saved.insert(receiver, at: 0)
    saved = Array(saved.prefix(12))
    persist()
  }
  func forget(_ id: String) {
    saved.removeAll { $0.id == id }
    persist()
  }
  private func persist() {
    defaults.set(saved.map { ["id": $0.id, "address": $0.address] }, forKey: Self.key)
  }

  func nearby(_ devices: [BeamReceiver]) -> [BeamReceiver] {
    var seen = Set<String>()
    return devices.filter { seen.insert($0.id).inserted }.sorted { left, right in
      let a = saved.firstIndex { x in x.id == left.id } ?? Int.max
      let b = saved.firstIndex { x in x.id == right.id } ?? Int.max
      return a != b ? a < b : left.id < right.id
    }
  }
  func recent(excluding devices: [BeamReceiver]) -> [BeamReceiver] {
    saved.filter { old in !devices.contains { $0.id == old.id || $0.address == old.address } }
  }
}

// Separate service type and lifecycle from the on-site Mac gateway browser.
@MainActor @Observable final class BeamDiscovery: NSObject, @MainActor NetServiceBrowserDelegate, @MainActor NetServiceDelegate {
  private(set) var devices: [BeamReceiver] = []
  private(set) var message = ""
  private(set) var searching = false
  @ObservationIgnored private var browser: NetServiceBrowser?
  @ObservationIgnored private var resolving: [NetService] = []
  @ObservationIgnored private var results: [ObjectIdentifier: BeamReceiver] = [:]
  @ObservationIgnored private var hint: Task<Void, Never>?

  func start() {
    stop()
    let source = NetServiceBrowser()
    source.delegate = self
    browser = source
    searching = true
    message = "正在搜索同一 Wi-Fi 下的 Beam Pro…"
    source.searchForServices(ofType: BeamReceiver.serviceType, inDomain: "local.")
    hint = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(6)) } catch { return }
      self?.message = "尚未找到。请在 Beam 打开新版「拼装同看」，或切换到手动输入。"
    }
  }

  func stop() {
    hint?.cancel()
    hint = nil
    browser?.delegate = nil
    browser?.stop()
    browser = nil
    for service in resolving { service.delegate = nil; service.stop() }
    resolving.removeAll()
    results.removeAll()
    devices = []
    searching = false
  }

  func netServiceBrowser(_ source: NetServiceBrowser, didNotSearch error: [String: NSNumber]) {
    guard source === browser else { return }
    stop()
    message = "搜索不可用。请检查本地网络权限和 Wi-Fi，然后重新搜索。"
  }
  func netServiceBrowser(_ source: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    guard source === browser, !resolving.contains(service), resolving.count < 48 else { return }
    resolving.append(service)
    service.delegate = self
    service.resolve(withTimeout: 5)
  }
  func netServiceBrowser(_ source: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
    guard source === browser, let index = resolving.firstIndex(of: service) else { return }
    let old = resolving.remove(at: index)
    old.delegate = nil
    old.stop()
    results.removeValue(forKey: ObjectIdentifier(old))
    publish()
  }
  func netServiceDidResolveAddress(_ sender: NetService) {
    guard resolving.contains(where: { $0 === sender }) else { return }
    let txt = sender.txtRecordData().map(NetService.dictionary(fromTXTRecord:)) ?? [:]
    results[ObjectIdentifier(sender)] = BeamReceiver(port: sender.port, txt: txt, addresses: sender.addresses ?? [])
    publish()
  }
  func netService(_ sender: NetService, didNotResolve error: [String: NSNumber]) {
    guard let i = resolving.firstIndex(where: { $0 === sender }) else { return }
    resolving.remove(at: i).delegate = nil
    results.removeValue(forKey: ObjectIdentifier(sender))
    publish()
  }
  private func publish() {
    devices = resolving.reversed().compactMap { results[ObjectIdentifier($0)] }
  }
}
