import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct ARWorkResult: @unchecked Sendable {
    var image: CGImage
    var tracker: ARPatchTracker?
    var transform: ARHomography?
    var count: Int
    var error: Double?
    var message: String
}

@MainActor @Observable
final class ARWorkspace {
    var showField = true {
        didSet {
            guard oldValue != showField else { return }
            sharing = false
            if showField {
                if tracking { stopTracking() }
                if locating || candidate != nil { rejectCandidate() }
            } else {
                endFieldShare()
                publishReference()
            }
        }
    }
    private var fieldPacket = false
    private var fieldProfile: ARReferenceProfile?
    private var trackingSeeds = [ARPair]()
    private var matchedTextures = 0
    var part: ARFixedPart = .gripperMount { didSet { if oldValue != part { resetAlignment() } } }
    var reference: CGImage?
    var pairs: [ARPair] = []
    var pendingModelPoint: ARPoint?
    var transform: ARHomography?
    var message = "先核对原图与现场部件；首次配对后可以保存参考，下次自动复定位。"
    var workflowStep = 0
    var drawingConflict = false
    private(set) var isDemo = false
    private(set) var profile: ARReferenceProfile?
    var profileName = "抓取部件参考"
    private(set) var locating = false
    private(set) var candidate: ARAutomaticMatch?
    private let profileURL: URL?
    static var defaultProfileURL: URL {
        #if AR_FIELD_PREVIEW
            let location = "tsjy/AR/preview/last-reference.arref"
        #else
            let location = "tsjy/AR/last-reference.arref"
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(location)
    }
    init(profileURL: URL? = nil) {
        self.profileURL = profileURL
        guard let profileURL, FileManager.default.fileExists(atPath: profileURL.path) else { return }
        if let data = try? Data(contentsOf: profileURL), data.count < 2_000_000,
            let saved = try? JSONDecoder().decode(ARReferenceProfile.self, from: data),
            !saved.isDemo, (try? saved.validate()) != nil
        {
            profile = saved
            fieldProfile = saved
            profileName = saved.name
        } else {
            message = "已保存参考未通过新版的几何和纹理复核。文件仍保留，请核对后重新学习。"
        }
    }
    var canLearn: Bool {
        transform != nil && appliedReferenceID == nil && pairs.count >= 6 && pendingModelPoint == nil && holdout != nil
            && confirmedSamePart && confirmedPlane && !tracking && !locating
    }
    var canTrack: Bool { transform != nil && mode == "frozen" && !locating }
    var canRelocate: Bool {
        profile?.part == part && profile?.isDemo == isDemo && reference != nil && confirmedSamePart && confirmedPlane
            && !drawingConflict && sourceProjection == "perspective" && !locating && !tracking
    }
    var canExport: Bool { !fieldPacket && packet != nil && ARInspectionHeader.decode(packet!)?.0.mode != "cleared" }
    var candidateTransform: ARHomography? { candidate?.transform }

    var opacity = 0.8
    var fill = false
    var snapToEdge = false
    var confirmedSamePart = false
    var confirmedPlane = false {
        didSet {
            if oldValue && !confirmedPlane && (transform != nil || candidate != nil || tracking || locating) {
                generation = UUID()
                busy = false
                tracking = false
                tracker = nil
                transform = nil
                candidate = nil
                locating = false
                holdout = nil
                appliedReferenceID = nil
                trackingSeeds = []
                matchedTextures = 0
                message = "端面确认已取消，虚影已清除。请重新检查特征是否同平面。"
                publishReference()
            }
        }
    }
    var sourceProjection = "unknown" {
        didSet {
            guard oldValue != sourceProjection else { return }
            // Changing this selector does not change the image or erase the user's clicks.
            if sourceProjection != "perspective" { confirmedPlane = false }
            publishReference()
        }
    }
    var sharing = false {
        didSet {
            if sharing && !oldValue, let packet, let (original, jpeg) = ARInspectionHeader.decode(packet) {
                sequence &+= 1
                var h = original
                h.sequence = sequence
                h.id = UUID().uuidString
                self.packet = try? h.packet(jpeg: jpeg)
            }
        }
    }
    private(set) var tracking = false
    private(set) var latestLive: CGImage?
    private(set) var liveTime: Double = 0
    private(set) var cameraEpoch = UUID()
    private var sequencePacket = false
    private(set) var packet: Data?
    let review = ARReviewState()
    private var sourceID = "photo"
    private var referenceSourceID = "photo"
    private var referenceTime: Double = 0
    private var mode = "photo"
    private var tracker: ARPatchTracker?
    private var holdout: Double?
    private var appliedReferenceID: String?
    private var generation = UUID()
    private var session = UUID().uuidString
    private var sequence: UInt64 = 0
    private var busy = false
    private var lastAnalysis = 0.0

    // Only a labelled, flattened image of the observed edge may be sent. Neither
    // experimental 3D placement can enter the planar overlay or the camera tracker.
    func shareFieldSnapshot(_ image: CGImage, result: ARFieldResult, captured: Double) throws {
        guard showField, !tracking, !locating, image.width <= 1600, image.height <= 1600,
            let jpeg = ARImages.jpeg(image)
        else { throw ARFieldError.pixels }
        sequence &+= 1
        let header = ARInspectionHeader(
            sessionID: session, sequence: sequence, sourceID: "gripper-review",
            captureTime: captured, mode: "photo", part: .gripperMount, width: image.width, height: image.height,
            transform: nil, state: "局部弧边 · 未定位总成",
            note: "青线为橙色下缘，白圈标记 \(result.spots.count) 个待核实暗点。试放模型未共享。静态对照，不能用于测量。",
            matchedFeatures: 0, opacity: 1, showFill: false, sourceProjection: "inspection-crop",
            alignmentMethod: "observed-edge")
        let data = try header.packet(jpeg: jpeg)
        guard ARInspectionHeader.decode(data) != nil else { throw ARFieldError.pixels }
        packet = data
        fieldPacket = true
        sharing = true
        if let packet { review.receive(packet) }
    }
    // A labelled static observation. Older viewers reject the unknown part,
    // rather than displaying it under the Shanghai project's drawing number.
    func shareStructure(_ image: CGImage, captured: Double, example: Bool) throws {
        guard showField, !tracking, !locating, image.width <= 1600, image.height <= 1600,
            let jpeg = ARImages.jpeg(image)
        else { throw ARStructureFailure.image }
        sequence &+= 1
        let header = ARInspectionHeader(
            sessionID: session, sequence: sequence, sourceID: "photo-structure",
            captureTime: captured, mode: "photo", part: .photoStructure, width: image.width, height: image.height,
            transform: nil, state: example ? "七月泥水盾构 · 其他项目样例" : "实拍轮廓 · 静态观察",
            note: "虚线为推算边界。未标定回转角，未匹配项目模型。", matchedFeatures: 0, opacity: 1, showFill: false,
            sourceProjection: "photo", alignmentMethod: "photo-structure")
        let data = try header.packet(jpeg: jpeg)
        guard ARInspectionHeader.decode(data) != nil else { throw ARStructureFailure.image }
        packet = data
        fieldPacket = true
        sharing = true
        if let packet { review.receive(packet) }
    }
    // A camera frame and its baked overlay travel as one guarded inspection
    // message. This path has no pose, no board reference and no control output.
    func shareSequence(_ frame: ARSequenceFrame) throws {
        let age = Date().timeIntervalSince1970 - frame.time
        guard frame.cameraEpoch == cameraEpoch, latestLive != nil, frame.time <= liveTime,
              (0...0.75).contains(age), showField, !tracking, !locating, frame.reading.canShare
        else { endFieldShare(); return }
        do {
            let image = try ARStructureExport.render(ARSharedSequenceFrame(frame:frame))
            guard let jpeg = ARImages.jpeg(image) else { throw ARStructureFailure.image }
            sequence &+= 1
            let header = ARInspectionHeader(
                sessionID:session, sequence:sequence, sourceID:"camera-structure", captureTime:frame.time, mode:"live",
                part:.photoStructure, width:image.width, height:image.height, transform:nil,
                state:"双臂、箱体与弧板 · 同帧核对",
                note:"仅供画面观察。上部 \(frame.reading.inliers.count) 个匹配点，弧板 \(frame.reading.shoeChecks.count) 个同向点。无三维位姿。",
                matchedFeatures:0, opacity:1, showFill:false, sourceProjection:"inspection-frame",
                ageAtSend:age, alignmentMethod:"tracked-structure", isSynthetic:false)
            let data = try header.packet(jpeg:jpeg)
            guard ARInspectionHeader.decode(data) != nil else { throw ARStructureFailure.image }
            packet = data
            fieldPacket = true
            sequencePacket = true
            sharing = true
            if let packet { review.receive(packet) }
        } catch { endFieldShare(); throw error }
    }
    func endFieldShare() {
        guard fieldPacket else { return }
        sharing = false
        packet = clearSharePacket()
        review.reset()
        fieldPacket = false
        sequencePacket = false
    }
    func cameraChanged() {
        cameraEpoch = UUID()
        if sequencePacket { endFieldShare() }
        latestLive = nil
        liveTime = 0
        guard mode == "frozen" else { return }
        resetAlignment()
        reference = nil
        referenceTime = 0
        mode = "photo"
        sourceProjection = "unknown"
        message = "相机已变更，请重新冻结画面。"
    }
    private func leaveDemo() {
        if isDemo || profile?.isDemo == true {
            profile = fieldProfile
            profileName = fieldProfile?.name ?? "抓取部件参考"
        }
        isDemo = false
    }
    func receiveLive(_ image: CGImage, time: Double, source: String) {
        if sourceID != source {
            cameraChanged()
            sourceID = source
        }
        latestLive = image
        liveTime = time
        guard tracking, source == referenceSourceID, !busy, time - lastAnalysis >= 0.5, let activeTracker = tracker
        else { return }
        busy = true
        lastAnalysis = time
        let token = generation
        Task.detached(priority: .utility) { [weak self] in
            guard let reduced = ARImages.resize(image, maximum: 1000), let gray = ARGrayImage(image: reduced) else {
                await self?.finishFailure(token)
                return
            }
            var next = activeTracker
            let result: ARWorkResult
            do {
                let (h, count, error) = try next.track(gray)
                result = ARWorkResult(
                    image: reduced, tracker: next, transform: h, count: count, error: error, message: "局部纹理跟踪 · 尚未标定")
            } catch {
                result = ARWorkResult(
                    image: reduced, tracker: nil, transform: nil, count: 0, error: nil,
                    message: "定位丢失：遮挡、变化或特征不足。请冻结新画面重新配对。")
            }
            await self?.accept(result, time: time, token: token)
        }
    }
    private func finishFailure(_ token: UUID) {
        guard token == generation else { return }
        busy = false
        stopTracking("图像处理失败，请重新定位。")
    }
    private func accept(_ result: ARWorkResult, time: Double, token: UUID) {
        guard token == generation else { return }
        busy = false
        tracker = result.tracker
        transform = result.transform
        message = result.message
        if result.tracker == nil {
            tracking = false
            reference = result.image
            referenceTime = time
            mode = "frozen"
            pairs = []
            pendingModelPoint = nil
            holdout = nil
            matchedTextures = 0
            trackingSeeds = []
            appliedReferenceID = nil
        }
        publish(image: result.image, time: time, mode: "live", count: result.count, error: result.error)
    }
    func loadPhoto(_ url: URL) {
        guard let image = ARImages.load(url, maximum: 1000) else {
            message = "无法读取图片"
            return
        }
        resetAlignment()
        leaveDemo()
        drawingConflict = false
        reference = image
        referenceTime = Date().timeIntervalSince1970
        mode = "photo"
        referenceSourceID = "photo-" + UUID().uuidString
        sourceProjection = "perspective"
        message = "照片已载入。先核对部件；有已学习参考时，可进入自动复定位。"
        publishReference()
    }
    func loadExample() {
        if let url = Bundle.main.url(forResource: "AR现场参考", withExtension: "jpg") {
            loadPhoto(url)
        } else {
            message = "未找到内置现场照片，可使用导入图片。"
        }
    }
    func freezeLive() {
        guard let latestLive, Date().timeIntervalSince1970 - liveTime < 2,
            let image = ARImages.resize(latestLive, maximum: 1000)
        else {
            message = "请先启动摄像头并等待新画面。"
            return
        }
        resetAlignment()
        leaveDemo()
        drawingConflict = false
        sourceProjection = "unknown"
        reference = image
        referenceTime = liveTime
        referenceSourceID = sourceID
        mode = "frozen"
        // Do not guess a panorama's projection from its aspect ratio.
        message = "已冻结现场画面。仅对透视或已去畸变的画面配对；360/双鱼眼输入需先生成透视视图。"
        publishReference()
    }
    func resetAlignment() {
        let clear = fieldPacket ? nil : clearSharePacket()
        generation = UUID()
        busy = false
        tracking = false
        tracker = nil
        transform = nil
        pairs = []
        pendingModelPoint = nil
        holdout = nil
        candidate = nil
        locating = false
        trackingSeeds = []
        matchedTextures = 0
        confirmedSamePart = false
        confirmedPlane = false
        appliedReferenceID = nil
        if !fieldPacket {
            packet = clear
            review.reset()
        }
        message = "请重新确认部件和端面，并选择对应特征。"
    }
    func stopTracking(_ reason: String = "跟踪已停止，已返回最初的冻结帧。") {
        guard tracking else { return }
        generation = UUID()
        busy = false
        tracking = false
        tracker = nil
        message = reason
        transform = nil
        holdout = nil
        appliedReferenceID = nil
        trackingSeeds = []
        matchedTextures = 0
        publishReference()
    }
    func chooseModelPoint(_ p: ARPoint) {
        guard reference != nil, !tracking, !locating, confirmedSamePart, pairs.count < 100 else {
            message = "先完成部件核对，再选择同名特征。"
            return
        }
        if appliedReferenceID != nil || candidate != nil || transform != nil {
            transform = nil
            holdout = nil
            appliedReferenceID = nil
            candidate = nil
            trackingSeeds = []
            matchedTextures = 0
            message = "正在编辑特征，原定位已撤销。"
            publishReference()
        }
        pendingModelPoint = p
        message = "请在现场图中点选第 \(pairs.count+1) 个相同特征。"
    }
    func chooseImagePoint(_ p: ARPoint) {
        guard let model = pendingModelPoint, let reference, !tracking, !locating, confirmedSamePart else { return }
        let q = snapToEdge ? ARGrayImage(image: reference)?.snappedEdge(near: p) ?? p : p
        if pairs.contains(where: { $0.model.distance(to: model) < 0.008 || $0.image.distance(to: q) < 0.008 }) {
            message = "该特征已选过或与已有点过近，请换一个分散的特征。"
            return
        }
        pairs.append(ARPair(model: model, image: q))
        pendingModelPoint = nil
        transform = nil
        candidate = nil
        message = "已配对 \(pairs.count) 点。最后一点用于独立复核；优先选择孔心和明确角点。"
        publishReference()
    }
    func undo() {
        generation = UUID()
        busy = false
        locating = false
        candidate = nil
        holdout = nil
        trackingSeeds = []
        appliedReferenceID = nil
        matchedTextures = 0
        if pendingModelPoint != nil { pendingModelPoint = nil } else if !pairs.isEmpty { pairs.removeLast() }
        transform = nil
        tracker = nil
        tracking = false
        message = "已撤销，请重新核对配对点。"
        publishReference()
    }
    func align() {
        guard let reference, !tracking, !locating, pendingModelPoint == nil else { return }
        guard appliedReferenceID == nil, candidate == nil else {
            message = "复定位投影不能充当实测点，请重新配对。"
            return
        }
        guard confirmedSamePart, confirmedPlane, sourceProjection == "perspective" else {
            message = "请先确认同一部件、同一平面，并选择透视图像。"
            return
        }
        do {
            let (h, error) = try ARHomography.validated(pairs, width: reference.width, height: reference.height)
            transform = h
            holdout = error
            appliedReferenceID = nil
            message = String(format: "端面整体对齐 · 独立复核 %.1f px · 未标定", error)
        } catch {
            transform = nil
            holdout = nil
            message = error.localizedDescription
        }
        publishReference()
    }
    func startTracking() {
        guard let reference, transform != nil, mode == "frozen", sourceID == referenceSourceID,
            Date().timeIntervalSince1970 - referenceTime < 120, let gray = ARGrayImage(image: reference)
        else {
            message = "连续跟踪需要最近 120 秒内冻结的现场透视画面，请重新冻结并配对。"
            return
        }
        let candidate = ARPatchTracker(reference: gray, pairs: appliedReferenceID == nil ? pairs : trackingSeeds)
        guard candidate.features.count >= 6 else {
            message = "少于 6 个特征具有足够纹理。请选有细节的孔位/角点。"
            return
        }
        tracker = candidate
        tracking = true
        lastAnalysis = 0
        message = "正在进行局部纹理跟踪；视角大幅变化后需重新定位。"
    }
    func publishReference() {
        guard let reference, !fieldPacket else { return }
        publish(
            image: reference, time: referenceTime, mode: mode,
            count: appliedReferenceID == nil ? pairs.count : matchedTextures, error: holdout)
    }
    private func publish(image: CGImage, time: Double, mode: String, count: Int, error: Double?) {
        guard !fieldPacket else { return }
        guard let jpeg = ARImages.jpeg(image) else {
            invalidatePacket()
            return
        }
        sequence &+= 1
        let h = ARInspectionHeader(
            sessionID: session, sequence: sequence, sourceID: referenceSourceID, captureTime: time, mode: mode,
            part: part,
            width: image.width, height: image.height, transform: transform,
            state: isDemo ? "合成演示 · 非现场" : (transform == nil ? "未定位" : "参考叠加 · 未标定"),
            note: (isDemo ? "合成演示 · 非现场识别。" : "") + message, holdoutPixels: error, matchedFeatures: count,
            opacity: opacity, showFill: fill,
            sourceProjection: sourceProjection,
            alignmentMethod: transform == nil
                ? "none" : (appliedReferenceID == nil ? "manual-pairs" : "learned-reference"),
            referenceID: appliedReferenceID, isSynthetic: isDemo)
        guard h.valid, let data = try? h.packet(jpeg: jpeg), ARInspectionHeader.decode(data) != nil else {
            invalidatePacket()
            return
        }
        packet = data
        review.receive(data)
    }
    private func invalidatePacket() {
        packet = clearSharePacket()
        review.reset()
        message = "该帧无法编码，上一帧已清除。请缩小图片后重试。"
    }
    func packetForTransmission() -> Data? {
        guard let packet, let (original, jpeg) = ARInspectionHeader.decode(packet) else { return nil }
        if sequencePacket {
            var h = original
            h.ageAtSend = Date().timeIntervalSince1970 - h.captureTime
            guard (0...1.0).contains(h.ageAtSend) else {
                endFieldShare()
                return self.packet
            }
            return try? h.packet(jpeg:jpeg)
        }
        if fieldPacket { return packet }
        var h = original
        h.ageAtSend = h.mode == "live" ? max(0, Date().timeIntervalSince1970 - h.captureTime) : 0
        if h.mode == "live" && h.ageAtSend > 2.5 {
            h.transform = nil
            h.holdoutPixels = nil
            h.matchedFeatures = 0
            h.referenceID = nil
            h.alignmentMethod = "none"
            h.state = "更新超时"
            h.note = "实时帧已过期，未保留虚影。"
        }
        h.opacity = opacity
        h.showFill = fill
        return try? h.packet(jpeg: jpeg)
    }
    func clearSharePacket() -> Data? {
        guard let packet, let (original, jpeg) = ARInspectionHeader.decode(packet) else { return nil }
        guard let image = ARImages.decode(jpeg), let tiny = ARImages.resize(image, maximum: 1),
            let clearJPEG = ARImages.jpeg(tiny)
        else { return nil }
        sequence &+= 1
        var h = original
        h.sequence = sequence
        h.id = UUID().uuidString
        h.mode = "cleared"
        h.transform = nil
        h.note = "Mac 已停止共享"
        h.alignmentMethod = "none"
        h.matchedFeatures = 0
        h.holdoutPixels = nil
        h.referenceID = nil
        h.width = tiny.width
        h.height = tiny.height
        return try? h.packet(jpeg: clearJPEG)
    }
    func setIdentity(_ value: String) {
        if value == "matched" {
            confirmedSamePart = true
            drawingConflict = false
            message = "已由你确认同一部件，请继续核对特征是否在同一平面。"
        } else {
            resetAlignment()
            drawingConflict = value == "different"
            message = drawingConflict ? "图纸与现场不同，已停止对齐。请取得正确图纸或核对改型信息。" : "部件尚未确认。可先看原图或运行合成演示。"
        }
    }
    func loadDemo() {
        part = .gripperMount
        resetAlignment()
        isDemo = true
        drawingConflict = false
        reference = ARDemoFixture.image()
        referenceTime = Date().timeIntervalSince1970
        referenceSourceID = "synthetic-demo"
        mode = "photo"
        sourceProjection = "perspective"
        confirmedSamePart = true
        confirmedPlane = true
        workflowStep = 1
        pairs = ARDemoFixture.features.map { ARPair(model: $0, image: ARDemoFixture.transform.project($0)!) }
        align()
        message = "合成演示：橙色点是已知对应特征，青色轮廓由这些点一起带动。可保存演示参考，再移动画面测试自动复定位。"
        publishReference()
    }
    func moveDemo() {
        guard isDemo, profile?.isDemo == true else { return }
        resetAlignment()
        reference = ARDemoFixture.image(shiftX: 24, shiftY: 14)
        referenceTime = Date().timeIntervalSince1970
        confirmedSamePart = true
        confirmedPlane = true
        sourceProjection = "perspective"
        workflowStep = 2
        message = "演示画面已移动。点击自动复定位，让算法重新寻找保存的参考。"
        publishReference()
    }
    func learnReference() {
        guard canLearn, let reference, let transform else {
            message = "先确认部件、端面并完成对齐，才能学习参考。"
            return
        }
        do {
            let learned = try ARReferenceProfile.make(
                image: reference, part: part, transform: transform, pairs: pairs,
                name: isDemo ? "合成演示参考" : profileName, isDemo: isDemo)
            // A demonstration must never replace the user's saved equipment reference.
            if !isDemo, let profileURL {
                try FileManager.default.createDirectory(
                    at: profileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(learned).write(to: profileURL, options: .atomic)
            }
            if !isDemo { fieldProfile = learned }
            profile = learned
            workflowStep = 2
            message = "已学习 \(learned.samples.count) 个局部纹理区域。下一张相近视角照片可自动复定位，结果仍需目视复核。"
        } catch { message = error.localizedDescription }
    }
    func importProfile(_ url: URL) {
        do {
            let size = (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            guard size <= 2_000_000 else { throw ARReferenceError.invalidProfile }
            let loaded = try JSONDecoder().decode(ARReferenceProfile.self, from: Data(contentsOf: url))
            try loaded.validate()
            guard loaded.isDemo == isDemo else { throw ARReferenceError.differentSource }
            if !loaded.isDemo { fieldProfile = loaded }
            resetAlignment()
            part = loaded.part
            profile = loaded
            profileName = loaded.name
            workflowStep = 2
            message = "参考已载入。请确认当前画面仍是同一部件，再自动复定位。"
        } catch { message = error.localizedDescription }
    }
    func exportProfile(to url: URL) throws {
        guard let profile else { throw ARReferenceError.invalidProfile }
        try JSONEncoder().encode(profile).write(to: url, options: .atomic)
    }
    func locateAutomatically() {
        guard canRelocate, let profile, let reference else {
            message = "请载入同一部件的新画面，选择透视图，核对部件和同一刚性端面。"
            return
        }
        guard profile.isDemo == isDemo else {
            message = "演示参考与现场照片不能混用，请加载对应的参考。"
            return
        }
        if profile.sameFrame(reference) {
            message = ARReferenceError.sameImage.localizedDescription
            return
        }
        // Keep only the confirmations explicitly provided for THIS frame.
        generation = UUID()
        transform = nil
        holdout = nil
        candidate = nil
        appliedReferenceID = nil
        pendingModelPoint = nil
        pairs = []
        trackingSeeds = []
        matchedTextures = 0
        locating = true
        message = "正在对齐参考图并复核部件表面的纹理…"
        publishReference()
        let token = generation
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { try ARReferenceMatcher.locate(profile: profile, in: reference) }
            await self?.receiveCandidate(result, token: token)
        }
    }
    private func receiveCandidate(_ result: Result<ARAutomaticMatch, Error>, token: UUID) {
        guard generation == token else { return }
        locating = false
        switch result {
        case .success(let match):
            candidate = match
            message = "候选对齐：\(match.matched)/\(match.total) 个纹理区域通过。请检查轮廓重合，再点击「确认此对齐」。"
        case .failure(let error):
            candidate = nil
            message = error.localizedDescription
        }
        publishReference()
    }
    func confirmCandidate() {
        guard let candidate, confirmedSamePart, confirmedPlane, !drawingConflict, canRelocate else { return }
        // Projected points are predictions for tracking, never measured pairs or holdouts.
        transform = candidate.transform
        trackingSeeds = candidate.pairs
        matchedTextures = candidate.matched
        pairs = []
        holdout = nil
        self.candidate = nil
        appliedReferenceID = profile?.id
        message = "已确认自动复定位 · \(candidate.matched)/\(candidate.total) 个区域通过纹理复核 · 未标定"
        publishReference()
    }
    func rejectCandidate() {
        generation = UUID()
        locating = false
        candidate = nil
        transform = nil
        message = "已放弃候选。请调整视角或重新配对。"
        publishReference()
    }
    func exportEvidence(to url: URL) throws {
        guard !fieldPacket, canExport, let packet = packetForTransmission(),
            let (h, jpeg) = ARInspectionHeader.decode(packet)
        else { throw ARReferenceError.noMatch }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try jpeg.write(to: url.appendingPathComponent("原始检查图.jpg"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(h).write(to: url.appendingPathComponent("定位记录.json"))
        let evidencePairs =
            h.mode == "live"
            ? (tracker?.features.map { ARPair(model: $0.model, image: $0.location) } ?? [])
            : pairs
        try encoder.encode(evidencePairs).write(to: url.appendingPathComponent("特征配对.json"))
        // Export exactly the reviewed image and its own transform, never a newer camera frame.
        let canvas = ARInspectionCanvas(
            image: ARImages.decode(jpeg), part: h.part,
            transform: review.expired(at: ProcessInfo.processInfo.systemUptime) ? nil : h.transform,
            opacity: opacity, fill: fill
        )
        .frame(width: CGFloat(h.width), height: CGFloat(h.height))
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 1
        if let image = renderer.cgImage,
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        {
            try png.write(to: url.appendingPathComponent("虚影对照.png"))
        }
        let note = "\(h.part.source)\n\(h.note)\n本版保存的是图纸端面参考叠加，不是整机三维定位或毫米测量。\n"
        try note.write(to: url.appendingPathComponent("说明.txt"), atomically: true, encoding: .utf8)
        message = "原始检查图、虚影对照与定位记录已保存。"
    }
}
