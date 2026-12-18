import SwiftUI

/// Keep video-rate observations in this leaf. The workbench chrome and navigation
/// do not subscribe to every new preview image or sequence number.
struct WorkspaceVideoPreview<Placeholder: View>: View {
    @Environment(AppModel.self) private var appModel
    private let placeholder: Placeholder

    init(@ViewBuilder placeholder: () -> Placeholder) {
        self.placeholder = placeholder()
    }

    var body: some View {
        Group {
            if let image = appModel.latestFrameImage {
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                    .onAppear { appModel.recordPreviewFrameSubmitted() }
                    .onChange(of: appModel.latestPreviewSequence) { _, _ in
                        appModel.recordPreviewFrameSubmitted()
                    }
            } else {
                placeholder
            }
        }
        // Only the image updates; don't animate live frames during UI changes.
        .transaction { $0.animation = nil }
    }
}

struct WorkspaceVideoStatus: View {
    @Environment(AppModel.self) private var appModel
    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(appModel.latestFrameLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(2)
                Text("窗口预览用于监看 · 实时作业视野以沉浸全景为准")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.58))
            }
            Spacer(minLength: 0)
            if !appModel.isPanoramaEligible && appModel.immersivePanoramaSource == nil {
                Label("等待有效全景输入", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange.opacity(0.9))
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 13)
        .background(.black.opacity(0.1))
    }

}
