# Project materials and third-party notices

[English](README.md) · [中文](README.zh-CN.md)

## Public demonstration materials

- The films show an offline spatial teleoperation prototype for assembling a complete ring. The published overview ends with a synthetic example of how to read a command record. [tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0) covers unloaded trials on operating equipment. They combine desktop model recordings, visionOS simulator output, replayed hand inputs and the Unity viewer renderer with bilingual captions and an original instrumental score. The XREAL clip is a simulated head turn rendered from the receiver's pickup pose. The on-screen assembly and contact cues are simulated.
- *Inside the ring* includes an English voice track synthesized locally with [Kokoro v1.0](https://huggingface.co/hexgrad/Kokoro-82M) through [sherpa-onnx](https://k2-fsa.github.io/sherpa/onnx/tts/all/Chinese-English/kokoro-multi-lang-v1_0.html). The repository contains the finished film, with no voice model or recording of an operator. The panoramic still illustrates the field camera position. The timing chart uses [22 synthetic requests](macOS/tsjy/Trial002.json).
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

全环空间管控原型离线运行，也可用于操作演练。现场空载试验见 [tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0)。介绍片的英文旁白由 Kokoro v1.0 在本机合成，配有中英文字幕。现场全景使用参考照片，时延统计使用 22 条合成示例记录。

影片采用离线模型、Mac 演示录屏、visionOS 模拟器、手势输入回放和接收端 Unity 渲染，配有双语字幕和原创器乐配乐。XREAL 短片在模型取片位模拟转头。示意环为 7 + 2 + 1 分块。[Mac 剖面图](docs/images/cloud-context.jpg)由内置点云和独立制作的机构模型离线渲染，配准为示意。片中设备位置和接触状态来自软件模拟，不能据此判断实际施工状态。

公开工程保留应用所需的少量机械参考图及模型资源，未包含原始现场录像、含人员的侧拍图、原始图纸、网络抓包、私有连接参数或个人签名配置。复盘时间数据为合成示例。项目包含通信代码，评估时请使用离线模式。真实设备接入、工程安全验证及现场授权不属于本演示。

本次发布未对项目源码、原创媒体和模型统一指定开源许可证。第三方模型及字体保留上表中的独立许可说明。厂商开发工具和 SDK 需另行获取。
