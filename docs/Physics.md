# Solid bodies

`MetalGraphicsPhysics` works out how solid things fall, slide, stack, hang and break, and how cloth folds over them, along a timeline of ticks of 1/120 s. It draws nothing; `MetalGraphicsRendering` shows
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
| Things as they are, things that move by themselves, ties, ropes, joints that snap, cloth, a car among them | yes | no |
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
  share a body, and each small step goes once over all colours: gravity, the pushes of before once more, a push out of each other as a soft spring, all joints, the bodies go on, and once more
  without that spring, so that nothing is thrown by having been inside something. What bounces does so at the end of the tick.
- **What rests stays at rest** because each point is known again a tick later, by where it lies in both bodies, and begins with the push that it had.
- **A hard push goes straight.** The points of a contact move each other, so when a push changes much the solver goes over them a second time. Without it a crate that an explosion pushes at an edge
  tips to the side of whichever corner comes first, by up to 35°.
- **Joints** hold two bodies to each other, and all that hang together [are solved at once](#joints-all-at-once). [Ropes](#ropes) are made of them.
- **Cloth** (`BodyCloth`) hangs, folds and lies on all of them: [below](#cloth).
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
- **The ends of what is round go with it.** Where a ball is touched does not turn with it, or it could not roll. Where the end of a rod is touched does, but for the way from its axis to its surface (`Core` in
  `Press.h`). Without that a rod that came down askew went 61 mm into the floor. Its other end comes down up to half as fast again once the first one has hit (`TIPS`), so that is looked for before.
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
- **What hangs on it goes along with such a jump** (`BodyTrain`): crates on joints, ropes and cloth, as long as nothing else holds them, or all that does jumps too. A cape then lies on the shoulders as it did
  before. What only lies on it stays where it is.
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

### Joints, all at once

A `RigidJoint` in the settings of one body holds it to another, its `target`. In a scene that may be anything that is shown (`RenderScene.validate`): what moves by itself, and what is no solid body, which holds it as
a nail does. Whoever runs the scene gives those a body: one in `driven`, or `BodyRope.nail(at:)`. What stands bears joints and ties alike.

| Kind | Holds | Free, with limits and a motor |
|---|---|---|
| `ball` | a point | goes back to how it was joined with `stiffness`, in N·m a radian |
| `cone` | a point; leans by `swing` at most, as a shoulder does | turns about its axis from `lower` to `upper` |
| `hinge` | a point and an axis | turns about it, the same |
| `slider` | a line, and how it is turned | goes along it, in metres |
| `fixed` | all of it | |
| `distance` | how far two points are apart: a rod. With `isSlack` a line, which only holds when it is taut; with an `effort` a winch, `lower` shorter to `upper` longer | |
| `spring` | nothing: it pulls towards its `length` with `stiffness` and is slowed by `damping` | |

A motor goes at `speed` with an `effort` of at most so many N or N·m; one that is too weak for its load does all it can and sinks. `stretch` is how much a pull lengthens a joint, as a real rope's does.
With `snapsAt` it gives way when it was pulled at that hard for a tick: `BodyWorld.parted` says which did and when, and from then on the two pass through each other.

Solved one after the other, joints pass on a pull by one link each time: 100 kg made twenty links of 100 g 20% longer, and 178% when they swung. Here all joints that hang together are solved at once, twice in each small step (`Shaders/Links.metal`):

1. **One system of equations.** Every body and every joint is a node with six numbers: how much faster it goes and turns, or how much harder it pushes and twists. What touches a body with joints is in the same equations, as
   springs at its points, for the pass over what touches knows nothing of what pulls at a rope. What it does to a body without joints is told to that one, so nothing is lost.
2. **The order** is worked out once (`LinkPlan`, on the processor). In each round those nodes go that have few links and none to each other, so a chain of a hundred links takes ten rounds and not two hundred. Trees and
   chains stay as sparse as they are; a net fills up, and costs more the wider it is. All that is joined alike goes by the same plan, as a crowd of the same figures does.
3. **What loads a link makes it harder to turn.** A pull of 1,000 N at the end of a link of 100 g would turn it many times over in a small step. So a body resists turning by what loads it as well (`SCALED`), and where that grows it
   keeps its spin and not its speed.
4. **Every joint gives a little:** 10 µm under all that hangs on it (`YIELDS`), or what is held twice over would push against itself for ever. So a fixed joint leans by some tenths of a milliradian under a long lever.
5. **The hardest pulled gives way, and it alone,** in all that hangs together and in one tick. All links of a rope are pulled at alike: it would come apart at every one of them.

Two that hang together and lie in each other from the beginning never touch, such as the thigh and the belly of a figure. `collide` lets two that are joined touch.

A world with `linked: false` solves joints one after the other as before, and refuses what is new about them. `BodySettings.linked` is nil in scenes saved before.

| What | Should be | Is |
|---|---|---|
| 100 kg on twenty links of 100 g, hanging, swinging, falling until it is taut | as long as before | 0.02%, 0.05%, 0.05% longer |
| … 1,000 kg on the same | | 0.08%, 0.26%, 0.76% |
| A joint that snaps at 1,000 N, pulled at slowly: by itself, in a chain of twenty links of 100 g, of 5 g | 1,000 N | 996, 987, 997 N |
| A line of links between two posts | sag 0.2718, 1.8139, 1.3590 m | 0.2723, 1.8141, 1.3618 m |
| A limit of 60°, a cone of 45° | 60°, 45° | 60.001°, 45.002° |
| A lift with a motor of 2,000 N for 100 kg, one of 500 N | rises at 1 m/s, falls | the same |
| A swing on a spring | 0.6283 s | 0.6284 s |
| A figure of 15 bodies that falls on the floor | holds together | joints at most 0.7 mm off, 3.1 mm deep in the hit, at rest later |

| Joints | A tick |
|---|---|
| A rope of 20 links, of 200 | 0.31 ms, 0.54 ms |
| A bridge of 20 boards; with three balls of 50 kg on it | 0.49 ms, 0.91 ms |
| A net of 6 by 6 meshes, of 10 by 10, of 20 by 20 | 0.8 ms, 1.7 ms, 4 ms |
| … 6 by 6 with 100 kg in it, 10 by 10 with 200 kg | 1.5 ms, 2.9 ms |
| A figure of 15 bodies that falls | 0.5 ms |

Tried and dropped: many rounds over joints one after the other; giving what touches back what it could not do (blew up) or losing it (4% of the momentum); giving back what limits and cones could not do (only motors get
that, figures blew up); one push for each joint that is kept in the axes of the world (it gets into ways that nothing holds, so what lies along the free way is a number of its own).

### Ropes

`BodyRope` makes a rope, a cable or a line of round links along a curve, each joined to the next by a ball that goes back to how it lay. So it lies on things, winds around them, catches on them and is pushed.

```swift
let line = RopeLine.hanging(from: a, to: b, length: 2.5)                             // as it hangs by its weight
let count = BodyRope.count(length: 2.5, radius: 0.01)                                // links of five radii each, at most 300
var rope = BodyRope(through: RopeLine.even(line, pieces: count), radius: 0.01, settings: settings)   // `settings.rope` says what it is like
let nail = BodyRope.nail(at: a)
rope.tie(.first, to: nail.id, at: .zero)
rope.tie(.last, to: crate.id, at: [0, 0.25, 0])
let world = try BodyWorld([floor, nail, crate] + rope.bodies, duration: 1200)
```

- **What it is made of.** Without numbers of its own it is as heavy as rope of its thickness (`weight(radius:)`, 0.25 kg a metre at 2 cm), as easy to bend as a soft one (`stiffness(radius:)`), and stretches as nylon does.
- **As an object** (`ObjectRope` in `MetalGraphicsRendering`) it stays one object with one mesh: a curve with a **Sweep** along it. `RopeCurve` and `RopeMesh` (`MetalGraphicsGeometry`) make that mesh once more with rings
  where links meet, and `BodyRope.frames` bends it along a line through all joints that has no kink, so it is round however few links there are. Around a beam that line floats above the links by L²/8R.
- **Laid again.** `SceneObject.workOut` lays it from what its ends are tied to: with a `length` in the line that it hangs in, and exactly as long as that, else as somebody drew it, with its ends moved. One with
  a loose end goes along with what holds the other, as it lies.

| What | Should be | Is |
|---|---|---|
| 50 links, 1 cm radius, 2.5 m over 2 m | sag 0.6636 m | at most 0.17 mm off its line |
| 150 links, 4 mm, 3 m over 2 m | sag 1.0053 m | at most 0.35 mm off |
| One for 500 N with 60 kg and with 40 kg on it | tears, holds | the same |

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

### Cloth

`BodyCloth` is a surface of triangles that hangs, folds, blows in the wind, lies on things and catches them.

```swift
var sheet = BodyCloth(points: points, triangles: triangles, settings: .cotton, pins: corners.map { ClothPin($0) })   // `ClothPin($0, to: 3)` holds a point at body 3
sheet.settings.wind = [0, 0, 4]
sheet.settles = 120                                                                 // so many ticks before the first one, so that it hangs there already
let world = try BodyWorld(bodies, cloths: [sheet])
let now = try world.points(of: 0, at: 240)                                          // where each point is, in the order they were given
```

- **What it is made of** (`ClothSettings`): kg for each square metre, how hard it is to stretch along its threads, to pull askew and to bend, how thick it is, its grip. `silk`, `cotton`, `denim`, `wool`, `leather` and `rubber`
  are ready. Its bending is that of a strip 1 m wide, as fabrics are measured, and goes neither by the size of its triangles nor by how they lie (`ClothBends`).
- **Air** pushes with 0.72 N on a square metre at 1 m/s: a sheet of 200 g/m² falls flat at 1.6 m/s. `wind` is how fast the air goes, `gusts` what share of that comes in gusts, which go along with it.
- **`made`** is the form in which nothing pulls at it, when it does not begin in that. It need not be flat: a hat of leather stands, one of cotton gives a little.
- **No cloth is quite flat,** so each point begins with up to 1 mm/s across it. Else one that hangs in an upright plane by its side would stand there like a board for ever.

**In tiny steps.** A small step of the bodies is cut into 24 to 120 fine steps, as many as its stiffest and smallest threads need, and in each a point goes by the forces alone. Nothing is solved, so nothing is left over: the pins
bear what hangs on them. The other way, to put one point after another where it takes the least energy in some rounds a tick, was tried first. With 3 rounds the pins of a sheet bore 1.7 N of 2.2, and 1.2 of 51 with 5 kg
on it; a gathered curtain swung itself up with 12, and even with 48. Bending is looked at less often than threads, as often as it needs.

**It touches itself** where two places are nearer than it is thick, and at least 1 mm (`ClothSettings.least`). Patches of up to 16 triangles that come near each other are found in each small step, then their points, triangles
and edges, and every quarter of a millisecond those that touch. Springs hold these apart. When a tick ends it is counted how often the cloth goes through itself, and when that has grown the tick is given again in steps four times
finer, and then sixteen. If it goes through all the same that is how it stays, and for 60 ticks no other is given again. `crossings(at:)` tells how often it does. What goes through itself as it begins stays so.

**It touches bodies.** While the fine steps last the bodies near it are lent to it: they go along, and what it did to them they take back. So neither solver knows of the other, and both sides feel the same push.

- Balls, capsules, boxes and hulls are met by their form, an `ExactShape` by its triangles, whether it is loose or stands: in the grid that other bodies use, edges are round by up to 0.7 mm, which is most of a layer.
- **What only stands for a thing** gets a `BodyCover`. A hull with 16 corners around an arm is good enough for all that falls on it, but the skin comes out of it by up to 3 cm and would show through a sleeve. The cover says
  what the thing is really like: the hull of all points of a limb or of a whole car (`HullMesh` in `MetalGraphicsGeometry`, within 1/4000 of its size), or the triangles of a loose thing. Only cloth meets it.
- **Edges and corners** that come between the points of a cloth are looked for once in each small step (`Shaders/ClothSharp.metal`). What is round enough needs none of that.
- **What a point carries makes it heavier,** up to 64 times and by no more than 0.5% of what presses it: harder to move, not a greater load. A grain of cloth cannot hold back the corner of a crate of 50 kg otherwise.

**What holds it.** A `ClothPin` without a body keeps a point where it began. With one the point goes exactly where that goes, and pulls at it if it is loose: a crate hangs on a strip.

**How it is shown.** `ObjectCloth` (`MetalGraphicsRendering`) makes a cloth of an object and keeps it one object with one mesh. `SheetMesh` gives an open surface its thickness, `FinerSurface` makes four triangles of each, and `SurfaceWays`
finds for every point how the surface lies there: one matrix each, which turns the light along. New points between two old ones lie on the curve through both and their neighbours. In triangles of 4 cm a roll with a radius
of 12 cm is 0.1 mm off, where flat triangles are 1 mm off. `BodyWorld.lying(_:at:)` says what each point lies on, so that no curve swings into that: a cloth went 4 mm into its table and now 0.3 at most. What has more
than 30,000 triangles is drawn as it is.

Its triangles should be of one size. `SurfaceGrain` tells whether they are, and the operation **Triangles** lays such ones ([Operations.md](Operations.md)).

| What | Should be | Is |
|---|---|---|
| What the pins of a curtain bear | 1.964 N | 1.963 N |
| … of a sheet held all round, with a ball of 50 g, of 1 kg, of 50 kg on it | 2.151, 11.47, 492.2 N | 2.144, 11.46, 491.3 N |
| How stiff a strip over an edge is, by how far it hangs down, in square halves and in even triangles | 5.00e-5 N·m | 5.00e-5, 5.20e-5 |
| What it takes to roll up a sheet, on six different grids | the same | −3.4 to 4.2% |
| A flat sheet falls | at 1.602 m/s | within 0.005 |
| Crates that fall on a sheet which hangs by its corners, in 13 ways | never more energy than before | 0.01% more at most; all come to rest |

| Cloth, 4 small steps | Points | A tick |
|---|---|---|
| A sheet of 1 m that falls over a ball, in triangles of 2, 1 and 0.5 cm | 2,601, 10,201, 40,401 | 1.8, 3.0, 14 ms |
| … of 1 cm over a box; held by its corners with six crates on it | 10,201 | 3.6 ms; 4.0 ms, at most 4.4 |
| A curtain of 1 m on six pins | 10,201 | 2.5 ms |
| A sheet that stands on its edge and falls in folds | 5,151 | 3.7 ms |
| Ten sheets that lie on each other | 4,410 | 3.8 ms |

A tick in which it would go through itself costs about 20 times as much, once. 10,201 points need 12 MB and 20 ms to begin with, 40,401 need 50 MB.

**What is easy to break again** in how it touches things:

- Each fine step works a contact out anew, from where both forms are then. One whose place and plane stayed for a small step fed what swung.
- What will hold after a little tilt or slide counts beforehand, and what takes over from another contact is as stiff as that at once. One that is missing in one small step and there in the next lifts a sheet up.
- A contact may get softer in a small step, never stiffer while something presses it, and begins with what its points bore before.
- What counts beforehand makes the others softer: beyond 5% (`LIES`) everything trembles.
- Beside a triangle the distance goes to its nearest place, but only for a corner that is still in front of it. The edge of a body ends where another of its faces is as far out. Where two edges run nearly side by side the way
  out lies between both faces that meet there.
- A point gets heavy at once, but lighter only by half in every 12 ticks, and only when it did not need half of that meanwhile.
- An open sheet has two sides: the cloth stays on the one that it comes from.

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
walls held by ties, things on joints, ropes, pieces, copies, or things that move by themselves. Else it keeps what is loose to itself, as before.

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
- In scenes saved before joints were solved at once long chains stretch, and rods that land askew go up to 6 cm into the floor.
- **Ropes.** One over a beam creeps when it is within some 15% of what friction holds, and one that slides over it is braked as its links pass: 0.47 m instead of 0.57 m after half a second. A light one that is hit by something
  of 5 kg at 3 m/s goes up to 20 mm into it for a tick. A thin line swings on for 20 s and more, as there is no air to slow it. Three ropes side by side let a ball slip through between them: tie them into a net.
- **Cloth** does not tear. A car takes it along and does not feel it, ties are not loaded by it, and while it settles all loose things stand where they begin. What is thinner than about 0.5 mm does not hold it well, and a pull of 500 N on
  a metre of it would press an edge some 0.3 mm through its middle. What hits it hard gives it up to 1% more or less than it loses, as its points are heavier then. A stiff cloth of very small triangles bends more easily than it
  should: `isSofter` says so. At most 4,095 triangles may meet at a point.
- **Not to hold on to:** a guest, and what ties or a group of before hold together. Their own solvers would have to know of the pull.
- **What nothing stops,** such as the foot of a figure that walks, presses a light box into the ground when it steps on it, by up to 3 cm for one of 10 cm. It comes out again.
- **A ball in a bowl** rests up to 3 mm beside its lowest place where the bowl is as good as flat there: 0.2 mm deep it touches facets on all sides that slope by 1.4°.
- **Rods and boards** that land askew at 10 m/s lie up to 1.7 mm in the floor for a tick, thin boards of 1 m up to 5 mm. At 60 m/s one end can be 4 cm in.
- What is thinner than it goes in a tick can pass through a corner. Faces catch it: a contact is found before the tick when it closes within it. Thin cups at 40 m/s and more get into walls of 8 mm in a few
  of 100 throws.
- Loose things as they are cost by their surface: 1,000 hollow ones 7 ms a tick.
- Things that fall on something in the tick in which that is stopped are up to 5.5 mm in it for a part of that tick.
- Two things that one part is tied to and that move against each other: it goes with the first. A long thing breaks near where it is hit.

### How it is checked

`MetalGraphicsPhysicsTests`: `BodyWorldTests` (rest, slopes, towers, heaps, jumps, halts and stops), `BodyLinkTests` (joints, bonds, pushes), and `BodyReferenceTests`: the same sums written a second time in plain
Swift (`BodyReference`), where one body follows another, against the shaders tick by tick: within 0.01 mm after half a second for what stands, 0.1 mm for what tumbles, 0.002 mm a tick in a heap of all shapes.

Exact shapes, ties and joints that are solved at once have no second text. `LinkTests` and `RopeTests` hold joints and ropes against formulas, `LinkPlanTests` solves by the order in doubles; `ExactShapeTests` and `BodyShapeTests` hold them against forms that are known (a ball in a bowl lies within 2 mm of its lowest point), `BodyHollowTests` throws rings and
cups, `BodyTieTests` against formulas: a beam breaks at the load that its section says. `ClothTests` holds cloth against formulas (what pins bear, how a strip hangs over an edge, how fast a sheet falls) and looks for triangles that go through each other,
`ClothFormTests` lays it over every kind of body and measures how far it is from it. `BodyWayTests` has doors and lifts, `BodyGuestTests` a lump on springs, and `VehicleGuestTests` a car against what its own solver does
with the same crate, ramp and pebbles.

**Rules for the shaders** (`Shaders/Bodies.h`, `Press.h`, `Shapes.h`, `Exact.h`, `Bodies.metal`, `Contacts.metal`, `Exact.metal`, `Joints.metal`, `Links.metal`, `Press.metal`, `Ties.metal`, and for cloth `Cloth.h`, `Cloth.metal`,
`ClothThings.metal`, `ClothSharp.metal`, `Away.h`):

- They are compiled for the fastest maths, which takes it that no number is endless: use `FAR`, and `isLost` to look for what is not a number.
- What two threads find in another order must not matter: pairs are sorted before anything is added up. A sum over threads is done in whole numbers.
- Pass a buffer and a number, not a reference to an entry of it: the compiler has lost writes that went through one.
- **A scene without anything new keeps its bits.** The fastest maths adds up in another order as soon as anything near changes, even behind a branch that is never taken, and even where a flag that is known when it is
  compiled takes the new part out. So what is new in a kernel that every scene runs has a text of its own, function and kernel (`Press.h` beside `Bodies.metal`), and the old text stays as it is. Whole numbers may
  change freely. No test of today sees such a change: before one, write down fingerprints of scenes by the merged code (`world.bits(at:)`) and compare.
- No small arrays with a running number in the kernel that presses: they made the whole solver 40 to 60% slower. Work such values out again. One thread that turns a 6 × 6 matrix around with loops took 12 µs, written out in
  blocks of 3 × 3 it takes 0.7.
- What two kinds of things do differently gets a function each, not one with questions in it: with flat and round contacts in one, flat ones took a third longer.
- Many short rounds one after another belong into one group of threads with `threadgroup_barrier` between them, not into a dispatch each, which costs 0.85 µs: nets went from 20 to 4 ms with both.
- After a tick that halted the later ones of the same piece still run. Every kernel does nothing then, or writes zeros, and reads nothing of its own tick.
- What makes a tick be given again may not depend on how it was given, or it never ends.
- No search may go on without a bound. A place that is no number makes a range of cells without end, and the GPU hangs. A list that is full must halt the tick, or things pass through each other and nobody is told.
- An argument table keeps what was set last under a number. After a change to what a kernel is given, run a test once with `MTL_SHADER_VALIDATION=1`: a kernel that reads the buffer of another one says nothing by itself.

## On other GPUs

The same shaders run on NVIDIA GPUs without a second text (`KernelSet`, `MetalStandIn`, [Headless.md](Headless.md)); the Renderer's `Packages/SwiftCUDA` translates them. So keep to what it knows: numbered
buffers up to 15, `#define` without parameters, no templates, no `acos` or `tan` (its README has the list).

- **Sizes that the GPU counts** (`GPUPass.indirect`) are read back there, as CUDA starts no work in sizes from its own memory. That waits, three times a tick, inside `commit`. So a world never gives such
  a GPU more than three pieces ahead. Cloth counts far more often, and how long that takes there has not been measured yet.
- A shared buffer is there twice, and touching its `contents()` sends all of it again: take the pointer once, when it is made.
- Another kind of GPU rounds in another way. Each repeats itself to the bit, but a tumbling heap goes another way on each.

Tests run there with `python3 Tools/headless.py test MetalGraphicsPhysicsTests`, on a Mac through a stand-in for the GPU.
