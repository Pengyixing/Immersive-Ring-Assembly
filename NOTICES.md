# Project materials and third-party notices

[English](README.md) · [中文](README.zh-CN.md)

## Public demonstration materials

- The films show an offline spatial teleoperation prototype. The simulated assembly uses Mac recordings, visionOS simulator footage, replayed hand inputs and Unity receiver views. At [01∶31](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=91), the XREAL head turn is a Unity preview. The inset is a separate still of the operator’s view. The closing comparison uses a reference panorama to illustrate the site camera. [tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0) documents the unloaded field trials. Live pose and load synchronization is a future goal.
- [Inside the Ring](docs/transcripts/inside-the-ring.md) features an original instrumental score, bilingual captions and English narration synthesized locally with [Kokoro v1.0](https://huggingface.co/hexgrad/Kokoro-82M) through [sherpa-onnx](https://k2-fsa.github.io/sherpa/onnx/tts/all/Chinese-English/kokoro-multi-lang-v1_0.html). The repository contains the finished film, with no voice model or recording of an operator. The [cover illustration](docs/images/inside-the-ring.jpg) was generated with AI using two frames from the simulation as references.
- The authored full-ring model uses an illustrative 7 + 2 + 1 ring. The small machine reference images supplied with the apps support photo matching and scene context. The [Mac cutaway](docs/images/cloud-context.jpg) is an offline rendering of the supplied point-cloud backdrop and authored geometry. It illustrates approximate registration. The original field videos, the side image containing a worker, drawing sheets, packet captures, private connection values and personal signing configuration are excluded. The public timing fixture uses synthetic data.
- The public copy contains gateway and control protocol source for review. Start in an offline mode. Site commissioning, safety validation, engineering drawings, external relays and equipment authorization are outside the demonstration.
- No blanket license is assigned to the project's source, original media or model assets in this snapshot. The following third-party materials retain their own notices.

## Included dependencies

| Component | Files and attribution |
| --- | --- |
| Depth Anything V2 Small · Core ML FP16 | Lihe Yang et al. · [model notice](macOS/tsjy/DepthAnything-Notice.txt) · [Apache License 2.0](macOS/tsjy/DepthAnything-License.txt) |
| PanoramaRange · converted DA360 Small | Hualie Jiang et al., Insta360 Research · [conversion, model and upstream revisions](macOS/tsjy/DA360-Notice.txt) · [model license](macOS/tsjy/DepthAnything-License.txt) · [architecture license](macOS/tsjy/DA360-MIT.txt) |
| Noto Sans SC | [Font file](XREAL/UnityProject/Assets/Resources/BeamViewer/NotoSansSC.otf) · [SIL Open Font License 1.1](XREAL/UnityProject/Assets/Resources/BeamViewer/OFL.txt) |

The XREAL SDK, Unity editor, Android SDK and Apple developer tools are obtained separately. Vendor names identify the target platforms.

## 中文说明

[《沉浸式管片拼装》](docs/transcripts/inside-the-ring.md)采用原创器乐配乐和中英字幕，英文旁白由 Kokoro v1.0 在本机合成。[封面插画](docs/images/inside-the-ring.jpg)由 AI 参考两帧模型画面生成。

影片取材于 Mac 演示录屏、visionOS 模拟器、手势输入回放和 Unity 接收端渲染。[01∶31 的协同复核](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=91)使用 Unity 模拟转头，右上角另配一幅主控视角静帧。示意环为 7 + 2 + 1 分块。[Mac 剖面图](docs/images/cloud-context.jpg)由内置点云和独立制作的机构模型离线渲染，配准为示意。片尾全景照片用于说明现场机位。[tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0) 记录了现场空载试验。真机位姿和载荷同步仍待验证。

公开工程保留应用所需的少量机械参考图及模型资源，未包含原始现场录像、含人员的侧拍图、原始图纸、网络抓包、私有连接参数或个人签名配置。复盘时间数据为合成示例。项目包含通信代码，评估时请使用离线模式。真实设备接入、工程安全验证及现场授权不属于本演示。

本次发布未对项目源码、原创媒体和模型统一指定开源许可证。第三方模型及字体保留上表中的独立许可说明。厂商开发工具和 SDK 需另行获取。
