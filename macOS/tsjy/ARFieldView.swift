import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ARFieldView: View {
    let work: ARWorkspace
    var isOfflinePreview = false
    @State private var request = UUID()
    @State private var image: CGImage?
    @State private var name = "请选择同一项目的照片"
    @State private var stamp = 0.0
    @State private var mesh: ARGripperMesh?
    @State private var result: ARFieldResult?
    @State private var running = false
    @State private var error = ""
    @State private var layer = ARFieldLayer.observed
    @State private var full = false
    @State private var yaw = 18.0
    @State private var pitch = -15.0
    @State private var exportNotice = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Button("导入照片", systemImage: "photo.badge.plus") { choosePhoto() }
                Button("冻结画面", systemImage: "camera") { freeze() }.disabled(isOfflinePreview)
                Spacer()
                Text(name).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Button("重新核验", systemImage: "arrow.clockwise") { if let image { start(image, name, stamp) } }.disabled(
                    image == nil || running)
            }
            if running {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在找橙色下弧边，并用支承和扣头复核模型位置…")
                }
                .frame(maxWidth: .infinity, minHeight: 250)
            } else if let result, let mesh, let image {
                review(result, mesh, image)
            } else if image == nil && error.isEmpty {
                Label("本页只使用示例 DEMO-RING 图纸。请导入已核对项目和机型的照片。", systemImage: "doc.text.magnifyingglass")
            } else {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit().frame(maxWidth: .infinity).frame(
                        height: 340
                    )
                    .background(.black, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            if !exportNotice.isEmpty {
                Text(exportNotice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let mesh { sourcePanel(mesh) }
        }
        .task(id: request) { await inspect() }
        .onDisappear { work.endFieldShare() }
    }

    private func review(_ r: ARFieldResult, _ mesh: ARGripperMesh, _ photo: CGImage) -> some View {
        let pose = (layer == .second ? r.alternative : nil) ?? r.first
        let card = ARFieldCard(image: photo, result: r, mesh: mesh)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(r.verdict, systemImage: "scope").font(.headline).foregroundStyle(
                    Color(red: 0.71, green: 0.31, blue: 0.04))
                Spacer()
                Picker("图层", selection: $layer) {
                    ForEach(ARFieldLayer.allCases, id: \.rawValue) { choice in
                        if choice != .second || r.alternative != nil { Text(choice.title).tag(choice) }
                    }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 320)
                Toggle("整张", isOn: $full).toggleStyle(.checkbox)
            }
            ARFieldCanvas(image: photo, result: r, mesh: mesh, layer: layer, full: full)
                .frame(height: full ? 520 : 335).clipShape(RoundedRectangle(cornerRadius: 12))
            HStack {
                Text("青线为可见下缘，白圈为 \(r.spots.count) 个孔状暗点。孔位未核实，未参与模型摆放。")
                Spacer()
                Text("\(r.width) × \(r.height) px").monospacedDigit()
            }.font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("局部能否带动整个抓取机构？").font(.headline)
                    Text("试放 \(r.tested) 组位置，\(r.nearCount) 组弧边残差接近最小值。其中 \(r.supportHistogram[3]) 组同时对上左右支承和扣头。")
                    if let d = r.separation {
                        Text(String(format: "切换试放 A 和 B 看虚线。弧边都接近，其他部件中心最多相差 %.0f 像素。", d))
                    }
                }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(layer == .second ? "试放 B" : "试放 A").font(.headline)
                        Spacer()
                        Text(String(format: "弧边误差 %.2f px", pose.rms)).monospacedDigit()
                    }
                    ForEach(0..<3, id: \.self) { n in
                        HStack {
                            Text(["左支承", "右支承", "扣头"][n]).frame(width: 44, alignment: .leading)
                            ProgressView(value: pose.support[n]).tint(pose.support[n] >= 0.55 ? .teal : .orange)
                            Text(String(format: "%.0f%%", 100 * pose.support[n])).monospacedDigit().frame(
                                width: 40, alignment: .trailing)
                        }
                    }
                }.frame(width: 250)
            }.font(.callout).padding(15).background(.white, in: RoundedRectangle(cornerRadius: 12))
            DisclosureGroup("查看判据与暗点坐标") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        "共检出 \(r.measured.count) 列下缘像素。当前试放在座体两侧的 48 个采样位置中，有 \(pose.samples) 个能和实测边缘比较。只用这些位置的竖向误差拟合，支承和扣头另行检查。"
                    )
                    Text("百分比为模型轮廓附近存在同方向边缘的采样比例。每处需要达到 55%，被遮挡和画面外的位置不计命中。此值是试验门槛，不能当作识别概率。")
                    Text("图像左上角为原点，向右为 x，向下为 y。超过 2560 像素的长边先缩放到 2560。")
                    Text(
                        r.spots.enumerated().map { i, p in String(format: "%d  (%.1f, %.1f) px", i + 1, p.x, p.y) }
                            .joined(separator: "       ")
                    ).monospacedDigit()
                }.font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(
                    .vertical, 7)
            }
            HStack {
                Button("保存实测对照图", systemImage: "square.and.arrow.down") { save(card) }
                    .buttonStyle(.borderedProminent)
                Button(work.sharing ? "停止共享" : "共享实测弧边到 Vision Pro") { share(card) }.disabled(isOfflinePreview)
                Spacer()
                Text(isOfflinePreview ? "离线预览 · 摄像头和头显共享已停用" : "仅共享静态特征图，试放虚影留在本机。").font(.caption).foregroundStyle(
                    .secondary)
            }
        }
    }

    private func sourcePanel(_ mesh: ARGripperMesh) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("举重钳总成  ·  DEMO-GRIP").font(.headline)
                Spacer()
                Text("公开示例不含原始图纸").font(.caption)
            }
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading) {
                    ARGripperPreview(mesh: mesh, yaw: yaw, pitch: pitch).frame(height: 200).clipShape(
                        RoundedRectangle(cornerRadius: 10))
                    HStack {
                        Text("旋转")
                        Slider(value: $yaw, in: -90...90)
                        Text("俯仰")
                        Slider(value: $pitch, in: -80...80)
                        Button("复位") {
                            yaw = 18
                            pitch = -15
                        }
                    }.font(.caption)
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 10) {
                    if let drawing = ARSourceImages.images["AR举重钳侧视"] {
                        Image(decorative: drawing, scale: 1).resizable().scaledToFit().frame(maxHeight: 128)
                    }
                    Text("第 83 页列有扣头持重座 DEMO-SEAT、扣头及轭架。橙色显示模型中的座体和支撑条，仅作辨认提示。")
                    Text("从项目整环模型中提取了 14 个重建零件。现场长弧板和双孔的零件图仍待核实。").foregroundStyle(.secondary)
                }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }.font(.callout)
        }.padding(16).background(.white, in: RoundedRectangle(cornerRadius: 12))
    }

    private func choosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url {
            guard let photo = ARImages.load(url, maximum: 2560) else {
                fail("所选照片解码失败。")
                return
            }
            start(photo, url.lastPathComponent, Date().timeIntervalSince1970)
        }
    }
    private func freeze() {
        guard let live = work.latestLive, Date().timeIntervalSince1970 - work.liveTime < 2,
            let photo = ARImages.resize(live, maximum: 2560)
        else {
            exportNotice = "没有新摄像头帧。请在联网模式启动相机，或直接导入照片。"
            return
        }
        start(photo, "冻结的摄像头画面", work.liveTime)
    }
    private func fail(_ text: String) {
        work.endFieldShare()
        image = nil
        name = "未载入"
        result = nil
        running = false
        error = text
        exportNotice = ""
        request = UUID()
    }
    private func start(_ photo: CGImage, _ title: String, _ time: Double) {
        work.endFieldShare()
        result = nil
        layer = .observed
        full = false
        image = photo
        name = title
        stamp = time
        running = true
        error = ""
        exportNotice = ""
        request = UUID()
    }
    private func inspect() async {
        let token = request
        if mesh == nil {
            mesh = try? ARGripperMesh.read(Bundle.main.url(forResource: "ARGripper", withExtension: "json"))
        }
        guard running else { return }
        guard let image else { return }
        do {
            let model = try ARGripperMesh.read(Bundle.main.url(forResource: "ARGripper", withExtension: "json"))
            mesh = model
            let job = Task.detached(priority: .userInitiated) {
                try ARFieldInspection(image).analyze(model)
            }
            let analysis = try await withTaskCancellationHandler(
                operation: { try await job.value }, onCancel: { job.cancel() })
            guard token == request, !Task.isCancelled else { return }
            result = analysis
            running = false
        } catch {
            guard token == request, !Task.isCancelled else { return }
            self.error = error.localizedDescription
            running = false
        }
    }
    private func share(_ card: ARFieldCard) {
        if work.sharing {
            work.endFieldShare()
            exportNotice = ""
            return
        }
        do {
            var copy = card
            copy.shareOnly = true
            try work.shareFieldSnapshot(copy.raster(), result: copy.result, captured: stamp)
            exportNotice = "已准备静态检查图。只有网关与头显连接时才会传送。"
        } catch { exportNotice = error.localizedDescription }
    }
    private func save(_ card: ARFieldCard) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "举重钳实拍核验.png"
        panel.allowedContentTypes = [.png]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try card.save(url)
                exportNotice = "已保存到 " + url.path
            } catch { exportNotice = error.localizedDescription }
        }
    }
}
