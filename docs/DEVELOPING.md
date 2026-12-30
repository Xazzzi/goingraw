# Developing

```bash
scripts/setup.sh
zig build run            # a window on the Mac
zig build run -- vr
zig build test
```

The build checks safety and optimises by default; `-Doptimize=debug` turns optimisation off. The design is in [DESIGN.md](DESIGN.md).

- `desktop` (default) opens a window. `--frames N` exits after N frames and `--capture` saves the last one.
- `vr` streams to a headset through OpenXR until Ctrl-C.
- `vr --window on` opens the window on the Mac. It takes a half-size copy of the left eye's picture, up to 60 a second, and skips pictures rather than hold up the headset. Closing it turns it off; while it is covered or minimised nothing is copied. The code is in `native/mirror.mm` and `native/mirror.cpp`.
- `vr --prediction off` asks the OpenXR runtime for controller poses at the current time, not at the frame's display time. Rays are white while it is off. It needs `XR_KHR_convert_timespec_time`.
- Ray steadying is off at first. `vr --steady 40` holds the aim rays still while they tremble inside a ping-pong ball, 40 mm wide, at arm's length. Slow aiming then feels as if the ray had mass. Larger movements pass through without delay, and the controller box always shows the tracked pose. In the code, `Steadier` in `src/pointer.zig` takes a size for each ray and frame, and changes of size are smooth.
- X, World, "Display settings" shows a settings panel with the settings below, the display's real rate, the frames rendered per second, the GPU and CPU time per frame and the runtime. While it is up, a thumbstick picks a row (up, down) and changes it (left, right), and you cannot walk. `vr --panel on` starts with it shown.
- Changes in the panel last until `vr` ends. They go into a copy of the settings file, `oxrsys-live.toml` in the log folder, which the patched OXRSys rereads. Your settings file stays as it is. With another runtime the panel has only prediction and ray steadying.
- `controller_sample_time = "current"` in `config/oxrsys.toml` makes the headset sample the controllers at the current time, not at the frame's display time. It needs the "OXRSys goingraw" headset app and a restart of `vr`.
- `frame_timing = "headset"` keeps the Mac's frames in step with the headset's display, so that the two clocks do not drift apart. `"mac"` lets them run freely. It needs the same headset app.
- `input_rate = "auto"` sends controller poses whenever the headset has new ones, apart from its frames. A number is a fixed rate per second; `0` uses only the poses that come with the frames. The log compares how old they are and how far predictions miss.
- `prediction_strength` from 0.0 to 1.0 sets how much of a controller's motion is predicted while prediction is on. Less is calmer and lags more. `prediction_braking = true` predicts turns less while they slow down, so that rays overshoot less at a stop. Neither has an effect with `input_rate = 0`.
- `OXRSYS_INPUT_TRACE=<file>` records the controller poses for replaying predictions. The headset also looks each pose up again 20 and 40 ms later, when it has corrected it.
- `input_probe = true` measures how often the headset has new poses, once per start of `vr`. Hold both controllers. One buzz: keep still. Two: move slowly. Three: shake. A long one: put them down and show your hands. The terminal shows the result.
- `vr` shows the display rate asked for and the real one a few seconds after the headset connects.
- `scripts/build-quest.sh` builds that app as `out/goingraw-quest.apk`; `adb install -r out/goingraw-quest.apk` installs it beside the official one. The first run downloads 1.6 GB of Android tools into `.deps/android` and accepts the Android SDK licence.
- `vr --verbose` brings back the full output on the terminal and in the log, `out/oxrsys-runtime.log`.
- `eyes` renders both eyes offscreen to `out/left.bmp` and `out/right.bmp`, and close views such as `out/cuts.bmp`, without OpenXR.
- `vr` uses the patched OXRSys runtime inside the app; set `XR_RUNTIME_JSON` to use another one. The headset needs the matching OXRSys app. After a change in `.deps/oxrsys`, run `scripts/setup.sh`, then `zig build`.
- Stream size, refresh rate and bitrate are set in `config/oxrsys.toml`; `.deps/oxrsys/runtime/oxrsys-runtime.toml` lists every setting. Restart `vr` after a change. `vr --config FILE` or `OXRSYS_CONFIG_FILE` chooses another file, and `OXRSYS_LOG_DIR` another log folder.
- The app in `zig-out` reads `config/oxrsys.toml` and logs to `out/`. A copy elsewhere uses the settings it was built with, `Contents/Resources/oxrsys.toml`, and logs to `~/Library/Logs/Goingraw`. `vr` prints the file in use.
- The patched OXRSys reads its usual `~/Library/Application Support/OXRSys/oxrsys-runtime.toml` for other apps only. An unpatched OXRSys ignores `config/oxrsys.toml`; with any other runtime `vr` does not need it.
- `tests/vr/run.sh` is a smoke check of `vr` against a stand-in headset on this Mac. `tests/vr/run.sh --alone` does so with a copy of the app that cannot read this project. It checks that the stream keeps up, that the picture shows sky, grass and both controllers where they are, and that the panel's changes arrive. Only one run at a time. Measure timing, latency and smoothness on the real headset only.
- `zig build` makes `zig-out/Goingraw.app`, which carries its own Vulkan loader, OpenXR loader, KosmicKrisp and OXRSys runtime, and ignores other drivers. It runs without this project.
- Before you give the app to others, read `Contents/Resources/licenses/NOTICE.md` in it. A new Vulkan SDK version needs new texts in `bundle/licenses`. OXRSys is under MPL-2.0: tell people that the notice says where its source is, and keep that source and our patches available.
- For Vulkan validation, set `VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation` and `VK_LAYER_PATH=$PWD/.deps/vulkan/macOS/share/vulkan/explicit_layer.d`.

`src/` is the Zig renderer and `native/` is the C layer over NVRHI, Vulkan, OpenXR and Cocoa.
