import SwiftUI

/// A compact summary for the working view. Full provenance stays in EvidencePanel.
/// Gateway acknowledgement, shared PLC feedback and physical direction remain distinct.
struct EvidenceSummary: View {
    @Environment(AppModel.self) private var model
    var english = false
    var wide = true

    private func label(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let visual = model.visualEvidence(at: now)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: wide ? 4 : 2), spacing: 10) {
                item(label("网关写入", "Gateway write"),
                     model.gatewayWriteShadow.rejection != nil ? label("请求被拒绝", "Rejected") :
                        model.gatewayWriteShadow.lastWrite != nil ? label("已写入请求", "Request written") : label("待命令", "No write yet"),
                     icon: "server.rack", color: model.gatewayWriteShadow.rejection == nil ? .primary : .orange)
                item(label("PLC 共享状态", "Shared PLC status"), plcText(at: now),
                     icon: "cpu", color: model.plcStatusShadow.isFresh(at: now) ? .primary : .orange)
                item(label("实际方向", "Physical direction"), label("未确认", "Unconfirmed"),
                     icon: "arrow.left.arrow.right", color: .orange)
                item(label("画面时效", "Live frame age"), frameText(visual),
                     icon: "clock", color: visual.hardLost ? .red : visual.softDegraded ? .orange : .primary)
            }
        }
    }

    private func plcText(at now: TimeInterval) -> String {
        switch model.plcStatusShadow.claim(at: now) {
        case .awaiting: return label("待回报", "Awaiting report")
        case .stale: return label("状态已超期", "Stale report")
        case .running: return label("共享运行位", "Shared running bit")
        case .word(let value): return label("状态字 \(value)", "Status word \(value)")
        }
    }

    private func frameText(_ visual: VisualFrameEvidence) -> String {
        if visual.hardLost { return label("无有效实时画面", "No valid live view") }
        guard let age = visual.validAge else { return label("未知 · 待校时", "Unknown · clock unaligned") }
        return String(format: "%.0f ms", age)
    }

    private func item(_ title: String, _ value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 34, height: 34)
                .background(color.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(value).font(.callout.weight(.semibold)).foregroundStyle(color).monospacedDigit()
                    .lineLimit(english ? 2 : 1).minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .visionWorkspaceSurface(cornerRadius: 18)
        .accessibilityElement(children: .combine)
    }
}

struct EvidencePanel: View {
    @Environment(AppModel.self) private var model
    @Binding var english: Bool
    let wide: Bool

    private func label(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let visual = model.visualEvidence(at: now)
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                    Text(label("拼装机 · 控制证据", "Erector control evidence"))
                        .font(.title2.bold())
                    Spacer()
                    Button(english ? "中文" : "English") { english.toggle() }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(label("切换到英文", "Switch to Chinese"))
                    }
                    leaseLabel(now)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading),
                                         count: wide ? 4 : 2), alignment: .leading, spacing: 12) {
                    writeCard
                    plcCard(now)
                    card(label("方向证据", "Travel direction"),
                         label(DirectionEvidence.chinese, DirectionEvidence.english),
                         label("40102 为共享位，缺少独立方向传感", "Direction evidence unresolved (shared bit 40102)"),
                         .orange)
                    frameCard(visual)
                }
            }
        }
    }

    private func leaseLabel(_ now: TimeInterval) -> some View {
        let armed = model.leaseEvidence.canOperate(at: now)
        return Label(model.authorizationText(at: now, english: english), systemImage: armed ? "lock.open" : "lock")
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(armed ? Color.green : Color.orange)
    }

    private var writeCard: some View {
        let shadow = model.gatewayWriteShadow
        let description: String
        if let rejection = shadow.rejection {
            description = rejection
        } else if let record = shadow.lastWrite {
            let pair = "\(record.register)=\(record.value)"
            description = record.register == 40015 && record.value == 1
                ? label("已写入前进请求（\(pair)）", "Forward request written (\(pair))")
                : label("已写入请求（\(pair)）", "Request written (\(pair))")
        } else {
            description = label("暂无已确认的指令写入", "No active command write")
        }
        return card(label("网关写入", "Gateway write"), description,
                    label("来源：网关写入回执", "Gateway command record"), shadow.rejection == nil ? .cyan : .orange)
    }

    private func plcCard(_ now: TimeInterval) -> some View {
        let shadow = model.plcStatusShadow
        let description: String
        var source = label("来源：PLC 周期回报", "PLC status report")
        if let report = shadow.report {
            source += String(format: " · %.2f s", report.age(at: now))
        }
        switch shadow.claim(at: now) {
        case .stale: description = label("PLC 状态已超期（>1.0 s）", "PLC status stale (>1.0 s)")
        case .running: description = label("PLC 报告运行（40102=1）", "PLC reports running (40102=1)")
        case .word(let value): description = label("PLC 报告 40102=\(value)", "PLC reports 40102=\(value)")
        case .awaiting: description = label("尚未收到 PLC 状态", "Awaiting PLC status")
        }
        return card(label("PLC 回报", "PLC status"), description, source, shadow.isFresh(at: now) ? .cyan : .orange)
    }

    private func frameCard(_ visual: VisualFrameEvidence) -> some View {
        let description: String
        let source: String
        if let age = visual.validAge {
            let value = String(format: "%.0f ms", age)
            description = label("显示帧龄（AoI）：\(value)", "Frame age (AoI): \(value)")
            if age > 250 {
                source = label("已超时效阈值 250 ms", "Stale > 250 ms")
            } else if visual.seamWarning {
                source = label("拼接缝警示", "Stitch seam warning")
            } else {
                source = label("来源：已对时的显示帧", "Clock-aligned displayed frame")
            }
        } else {
            description = label("显示帧龄未知", "Frame age: unknown")
            source = visual.hardLost ? label("视觉硬断流 · 无有效画面", "Visual hard loss · no live frame")
                : label("采集时刻未对齐 · 软降级", "Capture time unresolved")
        }
        return card(label("画面时效", "Frame freshness"), description, source,
                    visual.hardLost ? .red : visual.softDegraded ? .orange : .cyan)
    }

    private func card(_ title: String, _ statement: String, _ source: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(statement).font(.headline).foregroundStyle(color)
            Text(source).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .visionWorkspaceSurface(cornerRadius: 20)
        .accessibilityElement(children: .combine)
    }
}
