# Effects

Smoke that flows as air does: it rises where it is warm, drifts with the wind, curls, and goes around things.
`MetalGraphicsEffects` works out the air on the GPU and holds how an effect is made; it draws nothing.
`MetalGraphicsRendering` shows the smoke. The plan, with fire, explosions and water to come, its reasons and first
measurements: `docs/EffectsPlan.md` in the Renderer.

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
- The same box and the same steps give the same bits, every time. An app gets the same smoke by playing, by jumping
  and in a film when it steps from the start each time.
- `RenderScene.smoke` lives only while the app runs. A scene file holds the graph instead, in `SceneObject.effect`
  (file version 6). Such an object is not drawn itself, and clicks go through it.
- At most 8 volumes are drawn at once.

## How an effect is made

An `EffectGraph` holds nodes and the wires between them, and is saved as JSON. `recipe()` turns it into what the solver
takes, or says what is missing. `EffectNodeKind.definition` has the names, ranges, units and help of every setting, so an
app can build its controls from it.

| Group | Nodes |
|---|---|
| Sources | **Point**, **Shape** (a form of its own, or an object of the scene that it follows) |
| Forces | **Wind**, **Turbulence**, **Objects** (what the smoke flows around) |
| Solvers | **Air** (cell size, box, floor, cooling, fading) |
| Look | **Smoke Look** (colour, density), **Output** |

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

| Picture | Result |
|---|---|
| A slab of smoke against Beer's law | path tracer within 0.4%, viewport within 1% |
| Viewport against the path tracer, up to 2 g/m³ | 2% off on average, at most 8% |

| Time | |
|---|---|
| A step, for each million cells | 1.3 ms at 128 cells a side, 2.9 ms at 256 with every cell in use |
| The standard smoke after 8 s: 1.3 of 2.6 million cells, 137 MB | 2.8 ms a step |
| Viewport, 800 × 900 | 0.16 ms without smoke, 1.0 ms with it, 1.6 ms with its light worked out anew |
| Path tracer, one sample | 4.3 ms |

## Limits

- Obstacles are balls, boxes, capsules and cylinders. Other shapes and meshes are not in the way yet.
- The viewport's mirrors and glass do not show smoke; the path tracer's do.
- In very dense smoke (8 g/m³) the viewport is up to about 22% off the path tracer.
- A step takes more than the 2 ms for each million cells that the plan asked for when 256 cells a side are all in use.
- It needs Metal 4.

## Tests

`MetalGraphicsEffectsTests` (`AirSolverTests` for the table above, `AirVolumeTests`, `EffectGraphTests`) and
`MetalGraphicsRenderingTests.AirSmokeGPUTests` (slabs, white smoke in even light that cannot be seen, shadows, hiding,
clicks).
