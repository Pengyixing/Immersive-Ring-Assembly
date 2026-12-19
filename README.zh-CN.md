# 沉浸式管片拼装

[English](README.md) · [观看介绍片](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh) · [现场空载试验 · tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0) · [运行三端](#运行三端) · [构建与验证](BUILD.md#中文构建说明)

**正面看，封顶块似乎已经对齐。沿隧道轴向还差多少？** 这次模型演示中还差 **1.434 米**。半径和回转角已经对上了，绕到侧面看拼缝，再核对轴向读数，就能看清这段距离。

现场只有一个固定的正面全景机位，举重钳会挡住拼缝。试验只允许空载遥操作，无法在真机上带片合环。[tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0) 记录了现场全景传输、Mac 网关、PLC 空载联调，以及分别跟踪画面和控制状态的双数字影子架构。

在**离线全环空间管控原型**中，操作员用 Vision Pro 盯住锁销、控钳送片，复核员用 XREAL 从同一站位转头检查另一侧拼缝。影片从第一片送达讲到 K 块封顶，再展示 Mac 如何将全景点云与可动机构放在一起。真机位姿与载荷同步仍待验证。

[![点击播放《沉浸式管片拼装》。橙色举重钳悬在管片上方，青色虚影标出对位目标](docs/images/inside-the-ring.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh)

**[▶ 沉浸式管片拼装 · 2 分 38 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh)** · 英文旁白 · 中英双语字幕<br>
[下载 MP4](docs/media/inside-the-ring.mp4) · [双语文稿](docs/transcripts/inside-the-ring.md) · [英文 SRT](docs/transcripts/inside-the-ring.en.srt) · [中文 SRT](docs/transcripts/inside-the-ring.zh-CN.srt)

[00∶05 三轴偏差](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=5) · [00∶41 手动控钳](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=41) · [00∶59 振动提示](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=59) · [01∶31 协同复核](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=91) · [01∶48 K 块封顶](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=108) · [02∶08 全景点云](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=128) · [02∶21 真机同步展望](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=141)

## 两个仓库如何衔接

实线表示已经实现的现场链路和离线功能。虚线表示未来需要接通的真机反馈。

```mermaid
flowchart LR
  subgraph Site["tsjy-6.0 · 现场空载试验"]
    C["固定全景相机"] --> G["Mac 网关<br/>画面与控制记录"]
    G <-->|Modbus TCP| P["拼装机 PLC<br/>空载联调"]
  end
  subgraph Local["本仓库 · 离线空间管控原型"]
    B["单张全景照片<br/>估深生成点云"] --> M["独立建模<br/>整环与举重钳"]
    M <--> V["Vision Pro<br/>主操作员"]
    V -->|同看数据| X["XREAL<br/>只读复核"]
  end
  G -.-> F["未来目标 · 控态同步<br/>位姿标定与载荷反馈"]
  M -.-> F
```

## 为什么要绕到拼缝侧面

在固定机位上转头，可以改变观看方向。进入模型后，还能改变**观察位置**。把动作停在同一时刻，从两侧走台看钳头与拼缝，就能检查正面被遮挡的部位。

| [左侧走台取片](docs/images/walkway-panel.jpg) | [K 块入环前](docs/images/panel.jpg) |
| --- | --- |
| ![从护栏后观察钳头和青色取片虚影](docs/images/walkway-panel.jpg) | ![九块已就位，封顶块沿轴向还差 1.434 米](docs/images/panel.jpg) |

金色标记跟随当前参考点，青色标出目标。取片时看**钳头到中心孔**的距离，安装时看**中心孔到目标位**的距离。

| K 块读数 | 当前 | 安装位 | 安装位 − 当前 |
| --- | ---: | ---: | ---: |
| 轴向 | −1.434 m | 0.000 m | **+1.434 m** |
| 半径 | 5.400 m | 5.400 m | 0.000 m |
| 回转 | 180° | 180° | 0° |

回转取带方向的最短角差。三项读数均来自模型坐标。单张全景照片无法实测这道拼缝的间距。

## 十块管片怎样拼成一环

示意环由 **7 块标准块 A1–A7、2 块邻接块 B1 和 B2、1 块封顶块 K** 组成。实际分块和顺序以项目设计为准。

1. **单片配送**　上方吊机一次卸下一片，小车沿轨道把它送到举重钳下方。
2. **对孔锁钳**　让锁销对准中心孔，单独确认模拟锁钳。
3. **提片转运**　收钳提片，等空车退出取片区后，带片回转至所选块位。
4. **对位交接**　核对轴向、半径和回转差值，确认模拟支承交接后松钳。
5. **封顶合环**　检查 B1 与 B2 之间的楔形缺口，观察 K 块沿隧道轴向滑入。

[![正视十片合环，K 块位于拱顶](docs/images/complete.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=key-segment&lang=zh)

**自动演示**按 1× 播放全程 8 分 10 秒。可选 1×、2×、3×、5×，默认 2×。可以选片、暂停检查，也可以边播放边换站、绕钳，观察位置变化不会重置拼装进度。

**手动管控**由操作员自行决定轴向平移、径向伸缩和环向回转的先后。可用块位仍受相邻支承和块型约束，最后安装 K 块。模型聚焦三项主要自由度，更细的姿态调整需结合真机运动学标定。

## 谁能看，谁能控

| 终端 | 作业分工 | 连接条件 |
| --- | --- | --- |
| [Mac](macOS/) | 查看剖面沙盘、生成点云背景、管理全景素材，同时保留现场网关和时序复盘模块。 | 独立沙盘可脱离相机、中继和 PLC 运行。 |
| [Apple Vision Pro](visionOS/) | 全沉浸控钳、掌上拼装、整机空间投射、单独投射举重钳，发起同看。 | 模型和已缓存全景可离线使用。实时视频仍需在线信号源。 |
| [XREAL Beam Pro](XREAL/) | 从共享站位独立渲染观察画面，接收端没有设备控制接口。 | 与 Vision Pro 接入同一可互访的 Wi-Fi，现场 Mac 可以在异地。 |

### 三种控钳方式

| 输入 | 移动和观察 | 控钳和播放 |
| --- | --- | --- |
| 悬浮面板 | 拖动横条摆放面板，可漫游、绕钳、记忆视角或切换站位。 | 按住方向键移动，交接另行确认。 |
| 双手手势 | 左手拇指捏中指后移动，捏无名指后左右移动可绕钳。 | 右手拇指捏中指后，前后平移、上下伸缩、左右回转。自动演示中同一手势暂停或继续。 |
| PS VR2 Sense | 左摇杆移动，△ 上升，□ 下降。按 R3 切换右手观察与控钳。 | 右摇杆平移和回转，按住 R1 上下推杆控制伸缩。 |

[![手柄控钳状态、中心孔和辅助标记](docs/images/sense.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=manual-control&lang=zh)

### 操作中的四项防错设计

- **松手即停**　松开按住的方向键，模型停止执行该方向的输入。
- **单独确认**　锁钳和支承交接需要明确操作。右手拇指与无名指捏住 0.8 秒，或长按手柄 × 键 0.6 秒。
- **接近时自动微调**　模型靠近接触位置时自动降速。黄色提示接近，红色提示接触限位，退离后提示才消失。手柄以不同震动节奏区分接近、对准、抓牢和接触。实际手感需用实体手柄确认。
- **控制与观察分离**　XREAL 只接收同看数据。复核员可以转头或重新对齐，无法向举重钳发出指令。

### 同一站位，独立转头复核

操作员盯住钳头，复核员转向另一侧查看拼缝。全沉浸拼装时，Vision Pro 共享虚拟站位、机构姿态、已装管片和目标位，Beam 用本地模型重绘。观看支持的全景照片、视频或直播时，两人共享球面画面。

[![XREAL 接收端 Unity 全览视野，取片位和两侧走台同时可见](docs/images/shared-view.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=shared-view&lang=zh)

点「对齐 Vision Pro」可重新统一朝向。「原生 / 广角 / 全览」在同一深度的取景宽度约为 **1.0× / 1.2× / 1.4×**，眼镜光学边界保持不变。同看范围不含系统窗口、房间透视、手部图像、普通平面视频、单独举重钳投射和音频。

### 一张全景照片能提供什么

| [固定机位全景照片](macOS/tsjy/RingPano.jpg) | [Mac 点云与机构融合剖面](docs/images/cloud-context.jpg) |
| --- | --- |
| ![固定机位拍到的拼装机与隧道衬砌](macOS/tsjy/RingPano.jpg) | ![保留静态衬砌点云，叠加独立建模的举重钳和小车](docs/images/cloud-context.jpg) |

Mac 对可见表面估计相对深度，保留作业区外围的静态点云。举重钳、小车、管片及目标位由[独立模型](macOS/tsjy/RingSession.swift)提供。融合采用示意配准，单张图无法恢复遮挡背面或给出标定后的机械净空。

## 六段专题短片

| 在线播放 | 重点观察 | 离线文件 |
| --- | --- | --- |
| [整环剖面 · 54 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=cutaway&lang=zh) | 吊机逐片卸片，小车逐片送入取片区。 | [MP4](docs/media/cutaway.mp4) |
| [走台对位 · 36 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=walkway&lang=zh) | 比较两侧走台看到的取片和带片回转。 | [MP4](docs/media/walkway.mp4) |
| [手动控钳 · 41 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=manual-control&lang=zh) | 右手控制举重钳，切换到演示后控制暂停。 | [MP4](docs/media/manual-control.mp4) |
| [自由漫游 · 29 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=free-view&lang=zh) | 绕到锁销侧面，保持原拼装进度。 | [MP4](docs/media/free-view.mp4) |
| [K 块封顶 · 27 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=key-segment&lang=zh) | 核对封顶块沿轴向滑入 B1 与 B2 之间的过程。 | [MP4](docs/media/key-segment.mp4) |
| [协同复核 · 24 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=shared-view&lang=zh) | 查看三档取景和 Unity 接收端模拟转头。 | [MP4](docs/media/shared-view.mp4) |

## 运行三端

- **浏览器**　打开[双语播放器](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh)，或下载完整仓库后打开 [docs/index.html](docs/index.html)。
- **Mac**　打开 [tsjy.xcodeproj](macOS/tsjy.xcodeproj)，选择 `tsjy`，在 Run 中任选一个启动参数。`--site-ring` 直接进入独立整环沙盘，网关服务保持关闭。`--assembly-review` 打开小型演示台和合成时序复盘。`--scene-tool` 打开全景采集与重建工具。
- **Vision Pro**　运行 [tsjy-V.xcodeproj](visionOS/tsjy-V.xcodeproj) 中的 `tsjy-V`，在「现场模型 → 全沉浸与投射 → 全沉浸」选择「自动拼装」或「进入现场」手动控钳。离线保存全景时，先连接 Mac，进入「内容库」等到显示「已存本机」，断开后从「本机」打开。
- **XREAL**　按[接收端说明](XREAL/README.md#中文)构建，在 MyGlasses 打开「拼装同看」。Vision Pro 选择「Beam → 自动搜索」，比对配对码后在 Beam 允许连接。

[构建与验证](BUILD.md#中文构建说明) · [素材与第三方说明](NOTICES.md#中文说明) · [English](README.md)

## 走向真机控态同步还缺什么

| 问题 | 本仓库的离线原型 | [tsjy-6.0 现场空载试验](https://github.com/Pengyixing/tsjy-6.0) | 仍需满足的条件 |
| --- | --- | --- | --- |
| 拼缝在哪里 | 绕行看模型、核对三轴差值、查看点云背景。 | 固定机位全景采集和传输。 | 统一多源传感器坐标，实测盲区内的净空。 |
| 谁可以操作 | 主操作员模拟带片合环，复核员独立观察。 | 受准入限制的空载指令。 | 取得带载抓片和拼装授权，标定真机多自由度运动学。 |
| 设备是否真的动了 | 片中锁钳、接触和支承交接均在离线模型中完成。 | 分别记录画面和控制状态，提供 [270 组现场快照](https://github.com/Pengyixing/tsjy-6.0/blob/main/paper-supplement/verification/S1_apparent_timing.csv)。 | 通过 PLC 同步设备位姿和油缸或载荷传感数据，独立核验机械动作。 |

**评估环境应与在役设备隔离。** 模型锁钳、接触提示和网关回执均无法证明现场受力、实际净空或机械到位。真机带载合环与无人化拼装仍是后续目标。现场空载证据见 [tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0)。
