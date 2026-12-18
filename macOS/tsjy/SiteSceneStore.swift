@preconcurrency import AVFoundation
import AppKit
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

nonisolated struct SiteMap: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let created: Date
    let imported: Bool
    let points: Int
    let views: Int
    let features: Int
    let radius: Double
    let projection: String?
    let method: String?
    let heading: Double?
    var jointDepth: Bool { method == "da360-tangent-v2" }
    var single: Bool { views == 1 }
    var photo: Bool { projection == "perspective" }
    var canCheck: Bool { !photo && features >= 70 }
}

nonisolated enum SceneBuildMode: Sendable {
    case single, multiple
}

nonisolated struct SceneFit: Decodable, Sendable {
    let total: Int
    let hits: Int
    let median: Double
    let center: [Double]
    let rotation: [Double]
}

nonisolated struct SceneError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

nonisolated struct SceneInputs: Sendable {
    let files: [URL]
    let captures: [CGImage]
    var rebuildName: String? = nil
    var imported: Bool { !files.isEmpty }
}

nonisolated enum LocalSceneJob {
    struct Output: Decodable {
        let points: Int
        let views: Int
        let features: Int
        let radius: Double
        let projection: String?
        let method: String?
        let heading: Double?
    }
    static func writeFrame(_ frame: CGImage, to url: URL) throws {
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw SceneError("不能创建采样文件。") }
        CGImageDestinationAddImage(dst, frame, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw SceneError("全景帧写入失败，请检查本地空间。") }
    }
    @concurrent static func run(
        in job: URL, reference: URL?, input: SceneInputs, mode: SceneBuildMode,
        progress: @escaping @Sendable (String) -> Void
    ) async throws {
        guard let script = Bundle.main.url(forResource: "SceneEngine", withExtension: "py") else {
            throw SceneError("应用资源缺少 SceneEngine.py，请重新构建 Mac 工程。")
        }
        let paths = [
            "/Library/Frameworks/Python.framework/Versions/3.11/bin/python3", "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
        ]
        guard let python = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw SceneError("未找到 Python 3.11，请按使用说明配置本机计算环境。")
        }
        try FileManager.default.createDirectory(
            at: job, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let single = reference == nil && mode == .single
        let oneFrame = single || reference != nil
        var sources: [URL] = []
        func stage(_ image: CGImage) throws {
            try Task.checkCancellation()
            if !single && (image.width < 960 || abs(image.width - 2 * image.height) > 4) {
                throw SceneError("需提供已拼接的 2∶1 全景，宽度至少 960 像素。")
            }
            let url = job.appendingPathComponent("sample-\(sources.count).jpg")
            try writeFrame(image, to: url)
            sources.append(url)
        }
        if single, input.rebuildName != nil, let original = input.files.first {
            // This is the app's saved JPEG. Avoid an additional generation of JPEG loss.
            let dest = job.appendingPathComponent("sample-0.jpg")
            try FileManager.default.copyItem(at: original, to: dest)
            sources.append(dest)
        } else if let movie = input.files.first, input.files.count == 1,
            ["mov", "mp4", "m4v"].contains(movie.pathExtension.lowercased())
        {
            let asset = AVURLAsset(url: movie)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0, oneFrame || duration >= 1 else {
                throw SceneError("请提供至少 1 秒的移动拍摄全景短片。")
            }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 2048, height: 2048)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let n = oneFrame ? 1 : 7
            for i in 0..<n {
                progress("从视频读取全景帧  \(i+1) / \(n)")
                let t = n == 1 ? 0.0 : 0.3 + (min(duration, 30) - 0.6) * Double(i) / 6
                let sample = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 60000))
                try stage(sample.image)
            }
        } else if input.imported {
            guard oneFrame ? input.files.count == 1 : (3...12).contains(input.files.count) else {
                throw SceneError(oneFrame ? "只需一张图片或一段视频。" : "多机位建图需一段移动视频或 3 至 12 张照片。")
            }
            for file in input.files {
                guard let image = ARImages.load(file, maximum: 2048) else { throw SceneError("无法读取全景照片，请检查格式。") }
                try stage(image)
            }
        } else {
            for frame in input.captures { try stage(frame) }
        }
        guard !sources.isEmpty, !oneFrame || sources.count == 1 else { throw SceneError("请提供一帧清晰画面。") }
        if single {
            guard let url = Bundle.main.url(forResource: "DepthAnythingV2SmallF16", withExtension: "mlmodelc")
            else { throw SceneError("应用缺少单帧深度模型，请使用新版 Mac 应用。") }
            try await execute("project", job, python, script, nil, sources, progress)
            try Task.checkCancellation()
            var scratch = ["views.bgra", "estimates.f16"]
            if FileManager.default.fileExists(atPath: job.appendingPathComponent("sphere.bgra").path) {
                guard let rangeModel = Bundle.main.url(forResource: "PanoramaRange", withExtension: "mlmodelc")
                else { throw SceneError("应用缺少 DA360 全景距离模型，请重新构建 Mac 工程。") }
                try SingleFrameDepth(panorama: true).predict(in: job, modelURL: rangeModel, progress: progress)
                scratch += ["sphere.bgra", "range.f16"]
            }
            try SingleFrameDepth(panorama: false).predict(in: job, modelURL: url, progress: progress)
            try await execute("single", job, python, script, nil, sources, progress)
            if input.rebuildName != nil {
                try Data(contentsOf: sources[0]).write(
                    to: job.appendingPathComponent("reference.jpg"), options: .atomic)
            }
            for name in scratch {
                try FileManager.default.removeItem(at: job.appendingPathComponent(name))
            }
        } else {
            try await execute(
                reference == nil ? "build" : "check", job, python, script, reference, sources, progress)
        }
        for url in sources { try? FileManager.default.removeItem(at: url) }
    }

    private static func execute(
        _ action: String, _ job: URL, _ python: String, _ script: URL, _ reference: URL?, _ sources: [URL],
        _ progress: @escaping @Sendable (String) -> Void
    ) async throws {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(fileURLWithPath: python)
        p.arguments =
            [
                "-E", "-P", "-B", script.path, action, job.path,
                reference?.path ?? "-",
            ] + sources.map(\.path)
        p.currentDirectoryURL = job
        p.environment = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "HOME": NSHomeDirectory(),
            "VECLIB_MAXIMUM_THREADS": "1", "OPENBLAS_NUM_THREADS": "1", "LC_CTYPE": "UTF-8",
        ]
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        p.qualityOfService = .utility
        // Install before launch. Pipe EOF and process termination may arrive in either order.
        // A Swift concurrency worker has no persistent RunLoop for waitUntilExit().
        let (completion, signal) = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingNewest(1))
        p.terminationHandler = { process in
            signal.yield(process.terminationStatus)
            signal.finish()
        }
        try Task.checkCancellation()
        try p.run()
        try await withTaskCancellationHandler {
            if Task.isCancelled && p.isRunning { p.terminate() }
            var last = ""
            var missing = false
            for try await line in out.fileHandleForReading.bytes.lines {
                #if DEBUG
                    print("Scene engine:", line)
                #endif
                if line.contains("ModuleNotFoundError") { missing = true }
                if !line.isEmpty, line.count < 220 {
                    last = line
                    if line.first?.isASCII == false { progress(line) }
                }
            }
            var exit = completion.makeAsyncIterator()
            let status = await exit.next()
            try Task.checkCancellation()
            guard status == 0 else {
                if missing { throw SceneError("本机 Python 缺少 NumPy、OpenCV 或 SciPy。请查看安装说明。") }
                throw SceneError(last.isEmpty ? "计算异常结束，原地图已保留。" : last)
            }
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
    }
}

@MainActor @Observable final class SiteSceneStore {
    let root: URL
    private(set) var maps: [SiteMap] = []
    private(set) var current: SiteMap?
    private(set) var cloud: Data?
    private(set) var fit: SceneFit?
    private(set) var status = "固定 X5 即可建图，也可以导入一张照片或一段视频。"
    private(set) var failed = false
    private(set) var running = false
    private(set) var sharing = false
    private(set) var collecting = false
    private(set) var localOnly = false
    private(set) var sourceName = ""
    private(set) var latest: CGImage?
    private(set) var stamp: TimeInterval = 0
    private(set) var cameraStarting = false
    var mapName = ""
    @ObservationIgnored private var sourceKey = ""
    @ObservationIgnored private var camera: CameraCaptureService?
    @ObservationIgnored private var pendingFrames: [CGImage] = []
    @ObservationIgnored private var lastSample: TimeInterval = 0
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var sender: Task<Void, Never>?
    @ObservationIgnored private var epoch = UUID()
    @ObservationIgnored private var liveCheck = false
    @ObservationIgnored private var fitFromCamera = false

    var busy: Bool { running || collecting || sharing }
    var folder: URL? { current.map { root.appendingPathComponent($0.id.uuidString) } }
    var fresh: Bool {
        let age = Date().timeIntervalSince1970 - stamp
        return latest != nil && age >= 0 && age < 1.2
    }

    init(root: URL? = nil) {
        self.root =
            root
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tsjy/SceneMaps-v1")
        reloadMaps()
    }
    func reloadMaps() {
        guard !busy else { return }
        let folders =
            (try? FileManager.default.contentsOfDirectory(
                at: self.root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        maps = folders.compactMap { url -> SiteMap? in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("map.json")),
                let m = try? JSONDecoder().decode(SiteMap.self, from: data),
                m.id.uuidString == url.lastPathComponent
            else { return nil }
            return m
        }.sorted { $0.created > $1.created }
        if let current, maps.contains(where: { $0.id == current.id }), cloud != nil { return }
        if let m = maps.first {
            select(m)
        } else if current != nil {
            current = nil
            cloud = nil
            fit = nil
            fitFromCamera = false
            note("当前目录中没有可用的地图。", error: true)
        }
    }
    func select(_ m: SiteMap) {
        guard !busy else { return }
        fit = nil
        fitFromCamera = false
        current = m
        let url = root.appendingPathComponent(m.id.uuidString).appendingPathComponent("cloud.bin")
        if let data = try? Data(contentsOf: url), data.count % 9 == 0, (9...2_160_000).contains(data.count) {
            cloud = data
            note(
                m.single
                    ? (m.photo
                        ? "单张普通照片 · 仅重建照片内可见区域。" : "\(m.jointDepth ? "全景联合估算" : "旧版单帧估算，可用原图重算") · 选择「完整」可查看四周。")
                    : "已加载多机位地图，尚未校核当前工位。"
            )
        } else {
            cloud = nil
            note("地图文件损坏或丢失，请重新建图。", error: true)
        }
    }
    func note(_ text: String, error: Bool = false) {
        status = text
        failed = error
    }

    // Independent, user-initiated USB sampling while gateway/PLC services are off.
    func beginLocal(cameraID: String?, name: String) {
        guard !localOnly, !cameraStarting, !busy, let cameraID, name.localizedCaseInsensitiveContains("insta360")
        else {
            note("请在相机列表选择 Insta360 的 USB 摄像头模式。", error: true)
            return
        }
        cameraStarting = true
        let cam = CameraCaptureService()
        camera = cam
        let token = UUID().uuidString
        cam.onInspectionImage = { [weak self, weak cam] image, time in
            guard let self, let cam, self.camera === cam else { return }
            self.receive(image, at: time, key: token, name: name)
        }
        Task { [weak self] in
            guard let self else { return }
            guard self.camera === cam else { return }
            defer { if self.camera === cam { self.cameraStarting = false } }
            do {
                let devices = try await cam.refreshDevices()
                guard self.camera === cam else { return }
                guard
                    devices.contains(where: {
                        $0.id == cameraID && $0.name.localizedCaseInsensitiveContains("insta360")
                    })
                else {
                    throw SceneError("X5 已断开。请检查 USB 并刷新设备。")
                }
                try await cam.start(deviceID: cameraID, qualityMode: .twoPointSevenK, sceneOnly: true)
                guard self.camera === cam else {
                    cam.stop(notify: false)
                    return
                }
                self.localOnly = true
                self.note("仅采集 X5，等待 2∶1 全景帧。")
                let run = cam.sceneSource
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(10))
                    guard let self, self.camera?.sceneSource == run, !self.fresh else { return }
                    self.stopLocal()
                    self.note("10 秒内没有收到连续的全景帧。请核对 X5 摄像头模式、系统相机权限和 USB 占用。", error: true)
                }
            } catch {
                if self.camera === cam {
                    self.stopLocal()
                    self.note(error.localizedDescription, error: true)
                }
            }
        }
    }
    func stopLocal() {
        if let cam = camera {
            camera = nil
            cam.onInspectionImage = nil
            cam.stop(notify: false)
            localOnly = false
            cameraStarting = false
            clearCamera()
            if !busy { note("已结束独立相机采集。") }
        }
    }
    func clearCamera() {
        latest = nil
        stamp = 0
        sourceKey = ""
        sourceName = ""
        if collecting || liveCheck {
            cancel()
            note("画面已切换或中断，已停止本次取帧。", error: true)
        }
        if fitFromCamera {
            fit = nil
            fitFromCamera = false
            note("相机已切换，需重新校核。")
        }
    }
    func receive(_ image: CGImage, at time: TimeInterval, key: String, name: String) {
        let age = Date().timeIntervalSince1970 - time
        guard (0..<1.2).contains(age), time > stamp else { return }
        guard image.width == 2 * image.height, image.width >= 960 else {
            clearCamera()
            return
        }
        if key != sourceKey && !sourceKey.isEmpty { clearCamera() }
        sourceKey = key
        sourceName = name
        latest = image
        stamp = time
        guard collecting, time - lastSample >= 0.92 else { return }
        pendingFrames.append(image)
        lastSample = time
        note("采集中  \(pendingFrames.count) / 8　保持静态区域重叠，缓慢平移相机。")
        if pendingFrames.count == 8 {
            let frames = pendingFrames
            endCollect()
            start(check: false, input: SceneInputs(files: [], captures: frames), mode: .multiple)
        }
    }
    func collect(_ mode: SceneBuildMode = .single) {
        guard !busy, fresh, let latest else { return }
        if mode == .single {
            start(check: false, input: SceneInputs(files: [], captures: [latest]))
            return
        }
        fit = nil
        fitFromCamera = false
        collecting = true
        pendingFrames = [latest]
        lastSample = stamp
        note("采集中  1 / 8　请保持设备静止，缓慢平移相机。")
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard let self, self.collecting else { return }
                if !self.fresh {
                    self.endCollect()
                    self.note("全景帧中断，请检查连接后重试。", error: true)
                    return
                }
            }
        }
    }
    func checkCurrent() {
        guard !busy, current != nil, fresh, let latest else { return }
        start(check: true, input: SceneInputs(files: [], captures: [latest]))
    }
    private func endCollect() {
        watchdog?.cancel()
        watchdog = nil
        pendingFrames = []
        collecting = false
    }
    func cancel() {
        epoch = UUID()
        endCollect()
        task?.cancel()
        task = nil
        sender?.cancel()
        sender = nil
        sharing = false
        running = false
        liveCheck = false
        fit = nil
        fitFromCamera = false
        note("已取消，原地图已保留。")
    }
    func rebuildCurrent() {
        guard !busy, let current, current.single, !current.photo, let folder else { return }
        let original = folder.appendingPathComponent("reference.jpg")
        guard FileManager.default.isReadableFile(atPath: original.path) else {
            note("未找到保存的全景参考图，原地图已保留。", error: true)
            return
        }
        let suffix = " · 重算"
        let title = current.name.hasSuffix(suffix) ? current.name : String(current.name.prefix(42)) + suffix
        start(check: false, input: SceneInputs(files: [original], captures: [], rebuildName: title))
    }

    func start(check: Bool, input: SceneInputs, mode: SceneBuildMode = .single) {
        guard !busy, !check || (current?.canCheck == true && cloud != nil) else { return }
        let id = UUID()
        let job = root.appendingPathComponent(".work-" + id.uuidString)
        let mapDir = root.appendingPathComponent(id.uuidString)
        let reference = check ? folder : nil
        let label = mapName.trimmingCharacters(in: .whitespacesAndNewlines)
        let title =
            input.rebuildName
            ?? (label.isEmpty ? (input.files.first?.deletingPathExtension().lastPathComponent ?? "X5 现场") : label)
        let created = Date()
        epoch = id
        running = true
        fit = nil
        fitFromCamera = false
        liveCheck = check && !input.imported
        note(check ? "正在校核单帧…" : (mode == .single ? "正在读取一帧画面…" : "正在准备多视角重构…"))
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                try? FileManager.default.removeItem(at: job)
                if epoch == id {
                    running = false
                    liveCheck = false
                    task = nil
                }
            }
            do {
                try await LocalSceneJob.run(in: job, reference: reference, input: input, mode: mode) {
                    [weak self] message in
                    Task { @MainActor [weak self] in
                        guard let self, self.epoch == id, self.running else { return }
                        self.note(message)
                    }
                }
                guard epoch == id, !Task.isCancelled else { return }
                let report = try Data(contentsOf: job.appendingPathComponent("result.json"))
                if check {
                    let r = try JSONDecoder().decode(SceneFit.self, from: report)
                    guard !liveCheck || fresh else { throw SceneError("取帧后视频中断，请重新校核。") }
                    fit = r
                    fitFromCamera = liveCheck
                    let src = input.imported ? "导入素材" : "相机取帧"
                    note(
                        "\(src) · \(created.formatted(date:.omitted,time:.standard))　\(r.hits)/\(r.total) 个留出点偏差小于 0.5°，中位 \(String(format:"%.3f",r.median))°。仅表示图像一致。"
                    )
                } else {
                    let o = try JSONDecoder().decode(LocalSceneJob.Output.self, from: report)
                    let m = SiteMap(
                        id: id, name: String(title.prefix(48)), created: created, imported: input.imported,
                        points: o.points, views: o.views, features: o.features, radius: o.radius,
                        projection: o.projection, method: o.method, heading: o.heading)
                    try JSONEncoder().encode(m).write(to: job.appendingPathComponent("map.json"), options: .atomic)
                    try FileManager.default.moveItem(at: job, to: mapDir)
                    maps.insert(m, at: 0)
                    running = false
                    select(m)
                    mapName = ""
                    if m.single {
                        note("已保存 · \(m.photo ? "普通照片可见区域" : "单张全景") · \(o.points.formatted()) 点。深度由模型估算。")
                    } else {
                        note("地图已保存 · \(o.views) 个视角 · \(o.points.formatted()) 个点，可用单帧校核。")
                    }
                }
            } catch {
                if epoch == id { note(error.localizedDescription, error: true) }
            }
        }
    }
    func share(send: @escaping @MainActor (Data) -> Bool) {
        guard let current, let cloud, !busy else { return }
        let packets = SceneTransfer.packets(
            cloud: cloud, created: current.created, imported: current.imported, single: current.single)
        guard !packets.isEmpty else { return }
        sharing = true
        let id = UUID()
        epoch = id
        sender = Task { [weak self] in
            guard let self else { return }
            for round in 1...2 {
                for (i, packet) in packets.enumerated() {
                    guard !Task.isCancelled, self.epoch == id else { return }
                    guard send(packet) else {
                        sharing = false
                        note("视频通道不可用，已中止发送。", error: true)
                        return
                    }
                    note("发送静态预览  \(i+1) / \(packets.count)　·　第 \(round) 轮")
                    do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                }
            }
            guard self.epoch == id else { return }
            sharing = false
            sender = nil
            note("已尝试发送两轮。请在头显「模型空间」核对接收结果。")
        }
    }
}
