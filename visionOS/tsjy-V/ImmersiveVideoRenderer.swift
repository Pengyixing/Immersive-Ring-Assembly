import CoreImage
import CoreVideo
import Metal
import RealityKit

/// Reuses a RealityKit texture; decoded frames stay on the GPU display path.
@MainActor
final class ImmersiveVideoRenderer {
    private let commandQueue: MTLCommandQueue?
    private let context: CIContext?
    private let renderQueue = DispatchQueue(label: "tsjy.immersive.render", qos: .userInteractive)
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var lowLevelTexture: LowLevelTexture?
    private(set) var textureResource: TextureResource?
    private var outstandingCommands = 0
    private(set) var textureCreationCount = 0

    init() {
        let device = MTLCreateSystemDefaultDevice()
        commandQueue = device?.makeCommandQueue()
        context = device.map { CIContext(mtlDevice: $0, options: [.cacheIntermediates: false]) }
    }

    /// A busy GPU leaves the latest decoded frame with the caller for retry.
    func submit(_ pixelBuffer: CVPixelBuffer,
                completion: @escaping @MainActor (Bool, TextureResource) -> Void) throws -> Bool {
        // Complete one replacement before starting the next, so the material and
        // its frame-residence timestamps always advance in submission order.
        guard outstandingCommands == 0,
              let context, let commandBuffer = commandQueue?.makeCommandBuffer() else { return false }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        if lowLevelTexture?.descriptor.width != width || lowLevelTexture?.descriptor.height != height {
            let texture = try LowLevelTexture(descriptor: .init(
                pixelFormat: .bgra8Unorm_srgb, width: width, height: height,
                textureUsage: [.shaderRead, .shaderWrite, .renderTarget, .pixelFormatView]
            ))
            let resource = try makeResource(from: texture)
            lowLevelTexture = texture
            textureResource = resource
            textureCreationCount += 1
        }
        guard let lowLevelTexture, let resource = textureResource else { return false }
        let destination = lowLevelTexture.replace(using: commandBuffer)
        // CI writes sRGB-encoded bytes through an unorm view; RealityKit reads the
        // same memory through its sRGB view. Direct CI rendering to sRGB is unsupported.
        guard let renderView = destination.makeTextureView(pixelFormat: .bgra8Unorm) else {
            throw RenderError.unsupportedTextureView
        }
        let work = RenderWork(context: context, buffer: pixelBuffer, texture: renderView,
                              commandBuffer: commandBuffer, colorSpace: colorSpace)
        let lease = PixelBufferLease(pixelBuffer)
        outstandingCommands += 1
        commandBuffer.addCompletedHandler { [weak self, lease, lowLevelTexture] buffer in
            withExtendedLifetime((lease, lowLevelTexture)) {}
            let succeeded = buffer.status == .completed
            Task { @MainActor in
                self?.outstandingCommands -= 1
                completion(succeeded, resource)
            }
        }
        // Shader preparation/encoding can take time on the first frame. Keep it
        // off the UI/network actor so that capture and H.264 references keep moving.
        renderQueue.async { [weak self] in
            do { try work.encodeAndCommit() }
            catch {
                Task { @MainActor in
                    self?.outstandingCommands -= 1
                    completion(false, resource)
                }
            }
        }
        return true
    }

    private enum RenderError: Error { case unsupportedTextureView }

    private func makeResource(from texture: LowLevelTexture) throws -> TextureResource {
        try TextureResource(from: texture)
    }
}

/// One render queue owns command-buffer encoding; source surfaces are read-only.
private final class RenderWork: @unchecked Sendable {
    let context: CIContext
    let buffer: CVPixelBuffer
    let texture: MTLTexture
    let commandBuffer: MTLCommandBuffer
    let colorSpace: CGColorSpace

    init(context: CIContext, buffer: CVPixelBuffer, texture: MTLTexture,
         commandBuffer: MTLCommandBuffer, colorSpace: CGColorSpace) {
        self.context = context
        self.buffer = buffer
        self.texture = texture
        self.commandBuffer = commandBuffer
        self.colorSpace = colorSpace
    }

    func encodeAndCommit() throws {
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: commandBuffer)
        destination.colorSpace = colorSpace
        destination.isFlipped = true
        _ = try context.startTask(toRender: CIImage(cvPixelBuffer: buffer), to: destination)
        commandBuffer.commit()
    }
}

/// Retaining the buffer prevents pool reuse while Metal reads its surface.
private final class PixelBufferLease: @unchecked Sendable {
    let buffer: CVPixelBuffer
    init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
}
