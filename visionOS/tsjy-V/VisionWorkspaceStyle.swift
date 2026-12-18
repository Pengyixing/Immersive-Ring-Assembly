import SwiftUI

enum VisionWorkspaceStyle {
    static let accent = Color(red: 0.10, green: 0.55, blue: 0.72)
    static let accentBright = Color(red: 0.39, green: 0.82, blue: 0.96)
    static let stageTop = Color(red: 0.075, green: 0.10, blue: 0.12)
    static let stageBottom = Color(red: 0.025, green: 0.04, blue: 0.055)
    static let surfaceFill = Color.white.opacity(0.055)
    static let hairline = Color.white.opacity(0.12)
    static let stageGradient = LinearGradient(colors: [stageTop, stageBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let edgeGradient = LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.06), .white.opacity(0.12)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing)
}

enum VisionWorkspaceRuntime {
    static var isOfflinePreview: Bool {
        let environment = ProcessInfo.processInfo.environment
        return CommandLine.arguments.contains("--ui-preview") ||
            environment["TSJY_UI_PREVIEW"] == "1" ||
            environment["XCTestConfigurationFilePath"] != nil ||
            environment["XCTestBundlePath"] != nil ||
            NSClassFromString("XCTestCase") != nil
    }
}

private struct VisionWorkspaceSurface: ViewModifier {
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(VisionWorkspaceStyle.surfaceFill)
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(LinearGradient(colors: [.white.opacity(0.035), .black.opacity(0.045)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(VisionWorkspaceStyle.edgeGradient, lineWidth: 0.8)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.035), radius: 12, x: 0, y: 6)
    }
}

extension View {
    func visionWorkspaceSurface(cornerRadius: CGFloat = 24) -> some View {
        modifier(VisionWorkspaceSurface(cornerRadius: cornerRadius))
    }
}

struct VisionBrandMark: View {
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 9 : 12) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: compact ? 18 : 23, weight: .medium))
                .foregroundStyle(VisionWorkspaceStyle.accentBright)
                .frame(width: compact ? 36 : 46, height: compact ? 36 : 46)
                .background(VisionWorkspaceStyle.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: compact ? 11 : 14))
                .overlay {
                    RoundedRectangle(cornerRadius: compact ? 11 : 14)
                        .strokeBorder(VisionWorkspaceStyle.accentBright.opacity(0.2), lineWidth: 0.8)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text("TSJY")
                    .font(.system(size: compact ? 16 : 19, weight: .semibold, design: .rounded))
                    .tracking(2)
                if !compact {
                    Text("REMOTE")
                        .font(.system(size: 8, weight: .medium))
                        .tracking(2.5)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("TSJY 远程管控")
    }
}

/// Shared surfaces for the video-first workspace; state and control stay in AppModel.
struct VisionWorkspaceCard<Content: View>: View {
    var title: String
    var symbol: String
    private let content: Content

    init(_ title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(VisionWorkspaceStyle.accentBright)
                    .frame(width: 38, height: 38)
                    .background(VisionWorkspaceStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                Text(title).font(.headline.weight(.semibold))
            }
            content
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .visionWorkspaceSurface()
    }
}

struct VisionWorkspaceEmptyState: View {
    var symbol: String
    var title: String
    var detail: String

    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                RoundedRectangle(cornerRadius: 26)
                    .fill(LinearGradient(colors: [VisionWorkspaceStyle.accent.opacity(0.18), .white.opacity(0.025)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 88, height: 88)
                    .overlay {
                        RoundedRectangle(cornerRadius: 26)
                            .strokeBorder(VisionWorkspaceStyle.edgeGradient, lineWidth: 0.8)
                    }
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(VisionWorkspaceStyle.accentBright.opacity(0.85))
            }
            VStack(spacing: 8) {
                Text(title).font(.title3.weight(.semibold))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
