import AVKit
import SwiftUI

struct VideoWindow: View {
    @Environment(AppModel.self) private var appModel
    var sourceID: String

    @State private var player: AVPlayer?
    @State private var pinned = false
    @State private var scale = 1.0
    @State private var muted = true

    private var source: ContentSourceItem? {
        appModel.sourceDetails[sourceID] ?? appModel.sources.first(where: { $0.id == sourceID }) ?? appModel.selectedSource
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Image(systemName: "play.rectangle")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(VisionWorkspaceStyle.accentBright)
                    .frame(width: 44, height: 44)
                    .background(VisionWorkspaceStyle.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 4) {
                    Text(source?.name ?? "视频窗口").font(.system(size: 20, weight: .semibold)).lineLimit(1)
                    Text(source.map { $0.group.isEmpty ? "共享视频" : $0.group } ?? "共享视频")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { loadPlayer() } label: {
                    Label("重载", systemImage: "arrow.clockwise").frame(minHeight: 36)
                }
                .buttonStyle(.bordered)
                Toggle(isOn: $muted) {
                    Image(systemName: muted ? "speaker.slash" : "speaker.wave.2").frame(width: 36, height: 36)
                }
                .toggleStyle(.button)
                .accessibilityLabel("静音")
                .onChange(of: muted) { _, value in player?.isMuted = value }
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
                        .accessibilityLabel("视频缩放")
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(.white.opacity(0.035))
            .overlay(alignment: .bottom) {
                Rectangle().fill(VisionWorkspaceStyle.hairline).frame(height: 1)
            }

            ZStack {
                if let player {
                    VideoPlayer(player: player)
                        .scaleEffect(scale)
                } else {
                    VisionWorkspaceEmptyState(symbol: "video.slash", title: "视频暂不可用", detail: "等待有效的共享内容，或使用重载再次打开。")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(VisionWorkspaceStyle.stageGradient)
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
            muted = source?.muted ?? true
            loadPlayer()
        }
        .onChange(of: pinned) { _, value in
            appModel.setWindowPreference(sourceID: sourceID, pinned: value, scale: scale)
        }
        .onChange(of: scale) { _, value in
            appModel.setWindowPreference(sourceID: sourceID, pinned: pinned, scale: value)
        }
        .onDisappear {
            player?.pause()
        }
    }

    private func loadPlayer() {
        guard let source, let url = appModel.sourceURLWithAuth(source) else {
            player = nil
            return
        }
        let next = AVPlayer(url: url)
        next.isMuted = muted
        next.play()
        player = next
    }
}
