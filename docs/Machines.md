# Machines

Gears, cranks, springs, clutches and engines that move by the forces in them. `MetalGraphicsMachines`
is the solver: a few dozen joints and what acts between them, stepped on the CPU in double precision.
`MetalGraphicsRendering` lets an assembly hold one: its joints are the bodies, its meshes their masses.
The Renderer's Engine and Gear Train are built on it (`docs/Renderer.md` ▸ Machines there), and why it
is as it is: `docs/MechanicalSimulationPlan.md` there.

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
| `Spring`, `EndStop`, `Friction` | On one joint |
| `Motor(joint, torque:, rpm:, control:)` | Its torque falls to none at `rpm`. Both negative: the other way |
| `Governor(joint, holds:, torque:)` | Holds the speed that a control asks for |
| `Brake(joint, torque:, control:)`, `Clutch(a, b, torque:, control:)` | Hold until their torque is passed, then slip |
| `Freewheel(a, drives:)` | Drives one way, lets it run ahead the other |
| `Cylinder(piston:, …)` | A four-stroke cylinder: air through a throttle and two valves, a timed burn, heat to the walls |

`Machine(timeScale:running:settle:)` names the control that slows its time, the one that says it already
runs at the start, and how many seconds it has run by then. For the first third of those it is kept up to its
`Start` speeds, so that a load does not stop an engine before its first charge has burnt.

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
- **The step** is at most 50 µs and half a degree of the fastest shaft, chosen at the start of a tick. It is a
  leapfrog step that works out masses and forces once, at its middle. A crank, rod and piston that turn
  freely keep their energy within 0.1% over 1,000 turns.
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

`MetalGraphicsMachinesTests` holds the solver to formulas (flywheels, a twisting shaft, piston motion, shaking
forces, gear play and efficiency, compression, the energy of the burn). `MachineRecipeTests` does the same for gears,
solids and assemblies, `StudioGPUTests` for blended samples.
