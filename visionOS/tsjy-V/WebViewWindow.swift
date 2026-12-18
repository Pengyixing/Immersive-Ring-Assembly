import SwiftUI
import WebKit

struct WebViewWindow: View {
    @Environment(AppModel.self) private var appModel
    var sourceID: String

    @State private var isLoading = true
    @State private var loadError: String?
    @State private var reloadToken = UUID()
    @State private var pinned = false
    @State private var scale = 1.0

    private var source: ContentSourceItem? {
        appModel.sourceDetails[sourceID] ?? appModel.sources.first(where: { $0.id == sourceID }) ?? appModel.selectedSource
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            ZStack {
                WebViewRepresentable(
                    url: source.flatMap { appModel.sourceURLWithAuth($0) },
                    reloadToken: reloadToken,
                    isLoading: $isLoading,
                    loadError: $loadError
                )
                if isLoading {
                    ProgressView("正在加载网页…")
                        .padding(22)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
                if let loadError {
                    Text(loadError)
                        .font(.caption)
                        .padding()
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .scaleEffect(scale)
            .clipped()
        }
        .background(VisionWorkspaceStyle.stageGradient)
        .foregroundStyle(.white)
        .tint(nil as Color?)
        .frame(minWidth: 760, minHeight: 480)
        .onAppear {
            let pref = appModel.windowPreference(sourceID: sourceID)
            pinned = pref.pinned
            scale = pref.scale
        }
        .onChange(of: pinned) { _, value in
            appModel.setWindowPreference(sourceID: sourceID, pinned: value, scale: scale)
        }
        .onChange(of: scale) { _, value in
            appModel.setWindowPreference(sourceID: sourceID, pinned: pinned, scale: value)
        }
    }

    private var titleBar: some View {
        HStack(spacing: 18) {
            Image(systemName: "globe")
                .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(VisionWorkspaceStyle.accentBright)
                    .frame(width: 44, height: 44)
                    .background(VisionWorkspaceStyle.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 4) {
                Text(source?.name ?? "网页窗口").font(.system(size: 20, weight: .semibold)).lineLimit(1)
                Text(source.map { $0.group.isEmpty ? "共享网页" : $0.group } ?? "共享网页")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                loadError = nil
                isLoading = true
                reloadToken = UUID()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise").frame(minHeight: 36)
            }
            .buttonStyle(.bordered)
            Toggle(isOn: $pinned) {
                Image(systemName: pinned ? "pin.fill" : "pin").frame(width: 36, height: 36)
            }
            .toggleStyle(.button)
            .accessibilityLabel("固定窗口偏好")
            VStack(spacing: 2) {
                Text("缩放 \(Int(scale * 100))%")
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                Slider(value: $scale, in: 0.7...1.4)
                    .frame(width: 130)
                    .accessibilityLabel("网页缩放")
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(.white.opacity(0.035))
            .overlay(alignment: .bottom) {
                Rectangle().fill(VisionWorkspaceStyle.hairline).frame(height: 1)
            }
    }

}

private struct WebViewRepresentable: UIViewRepresentable {
    let url: URL?
    let reloadToken: UUID
    @Binding var isLoading: Bool
    @Binding var loadError: String?

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard let url else { return }
        if context.coordinator.currentURL != url.absoluteString || context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.currentURL = url.absoluteString
            context.coordinator.lastReloadToken = reloadToken
            webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: WebViewRepresentable
        var currentURL: String?
        var lastReloadToken: UUID?

        init(parent: WebViewRepresentable) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                parent.isLoading = true
                parent.loadError = nil
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                parent.isLoading = false
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in
                parent.isLoading = false
                parent.loadError = error.localizedDescription
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in
                parent.isLoading = false
                parent.loadError = error.localizedDescription
            }
        }
    }
}
