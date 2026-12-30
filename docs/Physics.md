# Solid bodies

`MetalGraphicsPhysics` works out how solid things fall, slide, stack, hang and break, along a timeline of ticks of 1/120 s. It draws nothing; `MetalGraphicsRendering` shows
where they are (`RenderScene.bindRigidPose`). The plan for all of it, with its reasons and trials: `docs/PhysicsPlan.md` in the Renderer. The module also holds small solvers of
their own: robots and mechanisms (`MachineTrack`), bending strips (`FlexTrack`), muscles, people on foot (`PedestrianWorld`). Gears and cars are [Machines.md](Machines.md).

```swift
var crate = RigidSettings(mass: 8)                       // friction 0.6, no bounce
crate.velocity = [2, 0, 0]
let bodies = [RigidBody(shape: .plane, settings: RigidSettings(mass: 0))]     // mass 0 stands
  + places.map { RigidBody(shape: .box(half: [0.25, 0.25, 0.25]), position: $0, settings: crate) }
let world = try BodyWorld(bodies, duration: 1200, steps: 4)
let frame = try world.evaluate(at: 600)                  // on the processor: where each is, and what touches
scene.bindRigidPose(try world.poseBuffer(at: 600), ids: ids, centers: centers)  // or straight to the picture
```

There are two worlds, and both are a `SolidWorld`, so whatever carries, throws or floats things (`WaterFloats`, `ScenePush`) takes either.

| | `BodyWorld` | `RigidWorld` |
|---|---|---|
| Bodies, with those that stand for a group | 65,536 | 4,096 |
| Way | small steps with soft contacts, all pairs of a colour at once on the GPU | rounds of pushes for whole ticks |
| Things as they are, things that move by themselves, ties, a car among them | yes | no |
| Drives, pads (a robot's hand) | no | yes: a workcell keeps it |
| For | every new scene | scenes saved before there was a choice (`RenderScene.bodies` is nil) |

## Many bodies

`BodyWorld(_:gravity:duration:steps:on:)`. The same bodies and pushes come out the same bit for bit, whether a tick is reached by playing on, by jumping, or in another run, on one
kind of GPU.

- **Shapes** are balls, boxes, capsules, planes, hulls of 4 to 32 corners, and [things as they are](#things-as-they-are). Equal ones share their memory.
- **Rolling.** `RigidSettings.rolling` slows what is round, as a share of what presses it down: a ball loses 5/7 of rolling · g, and stands on a slope whose tangent is below it. Of two that
  touch the larger counts, so a floor begins with 0.
- **Steps.** A tick is 4 small steps, or 8 or 16 (`BodyWorld.choices`). More carry heavier things on lighter ones: 800 kg on nine crates of 8 kg stand with 8. They cost more: see below.
- **A tick** finds what may touch in a grid of cells with a side for each size of body, then the points where pairs touch, up to eight. It gives pairs colours, so that no two of a colour
  share a body, and each small step goes once over all colours: gravity, joints, the pushes of before once more, a push out of each other as a soft spring, the bodies go on, and once more
  without that spring, so that nothing is thrown by having been inside something. What bounces does so at the end of the tick.
- **What rests stays at rest** because each point is known again a tick later, by where it lies in both bodies, and begins with the push that it had.
- **A hard push goes straight.** The points of a contact move each other, so when a push changes much the solver goes over them a second time. Without it a crate that an explosion pushes at an edge
  tips to the side of whichever corner comes first, by up to 35°.
- **Joints** are balls, hinges, sliders, distances and fixed ones (`RigidJoint`), with limits and motors.
- **Bonds** (`RigidBond`) hold bodies together as one with the mass of all until something hits it harder than `strength`; that tick is then worked out again without them.
- **From outside:** `RigidSettings.impulses` at their ticks, `control(at:reading:)` for pushes that depend on where things are by then, and `push(at:_:)` for what is worked out beside it, tick by tick, as
  water is. What pushes in a tick does so in equal shares in its small steps. All at once it would slide a crate that should rest: one that water half carries on a slope of 10° went 5 mm a second.
- **Going there without waiting.** `advance(to:within:)` goes on for so many seconds and says how far it got, for a picture on a screen; `goAhead(to:)` sends the next ticks and returns at once, so
  that a scene that plays finds them ready.

`retries`, `tickMilliseconds` and `allocatedBytes` say how it does.

### What is kept

Where all bodies are (64 bytes each) stays for as many ticks as fit into 256 MB: for a few bodies the whole timeline. All that a tick begins with, contacts too, is kept twice a second in at most
400 MB; when these are full every second one goes. A jump back begins at the last of them. Memory that a picture still draws from is never written again (`BodySlice`).

A tick for which there is no room for pairs or points, or in which a bond breaks, halts: the kernels after it do nothing, the room grows or the bond goes, and the piece is sent again from the last state that
is whole. A GPU that macOS stopped is the same case ([GPUStops.md](GPUStops.md)).

### What rests, and what lands

A contact with a push that is remembered is a spring with a memory. Some of what follows from that is easy to break again. It holds for worlds in which some body has a `rolling`, as every new one does; those of scenes
saved before go through kernels of their own and keep their bits.

- **As stiff as four points.** With one pass a small step a pair with four points is as stiff as K = 2.47 of its mass for each step squared, and the pass takes G = 1.9 of its speed. A slow sway grows by
  leak · (K − G) / 2G a step, so stacks whose pairs touch at eight points swayed for ever. All points of a pair that push the same way are together as stiff as four, and what rocks on
  something flat loses 1% of what presses it a step. Towers of twenty need that stiffness, so with 4 steps they only just stand.
- **Which points count may not change for nothing.** Those that were there a tick ago go first and have a margin. A crooked stack then comes to rest within four seconds.
- **Flat landings.** The speeds that move the arms of pushes are read once, and a row goes over its points up to 16 times as long as that changes a speed by more than 5 cm/s. A box that falls
  flat from 10 m tips by less than 0.003 rad. One that lands on an edge does rock: by theory by 2% of its fall, here by less.
- **Rest is not zero.** What lies on something is 0.2 mm in it (`SINK`), and trembles by 1e-8 m and 1e-7 rad a tick. Take 1 mm for "it has not moved", more for loose layers on each
  other, and compare turns as quaternions of either sign: angles flip at half a circle.
- Tried and dropped: depth mended beside the speed, passes that go too far, no leak close to rest, points always in the same order, rows backwards in the second pass, softer contacts for all, that
  second pass twice, always two rounds.

### Measured

On an M4 Max, 4 small steps, after 4 s. Boxes of 20 cm that fell into one heap:

| Boxes | A tick | Memory | Points known again | Overlaps over 2 mm |
|---|---|---|---|---|
| 10 (a tower) | 0.25 ms | 1 MB | all | none |
| 4,000 | 1.1 ms | 139 MB | 99.9% | 0.06% |
| 16,000 | 1.7–1.8 ms | 349 MB | 99.6% | 0.3% |
| 64,000 | 4.2–4.8 ms | 655 MB | 99.4% | 0.9% |

A tick lasts 8.3 ms, so all of these play live. A tower of twenty costs 0.25 ms a tick with 4 steps, 0.39 ms with 8 and 0.68 ms with 16.

| Scene | A tick |
|---|---|
| 10,000 stones on hills of 80,000 triangles, on a plane | 4.7–5.0 ms, 1.4–1.5 ms |
| 1,000 boxes on hills of 20,000 triangles, on a plane | 1.8 ms, 0.93 ms |
| 100 rings, cups and bowls as they are, on hills | 4.9 ms |
| 500 and 4,000 bricks held by ties, standing | 0.17 ms, 0.20 ms |
| … 500 of them in the tick in which 50 kg hit them at 10 m/s, and after it | 11 tries, 1.1 ms and less |
| Beside 200 crates: a crowd of 1,000 that pushes, of 5,000 | 2.5 ms, 9 ms |
| A car that drives through 500 bricks: before, in the hit, after it | 5 ms, up to 110 ms, 7–9 ms |

| What | Should be | Is |
|---|---|---|
| Friction 0.6 on a slope of 25° for 2 s | stays | 0.0000 m |
| … of 35° and 45° | 1.61 m and 5.55 m | within 1% |
| Pendulums after ten half swings | no loss | 0.08–0.16% lower |
| Twenty crooked boxes on each other for a minute | stand | the fastest 4 mm/s |

### What moves by itself

A body of mass 0 whose number is in `driven` is at each tick where `places` says, and pushes others with the speed and spin that lie between two places. Nothing pushes it back.

```swift
let world = try BodyWorld(bodies, driven: [door])
world.places = { tick, waits in [BodyPlace(position(tick), rotation(tick))] }   // one for each number in `driven`; nil when it is not known yet and nobody waits
try world.changed(after: 240)                                                   // it goes another way from then on: what was worked out up to there stays
```

- `BodyPlace(…, jumps: true)` puts it there without pushing anything, as when a walk begins again. `BodyPlace.away` is for what is not there at a tick.
- `RigidShape.standing(positions, indices)` finds what it is met by: a hull when that is as good as the thing (closed, at most 512 places, the same volume within 1%), else its triangles. For
  the limbs of a figure `ObjectLimbs` (`MetalGraphicsRendering`) finds the points that go with each joint, and `RigidShape.convex(fitting:corners:)` a hull around them.
- Things without mass do not meet each other: neither what stands and what moves by itself, nor a thing that is tied to something that stands.

### Things as they are

`ExactShape` meets others with its holes and hollows (`.exact`). Making one takes tens of milliseconds and it never changes: make it once and share it.

- `ExactShape(standing:_:)` is for what stands or moves by itself: up to 1,000,000 triangles in a tree. It may be an open sheet, which is met from both sides.
- `ExactShape(loose:_:cell:)` is for what has a mass: places on its surface, and how far everything in a box around it is from that surface, in a grid whose longest side has 80 cells. It has to
  be closed. The body's middle is the middle of its mass and not the origin of its points: `body(_:_:)` and `thing(_:_:)` go from one to the other.
- **A pair is shared out.** One GPU thread is slow: 20–25 µs for a triangle of a crate of 1 m, 0.5 µs for a step down the tree. So a pair is cut into parts, and their points are gathered after that (`bodyMeet`,
  `bodySettle`). The 32 threads of a SIMD group wait for the slowest of them, so a few heavy parts go in groups of one thread and are 2.5 times faster, many light ones in groups of 64; both are
  equal near 9,000 parts.
- **Thin things have a right side.** Each side of a flat one is looked at by itself. A place outside goes with the side that it comes in by, one inside with the nearest side that it can lie on, and
  only when both walls together are more within each other than outside. A kept point keeps its side.
- **Ticks in parts.** A ring that comes down on its edge turns by more than a radian a tick, which one search at its beginning cannot see. Where something loose goes farther in a tick than 0.8 (1.6) of
  its reach, and what it meets is no thicker than that way, the tick is done in 2 (4) parts, each with a search of its own. The first search always covers the whole tick, so how many parts it
  needs does not depend on how it was asked.

### Ties

A `BodyTie` holds two bodies to each other where they share a face, and gives way by itself, as mortar does. `SharedFaces.between(_:)` (`MetalGraphicsGeometry`) finds the faces of things that touch
or nearly do, each with its area, middle and how it spreads. `RigidBond.tension` is a material's strength in MPa for whoever makes the ties; a tie has it in Pa.

- **What hangs together moves as one body** (`BodyWholes`), so a wall costs as much as one box while it stands. What is tied to something that stands, stands.
- **What a tie bears is worked out in two parts.** What lasts, such as weight, is shared by how stiff the way to the ground is, and goes on from tick to tick: it is found by and by, for a wall of 25 rows in
  about 60 ticks. What comes suddenly is worked out from nothing each tick in 8 rounds, so that a hit strains what is within 8 ties of it, about as far as a wave of bending gets in a tick.
  What lies there since the beginning counts as lasting at once.
- **When one gives way the tick is given again**, now without it, so what flies on has lost what the wall took and no more. Each time those give way that bear too much and at least 0.7 of the most in their whole.
  That share falls to 0 by the 16th time, and after 32 the rest waits for the next tick. `snapped` says which gave way and when.
- Pieces that were tied may lie up to 2 mm within each other, or 3% of the thinner one: neither pushes them apart nor counts as depth.
- Tried and dropped: a multigrid for what lasts, the contacts' own pushes for what comes suddenly, springs to the ground there, 64 rounds (far too much breaks, by bending that has not got
  there yet).

### What has a solver of its own

A car has springs, tyres, gears and an engine in a solver of its own ([Machines.md](Machines.md)), and still breaks through a wall and is slowed down. Such a thing is a **guest** (`BodyGuest`, `GuestSolver`): among the
bodies it is one of its whole weight, made of the bodies in `bodies`.

1. A tick goes first on the GPU. There the guest begins as its own solver says, without gravity, and with the change of speed that its own forces gave it in the last tick, up to 0.25 m/s: without that a
   crate on its roof sank in and was thrown up a hundred times a second.
2. What the others did to it comes back as a `BodyBlow`: impulse and twist, spread evenly over the tick, and how much farther it was pushed out of something.
3. Its own solver goes through the same tick with that. If ties give way, step 1 is given again, so the guest loses only what the wall took.

It may also touch bodies by itself, as wheels do. Before each tick `reaches(at:)` says where, `pushes(from:near:)` is told what is near there (`BodyNear`, up to 96, those that they lie on included) and
answers with pushes (`BodyShove`) that act in this very tick. Pushes that come a tick late are not stable: a tyre of 190,000 N/m on a brick of 4 kg gave kicks of 17 m/s.

A world with guests goes one tick a piece, so the processor waits for each. Several guests work. Test: `BodyGuestTests`, `BodyNearTests`.

### A car among them

`VehicleGuest` (`MetalGraphicsRendering`) makes a guest of the vehicle of an `AssemblyPose`. `SceneSurroundings.goesAmong` says when that is needed: when something is around that its own solver does not take, such as
walls held by ties, things on joints, pieces, copies, or things that move by themselves. Else it keeps what is loose to itself, as before.

- **Wheels.** The car's solver goes through the tick once as a trial, with what is near its wheels as loose things of its own. What each of these got from the wheels is what they push in the GPU's
  tick. Without a blow that trial is the tick; with one it is done again.
- **What is handed over** is capped at 9.5 m/s · mass for each thing and tick: a load F presses something of mass m into the ground by F · h² / 2.47 m, 70 mm for 4,000 N on 0.1 kg. A tread
  throws nothing off faster than 3 m/s. So pebbles stay where they are and planks bear a car.
- **Its level ground** comes with it (`VehicleGuest.join`), so that things beside the road lie on what the car drives on. Marked ground whose edge or underside lies exactly in that level lifts a wheel up to 2 mm
  more or less, by rounding; 1 mm above it there is no such thing.
- **What it costs.** The app's car takes 2.8 ms a run of its solver, in a tick with a blow two of them. In a hit a tick is tried up to 17 times and has up to 200 rows that find no colour, as the car can
  take only one a colour, and one thread solves these. A picture then lags about half a second and catches up.
- In slow motion others see its speed times the pace, so what it pushes with goes down by the pace squared. Only the car is slowed.

### Limits

- A loose body that more than 31 loose ones touch goes through one thread for those that found no colour, about 4 µs for each of them and each pass.
- A light thing between two heavy ones gives way: at 100 to 1 take 8 steps, and see that it holds.
- Long chains of joints stretch, as each joint is solved on its own.
- What is thinner than it goes in a tick can pass through a corner. Faces catch it: a contact is found before the tick when it closes within it. Thin cups at 40 m/s and more get into walls of 8 mm in a few
  of 100 throws.
- Loose things as they are cost by their surface: 1,000 hollow ones 7 ms a tick.
- Things that fall on something in the tick in which that is stopped are up to 5.5 mm in it for a part of that tick.
- Two things that one part is tied to and that move against each other: it goes with the first. A long thing breaks near where it is hit.

### How it is checked

`MetalGraphicsPhysicsTests`: `BodyWorldTests` (rest, slopes, towers, heaps, jumps, halts and stops), `BodyLinkTests` (joints, bonds, pushes), and `BodyReferenceTests`: the same sums written a second time in plain
Swift (`BodyReference`), where one body follows another, against the shaders tick by tick: within 0.01 mm after half a second for what stands, 0.1 mm for what tumbles, 0.002 mm a tick in a heap of all shapes.

Exact shapes and ties have no second text. `ExactShapeTests` and `BodyShapeTests` hold them against forms that are known (a ball in a bowl lies within 2 mm of its lowest point), `BodyHollowTests` throws rings and
cups, `BodyTieTests` against formulas: a beam breaks at the load that its section says. `BodyWayTests` has doors and lifts, `BodyGuestTests` a lump on springs, and `VehicleGuestTests` a car against what its own solver does
with the same crate, ramp and pebbles.

**Rules for the shaders** (`Shaders/Bodies.h`, `Shapes.h`, `Exact.h`, `Bodies.metal`, `Contacts.metal`, `Exact.metal`, `Joints.metal`, `Ties.metal`):

- They are compiled for the fastest maths, which takes it that no number is endless: use `FAR`, and `isLost` to look for what is not a number.
- What two threads find in another order must not matter: pairs are sorted before anything is added up. A sum over threads is done in whole numbers.
- Pass a buffer and a number, not a reference to an entry of it: the compiler has lost writes that went through one.
- **A scene without anything new keeps its bits.** The fastest maths adds up in another order as soon as anything near changes, even behind a branch that is never taken. So what is new in a kernel that every
  scene runs is a kernel of its own, or a flag that is known when it is compiled (`press(…, bool along)`). Whole numbers may change freely.
- No small arrays with a running number in the kernel that presses: they made the whole solver 40 to 60% slower. Work such values out again.
- After a tick that halted the later ones of the same piece still run. Every kernel does nothing then, or writes zeros, and reads nothing of its own tick.
- What makes a tick be given again may not depend on how it was given, or it never ends.

## On other GPUs

The same shaders run on NVIDIA GPUs without a second text (`KernelSet`, `MetalStandIn`, [Headless.md](Headless.md)); the Renderer's `Packages/SwiftCUDA` translates them. So keep to what it knows: numbered
buffers up to 15, `#define` without parameters, no templates, no `acos` or `tan` (its README has the list).

- **Sizes that the GPU counts** (`GPUPass.indirect`) are read back there, as CUDA starts no work in sizes from its own memory. That waits, three times a tick, inside `commit`. So a world never gives such
  a GPU more than three pieces ahead.
- A shared buffer is there twice, and touching its `contents()` sends all of it again: take the pointer once, when it is made.
- Another kind of GPU rounds in another way. Each repeats itself to the bit, but a tumbling heap goes another way on each.

Tests run there with `python3 Tools/headless.py test MetalGraphicsPhysicsTests`, on a Mac through a stand-in for the GPU.
