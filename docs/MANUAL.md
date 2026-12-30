# Player manual

How to install and start is in the [README](../README.md).

To show your left eye's view in a window on the Mac, start with `zig build run -- vr --window on`, or turn on "Window on the Mac" under X, World, "Display settings".

`vr` maps the USB ports itself (`adbreverse.sh` does the same by hand). Stand or sit where you like; the game turns you to face the workbench. If you sit, X, World, "Raise me" lifts your view.

## Sound

Knocks, breaking and footsteps are recordings; tools and machines are synthesised at start (`src/audio/`). Sound plays on the Mac's default output. A runtime that offers `XR_OXRSYS_headset_audio`, as the patched OXRSys does, takes it for the headset while one is connected, and the Mac is quiet then; that needs the headset app from `scripts/build-quest.sh`. Set `headset_audio = false` to keep sound on the Mac. Game code reports it with `Game.sound`; `src/game/noise.zig` hears holds, steps, contacts and engines by itself. `scripts/setup.sh` fetches the recordings.

## Tutorial

The first start goes to it: a TV in an empty yard says what to do next, and each step ends when the TV sees you do it. Later it is in the menu: X, World tab, Tutorial.

It teaches moving, grabbing and snapping, both rings, then cut, drill, weld and bolt, and then a driving cart built from nothing.

- The red lever beside the TV brings the next part over the marked pad: grip it and move your hand down. Pull again to replace a lost or ruined part.
- **Skip step** does a step of the cart for you. **Start again** begins anew. **Leave** takes you back to your yard; Tutorial goes on where you left, also after a restart of the game.
- X, World tab in the tutorial: Skip step, Start again, Leave tutorial.
- The tutorial is a world of its own. It does not touch your yard, save slots or blueprints, and nothing built in it is kept.

## Controls

| Input | Action |
|---|---|
| Left stick | walk where you look, and step aside |
| Right stick left/right | turn, 45 degrees a push; X, World sets the angle or a smooth turn |
| Right stick up/down | adjust the tool in hand, or page the panel you point at |
| Grip, empty hand | grab a part, and grip again to let go; two hands rotate. X, World, "Grab" makes it last only while held |
| Trigger held while holding a part | the right stick turns the part, and pushes or pulls it on the ray |
| Grip, tool in hand | put the tool away |
| Grip on a lever, held | move the hand to pull it |
| Trigger held, empty hand | reach out 5 m, then grip to grab |
| Right grip + trigger | held: ring of tools, move the hand into a group, then to a tool, let go; the middle cancels. A quick tap swaps to the last tool |
| Left grip + trigger | held: ring of materials, parts, fasteners, colours and panels; tapped: open or shut the shop |
| Trigger | use the tool; the other hand's trigger steps to its next mode |
| Hold the other trigger | list of the tool's modes: point the tool at one and let go |
| Right trigger | press the menu and the asset browser |
| X | menu; shuts the asset browser |
| Y, or right stick click | bring what you look at to straight ahead of your real front |
| X menu, World tab: Display settings | show or hide the settings panel: headset prediction and timing, MSAA, shadows, ambient occlusion, bloom, vignette, window on the Mac |
| A, tap | sit in the seat you point at or stand by; in a seat, leave it |
| X menu, Run or Build | run the physics, or freeze it to build |
| X menu, Tool tab: Pause, Speed | while running, hold the motion or run it at 50%, 25% or 10% |
| B | cancel, else undo |
| Left stick click | teleport to the floor you aim at |
| Hand to your hip, then grip | holster the tool, draw it into an empty hand, or swap the two |

In a seat: the left stick drives, brakes then reverses, and steers; B handbrake. The right stick turns you and the triggers press what you point at, unless the wrench has bound something to them. Unbound servos and pistons take what is free of the left stick. Left stick click switches between the seat view and a view from outside; hold both grips and pull to move that camera, or on foot grip its marker while holding the wrench.

In the mecha, or any machine with legs:

| Input | Action |
|---|---|
| Left stick | walk forward and back, turn |
| Right stick up/down | raise or lower the arms |
| Right stick left/right | swing the arms |
| Right grip / left grip | bend / straighten the elbows |
| Triggers | close the left or right claw on what is in front of it |
| A | leave; it stays standing |

## Tools

Press the right grip and trigger together and hold: a ring of tool groups opens around your hand. Move into a group and its tools open as a second ring, centred on your hand, with Back facing where you came from. Let go on a tool to take it; let go in the middle and nothing changes. A quick tap of both swaps to the last tool. The left hand has the same ring for building: materials, recent parts, fasteners, their sizes, colours and panels; a tap there opens or shuts the shop. The rings move with you and the sticks keep working. The tool groups: Join (welder, nailgun for nails, rivets, screws and pin, hammer for pried nails, wrench for big bolts, collars, tune and bind, cable spool for wire, pipe, rod, rope, spring, shaft and belt, impact gun), Shape (angle grinder, drill, crowbar to pry nails out and delete), Measure (tape measure, angle finder, pencil, scanner), empty hand, Paint (spray can, decal gun), Build (fabricator, trowel). The X menu picks tools too. The fabricator's list has the mechanisms (motor, servo, steering, slider, piston, ball joint), which fit only where two parts touch.

While a tool runs (its trigger is down), its grip, the rings, undo, the menu and the watch do nothing. "Tools: right" under X, World puts tools in the left hand instead.

A grip or trigger pressed alone works as before, up to 0.09 s later, while the game waits to see whether the other one follows.

The X menu and the paint palette float about 60 cm away, ahead and to the left. They stay put while you move your hands and look about, and follow when you turn or walk off.

In build mode a part held on the ray rests against a part it comes near. A ray that just misses a small part, such as a button or a wheel, still takes it.

An empty hand takes things within 1.2 m. Hold the trigger to reach out to 5 m, then grip. A quick trigger press only works within 1.2 m, so step up to a seat or a switch. A tool reaches 2 m. A soft outline shows the one thing the right ray is on. Panels can be pointed at from any distance. The watch on your left wrist shows the time and what the materials cost. Look at it for a moment for the full panel. Grip moves a panel, both hands resize it, its X closes it.

## Shape

Pick the fabricator's shape mode and trigger a part. Coloured handles appear: drag a face handle to move that face (the other stays), or a side handle of a round part to change its radius. A board shows the size, mass and price while you drag. The grid and angle steps start off; the menu turns them on. Parts still snap to faces and midpoints: the nearer the part is, the further it moves towards the snapped spot, and close to it the part sits exactly there. A panel beside the part has - and + for the same values, and Done. Welded and jointed parts follow the face they sit on. One undo takes back one drag or press. Trigger a joint to set its torque, speed, travel, stiffness, length or ratio.

- Gears: the panel sets teeth, tooth size, width and helix angle, and turns the gear into a spur, helical, bevel, ring, rack or worm. Gears mesh only with the same tooth size. Helical pairs need opposite angles; a ring and its pinion need the same angle. Bevels meet at right angles. A worm turns a gear one tooth per thread and turn, and the gear cannot turn it back. Mesh moves the gear into mesh with the nearest one; Flip turns it over. The panel says why two touching gears do not mesh.
- Engines: size sets torque, fuel use and price.
- Cut and drilled parts: you can change the length, and a size that no slanted cut leans across. Holes must still fit. Bevels keep their width. Other changes are refused.

## Cut, drill, throw away

- Angle grinder: a laser line shows where the disc's plane falls on a beam, plate, block, sheet, rod or pipe, and the line at your hand shows both lengths and the angle. The laser is red, green when square, blue on a midpoint or pencil mark, white when both. Hold the trigger, touch the part with the disc and glide along: the first touch sets the line, and each stretch takes its time, about 1 s for 10 cm of wood and 2 s for steel. The part comes apart when the whole line is cut. An unfinished cut draws the disc back into line when you bring it near; left alone it closes up, longer cuts later. Each piece has its own shape, mass and price, and keeps the welds, joints and wires that were on it. Rods and pipes are cut square.
- Bevel: the angle grinder's second mode (the other hand's trigger). Aim at an edge of a beam, plate, block or sheet, and a blue outline shows the chamfer. Hold the trigger and move the aim across the face, away from the edge, to widen it; let go to grind it. A short pull repeats the last width. Widths go in 1 mm steps, or to common sizes with the grid on, at 45 degrees on a square edge. B while you hold cancels. The edges of a cut face or of an earlier bevel can be bevelled too. Mass, price and collision follow. Rods, pipes and other parts cannot be bevelled.
- Welding mask: with the welder out, grip at your forehead with a free hand and pull down; push it up the same way. The lamp on the welder is red while the mask is up. Without the mask the arc hides the seam in glare, unless you look away.
- Welding: point the welder where two parts meet. Trigger for a spot tack; hold and drag along the seam for a line. Any weld can break while the world runs when its load passes what its beads hold, so a longer or better spread one holds more. Short welds on plain structure are loaded exactly; the others by an estimate from the weight, knocks and joint forces hanging on them.
- Bolts: the impact gun (M4 to M16) or the wrench's Big bolt mode (M20 to M30). Trigger where two parts overlap; the length fits the stack, and on a drilled hole the bolt goes through its middle. One bolt is a pivot, two or more hold rigidly. Impact gun: keep the trigger down on a bolt to tighten a snug one or take out a tight one. Wrench: keep the trigger down and twist your wrist, clockwise to tighten, back to loosen and take out. A loose bolt is a pin with some play.
- Rivets and screws: modes of the nailgun. Rivets take stacks up to 6 cm; screws need wood behind. The drill takes both out, and the screw mode unscrews. Hold the other trigger to pick a size. The scanner colours each fastener by its load.
- Grinding: hold the running disc on a weld bead or a nail for half a second to grind it off; an orange outline or dot shows what comes off, and undo puts it back. Parts stay joined until their last bead is gone.
- Drill: a laser dot and a cone show where the bit will go, in the grinder's colours. Hold the bit to a flat side of a beam, plate, block or sheet with the trigger down, for 0.5 to 2 s by depth and material. The hole goes square to the side, though the drill may lean up to 35 degrees; let go early and it closes up. The right stick up or down picks the size: 12, 25, 42 (for a rod), 60 or 105 mm (for a pipe).
- Axle: let a 40 mm rod go near a 42 mm drilled hole or a Ball bearing and it slides in. A plain hole has more friction and warms up; a wide hole rattles; a rod too thick stays out. Push wheels, gears or pulleys on. One with a tight Collar nut against it turns with the rod, else it spins free. Without collars on both sides the rod slides out. The wrench (twist) or impact gun loosens and tightens a collar.
- Shaft: cable spool, Shaft. It couples a motor's output or an axle to another axle in line with it; use Universal shaft for up to 45 degrees.
- Nails: trigger with the nailgun's Nail mode, into wood. Hold the crowbar half a second for nails half out and a gap, a full second to take them out. The hammer knocks pried nails back in.
- Workpiece lock: hold A for half a second on a part to hold it and all that is fixed to it still; again, or Release workpiece in the menu, lets go.
- Mirror: pick the Mirror tool on the menu's Tool page and trigger a base part, then turn Mirror X, Y, Z or Radial on beside it. While physics is frozen, what you place, cut, drill, weld, join, move, paint or delete is repeated across those planes and around the base. Trigger empty space with the Mirror tool to stop. Belts, sprayed paint, decals, weld beads, bolts, rivets and screws are repeated too.
- Work larger or smaller: while physics is frozen, point at a thing, then point away, hold both grips on empty air and pull your hands apart or together. Only that object is shown scaled, from 25% to 800%, and you work on it as usual. Its real size and mass stay. Bring it back near 100% and it sticks there, or press Real size on the menu's Tool page.
- Pencil, Tape measure and Angle finder, in the ring's Measure group (with the Scanner): the pencil leaves a dot (trigger it again to rub it out), the tape takes two points and shows the length, the angle tool takes an end, the corner and the other end. Aims and placed parts snap to their points and to the middle of a tape.
- Trashcan: let go of a thing over it and it is deleted; B brings it back. More cans are under Assets, Parts.

## Paint and decals

- Spray can: hold the trigger and point. Paint lands where you point, within 3 m. A palette floats on your left; pick a colour and Fine, Medium or Wide with the right ray. X in the palette sprays paint off.
- Fill: the other hand's trigger switches the can to Fill, which coats a whole part (or a whole wall or floor) and covers what was sprayed.
- Decal gun: stripes, arrow, star, flames, hazard marks, gear, bolt, digits and letters, on any flat side of a part's box. A faint copy shows where it goes. Turn your wrist to turn it (15 degree clicks), right stick up and down to size it, trigger to stick it on.
- Peel: the other hand's trigger, then trigger a decal.
- Paint and decals are saved, undone, copied, cut with their part and kept in blueprints. They cost nothing. There is room for about a million texels (1.5 cm each) and 1024 decals, 16 to a part; a line at your hand says when it is full.

## Sheets

Assets, Sheets: plywood (6, 12, 18 mm), drywall, sheet steel, aluminium, polycarbonate, glass and rubber in standard sizes. Pick one and trigger to lay it down; drag to stretch it. The angle grinder, drill, welder and nailgun work on sheets.

## Asset browser

Press the left grip and trigger together (or X, then Assets): a panel opens in front of you with materials, parts, sheets, machines, furniture and building pieces, each with a turning model and its price. Point the right ray at a card to see its figures (mass, density, strength, engine torque and power, tank and battery size) and trigger it to pick it for the fabricator or the trowel. Prev and Next, or the right stick up and down while the ray is on the panel, turn pages. A material picked here applies to the parts you spawn until you pick Own material. The same chord, X or the cross shuts it.

## Blueprints

Build something, take the fabricator from the ring, change its mode to Blueprint (hold the other hand's trigger and pick it, or use the X menu) and trigger any part of it. Everything welded, jointed, wired or piped to that part is saved with its paint and decals, under a name such as Vehicle 1 or House 2.

Assets, Blueprints lists them with a model, price, mass and part count. Pick one, point where it goes and trigger; a ghost shows it first and the grip turns it. Stamp it as often as you like. To delete one, pick it and press Delete twice. Blueprints are kept in `blueprints/` next to the save slots.

## The land

The yard is a flat plot in open country: hills, hollows, woods, boulders, mountains on the horizon and a dirt track. The track passes behind you at the start and loops through the hills; drive the buggy out of the garage and follow it. You can walk, teleport and build anywhere, about 250 m each way. A building keeps a level floor, so on a slope one side stands in the hill. Trees and boulders are solid and stay. Saves from the flat yard load as before; loose things that a hill now covers are set on top of it.

## What to do first

- New to it: take the tutorial, above.
- The help board in front of you lists the controls. Turn it off in the menu: World, Help off.
- Sit in the buggy and drive it out. The garage door has a button.
- Sit in the yellow mecha on the right and walk it up the ramp ahead of it. Pick things up with its claws.
- The green car left of the workbench has double wishbones, coil-overs, rack-and-pinion steering and a chain drive.
- Assets, Machines: place a ready-made cart, buggy, crane, gear train, mecha or wishbone car. Furniture and, under Build, a whole house.
- Assets, Parts: build your own. Press A to freeze, place parts (touching parts weld), Join tab for bearings, hinges, springs and the rest, then wire a battery to the frame and add a seat.
- Home tab: build a house, see below.
- Your own legs: chain Servo joints (hip, knee, ankle) down from a frame with a seat, then use the wrench in Bind mode on each until it says "gait". Wire a battery to the frame. Any number of legs up to six. If it falls, stand it up with the grip.
- Suspension and linkages: Rod link is a rigid rod with ball ends, Spring is a coil-over between two points, Strut is a sliding leg. For a wishbone, weld beams into an arm, join it to the frame with a Bearing and to the upright with a Ball joint.
- Rack and pinion: put a bar on a Slider and a Gear on a bearing or Steering joint so that its teeth touch the bar.
- Belt/chain: with the cable spool, pick the pulleys one after another, then the first again or trigger at nothing. Up to 16. Pulleys, gears, wheels and rods work; put those that should turn on bearings.
- Gearbox: put a gear on a piston (or slider) along a turning shaft and it turns with the shaft wherever it is, so you can slide it into and out of mesh. A lever on the bus bound to the piston is a gear stick.
- Signals: every wired group is a bus carrying Steer, Throttle, Brake, Lights and A to F. Lever, Button, Sensor and Timer write a line, a Relay copies, inverts or negates one, and a wired seat sends your steering, throttle and brake. Wrench Tune on a logic part picks the line it writes, Bind the line it (or a lamp) reads, and touching it sets its position, range or time. Bind on a motor joint steps through the bus lines too. Wire onto an existing wire to tap it or merge into it. Aim at a wire to see what the bus carries.
- Scanner (the ring's Measure group): shows only what it is pointed at, as a false-colour picture of stress or heat; the trigger swaps. Overloaded joints break, and overloaded beams, plates, blocks, rods, pipes and sheets snap in two. Weight resting on a part bends it between whatever holds it up.
- Heat: engines, motors and brakes warm up; moving air cools them, and so does a hose loop from a water tank through a running pump. A hot engine loses torque from 110 C and stops giving any at 150 C.
- Ports: put a Port on an assembly and give it a line with Tune (output) or Bind (input). Its blueprint card lists those inputs and outputs. Wire to the port to connect a stamped copy.
  - Sizes set the ratios. Pick a pulley a second time to move it to the other side of the belt: two pulleys then run crossed, turning opposite ways. A pulley that dents the belt inwards rides on its back and turns backwards.
  - A belt pulls 4000 N before it slips and glows; less where it barely wraps a pulley. Tune steps through 500 to 12000 N.
  - An engine picked with the pulleys drives the belt, and Tune sets its gearing. Deleting a pulley closes the belt over the rest; deleting the belt takes all of it.
- Claw (Assets, Parts): weld it to the end of an arm; a seat's triggers close it.
- World tab: Bring back fetches loose things that fell or rolled out of reach. Three save slots, Starter (the first world again), Empty world. Starter and Empty need two presses; B undoes them.
- World tab, Time: steps through morning, noon, dusk and night. A day takes 24 minutes; Clock off holds the hour.

## Houses

Press A to freeze, then X and the Home tab, or Assets, Build.

| Piece | How |
|---|---|
| Draw room | drag from corner to corner: four walls and a floor. A wall shared with the next room is drawn once |
| Draw wall, Draw floor, Fence, Railing | drag |
| Flat, Gable, Hip roof | drag a rectangle over the walls; the roof rests on the highest wall in it. The ridge runs along the longer side; grip first to turn it |
| Storey: auto, 2, 3 | rooms, walls and floors go on that storey; aim at the ground below the spot |
| Cut window, Cut doorway, Hinged door, Garage door | click a wall |
| Stairs, L stairs, Ramp | click where the foot goes; grip turns the ghost. The floor above opens |
| Ceiling lamp | click inside a room: lamp, wall switch, battery and wires |
| Furniture (Assets) | click: table, chair, bed, shelf, sofa, wardrobe, kitchen unit; a whole house is under Build |

- Paint: Look tab, pick a finish (plaster, colours, tiles, planks), trigger a wall or floor.
- The crowbar on a window, a door, or the wall above or below an opening closes it. On a full wall it removes that wall.
- Grip moves one wall, floor or roof. With a build tool out, use the left hand or a near grab. "Move: house" on the Home tab takes the whole building.
- Grip a window or door to lift it out, then click the wall where it goes.
- Aim at a lamp, pump, engine, battery or motor to read what it lacks.
- A shut room is dark. Daylight comes in through open doors and windows, and a lamp that is fixed in place does not light the far side of a wall.
