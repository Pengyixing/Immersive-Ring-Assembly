import CoreGraphics
import Metal
import RealityKit
import UIKit
import simd

@MainActor
final class PanoramaTransitionRenderer {
    private struct Uniforms {
        var timing: SIMD4<Float>
        var origin: SIMD4<Float>
        var eye: SIMD4<Float>
        var forward: SIMD4<Float>
    }

    let particles: ModelEntity
    let opacityTexture: TextureResource
    let rimTexture: TextureResource
    let atmosphereTexture: TextureResource
    let pointCount: Int
    private let mask: LowLevelTexture
    private let rim: LowLevelTexture
    private let atmosphere: LowLevelTexture
    private let mesh: LowLevelMesh
    private let source: MTLBuffer
    private let queue: MTLCommandQueue
    private let particlePipeline: MTLComputePipelineState
    private let maskPipeline: MTLComputePipelineState
    private let entryPose: simd_float4x4
    private let bufferPointCount: Int
    private var busy = false

    enum RenderError: Error { case metalUnavailable, shaderUnavailable, allocationFailed }

    init(capture: SpatialScanCapture) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw RenderError.metalUnavailable
        }
        guard let library = device.makeDefaultLibrary(),
              let particleFunction = library.makeFunction(name: "panoramaScanParticles"),
              let maskFunction = library.makeFunction(name: "panoramaRevealMask") else {
            throw RenderError.shaderUnavailable
        }
        self.queue = queue
        particlePipeline = try device.makeComputePipelineState(function: particleFunction)
        maskPipeline = try device.makeComputePipelineState(function: maskFunction)
        entryPose = capture.headTransform
        pointCount = capture.points.count
        func palette(_ p: SpatialScanPoint) -> Int { p.positionSeed.w < 0.08 ? 0 : p.positionSeed.w < 0.4 ? 1 : 2 }
        var points = capture.points.sorted { palette($0) < palette($1) }
        if points.isEmpty { points = [.init(positionSeed: [0, 0, -2, 0.5], normal: [0, 0, 1, 0])] }
        bufferPointCount = points.count
        guard let source = points.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else {
            throw RenderError.allocationFailed
        }
        self.source = source
        mesh = try LowLevelMesh(descriptor: .init(vertexCapacity: points.count * 4,
            vertexAttributes: [.init(semantic: .position, format: .float3, offset: 0),
                               .init(semantic: .uv0, format: .float2, offset: 16)],
            vertexLayouts: [.init(bufferIndex: 0, bufferStride: 32)],
            indexCapacity: points.count * 6, indexType: .uint32))
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { $0.initializeMemory(as: UInt8.self, repeating: 0) }
        mesh.withUnsafeMutableIndices { raw in
            let indices = raw.bindMemory(to: UInt32.self)
            for i in 0..<points.count {
                let base = UInt32(i * 4), offset = i * 6
                for (j, vertex) in [base, base + 1, base + 2, base, base + 2, base + 3].enumerated() {
                    indices[offset + j] = vertex
                }
            }
        }
        let eye = SIMD3<Float>(entryPose.columns.3.x, entryPose.columns.3.y, entryPose.columns.3.z)
        var first = 0
        for material in 0..<3 {
            let count = points.filter { palette($0) == material }.count
            if count > 0 {
                mesh.parts.append(.init(indexOffset: first * 6 * MemoryLayout<UInt32>.size,
                    indexCount: count * 6, materialIndex: material,
                    bounds: BoundingBox(min: eye - SIMD3(repeating: 7), max: eye + SIMD3(repeating: 7))))
            }
            first += count
        }
        let dot = try Self.dotTexture()
        let colors: [UIColor] = [.init(red: 0.30, green: 0.16, blue: 0.98, alpha: 1),
                                 .init(red: 0.01, green: 0.38, blue: 1, alpha: 1),
                                 .init(red: 0.01, green: 0.82, blue: 1, alpha: 1)]
        let materials: [UnlitMaterial] = colors.map {
            var material = UnlitMaterial(applyPostProcessToneMap: false)
            material.color = .init(tint: $0, texture: .init(dot))
            material.blending = .transparent(opacity: 1.0)
            material.faceCulling = .none
            material.writesDepth = false
            return material
        }
        particles = ModelEntity(mesh: try MeshResource(from: mesh), materials: materials)
        particles.name = "SpatialScanParticles"
        let descriptor = LowLevelTexture.Descriptor(pixelFormat: .rgba8Unorm, width: 1024, height: 512,
                                                    textureUsage: [.shaderRead, .shaderWrite])
        mask = try LowLevelTexture(descriptor: descriptor)
        rim = try LowLevelTexture(descriptor: descriptor)
        atmosphere = try LowLevelTexture(descriptor: descriptor)
        opacityTexture = try TextureResource(from: mask)
        rimTexture = try TextureResource(from: rim)
        atmosphereTexture = try TextureResource(from: atmosphere)
    }

    /// One command buffer in flight bounds work even if the GPU is under load.
    @discardableResult
    func draw(elapsed: Float, reducedMotion: Bool, eye: simd_float4x4,
              completion: (@MainActor (Bool) -> Void)? = nil) -> Bool {
        guard !busy, let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { return false }
        busy = true
        var uniforms = Uniforms(timing: [elapsed, reducedMotion ? 1 : 0, Float(bufferPointCount), 0],
            origin: entryPose.columns.3, eye: eye.columns.3,
            forward: -entryPose.columns.2)
        uniforms.forward.w = 0
        encoder.setComputePipelineState(particlePipeline)
        encoder.setBuffer(source, offset: 0, index: 0)
        encoder.setBuffer(mesh.replace(bufferIndex: 0, using: command), offset: 0, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
        encoder.dispatchThreads(.init(width: bufferPointCount, height: 1, depth: 1),
                                threadsPerThreadgroup: .init(width: 64, height: 1, depth: 1))
        encoder.setComputePipelineState(maskPipeline)
        encoder.setTexture(mask.replace(using: command), index: 0)
        encoder.setTexture(rim.replace(using: command), index: 1)
        encoder.setTexture(atmosphere.replace(using: command), index: 2)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.dispatchThreads(.init(width: 1024, height: 512, depth: 1),
                                threadsPerThreadgroup: .init(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        command.addCompletedHandler { [self, mesh, mask, rim, atmosphere] result in
            withExtendedLifetime((mesh, mask, rim, atmosphere)) {}
            let succeeded = result.status == .completed
            Task { @MainActor in
                self.busy = false
                completion?(succeeded)
            }
        }
        command.commit()
        return true
    }

    func initialize() async -> Bool {
        await withCheckedContinuation { continuation in
            if !draw(elapsed: -1, reducedMotion: true, eye: entryPose,
                     completion: { continuation.resume(returning: $0) }) {
                continuation.resume(returning: false)
            }
        }
    }

    private static func dotTexture() throws -> TextureResource {
        let size = 16
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let d = hypot(Float(x) + 0.5 - 8, Float(y) + 0.5 - 8) / 8
                let alpha = UInt8(max(0, min(1, (1 - d) / 0.3)) * 255)
                let i = (y * size + x) * 4
                for c in 0..<4 { pixels[i + c] = alpha }
            }
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw RenderError.allocationFailed
        }
        return try TextureResource(image: image, options: .init(semantic: .color, mipmapsMode: .none))
    }
}
