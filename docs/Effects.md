# Effects

Smoke that flows as air does: it rises where it is warm, drifts with the wind, curls, and goes around things. Fire that burns a
fuel, as tall, as hot and as restless as measured fires are, and that lights what is around it.
`MetalGraphicsEffects` works out the air on the GPU and holds how an effect is made; it draws nothing.
`MetalGraphicsRendering` shows smoke and flames, `MetalGraphicsSound` gives fire its roar (`docs/Sound.md`). The plan, with
explosions and water to come, its reasons and first measurements: `docs/EffectsPlan.md` in the Renderer.

## In a scene

```swift
let recipe = try EffectGraph.smoke.recipe()
let box = try AirBox(size: recipe.size, cell: recipe.cell, closed: recipe.floor ? .floor : [])
let air = try AirSolver(box, on: device)
for _ in 0..<240 {                                        // two seconds
  try air.step(weather: recipe.weather, sources: sources, obstacles: obstacles)
}
scene.smoke = [SceneSmoke(id: id, volume: try air.volume(), look: recipe.look)]
```

- Everything is in metres, seconds, grams of soot and kilowatts. One step is 1/120 s, a tick of the timeline.
- `step` returns at once unless the GPU is four steps behind. `volume()` is what the smoke looks like after the last
  step; it stays as it is while the air goes on. `state()` waits for the GPU and says how much smoke and heat there is,
  how fast the air is and how many cells are in use; `state(waiting: false)` gives what the last finished step
  found, a few steps ago at most. `takeBurnt()` gives the kilowatts of every step since it was asked last.
- Smoke that reaches an open side of its box is gone. `volume(fading: 0.5)` shows it ever thinner over the last half metre, so that
  it does not end in an edge.
- An obstacle says where it is **at the end** of a step, how fast it goes and turns. The air sticks to it. At most 32
  obstacles and 32 sources.
- The same box and the same steps give the same bits, every time. `EffectTrack` uses that for a timeline, see below.
- `save()` keeps the whole air as a `Moment`, and `restore(_:)` goes on from there as if nothing had been between, bit for bit.
- `RenderScene.smoke` lives only while the app runs. A scene file holds the graph instead, in `SceneObject.effect`
  (file version 6). Such an object is not drawn itself, and clicks go through it.
- At most 8 volumes are drawn at once.

## Along a timeline

```swift
let memory = EffectMemory()                               // one for all effects of a scene, 2 GB
let store = try EffectStore(folder)                       // 10 GB on disk, for renders
let track = try EffectTrack(box, fading: 0.5, on: device, memory: memory, store: store)
_ = try track.go(to: tick) { tick in AirInput(…) }        // what the step to a tick is told
scene.smoke = [SceneSmoke(id: id, volume: track.shown!.volume, look: recipe.look)]
```

- **The same tick is the same picture**, by playing, by jumping, in a still or in a film. `Input` may depend on nothing but the tick.
- Each tick has a name (`AirName`) made of the box, all that its steps were told, the shaders, the GPU and the system. What is kept is found by that name.
  So a change costs new steps only from the tick on where it tells them something else, and undoing it costs none. Call `change(after:)` when a step may be
  told something else.
- **`EffectMemory`** keeps the pictures that were shown, packed without loss to about a seventh, and the whole air once a second. What is not kept is
  worked out from the nearest whole air before it. When it is full, the pictures that were not shown for longest go first.
- **`EffectStore`** keeps pictures on disk under the same names, for the next render, also after a restart. Files are written in the background. Over its limit
  those used longest ago go first, and it takes no more when less than 10 GB would stay free (`isFull`). It holds pictures, not whole airs: a film that goes
  on beyond what is there works its air out from the start.
- `go(to:going:)` stops when `going` says so, and `near` accepts a picture of shortly before while playing.

**An open shutter:** a picture made with `volume(moves: true)` knows how fast its air goes, and `AirMover.moved(_:by:)` shows it a little earlier or later
without another step. Smoke and light stay as much as they were.

## How an effect is made

An `EffectGraph` holds nodes and the wires between them, and is saved as JSON. `recipe()` turns it into what the solver
takes, or says what is missing. `EffectNodeKind.definition` has the names, ranges, units and help of every setting, so an
app can build its controls from it.

| Group | Nodes |
|---|---|
| Sources | **Point**, **Shape** (a form of its own, or an object of the scene that it follows), **Burner** (fuel, kW, radius, lit or not) |
| Forces | **Wind**, **Turbulence**, **Objects** (what the smoke flows around) |
| Solvers | **Air** (cell size, box, floor, cooling, fading) |
| Look | **Smoke Look** (colour, density), **Fire Look** (brightness, blue), **Output** |

`EffectGraph.smoke` and `EffectGraph.fire` are ready to use.

## The solver

`AirSolver`, `Shaders/Air.metal`. Air lies in blocks of 32 cells a side, and only blocks that hold smoke, heat or moving
air are worked out. Large boxes take memory only for those.

| Pass | Does |
|---|---|
| move speed | The speed moves along with itself: back, forth, and half of the error taken off (MacCormack), held within its neighbours |
| move smoke | Smoke and heat go through the faces between cells, one direction after another. What leaves one cell comes into the next, so none is made or lost |
| push | Sources, objects, warm air that rises, turbulence, eddies made stronger |
| pressure | A multigrid that lets no air be squeezed, one round a step |
| measure | What each block holds, and which ones the next steps need |

In every second step the push of the pressure is given once more to what moves in the next one (after Narain, Zehnder and
Thomaszewski, 2019). Eddies keep their force that way.

`steps`, `rounds`, `quiet` and `mostCells` are explained where they are declared. Under `MG_PROFILER` every pass is a GPU
pass in the Profiler (**air: pressure**); without it `measuresPasses` gives the times in `state().passes`.

## Fire

A `Burner` lets gas of a fuel into the air: wood's, petrol's or propane's. It burns where it meets oxygen, as fast as air mixes in,
and is out where it is too cold to catch or has no oxygen left. What burns gives heat, and soot by the fuel. Hot gas swells, rises and draws in fresh air, and
so the flame's height, its necking and its puffs come of themselves; none of them is a setting.

- **Heat** leaves as light: a part at once, by the fuel, as measured for its flames, the rest as the gas cools.
- **`AirSource.plate`** shuts a burner from below. Without it a flame draws its air through its own floor and is a tenth as tall.
- **Glow:** soot shines by its temperature, after Planck's law, within 2% from 1200 to 2200 K. Fuel that burns without soot is blue.
  A flame is much thinner than a cell, so its soot is taken to be up to 1620 K hot where it burns. A picture keeps kelvins times grams, for a mean of cells
  must not mix the flame with the cold air beside it: that would hardly shine.
- **Light:** a fire lights the scene from up to eight places inside its flames, by how bright they are there. With several fires each has
  fewer. In the path tracer light comes from everywhere in them.
- `state()` also has `burning` (kW), `fuel` (g), `heat` (kJ), the hottest gas (K) and how high the flames reach.

## The picture

`Shaders/Volume.h`, `SceneSmoke`. Smoke shades itself and other things, and others shade it. A gram of soot takes away
8.7 m² of light, as measured for smoke from flames.

- **Path tracer:** light goes from grain to grain by chance, up to 256 times, and is right on average.
- **Viewport:** how bright the light is in each part of the smoke is worked out once for all pixels, and again only when the
  smoke, a light, an object or the world changed. Then each pixel adds up what lies along its ray.
- Smoke draws nothing and compiles nothing in a scene without it: 60 pictures of such scenes are the same bit for bit as
  before.

## Measured

One M4 Max. Single runs, while other work ran on the GPU, so the times are upper bounds.

| Air | Result | Target |
|---|---|---|
| Still air above a floor | 0 J of motion | still |
| Taylor–Green eddies after 1 s | 0.2998 of 0.3 J | within 5% |
| Smoke in a closed box, 10 s | within 0.01% | 1% |
| What an uneven source gives in 1 s | 0.3% more than it says | 1% |
| Air squeezed | 0.03% | 0.2% |
| Smoke inside a moving ball | none | none |
| Used blocks against the full box | 0.68% apart | 1% |

Fires of the tests. **A** is natural gas on a square burner of 0.3 m, as McCaffrey's; **B** are round burners.

| Fire | Result | Target |
|---|---|---|
| A: speed on the axis, 14, 33 and 57 kW | 12%, 10% and 14% off the measured line | 15% |
| A: how much hotter than the air, same fires | 6%, 12% and 11% off | 15% |
| Mean height of the flame, B, A and B: 20, 33 and 100 kW | 0.62, 0.60 and 0.86 m; by Heskestad's formula 0.58, 0.61 and 0.97 m | 15% |
| The ready fire, 50 kW of wood on 0.5 m | 0.53 m high, by the formula 0.61 m; burns 49 kW | 20%; 5% |
| B: puffs a second, 0.2, 0.5 and 1 m wide | 3.1, 2.1 and 1.5; by 1.5/√width 3.4, 2.1 and 1.5 | 20% |
| Heat given off against fuel burnt | 1% apart | 2% |
| Heat and soot in a closed box | within 1% | |
| The same steps twice | the same bits | |

Sources: [McCaffrey, NBSIR 79-1910](https://nvlpubs.nist.gov/nistpubs/Legacy/IR/nbsir79-1910.pdf);
[Heskestad's height](https://files.thunderheadeng.com/femtc/2011_d1-03-mcgrattan-paper.pdf);
[puffs](https://arxiv.org/pdf/1803.10400).

| Picture | Result |
|---|---|
| A slab of smoke against Beer's law | path tracer within 0.4%, viewport within 1% |
| Smoke in the viewport against the path tracer, up to 2 g/m³ | 2% off on average, at most 8% |
| A flame on a wall against a lamp as bright | 1.6% apart |
| Fire in the viewport against the path tracer | 4.6% off on average |
| The light of the ready fire with cells of 5, 3, 2 and 1.25 cm | within 5% of their mean; it was 2.7 times as bright with the finest before |
| The light of flames in a wind of 5 m/s with the shutter open for a whole picture | 2% more than with none |
| A flame one cell thick, moved by any part of a cell | shines within 1% as much |

| Time | |
|---|---|
| A step, for each million cells | 1.3 ms at 128 cells a side, 2.9 ms at 256 with every cell in use |
| The standard smoke after 8 s: 1.3 of 2.6 million cells, 137 MB | 2.8 ms a step |
| Viewport, 800 × 900 | 0.16 ms without smoke, 1.0 ms with it, 1.6 ms with its light worked out anew |
| Path tracer, one sample | 4.3 ms |
| A step with fire, for each million cells | 1.9 to 2.0 ms |
| Viewport, 1600 × 1000 | 0.4 ms without a fire, 3.6 ms with one that stands still, 5.5 ms while it burns |
| Packing a picture of a fire, 125 bricks of smoke and 85 of flames | 30 MB to 2.4 MB, at 1.6 GB/s; unpacked at 6.9 GB/s |
| Keeping a whole air of 56 MB | 2 ms, and 4 ms of the GPU; going back to it 2 ms and 11 ms of the GPU |

## Limits

- Obstacles are balls, boxes, capsules and cylinders. Other shapes and meshes are not in the way yet.
- The viewport's mirrors and glass do not show smoke; the path tracer's do.
- In very dense smoke (8 g/m³) the viewport is up to about 22% off the path tracer.
- A step takes more than the 2 ms for each million cells that the plan asked for when 256 cells a side are all in use.
- It needs Metal 4.
- Smoke that is moved for an open shutter stays in the bricks it had: what would leave them is cut off, which shows only if it goes more than a few cells.
- A file of `EffectStore` has no checksum. One that is cut off or of another version is thrown away; one with wrong bits inside is not noticed.

Of fire:

- A flame that is weak for its width, 14 kW on 0.3 m, is about half as tall as Heskestad's formula says.
- A flame a metre wide or more with over 25 cells across puffs up to a fifth too fast, or now and then at half the rate.
- Gas that leaves the box does not burn any more.
- With cells larger than half a burner's thickness more gas gathers over it. The fire then takes 5 to 10 s to its full heat, and gives about two thirds of it before.
- In a closed box a fire goes out earlier than its oxygen would allow.
- The viewport's light close to a tall dense flame is up to about 17% too bright.
- Flames do not shade the scene's own lights.
- Nothing catches fire yet, and nothing turns to coal. There are no embers.

## Tests

`MetalGraphicsEffectsTests` (`AirSolverTests` and `FireTests` for the tables above, `AirVolumeTests`, `AirMomentTests` for whole airs and an open shutter,
`EffectTrackTests` and `EffectStoreTests` for what is kept, `EffectGraphTests`),
`MetalGraphicsRenderingTests.AirSmokeGPUTests` (slabs, white smoke in even light that cannot be seen, shadows, hiding,
clicks) and `MetalGraphicsRenderingTests.AirFireGPUTests` (glow, light on a wall, viewport against path tracer).
