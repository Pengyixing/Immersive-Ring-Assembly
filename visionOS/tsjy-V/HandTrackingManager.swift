import ARKit
import Combine
import RealityKit
import SwiftUI
import QuartzCore

@MainActor
final class HandTrackingManager: ObservableObject {
    private let session = ARKitSession()
    private var handTracking = HandTrackingProvider()
    private var worldTracking = WorldTrackingProvider()
    private var baseProviders: [any DataProvider] = []
    private var reconstruction: SceneReconstructionProvider?
    private var sessionGeneration = UUID()
    private var sessionEventsTask: Task<Void, Never>?
    @Published private(set) var roomSensingAllowed = false

    @Published var leftWristTransform: simd_float4x4?
    @Published var isWristVisible = false

    private var visibleTickCount = 0
    private var hiddenTickCount = 0
    private let showThreshold = 3
    private let hideThreshold = 8
    private var trackingTask: Task<Void, Never>?

    func start() async {
        stop()
        guard WorldTrackingProvider.isSupported else { return }
        let generation = sessionGeneration
        handTracking = HandTrackingProvider()
        worldTracking = WorldTrackingProvider()
        baseProviders = [worldTracking]
        resetTrackingState()
        if HandTrackingProvider.isSupported {
            let authorization = await session.requestAuthorization(for: [.handTracking])
            guard generation == sessionGeneration, !Task.isCancelled else { return }
            if authorization[.handTracking] == .allowed { baseProviders.append(handTracking) }
        }
        do {
            try await session.run(baseProviders)
            guard generation == sessionGeneration, !Task.isCancelled else { return }
            trackingTask?.cancel()
            if handTracking.state == .running {
                trackingTask = Task { await processHandUpdates() }
            }
            sessionEventsTask = Task {
                for await event in session.events {
                    guard !Task.isCancelled, generation == sessionGeneration else { return }
                    if case .authorizationChanged(type: .worldSensing, status: let status) = event {
                        roomSensingAllowed = status == .allowed
                    }
                }
            }
        } catch {
            print("手部追踪启动失败: \(error.localizedDescription)")
        }
    }

    func stop() {
        sessionGeneration = UUID()
        trackingTask?.cancel()
        trackingTask = nil
        sessionEventsTask?.cancel()
        sessionEventsTask = nil
        session.stop()
        reconstruction = nil
        baseProviders = []
        roomSensingAllowed = false
        resetTrackingState()
    }

    var trackedDeviceTransform: simd_float4x4? {
        if worldTracking.state == .running,
           let anchor = worldTracking.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()), anchor.isTracked {
            return anchor.originFromAnchorTransform
        }
        return nil
    }

    var deviceTransform: simd_float4x4 {
        if let transform = trackedDeviceTransform { return transform }
        var fallback = matrix_identity_float4x4
        fallback.columns.3.y = 1.6
        return fallback
    }

    /// Mesh capture shares the existing session. Removing this provider leaves
    /// world/hand tracking running and stops the expensive reconstruction work.
    func captureScene(reducedMotion: Bool) async -> SpatialScanCapture {
        let generation = sessionGeneration
        func fallback(_ notice: String?) -> SpatialScanCapture {
            let pose = deviceTransform
            return .init(points: reducedMotion ? [] : SpatialScanPoints.surroundingField(around: pose),
                         headTransform: pose, usesRoomGeometry: false, notice: notice)
        }
        guard !reducedMotion else { return fallback(nil) }
        guard SceneReconstructionProvider.isSupported, worldTracking.state == .running else {
            return fallback("当前环境使用环绕粒子转场")
        }
        let authorization = await session.requestAuthorization(for: [.worldSensing])
        guard generation == sessionGeneration, !Task.isCancelled else { return fallback(nil) }
        roomSensingAllowed = authorization[.worldSensing] == .allowed
        guard roomSensingAllowed else { return fallback("空间感知未开启 · 使用环绕粒子") }
        let provider = SceneReconstructionProvider()
        reconstruction = provider
        do {
            try await session.run(baseProviders + [provider])
            guard generation == sessionGeneration, !Task.isCancelled else { return fallback(nil) }
            // Bound preparation; incomplete reconstruction never blocks entering video.
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(150))
                if provider.allAnchors.count >= 4 { break }
            }
            let pose = deviceTransform, anchors = provider.allAnchors
            let sampling = Task.detached(priority: .utility) { SpatialScanPoints.sample(anchors, around: pose) }
            let points = await withTaskCancellationHandler(operation: { await sampling.value },
                                                           onCancel: { sampling.cancel() })
            guard generation == sessionGeneration else { return fallback(nil) }
            try await session.run(baseProviders)
            reconstruction = nil
            guard !Task.isCancelled, roomSensingAllowed, points.count >= 500 else {
                return fallback("空间轮廓尚不完整 · 使用环绕粒子")
            }
            return .init(points: points, headTransform: pose, usesRoomGeometry: true, notice: nil)
        } catch {
            guard generation == sessionGeneration else { return fallback(nil) }
            // A failed run stops its providers; rebuild them rather than reusing stopped ones.
            if worldTracking.state == .stopped {
                await start()
            } else {
                try? await session.run(baseProviders)
            }
            reconstruction = nil
            return fallback("空间扫描暂不可用 · 使用环绕粒子")
        }
    }

    private func processHandUpdates() async {
        for await update in handTracking.anchorUpdates {
            let anchor = update.anchor
            guard anchor.chirality == .left else { continue }
            guard anchor.handSkeleton != nil else { continue }

            if anchor.isTracked {
                let transform = anchor.originFromAnchorTransform
                leftWristTransform = transform

                // Get device transform
                let deviceTransform: simd_float4x4?
                if let deviceAnchor = worldTracking.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()) {
                    deviceTransform = deviceAnchor.originFromAnchorTransform
                } else {
                    deviceTransform = nil
                }

                if isWristGestureVisible(transform: transform, deviceTransform: deviceTransform) {
                    visibleTickCount += 1
                    hiddenTickCount = 0
                    if visibleTickCount >= showThreshold {
                        isWristVisible = true
                    }
                } else {
                    hiddenTickCount += 1
                    visibleTickCount = 0
                    if hiddenTickCount >= hideThreshold {
                        isWristVisible = false
                    }
                }
            } else {
                hiddenTickCount += 1
                visibleTickCount = 0
                if hiddenTickCount >= hideThreshold {
                    isWristVisible = false
                }
            }
        }
    }

    private func isWristGestureVisible(transform: simd_float4x4, deviceTransform: simd_float4x4?) -> Bool {
        guard let deviceTransform = deviceTransform else {
            // Fallback if no device transform
            return true
        }

        // Calculate hand position relative to the device (head)
        let deviceInverse = deviceTransform.inverse
        let handRelativeToDevice = deviceInverse * transform
        let position = handRelativeToDevice.columns.3

        // Head coordinate system:
        // +X is right, -X is left
        // +Y is up, -Y is down
        // -Z is forward, +Z is backward

        // Check if hand is somewhat in front of the face and raised
        let isRaised = position.y > -0.6 && position.y < 0.2 // Between chest and eye level
        let isInFront = position.z < -0.1 && position.z > -0.8 // Between 10cm and 80cm in front

        return isRaised && isInFront
    }

    private func resetTrackingState() {
        leftWristTransform = nil
        isWristVisible = false
        visibleTickCount = 0
        hiddenTickCount = 0
    }
}
