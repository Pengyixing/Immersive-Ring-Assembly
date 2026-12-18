import AVFoundation
import ImageIO
import SwiftUI
import RealityKit
import Combine

@MainActor
struct ImmersiveView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var beamPhase
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var handTracking = HandTrackingManager()
    @State private var transition = PanoramaTransitionCoordinator()
    @State private var sceneRoot: Entity?
    @State private var defaultsTask: Task<Void, Never>?
    @State private var trackingStartTask: Task<Void, Never>?
    @State private var hasSubmittedVisibleFrame = false
    @State private var viewportUncoveredAt: TimeInterval?
    @State private var sphere: ModelEntity?
    @State private var menuAnchor: Entity?
    @State private var statusAnchor: AnchorEntity?
    @State private var appliedSequence: UInt64 = 0
    @State private var nextFrameAllowedAt: TimeInterval = 0
    private let throttleInterval: TimeInterval = 0.1
    @State private var appliedImmersiveSourceID: String?
    @State private var immersivePlayer: AVPlayer?
    @State private var beamLibrary: BeamLibraryPanorama?
    @State private var loadRevision = UUID()
    @State private var loadTask: Task<Void, Never>?
    @State private var didOpenDefaults = false
    @State private var liveRenderer = ImmersiveVideoRenderer()
    @State private var boundLiveTexture: TextureResource?
    @State private var forceShowWristMenu = true
    @State private var wristMenuGraceTask: Task<Void, Never>?
    private let refreshTimer = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common).autoconnect()

    var body: some View {
        RealityView { content, attachments in
            let root = Entity()
            let sphere = makePanoramaSphere()
            sphere.isEnabled = false
            root.addChild(sphere)
            let anchor = Entity()
            anchor.position = SIMD3<Float>(0, -0.15, -0.65)
            root.addChild(anchor)
            if let menuAttachment = attachments.entity(for: "wristMenu") {
                anchor.addChild(menuAttachment)
            }
            if let warning = attachments.entity(for: "liveVideoWarning") {
                warning.position = [0, 0.24, -1.1]
                root.addChild(warning)
            }
            let head = AnchorEntity(.head)
            if let status = attachments.entity(for: "panoramaEntry") {
                status.position = [0, -0.20, -1.15]
                head.addChild(status)
            }
            root.addChild(head)
            content.add(root)
            self.sceneRoot = root
            self.sphere = sphere
            self.menuAnchor = anchor
            self.statusAnchor = head
            #if DEBUG
            PanoramaTransitionPreviewTrace.write("scene created root=\(root.id) sphere=\(sphere.id)")
            #endif
            startCurrentEntry()
            applyCurrentImmersiveContentIfNeeded()
        } update: { _, attachments in
            if let anchor = menuAnchor,
               let menuAttachment = attachments.entity(for: "wristMenu"),
               menuAttachment.parent == nil {
                anchor.addChild(menuAttachment)
            }
            // Attachments can be recreated when their conditional content returns.
            if let status = attachments.entity(for: "panoramaEntry"), status.parent == nil {
                status.position = [0, -0.20, -1.15]
                statusAnchor?.addChild(status)
            }
            if let warning = attachments.entity(for: "liveVideoWarning"), warning.parent == nil {
                warning.position = [0, 0.24, -1.1]
                sceneRoot?.addChild(warning)
            }
            if appModel.immersivePanoramaSourceID == nil {
                sphere?.isEnabled = transition.phase == .scanning || transition.phase == .revealing
                    || transition.phase == .committing || transition.phase == .visible
            }
        } attachments: {
            Attachment(id: "panoramaEntry") {
                if transition.phase != .inactive && transition.phase != .visible {
                    VStack(spacing: 10) {
                        Label(transition.title, systemImage: transition.phase == .failed ? "wifi.exclamationmark" : "viewfinder")
                            .font(.headline)
                        if let message = transition.failure ?? transition.notice {
                            Text(message).font(.subheadline).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        HStack(spacing: 16) {
                            if transition.phase == .failed {
                                Button("重新进入", systemImage: "arrow.clockwise") { startCurrentEntry() }
                            }
                            Button("退出全景", systemImage: "xmark") {
                                Task { @MainActor in
                                    appModel.immersiveSpaceState = .inTransition
                                    transition.cancel()
                                    appModel.liveViewportHidden()
                                    await dismissImmersiveSpace()
                                }
                            }
                        }
                    }
                    .padding(20)
                    .frame(width: 360)
                    .glassBackgroundEffect()
                }
                #if DEBUG
                if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-transition") && transition.phase == .visible {
                    Label("视频校验图 · 非现场拍摄", systemImage: "testtube.2")
                        .font(.subheadline).padding(12).glassBackgroundEffect()
                }
                #endif
            }
            Attachment(id: "liveVideoWarning") {
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    let evidence = appModel.visualEvidence(at: ProcessInfo.processInfo.systemUptime)
                    if transition.isFullyVisible && appModel.immersivePanoramaSourceID == nil &&
                        (evidence.hardLost || evidence.frameAgeMs.map({ $0 > 250 }) != false) {
                        Label(evidence.hardLost ? "实时全景中断 · Live view lost" :
                                evidence.frameAgeMs == nil ? "帧龄未知 · Frame age unknown" :
                                "帧龄超过 250 ms · Stale frame",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(evidence.hardLost ? Color.red : Color.orange)
                            .padding(12)
                            .glassBackgroundEffect()
                    }
                }
            }
            Attachment(id: "wristMenu") {
                WristMenuView(onSelectSource: { source in
                    appModel.openSource(id: source.id)
                    if appModel.pendingOpen == .web {
                        openWindow(id: "webViewWindow", value: source.id)
                    } else if appModel.pendingOpen == .video {
                        openWindow(id: "videoWindow", value: source.id)
                    }
                }, onOpenControl: {
                    openWindow(id: "controlWindow")
                })
                .environment(appModel)
                .opacity(Self.wristMenuVisibility(
                    isUIFixed: appModel.isUIFixed,
                    isWristVisible: handTracking.isWristVisible,
                    forceVisible: forceShowWristMenu
                ))
                .scaleEffect(Self.wristMenuScale(
                    isUIFixed: appModel.isUIFixed,
                    isWristVisible: handTracking.isWristVisible,
                    forceVisible: forceShowWristMenu
                ))
                .animation(.easeInOut(duration: 0.25), value: handTracking.isWristVisible)
                .animation(.easeInOut(duration: 0.25), value: appModel.isUIFixed)
                .animation(.easeInOut(duration: 0.25), value: forceShowWristMenu)
            }
        }
        .task {
            prepareWristMenuForEntry()
            defaultsTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                openDefaultSourcesIfNeeded()
            }
        }
        .task(id: beamPhase == .active ? BeamSharing.shared.relay?.id : nil) {
            guard !Task.isCancelled, beamPhase == .active, let beam = BeamSharing.shared.relay else { return }
            let ticket = beam.enter()
            defer { beam.leave(ticket) }
            var lastEye: simd_float4x4?
            while !Task.isCancelled {
                if let sphere, sphere.isEnabled, sphere.parent != nil {
                    // Tracking is optional for video. Keep the last good direction
                    // while ARKit restarts, or start from the sphere's forward view.
                    if let eye = handTracking.trackedDeviceTransform { lastEye = eye }
                    var fallback = matrix_identity_float4x4
                    fallback.columns.3 = SIMD4(sphere.position, 1)
                    let pose = BeamPose.panorama(eye: lastEye ?? fallback, center: sphere.position)
                    if let sourceID = appModel.immersivePanoramaSourceID,
                       sourceID == appliedImmersiveSourceID, let beamLibrary {
                        beam.library(beamLibrary, pose: pose, owner: ticket)
                    } else if appModel.immersivePanoramaSourceID == nil, transition.phase == .visible,
                              hasSubmittedVisibleFrame, boundLiveTexture != nil {
                        beam.live(appModel, pose: pose, owner: ticket)
                    } else { beam.pause(ticket) }
                } else { beam.pause(ticket) }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
        }
        .preferredSurroundingsEffect(transition.isAnimating && !reduceMotion
            ? .colorMultiply(Color(red: 0.18, green: 0.25, blue: 0.38)) : nil)
        .onDisappear {
            #if DEBUG
            PanoramaTransitionPreviewTrace.write("scene disappeared")
            #endif
            transition.cancel()
            appModel.liveViewportHidden()
            appModel.setPanoramaTransitionActive(false)
            appModel.immersionStyle = .mixed
            handTracking.stop()
            defaultsTask?.cancel()
            trackingStartTask?.cancel()
            clearLibraryContent()
            wristMenuGraceTask?.cancel()
            didOpenDefaults = false
            boundLiveTexture = nil
            sphere = nil
            sceneRoot = nil
            menuAnchor = nil
            statusAnchor = nil
            forceShowWristMenu = true
        }
        .onChange(of: handTracking.leftWristTransform) { _, matrix in
            updateWristMenuTransform(matrix)
        }
        .onChange(of: appModel.defaultSourceIDs) { _, _ in
            openDefaultSourcesIfNeeded()
        }
        .onChange(of: appModel.immersivePanoramaSourceID) { _, _ in
            startCurrentEntry()
            applyCurrentImmersiveContentIfNeeded()
        }
        .onChange(of: appModel.videoStreamID) { _, _ in
            nextFrameAllowedAt = 0
            appliedSequence = 0
            boundLiveTexture = nil
            if appModel.immersivePanoramaSource == nil {
                sphere?.model?.materials = [UnlitMaterial(color: .black)]
                startCurrentEntry()
            }
        }
        .onChange(of: transition.phase) { _, phase in
            applyTransitionPhase(phase)
        }
        .onChange(of: handTracking.roomSensingAllowed) { _, allowed in
            if !allowed && transition.usesRoomGeometry && transition.isAnimating {
                transition.fail("空间感知权限已更改，请重新进入。")
            }
        }
        .onChange(of: appModel.latestFrameSequence) { _, _ in
            applyCurrentImmersiveContentIfNeeded()
        }
        .onReceive(refreshTimer) { _ in
            applyCurrentImmersiveContentIfNeeded()
            if appModel.immersivePanoramaSourceID == nil {
                let frame = appModel.latestDecodedFrame
                transition.tick(now: ProcessInfo.processInfo.systemUptime,
                                latestDecodeUptimeMs: frame?.decodeUptimeMs,
                                eligible: appModel.isPanoramaEligible, eye: handTracking.deviceTransform)
            }
        }
    }

    private func makePanoramaSphere() -> ModelEntity {
        let mesh = (try? Self.buildInsideSphere(radius: 12, latSegments: 64, lonSegments: 128))
            ?? .generateSphere(radius: 12)
        return ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: .black)])
    }

    private func startCurrentEntry() {
        guard let root = sceneRoot, let sphere, sphere.model?.mesh != nil else { return }
        trackingStartTask?.cancel()
        hasSubmittedVisibleFrame = false
        viewportUncoveredAt = nil
        nextFrameAllowedAt = 0
        appliedSequence = 0
        appModel.liveViewportHidden()
        if appModel.immersivePanoramaSourceID == nil {
            sphere.isEnabled = false
            appModel.immersionStyle = .mixed
            appModel.setPanoramaTransitionActive(true)
            transition.begin(in: root, panorama: sphere, tracking: handTracking, reducedMotion: reduceMotion)
        } else {
            transition.cancel()
            appModel.setPanoramaTransitionActive(false)
            appModel.immersionStyle = .full
            sphere.isEnabled = true
            trackingStartTask = Task { await handTracking.start() }
        }
    }

    private func applyTransitionPhase(_ phase: PanoramaTransitionTimeline.Phase) {
        guard appModel.immersivePanoramaSourceID == nil, let sphere else { return }
        #if DEBUG
        PanoramaTransitionPreviewTrace.write("phase=\(phase) latest=\(appModel.latestFrameSequence) displayed=\(appModel.displayedFrameCount) accepted=\(hasSubmittedVisibleFrame)")
        #endif
        switch phase {
        case .scanning, .revealing, .committing:
            sphere.position = transition.origin
            bindLiveMaterial()
            sphere.isEnabled = true
        case .visible:
            // The final opacity mask has completed on the GPU. Uncover first,
            // then submit a fresh video frame before restoring live-sight evidence.
            bindLiveMaterial()
            sphere.isEnabled = true
            // The opaque 360° sphere supplies the full live view. Changing the
            // system style here inserts another fade through passthrough/black
            // after our reveal, so keep the same mixed space throughout.
            appModel.immersionStyle = .mixed
            appModel.setPanoramaTransitionActive(false)
            viewportUncoveredAt = ProcessInfo.processInfo.systemUptime
            appliedSequence = 0
            nextFrameAllowedAt = 0
            prepareWristMenuForEntry()
        case .preparing, .failed:
            sphere.isEnabled = false
            appModel.immersionStyle = .mixed
            appModel.setPanoramaTransitionActive(true)
        case .inactive:
            break
        }
        #if DEBUG
        PanoramaTransitionPreviewTrace.write("applied phase=\(phase) sphere=\(sphere.id) enabled=\(sphere.isEnabled) attached=\(sphere.parent != nil) style=\(appModel.immersionStyle)")
        #endif
    }

    private func bindLiveMaterial() {
        guard let sphere, let texture = boundLiveTexture else { return }
        // The video renderer already supplies an sRGB texture. Keep its SDR
        // color independent of the room's changing brightness during entry.
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(texture: .init(texture))
        if let mask = transition.opacityTexture, !transition.isFullyVisible {
            material.blending = .transparent(opacity: .init(scale: 1, texture: .init(mask)))
            material.writesDepth = false
        }
        sphere.model?.materials = [material]
    }

    private func openDefaultSourcesIfNeeded() {
        guard !didOpenDefaults, !appModel.defaultSourceIDs.isEmpty else { return }
        didOpenDefaults = true
        for sourceID in appModel.defaultSourceIDs {
            // Automatic auxiliary windows must not replace the panorama
            // explicitly selected from the workspace or the wrist menu.
            guard let source = appModel.sources.first(where: { $0.id == sourceID }),
                  !source.type.isPanoramaScene else { continue }
            appModel.openSource(id: sourceID)
            if appModel.pendingOpen == .web {
                openWindow(id: "webViewWindow", value: sourceID)
            } else if appModel.pendingOpen == .video {
                openWindow(id: "videoWindow", value: sourceID)
            }
        }
    }

    private func updateWristMenuTransform(_ matrix: simd_float4x4?) {
        guard !appModel.isUIFixed else { return }
        guard let matrix, let menuAnchor else { return }

        let wristTransform = Transform(matrix: matrix)
        let localOffset = SIMD3<Float>(0.08, 0.08, 0.0)
        let worldOffset = wristTransform.rotation.act(localOffset)

        menuAnchor.position = wristTransform.translation + worldOffset

        let xRot = simd_quatf(angle: -.pi / 3, axis: SIMD3<Float>(1, 0, 0))
        let yRot = simd_quatf(angle: .pi / 8, axis: SIMD3<Float>(0, 1, 0))
        let zRot = simd_quatf(angle: -.pi / 16, axis: SIMD3<Float>(0, 0, 1))
        menuAnchor.orientation = wristTransform.rotation * xRot * yRot * zRot
    }

    private func prepareWristMenuForEntry() {
        wristMenuGraceTask?.cancel()
        forceShowWristMenu = true
        wristMenuGraceTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            forceShowWristMenu = false
        }
    }

    private func applyCurrentImmersiveContentIfNeeded() {
        if let source = appModel.immersivePanoramaSource, source.type.isPanoramaScene {
            applyPanoramaSourceIfNeeded(source)
        } else {
            applyLatestFrameIfNeeded()
        }
    }

    private func applyLatestFrameIfNeeded() {
        guard let sphere else { return }
        guard transition.phase != .failed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if appliedImmersiveSourceID != nil {
            clearLibraryContent()
            sphere.model?.materials = [UnlitMaterial(color: .black)]
        }
        if transition.phase == .visible &&
            ((hasSubmittedVisibleFrame && appModel.visualEvidence(at: now).hardLost) ||
             (!hasSubmittedVisibleFrame && viewportUncoveredAt.map({ now - $0 > 1 }) == true)) {
            boundLiveTexture = nil
            appModel.liveViewportHidden()
            transition.fail("现场画面已中断，请检查连接后重新进入。")
            return
        }
        guard let frame = appModel.latestDecodedFrame, appliedSequence != frame.sequence,
              appModel.isPanoramaEligible, now * 1000 - frame.decodeUptimeMs < 1_000 else { return }
        if now < nextFrameAllowedAt {
            appModel.recordThrottleDrop(frame)
            appliedSequence = frame.sequence
            return
        }

        let streamID = appModel.videoStreamID
        let entryGeneration = transition.generation
        let wasVisibleAtSubmission = transition.phase == .visible && !appModel.isPanoramaTransitionActive
        do {
            let submitted = try liveRenderer.submit(frame.pixelBuffer) { succeeded, texture in
                guard appModel.videoStreamID == streamID else { return }
                guard appModel.immersivePanoramaSourceID == nil, self.sphere === sphere,
                      transition.generation == entryGeneration,
                      appModel.isPanoramaEligible,
                      ProcessInfo.processInfo.systemUptime * 1000 - frame.decodeUptimeMs < 1_000 else {
                    appModel.cancelVideoFramePending(frame.sequence)
                    return
                }
                guard succeeded else {
                    appModel.cancelVideoFramePending(frame.sequence)
                    if appliedSequence == frame.sequence { appliedSequence = 0 }
                    return
                }
                if boundLiveTexture !== texture {
                    boundLiveTexture = texture
                    bindLiveMaterial()
                }
                transition.notePreparedFrame(decodeUptimeMs: frame.decodeUptimeMs, generation: entryGeneration)
                if wasVisibleAtSubmission && transition.phase == .visible && !appModel.isPanoramaTransitionActive {
                    let accepted = appModel.recordVideoFrameSubmitted(frame)
                    hasSubmittedVisibleFrame = hasSubmittedVisibleFrame || accepted
                    #if DEBUG
                    if !accepted { PanoramaTransitionPreviewTrace.write("visible submission retired: \(frame.sequence)") }
                    #endif
                } else {
                    appModel.cancelVideoFramePending(frame.sequence)
                }
            }
            if submitted {
                nextFrameAllowedAt = now + throttleInterval
                appModel.markVideoFramePending(frame.sequence)
                appliedSequence = frame.sequence
            }
        } catch {
            // Keep the previous good frame. The timer retries the newest frame.
        }
    }

    private func clearLibraryContent() {
        loadRevision = UUID()
        loadTask?.cancel()
        loadTask = nil
        immersivePlayer?.pause()
        beamLibrary?.detach()
        beamLibrary = nil
        immersivePlayer = nil
        appliedImmersiveSourceID = nil
    }

    private func applyPanoramaSourceIfNeeded(_ source: ContentSourceItem) {
        guard sphere != nil, appliedImmersiveSourceID != source.id else { return }

        appModel.liveViewportHidden()
        clearLibraryContent()
        let revision = loadRevision
        appliedImmersiveSourceID = source.id
        boundLiveTexture = nil
        appliedSequence = 0

        sphere?.model?.materials = [UnlitMaterial(color: .black)]
        loadTask = Task {
            do {
                guard let url = await appModel.localPlaybackURL(for: source) else {
                    return
                }

                guard !Task.isCancelled, revision == loadRevision else { return }

                if source.type == .panoramaVideo {
                    await MainActor.run {
                        guard !Task.isCancelled, revision == loadRevision, appModel.immersivePanoramaSourceID == source.id else { return }
                        guard let sphere = self.sphere else { return }
                        let item = AVPlayerItem(url: url)
                        let library = BeamLibraryPanorama(movie: item)
                        let player = AVPlayer(playerItem: item)
                        player.isMuted = source.muted ?? true
                        immersivePlayer = player
                        sphere.model?.materials = [VideoMaterial(avPlayer: player)]
                        beamLibrary = library
                        player.play()
                    }
                    return
                }

                guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
                    throw URLError(.cannotDecodeContentData)
                }
                let texture = try await TextureResource(image: image, options: .init(semantic: .color))
                await MainActor.run {
                    guard !Task.isCancelled, revision == loadRevision, appModel.immersivePanoramaSourceID == source.id else { return }
                    guard let sphere = self.sphere else { return }
                    var material = UnlitMaterial()
                    material.color = .init(texture: .init(texture))
                    sphere.model?.materials = [material]
                    beamLibrary = BeamLibraryPanorama(photo: image)
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, revision == loadRevision, appModel.immersivePanoramaSourceID == source.id else { return }
                    self.sphere?.model?.materials = [UnlitMaterial(color: .black)]
                }
            }
        }
    }

    private static func buildInsideSphere(
        radius: Float,
        latSegments: UInt32,
        lonSegments: UInt32
    ) throws -> MeshResource {
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var indices: [UInt32] = []

        let lonCount = lonSegments + 1

        for lat in 0...latSegments {
            let theta = Float(lat) * .pi / Float(latSegments)
            let sinT = sin(theta)
            let cosT = cos(theta)

            for lon in 0...lonSegments {
                let phi = Float(lon) * 2 * .pi / Float(lonSegments)
                let sinP = sin(phi)
                let cosP = cos(phi)

                let x = cosP * sinT
                let y = cosT
                let z = sinP * sinT

                positions.append(SIMD3<Float>(x, y, z) * radius)
                normals.append(-SIMD3<Float>(x, y, z))
                uvs.append(
                    SIMD2<Float>(
                        Float(lon) / Float(lonSegments),
                        1.0 - Float(lat) / Float(latSegments)
                    )
                )
            }
        }

        for lat in 0..<latSegments {
            for lon in 0..<lonSegments {
                let tl = lat * lonCount + lon
                let tr = lat * lonCount + lon + 1
                let bl = (lat + 1) * lonCount + lon
                let br = (lat + 1) * lonCount + lon + 1

                indices += [tl, bl, tr]
                indices += [tr, bl, br]
            }
        }

        var descriptor = MeshDescriptor(name: "InsideOutSphere")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        descriptor.primitives = .triangles(indices)

        return try MeshResource.generate(from: [descriptor])
    }

    nonisolated static func wristMenuVisibility(isUIFixed: Bool, isWristVisible: Bool, forceVisible: Bool) -> Double {
        if isUIFixed || isWristVisible || forceVisible {
            return 1.0
        }
        return 0.0
    }

    nonisolated static func wristMenuScale(isUIFixed: Bool, isWristVisible: Bool, forceVisible: Bool) -> Double {
        if isUIFixed || isWristVisible || forceVisible {
            return 1.0
        }
        return 0.85
    }
}

#Preview(immersionStyle: .mixed) {
    ImmersiveView()
        .environment(AppModel())
}
