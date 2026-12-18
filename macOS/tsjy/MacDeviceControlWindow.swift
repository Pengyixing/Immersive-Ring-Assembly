import SwiftUI

/// Shared by the workspace and the independent window. These views only dispatch
/// the existing commands; presenting a view never connects or changes permission.
struct MacAssemblerControls: View {
    @Environment(AppModel.self) private var appModel
    var isOfflinePreview = false

    var body: some View {
        MacControlPanel(title: "管片拼装机 · 本机操作") {
            if let assembler = appModel.latestSnapshot.devices.first(where: { $0.id == "assembler" }) {
                let props = assembler.properties ?? [:]
                VStack(spacing: 0) {
                    operationRow(title: "泵站", subtitle: "控制泵站启停", symbol: "drop.circle") {
                        action("启动泵", symbol: "play.fill", command: "startPump", prominent: true)
                        action("停止泵", symbol: "stop.fill", command: "stopPump", isStop: true)
                    }
                    Divider()
                    operationRow(title: "行走", subtitle: "前进、后退与停止", symbol: "arrow.left.arrow.right") {
                        action("后退", symbol: "arrow.left", command: "moveBackward")
                        action("停止行走", symbol: "stop.fill", command: "stopTravel", isStop: true)
                        action("前进", symbol: "arrow.right", command: "moveForward")
                    }
                    Divider()
                    operationRow(title: "旋转", subtitle: "逆时针与顺时针", symbol: "arrow.trianglehead.2.clockwise.rotate.90") {
                        action("逆时针", symbol: "arrow.counterclockwise", command: "rotateCounterclockwise")
                        action("停止旋转", symbol: "stop.fill", command: "stopRotation", isStop: true)
                        action("顺时针", symbol: "arrow.clockwise", command: "rotateClockwise")
                    }
                    Divider().padding(.bottom, 14)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) {
                            Text("使能设置").font(.subheadline.weight(.semibold))
                            Divider().frame(height: 18)
                            enableToggles(props: props)
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            Text("使能设置").font(.subheadline.weight(.semibold))
                            HStack(spacing: 18) { enableToggles(props: props) }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.blue.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                }
                .disabled(isOfflinePreview)
            } else {
                ContentUnavailableView("等待设备数据", systemImage: "antenna.radiowaves.left.and.right")
                    .frame(minHeight: 280)
            }
        }
    }

    private func operationRow<Actions: View>(title: String, subtitle: String, symbol: String,
                                             @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(Color(red: 0.05, green: 0.32, blue: 0.67))
                    .frame(width: 48, height: 56)
                    .background(Color.blue.opacity(0.075), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 7) {
                    Text(title).font(.system(size: 18, weight: .semibold))
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 172, alignment: .leading)
            HStack(spacing: 10, content: actions)
                .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 14)
    }

    private func action(_ title: String, symbol: String, command: String,
                        isStop: Bool = false, prominent: Bool = false) -> some View {
        Button {
            appModel.executeLocalSiteCommand(deviceID: "assembler", action: command)
        } label: {
            VStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 70)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(MacControlActionStyle(isStop: isStop, prominent: prominent))
        .accessibilityIdentifier("assembler.\(command)")
    }

    @ViewBuilder
    private func enableToggles(props: [String: Double]) -> some View {
        Toggle("旋转 / 行走允许", isOn: Binding(
            get: { props["travelEnable"] == 1 },
            set: { appModel.executeLocalSiteCommand(deviceID: "assembler", action: "setParameter",
                                                     parameters: ["travelEnable": $0 ? 1 : 0]) }
        ))
        .accessibilityIdentifier("assembler.travelEnable")
        Toggle("伸缩油缸允许", isOn: Binding(
            get: { props["cylinderEnable"] == 1 },
            set: { appModel.executeLocalSiteCommand(deviceID: "assembler", action: "setParameter",
                                                     parameters: ["cylinderEnable": $0 ? 1 : 0]) }
        ))
        .accessibilityIdentifier("assembler.cylinderEnable")
    }
}

private struct MacControlActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let isStop: Bool
    let prominent: Bool
    private var accent: Color { isStop ? Color(red: 0.79, green: 0.15, blue: 0.20) : .blue }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color.white : accent)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(prominent ? accent : accent.opacity(configuration.isPressed ? 0.16 : 0.065))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(accent.opacity(prominent ? 0 : 0.28), lineWidth: 1)
            }
            .brightness(configuration.isPressed && prominent ? -0.1 : 0)
            .opacity(isEnabled ? 1 : 0.58)
    }
}

struct MacControlPanel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 18, weight: .semibold))
            Divider()
            content
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color(red: 0.83, green: 0.86, blue: 0.91).opacity(0.85), lineWidth: 1)
        }
    }
}

/// Unknown, missing and stale PLC values must not be rendered as healthy feedback.
struct MacPLCFeedbackValue: Equatable {
    enum Tone { case neutral, positive, fault }
    let text: String
    let tone: Tone

    static func resolve(value: Double?, ageMs: Double?, active: String, inactive: String,
                        isFault: Bool = false) -> Self {
        guard let ageMs, ageMs >= 0, ageMs <= 1000, let value, value == 0 || value == 1 else {
            return Self(text: "待确认", tone: .neutral)
        }
        if value == 1 { return Self(text: active, tone: isFault ? .fault : .positive) }
        return Self(text: inactive, tone: isFault ? .positive : .neutral)
    }

    var color: Color {
        switch tone {
        case .neutral: .secondary
        case .positive: .green
        case .fault: .red
        }
    }
}

struct MacAssemblerFeedback: View {
    @Environment(AppModel.self) private var appModel
    private var props: [String: Double] {
        appModel.latestSnapshot.devices.first(where: { $0.id == "assembler" })?.properties ?? [:]
    }
    private var plcIsFresh: Bool { appModel.latestSnapshot.plcReportAgeMs.map { $0 >= 0 && $0 <= 1000 } ?? false }

    var body: some View {
        MacControlPanel(title: "PLC 现场反馈") {
            HStack(spacing: 8) {
                Circle().fill(plcIsFresh ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(plcIsFresh ? "PLC 周期状态有效" : (appModel.latestSnapshot.plcReportAgeMs == nil ? "等待 PLC 首次完整状态" : "PLC 周期状态已超期"))
                    .font(.system(size: 12, weight: .medium))
            }
            VStack(spacing: 0) {
                feedbackRow("拼装机运行", key: "assemblerRunning", active: "运行中", inactive: "未运行")
                Divider()
                feedbackRow("真空箱", key: "vacuumBoxReady", active: "已就绪", inactive: "未就绪")
                Divider()
                feedbackRow("真空故障", key: "vacuumFault", active: "故障", inactive: "无", isFault: true)
                Divider()
                feedbackRow("泵站故障", key: "pumpFault", active: "故障", inactive: "无", isFault: true)
            }
            DisclosureGroup("协议详情") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("PLC 心跳（100）：\(props["heartbeatPLC"].map { String(format: "%.0f", $0) } ?? "—")")
                    Text("101 运行 · 102 真空就绪\n103 真空故障 · 104 泵站故障")
                    Text("网关命令寄存器：\nAN1 / 40015 行走 · AN2 / 40016 旋转")
                    Text("状态有效期 1.0 秒；超期或缺失时显示待确认。")
                }
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            .font(.subheadline)
            .accessibilityIdentifier("control.protocolDetails")
        }
    }

    private func feedbackRow(_ title: String, key: String, active: String, inactive: String,
                             isFault: Bool = false) -> some View {
        let state = MacPLCFeedbackValue.resolve(value: props[key], ageMs: appModel.latestSnapshot.plcReportAgeMs,
                                                active: active, inactive: inactive, isFault: isFault)
        return HStack(spacing: 10) {
            Circle().fill(state.color.opacity(state.tone == .neutral ? 0.4 : 1)).frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(state.text).fontWeight(.medium).foregroundStyle(state.tone == .fault ? Color.red : .primary)
        }
        .font(.system(size: 13)).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

struct MacAssemblerCommandSummary: View {
    @Environment(AppModel.self) private var appModel
    private var props: [String: Double] {
        appModel.latestSnapshot.devices.first(where: { $0.id == "assembler" })?.properties ?? [:]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                command("行走", key: "travelDirectionAN1", formatter: appModel.travelDirectionText)
                Divider().frame(height: 18)
                command("旋转", key: "rotationDirectionAN2", formatter: appModel.rotationDirectionText)
            }
            Text("网关命令值 · 实际方向未确认")
                .font(.caption).foregroundStyle(.secondary)
                .help("网关命令寄存器：AN1 / 40015 行走，AN2 / 40016 旋转；命令值不代表机械实际运动状态。")
        }
    }

    private func command(_ title: String, key: String, formatter: (Int) -> String) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.secondary)
            Text(props[key].map { formatter(Int($0)) } ?? "待确认").fontWeight(.medium)
        }
        .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MacDeviceControlWindow: View {
    static let windowID = "mac-device-control"
    @Environment(AppModel.self) private var appModel
    var isOfflinePreview = false

    private var softwareStopStatusText: String {
        switch appModel.latestSnapshot.softwareStopLatched {
        case true: "软件紧急停止已闭锁"
        case false: "软件急停未闭锁"
        case nil: "软件急停状态待确认"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("设备管控", systemImage: "slider.horizontal.3")
                        .font(.title2.weight(.bold))
                    Text(isOfflinePreview ? "离线界面预览 · 控制已禁用" : "与主窗口共享连接和设备状态")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 5) {
                    Button(role: .destructive) { appModel.sendMockEmergencyStop() } label: {
                        Label("软件紧急停止", systemImage: "stop.circle.fill")
                            .font(.headline).padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(isOfflinePreview)
                    .accessibilityIdentifier("deviceControl.softwareStop")
                    Text("清零全部命令 · 机械停止需现场确认")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .background(.white)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Label(appModel.latestSnapshot.lockState, systemImage: "lock.shield")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("当前实际方向：未确认")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top, spacing: 18) {
                        VStack(spacing: 18) {
                            MacAssemblerControls(isOfflinePreview: isOfflinePreview)
                            DashboardPanel(title: "设备摘要", systemImage: "slider.horizontal.3") {
                                MacAssemblerCommandSummary()
                            }
                        }
                        MacAssemblerFeedback().frame(width: 290)
                    }
                    Text("命令寄存器与共享状态不等于实际运动回读。关闭此窗口仅关闭界面，不执行连接、准许或停止操作。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(24)
            }
            Divider()
            HStack(spacing: 16) {
                Label(softwareStopStatusText, systemImage: "stop.circle")
                    .font(.subheadline)
                    .foregroundStyle(appModel.latestSnapshot.softwareStopLatched == true ? Color.red : Color.secondary)
                Spacer()
                Button("解除软件紧急停止") { appModel.releaseEmergencyStop() }
                    .disabled(isOfflinePreview)
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
            .background(.white)
        }
        .background(Color(red: 0.955, green: 0.966, blue: 0.982))
        .preferredColorScheme(.light)
        .tint(.blue)
        .frame(minWidth: 980, minHeight: 650)
    }
}
