import AppKit
import SwiftUI
import XCTest
@testable import tsjy

/// Optional native render checks, run explicitly with TSJY_CAPTURE_REMOTE_LAYOUT=1.
/// No services are prepared and every device action is disabled in these views.
final class MacRemoteLayoutSnapshotTests: XCTestCase {
    @MainActor
    func testOfflineRemoteLayouts() throws {
        guard ProcessInfo.processInfo.environment["TSJY_CAPTURE_REMOTE_LAYOUT"] == "1" else {
            throw XCTSkip("Opt-in native layout capture")
        }
        for size in [NSSize(width: 1440, height: 900), NSSize(width: 1228, height: 860), NSSize(width: 1040, height: 820)] {
            let model = AppModel(prepareServices: false)
            let view = ContentView(isOfflinePreview: true, previewControlPage: true).environment(model)
            try capture(view, size: size, name: "remote-\(Int(size.width))")
        }
        try capture(MacDeviceControlWindow(isOfflinePreview: true).environment(AppModel(prepareServices: false)),
                    size: NSSize(width: 1080, height: 780), name: "independent-control")
    }

    @MainActor
    private func capture<V: View>(_ view: V, size: NSSize, name: String) throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        XCTAssertEqual(host.bounds.width, size.width, accuracy: 1, "Window must not overflow its requested width")
        if let directory = ProcessInfo.processInfo.environment["TSJY_NATIVE_CAPTURE_DIRECTORY"] {
            let request = URL(fileURLWithPath: directory).appendingPathComponent(name + ".request")
            try String(window.windowNumber).write(to: request, atomically: true, encoding: .utf8)
            let done = URL(fileURLWithPath: directory).appendingPathComponent(name + ".done")
            let deadline = Date().addingTimeInterval(5)
            while !FileManager.default.fileExists(atPath: done.path) && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
        }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        window.close()
    }
}
