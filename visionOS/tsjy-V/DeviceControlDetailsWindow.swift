import SwiftUI

/// Full provenance and trial tools stay separate from the always-visible control palette.
struct DeviceControlDetailsWindow: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("evidencePanel.english") private var english = false
    @State private var selectedTab = "safety"
    private let accent = VisionWorkspaceStyle.accent
    private func label(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 16) {
                VisionBrandMark(compact: true)
                Text(label("授权与反馈", "Authorization & feedback"))
                    .font(.title2.weight(.semibold))
                Spacer()
                Button(english ? "中文" : "English") { english.toggle() }
                    .buttonStyle(.bordered)
                Button { openWindow(id: "controlWindow") } label: {
                    Label(label("快捷控制", "Quick controls"), systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
            }
            Picker(label("详情页面", "Detail page"), selection: $selectedTab) {
                Text(label("现场授权", "Authorization")).tag("safety")
                Text(label("回执与试验", "Receipts & trials")).tag("evidence")
            }
            .pickerStyle(.segmented)
            if selectedTab == "safety" { authorizationPage } else { evidencePage }
            Divider()
            HeadsetLockControls(english: english)
        }
        .padding(24)
        .tint(nil as Color?)
        .frame(minWidth: 860, minHeight: 700)
    }

    private var authorizationPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                controlSection(label("现场准许", "Site authorization"), icon: "person.badge.shield.checkmark") {
                    Text(label("由现场 Mac 准许。现场遥控器接管、Mac 收回准许或控制链路中断后，需要现场重新准许。", "The on-site Mac grants control. Handheld takeover, revocation, or control-link loss requires a new site grant."))
                        .foregroundStyle(.secondary)
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        Button { appModel.armControl() } label: {
                            Label(appModel.hasSiteGrant ? label("现场已准许", "Site grant active") :
                                appModel.hasControlSession ? label("查询现场授权", "Check site authorization") : label("连接控制网关", "Connect control gateway"),
                                  systemImage: "lock.shield")
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(appModel.hasSiteGrant || VisionWorkspaceRuntime.isOfflinePreview)
                    }
                }
                controlSection(label("本头显操作锁", "Headset lock"), icon: "lock") {
                    Text(label("现场准许与本头显解锁都有效时，才可提交设备请求。解锁后仍需重新给出动作，不会自动恢复运动。", "Requests require an active site grant and an unlocked headset. Unlocking does not resume motion."))
                    Text(label("锁定时请求 Mac 撤去远程运动指令，泵保留原状态。下方锁定与解锁入口在所有页面保持可见。", "Locking requests the Mac to clear remote motion commands while retaining pump state. Lock controls remain below every page."))
                        .foregroundStyle(.secondary)
                }
                controlSection(label("实时视野", "Live view"), icon: "eye") {
                    Text(label("普通预览和预录全景不构成实时作业视野。进入现场全景后，仍以画面时效与现场准许状态为准。", "A preview or recorded panorama is not live work-view evidence. In live panorama, frame freshness and site authorization still apply."))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var evidencePage: some View {
        ScrollView {
            VStack(spacing: 20) {
                EvidencePanel(english: $english, wide: true)
                assemblerReceiptCard
                assemblerStatusCard
                DisclosureGroup(label("试验工具 · 心跳超时", "Trial tools · heartbeat timeout")) {
                    heartbeatTrial.padding(.top, 16)
                }
                .padding(20)
                .visionWorkspaceSurface(cornerRadius: 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var heartbeatTrial: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            VStack(alignment: .leading, spacing: 16) {
                Text(label("请在租约剩余超过 8 秒时开始。暂停后第 5 至 6 秒提交停止行走请求，查看网关拒绝码。心跳自动恢复，失效租约需在 Mac 重新签发。", "Start with more than 8 s of lease time left. Request a travel stop between seconds 5 and 6 to see the rejection. Heartbeats resume automatically; expired grants require the Mac."))
                    .font(.callout).foregroundStyle(.secondary)
                Button(label("暂停控制心跳 6 s", "Pause control heartbeat for 6 s")) {
                    appModel.pauseControlHeartbeatForTrial()
                }
                .disabled(VisionWorkspaceRuntime.isOfflinePreview || !appModel.isSessionArmed || appModel.heartbeatTrialDeadline != nil || appModel.leaseEvidence.remaining(at: now) <= 8)
                Button(label("提交停止行走请求（40015=0）", "Request travel stop (40015=0)")) {
                    appModel.submitHeartbeatTrialStop()
                }
                .disabled(VisionWorkspaceRuntime.isOfflinePreview || (appModel.heartbeatTrialDeadline.map { now < $0 - 1 || now >= $0 } ?? true))
                if let deadline = appModel.heartbeatTrialDeadline {
                    Text(label("距离恢复心跳", "Heartbeat resumes in") + String(format: " %.1f s", max(0, deadline - now)))
                        .monospacedDigit().foregroundStyle(.orange)
                } else if !appModel.heartbeatTrialStatus.isEmpty {
                    Text(appModel.heartbeatTrialStatus).font(.caption)
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private var assemblerStatusCard: some View {
        controlSection(label("状态详情", "Status details"), icon: "waveform.path") {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                if appModel.plcStatusShadow.isFresh(at: now), let report = appModel.plcStatusShadow.report {
                    LabeledContent(label("PLC 心跳字", "PLC heartbeat word"), value: String(report.heartbeat))
                    LabeledContent(label("真空状态字", "Vacuum status word"), value: "40103=\(report.vacuum)")
                } else {
                    Text(label("等待有效的 PLC 回报", "Awaiting a fresh PLC report")).foregroundStyle(.secondary)
                }
            }
            LabeledContent(label("视频计数", "Video frames"), value: "\(appModel.receivedFrameCount) / \(appModel.decodedFrameCount) / \(appModel.displayedFrameCount)")
            Text(label("接收 / 解码 / 显示", "Received / decoded / displayed"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var assemblerReceiptCard: some View {
        controlSection(label("命令回执", "Command receipt"), icon: "list.bullet.rectangle") {
            LabeledContent(label("最近请求", "Last request"), value: appModel.latestCommandActionText)
            LabeledContent(label("当前阶段", "Request status"), value: appModel.latestCommandPhaseText)
            LabeledContent(label("往返时延", "Round trip"), value: appModel.latestCommandID == nil ? "—" : "\(appModel.latestCommandRoundTripMs) ms")
            Text(appModel.latestCommandDetail).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(label("网关回执不等于机械动作已确认。", "A gateway receipt does not confirm physical motion."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func controlSection<Content: View>(_ title: String, icon: String,
                                               @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(VisionWorkspaceStyle.accentBright)
                    .frame(width: 32, height: 32)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                Text(title).font(.headline.weight(.semibold))
            }
            content()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .visionWorkspaceSurface(cornerRadius: 22)
    }
}
