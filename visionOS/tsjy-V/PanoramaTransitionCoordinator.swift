import Foundation
import Observation
import RealityKit
import simd

@MainActor
@Observable
final class PanoramaTransitionCoordinator {
    private(set) var phase = PanoramaTransitionTimeline.Phase.inactive
    private(set) var usesRoomGeometry = false
    private(set) var notice: String?
    private(set) var failure: String?
    @ObservationIgnored private var timeline = PanoramaTransitionTimeline()
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var renderer: PanoramaTransitionRenderer?
    @ObservationIgnored private var effectRoot: Entity?
    @ObservationIgnored private weak var sortedPanorama: ModelEntity?
    @ObservationIgnored private var previousPanoramaSort: ModelSortGroupComponent?
    @ObservationIgnored private var preparedDecodeMs: Double?
    @ObservationIgnored private var latestDecodeMs: Double?
    @ObservationIgnored private var finalMaskPending = false
    @ObservationIgnored private var entryPose = matrix_identity_float4x4

    var generation: UUID { timeline.generation }
    var isFullyVisible: Bool { phase == .visible || phase == .inactive }
    var isAnimating: Bool { phase == .scanning || phase == .revealing || phase == .committing }
    var opacityTexture: TextureResource? { renderer?.opacityTexture }
    var origin: SIMD3<Float> { SIMD3(entryPose.columns.3.x, entryPose.columns.3.y, entryPose.columns.3.z) }
    var title: String {
        #if DEBUG
        if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-synthetic-room") && phase == .scanning {
            return "扫描效果校准 · 模拟房间几何"
        }
        #endif
        switch phase {
        case .preparing: return "准备现场全景"
        case .scanning: return usesRoomGeometry ? "正在扫描周围空间" : "正在展开环绕粒子"
        case .revealing, .committing: return "正在切换到 Insta360 现场"
        case .failed: return "暂时无法进入现场全景"
        case .visible, .inactive: return ""
        }
    }

    func begin(in root: Entity, panorama: ModelEntity, tracking: HandTrackingManager, reducedMotion: Bool) {
        cancel()
        timeline.begin(reducedMotion: reducedMotion)
        synchronizePhase()
        guard let panoramaMesh = panorama.model?.mesh else { fail("全景场景尚未准备好，请重试。"); return }
        let token = generation
        preparationTask = Task { [weak self] in
            await tracking.start()
            guard let self, self.generation == token, !Task.isCancelled else { return }
            let capture: SpatialScanCapture
            #if DEBUG
            if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-synthetic-room") && !reducedMotion {
                capture = PanoramaTransitionPreviewGeometry.capture(around: tracking.deviceTransform)
            } else {
                capture = await tracking.captureScene(reducedMotion: reducedMotion)
            }
            #else
            capture = await tracking.captureScene(reducedMotion: reducedMotion)
            #endif
            guard self.generation == token, !Task.isCancelled else { return }
            do {
                let renderer = try PanoramaTransitionRenderer(capture: capture)
                guard await renderer.initialize() else { throw PanoramaTransitionRenderer.RenderError.allocationFailed }
                guard self.generation == token, !Task.isCancelled else { return }
                let effects = Entity()
                effects.name = "PanoramaEntryEffects"
                // Concentric transparent models share a bounds center, so their
                // radii cannot reliably determine the renderer's default order.
                let sort = ModelSortGroup(depthPass: nil)
                self.sortedPanorama = panorama
                self.previousPanoramaSort = panorama.components[ModelSortGroupComponent.self]
                panorama.components.set(ModelSortGroupComponent(group: sort, order: -10))
                var backdropMaterial = UnlitMaterial(applyPostProcessToneMap: false)
                backdropMaterial.color = .init(texture: .init(renderer.atmosphereTexture))
                backdropMaterial.blending = .transparent(opacity: 1.0)
                backdropMaterial.writesDepth = false
                let backdrop = ModelEntity(mesh: panoramaMesh, materials: [backdropMaterial])
                backdrop.name = "TemporaryScanAtmosphere"
                backdrop.scale = SIMD3(repeating: 0.998)
                backdrop.position = SIMD3(capture.headTransform.columns.3.x, capture.headTransform.columns.3.y,
                                          capture.headTransform.columns.3.z)
                backdrop.components.set(ModelSortGroupComponent(group: sort, order: 0))
                effects.addChild(backdrop)
                renderer.particles.components.set(ModelSortGroupComponent(group: sort, order: 10))
                effects.addChild(renderer.particles)
                var material = UnlitMaterial(applyPostProcessToneMap: false)
                material.color = .init(texture: .init(renderer.rimTexture))
                material.blending = .transparent(opacity: 1.0)
                material.writesDepth = false
                let rim = ModelEntity(mesh: panoramaMesh, materials: [material])
                rim.scale = SIMD3(repeating: 0.995)
                rim.position = SIMD3(capture.headTransform.columns.3.x, capture.headTransform.columns.3.y,
                                     capture.headTransform.columns.3.z)
                rim.components.set(ModelSortGroupComponent(group: sort, order: 20))
                effects.addChild(rim)
                root.addChild(effects)
                self.entryPose = capture.headTransform
                self.renderer = renderer
                self.effectRoot = effects
                self.usesRoomGeometry = capture.usesRoomGeometry
                self.notice = capture.notice
                self.timeline.scenePrepared(at: ProcessInfo.processInfo.systemUptime)
            } catch {
                guard self.generation == token, !Task.isCancelled else { return }
                self.fail("全景转场准备失败，请重试。")
            }
        }
    }

    func notePreparedFrame(decodeUptimeMs: Double, generation: UUID) {
        guard generation == self.generation else { return }
        preparedDecodeMs = decodeUptimeMs
    }

    func tick(now: TimeInterval, latestDecodeUptimeMs: Double?, eligible: Bool, eye: simd_float4x4) {
        latestDecodeMs = eligible ? latestDecodeUptimeMs : nil
        let fresh = frameIsFresh(at: now)
        var effectTime = now
        #if DEBUG
        // Opt-in inspection of the same native pipeline at the concept's exact
        // middle beat. Never included in Release or normal application launches.
        if VisionWorkspaceRuntime.isOfflinePreview,
           let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-preview-hold=") }),
           let hold = Double(argument.dropFirst("--ui-preview-hold=".count)), hold.isFinite,
           let start = timeline.startedAt {
            effectTime = min(now, start + max(0, min(2.39, hold)))
        }
        #endif
        timeline.advance(at: effectTime, frameIsFresh: fresh)
        synchronizePhase()
        if phase == .failed { clearEffects(); return }
        guard isAnimating, let renderer else { return }
        if phase == .committing {
            if let started = timeline.startedAt, now - started > timeline.duration + 2 {
                fail("全景绘制未完成，请重试。")
                return
            }
            guard !finalMaskPending else { return }
            let token = generation
            finalMaskPending = renderer.draw(elapsed: Float(timeline.duration), reducedMotion: timeline.reducedMotion,
                                             eye: eye) { [weak self] succeeded in
                guard let self, self.generation == token else { return }
                self.finalMaskPending = false
                guard succeeded else { self.fail("现场画面绘制失败，请重试。"); return }
                self.timeline.completeMask(generation: token,
                    frameIsFresh: self.frameIsFresh(at: ProcessInfo.processInfo.systemUptime))
                self.clearEffects()
                self.synchronizePhase()
            }
        } else {
            renderer.draw(elapsed: Float(timeline.elapsed(at: effectTime)),
                          reducedMotion: timeline.reducedMotion, eye: eye)
        }
    }

    func fail(_ message: String) {
        timeline.fail(message)
        preparationTask?.cancel()
        preparationTask = nil
        clearEffects()
        synchronizePhase()
    }

    func cancel() {
        timeline.cancel()
        preparationTask?.cancel()
        preparationTask = nil
        clearEffects()
        preparedDecodeMs = nil
        latestDecodeMs = nil
        usesRoomGeometry = false
        notice = nil
        synchronizePhase()
    }

    private func frameIsFresh(at now: TimeInterval) -> Bool {
        PanoramaTransitionTimeline.isFresh(decodeUptimeMs: preparedDecodeMs, now: now)
            && PanoramaTransitionTimeline.isFresh(decodeUptimeMs: latestDecodeMs, now: now)
    }

    private func clearEffects() {
        effectRoot?.removeFromParent()
        effectRoot = nil
        if let sortedPanorama {
            if let previousPanoramaSort { sortedPanorama.components.set(previousPanoramaSort) }
            else { sortedPanorama.components.remove(ModelSortGroupComponent.self) }
        }
        sortedPanorama = nil
        previousPanoramaSort = nil
        renderer = nil
        finalMaskPending = false
    }

    private func synchronizePhase() {
        if phase != timeline.phase { phase = timeline.phase }
        failure = timeline.failure
    }
}
