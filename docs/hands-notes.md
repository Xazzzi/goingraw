# VR Hands, Grips & Arm IK — Findings & Next Steps

## Asset & Skeleton Conventions (`left.glb` / `right.glb`)
- Source: W3C WebXR `@webxr-input-profiles/assets` `generic-hand` (MIT), downloaded by `scripts/setup.sh` into `.deps/assets/hands/{left,right}.glb` and embedded via `build.zig`.
- 1,360 vertices, 6,942 indices, 25 canonical joints (`0=wrist`, `1..4=thumb`, `5..9=index`, `10..14=middle`, `15..19=ring`, `20..24=pinky`). Left GLB stores joints in exact reverse order (`24 - canonical`).
- Native hand frame matches Goingraw: `+X` dorsal (right hand), `+Y` wrist (`(0.0385, 0.056, 0.0104)`), `-Y` fingertips, `-Z` thumb side, `+Z` pinky side.
- Measured palm surface on right hand: `X ≈ +0.016 m` (facing `-X`). Seat palm flush against a handle of half-thickness `rx` via `H_hand = (0.016 - rx, -0.014, +0.010)`.
- Joint flexion: `-flex` around local `+X` curls both fingers and thumb inward on both hands.
- Thumb opposition (`docs/hands.pdf`, Taylor & Schwarz p. 32): CMC requires **palmar abduction** (`+Y` by `splay_sign * thumb_abduct`) + **axial pronation** (`+Z` by `splay_sign * thumb_roll`) + **flexion** (`-thumb_cmc` around `+X`) so the thumb pad rotates 45–60° to oppose the fingers.

## What's Implemented (`figure.zig`, `grips.zig`, `body.zig`)
- **HL: Alyx curl-to-contact solver (`figure.solveGrip`):** Sequential `MCP -> PIP -> DIP` binary-search curl against per-tool analytical `GripCollider` primitives (capsules / rounded boxes) with soft-tissue compression radii (`6.8 / 6.0 / 5.2 mm` for fingers, `11.0 / 9.5 mm` for thumb) and thumb-vs-index/middle self-collision.
- **Trigger & nozzle targeting:** Pistol tools aim the index distal pad at `trigger_pos` (animating with `h.now.trigger`); spray can arches the index pad onto the top nozzle; pencil uses a tripod writing grip.
- **Seamless wrist & upper-body IK (`body.solveArm` + `figure.skin`):**
  - GLB wrist cuff vertices (`y > 0.040`) smoothly bend onto `forearm_dir_local` around `wrist_pos` and tuck inside the forearm/wristband (eliminating the chopped-off wrist rim).
  - Forearm loft is twist-aligned (`stretchAligned`) to the hand's dorsal axis.
  - `solveArm` estimates torso yaw, adds clavicle protraction/elevation, and drives the 2-bone elbow pole from the hand's natural forearm axis (~12° resting dorsiflexion, 72%) blended with a gravity/outward bias (28%) and ribcage clearance.
- **Angle grinder:** Rolled `+105°` (`tool_tilt`) so the guard shields the player and the spinning disc faces down/away; `discAt` (`tests.zig`) and `saw` (`tutorial_tests.zig`) read `grips.of(.grinder)`.

## Findings & Ideas for Tomorrow
1. **Verify final `scanner`, `cable`, `spray` renders in `out/pov/`:** The last tweaks moved `scanner` down/back so the thumb starts clear of the screen housing, removed the oversized upper box collider on `cable`, and centered the `spray` index distal pad on the nozzle. Re-check `out/pov/{scanner,cable,spray}.png`.
2. **Initial hand placement vs. thumb opposition:** Where a grip still looks awkward, it is almost always because the initial `seatPalm` offset places the thumb CMC/MCP on the same side as the fingers or already intersecting the tool housing. Fix the initial `pose` (so thumb starts cleanly on the opposite side of the handle from the fingers) rather than forcing larger thumb angles.
3. **Short/stubby handles (`scanner`, `cable`, `tape`):** Consider slight handle lengthening or dedicated palmar/pinch anchors if they still feel cramped in headset testing.
4. **Live world-part grip solving:** `h.hold != null` currently uses the parametric fallback `figure.gripPose(0.022, null)`. Wiring `figure.solveGrip` against the grabbed part's box/cylinder shape in `body.targetPose` will give arbitrary picked-up parts the same HL: Alyx finger wrapping.
5. **Visual polish:** Bare untextured skin highlights minor seams; adding subtle workshop gloves (or a vertex-colored/textured hand shader) would elevate visual fidelity further.
6. **POV render helper:** Run `zig build run -- held` (needs `BypassSandbox: true` for `zig`) to regenerate all 18 POV shots in `out/pov/`.
