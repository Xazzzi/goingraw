# goingraw: VR construction sandbox

## Goal
A playable VR MVP on Quest 3. The player builds things from parts, welds them, connects them
with joints, and the physics makes them work: cars, mechanisms, mechas, houses and garages in first person.

## Vocabulary
- part: one rigid piece from the catalog (beam, plate, wheel, engine, wall ...), with size and material
- weld: a rigid link; welded parts form one assembly
- assembly: one physics body
- joint: a moving link between two assemblies (hinge, slider, spring, strut, ball, bearing, rope, fixed)
- walker: a machine with legs, which are chains of servos bound to "gait"
- shaft power: rotation and torque that passes through shafts, gears and engines
- wire: electric link; pipe: fluid link
- belt: one loop over two or more pulleys; span: its run from one pulley to the next
- pulley: a part that carries a belt; gears, wheels and rods serve too
- tool: a thing held in the hand (welder, wrench ...); mode: what its trigger does
- chord: grip and trigger of one hand pressed together
- ring: the sectors around a hand, shown while its chord is held: tools on the right (`ring.zig`), building stock on the left (`build_ring.zig`)
- grip: how a tool sits in the hand, by its handle (`grips.zig`)
- base: the part that carries the mirror planes and the radial axis
- mark: a pencil dot, tape length or angle left on a part or the ground
- cost: price of all parts and joints in the world
- blueprint: a saved copy of something built, which can be stamped into the world again
- anchored: an assembly fixed to the world (buildings)
- piece: one of the two parts a cut leaves
- hole: a round hole drilled right through a part
- bevel: a chamfer ground along an edge of a part
- bit: the drill size
- sheet: a thin panel in a standard size
- land: the ground of the world, a heightfield
- plot: the flat part of the land at y = 0 where the game starts
- track: the dirt road that loops from the plot through the hills
- tutorial: a separate world where the player builds a cart, step by step
- step: one thing the tutorial asks for, shown on its TV
- pad: the marked plate over which the tutorial's lever brings the next part
- handle: a grip point of the shape tool that changes one dimension when dragged
- module: tooth size, the pitch diameter divided by the tooth count
- coat: the paint sprayed on one face of a part
- decal: a ready-drawn mark stuck on a face

## Modules (one owner each)
| Path | Content |
|---|---|
| `native/gr*`, `shaders/`, `src/render/` | renderer; `src/render/scene.zig` is the only interface the game sees |
| `native/phys/`, `src/phys.zig` | C shim over Jolt Physics, own CMake project in `.deps/build-phys` |
| `src/game/` | parts, assemblies, joints, wiring, piping, buildings, tools, menus, save/load; no GPU or OpenXR calls |
| `src/terrain.zig` | the land's heights, track, trees and boulders; read by physics, game and renderer |
| `native/xr.*`, `src/main.zig`, `src/input.zig` | headset, frame loop, input |

`src/game` takes an `Input` (head, hands, buttons, sticks, dt) and fills a `render.Scene`, so tests can
script a player without a headset.

## Space
World = metres, Y up, the plot at y = 0. Tracking uses the OpenXR STAGE space; `world_from_stage` is the
player rig (walking, turning, sitting in a seat). Without STAGE, place the floor 1.6 m below the head.

## Land
- `terrain.zig` makes it once, the same every run: 512 x 512 samples, 1 m apart. Saves do not hold it.
- The plot is exactly flat within 30 m of (-1, -4), so things saved on the flat yard keep their places.
  Loading lifts loose things that a hill now covers; anchored ones stay where they are.
- Physics is a Jolt heightfield on the same samples and triangles. Trees and boulders are one static body.
- `walk.zig` stands the player on the land; trunks and boulders stop it. Snapping, ghosts, ropes and jets
  take `terrain.height` as the floor.
- `render/land.zig` draws patches of 32 x 32 quads, 1 m near and coarser with distance, with skirts over
  the seams; the vertex shader reads the heights. Wooded hills and a mountain range stand beyond the land.
- `land.glsl` and `scene.frag` blend grass, dirt, gravel and rock by place, slope and track, and show two
  shifted copies of a texture by a slow noise so that no tile repeats. Fine normals end at 22 m.
- Pebbles within 40 m are placed by cell, not behind the player, and not under floors.
- Near trees cast sharp shadows; the far maps below hold those of the whole land and all trees.

## Plants
- `trees.zig` grows eight species of trees and bushes: bark tubes and leaf cards, at three levels of detail
  that cross-fade by distance. `foliage.zig` paints the card atlas. Bushes are drawn only, not solid.
- `meadow.zig` is one 4 x 4 m patch of blades and flowers at three levels. `meadow.vert` puts each root on
  the land and thins it by distance, slope, track and the mown plot; patches under floors are cut out.
- Leaf, flower and seed cards are cut out by alpha to coverage, or by discard without MSAA. Light through
  the leaves and wind are worked out in the vertex shaders.

## Day and sky
- `Scene.hour` sets everything; `daylight.zig` gives the sun and moon by the hour. The game's day takes 24
  minutes; `clock_running` stops it.
- The main light is the sun by day and the moon by night, both faded out in the twilight between.
- `sky.comp` and `native/gr_sky.cpp` hold one model of the air: the first draws the sky, the second gives
  the light, haze and exposure. `clouds.comp` makes the clouds a tile a frame.
- Sky, clouds and far shadow maps are kept three times: two are blended while the third is made, over
  several frames. A jump of the hour over 0.1 remakes all in one frame, which hitches.

## Controls (Quest Touch)
- `rideview.zig`: in a seat, left stick click switches to a level, lagging camera outside the machine. Its
  place is saved per seat as an optional tail of the save.
- `body.zig` draws clay hands and forearms (`figure.zig`), in the `hand` layer, which casts no shadow. The
  hips are estimated below the head for two holsters: grip there holsters, draws or swaps the tool.
- Riding: the left stick drives unless its up/down or the triggers are bound. The right stick and the triggers
  go to the machine only where something is bound to them (`Machine.wired`).
- `modes.zig` is the controls map. Each frame every hand gets one mode, the first that applies of: ring,
  running (tool trigger down), panel, holding, tool, empty. Code asks `g.hands[i].mode`.
- Left stick: walks and strafes where the head points, with no delay, ramp or drift.
- Right stick: sideways turns about the head, in steps or smoothly; only the stronger axis counts. With a
  holding hand's trigger down it turns that part instead. Its click turns the gaze to the real front.
- Grip: a press grabs and the next lets go (a setting makes it a hold). With a tool it puts the tool away.
  Two hands on one part: rotate precisely.
- A: a tap sits or gets off; held for 0.5 s sets `g.modes.lock` for one frame.
- Right chord: the tool ring, held. The hand (3 cm) picks a slot; letting go of either button takes it; the
  centre cancels, or swaps to the last tool within 0.25 s.
- `controls.json` beside the saves keeps grab, turn and hand settings.
- Left chord: open or shut the asset browser.
- `chord.zig`: the first button of a hand is held back for 0.09 s. The other within that time makes a
  chord, and neither reaches the game until both are up. Else the press is passed on. Off while seated.
- Trigger of the tool hand (right if the hand is empty): use the current mode. Other trigger: a pull gives the
  next mode, a hold lists the modes (`picker.zig`); the tool's ray picks one when the trigger is let go.
- A part held on the ray in build mode rests on a part face within reach of its own (10% of the distance).
- A ray that hits no part takes a small one that it misses by up to 5 cm. 
- Reach: an empty hand takes parts and joints within 1.2 m, and within 5 m once its trigger is held 0.2 s, so
  that a click never acts far off. A tool takes them within 2 m. Beyond that a part counts as ground, so that
  teleport still works. Panels and building on the ground have no limit.
- `highlight.zig`: one outline, for the right ray's part or joint. A new target must dwell 0.12 s, a lost one
  lingers 0.25 s, and each fades over 0.15 s.
- Right trigger: press menu entries with the ray.
- The help board has nothing to press, so the ray passes through it.
- X: tool menu, or shut the asset browser. Y or right stick click: face where the player looks.
  A: freeze/unfreeze physics (build/run).
- B: cancel, else undo (the crowbar deletes; seated, B is the handbrake). Left stick
  click: teleport to the floor aimed at.
- Touch a switch or button with a hand, or trigger it with an empty hand.
- In a seat (empty hand, trigger it): right trigger throttle, left trigger brake then reverse, left stick
  steers, B handbrake, sticks move servos and pistons, A leaves. The wrench in Bind mode reassigns or reverses.

## Tools and panels
| Ring slot, clockwise from the top | Modes |
|---|---|
| Welder | weld |
| Angle grinder | cut and grind off, by what the disc touches; bevel |
| Drill | drill (right stick up or down picks the bit) |
| Nailgun | pin |
| Wrench | joint, tune, bind |
| Cable spool | wire, fluid pipe |
| Empty hand | grab and use |
| Crowbar | delete |
| Trowel | next building piece |
| Fabricator | spawn, copy, shape, blueprint |
| Spray can | spray, fill |
| Decal gun | decal, peel |
| Pencil | mark |
| Tape measure | length |
| Angle finder | angle |

- `ring.zig` holds the tools, their slots and the ring. The empty hand is the Grab/Use mode.
- A later tool (forming) is a `ring.Kind`, its row, a slot, its modes, its icon and its model.

## Tool models
- Drill, wrench, crowbar and spray can are glTF models from Poly Haven. `render/gltf.zig` reads them; `fits` in
  `render/toolmesh.zig` turns each into the hand. Their 1k maps are two texture arrays with their own pipeline.
- The other tools and the bits are built by `render/toolmesh.zig` from lofts, tubes and bevelled plates.
- A tool's frame has the palm at the origin and -Z forward. `hud.tipOf` is the point each one works from.
- The tool points as the ray does and moves up to 7 cm across it to bring the tip onto the ray. The drawn ray
  starts at the tip. The right hand's marker is hidden while it holds a tool.
- `hud.zig` draws the tools and the status on the left wrist. The open menu shows the cost itself.
- Panels: the game fills a `render/ui.zig` canvas with boards of boxes, shadows, text, icons and ring
  sectors, in panel pixels (0.5 mm). `game/ui.zig` has the theme, the buttons and the ray hit.
- The renderer draws them as instanced quads with signed distance fields, sorted back to front, after
  everything else; the ring ignores depth. `native/font.mm` makes the atlas at start from the system's
  Avenir Next, so no font is shipped.

## Legible text
- The stream gives about 12 pixels a degree at the middle of the view with `render_device = "quest3"`, and 16
  with `quest3_native` (measured FOV of a Quest 3: 94 degrees across). Text needs an em of about 1 degree.
- Text is 28 panel pixels or more. Panels about a metre or more away use a larger metre per pixel.
- `board.frag` takes two samples a pixel from the font atlas and emboldens the glyphs by a tenth of a pixel.
- The swapchain is a multiple of 16 each way, so that OXRSys streams it without resampling.
- A quad layer would not be sharper: OXRSys draws it into the eye images before it encodes them.

## Asset browser
- `browser.zig`: a world-placed glass panel, opened by the left chord or the menu's Assets tab; kept in stage space.
- `Category` and `entry` list what is shown; an `Item` is a material, part, sheet, prefab or building piece.
- `sample` gives the parts and figures of an item. Previews are those parts drawn by `draw.part` and scaled.
- Prefabs and pieces are built once, at first opening, in a scratch `Game`, so price and mass are real.
- A new category adds a value, its name, its entries and its samples.
- Blueprints are picked like machines. Delete takes two presses, as the other destructive entries do.
- Picking goes through `menu.run`. A chosen material stays for every part until Own material is picked.

## Blueprints
- `blueprint.zig`: capture, the library, stamping and the files.
- A capture takes everything welded, jointed, wired, piped or geared to the part, and the rest of its drawn
  wall, floor or flight. Joints to the world come along but do not lead further.
- Poses are relative to the middle of the bottom and to the player's heading in quarter turns, so a stamp
  faces the player as the original did. Grip adds quarter turns. A stamp is filled with fuel and charge.
- Names are a kind (House, Building, Vehicle, Walker, Machine, Structure or the part) and a number.
- One JSON file each in `blueprints/` in the save directory: `version`, `name`, `parts`, `welds`, `joints`.
  Part ids are 1 to the number of parts. Without a save directory they last until the game ends.
- Version 2 adds planes and holes; a file without any is still written as 1. Version 3 adds `coats`,
  `decals`, sheets and new materials and paints. Version 4 adds pulleys and strung belts, version 5 the
  tooth fields, racks and worms.
- Readers ignore unknown fields, so a new field needs a default and no new version. Raise `version` only
  when an older reader would get the file wrong. Files that cannot be read stay on disk, unlisted.

## Shape tool
- `gizmo.zig`: selection, handles, the panel, and changing parts and joints. A change is applied as it is
  dragged; one drag or press is one undo step.
- Anchors and welded or jointed neighbours in the outer half toward a moved face move with it. A group
  that reaches both ends, or holds an anchored or pinned part, stays. A meshed gear without welds slides
  with its bearing to stay meshed.
- Cut parts: a plane moves with the length it is dominant in. Other sizes a plane leans across are refused.
  Holes keep their distance to the faces and must still fit.
- `gear.zig`: which toothed parts mesh, their ratio, seating one against another, and their meshes.
  `Part.module` (0 is 15 mm), `gear` (spur, bevel, ring), `angle` (helix) and `starts` (worm). Teeth are
  the pitch diameter over the module. A ring collides as 12 blocks.
- A worm is self-locking: while nothing else drives it, its bearing is held.
- Save format 6 adds the tooth fields; older saves load as plain spur gears.

## Cutting and drilling
- A part is its size box, clipped by up to 8 planes and bored by up to 8 holes (`Part.planes`, `Part.holes`).
  It is stored in the part, so save, undo, copy and blueprints carry it. `solid.zig` does the geometry.
- `size` stays the tight box about the part, so code that only needs a box needs no change.
- `share` is the part of the box that is material. `Part.mass` and `Part.price` use it.
- A square cut leaves plain boxes without planes. Beams, plates and blocks can be cut at any angle;
  rods and pipes only square across. Other kinds are refused with a line at the hand.
- `cut.zig` has the tools at work. The disc's own plane is the cut plane: nothing is aligned but a disc near a cut
  begun, which is warped into its plane as it is shown. A cut is 32 stretches of the line it was begun on; the time
  spent is shared by those under the disc. Cuts and holes begun are not saved. `Game.saw.working` tells sound and effects of it.
- After a cut the larger piece keeps the id. A weld stays with each piece that touches the other part.
  A joint, wire or pipe goes to the piece its anchor is on. A piece that nothing holds is set off 6 mm.
- A weld seam or nail of the touched part within 4 cm of the contact is ground off instead, and is held
  until 6 cm away. A seam is the outline of the contact of
  the two size boxes. Building parts have no nail; the nailgun releases them. The welder only welds.
- A hole runs along one of the part's axes between two uncut faces. A cut may not cross it.
- A bevel is one more clipping plane, up to 16, in `Part.bevels`. It is apart from the cuts so that a resize
  can move it with both its faces, which keeps its width. Beams, plates, blocks and sheets take them.
- An edge is aimed at within 1.5 cm, or a fifth of the aimed face's width if less.
- The drag is measured on the face it started on, from the edge. A bevel may not remove a face, so the size box
  stays, and with it anchors and paint; it may not come within 5 mm of a hole. A cut takes bevels along.
- Save format 7 adds the bevels; blueprints with one are version 6.
- A one-point joint picked on a hole gets the hole's axis. A loose rod, pipe or wheel joined to it is put
  through the hole. Joined bodies do not collide; otherwise the collision hull ignores holes.
- Cut and drilled parts have a mesh made by the game and listed in `Scene.shapes`, keyed by geometry.
  The renderer uploads each key once, draws equal ones instanced, and drops all when its buffers fill.
  Cut and bevelled parts collide as convex hulls.

## Paint and decals
- `paint.zig`: coats, decals, spraying, moving them between parts and packing them for the renderer.
  `spray.zig`: the two tools. `palette.zig`: the paint panel.
- `follow.zig`: the menu and the palette float with the body, kept in tracking space so that the sticks carry
  them. They follow the head past 55 degrees, 25 cm or 20 cm up or down, and hold still under the ray.
- Both belong to a face of the part's size box, numbered -x, +x, -y, +y, -z, +z. A point belongs to the
  face its normal is nearest to, so round parts and sloped cuts take paint from one side of the box.
- A coat is a grid of texels about 1.5 cm wide, 4 to 128 a side, one byte each: colour and coverage.
  A decal is a shape, colour, place, angle and size. Glyphs are digits and capital letters of the font.
- `Doc.layers` holds them, so save and undo carry them. Copy and blueprints copy them.
- A cut or a rebuilt wall lifts the paint of the old parts and lays it on the new ones by world position.
  New cut faces are bare. A decal across a cut appears on both pieces, clipped.
- Resizing a part stretches its coats. Filling a part drops its coats and keeps its decals.
- Each instance has the offset of its paint block in one storage buffer (0 = bare). The fragment shader
  reads one coat texel blend and at most 16 decals.
- Limits: 2^20 texels, 1024 decals, 16 to a part, 2 MB on the GPU. What does not fit is refused.
- Save format 5 adds coats (run-length packed) and decals. Formats 3 and 4 still load.

## Tutorial
- `session.zig` holds the player's `Game` and the tutorial's own `Game`, and switches between them when
  `Game.request` asks. The player's world is not stepped or edited meanwhile, so nothing has to be restored.
- The tutorial's game has no save directory. `tutorial.json` beside the save slots holds the name of the
  step reached, whether it was finished, and whether the player left; until they leave, a start goes to the TV.
- `tutorial.zig` holds the steps as tables: text, the parts the lever gives, the tool, and goals. The
  cart's goals are data (`fixed`, `turning`, `clamped`, `joined`, `locked`), so its steps can be reordered.
- Parts are known by a `Tag`; `supply` has their make and their place on the deck. A skipped cart step or a
  resume makes the cart anew from these tables.
- The TV, its lever and the pad are pinned parts. They are put back when deleted or cut.
- A lost or ruined cart part takes the lesson back to the step that fits it.
- `modes.ringOpen` says whether a hand has its ring open.
- A lever wired into a machine whose engine has a driver is a hand throttle, on the Throttle line.

## Trashcan
`trash.zig`. The can is a part, pinned, listed with the parts; one stands in the starter world.
A thing let go over it is deleted with what was held with it. While physics runs, a loose thing without
joints that lands on it is deleted too. Undo brings it back beside the can or where it was grabbed.

## Undo
`Game.remember` keeps a whole snapshot of the world (64 steps, no redo). An action is undoable if it calls
it before changing the document, so new tools need nothing else. State outside the document is not undone.

## Mirror
`mirror.zig`. Vocabulary: the base is the part that carries the mirror planes (square to its x, y, z) and
the radial axis (its y); an image is one of the places an edit repeats to. In build mode it compares the
world before an edit with the world once both hands are free, and repeats what changed: parts, cuts, holes,
welds, joints, belts, sprayed coats and decals. A new tool needs no code of its own. A part that is its own
image, such as one across a plane, takes paint only where it was sprayed.

## Shown scale
`zoom.zig`. Both grips on empty air scale how the object last pointed at is shown (25% to 800%, sticking to
100%), about the middle of its bottom. The document, mass and physics keep real size. A hand that points at the
shown object is mapped back to real size for the frame, so tools work on it unchanged, and is put back for
drawing. Build mode only.

## Marks
`marks.zig`: pencil dots, tape lengths and angles in `Doc.marks`, each point in the frame of its part, so save
and undo carry them. Their points, and the middle of each tape, take an aim within 3 cm and line up the middle
or edges of a placed part. A cut moves them to the piece they lie on. Copy, blueprints and mirror leave them.
A save with marks ends with a block that an older build cannot read; one without is unchanged.

## Machines
- `drive.zig` turns seat input, engines and buttons into one motor command per joint and tick.
- A shaft from an engine drives the bearing under the other part; several shafts act as an open
  differential. A shaft between two bearings, or two gears whose teeth touch, is a gear constraint.
- Ready-made machines and buildings are functions in `prefabs.zig`, listed in `prefabs.list`.

- A gear that touches a part on a slider or piston is a rack and pinion.
- `claw.zig`: a held trigger of the seated player makes a temporary fixed joint from a claw to what it reaches.

## Belts
- `belt.zig`: a belt is one belt joint from each pulley to the next, so save, undo, copy and blueprints carry
  it as joints. Two pulleys take one joint. `Joint.travel` is the belt's number, `Joint.wrap` the sides.
- Every pulley that turns against its own axis is marked `back`: the one a pick order dents inwards, or one
  the player turned over. The path (tangents and arcs) and the ratios follow from the radii and these marks.
- A part that is not round counts as a 5 cm pulley. An engine on a belt turns one of its pulleys.
- Physics: consecutive pulleys on bearings are joined by `PHYS_BELT`, a gear constraint with a torque limit
  (tension times radius, less below half a turn of wrap), so that an overloaded belt slips.
- An older save's belt joint has number 0: two pulleys that keep their stored ratio.
- Deleting a pulley joins its neighbours; deleting any span deletes the belt.
- Blueprints with a pulley or a numbered belt are version 4.

## Walkers
- `walker.zig` finds each torso that gait servos hang from, and each leg as up to three of them in a chain.
- Every tick it places each foot along a step cycle and solves hip, knee and ankle angles in the side view.
- A gyro torque holds the torso level and turns it, and a force of at most 0.12 of its weight helps the
  speed. There is no lift: the legs carry the weight and friction under the feet does most of the walking.
- It runs with or without a driver while the torso has current, so a walker that is left keeps standing.
- The seated eye lags behind the cockpit to take out the bob, and turns with its heading only.

## Wiring and piping
`systems.zig`. Wires and fluid pipes are joint kinds with no physics, so delete, undo, copy and save
treat them like any joint. Networks are found again every tick; only the link ends are cached.

- A network is live if it holds a charged battery or a turning alternator. A switch that is off cuts it.
- A motor, servo, piston or steering joint takes current from a wire to either of its two parts. If
  neither has a wire, it takes it from any live part welded to them.
- A button in a network turns its motors and pistons the other way, and swings its servos open and shut.
- An engine draws from a fuel tank that pipes lead to, else from its own tank.
- A pump, run by wire or shaft, moves fluid from the tank upstream of it to a tank, engine or nozzle
  downstream. A pipe goes from the first part picked to the second. A nozzle is pushed back by its jet.

## Buildings
- `building.zig`: walls, floors and roofs are anchored parts welded into one static body per building.
  Windows and doorways replace a wall with its pieces. Doors are moving parts on a bearing or servo.
- Drawing is gridless. A point takes a wall end, corner or middle within 20 cm, else a wall's line, else is
  levelled with one of those along x or z. A wall within 6 degrees of square to the world or to a wall is
  drawn square. "Grid" and "Angle" add their steps.
- The pieces of one drawn wall, floor or flight of stairs share a number in `Part.state`, so that they are
  painted, moved and deleted together.
- Gable and hip roofs are one part each, with a convex hull for collision.
- Stairs are `step` parts. A floor above a flight is split around it.
- `walk.zig`: the player is stopped by anchored parts and doors, and stands on the highest anchored
  surface within one step. It tests the parts in the document directly, without the physics engine.
- The eight lit lamps nearest the head light what is within their radius.

## Indoor light
- `light.zig` keeps a grid of 128 x 48 x 128 cells of 0.25 m round the player: the share of sky each cell sees
  along 21 directions, and which of the eight lamps reach it. `scene.frag` scales the sky's light and each lamp
  by it, so the look follows the environment's brightness.
- Walls, floors, roofs, doors, steps and broad anchored opaque panels stop light. Glass does not.
- A worker thread bakes it when such a part or a lamp changes, or the player leaves the middle. The frame shows
  the previous grid until the new one is ready. `Field.wait` is for tests and captures.
- Only anchored lamps cast shadows; a loose or held lamp shines through walls. There is no bounce light.

## Faces
- Opaque pipelines and the shadow map cull back faces. A mesh is wound counter-clockwise seen from outside;
  `Renderer.upload` turns triangles that disagree with their normals. A thin thing needs both sides (grass).
- To find a face that is missing, set the cull mode to none and compare the `eyes` renders.

## Budget
90 Hz, two eyes at 1512x1680, M4 Pro. GPU time per frame (both eyes) under 5 ms; physics under 2 ms.
Instanced draws, one near shadow map per frame (not per eye); the sky and far shadows are refreshed in parts.
Measured with the land, shadow map included: 3.0-3.2 ms at the start, 3.4-3.9 ms from a hill, 4.6 ms with the
1900-instance crowd. A physics tick of the starter world takes 0.1 ms.
- The scene shader is specialised for bare parts, painted parts and the ground.
- Noise that varies over metres is baked from the noise cube into maps of the land, one texel a sample.
- Rounded boxes, round shapes and rings under about 35 pixels are drawn with coarser meshes.

## Assets
Procedural meshes for parts. Four 1k ground materials and four tool models from Poly Haven (CC0). Downloads go through
`scripts/setup.sh` into `.deps/`; licences listed in `bundle/NOTICE.md`.

## Verification
- `zig build test`: game and physics logic, headless. `tutorial_tests.zig` plays the whole tutorial with
  sticks, rays, grips and triggers, which shows that it can be finished.
- `goingraw land`: only the pictures of the land at several hours, and the cost of a fast clock.
- `zig build run -- eyes`: renders a scene to `out/left.bmp`, `out/right.bmp`, and close views such as
  `out/cuts.bmp`,
  the tutorial in `out/tutorial*.bmp`,
  every tool in `out/tools-*.bmp` and `out/held*.bmp`, and the land in `out/start.bmp`, `hill.bmp`, `track.bmp` and more.
- `tests/vr/run.sh`: smoke check of `vr` with the stand-in headset. Never measure performance with it.
