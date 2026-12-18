import CoreGraphics
import RealityKit
import SwiftUI

// Convert each sample to a small tetrahedron. One mesh and an unlit colour atlas.
// Geometry and colour processing never touch the live decoder or control state.
nonisolated struct PointSurface: Sendable {
    var vertices = [SIMD3<Float>]()
    var uv = [SIMD2<Float>]()
    var faces = [UInt32]()
    var atlas = [UInt8](repeating: 255, count: 256 * 128 * 4)

    init(bytes: Data, cut: Bool) {
        let count = min(bytes.count / 9, 24000)
        vertices.reserveCapacity(count * 4)
        uv.reserveCapacity(count * 4)
        faces.reserveCapacity(count * 12)
        bytes.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let k = i * 9
                let x = Float(Int16(littleEndian: p.loadUnaligned(fromByteOffset: k, as: Int16.self))) / 30000
                let y = Float(Int16(littleEndian: p.loadUnaligned(fromByteOffset: k + 2, as: Int16.self))) / 30000
                let z = Float(Int16(littleEndian: p.loadUnaligned(fromByteOffset: k + 4, as: Int16.self))) / 30000
                if cut && z < -0.015 { continue }
                let v = SIMD3<Float>(x, -y, -z)
                let d = max(0.0045, min(0.018, simd_length(v) * 0.015))
                let n = UInt32(vertices.count)
                vertices.append(v + SIMD3(d, d, d))
                vertices.append(v + SIMD3(-d, -d, d))
                vertices.append(v + SIMD3(-d, d, -d))
                vertices.append(v + SIMD3(d, -d, -d))
                faces += [n, n + 1, n + 2, n, n + 3, n + 1, n, n + 2, n + 3, n + 1, n + 3, n + 2]
                let coord = SIMD2<Float>((Float(i % 256) + 0.5) / 256, 1 - (Float(i / 256) + 0.5) / 128)
                uv += [coord, coord, coord, coord]
                for c in 0..<3 { atlas[4 * i + c] = p[k + c + 6] }
            }
        }
    }
}

struct SceneDiorama: View {
    let receiver: SceneReceiver
    var compact = false
    var volume = false
    @State private var cut = true
    @State private var angle: Float = 0
    @State private var tilt: Float = 0
    @State private var size = 1.0
    @GestureState private var drag: CGSize = .zero
    @State private var failure = false

    var body: some View {
        if let bytes = receiver.cloud, let h = receiver.header {
            VStack(spacing: 8) {
                RealityView { content in
                    failure = false
                    let clipped = cut
                    let surface = await Task.detached(priority: .userInitiated) {
                        PointSurface(bytes: bytes, cut: clipped)
                    }.value
                    guard !Task.isCancelled else { return }
                    guard !surface.vertices.isEmpty,
                        let provider = CGDataProvider(data: Data(surface.atlas) as CFData),
                        let image = CGImage(
                            width: 256, height: 128, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 1024,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                    else {
                        failure = true
                        return
                    }
                    do {
                        var mesh = MeshDescriptor(name: "Site preview")
                        mesh.positions = MeshBuffers.Positions(surface.vertices)
                        mesh.textureCoordinates = MeshBuffers.TextureCoordinates(surface.uv)
                        mesh.primitives = .triangles(surface.faces)
                        let resource = try MeshResource.generate(from: [mesh])
                        let texture = try await TextureResource(
                            image: image, options: .init(semantic: .color, mipmapsMode: .none))
                        var mat = UnlitMaterial()
                        mat.faceCulling = .none
                        mat.color = .init(tint: .white, texture: .init(texture))
                        let model = ModelEntity(mesh: resource, materials: [mat])
                        pose(model)
                        content.add(model)
                    } catch { failure = true }
                } update: { content in
                    if let entity = content.entities.first { pose(entity) }
                }
                .id(h.id.uuidString + String(cut))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture().updating($drag) { v, s, _ in s = v.translation }.onEnded { v in
                        angle += Float(v.translation.width) * 0.009
                        tilt = max(-1.57, min(1.57, tilt + Float(v.translation.height) * 0.009))
                    }
                )
                .overlay { if failure { Text("当前剖面不可用，请切换到完整点云。") } }
                if !compact {
                    HStack {
                        Button(cut ? "全部显示" : "前半剖视") { cut.toggle() }
                        Button("俯视") {
                            tilt = 1.55
                            angle = 0
                        }
                        Button("复位") {
                            angle = 0
                            tilt = 0
                            size = 1
                        }
                        Image(systemName: "minus.magnifyingglass")
                        Slider(value: $size, in: 0.5...1.8).frame(maxWidth: 160)
                        Image(systemName: "plus.magnifyingglass")
                    }
                    Text(
                        "\(h.imported ? "导入素材":"X5 采集") · 建图于 \(h.created.formatted(date:.numeric,time:.standard)) · \(h.single == true ? "单帧估算" : "多视角") · 静态快照，仅供观察"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(compact ? 4 : 16)
        } else {
            VStack(spacing: 16) {
                if receiver.pending > 0 {
                    ProgressView()
                } else {
                    Image(systemName: "cube.transparent").font(.system(size: compact ? 48 : 72, weight: .light))
                        .foregroundStyle(.mint)
                }
                Text(receiver.message.isEmpty ? "等待 Mac 发送点云" : receiver.message).font(.headline)
                if !compact { Text("连接视频通道后，在 Mac 的「模型重建」中发送静态预览。").foregroundStyle(.secondary) }
            }.padding()
        }
    }

    private func pose(_ model: Entity) {
        let pitch = max(-1.57, min(1.57, tilt + Float(drag.height) * 0.009))
        model.orientation =
            simd_quatf(angle: pitch, axis: [1, 0, 0])
            * simd_quatf(angle: angle + Float(drag.width) * 0.009, axis: [0, 1, 0])
        let s: Float = volume ? 0.16 : (compact ? 0.065 : 0.15)
        model.scale = SIMD3(repeating: s * Float(size))
        model.position = [0, 0, volume ? 0 : s * Float(size)]
    }
}
