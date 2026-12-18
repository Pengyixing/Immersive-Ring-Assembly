import SwiftUI

/// An honest empty state; no fictional machinery is bundled as the project model.
/// A later model package supplies the actual geometry in a separate volume.
struct ModelDisplayPlaceholder: View {
    var compact = false

    var body: some View {
        VStack(spacing: compact ? 12 : 24) {
            ZStack {
                Ellipse()
                    .fill(RadialGradient(colors: [VisionWorkspaceStyle.accent.opacity(0.20), .clear],
                                         center: .center, startRadius: 4, endRadius: compact ? 120 : 190))
                    .frame(width: compact ? 240 : 380, height: compact ? 70 : 110)
                    .offset(y: compact ? 42 : 65)
                Ellipse().stroke(VisionWorkspaceStyle.accentBright.opacity(0.18), lineWidth: 0.8)
                    .frame(width: compact ? 195 : 300, height: compact ? 48 : 72)
                    .offset(y: compact ? 38 : 62)
                Image(systemName: "cube.transparent")
                    .font(.system(size: compact ? 66 : 110, weight: .ultraLight))
                    .foregroundStyle(LinearGradient(colors: [VisionWorkspaceStyle.accentBright, .white.opacity(0.45)],
                                                    startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .frame(height: compact ? 110 : 180)
            VStack(spacing: 8) {
                Text(compact ? "模型展示空间" : "等待实际设备模型")
                    .font(.system(size: compact ? 19 : 25, weight: .medium))
                Text(compact ? "尚未载入模型" : "模型接入后，可在这里查看拼装结构与部件。")
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(compact ? 12 : 32)
        .accessibilityElement(children: .combine)
    }
}
