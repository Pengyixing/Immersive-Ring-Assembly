//
//  tsjy_VApp.swift
//  tsjy-V
//
//

import SwiftUI

@main
struct tsjy_VApp: App {
    @State private var projection = RingProjection()
    @State private var palm = RingProjection.palmControl()
    @State private var appModel = AppModel()

    // A debug-only route renders the real control view without discovering devices.
    private var previewControlWindow: Bool {
        #if DEBUG
        VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-control")
        #else
        false
        #endif
    }

    private var initialWindowSize: CGSize {
        #if DEBUG
        if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-minimum") {
            return CGSize(width: previewControlWindow ? 620 : 880, height: previewControlWindow ? 780 : 640)
        }
        #endif
        return CGSize(width: previewControlWindow ? 660 : 1180, height: previewControlWindow ? 780 : 820)
    }

    var body: some Scene {
        @Bindable var model = appModel
        @Bindable var space = projection
        WindowGroup(id: "workspace") {
            Group {
                #if DEBUG
                if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-transition") {
                    PanoramaTransitionPreview()
                } else {
                    mainWindow
                }
                #else
                mainWindow
                #endif
            }
            .environment(appModel)
            .onAppear {projection.workspaceShown = true}
            .onDisappear {projection.workspaceShown = false}
        }
        .defaultSize(width: initialWindowSize.width, height: initialWindowSize.height)
        .windowResizability(.contentMinSize)

        ImmersiveSpace(id: appModel.immersiveSpaceID) {
            ImmersiveView()
                .environment(appModel)
                .onAppear {
                    appModel.immersiveSpaceState = .open
                }
                .onDisappear {
                    appModel.immersiveSpaceState = .closed
                }
        }
        .immersionStyle(selection: $model.immersionStyle, in: .mixed, .full)

        WindowGroup(id: "webViewWindow", for: String.self) { $sourceID in
            WebViewWindow(sourceID: sourceID ?? "")
                .environment(appModel)
        }
        .defaultSize(width: 1000, height: 700)

        WindowGroup(id: "videoWindow", for: String.self) { $sourceID in
            VideoWindow(sourceID: sourceID ?? "")
                .environment(appModel)
        }
        .defaultSize(width: 960, height: 620)

        WindowGroup(id: "assemblyReview", for: String.self) { _ in
            AssemblyReview()
        }
        .windowStyle(.volumetric)
        .defaultSize(width: 0.86, height: 0.78, depth: 0.78, in: .meters)

        WindowGroup(id: "ringSpaceToolbar", for: String.self) { _ in
            RingProjectionDeck(state: projection)
                .environment(appModel)
        }
        .windowStyle(.plain)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)
        .defaultWindowPlacement { _, _ in
            #if DEBUG
            if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-panel") {
                return WindowPlacement()
            }
            #endif
            return WindowPlacement(.utilityPanel)
        }

        ImmersiveSpace(id: "ringProjectionSpace") {
            RingProjectionSpace(state: projection)
        }
        .immersionStyle(selection: $space.style, in: .mixed,.full)
        .upperLimbVisibility(.visible)

        WindowGroup(id: "ringPalmPad", for: String.self) { _ in
            RingFloatingPanel(state:palm)
        }
        .windowStyle(.plain)
        .windowResizability(.contentSize)
        .defaultWindowPlacement { _,context in
            if let volume = context.windows.first(where: {$0.id == "siteRing"}) {
                return WindowPlacement(.trailing(volume))
            }
            return WindowPlacement()
        }

        WindowGroup(id: "siteRing",for:String.self) { _ in
            RingWorkshop(available: appModel.siteReceiver.cloud,palm:palm)
                .onAppear {projection.palmShown = true}
                .onDisappear {projection.palmShown = false}
        }
        .windowStyle(.volumetric)
        .defaultSize(width: 0.91, height: 0.80, depth: 0.74, in: .meters)

        WindowGroup(id: "siteVolume") {
            SceneDiorama(receiver: appModel.siteReceiver, volume: true)
        }
        .windowStyle(.volumetric)
        .defaultSize(width: 0.70, height: 0.68, depth: 0.68, in: .meters)

        WindowGroup(id: "controlWindow") {
            DeviceControlWindow()
                .environment(appModel)
        }
        .defaultSize(width: 660, height: 780)
        .windowResizability(.contentMinSize)
        .defaultWindowPlacement { _, context in
            if let workspace = context.windows.first(where: { $0.id == "workspace" }) {
                return WindowPlacement(.trailing(workspace))
            }
            return WindowPlacement(.utilityPanel)
        }

        WindowGroup(id: "controlDetailsWindow") {
            DeviceControlDetailsWindow()
                .environment(appModel)
        }
        .defaultSize(width: 960, height: 800)
        .windowResizability(.contentMinSize)
        .defaultWindowPlacement { _, context in
            if let workspace = context.windows.first(where: { $0.id == "workspace" }) {
                return WindowPlacement(.leading(workspace))
            }
            return WindowPlacement()
        }
    }

    @ViewBuilder private var mainWindow: some View {
        if previewControlWindow {
            DeviceControlWindow()
        } else {
            #if DEBUG
            if VisionWorkspaceRuntime.isOfflinePreview && CommandLine.arguments.contains("--ui-preview-details") {
                DeviceControlDetailsWindow()
            } else {
                ContentView()
            }
            #else
            ContentView()
            #endif
        }
    }
}
