#if DEBUG
import CoreVideo
import SwiftUI

/// An opt-in, bounded simulator fixture. It never discovers or controls devices.
/// Launch with --ui-preview --ui-preview-transition; release builds omit this view.
struct PanoramaTransitionPreview: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Text("原生全景转场离线检查 · 测试图案")
            .padding(32)
            .task {
                guard VisionWorkspaceRuntime.isOfflinePreview, let buffer = Self.testPanorama() else { return }
                PanoramaTransitionPreviewTrace.reset()
                let model = appModel
                // Keep feeding after dismissing the fixture window; stop automatically.
                Task { @MainActor in
                    for sequence in 1...240 {
                        let now = Date().timeIntervalSince1970
                        model.receiveDecodedFrame(.init(sequence: UInt64(sequence), frameTimestamp: now,
                            latency: 0, receiveTimestamp: now, decodeFinishTimestamp: now,
                            size: CGSize(width: 640, height: 320), pixelBuffer: buffer))
                        if sequence % 20 == 0 {
                            PanoramaTransitionPreviewTrace.write("feed=\(sequence) transition=\(model.isPanoramaTransitionActive) displayed=\(model.displayedFrameCount)")
                        }
                        try? await Task.sleep(for: .milliseconds(100))
                        if Task.isCancelled { return }
                    }
                }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                appModel.immersionStyle = .mixed
                appModel.immersiveSpaceState = .inTransition
                if case .opened = await openImmersiveSpace(id: appModel.immersiveSpaceID) {
                    dismissWindow()
                } else {
                    appModel.immersiveSpaceState = .closed
                }
            }
    }

    private static func testPanorama() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 640, 320, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &buffer) == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let data = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<320 {
            for x in 0..<640 {
                let i = y * stride + x * 4
                let line = x % 40 < 2 || y % 40 < 2
                // Neutral video calibration chart. Colored bars verify that the
                // transition tint disappears instead of tinting the live feed.
                let gray = UInt8(45 + y / 4)
                let bars: [(UInt8, UInt8, UInt8)] = [(70, 80, 200), (85, 180, 75), (210, 105, 65), (150, 150, 150)]
                let bar = bars[(x / 160) % bars.count]
                let color = (130..<180).contains(y) ? bar : (gray, gray, gray)
                data[i] = line ? 200 : color.0
                data[i + 1] = line ? 200 : color.1
                data[i + 2] = line ? 200 : color.2
                data[i + 3] = 255
            }
        }
        return buffer
    }
}

@MainActor enum PanoramaTransitionPreviewTrace {
    private static let url = FileManager.default.temporaryDirectory.appendingPathComponent("panorama-transition-preview.log")
    static func reset() { try? Data().write(to: url) }
    static func write(_ message: String) {
        guard CommandLine.arguments.contains("--ui-preview-transition") else { return }
        let line = "\(ProcessInfo.processInfo.systemUptime) \(message)\n"
        guard let bytes = line.data(using: .utf8), let file = try? FileHandle(forWritingTo: url) else { return }
        defer { try? file.close() }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: bytes)
    }
}
#endif
