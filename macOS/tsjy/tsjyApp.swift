import SwiftUI

@main
struct tsjyApp: App {
    private let isOfflinePreview: Bool
    private let sceneTool: Bool
    private let review: Bool
    @State private var appModel: AppModel

    init() {
        #if AR_FIELD_PREVIEW
            let preview = true
        #elseif DEBUG
            let preview =
                ProcessInfo.processInfo.arguments.contains("--ui-preview")
                || ProcessInfo.processInfo.environment["TSJY_UI_PREVIEW"] == "1"
                || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
            let preview = false
        #endif
        // The standalone camera tool opens no gateway, media server, relay or PLC session.
        review = CommandLine.arguments.contains("--assembly-review") || CommandLine.arguments.contains("--site-ring")
        sceneTool = CommandLine.arguments.contains("--scene-tool")
        let demo = sceneTool && CommandLine.arguments.contains("--scene-demo")
        isOfflinePreview = preview || demo || review
        let samples = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("样例地图")
        _appModel = State(
            initialValue: AppModel(
                prepareServices: !preview && !sceneTool && !review,
                sceneMapRoot: demo ? samples : nil))
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if CommandLine.arguments.contains("--site-ring") {
                    RingWorkshop()
                } else if review {
                    AssemblyReview().padding(12).frame(minWidth:850,minHeight:660).background(.black)
                } else if sceneTool {
                    SiteSceneTool(offline: isOfflinePreview)
                } else {
                    ContentView(
                        isOfflinePreview: isOfflinePreview,
                        previewControlPage: isOfflinePreview
                            && ProcessInfo.processInfo.arguments.contains("--ui-preview-control"))
                }
            }
            .environment(appModel)
        }
        .defaultSize(width: review ? 1020 : (sceneTool ? 1160 : 1440), height: review ? 790 : (sceneTool ? 730 : 900))
        .windowResizability(.contentMinSize)

        Window("盾构隧道 · 掌上拼装", id: "siteRing") {
            RingWorkshop(available: appModel.siteScenes.current?.projection == "panorama" ? appModel.siteScenes.cloud : nil)
        }
        .defaultSize(width: 1120, height: 800)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)

        Window("设备管控", id: MacDeviceControlWindow.windowID) {
            MacDeviceControlWindow(isOfflinePreview: isOfflinePreview || sceneTool)
                .environment(appModel)
        }
        .defaultSize(width: 1080, height: 760)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
    }
}
