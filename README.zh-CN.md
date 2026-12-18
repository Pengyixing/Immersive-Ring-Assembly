# 沉浸式管片拼装

[English](README.md) · [在线播放](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh) · [运行三端](#运行三端) · [构建与验证](BUILD.md#中文构建说明)

**正面看，封顶块似乎已经对齐。沿隧道轴向还差多少？** 从这个问题出发，跟着举重钳完成取片、回转和封顶，再用一条模拟回转记录，分清指令回执、画面延迟和机械动作反馈。

[![点击播放介绍片，查看封顶块三轴对位和试验复盘](docs/images/preview.gif)](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh)

**[▶ 沉浸式管片拼装 · 2 分 57 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh)** · 普通话配音 · 中英双语字幕<br>
[下载 MP4](docs/media/inside-the-ring.mp4) · [双语文稿](docs/transcripts/inside-the-ring.md) · [英文 SRT](docs/transcripts/inside-the-ring.en.srt) · [中文 SRT](docs/transcripts/inside-the-ring.zh-CN.srt)

跳到 [00∶41 手动控钳](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=41)、[01∶31 XREAL 同看](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=91)、[01∶55 K 块轴向对位](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=115) 或 [02∶08 试验复盘](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh&t=128)。

在固定机位的全景画面里，操作员可以转头观察。进入训练模型后，还能换到拼缝侧面、核对三轴差值，或让同事从相同站位独立检查另一侧。影片采用现场参考照片、Mac 沙盘、visionOS 模拟器和手势回放，以及 XREAL 接收端的 Unity 渲染。

**怎样评价一次操作**　模型里的偏差帮助学员发现哪一步开始偏离目标。对远程试验，Mac 可记录请求、回执和反馈，并汇总超时次数与往返时延的中位数、P95。片中[复盘示例](docs/transcripts/inside-the-ring.md)使用合成数据，网关接收指令后仍需独立核实机械动作。

## 六段短片

| 点击片名播放 | 重点观察 | 离线文件 |
| --- | --- | --- |
| [剖面看一环 · 54 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=cutaway&lang=zh) | 看清吊机卸片、小车送片以及每片管片在整环中的位置。 | [MP4](docs/media/cutaway.mp4) |
| [走台观察与对位 · 36 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=walkway&lang=zh) | 从左台观察 A1 取片，再从右台看 A5 带片回转。 | [MP4](docs/media/walkway.mp4) |
| [双手与举重钳 · 41 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=manual-control&lang=zh) | 对比练习时的右手控钳与演示时的右手暂停、继续。 | [MP4](docs/media/manual-control.mp4) |
| [演示中自由漫游 · 29 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=free-view&lang=zh) | 一边播放，一边靠近锁销、绕钳观察，再回到环面正视位置。 | [MP4](docs/media/free-view.mp4) |
| [K 块封顶 · 27 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=key-segment&lang=zh) | 跟随带 K 标记的楔形块，看它怎样进入 B1 与 B2 之间。 | [MP4](docs/media/key-segment.mp4) |
| [同一站位，独立转头 · 24 秒](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=shared-view&lang=zh) | 在取片位比较三档视野，再向左右转头观察护栏与钳头。 | [MP4](docs/media/shared-view.mp4) |

## 为什么要换到侧面看

从正面看，K 块的中心孔已经与环位图的目标重合。对照下图右侧面板，当前半径和目标半径都是 **5.400 米**，回转角都是 **180°**。但管片的轴向位置还在 **−1.434 米**，距离安装面仍有 **1.434 米**。

| [从左台观察取片](docs/images/walkway-panel.jpg) | [K 块即将沿轴向插入](docs/images/panel.jpg) |
| --- | --- |
| ![左侧观察板、中心取片虚影和右侧对位面板](docs/images/walkway-panel.jpg) | ![已装九片，半径与回转差值均为零，轴向仍差 1.434 米](docs/images/panel.jpg) |

此时可以暂停演示，绕到侧面直接观察拼缝，再核对轴向读数。操作员保留对位视角时，同看者也可以独立看向另一侧。这是利用空间模型复核单个视角容易漏掉的信息的一种方法。

- **金色**标出管片中心孔的当前位置，**青色**标出目标块位。差值按安装位减去当前值计算，回转采用最短转角。
- **取片时**，表格上方显示钳头到管片中心孔的距离。
- **安装时**，上方切换为管片中心孔到目标位置的空间距离。下方表格始终对照最终安装位。

## 从一片到一环

示范环采用 **7 块标准块 A1–A7、2 块邻接块 B1 和 B2、1 块封顶块 K**。这是训练用示意分块，实际施工以对应项目的排版和工艺为准。

1. **单片配送**。上方吊机一次卸下一片管片，小车把管片送入取片区。
2. **对孔抓取**。自行平移、伸缩、回转举重钳，观察青色虚影和中心孔，确认模拟锁钳。
3. **提片转运**。提离管片，观察空车退出，再转向目标块位。
4. **就位交接**。检查半径、回转和轴向偏差，确认模型内的支承交接，松钳退回后叫下一片。
5. **K 块封顶**。在拱顶检查 B1、B2 之间的缺口，观察窄楔块沿轴向嵌入，最后检查完整环面。

[![十块管片完成合环，K 块位于拱顶](docs/images/complete.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=key-segment&lang=zh)

**自动拼装**按 A1 到 A7、B1、B2、K 的顺序连续播放。原速完整流程为 8 分 10 秒，默认 2 倍速，也可选 1、3、5 倍速。可以选片、暂停、快速切换站位或自由漫游。点「返回练习」可恢复之前的自主操作进度。

**自由拼装**由使用者决定三个运动轴的操作次序。接近模型表面时自动进入微调，黄色表示接近，红色表示接触限位。松手后提示仍会保留，退离后解除。所有接触计算、抓取条件和交接状态均来自离线模型。

## 三端分工

| 工程 | 可以做什么 | 离线条件 |
| --- | --- | --- |
| [Mac 端](macOS/) | 查看剖面沙盘、复盘示例时序，采集全景、估计静态场景深度、管理素材并提供现场网关。 | 独立沙盘可脱离相机、服务器与 PLC。 |
| [Vision Pro 端](visionOS/) | 全沉浸训练、掌上拼装、整机空间投射、单独投射举重钳、现场与本机全景、发起同看。 | 无需连接现场 Mac 即可运行模型和已缓存的全景。 |
| [XREAL 端](XREAL/) | Beam Pro 接收模型状态或全景画面，由眼镜独立决定观察方向。 | 同看时与 Vision Pro 位于同一可互访的 Wi-Fi，现场 Mac 可以在异地。 |

### 三种交互方式

| 输入方式 | 观察位置 | 控钳和播放 |
| --- | --- | --- |
| 悬浮面板 | 拖动面板下方横条移位。支持漫游、绕钳、记忆和快速切换站位。 | 按住方向键移动，松开即停，交接单独确认。 |
| 双手手势 | 左手拇指捏中指后移动，捏无名指后左右移动可绕钳观察。 | 练习时右手捏中指后前后平移、上下伸缩、左右回转，捏无名指保持 0.8 秒确认。演示时右手捏中指暂停或继续。 |
| PS VR2 Sense | 左摇杆移动，△ 上升，□ 下降。按 R3 切换右手观察与控钳。 | 控钳时右摇杆负责平移和回转，按住 R1 上下推杆控制伸缩，长按 × 约 0.6 秒确认。 |

手柄还为接近、对准、抓取成功和碰撞限位分别设置了震动节奏。可在「PS VR2 → 震动」里选择强度或关闭。模拟器验证的是事件与触发逻辑，实际手感需用实体手柄确认。

[![模拟器中的手柄控钳状态、中心孔与辅助标记](docs/images/sense.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=manual-control&lang=zh)

### 同一站位，各自观察

全沉浸拼装时，Vision Pro 共享虚拟站位、机构姿态、已安装管片和对位目标。Beam 用本地模型重绘场景。现场全景、全景照片和全景视频则共享球面画面。两人可以各自转头，点「对齐 Vision Pro」再次统一朝向。

Beam 端提供「原生」「广角」「全览」，同一深度的可见宽度约为原生的 1、1.2、1.4 倍。取景越广，物体看起来越小。光学显示边界保持不变。同看范围不含系统窗口、房间透视、手部图像、普通视频窗口、单独举重钳投射和音频。XREAL 端没有设备控制权限。

[![接收端 Unity 渲染的全览视野，取片虚影与两侧走台同时可见](docs/images/shared-view.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=shared-view&lang=zh)

### 现场全景与模型重建

Mac 可以从固定机位的全景照片估计相对距离，生成点云背景。可运动的举重钳、小车、管片及块位来自独立制作的几何模型。单张照片无法恢复被遮挡的背面，也无法给出经过标定的机械净空。片中的对位虚影使用离线模拟参照。

要在头显保留素材，先连接 Mac，打开「内容库」，等全景素材显示「已存本机」。断开 Mac 后即可从「本机」打开。现场实时全景仍依赖在线信号源。公开仓库只提供应用所需的示例资源，未收录原始现场录像。

## 运行三端

- **只看演示**　进入[双语播放器](https://pengyixing.github.io/Immersive-Ring-Assembly/?lang=zh)。也可下载完整仓库后在浏览器打开 [docs/index.html](docs/index.html)，无需开发工具。
- **只用 Mac**　打开 [tsjy.xcodeproj](macOS/tsjy.xcodeproj)，选择 `tsjy`。在 Run 的启动参数添加 `--site-ring`，直接打开独立沙盘，网关服务保持关闭。
- **Vision Pro**　打开 [tsjy-V.xcodeproj](visionOS/tsjy-V.xcodeproj)，运行 `tsjy-V`。选择「现场模型 → 全沉浸与投射 → 全沉浸 → 自动拼装」。自己操作时选「进入现场」。
- **XREAL**　按[接收端构建说明](XREAL/README.md#中文)准备 SDK 和应用。在 MyGlasses 打开「拼装同看」，在 Vision Pro 点「Beam → 自动搜索」，核对两端的配对码后，在 Beam 允许连接。

[构建与验证](BUILD.md#中文构建说明) · [素材及第三方说明](NOTICES.md) · [English](README.md)

> **适用范围**　用于软件评估和离线训练。源码包含现场通信功能，评估环境应与运行中的设备隔离。模型里的确认、接触提示和网络回执均不能证明现场管片已经受力、净空充足或机械动作已经完成。
