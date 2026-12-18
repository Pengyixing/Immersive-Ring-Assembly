import Foundation
import Observation
import simd
import SwiftUI

// Unity looks along +Z. RealityKit looks down -Z. Mirror the geometry and
// transform together; the 1:40 USD is expanded to metres by the mesh importer.
nonisolated struct BeamPose: Codable {
  struct Part: Codable {
    var id: String
    var source: String
    var m: [Float]
    init(_ id: String, _ source: String, _ matrix: simd_float4x4) {
      self.id = id
      self.source = source
      let (a, b, c, p) = matrix.columns
      let k = RingSession.scale
      m = [a.x, a.y, -a.z, b.x, b.y, -b.z, -c.x, -c.y, c.z, p.x/k, p.y/k, -p.z/k]
    }
  }
  var mode: String
  var asset = ""
  var position: [Float]
  var forward: [Float]
  var parts: [Part] = []
  var panoramaKind: String?
  var piece = ""
  var count = 0

  static func model(_ pose: RingPose, site: simd_float4x4, eye: simd_float4x4) -> Self? {
    guard let profile = RingProfile.current else { return nil }
    let local = site.inverse * eye
    let origin = local.columns.3 / RingSession.scale
    let d = simd_normalize(-SIMD3(local.columns.2.x, local.columns.2.y, local.columns.2.z))
    // Reject uninitialized/out-of-bounds tracking transforms before encoding.
    // Matches the receiver's metre-space bounds.
    guard simd_length_squared(SIMD3(origin.x, origin.y, origin.z)) < 10_000,
          simd_length_squared(d).isFinite else { return nil }
    let ring = pose.session
    let frames = ring.transforms(pose.hand)
    var result = Self(mode: "model", asset: profile.sha,
                      position: [origin.x, origin.y, -origin.z], forward: [d.x, d.y, -d.z],
                      piece: ring.done ? "合环" : ring.code, count: ring.filled.count)
    for id in profile.groups where pose.visible(id) {
      let transform = frames[id == ring.panel ? "Segment" : id] ?? matrix_identity_float4x4
      result.parts.append(Part(id, id, transform))
    }
    for slot in ring.filled {
      result.parts.append(Part("Slot\(slot)", RingSession.mesh(slot), RingSession.at(RingSession.centres[slot])))
    }
    if let ghost = pose.previewMatrix {
      result.parts.append(Part("Target", pose.previewRole, ghost))
    }
    return result
  }

  static func panorama(eye: simd_float4x4, center: SIMD3<Float>) -> Self {
    let p = SIMD3(eye.columns.3.x, eye.columns.3.y, eye.columns.3.z) - center
    let d = -SIMD3(eye.columns.2.x, eye.columns.2.y, eye.columns.2.z)
    // Intersect the sight line with ImmersiveView's 12 m sphere to account for
    // leaning. Its UV seam is at +X, whereas the Unity skybox seam is at -Z.
    let t = -simd_dot(p, d) + sqrt(max(0, 144 - simd_length_squared(simd_cross(p, d))))
    let hit = simd_normalize(t > 0 ? p + t*d : d)
    return Self(mode: "live", position: [0,0,0], forward: [-hit.z,hit.y,-hit.x])
  }

  static func configuration(_ source: VideoConfiguration) -> Data? {
    guard source.codec.lowercased() == "h264", (1...8192).contains(source.width),
          (1...8192).contains(source.height), abs(Double(source.width)/Double(source.height) - 2) < 0.05,
          (1...4).contains(source.nalUnitHeaderLength), (2...8).contains(source.parameterSets.count)
    else { return nil }
    var copy = source
    copy.streamName = "Beam"
    copy.codec = "h264"
    guard let data = try? JSONEncoder().encode(copy), data.count <= 131072 else { return nil }
    return data
  }

  static func video(_ frame: FrameSnapshot) -> Data? {
    guard frame.codec.lowercased() == "h264", frame.timestamp.isFinite,
          (1...8192).contains(frame.size.width), (1...8192).contains(frame.size.height),
          frame.payload.count > 0, frame.payload.count <= BeamPacket.maximum else { return nil }
    let h = VideoFrameHeader(type: "videoFrame", sequence: frame.sequence,
                             timestamp: frame.timestamp, width: Int(frame.size.width),
                             height: Int(frame.size.height), codec: "h264", isKeyframe: frame.isKeyframe)
    guard var data = try? JSONEncoder().encode(h) else { return nil }
    data.append(10)
    data.append(frame.payload)
    return data.count <= BeamPacket.maximum ? data : nil
  }
}

@MainActor @Observable final class BeamSharing {
  static let shared = BeamSharing()
  private(set) var connected = false
  private(set) var connecting = false
  private(set) var status = "未共享"
  private(set) var peer = ""
  private(set) var comparison: BeamIdentityProof?
  let pairings = BeamPairings()
  @ObservationIgnored private var socket: BeamTransport?
  @ObservationIgnored private var heartbeat: Task<Void, Never>?
  private(set) var relay: BeamSceneRelay?

  func start(address: String, code: String) {
    let pin = BeamPacket.clean(code)
    let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard socket == nil, BeamPacket.validAddress(address), BeamPacket.validPin(pin) else { return }
    connect(address: address, trust: .manual(pin))
  }

  func start(_ receiver: BeamReceiver) {
    let trust: BeamTrust = pairings.contains(receiver.id) ? .paired(receiver.id) : .nearby(receiver.id)
    connect(address: receiver.address, trust: trust)
  }
  func confirm(_ proof: BeamIdentityProof) {
    guard proof == comparison else { return }
    comparison = nil
    socket?.confirm(proof)
  }
  private func connect(address: String, trust: BeamTrust) {
    guard socket == nil, BeamPacket.validAddress(address) else { return }
    comparison = nil
    let link = BeamTransport(host: address, trust: trust)
    socket = link
    peer = address
    connecting = true
    status = "正在核对 Beam Pro"
    link.onCompare = { [weak self] proof in self?.comparison = proof }
    link.onStatus = { [weak self] value in self?.status = value }
    link.onClosed = { [weak self] reason in
      guard let self else { return }
      heartbeat?.cancel()
      heartbeat = nil
      socket = nil
      comparison = nil
      status = reason
      connected = false
      connecting = false
      relay?.close()
      relay = nil
      peer = ""
    }
    link.onReady = { [weak self, weak link] in
      guard let self, let link, self.socket === link,
            let id = link.proof?.id, let receiver = BeamReceiver(id: id, address: address) else { return }
      pairings.remember(receiver)
      UserDefaults.standard.set(address, forKey: "beam.viewer.address")
      comparison = nil
      relay = BeamSceneRelay(send: { [weak link] kind, data in
        link?.send(kind, data) == true
      }, status: { [weak self] message in
        self?.status = message
      })
      connected = true
      connecting = false
      status = "已连接，等待进入沉浸空间"
      heartbeat = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
          self?.relay?.tick()
        }
      }
    }
    link.start()
  }
  func disconnect() { socket?.close("已停止共享") }
}

struct BeamShareButton: View {
  #if DEBUG && targetEnvironment(simulator)
  @State private var showing = VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-beam")
  #else
  @State private var showing = false
  #endif
  private let link = BeamSharing.shared
  var body: some View {
    Button {
      showing.toggle()
    } label: {
      Label("Beam", systemImage: "eyeglasses")
        .foregroundStyle(link.connected ? Color.mint : .primary)
        .frame(minHeight: 38)
    }
    .accessibilityLabel("Beam 同看")
    .popover(isPresented: $showing) {
      BeamSharePanel()
    }
  }
}

private struct BeamSharePanel: View {
  @Environment(\.scenePhase) private var phase
  @AppStorage("beam.viewer.address") private var address = ""
  @State private var code = ""
  @State private var manual = false
  @State private var discovery = BeamDiscovery()
  private let link = BeamSharing.shared
  private var available: Bool { !link.connected && !link.connecting }
  private var shouldSearch: Bool { available && !manual && phase == .active }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label("Beam Pro 同看", systemImage: "eyeglasses").font(.title2.bold())
        Spacer()
        if available && !manual {
          Button { discovery.start() } label: {
            Label("重新搜索", systemImage: "arrow.clockwise").font(.callout)
          }.disabled(!shouldSearch)
        }
      }
      if !available {
        connection
      } else {
        Picker("连接方式", selection: $manual) {
          Text("自动搜索").tag(false)
          Text("手动输入").tag(true)
        }.pickerStyle(.segmented)
        if link.status != "未共享" && link.status != "已停止共享" {
          Text(link.status).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if manual { manualFields } else { searchResults }
      }
      Divider()
      Text("进入现场全景、资源库全景照片或视频、全沉浸拼装时自动同看。两端可独立转头，退出空间暂停画面，保留连接。")
        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    .padding(24).frame(width: 468)
    .onChange(of: shouldSearch, initial: true) { _, active in
      if active { discovery.start() } else { discovery.stop() }
    }
    .onDisappear { discovery.stop() }
  }

  @ViewBuilder private var searchResults: some View {
    let found = link.pairings.nearby(discovery.devices)
    let history = link.pairings.recent(excluding: found)
    if found.isEmpty {
      HStack(spacing: 14) {
        if discovery.searching { ProgressView().controlSize(.small) }
        Text(discovery.message).font(.callout).fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
      if history.isEmpty {
        Text("在同一 Wi-Fi 下打开 Beam 的「拼装同看」0.3.0 或更新版。")
          .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
    if !found.isEmpty || !history.isEmpty {
      let height = CGFloat((found.count + history.count) * 76 + (history.isEmpty ? 0 : 36))
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(found) { device in row(device, nearby: true) }
          if !history.isEmpty {
            Text("最近配对 · 可尝试上次地址").font(.footnote).foregroundStyle(.secondary)
              .frame(height: 28)
            ForEach(history) { device in row(device, nearby: false) }
          }
        }.padding(.horizontal, 4)
      }.frame(height: min(height, 264))
    }
  }

  private func row(_ device: BeamReceiver, nearby: Bool) -> some View {
    let known = link.pairings.contains(device.id)
    return HStack(spacing: 8) {
      Button { link.start(device) } label: {
        HStack(spacing: 12) {
          Image(systemName: known ? "checkmark.shield.fill" : "eyeglasses")
            .foregroundStyle(known ? Color.mint : Color.primary)
          VStack(alignment: .leading, spacing: 4) {
            Text(device.name).font(.headline).lineLimit(1)
            Text(device.address + (nearby ? (known ? "  ·  已配对" : "  ·  新设备") : "  ·  上次地址"))
              .font(.footnote).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 4)
          Text(known ? "连接" : "配对").font(.callout.bold()).foregroundStyle(.mint)
        }.padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 56)
      }.buttonBorderShape(.roundedRectangle(radius: 18))
      if known {
        Menu {
          Button("忘记此设备", systemImage: "trash", role: .destructive) {
            link.pairings.forget(device.id)
            if address == device.address { address = "" }
          }
        } label: { Image(systemName: "ellipsis") }
          .accessibilityLabel(device.name + " 更多选项")
      }
    }.frame(height: 68)
  }

  @ViewBuilder private var manualFields: some View {
    Text("在 Beam 的「拼装同看」中查看 Wi-Fi 地址和配对码。").font(.callout)
    TextField("Beam Pro 地址", text: $address)
      .textInputAutocapitalization(.never).autocorrectionDisabled()
    TextField("12 位配对码（0–9、A–F）", text: $code)
      .textInputAutocapitalization(.characters).autocorrectionDisabled()
    Button("连接 Beam Pro") {
      link.start(address: address, code: code)
      code = ""
    }.buttonStyle(.borderedProminent)
      .disabled(!BeamPacket.validAddress(address.trimmingCharacters(in: .whitespacesAndNewlines))
                || !BeamPacket.validPin(BeamPacket.clean(code)))
  }

  @ViewBuilder private var connection: some View {
    Label(link.status, systemImage: link.connected ? "checkmark.circle.fill" : "lock.shield")
      .foregroundStyle(link.connected ? Color.mint : .primary).font(.headline)
    Text(link.peer).font(.callout).monospacedDigit().foregroundStyle(.secondary)
    if let candidate = link.comparison {
      Text(candidate.groupedCode).font(.system(size: 30, weight: .semibold, design: .monospaced))
        .foregroundStyle(.mint).frame(maxWidth: .infinity).padding(.vertical, 10)
      Text("请与 Beam 屏幕上的配对码逐组核对。两端确认后会记住这台设备。")
        .font(.callout).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("不一致，取消", role: .destructive) { link.disconnect() }
        Button("一致，继续配对") { link.confirm(candidate) }.buttonStyle(.borderedProminent)
      }
    } else {
      Button(link.connected ? "停止共享" : "取消连接", role: .destructive) {
        link.disconnect()
      }
    }
  }
}
