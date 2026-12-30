# goingraw

A vibecoded VR construction yard demo for Meta Quest 3, rendered on a Mac.

Weld parts, add joints, motors, engines, wires and pipes, then drive, walk or run what you built.

![The yard: a crane, a gear train, a workbench, a cart, a mecha and a house with a garage](docs/images/yard.jpg)

## Builds

| | |
|---|---|
| ![Buggy](docs/images/buggy.jpg) Buggy with an engine, suspension and steering | ![Mecha](docs/images/mecha.jpg) Mecha that walks and grabs, and a crane |
| ![Gear train](docs/images/gears.jpg) Gears on a motor, and an engine that turns a wheel | ![House](docs/images/house.jpg) House with a garage |

These are ready-made: press X, then Assets, Machines or Build. Or cut, drill, weld and bolt your own:

![Cutting a steel block with the angle grinder](docs/images/cut.jpg)

## Start on the headset

You need Apple Silicon, macOS 26+, Zig 0.17.1, CMake, Xcode, `adb`, and a Quest 3 in developer mode.

1. Once: run `scripts/setup.sh`, then `scripts/build-quest.sh`.
2. Connect the headset by USB and allow USB debugging in it.
3. Once, and after each change to the headset app: `adb install -r out/goingraw-quest.apk`
4. On the Mac: `zig build run -- vr`
5. In the headset, open "OXRSys goingraw".

Ctrl-C ends it. Add `--window on` to see the left eye's view on the Mac.

The first start opens a tutorial that ends with a cart you build and drive. Later it is under X, World, Tutorial.

## Controls

![Your controllers](docs/images/guide-controllers.png)

![Pick from a ring](docs/images/guide-ring.png)

![Every control at a glance](docs/images/guide-glance.png)

## More

- [Player manual](docs/MANUAL.md): every tool, joints, wiring, houses, blueprints.
- [Developing](docs/DEVELOPING.md): commands, settings, tests, packaging.
- [Design](docs/DESIGN.md): how it works inside.
