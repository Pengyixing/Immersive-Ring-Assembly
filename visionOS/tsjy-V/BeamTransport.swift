import CryptoKit
import Foundation
import Network
import Security

// One outbound LAN connection. No gateway credentials or command socket.
// Discovery locates the receiver. Only TLS, local trust and viewer consent open the data gate.
nonisolated enum BeamPacket: UInt8 {
  case idle = 0, pose, configuration, avcc
  static let maximum = 8 * 1024 * 1024

  func frame(_ data: Data) -> Data {
    var size = UInt32(data.count).bigEndian
    var bytes = Data([rawValue])
    withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
    bytes.append(data)
    return bytes
  }

  static func validAddress(_ ip: String) -> Bool {
    guard let address = IPv4Address(ip), !ip.contains("%") else { return false }
    let a = [UInt8](address.rawValue)
    return a[0] == 10 || (a[0] == 172 && (16...31).contains(a[1]))
      || (a[0] == 192 && a[1] == 168)
  }
  static func clean(_ text: String) -> String {
    text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
  }
  static func validPin(_ pin: String) -> Bool {
    pin.count == 12 && pin.allSatisfy { "0123456789ABCDEF".contains($0) }
  }
  static func fingerprint(_ data: Data) -> String {
    SHA256.hash(data: data).prefix(6).map { String(format: "%02X", $0) }.joined()
  }

  static func discoveryID(_ certificate: Data) -> String {
    var bytes = Data("tsjy-beam-discovery-v1:".utf8)
    bytes.append(certificate)
    return SHA256.hash(data: bytes).map { String(format: "%02X", $0) }.joined()
  }
  static func validID(_ id: String) -> Bool {
    id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
  }
  static func parameters(_ verifier: BeamVerifier) -> NWParameters {
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
    sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
      let ref = sec_trust_copy_ref(trust).takeRetainedValue()
      guard let leaf = (SecTrustCopyCertificateChain(ref) as? [SecCertificate])?.first else {
        complete(false); return
      }
      complete(verifier.verify(SecCertificateCopyData(leaf) as Data))
    }, DispatchQueue(label: "com.tsjy.beam.trust"))
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.connectionTimeout = 10
    tcp.enableKeepalive = true
    tcp.keepaliveIdle = 5
    tcp.keepaliveInterval = 2
    tcp.keepaliveCount = 3
    let params = NWParameters(tls: tls, tcp: tcp)
    params.prohibitedInterfaceTypes = [.cellular]
    return params
  }
}

nonisolated struct BeamIdentityProof: Sendable, Equatable {
  let id: String
  let code: String
  init(_ certificate: Data) {
    id = BeamPacket.discoveryID(certificate)
    code = BeamPacket.fingerprint(certificate)
  }
  var groupedCode: String {
    [0, 4, 8].map { String(code.dropFirst($0).prefix(4)) }.joined(separator: "  ")
  }
}

nonisolated enum BeamTrust: Sendable {
  case manual(String)
  case nearby(String)
  case paired(String)

  var needsComparison: Bool {
    if case .nearby = self { return true }
    return false
  }
  func matches(_ proof: BeamIdentityProof) -> Bool {
    switch self {
    case .manual(let code): return BeamPacket.validPin(code) && proof.code == code
    case .nearby(let id), .paired(let id): return BeamPacket.validID(id) && proof.id == id
    }
  }
}

// Invoked on Network.framework's verification queue, consumed on MainActor after TLS is ready.
nonisolated final class BeamVerifier: @unchecked Sendable {
  private let lock = NSLock()
  private var certificate: BeamIdentityProof?
  private var mismatch = false
  let trust: BeamTrust
  init(_ trust: BeamTrust) { self.trust = trust }
  var proof: BeamIdentityProof? { lock.withLock { certificate } }
  var rejected: Bool { lock.withLock { mismatch } }
  func verify(_ der: Data) -> Bool {
    let candidate = BeamIdentityProof(der)
    return lock.withLock {
      guard trust.matches(candidate), !mismatch, certificate == nil || certificate == candidate else {
        certificate = nil
        mismatch = true
        return false
      }
      certificate = candidate
      return true
    }
  }
}

@MainActor final class BeamTransport {
  private let socket: NWConnection
  private let queue = DispatchQueue(label: "com.tsjy.beam.send", qos: .utility)
  private var deadline: Task<Void, Never>?
  private var stopped = false
  private(set) var ready = false
  private var inFlight = 0
  private var bytesInFlight = 0
  var onStatus: ((String) -> Void)?
  var onReady: (() -> Void)?
  var onClosed: ((String) -> Void)?

  private let verifier: BeamVerifier
  private var remoteApproved = false
  private var localApproved = false
  var onCompare: ((BeamIdentityProof) -> Void)?
  var proof: BeamIdentityProof? { verifier.proof }

  convenience init(host: String, pin: String) { self.init(host: host, trust: .manual(pin)) }
  init(host: String, trust: BeamTrust) {
    let check = BeamVerifier(trust)
    verifier = check
    socket = NWConnection(host: NWEndpoint.Host(host), port: 48166,
                          using: BeamPacket.parameters(check))
  }

  // The certificate can match an untrusted DNS-SD record without being a trusted
  // receiver. Neither the ACK nor the record alone ever enables a send.
  func confirm(_ displayed: BeamIdentityProof) {
    guard !stopped, verifier.trust.needsComparison, displayed == proof else { return }
    localApproved = true
    finishIfApproved()
  }
  private func finishIfApproved() {
    guard localApproved else { return }
    guard remoteApproved else { onStatus?("请在 Beam Pro 上点「允许连接」"); return }
    guard !stopped, !ready, proof != nil else { return }
    deadline?.cancel()
    ready = true
    onReady?()
  }

  func start() {
    socket.stateUpdateHandler = { @Sendable [weak self] state in
      Task { @MainActor [weak self] in
        guard let self, !stopped else { return }
        // Network.framework can report a rejected TLS proof as .waiting.
        // Do not retry that address or show a misleading Wi-Fi timeout.
        if verifier.rejected {
          switch verifier.trust {
          case .manual: close("配对码不匹配，请核对 Beam 上的配对码")
          default: close("设备身份不符，已停止连接。请重新搜索或手动配对。")
          }
          return
        }
        switch state {
        case .ready:
          guard let proof else { close("无法核实 Beam Pro 身份，请重试"); return }
          if verifier.trust.needsComparison {
            onStatus?("首次配对，请核对两端的配对码")
            onCompare?(proof)
          } else {
            localApproved = true
            finishIfApproved()
          }
          awaitApproval()
        case .waiting: onStatus?("等待局域网，请检查 Wi-Fi 和本地网络权限")
        case .failed, .cancelled:
          close("未能连接，请检查 Wi-Fi 或重新搜索")
        default: break
        }
      }
    }
    socket.start(queue: queue)
    deadline = Task { [weak self] in
      try? await Task.sleep(for: .seconds(45))
      if !Task.isCancelled { self?.close("等待确认超时，请重新连接") }
    }
  }

  // Only a one-byte session acknowledgement is accepted. There is no input
  // path from the viewer to the operator controls or the PLC.
  private func awaitApproval() {
    socket.receive(minimumIncompleteLength: 1, maximumLength: 1) { @Sendable [weak self] data, _, end, error in
      Task { @MainActor [weak self] in
        guard let self, !stopped else { return }
        guard !remoteApproved, !end, error == nil, data == Data([0x42]) else {
          close("Beam Pro 已断开或未允许观看")
          return
        }
        remoteApproved = true
        finishIfApproved()
        awaitApproval() // close on EOF or any unexpected reverse traffic
      }
    }
  }

  // Reject new work rather than queue an unbounded stream behind slow Wi-Fi.
  @discardableResult func send(_ kind: BeamPacket, _ data: Data = Data()) -> Bool {
    guard ready, !stopped, inFlight < 5, data.count <= BeamPacket.maximum,
          bytesInFlight + data.count <= BeamPacket.maximum else { return false }
    let size = data.count
    inFlight += 1
    bytesInFlight += size
    socket.send(content: kind.frame(data), completion: .contentProcessed { @Sendable [weak self] error in
      Task { @MainActor [weak self] in
        guard let self, !stopped else { return }
        inFlight -= 1
        bytesInFlight -= size
        if error != nil { close("同步已中断，请重新连接") }
      }
    })
    return true
  }

  func close(_ reason: String) {
    guard !stopped else { return }
    stopped = true
    ready = false
    deadline?.cancel()
    socket.stateUpdateHandler = nil
    socket.cancel()
    onClosed?(reason)
  }
}
