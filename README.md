# Immersive Ring Assembly

[简体中文](README.zh-CN.md) · [Watch the film](https://pengyixing.github.io/Immersive-Ring-Assembly/) · [Field trials · tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0) · [Run the apps](#run-the-apps) · [Build and test](BUILD.md)

**The key segment looks aligned from the front. How far is it from its seat?** In this model, the gap is **1.434 m**. Radius and rotation already match. Move to the side or check the axial reading to see the gap.

At the trial site, a fixed panoramic camera looked straight at the erector. The gripper could hide the joint, and the site authorized only unloaded motion. [tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0) documents those field trials, the Mac gateway and the two digital shadows that track video and PLC state separately.

In this **offline spatial teleoperation prototype**, the Vision Pro operator watches the pin while an observer on XREAL turns to check the far joint. Follow all ten segments from the first pickup to the key sliding into place. The film closes with a look at how the Mac combines a panoramic point cloud with moving parts. Synchronizing the model with live machine pose and load readings is a future goal.

[![Play Inside the Ring. A cyan alignment guide marks the target below the orange gripper](docs/images/inside-the-ring.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/)

**[▶ Inside the Ring · 2 min 38 s](https://pengyixing.github.io/Immersive-Ring-Assembly/)** · English narration · English and Chinese captions<br>
[Download MP4](docs/media/inside-the-ring.mp4) · [Bilingual transcript](docs/transcripts/inside-the-ring.md) · [English SRT](docs/transcripts/inside-the-ring.en.srt) · [Chinese SRT](docs/transcripts/inside-the-ring.zh-CN.srt)

[00∶05 Three axes](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=5) · [00∶41 Gripper control](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=41) · [00∶59 Haptics](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=59) · [01∶31 XREAL observer](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=91) · [01∶48 Key insertion](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=108) · [02∶08 Panorama to model](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=128) · [02∶21 PLC sync goals](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=141)

## How the two projects fit together

Solid arrows show the field and offline paths available today. Dashed arrows show what would need to come together for live synchronization.

```mermaid
flowchart LR
  subgraph Site["Field trials · tsjy-6.0"]
    C["Fixed 360° camera"] --> G["Mac gateway<br/>Video and control logs"]
    G <-->|Modbus TCP| P["Erector PLC<br/>Unloaded trials"]
  end
  subgraph Local["This repository · offline"]
    B["One panoramic still<br/>Relative-depth cloud"] --> M["Authored ring<br/>and gripper"]
    M <--> V["Vision Pro<br/>Operator"]
    V -->|View data| X["XREAL<br/>Read-only observer"]
  end
  G -.-> F["Future synchronization<br/>Calibrated pose and load feedback"]
  M -.-> F
```

## Why move around the joint?

A head turn changes the direction you look from a fixed camera. In the model you can also move the **observation point**. Pause the same motion and look past the gripper from either walkway.

| [Pickup from the left walkway](docs/images/walkway-panel.jpg) | [K segment before insertion](docs/images/panel.jpg) |
| --- | --- |
| ![View from behind the rail with the cyan pickup guide](docs/images/walkway-panel.jpg) | ![Nine segments installed. The key has an axial offset of 1.434 m.](docs/images/panel.jpg) |

The gold marker tracks the moving point. Cyan marks its target. At pickup, the distance runs from the gripper pin to the center hole. During placement it runs from the hole to its intended seat.

| K segment | Current | Target | Target − current |
| --- | ---: | ---: | ---: |
| Axial position | −1.434 m | 0.000 m | **+1.434 m** |
| Radius | 5.400 m | 5.400 m | 0.000 m |
| Rotation | 180° | 180° | 0° |

Rotation uses the shortest signed angular difference. All three values come from the model. The camera alone cannot measure this gap.

## How ten segments form a ring

The example uses **seven standard segments A1–A7, two adjacent segments B1 and B2, and one key K**. Site layouts and sequences vary.

1. The overhead hoist lowers one segment onto the trolley. The trolley delivers it under the gripper.
2. Align the pin with the center hole and confirm the simulated lock.
3. Retract to lift the segment, let the empty trolley clear the bay and rotate toward the seat.
4. Check the three offsets. Confirm the simulated transfer of support before releasing the gripper.
5. Inspect the opening between B1 and B2. The narrow K segment slides in along the tunnel axis to close the ring.

[![Front view of the completed ring with K at the crown](docs/images/complete.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=key-segment)

**Automatic demonstration** takes 8 min 10 s at 1×. Choose 1×, 2× (default), 3× or 5×. Pause at any segment, change stations or orbit the pin while the sequence continues. Switching viewpoints preserves progress.

**Manual control** lets the operator choose the order of axial travel, radial extension and rotation. The model still checks which seats are available, with K last. These three axes capture the main alignment task. Fine attitude adjustments would require calibration against the actual machine.

## Who can see and control what?

| Client | Role | Connection |
| --- | --- | --- |
| [Mac](macOS/) | View the cutaway, build a panoramic backdrop and manage media. The project also includes the site gateway and timing review tools. | The standalone ring runs without a camera, relay or PLC. |
| [Apple Vision Pro](visionOS/) | Operate inside the tunnel, inspect a tabletop model or place the full assembly or gripper in mixed reality. Start a shared view. | The model and locally saved panoramas work without the Mac. Live video needs its source. |
| [XREAL Beam Pro](XREAL/) | Render the observer’s view from the shared station. The viewer has no machine command interface. | Use the same reachable Wi-Fi network as Vision Pro. The site Mac can be elsewhere. |

### Three ways to operate the gripper

| Input | Move and look | Operate or pause |
| --- | --- | --- |
| Floating panels | Drag a panel by its bar. Move, orbit, save a view or recall a station. | Hold a direction to move. A separate action confirms handover. |
| Hands | Pinch the left thumb and middle finger to move, or thumb and ring finger to orbit. | Move the right middle-finger pinch along three axes. During playback the same pinch pauses or resumes. |
| PS VR2 Sense | Left stick moves, △ rises and □ descends. R3 switches the right stick between view and gripper. | Right stick translates and rotates. Hold R1 and move the stick vertically to extend or retract. |

[![Sense controller mode, center hole and alignment guide](docs/images/sense.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=manual-control)

### Four checks during a move

- **Release to stop.** Releasing a held direction stops that input to the model.
- **Confirm deliberately.** Lock and handover use a separate action. Hold the right thumb and ring finger together for 0.8 s or hold × for 0.6 s.
- **Feel the approach.** Controls slow near contact. Amber warns of proximity and red marks a contact limit. The cue persists until the parts move apart. Sense distinguishes proximity, alignment, grip and contact by pulse pattern. Physical controllers are needed to assess the feel.
- **Keep one operator in control.** XREAL receives view data only. An observer can turn or recenter without sending a gripper command.

### One station, two lines of sight

The operator watches the pin. The observer turns toward the far joint. In the model, Vision Pro shares the station, component poses, installed segments and target. Beam renders its own geometry. For supported photos, videos and live panoramas, it receives the spherical image.

[![XREAL Unity preview showing both walkways at the pickup station](docs/images/shared-view.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=shared-view)

Use **对齐 Vision Pro** to face the same direction again. **Native / Wide / Overview** show 1.0× / 1.2× / 1.4× the scene width at the same depth within the same optical display. Sharing excludes system windows, passthrough, hand imagery, ordinary flat videos, gripper-only projection and audio.

### What comes from the panorama?

| [Fixed panoramic still](macOS/tsjy/RingPano.jpg) | [Mac cutaway with a point-cloud backdrop](docs/images/cloud-context.jpg) |
| --- | --- |
| ![A single view of the erector and tunnel lining](macOS/tsjy/RingPano.jpg) | ![Static points on the lining behind a separately modeled gripper and trolley](docs/images/cloud-context.jpg) |

The Mac estimates relative depth for visible surfaces and retains selected points around the working area. The moving gripper, trolley, segments and target seats come from [separate geometry](macOS/tsjy/RingSession.swift). The overlay is approximate. Hidden surfaces and calibrated clearances cannot be recovered from one image.

## Six short demonstrations

| Watch online | What to inspect | Offline |
| --- | --- | --- |
| [Ring cutaway · 54 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=cutaway) | Follow the handoff from hoist to trolley, one segment at a time. | [MP4](docs/media/cutaway.mp4) |
| [Walkway alignment · 36 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=walkway) | Compare the pickup and rotation from opposite walkways. | [MP4](docs/media/walkway.mp4) |
| [Manual control · 41 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=manual-control) | See the right hand control the gripper, then pause playback. | [MP4](docs/media/manual-control.mp4) |
| [Free movement · 29 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=free-view) | Move around the pin without resetting the sequence. | [MP4](docs/media/free-view.mp4) |
| [Key insertion · 27 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=key-segment) | Check the axial slide between B1 and B2. | [MP4](docs/media/key-segment.mp4) |
| [Independent views · 24 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=shared-view) | Compare three framings and a simulated head turn in Unity. | [MP4](docs/media/shared-view.mp4) |

## Run the apps

- **Browser** — [Open the player](https://pengyixing.github.io/Immersive-Ring-Assembly/) or open [docs/index.html](docs/index.html) in a downloaded copy.
- **Mac** — In [tsjy.xcodeproj](macOS/tsjy.xcodeproj), select `tsjy`. Set one Run argument. `--site-ring` opens the standalone ring with gateway services disabled. `--assembly-review` opens the smaller stage with synthetic timing records. `--scene-tool` opens the panorama and reconstruction tools.
- **Vision Pro** — Run `tsjy-V` from [tsjy-V.xcodeproj](visionOS/tsjy-V.xcodeproj). Under **现场模型 → 全沉浸与投射 → 全沉浸**, choose **自动拼装** for playback or **进入现场** for manual control. To keep a panorama offline, connect to Mac, open **内容库** and wait for **已存本机**. Reopen it from **本机**.
- **XREAL** — [Build the viewer](XREAL/README.md). Open **拼装同看** in MyGlasses. On Vision Pro choose **Beam → 自动搜索**, compare the pairing codes and allow the connection on Beam.

[Build and verification](BUILD.md) · [Sources and notices](NOTICES.md) · [中文版](README.zh-CN.md)

## What would live synchronization require?

| Question | This offline prototype | [tsjy-6.0 field work](https://github.com/Pengyixing/tsjy-6.0) | Still required |
| --- | --- | --- | --- |
| Where is the joint? | Walk around the model, compare three offsets and inspect the estimated backdrop. | Video from a fixed 360° camera. | Register multiple sensors to a common frame and measure clearance in blind areas. |
| Who can act? | One operator simulates carrying and placing all ten segments. A second person observes. | Gated commands on an unloaded erector. | Obtain loaded-operation authorization and calibrate machine kinematics. |
| Did the machine move? | The film shows simulated locking, contact and transfer of support. | Separate video and control records, including [270 field snapshots](https://github.com/Pengyixing/tsjy-6.0/blob/main/paper-supplement/verification/S1_apparent_timing.csv). | Synchronize PLC pose and cylinder or load measurements, then verify motion independently. |

**Keep evaluations isolated from operating equipment.** A simulated lock, a contact cue or a gateway reply cannot establish physical support, clearance or completed motion. Loaded field assembly and unattended operation remain future goals. See [tsjy-6.0](https://github.com/Pengyixing/tsjy-6.0) for the unloaded trial evidence.
