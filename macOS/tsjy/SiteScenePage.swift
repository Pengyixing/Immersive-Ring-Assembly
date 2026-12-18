import AppKit
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

struct SiteSceneTool: View {
    let offline: Bool
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "cube.transparent").font(.system(size: 28, weight: .medium)).foregroundStyle(
                    .blue)
                Text("模型重建").font(.system(size: 26, weight: .bold))
                Spacer()
                Label(offline ? "离线样例" : "X5 直连 Mac", systemImage: offline ? "photo.stack" : "cable.connector")
                    .font(.headline).foregroundStyle(.blue)
                Text("网关与 PLC 未启动").font(.subheadline).foregroundStyle(.secondary)
            }
            SiteScenePage(offline: offline, standalone: true)
        }
        .padding(24)
        .frame(minWidth: 1000, minHeight: 680, maxHeight: .infinity, alignment: .top)
        .background(Color(red: 0.95, green: 0.966, blue: 0.984))
        .preferredColorScheme(.light)
        .task {
            guard !offline else { return }
            await app.refreshCameras()
            if let insta = app.availableCameras.first(where: {
                $0.name.localizedCaseInsensitiveContains("insta360")
            }) {
                app.selectCamera(id: insta.id)
            }
        }
        .onDisappear { app.siteScenes.stopLocal() }
    }
}

struct SiteScenePage: View {
    @Environment(\.openWindow) private var openRing
    let offline: Bool
    var standalone = false
    @Environment(AppModel.self) private var app
    private var store: SiteSceneStore { app.siteScenes }
    @State private var mode = 0
    @State private var confirm = false
    @State private var cut = true
    @State private var section = 0
    @State private var texture = true
    @State private var buildMode: SceneBuildMode = .single
    private var single: Bool { buildMode == .single }
    @State private var viewID = UUID()

    var body: some View {
        @Bindable var model = store
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                if offline && standalone {
                    Label("样例地图", systemImage: "map").font(.headline)
                    Text("可导入一张照片或一段视频。新地图保存在样例目录。").foregroundStyle(.secondary)
                } else {
                    Label(
                        store.localOnly ? "独立采集" : (app.isGatewayRunning ? "复用视频采集" : "USB 全景"),
                        systemImage: "cable.connector"
                    )
                    .font(.headline)
                    if !app.isGatewayRunning && !store.localOnly {
                        Picker(
                            "相机",
                            selection: Binding(
                                get: { app.selectedCameraID ?? "" }, set: { app.selectCamera(id: $0) })
                        ) {
                            Text("选择 Insta360").tag("")
                            ForEach(app.availableCameras) { c in Text(c.name).tag(c.id) }
                        }.labelsHidden().frame(maxWidth: 250).disabled(offline || store.cameraStarting)
                        Button("刷新") { Task { await app.refreshCameras() } }.disabled(
                            offline || store.cameraStarting)
                        Button("仅启动相机") {
                            store.beginLocal(cameraID: app.selectedCameraID, name: app.selectedCameraName)
                            mode = 1
                        }
                        .disabled(offline || store.cameraStarting || store.busy)
                    } else {
                        Text(store.sourceName.isEmpty ? "等待 X5 全景" : store.sourceName).foregroundStyle(.secondary)
                        if store.localOnly { Button("停止采集") { store.stopLocal() } }
                    }
                }
                Spacer()
                Button("掌上拼装") { openRing(id: "siteRing") }
                    .help("打开盾构隧道。可从调整点云配准中选择本次全景地图。")
                if !offline {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        Label(
                            store.fresh ? "\(store.latest?.width ?? 0) × \(store.latest?.height ?? 0)" : "等待相机画面",
                            systemImage: store.fresh ? "video.fill" : "video.slash"
                        )
                        .foregroundStyle(store.fresh ? Color.teal : Color.secondary).font(
                            .callout.monospacedDigit())
                    }
                }
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("工作视图", selection: $mode) {
                        Text("三维场景").tag(0)
                        if !offline { Text("相机").tag(1) }
                        Text("参考原图").tag(2)
                    }.pickerStyle(.segmented).labelsHidden()
                    ZStack {
                        Color(red: 0.045, green: 0.082, blue: 0.123)
                        if mode == 0 {
                            if let cloud = store.cloud, let map = store.current {
                                SiteCloudView(
                                    bytes: cloud, cut: !map.photo && (map.single ? section < 2 : cut),
                                    desk: map.single && !map.photo && section == 0, estimated: map.single,
                                    fit: store.fit, radius: map.radius,
                                    textureFolder: map.single && texture ? store.folder : nil, photo: map.photo,
                                    heading: map.heading ?? 0, inside: map.single && !map.photo && section == 3
                                )
                                .id("\(map.id)-\(section)-\(texture)-\(cut)-\(viewID)-\(store.fit?.median ?? -1)")
                            } else {
                                empty("cube.transparent", "创建第一张现场地图", "固定 X5，取一帧即可建图。也可以导入一张照片。")
                            }
                        } else if mode == 1 {
                            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                                if let frame = store.latest, store.fresh {
                                    Image(decorative: frame, scale: 1).resizable().scaledToFit()
                                } else {
                                    empty("video.slash", "等待 X5 的 2∶1 全景", "将 X5 设为 USB 摄像头，开启全景模式。")
                                }
                            }
                        } else if let url = store.folder,
                            let image = NSImage(contentsOf: url.appendingPathComponent("reference.jpg"))
                        {
                            Image(nsImage: image).resizable().scaledToFit()
                        } else {
                            empty("photo", "暂无参考图", "建图后可查看第一帧全景。")
                        }
                    }.frame(maxWidth: .infinity).frame(
                        minHeight: 355, idealHeight: standalone ? 400 : 355,
                        maxHeight: standalone ? .infinity : 355
                    ).clipShape(RoundedRectangle(cornerRadius: 13))
                    HStack {
                        if mode == 0 {
                            Button("复位视角") { viewID = UUID() }.disabled(store.cloud == nil)
                            if store.current?.single == true && store.current?.photo == false {
                                Picker("剖面", selection: $section) {
                                    Text("沙盘").tag(0)
                                    Text("前半").tag(1)
                                    Text("完整").tag(2)
                                    Text("机位").tag(3)
                                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                            } else if store.current?.single != true {
                                Toggle("前半剖视", isOn: $cut).toggleStyle(.checkbox)
                            }
                            if store.current?.single == true {
                                Toggle("原图纹理", isOn: $texture).toggleStyle(.checkbox)
                            }
                            Spacer()
                            Text(section == 3 ? "相机位置附近 · 拖动环视" : "拖动旋转 · 双指缩放").foregroundStyle(.secondary).font(
                                .caption)
                        } else {
                            Text(mode == 1 ? "本机预览 · 采集当前画面" : "建图参考帧 · 静态历史画面").foregroundStyle(.secondary)
                        }
                    }
                    if let m = store.current {
                        HStack {
                            Text(m.imported ? "导入素材" : "相机建图")
                            Divider()
                            Text(
                                m.single
                                    ? (m.photo ? "普通照片 · 估算" : (m.jointDepth ? "全景联合估算" : "旧版单帧估算"))
                                    : "\(m.views) 个视角"
                            )
                            .foregroundStyle(m.single ? Color.blue : .primary)
                            Divider()
                            Text("\(m.points.formatted()) 点")
                            if !m.single {
                                Divider()
                                Text("\(m.features) 个特征")
                            }
                            Spacer()
                            Text(m.created.formatted(date: .numeric, time: .shortened)).foregroundStyle(.secondary)
                        }.font(.callout.monospacedDigit()).frame(height: 20)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    Label("建立地图", systemImage: "square.3.layers.3d").font(.headline)
                    Picker("建图方法", selection: $buildMode) {
                        Text("固定机位 · 单帧").tag(SceneBuildMode.single)
                        Text("多机位").tag(SceneBuildMode.multiple)
                    }.labelsHidden().pickerStyle(.segmented).disabled(store.busy)
                    TextField("新地图名称（可选）", text: $model.mapName).textFieldStyle(.roundedBorder)
                    if !offline {
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                            Button {
                                store.collect(buildMode)
                                mode = 1
                            } label: {
                                Label(
                                    single ? "用当前帧建图" : "采集 8 帧建图",
                                    systemImage: single ? "camera.fill" : "camera.on.rectangle"
                                ).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent).disabled(!store.fresh || store.busy || offline)
                        }
                    }
                    Button {
                        choose(false)
                    } label: {
                        Label(single ? "导入一张图片或视频" : "导入移动视频或多张照片", systemImage: "square.and.arrow.down").frame(
                            maxWidth: .infinity)
                    }
                    .disabled(store.busy)
                    Text(
                        single ? "相机无需移动。2∶1 全景可重建四周，普通照片仅估算画面内区域。视频取第一帧。" : "仅用于不同位置拍摄的素材。需要移动拍摄的短片或 3 至 12 张全景图。"
                    )
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Divider()
                    HStack {
                        Label("已有地图", systemImage: "shippingbox").font(.headline)
                        Spacer()
                        Button {
                            store.reloadMaps()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.plain).help("刷新地图列表").disabled(store.busy)
                    }
                    Picker(
                        "地图",
                        selection: Binding(
                            get: { store.current?.id },
                            set: { id in
                                if let m = store.maps.first(where: { $0.id == id }) {
                                    store.select(m)
                                    mode = 0
                                }
                            })
                    ) {
                        if store.maps.isEmpty { Text("尚未建图").tag(nil as UUID?) }
                        ForEach(store.maps) { m in
                            Text("\(m.name) · \(m.created.formatted(date:.omitted,time:.standard))").tag(
                                Optional(m.id))
                        }
                    }.labelsHidden().disabled(store.busy || store.maps.isEmpty)
                    if let map = store.current, map.single, !map.photo {
                        Button {
                            store.rebuildCurrent()
                        } label: {
                            Label("用原图重算", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity)
                        }.disabled(store.busy).help("用保存的全景图重新估算深度，另存一张地图，保留原图和原模型。")
                    }
                    if store.current?.canCheck == true {
                        if !offline {
                            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                                Button {
                                    store.checkCurrent()
                                } label: {
                                    Label("用当前帧校核", systemImage: "viewfinder").frame(maxWidth: .infinity)
                                }
                                .disabled(!store.fresh || offline || store.cloud == nil || store.busy)
                            }
                        }
                        Button("导入单帧或视频校核") { choose(true) }.disabled(store.busy || store.cloud == nil)
                    }
                    Divider()
                    if !standalone {
                        Button {
                            confirm = true
                        } label: {
                            Label("发送预览到 Vision Pro", systemImage: "visionpro").frame(maxWidth: .infinity)
                        }
                        .disabled(store.busy || store.cloud == nil || !app.isGatewayRunning || offline)
                    }
                    HStack {
                        if store.current?.single == true {
                            Button("显示 glTF 模型") {
                                if let url = store.folder {
                                    NSWorkspace.shared.activateFileViewerSelecting([
                                        url.appendingPathComponent("scene.gltf")
                                    ])
                                }
                            }.help("与 surface.bin 和 reference.jpg 放在同一目录")
                        }
                        Button("显示 PLY 点云") {
                            if let url = store.folder {
                                NSWorkspace.shared.activateFileViewerSelecting([
                                    url.appendingPathComponent("scene.ply")
                                ])
                            }
                        }.disabled(store.current == nil)
                    }
                    if offline {
                        Divider()
                        Label("查看单帧效果", systemImage: "viewfinder").font(.headline)
                        Text("「固定机位 · 场景 5」只用视频第一帧。试试取消原图纹理，对比表面与点云。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(
                                horizontal: false, vertical: true)
                    }
                }.frame(width: 250, alignment: .leading)
            }
            Divider()
            HStack(alignment: .center, spacing: 10) {
                if store.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: store.failed ? "exclamationmark.triangle.fill" : "info.circle")
                        .foregroundStyle(store.failed ? Color.orange : .blue)
                }
                Text(store.status).font(.callout).textSelection(.enabled).fixedSize(
                    horizontal: false, vertical: true)
                Spacer()
                if store.busy { Button("取消") { store.cancel() } }
            }
            Text(
                store.current?.single == true
                    ? "单帧深度为估算值。遮挡处和物体背面无法恢复，模型仅供观察，不能用来判断机械间隙。" : "相对尺度 · 静态观察。青色球为校核时估计的相机位置。不能据此判断机械间隙。"
            )
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18).background(.white, in: RoundedRectangle(cornerRadius: 16))
        .onChange(of: store.current?.id) { _, _ in
            mode = 0
            texture = true
            cut = true
            section = 0
        }
        .onChange(of: store.fit?.median) { _, value in if value != nil { mode = 0 } }
        .alert("发送静态场景预览？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("发送") { app.shareSiteScene() }
        } message: {
            Text("将把所选地图的抽样彩色点云发送给当前视频通道的所有观看端，包括已连接的中继。不会发送原图和定位特征。")
        }
    }
    private func empty(_ symbol: String, _ title: String, _ hint: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 46, weight: .light)).foregroundStyle(.mint)
            Text(title).font(.title3.bold())
            Text(hint).font(.callout).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
        }.padding().foregroundStyle(.white)
    }
    private func choose(_ check: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .tiff, .heic, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = !check && !single
        panel.message =
            check
            ? "选择一张 2∶1 全景图，或用视频首帧校核。"
            : (single ? "选择一张全景图、普通照片，或一段视频的第一帧。相机无需移动。" : "选择一段移动拍摄的 2∶1 全景视频（取前 30 秒），或 3 至 12 张多机位全景照片。")
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        store.start(check: check, input: SceneInputs(files: urls, captures: []), mode: buildMode)
    }
}

private struct SiteCloudView: NSViewRepresentable {
    let bytes: Data
    let cut: Bool
    let desk: Bool
    let estimated: Bool
    let fit: SceneFit?
    let radius: Double
    let textureFolder: URL?
    let photo: Bool
    let heading: Double
    let inside: Bool
    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.backgroundColor = NSColor(red: 0.045, green: 0.082, blue: 0.123, alpha: 1)
        let scene = SCNScene()
        let node = SCNNode()
        if let textureFolder, let geometry = SiteSurface.geometry(folder: textureFolder, cut: cut, desk: desk) {
            // The texture mesh and anchors retain the camera frame. The preview is already rotated.
            geometry.firstMaterial?.isDoubleSided = photo
            node.eulerAngles.y = CGFloat(heading)
            node.geometry = geometry
        } else {
            var positions = [SCNVector3]()
            var colors = [Float]()
            positions.reserveCapacity(bytes.count / 9)
            colors.reserveCapacity(bytes.count / 9 * 4)
            bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for i in stride(from: 0, to: raw.count, by: 9) {
                    let z = Float(raw.loadUnaligned(fromByteOffset: i + 4, as: Int16.self)) / 30000
                    if cut && z < -0.001 { continue }
                    let x = Float(raw.loadUnaligned(fromByteOffset: i, as: Int16.self)) / 30000
                    let y = Float(raw.loadUnaligned(fromByteOffset: i + 2, as: Int16.self)) / 30000
                    if desk && -y - 0.6 * z >= 0.04 { continue }
                    positions.append(SCNVector3(x, -y, -z))
                    for c in 6...8 { colors.append(pow(Float(raw[i + c]) / 255, 1.85)) }
                    colors.append(1)
                }
            }
            if !positions.isEmpty {
                let color = SCNGeometrySource(
                    data: colors.withUnsafeBytes { Data($0) }, semantic: .color, vectorCount: positions.count,
                    usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0,
                    dataStride: 16)
                let element = SCNGeometryElement(
                    indices: Array(0..<UInt32(positions.count)), primitiveType: .point)
                element.pointSize = 0.0058
                element.minimumPointScreenSpaceRadius = 1.2
                element.maximumPointScreenSpaceRadius = 4
                let geom = SCNGeometry(
                    sources: [SCNGeometrySource(vertices: positions), color], elements: [element])
                let mat = SCNMaterial()
                mat.lightingModel = .constant
                mat.isDoubleSided = true
                geom.materials = [mat]
                node.geometry = geom
            }
        }
        scene.rootNode.addChildNode(node)
        if !inside, let fit, fit.center.count == 3, radius > 0 {
            let dot = SCNSphere(radius: 0.017)
            dot.firstMaterial?.lightingModel = .constant
            dot.firstMaterial?.diffuse.contents = NSColor.cyan
            let pin = SCNNode(geometry: dot)
            let x = fit.center[0] / radius
            let z = fit.center[2] / radius
            pin.position = SCNVector3(
                x * cos(heading) - z * sin(heading), -fit.center[1] / radius, -x * sin(heading) - z * cos(heading))
            scene.rootNode.addChildNode(pin)
        }
        let cam = SCNNode()
        cam.camera = SCNCamera()
        cam.camera?.fieldOfView = 48
        cam.camera?.zNear = 0.01
        var target = SCNVector3(0, cut ? 0.075 : 0, cut || photo ? -0.3 : 0)
        cam.position = SCNVector3(0, photo ? 0 : 0.15, cut || photo ? 1.18 : 2.05)
        if inside {
            // Orbit a tiny distance around the capture center. Keep the model and its gaps visible.
            target = SCNVector3Zero
            cam.position = SCNVector3(0, 0, 0.001)
            cam.camera?.fieldOfView = 78
            cam.camera?.zNear = 0.0005
        } else if estimated {
            // Approximate a fit using a small deterministic sample of the shuffled preview.
            let pitch: Double = photo ? 0 : (desk ? 0.285 : 0.13)
            let si = sin(pitch)
            let co = cos(pitch)
            let cz: Double = cut || photo ? -0.27 : 0
            var sample = [SIMD3<Double>]()
            bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for i in stride(from: 0, to: raw.count, by: 9 * 41) {
                    let x = Double(raw.loadUnaligned(fromByteOffset: i, as: Int16.self)) / 30000
                    let y = -Double(raw.loadUnaligned(fromByteOffset: i + 2, as: Int16.self)) / 30000
                    let z = -Double(raw.loadUnaligned(fromByteOffset: i + 4, as: Int16.self)) / 30000
                    if cut && z > 0.001 { continue }
                    if desk && y + 0.6 * z >= 0.04 { continue }
                    sample.append(SIMD3(x, y * co - (z - cz) * si, y * si + (z - cz) * co))
                }
            }
            if sample.count > 60 {
                let ys = sample.map(\.y).sorted()
                let center = (ys[ys.count / 100] + ys[ys.count * 99 / 100]) / 2 - (desk ? 0.04 : 0)
                let bounds = sample.map {
                    $0.z + max(abs($0.y - center), abs($0.x) / 1.78) / tan(24 * Double.pi / 180)
                }.sorted()
                let distance = max(0.65, bounds[bounds.count * 998 / 1000] * 1.08)
                target = SCNVector3(0, center * co, cz - center * si)
                cam.position = SCNVector3(0, center * co + si * distance, cz - center * si + co * distance)
            }
        }
        cam.look(at: target)
        scene.rootNode.addChildNode(cam)
        view.scene = scene
        view.pointOfView = cam
        view.allowsCameraControl = true
        view.defaultCameraController.target = target
        return view
    }
    func updateNSView(_ view: SCNView, context: Context) {}
}

/// Decode only our own bounded local glTF layout. Coordinates and UVs match the reference photo.
private enum SiteSurface {
    private struct Description: Decodable {
        struct Layout: Decodable {
            let vertices: Int
            let desk: Int?
            let front: Int
            let indices: Int
        }
        let extras: Layout
    }
    static func geometry(folder: URL, cut: Bool, desk: Bool) -> SCNGeometry? {
        guard let json = try? Data(contentsOf: folder.appendingPathComponent("scene.gltf")),
            let layout = try? JSONDecoder().decode(Description.self, from: json).extras,
            (3...600000).contains(layout.vertices),
            (3...3_600_000).contains(layout.indices), layout.indices % 3 == 0,
            (0...layout.indices).contains(layout.front), layout.front % 3 == 0,
            let bytes = try? Data(
                contentsOf: folder.appendingPathComponent("surface.bin"), options: .mappedIfSafe),
            bytes.count == layout.vertices * 20 + layout.indices * 4,
            let texture = NSImage(contentsOf: folder.appendingPathComponent("reference.jpg"))
        else { return nil }
        let start = layout.vertices * 20
        let count = desk ? (layout.desk ?? layout.front) : (cut ? layout.front : layout.indices)
        guard count > 0, count <= layout.indices, count % 3 == 0 else { return nil }
        let faces = bytes.subdata(in: start..<(start + count * 4))
        let valid = faces.withUnsafeBytes { ptr in
            ptr.bindMemory(to: UInt32.self).allSatisfy { $0 < UInt32(layout.vertices) }
        }
        guard valid else { return nil }
        let position = SCNGeometrySource(
            data: bytes, semantic: .vertex, vectorCount: layout.vertices, usesFloatComponents: true,
            componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let uv = SCNGeometrySource(
            data: bytes, semantic: .texcoord, vectorCount: layout.vertices, usesFloatComponents: true,
            componentsPerVector: 2, bytesPerComponent: 4, dataOffset: layout.vertices * 12, dataStride: 8)
        let surface = SCNGeometryElement(
            data: faces, primitiveType: .triangles, primitiveCount: count / 3, bytesPerIndex: 4)
        let geo = SCNGeometry(sources: [position, uv], elements: [surface])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.diffuse.contents = texture
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 4
        geo.materials = [material]
        return geo
    }
}
