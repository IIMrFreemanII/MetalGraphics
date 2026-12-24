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
| `Housing(joint, mounts:)` | What everything is mounted on, on springy `Mount`s: it shakes. Without one the machine is bolted down |
| `Weight(joint, kg, inertia:)` | A mass of its own |
| `Start(joint, rpm:)` | Its speed when the machine already runs; what is geared to it starts to match |
| `Rod(joint, on:, to:, length:)` | A connecting rod between a crank and a slide |
| `GearPair` | Two gears in mesh, with free play, springy teeth and their sliding friction |
| `Cam(joint, lifts:, height:, center:, duration:)` | Lifts a rocker or a slide, which may leave it |
| `Push(joint, on:, arm:, angle:, lash:)` | The end of a rocker on a slide |
| `Shaft(a, b, stiffness:, damping:)` | A shaft that twists |
| `Shaft(…, apart: true)` | The same between two halves of a large machine that nothing else joins: each is worked out on its own (▸ The solver) |
| `Spring`, `EndStop`, `Friction` | On one joint |
| `Motor(joint, torque:, rpm:, control:)` | Its torque falls to none at `rpm`. Both negative: the other way |
| `Governor(joint, holds:, torque:)` | Holds the speed that a control asks for |
| `Brake(joint, torque:, control:)`, `Clutch(a, b, torque:, control:)` | Hold until their torque is passed, then slip |
| `Clutch(a, b, torque:, pulledBy:, drag:)` | One that a lever pulls apart: it holds at 0, and at 1 only `drag` is left |
| `Freewheel(a, drives:)` | Drives one way, lets it run ahead the other |
| `Cylinder(piston:, …)` | A four-stroke cylinder: air through a throttle and two valves, a timed burn, heat to the walls |
| `Follow(joint, leader, ratio:)`, `Follow(…, path:)` | A joint that goes where another goes: a bearing's balls, a gear that a fork moves, a roller on a star |
| `Dogs(gear, on:, slide:, count:, play:, undercut:, radius:, faces:, number:)` | Lock a gear to its shaft once a slide has gone in far enough and a dog has come to a gap. Before that their faces rub |
| `Groove(drum, moves:, path:)` | A drum's groove pushes a slide both ways, with a little play |
| `Notches(joint, at:, torque:)` | A roller on a star: the joint rests only at these angles |
| `Ratchet(lever, turns:, step:, ratio:, lead:, from:)` | A lever's hook takes a drum one step on with each stroke, either way, and slips back |
| `Road(joint, mass:, reach:, drag:, rolling:, hill:, brake:)` | A vehicle's weight on a shaft, with wind, tyres, a hill and a brake |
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

`machineState` has the `gear` that is in (`number` of its `Dogs`, 0 for none), the `road` speed in m/s, and what a
`Rider` does with each control (`ridden`). A rider has only what a hand has: the same controls and what can be read.
While their switch is on, those controls are theirs.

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
- It allocates nothing after `init`, and the target is compiled with `-O` in debug builds as well: a
  machine runs live in an app that is being worked on.

**Left out:** exhaust tuning, oil films, temperatures of parts but the cylinder walls, wear, breakage, housings
that bend, springs that surge.

## Motion blur

`SceneDrawOptions.blends` adds a path-traced sample to the picture so far although objects have moved.
Pose each sample at another moment while the shutter is open and the mean is the blurred picture.
`SceneTransform.mixed(with:_:)` is a place between two; `RenderScene.unbindRigidPose()` lets go of poses that
lie on the GPU. An object that bends, or another object, begins the picture again.

## Tests

`MachinePartsTests` holds a machine in parts to the same in one piece. `MetalGraphicsMachinesTests` holds the solver to formulas (flywheels, a twisting shaft, piston motion, shaking
forces, gear play and efficiency, compression, the energy of the burn; for a gearbox a clutch's time and heat, dogs
that catch or rattle, a coasting vehicle). `MachineRecipeTests` does the same for gears,
solids and assemblies, `StudioGPUTests` for blended samples.
