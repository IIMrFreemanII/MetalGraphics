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
| Drives, pads (a robot's hand) | no | yes: a workcell keeps it |
| For | every new scene | scenes saved before there was a choice (`RenderScene.bodies` is nil) |

## Many bodies

`BodyWorld(_:gravity:duration:steps:on:)`. The same bodies and pushes come out the same bit for bit, whether a tick is reached by playing on, by jumping, or in another run, on one
kind of GPU.

- **Shapes** are balls, boxes, capsules, planes and hulls of 4 to 32 corners. Equal hulls share their memory.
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

### Measured

On an M4 Max, 4 small steps, after 4 s. Boxes of 20 cm that fell into one heap:

| Boxes | A tick | Memory | Points known again | Overlaps over 2 mm |
|---|---|---|---|---|
| 10 (a tower) | 0.25 ms | 1 MB | all | none |
| 4,000 | 1.1 ms | 139 MB | 99.9% | 0.06% |
| 16,000 | 1.7–1.8 ms | 349 MB | 99.6% | 0.3% |
| 64,000 | 4.2–4.8 ms | 655 MB | 99.4% | 0.9% |

A tick lasts 8.3 ms, so all of these play live. A tower of twenty costs 0.25 ms a tick with 4 steps, 0.39 ms with 8 and 0.68 ms with 16.

| What | Should be | Is |
|---|---|---|
| Friction 0.6 on a slope of 25° for 2 s | stays | 0.0000 m |
| … of 35° and 45° | 1.61 m and 5.55 m | within 1% |
| Pendulums after ten half swings | no loss | 0.08–0.16% lower |
| Twenty crooked boxes on each other for a minute | stand | the fastest 4 mm/s |

### Limits

- A loose body that more than 31 loose ones touch goes through one thread for those that found no colour, about 4 µs for each of them and each pass.
- A light thing between two heavy ones gives way: at 100 to 1 take 8 steps, and see that it holds.
- Long chains of joints stretch, as each joint is solved on its own.
- What is thinner than it goes in a tick can pass through a corner. Faces catch it: a contact is found before the tick when it closes within it.

### How it is checked

`MetalGraphicsPhysicsTests`: `BodyWorldTests` (rest, slopes, towers, heaps, jumps, halts and stops), `BodyLinkTests` (joints, bonds, pushes), and `BodyReferenceTests`: the same sums written a second time in plain
Swift (`BodyReference`), where one body follows another, against the shaders tick by tick: within 0.01 mm after half a second for what stands, 0.1 mm for what tumbles, 0.002 mm a tick in a heap of all shapes.

**Rules for the shaders** (`Shaders/Bodies.h`, `Bodies.metal`, `Contacts.metal`, `Joints.metal`):

- They are compiled for the fastest maths, which takes it that no number is endless: use `FAR`, and `isLost` to look for what is not a number.
- What two threads find in another order must not matter: pairs are sorted before anything is added up. A sum over threads is done in whole numbers.
- Pass a buffer and a number, not a reference to an entry of it: the compiler has lost writes that went through one.

## On other GPUs

The same shaders run on NVIDIA GPUs without a second text (`KernelSet`, `MetalStandIn`, [Headless.md](Headless.md)); the Renderer's `Packages/SwiftCUDA` translates them. So keep to what it knows: numbered
buffers up to 15, `#define` without parameters, no templates, no `acos` or `tan` (its README has the list).

- **Sizes that the GPU counts** (`GPUPass.indirect`) are read back there, as CUDA starts no work in sizes from its own memory. That waits, three times a tick, inside `commit`. So a world never gives such
  a GPU more than three pieces ahead.
- A shared buffer is there twice, and touching its `contents()` sends all of it again: take the pointer once, when it is made.
- Another kind of GPU rounds in another way. Each repeats itself to the bit, but a tumbling heap goes another way on each.

Tests run there with `python3 Tools/headless.py test MetalGraphicsPhysicsTests`, on a Mac through a stand-in for the GPU.
