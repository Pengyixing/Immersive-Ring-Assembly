import SwiftUI

/// Presentation only: every action still goes through the existing AppModel gates.
struct DeviceControlWindow: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("evidencePanel.english") private var english = false
    private func label(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        VStack(spacing: 12) {
            header
            authorization
            ScrollView {
                VStack(spacing: 14) {
                    feedbackStrip
                    controls
                    permits
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            HeadsetLockControls(english: english)
            receiptFooter
        }
        .padding(22)
        .background(alignment: .top) {
            LinearGradient(colors: [VisionWorkspaceStyle.accent.opacity(0.07), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .allowsHitTesting(false)
        }
        .tint(nil as Color?)
        .frame(minWidth: 620, minHeight: 780)
        .alert(label("控制已锁定", "Controls locked"), isPresented: Binding(
            get: { appModel.shouldShowUnlockPrompt },
            set: { if !$0 { appModel.cancelUnlockPrompt() } }
        )) {
            Button(label("查看授权", "View authorization")) {
                openWindow(id: "controlDetailsWindow")
                appModel.confirmUnlockPrompt()
            }
            Button(label("取消", "Cancel"), role: .cancel) { appModel.cancelUnlockPrompt() }
        } message: {
            Text(appModel.authorizationText(at: ProcessInfo.processInfo.systemUptime, english: english))
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(VisionWorkspaceStyle.accentBright)
                .frame(width: 48, height: 48)
                .background(VisionWorkspaceStyle.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 3) {
                Text(label("快捷控制", "Quick controls")).font(.title2.weight(.semibold))
                Text(label("管片拼装机", "Segment erector")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { openWindow(id: "controlDetailsWindow") } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel(label("展开授权与反馈", "Open authorization and feedback"))
            .accessibilityIdentifier("control.details")
            Menu {
                Button(english ? "中文" : "English") { english.toggle() }
                Button(label("返回工作台", "Open workspace")) { openWindow(id: "workspace") }
            } label: {
                Image(systemName: "ellipsis").frame(width: 40, height: 40)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel(label("更多选项", "More options"))
        }
    }

    private var authorization: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            HStack(spacing: 10) {
                Image(systemName: appModel.isSessionArmed ? "lock.open" : "lock.shield")
                    .foregroundStyle(appModel.isSessionArmed ? VisionWorkspaceStyle.accentBright : .orange)
                Text(appModel.authorizationText(at: ProcessInfo.processInfo.systemUptime, english: english))
                    .font(.system(size: 14, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !appModel.hasSiteGrant {
                    Button { appModel.armControl() } label: {
                        Text(appModel.hasControlSession ? label("查授权", "Check grant") : label("连接", "Connect"))
                            .font(.callout.weight(.medium)).frame(minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .disabled(VisionWorkspaceRuntime.isOfflinePreview)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(.black.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityIdentifier("control.authorization")
        }
    }

    private var feedbackStrip: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let visual = appModel.visualEvidence(at: now)
            HStack(spacing: 12) {
                Label(appModel.plcStatusShadow.isFresh(at: now) ? label("PLC 回报有效", "PLC fresh") : label("PLC 待有效回报", "PLC awaiting report"),
                      systemImage: "cpu")
                    .foregroundStyle(appModel.plcStatusShadow.isFresh(at: now) ? Color.secondary : .orange)
                Spacer(minLength: 0)
                Label(visual.hardLost ? label("无实时视野", "No live view") : visual.softDegraded ? label("视野时效待确认", "View age uncertain") : label("视野时效有效", "Live view fresh"),
                      systemImage: "eye")
                    .foregroundStyle(visual.hardLost ? Color.orange : visual.softDegraded ? .orange : .secondary)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 4)
        }
    }

    private var controls: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            VStack(spacing: 10) {
                controlRow(label("泵站", "Pump"), symbol: "engine.combustion") {
                    actionButton(label("启动泵", "Start pump"), icon: "play.fill", id: "startPump") { appModel.startPump() }
                    actionButton(label("停止泵", "Stop pump"), icon: "stop.fill", stopping: true, id: "stopPump") { appModel.stopPump() }
                }
                Divider().padding(.leading, 78)
                controlRow(label("行走", "Travel"), symbol: "arrow.left.arrow.right") {
                    actionButton(label("后退", "Reverse"), icon: "arrow.left", id: "moveBackward") { appModel.moveBackward() }
                    actionButton(label("停止行走", "Stop travel"), icon: "stop.fill", stopping: true, id: "stopTravel") { appModel.stopTravel() }
                    actionButton(label("前进", "Forward"), icon: "arrow.right", id: "moveForward") { appModel.moveForward() }
                }
                Divider().padding(.leading, 78)
                controlRow(label("旋转", "Rotation"), symbol: "arrow.trianglehead.2.clockwise.rotate.90") {
                    actionButton(label("逆时针", "Counterclockwise"), icon: "arrow.counterclockwise", id: "rotateCounterclockwise") { appModel.rotateCounterclockwise() }
                    actionButton(label("停止旋转", "Stop rotation"), icon: "stop.fill", stopping: true, id: "stopRotation") { appModel.stopRotation() }
                    actionButton(label("顺时针", "Clockwise"), icon: "arrow.clockwise", id: "rotateClockwise") { appModel.rotateClockwise() }
                }
            }
            // Stop requests retain the same session authorization as the existing console.
            .disabled(!appModel.isSessionArmed || VisionWorkspaceRuntime.isOfflinePreview)
        }
    }

    private func controlRow<Content: View>(_ title: String, symbol: String,
                                           @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 16) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 21, weight: .light))
                    .foregroundStyle(VisionWorkspaceStyle.accentBright)
                Text(title).font(.system(size: 15, weight: .medium))
            }
            .frame(width: 62)
            HStack(spacing: 16, content: content)
        }
    }

    private func actionButton(_ title: String, icon: String, stopping: Bool = false,
                              id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 21, weight: .medium))
                Text(title).font(.system(size: 15, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 18))
        .tint(stopping ? Color.red.opacity(0.65) : nil)
        .hoverEffect(.highlight)
        .accessibilityIdentifier("control." + id)
    }

    private var permits: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            HStack(spacing: 20) {
                Toggle(label("旋转 / 行走允许", "Travel / rotation enable"), isOn: Binding(
                    get: { appModel.travelEnable }, set: { appModel.setTravelEnable($0) }
                ))
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("control.travelEnable")
                Toggle(label("伸缩油缸允许", "Cylinder enable"), isOn: Binding(
                    get: { appModel.cylinderEnable }, set: { appModel.setCylinderEnable($0) }
                ))
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("control.cylinderEnable")
            }
            .font(.system(size: 15, weight: .medium))
            .toggleStyle(.switch)
            .tint(VisionWorkspaceStyle.accent)
            .padding(12)
            .visionWorkspaceSurface(cornerRadius: 18)
            .disabled(!appModel.isSessionArmed || VisionWorkspaceRuntime.isOfflinePreview)
        }
    }

    private var receiptFooter: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label("实际方向：未确认", "Physical direction: unconfirmed"))
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.orange)
                Text(appModel.latestCommandID == nil ? label("等待命令", "Awaiting command") : appModel.latestCommandPhaseText).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(label("查看详情", "Details")) { openWindow(id: "controlDetailsWindow") }
                .font(.callout).buttonStyle(.borderless)
        }
    }
}

/// The lock is always reachable, including when detail content scrolls.
struct HeadsetLockControls: View {
    @Environment(AppModel.self) private var appModel
    var english = false
    private func label(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            VStack(spacing: 8) {
                HStack(spacing: 16) {
                    Button { appModel.setHeadsetLocked(true) } label: {
                        Label(label("锁定本头显", "Lock headset"), systemImage: "lock.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 42)
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(!appModel.canLockHeadset || VisionWorkspaceRuntime.isOfflinePreview)
                    .accessibilityIdentifier("control.lockHeadset")
                    Button { appModel.setHeadsetLocked(false) } label: {
                        Label(label("解锁本头显", "Unlock headset"), systemImage: "lock.open")
                            .font(.system(size: 16, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: 42)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!appModel.canUnlockHeadset || VisionWorkspaceRuntime.isOfflinePreview)
                    .accessibilityIdentifier("control.unlockHeadset")
                }
                Text(label("锁定清除远程运动请求 · 泵保留原状态", "Lock clears remote motion requests · pump state is retained"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
