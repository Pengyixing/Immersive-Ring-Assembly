import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

struct ARWorkspaceView: View {
    @Environment(\.openWindow) private var openRing
    @Environment(AppModel.self) private var appModel
    var isOfflinePreview = false
    #if AR_FIELD_PREVIEW
    @State private var sequenceMode = true
    #else
    @State private var sequenceMode = false
    #endif
    @State private var shanghaiMode = false
    private var ar: ARWorkspace { appModel.arWorkspace }

    var body: some View {
        let tab = Binding<Int>(
            get: { ar.showField ? (sequenceMode ? 3 : (shanghaiMode ? 1 : 0)) : 2 },
            set: { key in
                ar.endFieldShare()
                sequenceMode = key == 3
                shanghaiMode = key == 1
                ar.showField = key != 2
            })
        VStack(alignment: .leading, spacing: 14) {
            HStack {
            Picker("核验方式", selection: tab) {
                Text("实拍轮廓识别").tag(0)
                Text("连续跟踪").tag(3)
                Text("参考项目图纸核验").tag(1)
                Text("单一端面复定位").tag(2)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 650)
            Spacer()
            Button("盾构隧道 · 掌上拼装") { openRing(id: "siteRing") }
            }
            if !ar.showField {
                planar
            } else if sequenceMode {
                ARSequenceView(work: ar, isOfflinePreview: isOfflinePreview)
            } else if shanghaiMode {
                ARFieldView(work: ar, isOfflinePreview: isOfflinePreview)
            } else {
                ARStructureView(work: ar, isOfflinePreview: isOfflinePreview)
            }
        }
    }
    private var planar: some View {
        VStack(alignment: .leading, spacing: 18) {
            introduction
            inputBar
            stages
            if ar.isDemo {
                Label("合成操作演示 · 画面和位移由程序生成，不是现场识别结果", systemImage: "play.rectangle")
                    .font(.callout.weight(.semibold)).foregroundStyle(.purple)
            }
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    if ar.workflowStep == 0 {
                        drawingReview
                    } else if ar.workflowStep == 1 {
                        manualSetup
                    } else {
                        referenceSetup
                    }
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(ar.candidate != nil ? "候选预览 · 等待你复核" : "现场画面").font(.headline)
                        Spacer()
                        Text(ar.tracking ? "局部跟踪" : "静态检查").font(.caption).foregroundStyle(.secondary)
                    }
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        let live = ar.tracking && ar.review.header?.mode == "live"
                        let stale = live && ar.review.expired(at: ProcessInfo.processInfo.systemUptime)
                        ARPhotoPanel(
                            image: live ? ar.review.image : ar.reference, part: ar.part,
                            transform: stale ? nil : (ar.candidateTransform ?? ar.transform), opacity: ar.opacity,
                            fill: ar.fill,
                            points: live ? [] : ar.pairs.map(\.image), isCandidate: ar.candidate != nil,
                            tap: ar.chooseImagePoint
                        )
                        .id(ar.reference.map(ObjectIdentifier.init))
                        .overlay(alignment: .top) {
                            if stale {
                                Text("画面更新超时，已隐藏虚影").foregroundStyle(.white).padding(8).background(
                                    .black.opacity(0.8), in: Capsule())
                            }
                        }
                    }
                    if ar.reference == nil {
                        Text("先导入照片，或冻结摄像头画面。也可以用合成演示熟悉流程。")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if ar.workflowStep == 1 {
                        Label(
                            ar.pendingModelPoint == nil ? "先选择左侧一个看得清的特征" : "现在点击现场图中的同一个位置",
                            systemImage: "hand.point.up.left"
                        )
                        .font(.callout.weight(.medium)).foregroundStyle(.blue)
                    }
                    if ar.candidate != nil {
                        HStack {
                            Button("确认此对齐") { ar.confirmCandidate() }.buttonStyle(.borderedProminent)
                            Button("不吻合，放弃") { ar.rejectCandidate() }
                        }
                        Text("候选通过了局部纹理检查，仍需核对是否为同一部件；确认后才可共享虚影。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity)
            }
            statusBar
            outputControls
            DisclosureGroup("Vision Pro 将看到的画面") {
                ARRemoteInspectionView(review: ar.review).frame(minHeight: 480)
            }
        }
        .onChange(of: ar.opacity) { _, _ in if !ar.tracking { ar.publishReference() } }
        .onChange(of: ar.fill) { _, _ in if !ar.tracking { ar.publishReference() } }
    }
    private var introduction: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("单一端面需要先建立对应关系").font(.title3.weight(.semibold))
            Text("首次请配对同一平面的可见特征。复定位只适用于新画面和已保存的同一端面。查看长弧板请用「实拍轮廓识别」。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
    private var inputBar: some View {
        HStack {
            Button("导入现场照片", systemImage: "photo.badge.plus") { importPhoto() }
            Button("冻结摄像头画面", systemImage: "camera") { ar.freezeLive() }.disabled(isOfflinePreview)
            Spacer()
            Button("先看操作演示", systemImage: "play.circle") { ar.loadDemo() }
        }.buttonStyle(.bordered)
    }
    private var stages: some View {
        HStack(spacing: 10) {
            ForEach(Array(["核对部件与图纸", "首次配对并学习", "自动复定位"].enumerated()), id: \.offset) { index, title in
                Button {
                    ar.workflowStep = index
                } label: {
                    HStack {
                        Text("\(index+1)").font(.caption.bold()).frame(width: 24, height: 24).background(
                            .blue.opacity(0.12), in: Circle())
                        Text(title).font(.callout.weight(.semibold))
                        Spacer()
                        if ar.workflowStep == index { Image(systemName: "chevron.down") }
                    }.padding(12).background(
                        ar.workflowStep == index ? Color.blue.opacity(0.09) : Color.primary.opacity(0.03),
                        in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain)
            }
        }
    }
    private var identityControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(
                "图纸与现场",
                selection: Binding(
                    get: { ar.confirmedSamePart ? "matched" : (ar.drawingConflict ? "different" : "unknown") },
                    set: { ar.setIdentity($0) })
            ) {
                Text("尚未确认").tag("unknown")
                Text("我已核对，是同一部件").tag("matched")
                Text("外形不同 / 可能改型").tag("different")
            }
            if !ar.confirmedSamePart {
                Text(ar.drawingConflict ? "先取得正确图纸；当前模型不能用于此部件定位。" : "确认需要看到对应结构；仅颜色相近或都是圆弧还不够。")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }
    private var drawingReview: some View {
        VStack(alignment: .leading, spacing: 12) {
            if ar.part == .gripperMount {
                Text("核对连接座俯视端面").font(.headline)
                Text("公开示例未附项目图纸。请使用已核实的项目资料核对连接座。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("只有矩形连接座和中心开口在照片中清晰可见时才能配对。橙色长弧边和两个暗点不足以确认这一端面。")
                    .font(.callout).padding(12).background(
                        .orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            } else {
                Text(ar.part.title).font(.headline)
                ARInspectionCanvas(image: nil, part: ar.part, transform: .identity, modelMode: true).frame(height: 250)
                Text(ar.part.source).font(.caption)
            }
            identityControl
            HStack {
                Spacer()
                Button("已核对，开始首次配对") { ar.workflowStep = 1 }
                    .disabled(!ar.confirmedSamePart || ar.reference == nil).buttonStyle(.borderedProminent)
            }
        }
    }
    private var manualSetup: some View {
        @Bindable var model = ar
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(ar.part.title).font(.headline)
                Spacer()
                Button("回到图纸核对") { ar.workflowStep = 0 }
            }
            projectionControl
            identityControl
            if ar.confirmedSamePart {
                ARInspectionCanvas(
                    image: ar.part == .gripperMount ? drawingImage : nil, part: ar.part, transform: .identity,
                    points: ar.pairs.map(\.model) + (ar.pendingModelPoint.map { [$0] } ?? []), modelMode: true,
                    tap: ar.chooseModelPoint
                )
                .frame(height: 285).clipShape(RoundedRectangle(cornerRadius: 12))
                if ar.part == .gripperMount {
                    Text("点一个能在实物上看清的特征，再点右图同一位置；看不清的可以跳过。")
                        .font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        ForEach(0..<ARDemoFixture.features.count, id: \.self) { i in
                            let point = ARDemoFixture.features[i]
                            let used = ar.pairs.contains { $0.model.distance(to: point) < 0.008 }
                            Button {
                                ar.chooseModelPoint(point)
                            } label: {
                                HStack {
                                    Image(systemName: used ? "checkmark.circle.fill" : "circle")
                                    Text(ARDemoFixture.names[i])
                                    Spacer()
                                }.font(.caption)
                            }.disabled(used || ar.tracking || ar.locating)
                        }
                    }
                }
                HStack {
                    Text("已配对 \(ar.pairs.count) / 至少 6 点").font(.callout.bold())
                    Spacer()
                    Button("撤销一点") { ar.undo() }.disabled(ar.pairs.isEmpty && ar.pendingModelPoint == nil)
                }
                Toggle("这些特征确实位于同一刚性平面", isOn: $model.confirmedPlane)
                Button("用这些特征对齐整个端面") { ar.align() }
                    .buttonStyle(.borderedProminent).disabled(
                        ar.pairs.count < 6 || ar.pendingModelPoint != nil || ar.tracking || ar.locating
                            || !ar.confirmedPlane || ar.sourceProjection != "perspective")
                Text("最后一点独立复核。不同连杆、软管、圆柱上的点不能混作一个平面。")
                    .font(.caption).foregroundStyle(.secondary)
                if ar.transform != nil && !ar.pairs.isEmpty {
                    Divider()
                    TextField("参考名称", text: $model.profileName)
                    Button(ar.isDemo ? "学习演示参考" : "保存已确认参考，以后自动定位") { ar.learnReference() }
                        .disabled(!ar.canLearn).buttonStyle(.borderedProminent)
                }
            } else {
                ContentUnavailableView(
                    "先完成部件核对", systemImage: "doc.text.magnifyingglass",
                    description: Text("当前不能确定该端面就是照片里的可见结构。请在第 1 步查看原图，或点击「先看操作演示」。"))
            }
        }
    }
    private var projectionControl: some View {
        @Bindable var model = ar
        return Picker("画面类型", selection: $model.sourceProjection) {
            Text("尚未确认 / 全景 / 鱼眼").tag("unknown")
            Text("透视照片 / 已去畸变").tag("perspective")
        }
    }
    private var referenceSetup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("用已学习的参考自动复定位").font(.headline)
            if let profile = ar.profile {
                HStack {
                    if let image = ARImages.decode(profile.jpeg) {
                        Image(decorative: image, scale: 1).resizable().scaledToFit().frame(width: 115, height: 115)
                            .background(.black, in: RoundedRectangle(cornerRadius: 8))
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text(profile.name).font(.headline)
                        Text(profile.isDemo ? "合成参考 · 仅供演示" : profile.part.title).font(.caption)
                        Text("\(profile.samples.count) 个纹理区域 · 相近视角").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("导入同一部件的新照片，或冻结新画面。软件先估计图像变换，再检查分散的局部纹理；只有多个区域一致才提出候选。")
                    .font(.callout).foregroundStyle(.secondary)
                projectionControl
                identityControl
                Toggle("画面与参考中可见的是同一刚性端面", isOn: Binding(get: { ar.confirmedPlane }, set: { ar.confirmedPlane = $0 }))
                    .disabled(!ar.confirmedSamePart)
                if profile.isDemo != ar.isDemo { Text("演示和现场参考不能混用，请切换到对应的画面。").foregroundStyle(.orange) }
                if profile.part != ar.part { Text("已保存的参考属于其他端面，请切换端面或导入对应参考。").foregroundStyle(.orange) }
                Button(ar.locating ? "正在寻找并复核…" : "自动复定位") { ar.locateAutomatically() }
                    .buttonStyle(.borderedProminent).disabled(!ar.canRelocate)
                if ar.locating { ProgressView().controlSize(.small) }
                if ar.isDemo && profile.isDemo { Button("移动演示画面，测试再次定位") { ar.moveDemo() }.disabled(ar.locating) }
                HStack {
                    Button("导出参考") { exportProfile() }
                    Button("换一个参考") { importProfile() }
                }
            } else {
                ContentUnavailableView(
                    "还没有学习参考", systemImage: "viewfinder", description: Text("先完成一次部件核对与特征配对，再保存参考；或者导入之前保存的 .arref 文件。")
                )
                HStack {
                    Button("去首次配对") { ar.workflowStep = 1 }
                    Button("导入参考") { importProfile() }
                }
            }
            Text("此功能不从一张机械线稿直接识别任意实物，也不输出三维空间姿态。换部件、换相机或大幅改变视角后，可能需要重新学习。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var statusBar: some View {
        Label(
            ar.message,
            systemImage: ar.locating
                ? "sparkle.magnifyingglass" : ar.transform != nil ? "checkmark.circle" : "info.circle"
        )
        .font(.callout.weight(.medium)).foregroundStyle(ar.transform != nil ? .blue : .primary)
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
    private var outputControls: some View {
        @Bindable var model = ar
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("虚影透明度")
                Slider(value: $model.opacity, in: 0.15...1).frame(width: 135)
                Toggle("半透明填充", isOn: $model.fill)
                Toggle("共享到 Vision Pro", isOn: $model.sharing).disabled(isOfflinePreview)
                Spacer()
                Button("保存对照图与记录") { exportEvidence() }.disabled(!ar.canExport)
            }
            HStack {
                Button(ar.tracking ? "停止局部跟踪" : "跟踪摄像头中的局部特征") { ar.tracking ? ar.stopTracking() : ar.startTracking() }
                    .disabled(!ar.tracking && !ar.canTrack)
                Button("清除当前定位") { ar.resetAlignment() }
                Spacer()
                Text("端面参考叠加 · 未标定 · 不输出毫米误差").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("其他端面与辅助选项") {
                HStack {
                    Picker("端面", selection: $model.part) {
                        ForEach(ARFixedPart.allCases.filter { $0 != .photoStructure }, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                    Toggle("邻近边缘辅助", isOn: $model.snapToEdge)
                }.padding(.top, 8)
            }
        }.font(.callout)
    }
    private var drawingImage: CGImage? { ARSourceImages.images["AR连接座原图"] }
    private func importPhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url { ar.loadPhoto(url) }
    }
    private func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "arref") ?? .data]
        if panel.runModal() == .OK, let url = panel.url { ar.importProfile(url) }
    }
    private func exportProfile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "部件参考.arref"
        if panel.runModal() == .OK, let url = panel.url {
            do { try ar.exportProfile(to: url) } catch { ar.message = error.localizedDescription }
        }
    }
    private func exportEvidence() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "保存到此文件夹"
        if panel.runModal() == .OK, let url = panel.url {
            do { try ar.exportEvidence(to: url.appendingPathComponent("AR检查-" + UUID().uuidString.prefix(8))) } catch {
                ar.message = error.localizedDescription
            }
        }
    }
}

enum ARSourceImages {
    static let images: [String: CGImage] = {
        let context = CIContext()
        var result = [String: CGImage]()
        for name in ["AR举重钳侧视", "AR举重钳俯视", "AR抓取规格", "AR连接座原图"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
                let image = ARImages.load(url, maximum: 1800)
            else { continue }
            // Improve legibility of pale CAD strokes; preserve all source geometry.
            let enhanced = CIImage(cgImage: image).applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: 5, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 5, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 5, w: 0),
                    "inputBiasVector": CIVector(x: -4, y: -4, z: -4, w: 0),
                ])
            result[name] = context.createCGImage(enhanced, from: enhanced.extent) ?? image
        }
        return result
    }()
}

private struct ARPhotoPanel: View {
    var image: CGImage?
    var part: ARFixedPart
    var transform: ARHomography?
    var opacity: Double
    var fill: Bool
    var points: [ARPoint]
    var isCandidate: Bool
    var tap: (ARPoint) -> Void
    @State private var zoom = 1.0
    @State private var center = ARPoint(x: 0.5, y: 0.5)
    @State private var dragStart: ARPoint?
    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                ARInspectionCanvas(
                    image: image, part: part, transform: transform, opacity: opacity, fill: fill, points: points,
                    isCandidate: isCandidate, tap: tap, zoom: zoom, center: center
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12).onChanged { value in
                        if dragStart == nil { dragStart = center }
                        let rect = ARInspectionCanvas.imageRect(
                            in: geometry.size, aspect: image.map { Double($0.width) / Double($0.height) } ?? 1,
                            zoom: zoom)
                        guard let start = dragStart, rect.width > 0, rect.height > 0 else { return }
                        center = ARPoint(
                            x: min(1, max(0, start.x - value.translation.width / rect.width)),
                            y: min(1, max(0, start.y - value.translation.height / rect.height)))
                    }.onEnded { _ in dragStart = nil })
            }.frame(height: 420).clipShape(RoundedRectangle(cornerRadius: 12))
            HStack {
                Image(systemName: "magnifyingglass")
                Slider(value: $zoom, in: 1...5).frame(maxWidth: 150)
                Text(String(format: "%.1f×", zoom)).font(.caption.monospacedDigit())
                Button("适合窗口") {
                    zoom = 1
                    center = ARPoint(x: 0.5, y: 0.5)
                }
                Spacer()
                Text("放大后拖动查看").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
