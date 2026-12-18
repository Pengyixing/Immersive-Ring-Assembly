import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ARStructureView: View {
    let work: ARWorkspace
    var isOfflinePreview = false
    @State private var name = "七月泥水盾构"
    @State private var image: CGImage?
    @State private var july = true
    @State private var referenceOnly = false
    @State private var showingTest = false
    @State private var request = UUID()
    @State private var captured = Date().timeIntervalSince1970
    @State private var busy = true
    @State private var result: ARPhotoStructure?
    @State private var trial: ARStructureTrial.Frames?
    @State private var layer = ARStructureLayer.all
    @State private var opacity = 0.95
    @State private var notice = ""
    @State private var failure = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Button("七月泥水盾构", systemImage: "photo") { loadSample() }
                Button("手机位置参考") {
                    reset()
                    referenceOnly = true
                }
                Divider().frame(height: 20)
                Button("导入照片", systemImage: "photo.badge.plus") { choose() }
                Button("冻结画面", systemImage: "camera") { freeze() }.disabled(isOfflinePreview)
                Spacer()
                if !referenceOnly {
                    Button("重新识别", systemImage: "arrow.clockwise") {
                        if let image { start(image, title: name, example: july, time: captured) }
                    }.disabled(image == nil || busy)
                }
            }
            if referenceOnly {
                priorPhoto
            } else if busy {
                VStack(spacing: 16) {
                    ProgressView()
                    Text("正在核对双臂、中央箱体和上下弧边…").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 300)
            } else if let image, let result {
                if showingTest { experiment } else { inspection(image, result) }
            } else {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: .infinity).frame(height: 405).background(
                            ARStructureColors.dark, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary).font(.callout).textSelection(.enabled) }
        }.task(id: request) { await analyze() }
            .onDisappear { work.endFieldShare() }
    }

    private func inspection(_ image: CGImage, _ r: ARPhotoStructure) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.title3.bold()).lineLimit(1).truncationMode(.middle)
                    Text(july ? "其他项目样例 · 二维轮廓" : "当前画面 · 二维轮廓").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("显示图层", selection: $layer) {
                    ForEach(ARStructureLayer.allCases, id: \.self) { item in
                        if item != .ring || r.upper != nil { Text(item.rawValue).tag(item) }
                    }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 440)
            }
            HStack(alignment: .top, spacing: 15) {
                ARStructureCanvas(image: image, result: r, layer: layer, opacity: opacity)
                    .aspectRatio(Double(r.width) / Double(r.height), contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 565)
                    .background(ARStructureColors.dark).clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 12) {
                    Text("本张照片").font(.headline)
                    if r.upper != nil { legend("上方黄弧", "带管线区域的下缘", .blue) }
                    legend("两侧斜臂", "分别检测各自上下边缘", .teal)
                    legend("中央箱体", "A、B 是两侧外缘与上缘的交点", .gray)
                    legend("下方弧板", "绿色虚线标出推算部分", Color(red: 0.46, green: 0.7, blue: 0.08))
                    Divider()
                    Text(String(format: "箱体中心偏%@约 %.0f px", r.offset < 0 ? "左" : "右", abs(r.offset))).font(
                        .headline.monospacedDigit())
                    Text("相对照片中线。手机取景和透视都会影响这个数值，不能换算成设备回转角。")
                        .fixedSize(horizontal: false, vertical: true).font(.callout).foregroundStyle(.secondary)
                    if july {
                        Button("试一试左旋和遮挡", systemImage: "rotate.left") {
                            work.endFieldShare()
                            notice = ""
                            showingTest = true
                            request = UUID()
                        }.buttonStyle(.borderedProminent)
                    }
                }.frame(width: 195, alignment: .leading).padding(14).background(
                    .white, in: RoundedRectangle(cornerRadius: 12))
            }
            HStack {
                Text("轮廓透明度")
                Slider(value: $opacity, in: 0.1...1).frame(maxWidth: 130).disabled(layer == .original)
                Spacer()
                Button("保存全图轮廓", systemImage: "square.and.arrow.down") { save() }
                Button(work.sharing ? "停止共享" : "共享轮廓到 Vision Pro") { share(image, r) }.disabled(isOfflinePreview)
            }
            Text("实线对应检测到的边缘，虚线为推算边界。未套用参考项目尺寸。" + (isOfflinePreview ? " 离线模式已停用相机和头显共享。" : " 仅共享静态轮廓图。"))
                .font(.callout).foregroundStyle(.secondary)
            DisclosureGroup("查看像素坐标") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        String(
                            format: "A (%.1f, %.1f)     B (%.1f, %.1f)     箱体中心 (%.1f, %.1f)", r.housing[0].x,
                            r.housing[0].y, r.housing[1].x, r.housing[1].y, r.center.x, r.center.y))
                    Text(
                        "图像 \(r.width) × \(r.height) px，左上角为原点。上方弧边检出 \(r.upper?.observations.count ?? 0) 列，下方弧板下缘检出 \(r.shoe.observations.count) 列。"
                    )
                }.monospacedDigit().font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
        }
    }
    private func legend(_ title: String, _ detail: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 5, height: 29)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.bold())
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var experiment: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button("返回识别", systemImage: "chevron.backward") {
                    showingTest = false
                    notice = ""
                    request = UUID()
                }
                Text("同图实验 · 左旋 12°、裁切、遮挡").font(.headline)
                Spacer()
                Button("保存复测图") { save() }.disabled(trial == nil)
            }
            if let trial {
                HStack(spacing: 12) {
                    panel("遮住下半部，预测轮廓", trial, false)
                    panel("揭开遮挡，核对同一条绿线", trial, true)
                }
                let s = trial.stats
                Text(
                    String(
                        format: "估算左旋 %.2f°    ·    下缘 %d 个采样点    ·    平均偏差 %.2f px    ·    最大偏差 %.2f px",
                        s.estimatedLeft, s.visibleSamples, s.mean, s.maximum)
                ).font(.headline.monospacedDigit())
                Text("两幅图都由七月照片生成。程序从遮挡后的双臂和箱体重新找 A、B 两角，并带动原轮廓。误差按已知图像变换计算。12° 是测试设定，现场实际回转角未知。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if !failure.isEmpty {
                Text(failure).foregroundStyle(.orange)
            } else {
                ProgressView("正在遮住弧板并重新寻找箱体…").frame(maxWidth: .infinity, minHeight: 250)
            }
        }
    }
    private func panel(_ label: String, _ trial: ARStructureTrial.Frames, _ reveal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.callout.bold())
            ARTrialCanvas(frames: trial, reveal: reveal)
                .aspectRatio(Double(trial.stats.width) / Double(trial.stats.height), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }
    private var priorPhoto: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("手机局部取景 · 仅作位置参考", systemImage: "viewfinder").font(.headline)
            Text("观察黄色弧板和周围机构的相对位置。画面没有覆盖完整圆环，不把画面中心当作回转中心，也不由这张照片估算左转角度。")
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                still("AR现场参考", "jpg", "手机原照")
            }
        }
    }
    private func still(_ resource: String, _ ext: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.callout.bold())
            if let url = Bundle.main.url(forResource: resource, withExtension: ext),
                let photo = ARImages.load(url, maximum: 2000)
            {
                Image(decorative: photo, scale: 1).resizable().scaledToFit().frame(maxWidth: .infinity).frame(
                    height: 490
                ).background(.black, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func reset() {
        work.endFieldShare()
        request = UUID()
        result = nil
        trial = nil
        image = nil
        showingTest = false
        referenceOnly = false
        busy = false
        failure = ""
        notice = ""
        opacity = 0.95
        layer = .all
    }
    private func start(_ photo: CGImage, title: String, example: Bool, time: Double) {
        reset()
        july = example
        name = title
        captured = time
        image = photo
        busy = true
    }
    private func loadSample() {
        guard let url = Bundle.main.url(forResource: "AR七月泥水盾构", withExtension: "jpg"),
            let photo = ARImages.load(url, maximum: 2560)
        else {
            reset()
            failure = "找不到七月样例。"
            return
        }
        start(photo, title: "七月泥水盾构", example: true, time: Date().timeIntervalSince1970)
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let photo = ARImages.load(url, maximum: 2560) else {
            reset()
            failure = "无法读取照片。"
            return
        }
        start(photo, title: url.lastPathComponent, example: false, time: Date().timeIntervalSince1970)
    }
    private func freeze() {
        guard let live = work.latestLive, Date().timeIntervalSince1970 - work.liveTime < 2,
            let photo = ARImages.resize(live, maximum: 2560)
        else {
            notice = "没有新摄像头帧。请在联网模式启动相机，或导入照片。"
            return
        }
        start(photo, title: "冻结画面", example: false, time: work.liveTime)
    }
    private func analyze() async {
        let token = request
        guard !referenceOnly else { return }
        guard let image else {
            if busy { loadSample() }
            return
        }
        do {
            if showingTest, let result, trial == nil {
                let task = Task.detached(priority: .userInitiated) { try ARStructureTrial.run(image, sample: result) }
                let r = try await withTaskCancellationHandler(
                    operation: { try await task.value }, onCancel: { task.cancel() })
                guard token == request, !Task.isCancelled else { return }
                trial = r
            } else if busy {
                let task = Task.detached(priority: .userInitiated) { try ARStructureDetector(image).detect() }
                let r = try await withTaskCancellationHandler(
                    operation: { try await task.value }, onCancel: { task.cancel() })
                guard token == request, !Task.isCancelled else { return }
                result = r
                busy = false
            }
        } catch {
            guard token == request, !Task.isCancelled else { return }
            failure = error.localizedDescription
            busy = false
        }
    }
    private func share(_ photo: CGImage, _ r: ARPhotoStructure) {
        if work.sharing {
            work.endFieldShare()
            notice = ""
            return
        }
        do {
            let card = ARStructureReport(image: photo, result: r, title: july ? "七月泥水盾构 · 其他项目样例" : "实拍结构轮廓")
            try work.shareStructure(ARStructureExport.render(card), captured: captured, example: july)
            notice = "已准备静态轮廓。网关与头显连接后可见。"
        } catch { notice = error.localizedDescription }
    }
    private func save() {
        guard let image, let result else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = showingTest ? "左旋遮挡复测.png" : "实拍轮廓识别.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if showingTest, let trial {
                try ARStructureExport.save(ARTrialReport(frames: trial), to: url)
            } else {
                try ARStructureExport.save(
                    ARStructureReport(image: image, result: result, title: july ? "七月泥水盾构" : "实拍结构轮廓"), to: url)
            }
            notice = "已保存到 " + url.path
        } catch { notice = error.localizedDescription }
    }
}
