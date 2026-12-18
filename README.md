# Immersive Ring Assembly

[简体中文](README.zh-CN.md) · [Watch the film](https://pengyixing.github.io/Immersive-Ring-Assembly/) · [Run the apps](#run-the-apps) · [Build and test](BUILD.md)

**The key looks aligned from the front. How far is it from its seat?** Follow a segment from pickup to the crown, then examine a sample rotation request to separate command latency, video delay and evidence of motion.

[![Play Inside the ring. Check the key segment at the crown and review a sample request.](docs/images/preview.gif)](https://pengyixing.github.io/Immersive-Ring-Assembly/)

**[▶ Inside the ring · 2 min 57 s](https://pengyixing.github.io/Immersive-Ring-Assembly/)** · Mandarin narration · English and Chinese captions<br>
[Download MP4](docs/media/inside-the-ring.mp4) · [Bilingual transcript](docs/transcripts/inside-the-ring.md) · [English SRT](docs/transcripts/inside-the-ring.en.srt) · [Chinese SRT](docs/transcripts/inside-the-ring.zh-CN.srt)

Jump to [manual control at 0∶41](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=41), [XREAL at 1∶31](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=91), [axial alignment at 1∶55](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=115) or [trial review at 2∶08](https://pengyixing.github.io/Immersive-Ring-Assembly/?t=128).

Turn your head to look around a fixed panoramic camera. In the training model, move to the side of a joint, compare three axes or ask an observer to inspect the other side independently. The film uses a reference panorama, macOS cutaways, visionOS simulator and input replays, and a Unity rendering of the XREAL receiver.

**How to evaluate a move**

The model shows trainees where their alignment drifted. For remote trials, the Mac logs requests, replies and feedback, then summarizes timeouts and median and 95th-percentile round trips. The [review example](docs/transcripts/inside-the-ring.md) uses synthetic data. A gateway acknowledgement alone cannot establish that the machine reached its target.

## Six short demonstrations

| Watch online | What to look for | Local copy |
| --- | --- | --- |
| [The ring in cutaway · 54 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=cutaway) | The overhead hoist hands a single segment to the trolley. The ring diagram fills one seat at a time. | [MP4](docs/media/cutaway.mp4) |
| [Walkway alignment · 36 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=walkway) | Compare the A1 pickup from the left railing with A5 rotation from the right. | [MP4](docs/media/walkway.mp4) |
| [Hands and gripper · 41 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=manual-control) | In practice the right hand moves the gripper. In playback it pauses and resumes the sequence. | [MP4](docs/media/manual-control.mp4) |
| [Move during playback · 29 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=free-view) | Approach the pin, orbit the gripper and return to a front view without resetting the animation. | [MP4](docs/media/free-view.mp4) |
| [The final K segment · 27 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=key-segment) | Watch the key slide along the tunnel axis between B1 and B2. | [MP4](docs/media/key-segment.mp4) |
| [Same station, separate views · 24 s](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=shared-view) | Compare three framing options before a simulated head turn along the walkways. | [MP4](docs/media/shared-view.mp4) |

## Why move around a joint?

From the front, a segment can look perfectly aligned while it is still short of the ring. In the example below, the K segment and its target both read **5.400 m** in radius and **180°** in rotation. Its axial coordinate is **−1.434 m**. The operator still has **1.434 m** of axial travel to inspect in the model.

| [Left walkway during pickup](docs/images/walkway-panel.jpg) | [Key segment just before insertion](docs/images/panel.jpg) |
| --- | --- |
| ![The gripper and a cyan pickup guide between two movable panels](docs/images/walkway-panel.jpg) | ![Nine of ten installed. Radius and angle agree, with 1.434 metres of axial offset remaining.](docs/images/panel.jpg) |

Pause, move to the side and compare the seam with the numeric readout. Gold marks the moving reference point. Cyan marks the target. Each signed difference is **target minus current**, with the shortest angular difference for rotation. During pickup the distance above the table refers to the gripper and the hole. During placement it refers to the hole and its target seat.

## One ring, ten segments

This training model uses seven standard segments **A1–A7**, two adjacent segments **B1, B2** and one narrow key **K**. The automatic run begins at the invert, alternates up the sides, seats the two adjacent segments and closes at the top. This is an illustrative layout. Actual rings and installation sequences vary by project.

1. **Deliver.** The overhead hoist lowers one segment onto the trolley. The trolley brings its center hole into the pickup area.
2. **Pick up.** Translate, extend and rotate the gripper. Inspect the cyan target before confirming the simulated lock.
3. **Transfer.** Retract to lift the segment. Watch the empty trolley clear the pickup area, then rotate toward the selected seat.
4. **Seat.** Compare radial, angular and axial offsets. Confirm support and release, withdraw the gripper and request the next segment.
5. **Close.** Check the remaining opening between B1 and B2 from the crown. Follow the K marking through the final axial movement.

[![The completed ten-piece ring viewed head-on in the simulator](docs/images/complete.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=key-segment)

**Automatic demonstration** runs at 1×, 2×, 3× or 5×. The full timeline lasts 8 min 10 s at 1× and defaults to 2×. Select a segment, pause, switch stations or take over the viewpoint while the cycle keeps running. Returning to practice restores the saved exercise.

**Free practice** lets the operator choose the motion order. The simulator reduces speed near modeled contact, displays persistent amber or red cues and limits further penetration. Backing away clears the cue. The contact geometry, targets and interlocks in this exercise are software approximations.

## What each device does

| Component | Role | Runs independently |
| --- | --- | --- |
| [macOS · tsjy](macOS/) | Inspect the cutaway, review sample timing, capture panoramas, estimate a scene from a still and make a media library available to the headset. Includes the site gateway source. | Launch the offline ring without a camera, relay or PLC. |
| [visionOS · tsjy-V](visionOS/) | Enter the tunnel, operate the model, inspect a tabletop view, place a full scene or just the gripper in mixed reality, and share a supported scene with Beam. | Run the training model and previously saved panoramas without the site Mac. |
| [XREAL · Beam Pro](XREAL/) | Receive scene poses or a panoramic picture on the same Wi-Fi as Vision Pro. Render the observer's own viewing direction. | Needs Vision Pro for a shared session. The observer has no machine controls. |

### Three ways to control the model

| Input | Observer | Gripper or playback |
| --- | --- | --- |
| Floating panels | Drag the grip bars, walk, orbit, save a view or recall a station. | Hold a direction to move. Release to stop. Use the separate handover control. |
| Hand tracking | Left thumb and middle finger move the viewpoint. Left thumb and ring finger orbit the gripper. | In practice, move the right middle-finger pinch in three axes. Hold the right ring-finger pinch for 0.8 s to confirm. In playback, the right middle-finger pinch toggles pause. |
| PS VR2 Sense | Left stick moves. Triangle rises, square descends. R3 toggles between looking and operating. | In gripper mode, use the right stick for axial travel and rotation. Hold R1 for extension or retraction. Hold × for 0.6 s to confirm. |

The controller path also distinguishes proximity, alignment, a successful grip and contact through separate haptic cues. The simulator tests the event logic. Perceived strength and comfort depend on the physical controllers.

[![PS VR2 control mode and simulated alignment markers in the tunnel](docs/images/sense.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=manual-control)

### Shared position, independent view

For the training model, Vision Pro sends the virtual station, component transforms, installed segments and target. Unity draws the matching geometry on Beam. For a supported 360° photo, movie or live feed, Vision Pro sends the panorama so that each viewer can look around. The site Mac may be remote.

The Beam observer can recenter on demand. **Native**, **Wide** and **Overview** show 1.0×, 1.2× and 1.4× the scene width at the same depth. Wider framing makes objects smaller. It does not enlarge the optical display. System windows, room passthrough, hand imagery, ordinary flat video windows, gripper-only projection and audio are outside the shared stream.

[![XREAL Unity preview of the pickup station in Overview framing](docs/images/shared-view.jpg)](https://pengyixing.github.io/Immersive-Ring-Assembly/?film=shared-view)

### Panoramas and reconstruction

The Mac can use a fixed panorama to estimate relative range and create a point-cloud backdrop. The gripper, trolley, ring slots and movement constraints come from authored geometry. A single image cannot establish hidden surfaces or calibrated clearances. The AR guides in the films use simulated references.

To keep media on the headset, connect to the Mac and open **内容库** (Library). Wait for **已存本机** (Saved locally), then use **本机** (On device) after disconnecting. Live feeds still require their source. The public package contains the rendered examples and device projects. It excludes the original field recordings.

## Run the apps

- **Fastest preview** — [open the player](https://pengyixing.github.io/Immersive-Ring-Assembly/) or open [docs/index.html](docs/index.html) from a downloaded copy. No development tools required.
- **Mac only** — open [tsjy.xcodeproj](macOS/tsjy.xcodeproj), select `tsjy` and add `--site-ring` to the Run scheme arguments. This opens the standalone ring with gateway services disabled.
- **Vision Pro** — open [tsjy-V.xcodeproj](visionOS/tsjy-V.xcodeproj) and run `tsjy-V`. In **现场模型** (Site model), choose **全沉浸与投射 → 全沉浸 → 自动拼装**. Choose **进入现场** for hands-on practice.
- **XREAL** — [prepare the SDK and build the viewer](XREAL/README.md). In MyGlasses open **拼装同看**. On Vision Pro open **Beam → 自动搜索**. Confirm the matching codes and allow the connection on Beam.

[Build requirements and verification](BUILD.md) · [Source and media notes](NOTICES.md) · [中文说明](README.zh-CN.md)

> **Scope** — This repository is intended for software evaluation and offline training. It includes communications code. Keep evaluation systems isolated from operating equipment. A virtual release, contact flag or on-screen acknowledgement provides no confirmation of physical support, clearance or machine state.
