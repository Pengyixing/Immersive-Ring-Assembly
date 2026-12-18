# XREAL Beam Pro viewer · 0.3.3

[English overview](../README.md) · [中文](#中文) · [Watch the view comparison](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=shared-view)

Beam Pro is the read-only observer in the full-ring prototype. The Vision Pro operator can watch the pin while a second person checks the joint from the same virtual station. Turning the glasses changes only the observer’s view.

Vision Pro shares model poses or a spherical image. Beam renders the model locally and exposes controls for viewing, pairing and consent only. The receiver has no interface for machine commands. The unloaded field trials are documented in [tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0).

## Prepare the Unity project

Use the macOS build helper with Unity **6000.0.85f2**, Android Build Support, the editor's SDK, NDK, OpenJDK, Android build tools 36.0.0, Python 3.11 and a valid editor license. The project target is ARM64 and OpenGL ES 3. The build helper assumes the standard Unity Hub installation on macOS.

1. Obtain the **XREAL Unity SDK 3.1.0** package from [XREAL](https://docs.xreal.com/Getting%20Started%20with%20XREAL%20SDK). Supply the Unity tarball containing `package/package.json`, with package name `com.xreal.xr`. Do not unpack the tarball into Assets.
2. Close Unity for this project, then run the commands below from the repository root. The first import needs access to the Unity package registry unless already cached.
3. The first command stages the tarball and verifies the matching Unity 6 Android lifecycle bridge. The project helper restores **XR Hands → HandVisualizer** and **XR Interaction Toolkit → Starter Assets + Hands Interaction Demo**, which provide the nested XR camera. These local dependencies are ignored by Git.
4. Find the verified APK in `XREAL/交付/BeamSharedView-0.3.3.apk`. The helper does not install or replace any device app.

```sh
cd XREAL
python3 tools/prepare_sdk.py "/path/to/com.xreal.xr.tar.gz"
bash 验证并打包.command
```

To test without building the APK, run the following after staging the SDK.

```sh
python3 tools/build_native.py
python3 tools/unity_task.py test
```

The local interoperability check below uses a temporary identity, loopback sockets and a generated H.264 test frame. It requires the editor, Xcode command-line tools, OpenSSL, Python and FFmpeg.

```sh
bash tests/transport.sh ../visionOS/tsjy-V/BeamTransport.swift
```

## Pair and observe

- Connect Vision Pro and Beam Pro to the same local Wi-Fi. Attach compatible XREAL glasses and launch **拼装同看** from MyGlasses. Keep it in front.
- Select **Beam → 自动搜索** on Vision Pro. Match the six-character device label, compare the two 12-character codes, confirm and allow the session on Beam. The manual address and code path is available when discovery is blocked.
- On later connections choose the paired receiver and allow the session on Beam. Re-pair if an app's stored identity was reset. A development package signed with a different key may not update a prior installation.
- Open the immersive assembly model. Position follows Vision Pro. Turn independently, then press **对齐 Vision Pro** to face the same target again.
- Use **原生 / 广角 / 全览** to compare Native, Wide and Overview framing at 1.0×, 1.2× and 1.4× the scene width at the same depth. **测边界** briefly draws an outer guide and inset marks. The first run defaults to Wide and subsequent sessions remember your choice.

## 中文

[回到中文首页](../README.zh-CN.md) · [观看 24 秒对比](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=shared-view&lang=zh)

Beam Pro 是全环空间管控原型的只读复核端。主操作员在 Vision Pro 中盯住钳头，复核员从同一站位转头查看另一侧拼缝。Beam 按共享姿态在本地渲染模型，或接收球面全景。接收端只提供观察、配对与授权功能，没有设备控制接口。现场空载试验见 [tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0)。

本项目使用 Unity 6000.0.85f2、Android Build Support、编辑器自带的 SDK / NDK / OpenJDK、Android 构建工具 36.0.0 和 Python 3.11。构建脚本按 macOS 上的 Unity Hub 默认路径编写。开发机需有 Unity 授权。接收端包名为 `com.tsjy.beamshared`。

1. 自行从 [XREAL](https://docs.xreal.com/Getting%20Started%20with%20XREAL%20SDK) 获取 3.1.0 的 Unity SDK 压缩包。关闭此工程的 Unity 窗口，在仓库根目录按上方第一组命令运行，用真实文件路径替换示例路径。
2. 脚本会核对厂商包和 Android 桥接文件，恢复相机所需的三个 Unity 示例，构建原生解码器，运行测试并打包。首次导入可能需要下载 Unity 依赖。输出位于 `XREAL/交付/BeamSharedView-0.3.3.apk`，不会自动安装。不同开发签名可能无法覆盖已有应用。
3. 将 Beam Pro 接回眼镜，在 MyGlasses 打开「拼装同看」。两台设备连入同一可互访的 Wi-Fi。在 Vision Pro 选择「Beam → 自动搜索」，核对设备编号和两端的 12 位配对码，在 Beam 允许连接。再次连接可直接选择已配对设备。局域网发现受限时可手动输入。
4. 进入全沉浸拼装或全景场景。两人共享站位、各自转头。要重新看向同一处，在 Beam 屏幕点「对齐 Vision Pro」。「原生 / 广角 / 全览」在同一深度的取景宽度约为 1.0× / 1.2× / 1.4×，可随时切换，首次默认广角，后续记住选择。「测边界」可短时显示应用的输出边界。
