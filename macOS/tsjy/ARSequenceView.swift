import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class ARSequencePlayer {
    enum Source: Equatable {
        case sample
        case movie(URL)
        case camera
        var title: String {
            switch self {
            case .sample: "七月泥水盾构 · 单张实拍模拟"
            case .movie(let url): url.lastPathComponent
            case .camera: "现场相机 · 二维跟踪"
            }
        }
    }
    private(set) var source = Source.sample
    private(set) var frame: ARSequenceFrame?
    private(set) var running = false
    private(set) var loading = false
    private(set) var ended = false
    private(set) var count = 0
    private(set) var duration = 0.0
    private(set) var error = ""
    private(set) var sharing = false
    private(set) var history: [ARSequenceReading.Status] = []
    private(set) var rows = [String]()
    private var generation = UUID()
    private var task: Task<Void, Never>?
    private var stopAt: Int?
    private var lastShare = -Double.infinity

    func close(_ work: ARWorkspace) {
        generation = UUID()
        task?.cancel()
        task = nil
        running = false
        loading = false
        frame = nil
        sharing = false
        work.endFieldShare()
    }
    func share(_ flag: Bool, _ work: ARWorkspace) {
        sharing = flag && source == .camera
        if !sharing { work.endFieldShare() }
        lastShare = -.infinity
    }
    func toggle(_ work: ARWorkspace) {
        if source == .camera {
            close(work)
            ended = true
        } else if ended || !error.isEmpty {
            start(source, work)
        } else {
            stopAt = nil
            running.toggle()
        }
    }
    func step() {
        guard !ended, !running, source != .camera else { return }
        stopAt = count + 1
        running = true
    }
    func start(_ input: Source, _ work: ARWorkspace, pauseAfter: Int? = nil) {
        close(work)
        let key = generation
        source = input
        count = 0
        history = []
        rows = []
        duration = 0
        error = ""
        ended = false
        running = true
        loading = true
        stopAt = pauseAfter
        let reader = ARSequenceInput()
        task = Task { [weak self] in
            do {
                switch input {
                case .camera:
                    try await self?.live(key, work: work, reader: reader)
                case .movie(let url):
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let seconds = try await reader.open(url)
                    try await self?.file(key, reader: reader, seconds: seconds, sample: false)
                case .sample:
                    try await self?.file(
                        key, reader: reader, seconds: Double(ARSequenceFixture.count) / ARSequenceFixture.fps,
                        sample: true)
                }
            } catch {
                guard let self, self.generation == key else { return }
                self.error = error.localizedDescription
                self.frame = nil
                self.running = false
                self.loading = false
                self.share(false, work)
            }
        }
    }
    private func accept(_ next: ARSequenceFrame) {
        frame = next
        count += 1
        loading = false
        history.append(next.reading.status)
        if history.count > 160 { history.removeFirst() }
        rows.append(next.csv)
        if rows.count > 30000 { rows.removeFirst(1000) }
        if let stopAt, count >= stopAt {
            running = false
            self.stopAt = nil
        }
    }
    private func file(_ key: UUID, reader: ARSequenceInput, seconds: Double, sample: Bool) async throws {
        guard key == generation else { return }
        duration = seconds
        var index = 0
        let rate = sample ? ARSequenceFixture.fps : ARSequenceInput.rate
        while key == generation && Double(index) / rate < seconds {
            try Task.checkCancellation()
            if !running {
                try await Task.sleep(for: .milliseconds(40))
                continue
            }
            let start = ProcessInfo.processInfo.systemUptime
            let next: ARSequenceFrame?
            if sample {
                next = try await reader.sample(index)
            } else {
                next = try await reader.movie(Double(index) / rate)
            }
            guard key == generation else { return }
            // Pausing mid-decode does not advance the image behind the pause button.
            while !running && key == generation { try await Task.sleep(for: .milliseconds(40)) }
            guard key == generation else { return }
            if let next { accept(next) }
            index += 1
            let delay = 1 / rate - (ProcessInfo.processInfo.systemUptime - start)
            if delay > 0 && stopAt == nil { try await Task.sleep(for: .seconds(delay)) }
        }
        guard key == generation else { return }
        guard count > 0 else { throw ARInputError.invalid }
        running = false
        ended = true
        loading = false
    }
    private func live(_ key: UUID, work: ARWorkspace, reader: ARSequenceInput) async throws {
        let epoch = work.cameraEpoch
        var previous = 0.0
        while key == generation {
            try Task.checkCancellation()
            guard epoch == work.cameraEpoch else {
                close(work)
                error = "相机已切换，已撤下轮廓。请重新开始跟踪。"
                return
            }
            let time = work.liveTime
            let now = Date().timeIntervalSince1970
            if let frame, !(0...0.8).contains(now - frame.time) {
                self.frame = nil
                work.endFieldShare()
            }
            guard let image = work.latestLive, time > previous, (0...0.75).contains(now - time) else {
                try await Task.sleep(for: .milliseconds(65))
                continue
            }
            previous = time
            let next = try await reader.camera(image, captured: time, epoch: epoch)
            guard key == generation else { return }
            guard epoch == work.cameraEpoch, (0...0.8).contains(Date().timeIntervalSince1970 - time) else {
                frame = nil
                work.endFieldShare()
                continue
            }
            accept(next)
            if sharing && next.reading.canShare {
                if time - lastShare >= 0.4 {
                    try work.shareSequence(next)
                    lastShare = time
                }
            } else {
                work.endFieldShare()
                lastShare = -.infinity
            }
            try await Task.sleep(for: .milliseconds(85))
        }
    }
    func writeCSV(_ url: URL) throws {
        let timeLabel = source == .camera ? "采集时间_Unix_s" : "视频时间_s"
        let header = ARSequenceFrame.columns.replacingOccurrences(of: "时间_s", with: timeLabel)
        try ("\u{feff}" + header + "\n" + rows.joined(separator: "\n") + "\n").write(
            to: url, atomically: true, encoding: .utf8)
    }
}

struct ARSequenceView: View {
    let work: ARWorkspace
    var isOfflinePreview = false
    @State private var player = ARSequencePlayer()
    @State private var showContours = true
    @State private var showPoints = true
    @State private var exportNotice = ""
    @State private var explanation = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button("七月样例", systemImage: "film") { start(.sample) }
                Button("导入视频", systemImage: "folder") { choose() }
                if isOfflinePreview {
                    Label("离线版", systemImage: "desktopcomputer").font(.caption).foregroundStyle(.secondary)
                        .help("离线版可导入视频和回放样例，不连接相机、PLC 或头显。")
                } else {
                    Button("跟踪相机", systemImage: "camera") { start(.camera) }
                        .disabled(work.latestLive == nil)
                        .help("先在视频监看中确认相机已有画面。")
                }
                Spacer()
                Button("导出记录", systemImage: "square.and.arrow.up") { export() }.disabled(player.rows.isEmpty)
                Button("识别原理", systemImage: "questionmark.circle") { explanation = true }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(player.source.title).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let f = player.frame {
                    Text(f.description).font(.callout).foregroundStyle(.secondary)
                    Text(
                        player.source == .camera
                            ? "第 \(player.count) 帧" : String(format: "%.2f / %.2f s", f.time, player.duration)
                    ).font(.callout.monospacedDigit())
                }
            }
            HStack(alignment: .center, spacing: 13) {
                if let frame = player.frame {
                    ARSequenceCanvas(frame: frame, contours: showContours, points: showPoints)
                        .aspectRatio(Double(frame.image.width) / Double(frame.image.height), contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 490).background(ARStructureColors.dark)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .topLeading) {
                            if player.source == .sample {
                                Text("模拟").font(.caption.bold()).padding(.horizontal, 9).padding(.vertical, 4)
                                    .foregroundStyle(.white).background(.black.opacity(0.7), in: Capsule())
                                    .padding(10)
                            }
                        }
                    ARSequenceSummary(frame: frame).frame(width: 215)
                } else {
                    VStack(spacing: 12) {
                        if !player.error.isEmpty {
                            Label(player.error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        } else if player.source == .camera {
                            Text(player.running ? "等待相机更新，已隐藏叠加" : "相机跟踪已停止")
                        } else {
                            ProgressView()
                            Text("正在建立二维参考…")
                        }
                    }.frame(maxWidth: .infinity, minHeight: 350)
                }
            }
            ARFrameHistory(history: player.history)
            HStack(spacing: 12) {
                Button(
                    controlTitle,
                    systemImage: player.running
                        ? (player.source == .camera ? "stop.fill" : "pause.fill") : "play.fill"
                ) {
                    if player.source == .camera && !player.running { start(.camera) } else { player.toggle(work) }
                }.buttonStyle(.borderedProminent).disabled(player.loading && player.source != .camera)
                if player.source != .camera {
                    Button("下一帧", systemImage: "forward.frame") { player.step() }
                        .disabled(player.ended || player.running || player.frame == nil)
                    Button("从头播放") { start(player.source) }
                } else if !isOfflinePreview {
                    Toggle(
                        "共享至 Vision Pro", isOn: Binding(get: { player.sharing }, set: { player.share($0, work) })
                    ).disabled(!player.running)
                    if player.sharing { Text(work.sharing ? "正在共享" : "等待复核").font(.caption) }
                }
                Spacer()
                Toggle("参考轮廓", isOn: $showContours)
                Toggle("匹配点", isOn: $showPoints)
            }
            if player.source == .sample {
                HStack(spacing: 7) {
                    Text("跳到").foregroundStyle(.secondary)
                    ForEach([10, 19, 24, 33, 36, 37, 53], id: \.self) { n in
                        Button(scene(n)) { start(.sample, pauseAfter: n) }.controlSize(.small)
                    }
                }
            }
            Text("点是本帧匹配到的位置，线是参考轮廓投影。角度只表示画面变化，拟合残差不能代表实机精度。")
                .font(.caption).foregroundStyle(.secondary)
            if !exportNotice.isEmpty { Text(exportNotice).font(.caption).textSelection(.enabled) }
        }
        .sheet(isPresented: $explanation) { guide }
        .onAppear { start(.sample, pauseAfter: 2) }
        .onDisappear { player.close(work) }
    }
    private var controlTitle: String {
        if player.source == .camera { return player.running ? "停止跟踪" : "重新跟踪" }
        if player.ended || !player.error.isEmpty { return "重播" }
        return player.running ? "暂停" : "播放"
    }
    private func start(_ source: ARSequencePlayer.Source, pauseAfter: Int? = nil) {
        exportNotice = ""
        player.start(source, work, pauseAfter: pauseAfter)
    }
    private func scene(_ n: Int) -> String {
        switch n {
        case 10: "左臂遮挡"
        case 19: "弧板推算"
        case 24: "弧板隐藏"
        case 33: "全部丢失"
        case 36: "换位复核"
        case 37: "恢复跟踪"
        default: "弧板错动"
        }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        start(.movie(url))
    }
    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "AR连续跟踪.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try player.writeCSV(url)
            exportNotice = "已保存 \(player.rows.count) 帧到 \(url.lastPathComponent)"
        } catch { exportNotice = error.localizedDescription }
    }
    private var guide: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("局部特征怎样带动整体轮廓").font(.title2.bold())
            section("01   先看到完整结构", "从一帧清晰画面识别两侧橙色斜臂、中央箱体和下弧板。导入视频时重新建参考，不套用七月照片或参考图纸。")
            section("02   每帧回看同一组特征", "在三个上部区域找有纹理的角点。至少两个区域、合计至少七个分散点支持同一种平移、旋转和缩放，才投影上部轮廓。")
            section("03   弧板可以独立移动", "下弧板不参与上部拟合。至少三个分散点跟得上，才画绿线。局部被遮住时最多推算半秒，发现明显错动立即隐藏。")
            section("04   画面不够就撤下", "全部丢失时清除轮廓。重新找到原来的纹理，连续两帧符合要求才恢复。画面角度不能区分手机倾斜和设备回转。")
            Text("七月样例由单张照片模拟。导入视频按每秒最多八帧分析。只共享经复核的相机画面。").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("知道了") { explanation = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(28).frame(width: 520)
    }
    private func section(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
private struct ARFrameHistory: View {
    let history: [ARSequenceReading.Status]
    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(max(history.count, 64))
            for (i, state) in history.enumerated() {
                let rect = CGRect(x: CGFloat(i) * step, y: 0, width: max(1, step - 1), height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(state.shade))
            }
        }.frame(height: 7).background(.secondary.opacity(0.13), in: Capsule()).accessibilityLabel("最近帧的跟踪状态")
    }
}
