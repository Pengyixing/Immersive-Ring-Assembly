# Build and verification

[English overview](README.md) · [中文构建说明](#中文构建说明) · [Viewer setup](XREAL/README.md) · [Project materials](NOTICES.md)

## Before you build

The steps below exercise the full-ring spatial teleoperation prototype offline. The model can also be used for operator rehearsal. Keep it isolated from live equipment. [tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0) documents the unloaded field tests and gateway protocol.

For a video-only demonstration, open [the player](https://pengyixing.github.io/Immersive-Ring-Assembly/) or double-click `docs/index.html` in an extracted archive. The player uses relative URLs. Keep the `media`, `images` and `transcripts` folders beside the HTML file. The transcript links open GitHub.

The three source projects are independent. Use source control or a fresh folder for your own configuration. This snapshot omits signing teams, deployment credentials, the original drawings, the external XREAL SDK and user-specific connection settings. The Apple projects use example bundle IDs. Choose unique IDs and your own development team before testing on your devices.

```sh
git clone https://github.com/Pengyixing/Immersive-Ring-Assembly.git
cd Immersive-Ring-Assembly
```

### 1. Inspect the Mac model offline

The project targets macOS 26.3. The build below was checked on Apple silicon with Xcode 27.0. Select the `tsjy` scheme in [macOS/tsjy.xcodeproj](macOS/tsjy.xcodeproj). In **Product → Scheme → Edit Scheme → Run → Arguments** add `--site-ring`. It starts the standalone workshop without gateway services. Alternatively, build a separate local copy from the repository root.

```sh
xcodebuild -project macOS/tsjy.xcodeproj -scheme tsjy \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/mac CODE_SIGN_IDENTITY=- build
open -n .build/mac/Build/Products/Debug/tsjy.app --args --site-ring
```

Use `--assembly-review` instead for the small demonstration stage and synthetic timing records. `--scene-tool` opens the camera and reconstruction tool. The ring workshop itself has no Python dependency. Optional reconstruction uses [SceneEngine.py](macOS/tsjy/SceneEngine.py), Core ML assets in the Mac target and the versions listed in [requirements-scene.txt](macOS/requirements-scene.txt). The interpreter search order is in [SiteSceneStore.swift](macOS/tsjy/SiteSceneStore.swift). If you use a virtual environment, add its interpreter to that search list locally.

### 2. Enter the visionOS space

The project targets visionOS 26.4. Open [visionOS/tsjy-V.xcodeproj](visionOS/tsjy-V.xcodeproj), keep its local `Packages/RealityKitContent` package beside the project and select the `tsjy-V` scheme. Choose a compatible visionOS simulator or a development device. The simulator supports the floating controls and automatic demonstration. Physical hand tracking and controller feel require hardware.

```sh
xcodebuild -project visionOS/tsjy-V.xcodeproj -scheme tsjy-V \
  -configuration Debug -destination 'generic/platform=visionOS Simulator' \
  -derivedDataPath .build/vision CODE_SIGNING_ALLOWED=NO build-for-testing
```

In the workspace, choose **现场模型 → 全沉浸与投射 → 全沉浸**. Close a running panoramic space first. Start **自动拼装** for the full cycle, or **进入现场** for manual three-axis control. If the controls leave your field of view, use **召回面板**. Select **左台**, **右台** or **封顶** to change stations. Select **自动选位** to restore the demonstration camera.

### 3. Add a second viewer

Follow [XREAL setup](XREAL/README.md). Use a Wi-Fi network that lets the two headsets communicate. The site Mac is optional for offline model viewing. The Android viewer accepts the user's consent for each session. Pairing and a matching model are both required to share the ring model. Beam lets an observer inspect a different joint without changing the operator’s view or issuing a command.

### Shared asset check

The Mac and visionOS copies of `RingSite.usdz` have the same SHA-256 digest. Each `RingProfile.json` binds that digest to the ten-slot profile. The XREAL mesh cache carries the same digest in its header. Regenerate the mobile cache if you author a new mesh. See [convert_site.py](XREAL/tools/convert_site.py) for the USD, mesh and UV assumptions. The full-ring model is a separate asset from the smaller `Assembly.usdz` review stage.

## Verification for the public copy

| Check | Result | Coverage |
| --- | --- | --- |
| macOS | 32 selected tests passed | Session order, handover, contact recovery, review stage, AR fitting and photo fixtures |
| visionOS simulator | 109 tests across 19 suites passed | Assembly timeline, movement, controls and haptics logic, Beam discovery and transitions, local media |
| XREAL | 42 Unity EditMode tests passed | Viewer scene, pose handling, mesh, decoder protocol, field of view and guide geometry |
| Local transport | Passed | TLS handshake, consent, negative pairing test, packet integrity and a matching decoded 1280 × 640 test frame |
| Media | 7 films | 1600 × 900 H.264 with AAC. Desktop browser playback, mobile viewport, language switching and chapter seeks checked on the public site. |

The Apple projects also passed `build-for-testing`. The viewer check compiled the ARM64 native decoder and the Java bridge and exercised Unity in a separate workspace. Re-run the selected suites in Xcode's Test navigator. The Mac set is `RingSessionTests`, `RingHandTests`, `RingContactTests`, `AssemblyReviewTests` and `ARFieldTests`. The visionOS set uses `Ring*`, `Beam*` and `LocalMediaLibraryTests`. The checks are not field measurements. The public builds were not installed over the existing on-device apps.

Run `python3 tools/check_release.py` to check film hashes, bilingual caption timing, local Markdown links and shared mesh identity. With ffprobe installed it also checks durations, codecs and whether the embedded cover matches the player poster. The check does not contact equipment.

## 中文构建说明

[返回中文版](README.zh-CN.md) · [XREAL 准备步骤](XREAL/README.md#中文)

下面的步骤用于离线验证全环空间管控原型，也可用于操作演练。请与在役设备隔离。现场空载试验和网关协议见 [tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0)。

三端可分别构建。只看影片时，解压后打开 `docs/index.html`，保留旁边的 `media`、`images` 和 `transcripts` 文件夹。公开副本使用独立的示例应用标识，未附签名团队、部署密钥、原始图纸或 XREAL 厂商 SDK。真机调试需选用自己的团队及应用标识。

1. **Mac**　工程最低目标为 macOS 26.3。本次用 Apple 芯片 Mac 和 Xcode 27.0 验证。打开 `macOS/tsjy.xcodeproj`，选择 `tsjy`。在「编辑方案 → 运行 → 参数」中加入 `--site-ring` 即可独立打开整环沙盘。上方第一节也提供了终端构建和启动命令。`--assembly-review` 打开带示例时序的演示台，`--scene-tool` 打开相机和重建工具。沙盘不依赖 Python。可选的场景重建依赖见 [requirements-scene.txt](macOS/requirements-scene.txt)，如用独立虚拟环境，需要在本地把解释器路径加入 [SiteSceneStore.swift](macOS/tsjy/SiteSceneStore.swift)。
2. **Vision Pro**　最低目标为 visionOS 26.4。保留 `visionOS/Packages`，打开同级的 `tsjy-V.xcodeproj`，选择 `tsjy-V` 和兼容的模拟器或真机。退出其他全景空间，进入「现场模型 → 全沉浸与投射 → 全沉浸」。选「自动拼装」观看整环，选「进入现场」手动控钳。「召回面板」可找回控件，「自动选位」可恢复演示自动换位。手部追踪和实体手柄手感需要真机。
3. **XREAL**　按[接收端说明](XREAL/README.md#中文)构建。Beam 和头显使用可互访的同一 Wi-Fi，离线模型同看无需现场 Mac。复核员可独立转头，接收端没有控钳入口。更换模型时需同时更新两份 `RingSite.usdz`、模型描述和手机端网格缓存，三端校验值须一致。

公开副本通过了 Mac 32 项选定测试、visionOS 模拟器 109 项测试、Unity 42 项编辑器测试，并通过本机 TLS 握手、授权、错误配对拒绝、数据完整性与 1280 × 640 测试帧解码核对。两份 `RingSite.usdz` 的 SHA-256 一致，两端描述文件和 XREAL 网格缓存头均记录该摘要。测试覆盖模型流程、控制、接触恢复、同看、素材切换和视野调节。此次没有覆盖安装真机，也没有连接在役设备。运行 `python3 tools/check_release.py` 可检查模型一致性、本地文档链接、视频完整性和双语字幕时间轴。安装 ffprobe 后，还会核对时长、编解码格式及内嵌封面与网页封面的一致性。
