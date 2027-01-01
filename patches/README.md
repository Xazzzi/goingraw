# Patches for OXRSys

These patches change [OXRSys](https://github.com/demonixis/oxrsys), the OpenXR runtime that streams
from a Mac to a Quest. We made them for a VR app that renders on a Mac with Vulkan and is played on a
Quest 3 over USB. This file is for the OXRSys maintainer: it says what each patch fixes, why it does
it that way, and whether it may be of use upstream.

- **Base:** commit `bacca67c767b6f0d06ab85eb6b3c7b942a719b5e` (1.3.0). On 1.4.0 (`9470073`) only
  `kosmickrisp` applies unchanged; `quest-motion` merges with `git apply --3way`. The others need a
  port.
- **Tests:** an M4 Pro Mac and one Quest 3 over USB (ADB). "Simulated client" means a program on the
  same Mac that speaks the OXRSys protocol, without a headset. Most results come from one run, and
  each section says so. Wi-Fi, other headsets and other Macs were not tested.
- **Upstream status:** pull requests, issues and commits were checked on 2027-01-01.

**Most worth a look:**

1. [kosmickrisp](#kosmickrisp): Vulkan apps can use the KosmicKrisp driver.
2. [video-spacing](#video-spacing): one keyframe per interval also when the frame rate changes.
3. [quest-motion](#quest-motion), part A: a pointer ray no longer lags behind the controller.
4. [tracking-rate](#tracking-rate): controller poses 1.3 ms old instead of 5.9 ms. It is large.

## Overview

"Needs" lists the patches that must be applied before. "Text only" means that the patch does not use
their function, but changes lines next to theirs.

| Patch | Purpose | Upstream on 2027-01-01 | Fit | Needs |
|---|---|---|---|---|
| [kosmickrisp](#kosmickrisp) | Run on Vulkan drivers without `VK_EXT_metal_objects` | Nothing found | Everyone | – |
| [video-spacing](#video-spacing) | One keyframe timer instead of two | No PR; [123](https://github.com/demonixis/oxrsys/pull/123) helps at the start | Everyone; port first | Text only: quest-keyframes, video-sizes and what that needs |
| [quest-motion](#quest-motion) | Predict the aim pose; follow the display rate | Aim: nothing. Rate: partly in [123](https://github.com/demonixis/oxrsys/pull/123) | Aim: everyone. Rate: with changes | – |
| [quest-switch](#quest-switch) | Newest pose for the current time; quieter logs | Nothing found | Pose: everyone. Logs: our taste | Text only: quest-motion |
| [tracking-rate](#tracking-rate) | Send controller poses when they are new | Branch [f6](https://github.com/ivan-brko/oxrsys/tree/lab/f6-tracking-rate), no PR | Everyone on USB; one design to agree on | client-sample-time, quest-motion, quest-switch, quest-time, settings-file; text only: stream-timing, tracking-probe |
| [tracking-steady](#tracking-steady) | No shaking ray when the wrist turns | Nothing found | Part of tracking-rate | tracking-rate |
| [tracking-stops](#tracking-stops) | Less overshoot when a turn stops | Nothing found | Part of tracking-rate | tracking-steady |
| [client-sample-time](#client-sample-time) | Client half: sample at the current time | Nothing found | With changes | quest-time, which comes later, to compile |
| [quest-time](#quest-time) | Runtime half: setting and protocol | Nothing found | With changes | quest-motion |
| [tuning-live](#tuning-live) | Change these settings while connected | Nothing found | Mostly our app | tracking-stops, tracking-trace |
| [stream-timing](#stream-timing) | Keep frames in step with the display | [PR 22](https://github.com/demonixis/oxrsys/pull/22) closed; [issue 121](https://github.com/demonixis/oxrsys/issues/121) open | One design to agree on; weak under load | client-sample-time, quest-motion, quest-switch, quest-time, settings-file |
| [uneven-encoding](#uneven-encoding) | Correct that lock | As above | Part of stream-timing | stream-timing |
| [zz-zerolatency](#zz-zerolatency) | Faster HEVC decoding on the headset | [Issue 121](https://github.com/demonixis/oxrsys/issues/121); encoder part reverted in [87](https://github.com/demonixis/oxrsys/pull/87) | Decoder part: everyone, measure first | quest-motion, quest-time, settings-file; decoder part: – |
| [settings-file](#settings-file) | Settings file named by the app | [PR 112](https://github.com/demonixis/oxrsys/pull/112) open, same variable | As an addition to 112 | quest-switch, quest-time |
| [zz-headset-audio](#zz-headset-audio) | The app's sound on the headset | [PR 120](https://github.com/demonixis/oxrsys/pull/120) draft; [branch](https://github.com/ivan-brko/oxrsys/tree/lab/headset-audio) | An idea; designs compete | Text only: client-sample-time, quest-switch, stream-rate-notice, tracking-probe |
| [stream-rate-notice](#stream-rate-notice) | Show the real display rate once | Nothing found | Small convenience | quest-motion, quest-switch |
| [tracking-probe](#tracking-probe) | Measure how often poses are new | Nothing found | Developer tool | client-sample-time, quest-switch, settings-file |
| [tracking-trace](#tracking-trace) | Record poses for analysis | Nothing found | Developer tool | tracking-steady |
| [video-sizes](#video-sizes) | Log keyframe sizes | Covered by [PR 119](https://github.com/demonixis/oxrsys/pull/119) | No longer needed | Text only: stream-timing |

Two more patches are fully covered by 1.4.0, and we keep them only for the older base:

- `quest-keyframes`: put a large keyframe into one decoder buffer. Covered by
  [PR 122](https://github.com/demonixis/oxrsys/pull/122).
- `thumbstick-click`: report the click of the thumbstick. Covered by commit `67dfa5d`.

## kosmickrisp

Vulkan: support drivers without VK_EXT_metal_objects, such as KosmicKrisp.

**Problem**: an app that renders with KosmicKrisp cannot start a session. vkCreateDevice fails with
error -7 (VK_ERROR_EXTENSION_NOT_PRESENT). To see it, run any Vulkan OpenXR app with the
KosmicKrisp driver of Vulkan SDK 1.4.370.

**Cause**: OxrGetVulkanDeviceExtensionsKHR and OxrCreateVulkanDeviceKHR always require
VK_KHR_portability_subset and VK_EXT_metal_objects. MoltenVK has both, KosmicKrisp has neither.

**Change**:
- RequiredVulkanDeviceExtensions (VulkanDispatch.cpp) asks only for what the device supports.
- Without VK_EXT_metal_objects, the runtime exports the memory of a snapshot image as an MTLHeap
  through VK_EXT_external_memory_metal. It then places a Metal texture at offset 0 of that heap.
- If Metal and Vulkan disagree on the size of the texture, the runtime refuses to share it, because
  a wrong layout would show garbage.

Copying through the CPU would also work on any driver, but costs time on every frame.

**Evidence** (M4 Pro, KosmicKrisp from Vulkan SDK 1.4.370):
- Pixel test: 48 of 48 cases right (BGRA8 and RGBA8, plain and sRGB, 1 and 2 layers, up to
  2064x2208), also with the validation layers on.
- The swapchain code of the runtime: 8 of 8 format and layer combinations right.
- Simulated client on the same Mac: 90 frames submitted in each of the two modes
  (XR_KHR_vulkan_enable and enable2), 88 and 87 decoded, all 3956 colour tiles within 1/255.
- MoltenVK 1.4.2 still passes on the old path.
- Used since then in every session with a real Quest 3.

Not tested: Intel Macs, the OpenXR conformance tests, other texture formats.

**Compatibility**: macOS only. Drivers with VK_EXT_metal_objects keep the old path. No new settings,
no protocol change. With XR_KHR_vulkan_enable, an app must call xrGetVulkanGraphicsDeviceKHR before
xrGetVulkanDeviceExtensionsKHR, or the runtime does not know which device to ask about.

**Upstream fit**: useful to everyone who uses KosmicKrisp. It stands alone, and also applies unchanged
to 1.4.0.

**Overlap** (checked 2027-01-01): none found in pull requests or issues.

## video-spacing

Send one keyframe per interval, also after the frame rate changes.

**Problem**: after a change of the frame rate, the stream carries about twice as many keyframes as the
keyframe interval setting asks for, at uneven times. Each one is a burst of data and can arrive late. To see it, connect at 72 Hz, let the stream
go to 90 Hz, and log the time of each keyframe.

**Cause**: two timers run side by side, and both count frames.
- StreamingServer::EncodeThread forces a keyframe when frameIndex is a multiple of interval x rate.
- VideoToolbox adds its own after MaxKeyFrameInterval frames, set in VideoEncoder::Initialize and in
  encoder_helper/main.mm from the rate at connection.

They agree only while the rate stays as it was, and no keyframe is requested in between.

**Change**: KeyframeSchedule.h is the only timer. It uses the timestamps of the frames, not their count.
- A requested keyframe goes out at once and restarts the interval.
- If a forced keyframe does not come out within 0.25 s, the next frame is forced.
- The encoder keeps a limit of two intervals, in seconds only, as a safety net
  (EncoderKeyframeLimit.h). Without it, a fault in the timer would leave the stream without
  keyframes.

Updating MaxKeyFrameInterval on each rate change would still leave two timers.

**Evidence**:
- Simulated client, M4 Pro, 72 to 90 Hz, interval 2 s. Before: forced at frames 180, 360 and 540,
  and added by the encoder at 324, 504 and 684. Keyframes per 2 s: 2 before, 1 after. Time between
  them: 0.36 to 1.60 s before, 1.99 to 2.02 s after. A requested keyframe came out in 21 ms.
- Real Quest 3 over USB with the patch, eight runs at 90 and 120 Hz: 3395 of 3413 intervals without
  a request in between were 1.9 to 2.2 s long.
- There is no real run with the old timers that counts intervals in the same way.

**Compatibility**: runtime and encoder helper. No new setting, no protocol change. The keyframe interval
setting now means what it says.

**Upstream fit**: useful to everyone.

**Overlap** (checked 2027-01-01): no pull request found. Commits f7eefb2 (joins keyframe requests within
200 ms) and d8791de fit together with this. [PR 123](https://github.com/demonixis/oxrsys/pull/123) (merged 2026-12-31) should
make the rate change at the start rarer, but not the double timer after a requested keyframe or a
later rate change. We would port the patch to main first.

## quest-motion

Predict the aim pose with the grip, and follow the display rate of the headset.

This patch holds two separate fixes. They can be split: (A) is in TrackingReceiver::GetPredictedPose,
(B) is FollowDisplayRate, MeasureDisplayRateHz and VideoEncoder::SetFrameRate.

**Problem**:
- (A) A pointer ray lags behind the controller while the hand moves, although the controller model
  does not.
- (B) When the headset display runs at another rate than the stream, the headset repeats frames. To see
  it, compare the display rate on the headset with the rate in the WaitFrame pacing log line.

**Cause**:
- (A) GetPredictedPose predicts the grip pose but passes the aim pose through as received. It also
  derives velocity from the last two packets and ignores the velocity that the client measured.
- (B) The client reports its refresh rate at connection, before the panel has switched. The runtime
  keeps that rate, also when the rate changes later.

**Change**:
- (A) Grip and aim move as one rigid body, predicted from the measured velocity over the full horizon
  plus the age of the packet. Without the age, controllers jitter when the app and the headset run
  at different rates. Without a valid velocity, the difference between packets is used as before.
  Predicting the aim pose by itself would let it drift from the grip.
- (B) The runtime derives the display rate from the timestamps of the tracking packets, and changes the
  stream and the encoder to that rate. This needs no new message and covers later changes.

**Evidence**:
- (A) Simulated client, M4 Pro: the aim pose lagged 15 ms when sliding and 31 ms when turning.
  With the patch: 0 ms and 0 to 0.4 ms.
- (B) Real Quest 3 over USB, one run without the patch: display at 90 Hz, stream at 72 Hz, about 18
  repeated frames per second. An earlier run with both at 72 Hz had 2.6 per second.
  Simulated client, 72 to 90 Hz: 18 repeated frames per second fell to 0.1.
  In one real run the display fell from 90 to 72 Hz after the quick settings were opened, so the
  rate does change during a session.

**Compatibility**: runtime only. No new settings, no protocol change. Works with the stock client.

**Upstream fit**: (A) is useful to everyone with controllers. (B) is useful with changes, see below.

**Overlap** (checked 2027-01-01):
- (A) None found. This part can be taken alone.
- (B) [PR 123](https://github.com/demonixis/oxrsys/pull/123) (merged 2026-12-31) makes the client wait up to 500 ms for the new
  rate, which should cover the start of a session. [PR 16](https://github.com/demonixis/oxrsys/pull/16) (merged) also
  touches this. A change during a session remains. If that case matters to you, (B) should be rewritten
  on top of 123.

## quest-switch

Give an app the newest controller pose when it asks for the current time, and log less.

This patch holds two separate changes. They can be split: (A) is in InputManager, Space and
Session::GetMonotonicTime, (B) is StatusLog.h and the changed log levels.

**Problem**:
- (A) An app that locates a controller at the current time gets a pose predicted for the display time.
  A physics simulation or a gesture recorder needs the real pose, and cannot get it.
- (B) The terminal of the app fills with statistics, which hide the output of the app itself.

**Cause**:
- (A) Space::LocateSpace ignores its time argument for controllers: InputManager stores one predicted
  pose per frame.
- (B) Regular statistics are logged at info level, and the console shows info.

**Change**:
- (A) InputManager also keeps the newest received pose. LocateSpace returns it when the asked time is
  not later than now (WantsNewestPose). The display times of the last three frames still get the
  predicted pose, because they can already lie in the past when the app uses them.
  A full history for any past time would be more correct, but was not needed.
- (B) The console shows warnings and a few status lines ("vr: ..."). The log file gets every tenth
  statistics line, and each one that reports a problem. OXRSYS_VERBOSE=1 brings everything back.

**Evidence** (simulated client, M4 Pro):
- (A) At the current time, controllers went from about 30 ms ahead to about 3 ms behind.
- (B) In a 24 s test the terminal output fell from 229 to 11 lines, the log file from 234 to 85 lines.

No separate measurement on a real headset.

**Compatibility**: runtime only, no protocol change, no new setting in the file. (A) changes what an app
gets for times that are not later than now. (B) changes the default log levels, and anyone who reads
those logs will notice. OXRSYS_VERBOSE is new and off by default.

**Upstream fit**: (A) is useful to everyone, as the spec lets an app ask for the current time. (B) is
our taste; take it only if you like quieter logs.
When porting (A) to 1.4.0: LocateViews now calls inputManager_->Update(0.0f). Update must not store
a frame time of 0, or it pushes real frame times out of the list.

**Overlap** (checked 2027-01-01): none found.

## Controller tracking rate and prediction

These patches make sense only together. Take `tracking-rate` with `tracking-steady` and
`tracking-stops` folded in. The pair `client-sample-time` and `quest-time` comes first, because
`tracking-rate` builds on it.

### tracking-rate

Send controller poses as soon as the headset has them, not once per frame.

**Problem**: a controller follows the hand late and overshoots when the hand changes direction.

**Cause**: the client sends one TrackingPacket per display frame (XrApp::RunFrame), 72 to 120 times per
second. A Quest 3 has about 480 new controller poses per second. So the runtime predicts from a pose
that is several milliseconds old.

**Change**:
- A client thread notices new controller data (ControllerUpdateDetector.h). It asks for the pose at
  one fixed moment; the answer changes only with new data. It then sends a small ControllerSample.
- The runtime keeps 150 ms of samples (ControllerHistory.cpp), matches the two clocks, and predicts
  from the samples of the last 40 ms.
- The head stays in the frame packets, because its pose must match the display time.

A fixed high rate is also available, but it sends the same data twice or sends it late.

**Evidence** (real Quest 3 over USB, M4 Pro, 120 Hz, one run of 90 s):

| | before | after |
|---|---|---|
| controller poses per second | 120 | about 479 |
| age of the pose at frame start, typical | 5.9 ms | 1.3 ms |
| age of the pose at frame start, 95th percentile | 6.4 ms | 3.0 ms |
| prediction error, typical | 7.9 mm, 3.5° | 3.6 mm, 2.8° |
| prediction error, 95th percentile | 17 mm, 12° | 10 mm, 13.5° |

The 95th percentile of rotation got worse; `tracking-steady` and `tracking-stops`
deal with that.

**Cost**: about 8 % of one core on the headset and about 600 small packets per second.
In six later runs at 90 and 120 Hz, the typical age was 1.3 to 1.7 ms against 4.9 to 7.8 ms for the
poses in frame packets (medians of the log lines).

**Compatibility**: new setting input_rate = "auto" (default), 50 to 1000, or 0 for the stock behaviour.
USB only; over Wi-Fi nothing changes. Protocol: feature and capability bits 0x10000000, TCP record
0x00C0, and the rate in ServerAnnounce::reserved.

**Upstream fit**: useful to everyone on USB, but it is large. Take it together with tracking-steady and
tracking-stops, and with bits that you assign.

**Overlap** (checked 2027-01-01): [lab/f6-tracking-rate](https://github.com/ivan-brko/oxrsys/tree/lab/f6-tracking-rate) sends three
samples per refresh, each a whole packet with the head, already predicted by the headset. It is a
branch, not a pull request, and belongs to the work in
[issue 121](https://github.com/demonixis/oxrsys/issues/121). That issue is the best place to agree on one design.

### tracking-steady

Stop a pointer ray from shaking: predict turns more carefully.

**Problem**: with `tracking-rate`, a pointer ray shook and overshot when the wrist turned.
Stock OXRSys does not have this fault, as it does not have that prediction.

**Cause**: ControllerHistory extrapolated the acceleration of a turn over the whole horizon, about
40 ms. A wrist changes direction faster than that, and a ray magnifies each error in angle.

**Change**, for rotation only:
- No acceleration. The velocity comes from a line through the last 20 ms.
- 80 % of the horizon.
- The prediction fades out while the controller is nearly still (below 0.5 rad/s).

Position keeps its acceleration, as it did not overshoot visibly. A smoothing filter was not used,
because it adds delay to every movement.
New setting prediction_strength, 0.0 to 1.0, scales the whole prediction.

**Evidence** (real Quest 3 over USB, M4 Pro, one recording of about 2 min; both versions computed from
the same movement; error at the tip of a ray 2 m long):

| | before | after |
|---|---|---|
| hand still | 10 mm | 3 mm |
| slow movement | 39 mm | 19 mm |
| fast movement | 219 mm | 144 mm |
| stops | 288 mm | 151 mm |
| typical error | 24 mm | 20 mm |
| 95th percentile | 275 mm | 273 mm |

**Compatibility**: runtime only, no protocol change. prediction_strength is 1.0 by default and has no
effect with input_rate = 0.

**Upstream fit**: a part of `tracking-rate`. Fold it in there.

**Overlap** (checked 2027-01-01): none found beyond that of tracking-rate.

### tracking-stops

Predict a turn less while it slows down.

**Problem**: with `tracking-rate` and `tracking-steady`, a pointer ray still runs
past its target when the hand stops a fast turn.

**Cause**: the prediction uses the present speed of the turn for the whole horizon, but the hand is
already braking.

**Change**: ControllerHistory::UpdateBraking measures how fast the turn slows down over the last 40 ms
and shortens the prediction to match. It reacts within about 10 ms and recovers over about 30 ms.
Full use of the deceleration was not chosen: that is the extrapolation that shook the ray before.

**Evidence** (real Quest 3 over USB, M4 Pro; computed from recordings; tip of a ray 2 m long):
- Two recordings: wobble at stops 154 to 114 mm and 151 to 119 mm. 95th percentile of the error 272
  to 216 mm and 279 to 221 mm.
- Third recording, compared with the corrected poses of the headset: stops 85 to 64 mm (57 mm with
  no prediction at all), typical error 44 to 35 mm.
- Cost in the first two: 3 to 5 % more typical error at the start of a swing, and 5 to 8 % more
  change from frame to frame.

**Compatibility**: runtime only, no setting here (`tuning-live` adds prediction_braking), no
protocol change.

**Upstream fit**: a part of `tracking-rate`. Fold it in there.

**Overlap** (checked 2027-01-01): none found beyond that of tracking-rate.

### client-sample-time

Client half: sample controllers at the current time instead of the display time.

**Problem**: the stock client can only send controller poses that the headset has already predicted for
its display time. The runtime then predicts again on top of that. An app that needs the real hand
position, for example for physics, cannot get it.

**Cause**: BuildTrackingPacket in XrApp.cpp locates controllers and hands at predictedDisplayTime.

**Change**: when the runtime asks for it with a feature bit, the client locates controllers and hands at
the current time. It gets that time from XR_KHR_convert_timespec_time. It also sends how long before
the display time the poses were taken, so that the runtime can predict the whole way in one step.
The head still uses the display time, because reprojection depends on it.

**Evidence** (simulated client, M4 Pro; poses sampled 25 ms before display):
- With prediction in the runtime, controllers land within 1.3 ms of the place they had before.
- Without prediction, the app gets poses about 30 ms older than with the display-time setting, which
  is the real hand position instead of a guess.

No separate measurement on a real headset.

**Compatibility**: no change until the runtime sets the feature bit. It needs the protocol changes in
`quest-time` and does not compile without them, although that file comes later in
alphabetical order.

**Not for upstream**: this patch also renames the Android app (application ID, label, and the name of
the USB permission action), so that it installs beside the stock client. Leave out build.gradle.kts,
NativeActivity.java and strings.xml.

**Upstream fit**: useful with changes, together with `quest-time`. Its value is largest with
the tracking patches, which predict from measured poses.

**Overlap** (checked 2027-01-01): none found.

### quest-time

Runtime half: setting and protocol for controllers sampled at the current time.

**Problem**: controller poses are predicted twice, once by the headset up to its display time and once
by the runtime. The runtime cannot see the first prediction, so it cannot undo or improve it.

**Cause**: TrackingPacket has one timestamp, the display time, for all poses. It does not say when the
controllers were sampled.

**Change**:
- New setting controller_sample_time = "display" (default, as before) or "current".
- With "current", the runtime sets a feature bit. The client (`client-sample-time`) then
  samples at the current time and sends the lead to the display time in controllerSampleLeadMs.
- GetPredictedPose adds that lead to the horizon of the controllers only.

A lead in the packet was chosen over a fixed offset in the settings, because it changes per frame.

**Evidence**: see `client-sample-time`; both were measured together. Unit tests cover the
packet layout, the setting and the prediction.

**Compatibility**:
- The default behaves as before. An old client ignores the bit, and the runtime logs a warning.
- Protocol: feature and capability bits 0x80000000, tracking flag 0x80000000, and two 4-byte fields
  at the end of TrackingPacket.
- 1.4.0 puts leftHandJointOrientations at the same offset, so the two fields need another place.

**Upstream fit**: useful with changes (new place in the packet, bits that you assign). It makes sense
only together with the client half.

**Overlap** (checked 2027-01-01): none found. We would port the pair only if you want it.

### tuning-live

Change prediction, input rate and frame timing while connected.

**Problem**: to compare two values of a setting from the patches before this one, the user must
reconnect. The comparison then comes too late to feel a small difference.

**Cause**: those patches read their settings, and announce their features, only at connection.

**Change**:
- The runtime applies prediction_strength, prediction_braking, input_rate and frame_timing when the
  settings file is reloaded.
- The prediction changes smoothly over 0.3 s, so that the controller does not jump.
- The runtime always announces the features. With input_rate = 0 the client still sends samples, and
  the runtime ignores them. A message to stop the client was not worth the extra protocol.
- New setting prediction_braking = true switches the change of `tracking-stops`.

**Evidence**: simulated client, M4 Pro: each change took effect in less than 1 s. No measurement on a
real headset.

**Compatibility**: no protocol change. It touches only settings that our patches add.

**Upstream fit**: mostly for our app, which has a settings panel. Useful only if the tracking patches
are taken.

**Overlap** (checked 2027-01-01): none found.

## Frame timing

`uneven-encoding` corrects `stream-timing`. Read them as one change.

### stream-timing

Keep the app's frames in step with the headset display.

**Problem**: the headset repeats some frames and skips others although both sides run at the same
nominal rate. Staleness counts in the client latency report show it. It comes in spells, when new
frames arrive close to the moment the headset needs them.

**Cause**: Session::WaitFrame paces the app with the Mac clock. That clock and the headset display drift
against each other, so the arrival time slowly moves across the deadline of the headset.

**Change**:
- The client reports for each frame how long it was ready before it was needed (DisplayTiming.h).
- FramePhaseLock.h changes the period of WaitFrame by at most 0.4 % to hold a small, steady margin.
  A small change of the period keeps the motion of the app smooth; moving single frames would not.
- After a hitch, WaitFrame skips whole frames, so that it keeps the phase.
- Separate change: the client sends tracking before it draws the video image. By estimate this makes
  poses about 1 ms newer. It can be taken alone.

**Evidence**:
- Real Quest 3 over USB, M4 Pro, 120 Hz, one run each:

  | | lock on (177 s) | lock off (116 s) |
  |---|---|---|
  | repeated frames per second | 0.5 | 2.0 |
  | worst second | 7 | 22 |
  | seconds with 5 or more repeats | 6 | 17 |
  | age of the shown frame | 11.1 ms | 11.4 ms |

- Simulated client with 0.02 Hz difference, 2.5 min each: 0.2 against 2.3 repeats per second.

**Limit**: the lock does not hold under load. In eight later runs with heavy scenes (Quest 3, 90 and
120 Hz, with `uneven-encoding`), it was locked in only 192 of 688 reports, and most runs
had many repeated frames. Do not read the table as a general result.

**Compatibility**: new setting frame_timing = "headset" (default) or "mac" (as before). With a client
that does not report timing, the runtime paces as before. Protocol: capability bit 0x40000000 and
control message 0xC0.

**Upstream fit**: useful with changes. Fold in `uneven-encoding`, which fixes a fault in this
patch. The result under load needs work first.

**Overlap** (checked 2027-01-01):
- [PR 22](https://github.com/demonixis/oxrsys/pull/22) (closed without merge 2026-10-03) paced frames against the headset
  clock too. The maintainer asked for a rebase, and no reply was seen.
- Branches lab/f8-phase-sync-mac, lab/f8-phase-sync-quest and lab/phase-lock-v3f of
  [ivan-brko/oxrsys](https://github.com/ivan-brko/oxrsys) work on the same goal. They are described in
  [issue 121](https://github.com/demonixis/oxrsys/issues/121) (open). They use another message, a margin of 1 to
  5 ms, and stop trying when the lock does not help.
- [PR 120](https://github.com/demonixis/oxrsys/pull/120) (draft) uses the same capability bit 0x40000000.

Issue 121 is the best place to agree on one design. Our measurements can go there.

### uneven-encoding

Fix the frame timing lock when encoding time varies a lot.

**Problem**: with `stream-timing`, the lock sometimes steered the wrong way and caused
repeated frames instead of preventing them. Stock OXRSys does not have this problem.

**Cause**: FramePhaseLock.h averaged the slack of frames on a circle of one period. When encoding times
differ by more than half a period, such an average points to a wrong place.

**Change**: the slack is unwrapped first. The repeated and skipped frames in the reports show when a
frame moved into another period. A longer average would only have hidden the fault and reacted later.

**Evidence**:
- Simulation with uneven encoding times, worst case: 9.2 repeated frames per second fell to 0.03.
- Real Quest 3 over USB, first 45 s of one run each: about 5.1 per second before, 2.4 after. The
  encoding time was steadier in the second run, so this is not a clean comparison.

**Limit**: the lock still does not hold under load, see `stream-timing`.

**Compatibility**: changes only the lock. No setting, no protocol change.

**Upstream fit**: only as a part of `stream-timing`. Fold it in there.

**Overlap** (checked 2027-01-01): see `stream-timing`.

## zz-zerolatency

Ask the headset decoder for low latency, and try low-latency rate control on the Mac.

This patch holds two separate changes: (A) VideoDecoder.cpp in the client, (B) Config and
VideoEncoder.mm in the runtime.

**Problem**: decoding on the headset takes a large part of the total delay.

**Cause**:
- (A) VideoDecoder::Initialize sets the low-latency key of the Qualcomm decoder for H.264 only, and
  does not say how fast the decoder should run. HEVC is the default codec.
- (B) No fault. VideoToolbox has a low-latency mode for rate control that the runtime does not use.

**Change**:
- (A) The low-latency key is set for HEVC too, and operating-rate asks for the highest clock.
- (B) New setting low_latency_rate_control turns the VideoToolbox mode on.

**Evidence**:
- (A) Real Quest 3 over USB, 120 Hz, 1520x1680 per eye, one run each: the median decode time was
  14.25 ms before and 10.88 ms after. The bitrate (50 and 100 Mbit/s) and the scene differed, so
  this is a hint and not a clean comparison. Heat and battery use were not measured.
- (B) Simulated client, M4 Pro: the stream fell from 90 to 44 Hz. This is why it is off by default.

**Compatibility**: (A) has no setting. Tested on Quest 3 only; other decoders should ignore the vendor
key. (B) is off by default. No protocol change.

**Upstream fit**: (A) is useful to everyone with a Quest, after a clean measurement. (B) is not useful.

**Overlap** (checked 2027-01-01):
- (A) [PR 50](https://github.com/demonixis/oxrsys/pull/50) (merged) set these keys for H.264 only. It says that HEVC already decodes in 8 to 11 ms
  without them, over Wi-Fi at 30 Mbit/s. Branches
  lab/q1-lowlatency-decoder and lab/q2-operating-rate of [ivan-brko/oxrsys](https://github.com/ivan-brko/oxrsys) do the
  same for HEVC. [issue 121](https://github.com/demonixis/oxrsys/issues/121) (open) reports 6.8 to 3.4 ms with
  them and a low-latency decoder component. Our result belongs there.
- (B) [PR 75](https://github.com/demonixis/oxrsys/pull/75) (merged) did this and [PR 87](https://github.com/demonixis/oxrsys/pull/87) reverted it. We do not
  propose (B).

## settings-file

Read settings from a file the app names, and report lines that are not understood.

**Problem**:
- (A) An app that ships with its own runtime cannot bring its own settings. It would have to change the
  settings of the user's installed OXRSys.
- (B) A typing error in the settings file has no effect and no message.

**Cause**:
- (A) Config.cpp looks for the file in two fixed places and writes logs to one fixed place.
- (B) ParseConfigToml skips unknown keys and invalid values silently.

**Change**:
- (A) OXRSYS_CONFIG_FILE names the settings file and replaces both places. OXRSYS_LOG_DIR moves the
  logs. runtime_status.json stays where it was, because OXRSys Home reads it there.
- (B) ParseConfigToml collects lines it does not understand. They are logged with their line number,
  but only when OXRSYS_CONFIG_FILE is set.

**Evidence**: unit tests only.

**Compatibility**: no change unless one of the two variables is set. No protocol change.

**Upstream fit**: useful to everyone who ships OXRSys with an app. (B) could help all users if it also
reported on the default file.

**Overlap** (checked 2027-01-01): [PR 112](https://github.com/demonixis/oxrsys/pull/112) (open, last activity 2026-11-27, no
review seen) adds the same variable with the same name. It is smaller, and it also picks up a
changed variable on reload. A second pull request makes no sense. OXRSYS_LOG_DIR and the
report of unknown lines could be added to 112.

## zz-headset-audio

Play the app's sound on the headset.

**Problem**: the sound of an app plays on the Mac, not on the headset.

**Cause**: OXRSys has a headset_audio setting and a capability bit for audio, but no code that sends or
plays it.

**Change**:
- New OpenXR extension XR_OXRSYS_headset_audio with one function, xrSubmitHeadsetAudioOXRSYS. The
  app gives 48 kHz stereo floats. The answer says whether a headset plays them, so that the app can
  play them itself if not.
- AudioSender sends 16-bit blocks over the control channel from its own thread, so the app never
  waits. It drops the oldest blocks when more than 20 wait.
- AudioPlayer in the client plays them with AAudio.

Capturing the system audio of the Mac would need no change in apps, but it needs a permission and
also captures other apps.

**Evidence**: one automatic check that the sound reaches a simulated client. Delay, dropouts and the
effect on the video stream were not measured.

**Compatibility**: the default of headset_audio changes from false to true. Nothing is sent unless an
app uses the extension and the client reports that it can play audio. Protocol: control message
0x90. The sound shares a connection with the control messages.
AudioPlayer.cpp, AudioPlayer.h, AudioSender.cpp and AudioSender.h have no SPDX line yet; they are
offered under MPL-2.0 like the rest.

**Upstream fit**: useful with changes. The extension name uses your vendor tag without your approval, so
it is a proposal only.

**Overlap** (checked 2027-01-01):
- [PR 120](https://github.com/demonixis/oxrsys/pull/120) (draft) also accepts stereo sound from the app, on port 9947, and
  plays it with AudioTrack. Its author says that this part could be separated.
- [lab/headset-audio](https://github.com/ivan-brko/oxrsys/tree/lab/headset-audio) plays sound with AAudio, also on port 9947.

With ours, three designs exist. We offer the extension as an idea, not as another pull request.

## stream-rate-notice

Tell the user once which display rate the headset really uses.

**Problem**: a user sets 120 Hz, the headset runs at 90 Hz (for example to save power), and nothing says
so on the terminal.

**Cause**: the runtime knows the rate it asked for, and logs rates only among other statistics.

**Change**: DisplayRateNotice.h prints one status line, "asked for X Hz, runs at Y Hz", after the
measured rate held for four checks in a row, about 4 s. It prints again only after a change. The
wait avoids a false message while the panel switches.

**Evidence**: unit tests. In the logs of real Quest 3 sessions the line appears once per connection with
the right rates; in those sessions the rate asked for and the real rate were equal.

**Compatibility**: runtime only, one more log line. No setting, no protocol change.

**Upstream fit**: a small convenience. Useful with changes, as it builds on two other patches.

**Overlap** (checked 2027-01-01): none found. It makes sense only with part (B) of quest-motion.

## Measuring tools

We used these to get the numbers in this file.

### tracking-probe

Measure how often the headset has new controller and hand poses.

**Problem**: OpenXR does not say how often tracking has new data, or what a pose request costs. Without
that, a sampling rate can only be guessed.

**Cause**: no fault in OXRSys. xrLocateSpace extrapolates every answer, so each request returns a new
pose even when the runtime has no new data.

**Change**: with input_probe = true, a thread in the client (InputProbe.cpp) measures once per
connection. It asks repeatedly for the pose at one fixed moment: that answer changes only when new
data has arrived. It also measures the cost of a request and how long past poses are corrected.
Vibrations guide the user through four stages. The results are text lines in the runtime log.

**Evidence** (real Quest 3 over USB, one run):
- About 480 new poses per second for each controller, about 2 ms apart.
- A pose request takes 6 to 9 us typically, 467 us at worst. None of 9,000 ticks was missed.
- Poses are still corrected for about 11 ms after their time.

**Limit**: the user did not feel the vibrations in that run, so the results cannot be matched to the
stages "still", "slow" and "shaken".

**Compatibility**: off by default. Protocol: feature and capability bits 0x20000000, control message
0xC1.

**Upstream fit**: a developer tool, not needed upstream. The numbers may be more useful than the code.

**Overlap** (checked 2027-01-01): none found. The numbers fit into
[issue 121](https://github.com/demonixis/oxrsys/issues/121).

### tracking-trace

Record controller poses, with the corrected pose the headset reports later.

**Problem**: a prediction can only be judged against the true pose, and the log has only summaries.

**Cause**: no fault in OXRSys. The headset corrects its poses for some milliseconds after their time, so
the first answer is not the best reference.

**Change**: with the environment variable OXRSYS_INPUT_TRACE set to a path, the runtime writes each pose,
frame and clock match to that file. The client asks again for each pose 20 and 40 ms later and sends
the result. Two times were chosen to check that the first is late enough.

**Evidence** (real Quest 3 over USB, M4 Pro):
- A pose asked for at the current time differs from the corrected one by 0.03 to 0.07 mm typically,
  and by 0.10 to 0.28 mm at the 95th percentile. Rotation: 0.01 to 0.07 degrees typically.
- Poses are settled after 20 ms.
- The sampling thread on the headset goes from 8 % to 12 % of a core while recording.

**Compatibility**: off unless the variable is set. USB only. Protocol: feature and capability bits
0x08000000, TCP record 0x00C1.

**Upstream fit**: a developer tool for work on prediction. Useful only with `tracking-rate`.

**Overlap** (checked 2027-01-01): none found.

## video-sizes

Log the size of keyframes and of the frames between them.

**Problem**: keyframes that are much larger than other frames arrive late. The log did not show their
size.

**Cause**: StreamingServer logged times and the total bitrate, but no size per frame.

**Change**: FrameSizes.h writes one log line per keyframe, with its size and that of the other frames
since the last one.

**Evidence**: unit tests. The line appears in the logs of real Quest 3 sessions.

**Compatibility**: runtime only, one more log line per keyframe. No setting, no protocol change.

**Upstream fit**: low, upstream now has most of it.

**Overlap** (checked 2027-01-01): [PR 119](https://github.com/demonixis/oxrsys/pull/119) (merged 2026-12-31) logs the smallest,
middle and largest frame size. This patch is no longer needed.

## How to apply

Use a clean checkout of the base commit. The patches apply in alphabetical order:

```
git checkout bacca67c767b6f0d06ab85eb6b3c7b942a719b5e
git apply /path/to/patches/oxrsys-*.patch
```

`git apply` ignores the text above the first `diff` line of each file. Build only with the whole set:
`client-sample-time` uses a definition from `quest-time`.

Capability bits, message numbers and the extension name were chosen by us, without a reservation in
the OXRSys protocol. Comments that start with "goingraw:" carry the name of our app.

## Licence

The patches are offered under [MPL-2.0](https://www.mozilla.org/MPL/2.0/), the licence of OXRSys.
This includes the four new files in `zz-headset-audio` that have no SPDX line.
