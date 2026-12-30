# Machines

Gears, cranks, springs, clutches and engines that move by the forces in them. `MetalGraphicsMachines`
is the solver: a few dozen joints and what acts between them, stepped on the CPU in double precision.
`MetalGraphicsRendering` lets an assembly hold one: its joints are the bodies, its meshes their masses.
The Renderer's Engine, Gear Train, Gearbox and Power Unit are built on it (`docs/Renderer.md` ▸ Machines there),
and why it is as it is: `docs/MechanicalSimulationPlan.md` and `docs/GearboxPlan.md` there.

## In an assembly

```swift
let small = Gear(teeth: 24, module: 0.002, width: 0.012, bore: 0.006)
var large = Gear(teeth: 47, module: 0.002, width: 0.012, bore: 0.006)
let distance = small.distance(to: large)
large = large.meshed(with: small, way: [0, 1])

Assembly("Pair") {
  RigControl("Speed", 300, in: 0...1000)
  RigControl("Load", 0, in: 0...10)
  Joint("base")
  Joint("small", parent: "base", axis: [0, 0, 1])
  Joint("large", parent: "base", at: [0, distance, 0], axis: [0, 0, 1])
  Prototype("small mesh", try small.geometry())
  Prototype("large mesh", try large.geometry())
  Part("small gear", .mesh("small mesh"), on: "small")
  Part("large gear", .mesh("large mesh"), on: "large")
  Machine {
    GearPair("small", small, "large", large)
    Governor("small", holds: "Speed", torque: 12)
    Brake("large", control: "Load")
    Friction("small", dry: 0.01)
  }
}
```

- Joints named in the `Machine` turn and slide freely. Their limits and rest poses do not hold them, and
  they may have no drive of their own; the rest of the assembly follows as always.
- Angles are in degrees and lengths in metres, as in joints. Forces are in N, torques in N·m, masses in
  kg, stiffness in N/m or N·m a radian.
- **Masses come from the closed meshes** on a joint and on what is fixed to it, by the `density` of their
  `PartMaterial` (kg/m³, steel without one). `Weight` says otherwise. `definition.machineMasses` reads them.
- A part shown only `when` a control is on, as a housing cut open is, has no mass: it is another view of
  the others.
- **One `Gear` makes the mesh and the coupling**, so the two cannot disagree.
- A machine that cannot work is refused with the name of the part: gears that do not fit their distance, a
  rod too short for its crank, a mesh that is not closed and so has no mass.

| Part | What it does |
|---|---|
| `Housing(joint, mounts:)` | What everything is mounted on, on springy `Mount`s: it shakes. Without one the machine is bolted down. In a vehicle it stands in the `Chassis`, and holds only what hangs from it |
| `Weight(joint, kg, inertia:)`, `Weight(joint, kg, at:, size:)` | A mass of its own. The second lies in a box around a place on the joint |
| `Start(joint, rpm:)` | Its speed when the machine already runs; what is geared to it starts to match |
| `Rod(joint, on:, to:, length:)` | A connecting rod between a crank and a slide |
| `GearPair`, `Bevels` | Two gears in mesh, with free play, springy teeth and their sliding friction: side by side, or bevel gears (▸ Bevel gears) |
| `Cam(joint, lifts:, height:, center:, duration:)` | Lifts a rocker or a slide, which may leave it. `fullness: 1` keeps it open longer near the top and rounds its nose, for a flat follower |
| `Push(joint, on:, arm:, angle:, lash:)` | The end of a rocker on a slide |
| `Shaft(a, b, stiffness:, damping:)` | A shaft that twists |
| `Shaft(…, apart: true)` | The same between two halves of a large machine that nothing else joins: each is worked out on its own (▸ The solver) |
| `Spring`, `EndStop`, `Friction` | On one joint |
| `Motor(joint, torque:, rpm:, control:)` | Its torque falls to none at `rpm`. Both negative: the other way |
| `Governor(joint, holds:, torque:)` | Holds the speed that a control asks for |
| `Brake(joint, torque:, control:)`, `Clutch(a, b, torque:, control:)` | Hold until their torque is passed, then slip |
| `Clutch(a, b, torque:, pulledBy:, drag:)` | One that a lever pulls apart: it holds at 0, and at 1 only `drag` is left |
| `Freewheel(a, drives:)` | Drives one way, lets it run ahead the other |
| `Cylinder(piston:, …)` | A four-stroke cylinder: air through a throttle and two valves, a timed burn, heat to the walls. `valves: 2` when a joint stands for a pair, `phase: 360` for the later of two that are at the top together. Without one it burns at the first top from the crank's zero on: half a turn on for a pin that points down |
| `Belt([joints], teeth:, …)` | A toothed belt around wheels that turn the same way, as the one from a crankshaft to its camshafts |
| `Manifold(volume:, throat:, …)` | What several cylinders breathe through: one throttle, the chamber behind it and a silencer. With it each cylinder has a `runner` and a `header`, a `Pipe(length:, bore:, port:)`: the air in a pipe has a mass, goes on when the valve shuts and packs what is before it, which is what makes an engine strong at one speed |
| `Follow(joint, leader, ratio:)`, `Follow(…, path:)` | A joint that goes where another goes: a bearing's balls, a gear that a fork moves, a roller on a star. `less:` another joint, it goes by how far its leader is ahead of that one: the small gears in a differential. `every:` starts over after so much: the teeth on a length of belt |
| `Dogs(gear, on:, slide:, count:, play:, undercut:, radius:, faces:, number:)` | Lock a gear to its shaft once a slide has gone in far enough and a dog has come to a gap. Before that their faces rub |
| `Synchro(gear, on:, slide:, faces:, radius:, points:)` | A cone ring that brings a gear to its shaft's speed, and keeps the sleeve out until it has |
| `Gate(stick, across:, rails:, at:, arm:, gear:, places:)` | A gear stick with the hand on it: it picks a rail and pushes it, to the gear that a control names |
| `Groove(drum, moves:, path:)` | A drum's groove pushes a slide both ways, with a little play |
| `Notches(joint, at:, torque:)` | A roller on a star, or a ball in a rail: the joint rests only at these places |
| `Ratchet(lever, turns:, step:, ratio:, lead:, from:)` | A lever's hook takes a drum one step on with each stroke, either way, and slips back |
| `Road(joint, mass:, reach:, drag:, rolling:, hill:, brake:)` | A vehicle's weight on a shaft, with wind, tyres, a hill and a brake |
| `Chassis`, `Wishbones`, `AntiRollBar`, `SteeringRack`, `Ground`, `Differential` | A vehicle on tyres (▸ A vehicle) |
| `Rider(engine:, output:, drum:, lever:, places:, …)` | Somebody who works throttle, clutch and lever until the gear that a control asks for is in |

`Machine(timeScale:running:settle:)` names the control that slows its time, the one that says it already
runs at the start, and how many seconds it has run by then. For the first third of those it is kept up to its
`Start` speeds, so that a load does not stop an engine before its first charge has burnt.

### A gearbox

A gear that turns on its shaft and one that slides along it are joints of their own; `Dogs` lock one to the shaft of
the other. `play` is how far a dog turns in its gap, in degrees: the more it is, the greater a difference of speed
they still catch at, and the harder they do. `undercut` leans their flanks, so that a load pulls them together; at 0
a load does not hold a gear in. `edge` is how deep the edges of both are broken, together: by those they throw each
other out when they turn too fast to go in, and what the slide gains the gear and the shaft lose.
All of a gearbox's misses come from these forces: dogs that rattle, a gear that waits at a standstill until something
turns, an engine that stalls when its clutch is dropped.

A car's gears have a `Synchro` before their `Dogs`. The sleeve presses the ring onto the gear's cone, whose friction gives
`cone` N·m for each newton; the ring's leaning points want to turn it aside with `aside` N·m for each. As long as the cone
slips it has more, and the sleeve waits. Once the gear turns with the shaft it needs next to nothing, and the ring goes aside.
So the time of a shift is speed × inertia ÷ (force × `cone`); an engine that the clutch still joins to the gear keeps it out;
and a ring worn until `cone` is less than `aside` lets the sleeve through at any speed, to grind on the gear's teeth. Those are
pointed: `edge` reaches half the way from one to the next. A gear without a ring, as reverse, goes in at a standstill.
A `Gate` has one finger for all its rails, and locks those it is not in. Its hand has no more than `push` and `side`.

`machineState` has the `gear` that is in (`number` of its `Dogs`, 0 for none), the `road` speed in m/s, and what a
`Rider` does with each control (`ridden`). A rider has only what a hand has: the same controls and what can be read.
While their switch is on, those controls are theirs.

### A vehicle

```swift
Machine {
  Chassis("frame", drag: 0.75)
  Weight("frame", 500, at: [0, 0.45, 0], size: [1.3, 0.7, 3.4])
  Wishbones(
    wheel: "wheel", upright: "upright", lower: "lower arm", upper: "upper arm",
    lowerBall: [0.56, 0.165, 1.1], upperBall: [0.54, 0.405, 1.1], rodInner: [0.26, 0.21, 0.98], rodOuter: [0.55, 0.215, 0.98], steers: true,
    coilover: Coilover(top: [0.33, 0.52, 1.1], bottom: [0.47, 0.19, 1.1], rate: 55_000, bump: 2000, rebound: 3600),
    tyre: Tyre(radius: 0.289), brakes: [WheelBrake(850, control: "Brake")])
  // … three more, and the weights of their joints
  AntiRollBar("wheel", "other wheel", rate: 8000)
  SteeringRack("rack", control: "Steering", travel: 0.05, reach: 0.007)
  Ground("ramp", control: "Ramp", gain: 1)
}
```

- **The chassis** is the joint that all others are mounted on. It drives freely over level ground, which is the object's own
  floor, y = 0, and over what `Ground` stands there. `Feeler`s are its corners that rub on the ground when they get there.
- **All places are in the chassis joint's space** as drawn, in metres, those on the upright and on the arms too.
- **`Wishbones`** hold a wheel: the wheel's joint is a child of the upright's, and the upright's a child of the chassis. Both arms
  are hinges on the chassis. The machine works out where the upright goes from the lower arm and the rack, with nothing left
  over, so camber, toe and caster are what the drawn points give.
- **A `Coilover` without `free`** has the spring that lets the vehicle stand as it is drawn, lower only by what its tyres give.
- **A `Tyre`** holds more the more it slips, up to its `grip`, and then less, down to `sliding`. Braking and turning share it. Its
  force builds up over the way it rolls, and at a standstill it holds like a spring. `pressure` is in bar: a soft one gives more
  and rolls harder. With a `lean` above 0 it pushes to the side it leans to, by that part of what it does at a slip angle as large.
- **`Tyre(…heat: TyreHeat())`** warms up. Half of what slipping takes goes into its tread and bending warms the rest; the road and
  the air cool the tread. It holds best at 80 °C: 95% of that at 50 °C, where it starts, 84% at 20 °C, 88% at 130 °C. `grip` and
  `sliding` are what it holds at its best. The pressure follows the inside by the gas law. The rubber on the road gets much hotter
  than the tread while it slides: from 200 °C on it crumbles, and the crumbs carry the heat off. `cold` names a control that has it
  start as cold as the air. `machineState.vehicle.wheels[…].warmth` has `tread`, `inside`, `contact`, `pressure` and `burns`, the W
  that crumbs take. How it cools and warms is fitted to a radial tyre on a flat road ([US DOT, Table 19](https://rosap.ntl.bts.gov/view/dot/11691/dot_11691_DS1.pdf)).
- **`Wishbones(…disc: BrakeDisc(mass: 2.3, area: 0.071, across: 0.24))`** lets the brakes warm up: 95% of what they stop goes into
  the disc, and the air and its glow take that away. The pads hold 10% more at 400 °C than cold, and at 700 °C a third less than
  that. `machineState.vehicle.wheels[…].disc` has its `celsius`. A wheel may have several brakes, such as a second `WheelBrake`
  of the rear ones for a handbrake; they rub on the same disc. A `Driver` counts on the brake that is theirs.
- **`Chassis(…water: RoadWater("Wet Road"))`** lets a control flood all the ground with so many millimetres. A wet road leaves a tyre 0.8 of
  its grip at 60 km/h when damp, 0.6 under 1.5 mm and 0.5 under 5; at 100 km/h 0.7, 0.4 and 0.1, by Michelin's table. A soft tyre
  floats earlier: with 2 bar and 5 mm at 108 km/h. The water also holds the wheels back and cools their tread.
  `machineState.vehicle.water` is how deep it is. A `Driver` knows it: they take bends slower, brake softer, and stay under
  0.7 of the speed at which the tyres float.
- **`Chassis(…air: AirPush(at:side:front:rear:))`** says where the air pushes, how much it takes hold of from the side, and how much it
  lifts each axle. Without it, `drag` holds back at the centre of mass, whichever way the vehicle points.
- **`Chassis(…heat: HeatColours("Heat", tyre: "Tyre", disc: "Disc"))`** colours the parts on the wheels' joints whose material has that name
  while the control is on: tyres from blue at 20 °C over green to red at 120, discs to red at 600. Discs glow from 500 °C on, with it
  or without. The colours, the glow and a wet road's shine are laid over the material and never saved (`SceneObject.state`). Parts of
  `Ground` get wet by themselves; `AssemblyPose.leaveTraces` wets the scene's ground, for the app that shows it.
- **Tyres with `heat` leave marks** where they slide: how dark follows the work of the rubber on the road, in J/m². They are a pure
  function of the drive (`MachineRun.marks(at:)`, `SkidMarks`), so the same after playing, after a jump and in a video.
  `AssemblyPose.leaveTraces` puts them into the scene (`RenderScene.traces`, never saved); they lie on what is marked as ground, on
  level planes where nothing is, and on parts of `Ground`. Live and traced shaders look them up by squares of 12.5 cm: 0.2 ms at
  1920 × 1080 for a stop or a doughnut, 1.2 ms where dozens of faint ones lie over each other, nothing without marks.
- **Not on a wet road**: water between rubber and road boils at 100 °C and takes up to 1.1 MW per m² (Zuber's formula), more than a slide gives
  it, so the rubber does not get hot enough to crumble. A damp road takes some of it.
- **What it does to the air** (`MachineRun.stir(at:)`, `MachineStir`; in a scene `AssemblyPose.stir(at:_:)`), for whoever works out smoke, dust and flames
  ([Effects.md](Effects.md) ▸ What moves): a box around the solids of its frame and a cylinder for each wheel, with how they go and turn, what each tyre rubs off, and what leaves the
  exhaust burning. Any tick that the machine has got to can be asked for, in 2 to 3 µs, and nothing it does depends on it.
- **`Ground`** is any closed parts of a joint that is no part of the vehicle; a control may turn or slide that joint. Spheres
  are refused. Two that overlap both push, so keep them apart. A vehicle drawn over a slope starts standing on it.
- **`Differential(ring, left:, right:, holds:, control:)`**: the ring turns at the mean of both, which share its torque. `holds` is
  what its plates take before one side runs ahead.
- **`Chassis(speed:)`** starts it rolling when the machine already runs. Wheels, shafts and gears start at the speed that goes with it.
- **An engine on mounts** is a `Housing` whose joint hangs from the chassis's, with all that turns in it on that joint. It leans
  against the torque it gives and lags when the vehicle speeds up or brakes, and the frame takes what the mounts push. Only a
  `Shaft` with `apart: true` can join what hangs in the housing to what hangs in the chassis. `machineState.shake` is how far the
  housing has moved in the frame.
- **Cut the shafts to the wheels** with `apart: true`: the vehicle takes longer steps than what drives it.

### Somebody at the wheel

```swift
Driver(
  engine: "flywheel", gears: [.init(1, ratio: 13.5), .init(2, ratio: 8.6), .init(3, ratio: 5.8)], on: "Driver", speed: "Drive Speed",
  throttle: "Throttle", brake: "Brake", clutch: "Clutch", gear: "Gear", steering: "Steering", starter: "Starter",
  low: 1100, high: 2300, easy: 3000, hard: 6400)
```

While the control `on` is set they hold `speed`, in km/h, with the same pedals, wheel and stick as a hand, which are theirs then
(`machineState.ridden`). They see how fast the vehicle and the engine go and where it is, no more. They slip the clutch between
`low` and `high` rpm to pull away, and turn the engine no faster than the speed they were given needs, shift up between `easy` and `hard` by how much they press, lift when the driven wheels spin, and
start an engine that stands. For less than first gear does at `low` rpm the clutch slips all the way, and holds the speed. A gear's `ratio` is the engine's turns for one of the wheels.

With a path (`SceneObject.path`, a `DrivePath` in the scene) they also steer. The path is a smooth line through its points. Before they
set off they work out how fast each place of it can be driven: `bends` is the part of the tyres' grip they use, and they brake in
time. They stop at the end of an open path. `machineState.vehicle` has the speed they mean to go (`wanted`), the metres `along` the
path and how far left of it they are (`aside`).

Without a path they go straight on in the direction they have, however fast, for as long as `steering` is 0. A hand that sets it to something else
steers; back at 0 they hold the new direction.

### What lies around a vehicle

`AssemblyPose(…, among: SceneSurroundings(of: vehicle, in: objects))` puts a vehicle among the objects of its scene that have physics:

- **Mass 0 is ground**, as it stands at the first tick: meshes, boxes, planes and spheres. Below it lies level ground as deep as the
  lowest of it, unless every wheel begins over it: then it is all the ground there is, and what goes over its edge falls 20 m. What the
  vehicle's own `Ground` stands there counts then only while its control is not 0. A friction of 0.6 holds a tyre as the road does.
- **An explosion of the scene throws loose things** that lie around the vehicle (`MachineWorld.bursts`, [Effects.md](Effects.md#fireballs-and-sparks)). The vehicle itself does not feel it.
- **A mass makes it loose:** it falls, slides, rolls, stacks and is knocked over, and pushes back at the vehicle. A box, a ball, or the
  shape without dents around a mesh, of 64 points at most. `velocity`, `angular` and `impulses` count. `strewn` on the pose has where each is.
- **What its own solver does not take** is the scene's `SolidWorld`'s ([Physics.md](Physics.md)): things on joints, held together, in pieces or copied, and what moves by itself. In a scene with `BodySettings.asShown` the first
  vehicle then goes among all of the scene's solid bodies ([below](#among-solid-bodies)), and `isAmongBodies` says so. In older scenes, and beside a workcell, it goes through them.
- Loose things go to the scene's first vehicle; every vehicle stands on the ground. `SceneSurroundings.loose(in:_:)` has the ones a vehicle takes, so that nothing else moves them: none when it goes
  among the bodies itself.
- They are part of the machine's state at every tick, so any tick can be shown and always looks the same.
- `validate()` throws what cannot be, by the object's name. `ground(from:along:level:)` is where a ray meets the ground, for a hand
  that draws a path on it.
- `fits(_:at:)` says whether a pose still has the surroundings of a scene. A colour does not matter; a place does.

A `MachineModel` takes the same as a `MachineWorld`, in the vehicle's own frame.

`machineState.vehicle` has each wheel's load, slip, the part of its grip in use and its lift, the speed along the frame's own axes,
the torque on the steering wheel and how far the frame has moved. `journey` of its `AssemblyPose` is that way in
the scene, for a camera to go with it.

### Among solid bodies

A `MachineRun(model, led: true)` goes on only when it is told to, tick by tick, in step with a world of solid bodies. `VehicleGuest` (`MetalGraphicsRendering`) does so for a vehicle in a scene.

```swift
let run = MachineRun(model, led: true)
let start = run.motion(at: 0)                            // the whole vehicle: where its centre of mass is, how it goes and turns
let pushes = run.press(from: tick, on: near)             // what its wheels do to the things near them (`reaches(at:)`) on the way to the next tick
try run.go(from: tick, with: blow)                       // that tick, with what the others did to it (`MachineBlow`)
run.forget(after: tick)                                  // it was told something that is no longer so
```

- `whole` has its mass, centre and inertia, `level` how high its level ground is, `known` the last tick that it has got to. A picture of a led run shows that tick at most.
- **`press` goes through the tick as a trial**, with the things near the wheels (`MachineNear`: a hull, a ball or triangles, its mass, how it goes) in the vehicle's own small steps. They rest on each other
  and on the ground, and each `MachinePush` says what its thing got: `push` and `twist`, how much of the push was `held` by what it lies on, and whether it was `bound` between things. `go` without a blow takes that trial as
  the tick.
- Such things are met twice as fast as those of its own `LooseSolver`, never softer when they are deep, and only what is deeper than where they began the tick counts. A brick of 4 kg gives by 0.2–0.6 mm under 2,000 N.
- In slow motion (`Time Scale`) the world around sees speeds times the pace, and pushes times its square.
- `Wheel.lift` is how far a wheel has come up in its springs, not how high it is.

### Bevel gears

`BevelGear(teeth:partner:module:width:…)` is a straight bevel gear for two shafts at a right angle. It lies on its own +z axis, with
the point where both axes meet at the origin, so both joints of `Bevels(first, gear, second, other)` stand there. Its flanks are
the involute drawn on a ball, which passes the turning on evenly. `shift` moves the small gear's teeth outwards and the other's
inwards by as much; fewer than about 16 teeth need it. `meshed(with:at:from:)` turns one so that its teeth fall into the other's: the
two angles say where each gear's partner lies around its own axis. Both axes point away from the meeting point, so the second
gear turns the other way.

### Controls for a hand

- `RigControl("Shift Up", press: 0.12)` is a button: 1 for that many seconds of the machine's time, then 0 again.
  `instance.press(id, at:)` gives the samples of one press for `steer`.
- `RigControl("Gear", 0, in: 0...5, whole: true)` counts: between two keys it has whole numbers only.

### Gears and solids

`Gear` has involute teeth with fillets, `pressure`, `helix`, profile `shift`, free `play`, and a `Web` with
holes. `distance(to:)` is where a pair fits, `meshed(with:way:)` turns one so that its teeth fall into the
other's, `contact(with:distance:)` gives play, contact ratio and base radii. `Solids` makes closed bodies for
the rest: `turned`, `sleeve`, `plate`, `bar`, `coil`, a cam's `lobe`, and `cut` for a machined face.

### Tuning a cylinder

`Cylinder(…, tuning: ["burn": 60])`, by name:

| Names | What | Default |
|---|---|---|
| `leak` | The gap past the rings, in m²: the slower the engine turns, the more gas it loses. 3e-7 is about what a sound engine has | 0 |
| `discharge` | Flow through throttle and valves, as a part of the ideal | 0.65 |
| `sparkIdle`, `sparkMore`, `sparkFrom`, `sparkFull` | Degrees before the top at rest, more with speed, between two rpm | 8, 22, 1200, 3500 |
| `limit` | No spark above this rpm, so that it cannot run away | none |
| `burn`, `burnThin` | Degrees of crank that the burn takes, more for a thin charge | 55, 15 |
| `efficiency`, `mixture` | The part of the fuel's heat released, air to fuel by mass | 0.93, 14 |
| `heat` | Heat lost to the walls, 1 as published by Woschni | 1 |
| `wall`, `warming` | The walls in kelvin once warm, and the seconds of burning that takes. One that does not already run starts cold | 440, 1 |
| `friction`, `frictionPressure`, `frictionSpeed`, `frictionSquare` | Mean pressure in bar at rest, by gas pressure, by piston speed and its square | 0.35, 0.005, 0.09, 0.0009 |
| `silencer` | Back pressure in bar for each (g/s)² | 0 |

The crank is at 0 with the piston at the top between compression and power, and burns every second turn
from there. The cams have to open the valves for that.

### What it sounds like

Four words of a recipe are for the sound alone; nothing moves otherwise with them (`docs/Sound.md`). Every engine and every pair of gears is heard without them, too,
with pipes and a housing of the usual size.

```swift
Exhaust("engine", [.init(0.75, bore: 0.044), .init(0.56, bore: 0.044, can: 0.11), .init(0.06, bore: 0.04)],
  mouth: [0.8, 0.2, -1.2], silencer: "Silencer", end: [0.8, 0.2, -0.6], way: [1, 0, 0])
Inlet("engine", length: 0.1, bore: 0.05, mouth: [-0.4, 0.6, 0])
GearCase("Gearbox", "gearbox", at: [0, 0, -0.2], size: 0.6)
FrameTubes(width: 0.025, length: 6)
```

- **`Exhaust(joint, pieces, mouth:)`** is what comes after the headers, piece by piece to the open end, in metres. One with a `can` is a silencer. While the control
  that `silencer` names is below a half, the pipe stops before the first can, at `end`. `way` is where the gas flies there.
- **`Inlet(joint, length:, bore:, mouth:)`** is the throat in front of the chamber, and where its mouth is.
- **`GearCase(name, joint, at:, size:)`** is a housing in which the teeth, dogs, cones and clutches next to it ring. `size` is against the block of a car's engine. Without
  one, those beside an engine ring in its block.
- **`FrameTubes(width:, length:)`** are the tubes of a `Chassis` that the wind goes across: they hum.

**Bangs:** with the throttle shut or the ignition cut, a cylinder's charge does not all burn. What goes out unburnt gathers in the exhaust and
catches there once that is hot enough (`AfterBurn`): it bangs, and `MachineStir.jet` says how many grams of it come out of the open end still burning, and for 0.05 s after that where gas still blows out. The pipe cools them on the way, and a silencer
takes most of the rest.

## Running it

`AssemblyPose.evaluate(root, tick:, part:)` poses it, `part` of the way to the next of 120 ticks a second.
`machineState` has speeds, positions, forces and the gas in its cylinders. It keeps its state at every
tick, so any earlier one is there at once, and an edit runs again only what follows it.

- **`patience`** on a pose is how long it may take on the way to a tick. After that it goes on in the
  background, shows how far it has got, and calls `caught`. `machineState.goal` is where it is going.
- **Steering:** `steer` holds controls by hand from a tick on (`ControlSample`), and
  `instance.keys(keeping:until:)` makes keys of that, which play the same to the last digit.
- **The same inputs give the same run**, bit for bit, on the same Mac and build.

`MachineRun` does the same without an assembly, from a `MachineModel`.

## The solver

- **Each joint is one number** (its angle or place), so nothing drifts off its bearing. A housing adds six.
- **Everything between joints is a row** in one small system per step: exact (a rod's pin), springy (a
  shaft, a mount), one-sided (teeth, cams, valve seats) or limited (friction, brakes, clutches). Stiff rows
  are implicit, which keeps teeth stable and damps ringing that is much quicker than a step.
- **The step** is at most 50 µs and half a degree of the fastest shaft, chosen at the start of a tick, and shorter
  while dogs are on their way in: whether they catch hangs on how their faces bounce. It is a
  leapfrog step that works out masses and forces once, at its middle. A crank, rod and piston that turn
  freely keep their energy within 0.1% over 1,000 turns.
- **Only what touches is solved.** Contacts that would stay open are left out of the system, and each row is worked out
  only through the joints it reaches: a frame of the Renderer's Engine at 3,000 rpm takes 3 ms instead of 6.
- **A large machine in parts.** The cost of a step grows with the cube of its contacts, of which one part may have 96. A
  `Shaft` that is `apart` cuts a machine in two, `MachineGroup`: each half takes its own steps, and every quarter of a
  millisecond (sooner on light shafts) they tell each other the shaft's torque. The half that is most out of balance
  moves the housing; the others feel that shake and give back what they change of their momentum. Swings, speeds and
  the housing's shake are as in one piece, to 0.1% and 2%. A chance, as whether a dog catches this time or the next, may fall
  out differently. The Renderer's Power Unit takes 3 ms a frame in parts and 5.3 in one piece.
- **A speed at one tick** is that at the end of a step. On a light shaft held between two stiff springs it can be a few
  rad/s off its mean; its place is right. `machineState(over:)` takes speeds from places: show and compare those.
- **A vehicle** is a part of its own in a `MachineGroup`, `ChassisSolver`. Fifteen numbers move it: six for the frame, one for each
  lower arm and each wheel, and one for the rack. It takes a step of a quarter of a millisecond, `MachineChassis.longestStep`, and
  shafts that are `apart` join its wheels to the rest. How hard the ground pushes a tyre follows from how much of the wheel's
  circle lies in it, so that a tyre climbs an edge and does not jump onto it. `MeshTree` finds the triangles near a wheel without
  trying all of them. A housing in a vehicle keeps its own places and speeds in the world, so that what its rotors do as the
  vehicle turns comes out by itself. Its mounts stand on where the frame is and goes at each meeting, and the frame gets what
  they pushed since.
- **Loose things** (`LooseSolver`) are worked out with the vehicle, in its steps of a quarter of a millisecond, and only near what
  moves: what lies still sleeps. Contacts are stiff springs, softer for the first half centimetre a second of a deep one, so nothing
  jumps. What a vehicle and what it hits give each other is equal and opposite in the same step: momentum is kept to 0.1% in a crash
  into 48 crates, which adds a millisecond to a frame in a debug build.
- It allocates nothing after `init`, and the target is compiled with `-O` in debug builds as well: a
  machine runs live in an app that is being worked on.

**Left out:** pulses that run between the cylinders' exhausts, oil films, temperatures of parts but the cylinder walls, wear, breakage, housings
that bend, springs that surge.

## Motion blur

`SceneDrawOptions.blends` adds a path-traced sample to the picture so far although objects have moved.
Pose each sample at another moment while the shutter is open and the mean is the blurred picture.
`SceneTransform.mixed(with:_:)` is a place between two; `RenderScene.unbindRigidPose()` lets go of poses that
lie on the GPU. An object that bends, or another object, begins the picture again.

## Tests

`MachinePartsTests` holds a machine in parts to the same in one piece. `MetalGraphicsMachinesTests` holds the solver to formulas (flywheels, a twisting shaft, piston motion, shaking
forces, gear play and efficiency, compression, the energy of the burn; for a gearbox a clutch's time and heat, dogs
that catch or rattle, a coasting vehicle). `SynchroSolverTests` does so for a cone ring: how long it takes, what it keeps out, a worn one, and five speeds with a stick. `ChassisSolverTests` compares a vehicle with formulas: its loads, a hill, braking, coasting,
cornering, rolling over, a differential on ice, bounces that lose nothing, and a housing on mounts in it: as on a stand when the frame is too heavy to move, and with no momentum made or lost when both float. `MeshTreeTests` holds the tree to trying every
triangle. `LooseSolverTests` drops, stacks, slides, rolls and bounces, `MachineWorldTests` drives a car into crates and compares the momentum, and
`MachineLedTests` holds a led run to one that goes by itself, `MachineNearTests` rolls wheels over bricks, planks and pebbles that others lead,
`MachineDriveTests` has a driver on a vehicle that is a point with wheels, `MachineStirTests` holds what a car does to the air to how it goes. `ChassisRecipeTests` drives a car of boxes, and through things in a scene, `BevelGearTests` turns pairs through each other's teeth. `MachineRecipeTests` does the same for gears,
solids and assemblies, `StudioGPUTests` for blended samples.
