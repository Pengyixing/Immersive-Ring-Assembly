import SwiftUI

struct WristMenuView: View {
    static let actionRailItemIDs = ["armControl", "headsetLock", "headsetUnlock", "controlWindow", "livePanorama"]

    @Environment(AppModel.self) private var appModel
    var onSelectSource: (ContentSourceItem) -> Void
    var onOpenControl: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            header
            actionRail
            Divider()
            ScrollView {
                DisclosureGroup("共享内容 · \(appModel.sources.count)") {
                    sourceList.padding(.top, 12)
                }
                .font(.callout)
                .padding(.horizontal, 2)
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 150)
            ToggleImmersiveSpaceButton()
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
        }
        .tint(nil as Color?)
        .padding(22)
        .frame(width: 370, height: 560)
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 30))
        .overlay {
            RoundedRectangle(cornerRadius: 30)
                .strokeBorder(VisionWorkspaceStyle.edgeGradient, lineWidth: 0.8)
                .allowsHitTesting(false)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                VisionBrandMark(compact: true)
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    Text(appModel.authorizationText(at: ProcessInfo.processInfo.systemUptime))
                        .font(.caption)
                        .foregroundStyle(appModel.isSessionArmed ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button {
                appModel.isUIFixed.toggle()
            } label: {
                Image(systemName: appModel.isUIFixed ? "pin.fill" : "pin")
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(appModel.isUIFixed ? "取消固定" : "固定在空间")
        }
    }

    private var actionRail: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    appModel.armControl()
                } label: {
                    Label(appModel.hasSiteGrant ? "已准许" : (appModel.hasControlSession ? "查授权" : "连接网关"),
                          systemImage: "lock.shield")
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.bordered)
                .disabled(appModel.hasSiteGrant || VisionWorkspaceRuntime.isOfflinePreview)
                Button {
                    appModel.setHeadsetLocked(false)
                } label: {
                    Label("解锁", systemImage: "lock.open")
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.bordered)
                .disabled(!appModel.canUnlockHeadset || VisionWorkspaceRuntime.isOfflinePreview)
                .accessibilityLabel("解锁本头显")
            }
            Button(role: .destructive) {
                appModel.setHeadsetLocked(true)
            } label: {
                Label("锁定本头显", systemImage: "lock.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(!appModel.canLockHeadset || VisionWorkspaceRuntime.isOfflinePreview)
            .help("请求撤去远程运动指令，泵保留原状态")
            HStack(spacing: 12) {
                Button(action: onOpenControl) {
                    Label("设备控制", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.bordered)
                Button {
                    appModel.useLivePanoramaFeed()
                } label: {
                    Label("现场全景", systemImage: "pano")
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.bordered)
            }
        }
        .font(.callout.weight(.medium))
    }

    private var sourceList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if appModel.sources.isEmpty {
                Text("等待现场共享内容")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                ForEach(appModel.sources) { source in
                    Button { onSelectSource(source) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: source.type.symbolName)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(source.name).font(.callout.weight(.medium))
                                Text(source.group).font(.caption).foregroundStyle(.secondary)
                                if source.type.isPanoramaScene, let status = appModel.cacheStatusText(for: source.id) {
                                    Text(status).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: source.defaultVisible == true ? "star" : "arrow.up.forward")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }
}

#Preview {
    WristMenuView(onSelectSource: { _ in }, onOpenControl: {})
        .environment(AppModel())
}
