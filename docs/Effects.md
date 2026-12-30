# Effects

Smoke that flows as air does: it rises where it is warm, drifts with the wind, curls, and goes around things. Fire that burns a
fuel, as tall, as hot and as restless as measured fires are, and that lights what is around it. Wood that catches fire from it, chars, glows,
throws embers and burns down to coals. Fireballs as wide and as long as measured ones, and sparks that fall and bounce. Air that goes along with a car, for the smoke of its
tyres, the flames at its exhaust and the dust behind it. Water that pours, splashes, foams, comes to rest, carries things and puts out fires. Rain that wets what it falls on,
gathers in puddles, and is thrown up by wheels. Clouds and fog made of noise, and clouds that other programs wrote.
`MetalGraphicsEffects` works out the air and the water on the GPU and holds how an effect is made; it draws nothing.
`MetalGraphicsRendering` shows smoke, flames, water and rain, `MetalGraphicsSound` gives fire its roar and water its bubbles (`docs/Sound.md`). The plan,
its reasons and first measurements: `docs/EffectsPlan.md` in the Renderer.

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
  obstacles and 32 sources. Besides balls, boxes, capsules and cylinders any closed mesh can be one, as a `SolidField`.
- The same box and the same steps give the same bits, every time. `EffectTrack` uses that for a timeline, see below.
- **The box can go along** with what moves: `AirBox.moves`, and `AirInput.follows` or `AirSolver.follow(_:)` say where its middle is to be. It goes by whole tiles of 8 cells, so that nothing
  in it is smoothed; what is left behind is gone. The same room that follows holds the same smoke as a large one that stands, bit for bit, where both have it.
- `AirWeather.settling` lets everything in the air sink, in m/s, as dust does. It ends on the ground.
- `save()` keeps the whole air as a `Moment`, and `restore(_:)` goes on from there as if nothing had been between, bit for bit.
- `RenderScene.smoke` lives only while the app runs. A scene file holds the graph instead, in `SceneObject.effect`
  (file version 6). Such an object is not drawn itself, and clicks go through it. `SceneObject.air` (version 9) marks an object that burns, or that air
  flows around or not; what an app makes of it is its own.
- At most 8 volumes are drawn at once with Metal. The path tracer on NVIDIA GPUs has 64.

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
  worked out from the nearest whole air before it. When it is full, the pictures that were not shown for longest go first. Whole airs take at most a quarter.
  `bytes` is what it takes now. For a gauge use `packedBytes`: unpacked copies fill the memory early on, but go as soon as there is something to keep.
- **`EffectStore`** keeps pictures on disk under the same names, for the next render, also after a restart. Files are written in the background. Over its limit
  those used longest ago go first, and it takes no more when less than 10 GB would stay free (`isFull`). It holds pictures, not whole airs: a film that goes
  on beyond what is there works its air out from the start.
- **Air that rests costs nothing.** `AirInput.rests` says that a step gives nothing and that nothing of earlier ones is left. Such ticks take no step and show nothing, and the air begins
  anew after them. `EffectRecipe.rests` says after how many ticks without smoke that is so.
- `EffectTrack(…pace: 2)` takes one step for two ticks, for air that needs no more, such as smoke in cells of 8 cm. `isLean` lets smoke fade out where it is too thin to be seen (`AirSolver.thinning`), and gives up slow air without any.
- `go(to:going:)` stops when `going` says so, and `near` accepts a picture of shortly before while playing.
- **Ahead of the timeline:** `prepare(_:)` works out the picture of a later tick and keeps it, while `shown` stays as it is, so that playing over it works
  nothing out. Note `memory.now` when it begins: once `memory.isFull(since:)` that moment, the next picture would push out one of its own. It then begins to
  pack what is not packed yet, so call `memory.wait()` and ask again before stopping. `track.solver.isBusy` says that the GPU is so far behind that
  another step would wait for it: whoever holds a lock comes back later instead.
- **When macOS stops the GPU** ([GPUStops.md](GPUStops.md)), the track goes on from the last whole air and makes the lost pictures again, with the same result. Until that is
  known, a picture may hold nothing worth showing. For the screen that does not matter, for the next one is right. A file needs `shown.volume.finish()`, which throws then: ask for the
  tick again. After the last picture call `finish()`, and `prepare(_:)` for the ticks in `lost`. `isAtWork` says whether `finish()` would have to wait.

**An open shutter:** a picture made with `volume(moves: true)` knows how fast its air goes, and `AirMover.moved(_:by:)` shows it a little earlier or later
without another step. Smoke and light stay as much as they were.

## How an effect is made

An `EffectGraph` holds nodes and the wires between them, and is saved as JSON. It is a `WiredGraph` (`MetalGraphicsNodes`), the graph that
[operations on a mesh](Operations.md) use too; `EffectNodeKind` says which nodes there are. `recipe()` turns it into what the solver
takes, or says what is missing. `EffectNodeKind.definition` has the names, ranges, units and help of every setting, so an
app can build its controls from it. A node takes part when wires lead from it to **Output**; it has no switch and no name of its own.

| Group | Nodes |
|---|---|
| Sources | **Point**, **Shape** (a form of its own, or an object of the scene that it follows), **Burner** (fuel, kW, radius, lit or not, for how long), **Burning** (an object that can catch fire, or all that are marked to), **Burst** (fuel, kilograms, when it goes off, how hard it pushes loose things, how fast it is thrown apart), **Wheels** (the tyres of a car that slide), **Exhaust** (of a car or an engine), **Dust** (where wheels, feet and falling things meet dusty ground) |
| Forces | **Wind**, **Turbulence**, **Objects** (what the smoke flows around) |
| Solvers | **Air** (cell size, box, floor, cooling, fading, settling) |
| Particles | **Embers** (how many fly from what glows), **Sparks** (how many each source throws, how fast, how large, which way) |
| Look | **Smoke Look** (colour, density, onwards: how much light goes on through it the way that it came, drawn on NVIDIA GPUs only), **Fire Look** (brightness, blue, shimmer, sheets), **Output** |

`EffectGraph.smoke`, `EffectGraph.fire`, `EffectGraph.campfire(wood:lighting:)`, `EffectGraph.explosion`, `EffectGraph.sparks`, `EffectGraph.tyreSmoke(of:)`,
`EffectGraph.exhaust(of:)` and `EffectGraph.dust` are ready to use.

## What moves

**Wheels**, **Exhaust** and **Dust** give smoke wherever something of the scene moves, so they have no place of their own: `EffectRecipe.movers`, not `sources`. Who has the scene
works out for each step where the smoke comes from, and where the box is to be. What a machine does to the air it says itself (`MachineStir`, [Machines.md](Machines.md) ▸ A vehicle):
where its frame and wheels are, how they go and turn, the heat of the rubber that each tyre rubs off, and the grams that leave its exhaust burning. Such an effect takes no other
source, for its box does not stay where that is.

`SceneAirMark.dusty` marks ground that dust comes up from. In the Renderer this is `EffectMovers`; how much smoke a kilowatt of rubber gives and how much dust a wheel are chosen
by eye there, not measured.

## The solver

`AirSolver`, `Shaders/Air.metal`. Air lies in blocks of 32 cells a side, and only blocks that hold smoke, heat or moving
air are worked out. Large boxes take memory only for those, and no box takes any before its first step: a car has two, and
mostly nothing smokes in them. On NVIDIA GPUs, where our textures don't get theirs in blocks, a box takes all of it with that
step, 40 bytes for every cell.

| Pass | Does |
|---|---|
| move speed | The speed moves along with itself: back, forth, and half of the error taken off (MacCormack), held within its neighbours |
| move smoke | Smoke and heat go through the faces between cells, one direction after another. What leaves one cell comes into the next, so none is made or lost |
| push | Sources, objects, warm air that rises, turbulence, eddies made stronger |
| pressure | A multigrid that lets no air be squeezed, one round a step |
| measure | What each block holds, and which ones the next steps need |

Air that comes in through an open side counts as still until it is inside. If it were as fast as the first cell inside, air that falls in would make itself
faster and faster.

In every second step the push of the pressure is given once more to what moves in the next one (after Narain, Zehnder and
Thomaszewski, 2019). Eddies keep their force that way.

`steps`, `rounds`, `quiet`, `thinning` and `mostCells` are explained where they are declared. Under `MG_PROFILER` every pass is a GPU
pass in the Profiler (**air: pressure**); without it `measuresPasses` gives the times in `state().passes`. The time of a whole step is right there; how it splits up between the
passes is rough, for the GPU works at the next pass before the last is done.

## Fire

A `Burner` lets gas of a fuel into the air: wood's, petrol's or propane's. It burns where it meets oxygen, as fast as air mixes in,
and is out where it is too cold to catch or has no oxygen left. What burns gives heat, and soot by the fuel. Hot gas swells, rises and draws in fresh air, and
so the flame's height, its necking and its puffs come of themselves; none of them is a setting.

- **Heat** leaves as light: a part at once, by the fuel, as measured for its flames, the rest as the gas cools.
- **`AirSource.plate`** shuts a burner from below. Without it a flame draws its air through its own floor and is a tenth as tall.
- **Glow:** soot shines by its temperature, after Planck's law, within 2% from 1200 to 2200 K. Fuel that burns without soot is blue.
  A flame is much thinner than a cell, so its soot is taken to be up to 1620 K hot where it burns. A picture keeps kelvins times grams, for a mean of cells
  must not mix the flame with the cold air beside it: that would hardly shine.
- **Sheets:** a flame is sheets of a few millimetres, and a cell is as thick as several. So a picture also keeps how rich the gas is: how much of it was fuel, burnt
  or not. Gas takes that along, and burning does not change it, so places that are equally rich form surfaces that stretch and curl as the gas does. The glow is gathered in sheets
  along them, one for each time that the gas has four times as much fuel. It is as much light in all. `FireLook.sheets` 0 spreads it evenly, 1 leaves nothing between them; it is 0.8.
- **Light:** a fire lights the scene from up to eight places inside its flames, by how bright they are there. With several fires each has
  fewer. In the path tracer light comes from everywhere in them. In the viewport four pixels that lie together on a triangle share the rays that ask for this light
  (`openTo`), and soil, bark and other rough things beside a fire get no traced reflection: next to nothing of it would show, and it took as long as all of the light.
- **Its own smoke** hides a part of that light. A fireball full of soot shines from its outside, so for each of the eight places the viewport also works out how much gets out
  through flames and smoke on six ways, in 16 columns through each group of 8 cells, and mixes these by where a thing lies.
- `state()` also has `burning` (kW), `fuel` (g), `heat` (kJ), the hottest gas (K) and how high the flames reach.

## Things that burn

```swift
let field = try SolidField(positions: mesh.positions, indices: mesh.indices, cell: 0.006)
let logs = AirBurning(id: object.id, skin: try BurningSkin(field), pace: 25, strength: 2)
try air.step(sources: [lighter], fuel: .wood, burning: [logs])
scene.smoke = [SceneSmoke(id: id, volume: try air.volume(), burning: [logs])]
```

`BurningSkin.swift`, `Shaders/Skin.metal`. The skin of an object is points about a cell of its `SolidField` apart, tens of thousands for a pile of logs. Under
each lie eight layers of wood, thicker the deeper they are, down to six tenths of the way to the middle, at most 5 cm.

- **It catches fire by itself** where it gets hot enough: flames heat the skin around them, the heat goes in, dries the wood and turns it to char, and the gas that
  this gives off burns in the air like that of a burner. Nothing says where or how fast fire spreads.
- **Char** burns too, without a flame, and glows. It lasts four times as long as a lump alone in the open would, as in a bed of coals.
- **Embers** fly from skin that glows, many more where the air goes fast, and where wood pops. They go with the air as far as their weight lets them, and bounce off things. While they
  fly the air keeps them burning at 1150 to 1400 K; when their char is used up they go dark at once, and sooner where they lie still. `AirBurning.embers` and `crackle`.
- Things burn as wood does, so a burner in the same air has to burn wood too: `step` refuses others.
- `pace` makes all of it go faster than in truth: a campfire takes an hour to burn down, and 25 makes that two or three minutes. `strength` is how much gas
  a square metre gives. Bark and split wood give 2 to 3 times as much as smooth wood, for which it is 1.
- The skin feels the 2 cm of air over it, so that fine air for a film burns the wood as fast as coarse air in the viewport.
- **In the picture** (`SceneSmoke.burning`) wood turns brown, then black with cracks, then gets ash on it, and glows by its heat as a black body does, more so in its cracks.
  Coals light what is around them: in the viewport as one ball of light for each fire, in the path tracer by themselves.
- **Hot air bends light**, by how much thinner it is: what is behind it shimmers. `FireLook.shimmer` 1 is as in truth, and 0 costs nothing.
- `state()` has `wood` (the part that is left), `gas` (g/s), `glowing` (m²), `hottestSkin` (K), `embers` and `crackle`, how loud a pop came with this step;
  `EffectTrack.crackled(from:)` gives the pops of a take for `FireTrack` (docs/Sound.md).
- A step tells the skin where its object is, how it is turned and how it moves (`position`, `rotation`, `velocity`, `spin`), so it may be thrown while it burns.

## Fireballs and sparks

```swift
let burst = AirSource(shape: .sphere(radius: 1.2), position: [0, 1.3, 0], uneven: 0.5, fuel: 60_000, thrown: 25)
try air.step(sources: tick <= 2 ? [burst] : [], fuel: .petrol)          // a kilogram in two ticks
```

- **A fireball is fuel that comes all at once**, thrown apart in lumps (`AirSource.thrown`), and burns as air mixes in: the same solver as for a burner. While there is such a source,
  and for four seconds after, a tick is up to eight steps, for gas that burns at once swells to seven times its size.
- The node **Burst** works out the rest from how many kilograms there are: how large the cloud of fuel is, how long it takes to come and how high it is grow with their cube root, as
  the size of real fireballs does. The room of the effect and its cells grow with it, so that a hundred kilograms take as long to work out as one.
- **Sparks** (`AirSource.sparks`) are bits of hot metal. The air slows them with the square of their speed, they fall, bounce off things and the floor, cool from yellow to
  dark red, the larger the slower, and go out. They fly to all sides or one way. A burst throws all of the node **Sparks** at once, other sources so many a second. They need neither fire nor smoke
  around them, and share the room for 8192 with the embers.
- **Push** throws loose things, by a simple rule and for the look alone: the pressure wave of an explosion is not worked out. The air has no part in it. `EffectGraph.pushes` says when, where,
  how fast and how far, `ScenePush.all(in:)` gives those of a scene, and `MachineBurst.knock` what each thing gets: up to `speed` for a light one right beside it, half for one with 75 kg behind each
  square metre it shows (a wooden crate half a metre wide), and less with the distance, to nothing at `reach`: a quarter of it is left halfway. Things around a vehicle get it from its machine (`MachineWorld.bursts`). For
  those of a `SolidWorld` ([Physics.md](Physics.md)), an app gives it with `control(at:reading:)` at the push's tick, so that it meets them where they are by then.

## Water

```swift
let box = try WaterBox(size: [2, 1, 2], cell: 0.04, closed: .all)
let water = try WaterSolver(box, spray: WaterSpray(), on: device)
try water.fill([WaterFill(shape: .box(half: [0.5, 0.5, 1]), position: [-0.5, 0.5, 0])])
for _ in 0..<240 { try water.step(WaterInput(jets: jets, obstacles: obstacles, bodies: bodies)) }
let mesh = try WaterSurface(on: device).make(water.picture(), obstacles: obstacles)
scene.water = [SceneWater(id: id, mesh: mesh, look: WaterLook(color: [0.86, 0.98, 1], depth: 1))]
```

Particles carry the water and its speed, eight for a full cell, and a grid keeps it from being squeezed (FLIP, with the speed around each particle as in APIC). `Water.metal`.

- **Where it comes from.** A `WaterJet` pours, and a `WaterFill` is there at the start: a tank, a body of water, or what an object holds. `Vessel` finds that: the hollow of a closed mesh that water does not run
  out of, up to the lowest edge of its rim, `level` of it. The nodes are **Tap** and **Filled With Water**, the ready graphs `EffectGraph.tap`, `.tank` and `.filled(_:size:)`.
- **A step is one tick of a timeline.** No particle goes farther than 6 cells in it. The pressure is found in five rounds of a multigrid search, each of which leaves about a quarter of what was wrong.
- **Solid things** cut the cells, so that water runs along a slope and not down stairs. A wall thinner than a cell lets water through; take smaller cells for a cup.
- **Volume.** Where more particles gather than fit, they are moved apart by a second search (after Kugelstadt and others 2019, "Implicit Density Projection for
  Volume Conserving Liquids"). It changes where they are and not how fast.
- **What floats** is a `WaterBody`. Its mass is part of the search for the pressure, so that light things do not shake. The water says what it did to each (`WaterPush`), and something else, a `SolidWorld` for one,
  adds gravity and what they hit. `WaterTrack` and `WaterFloats` take both through a timeline tick by tick.
- **The same tick is the same water** bit for bit, however one got there: the grid adds the particles up in whole numbers, and they are put in the same order each time. That holds for one kind of GPU; another one rounds in
  another way.
- **The surface** is one mesh of triangles, made anew for each picture in cells half as large as the water's (`WaterSurface`). A particle on its own is a small ball. It goes at most a millimetre into walls and
  things, so that no gap shows between them.
- **Spray, foam and bubbles** (`WaterSpray`, the node **Spray and Foam**) are up to 32,768 small balls beside the water, and take nothing from it. They come where water catches air or is torn at a crest, the more the
  faster it goes (after [Ihmsen and others 2012](https://cg.informatik.uni-freiburg.de/publications/2012_CGI_sprayFoamBubbles.pdf)). Spray falls, bubbles rise with 22 cm/s, foam lies on the water for some seconds.
- **The look** (`WaterLook`): water is a glass of index 1.33 in the viewport and in the path tracer alike. **Colour** is what is left of white light behind **Depth** metres of it, so shallow water is clear and deep water
  blue. Light is swallowed on its way through (Beer's law), in shadows too.

### Water on fire

`AirInput.water` (`AirWater`) puts the picture of a `WaterSolver` into burning air: a name that is new when the water is, and a closure that gives its `WaterPicture`. `Wet.metal`, and `burn` in `Air.metal`.

- **It cools.** Drops take heat from the hot gas that goes by them, 2.6 kJ for each gram that boils away, until the gas is no hotter than the steam. Flames go out in it, for they need far more.
- **Steam** takes 1,700 times the room of the water that it was, so it drives the air away, oxygen and all. It is seen as a white cloud (`SmokeLook.with(steam:)`).
- **What glows gets wet.** Skin (`BurningSkin`) keeps a film of water that holds the air off and has to boil away, and char drinks from it, so wet coals are black and stay cold until they are dry. What is hotter than some 600 K has a skin of steam
  under the water and cools slowly at first. What stays dry beside it goes on glowing.
- The water does not get less by what boils: the two are worked out side by side, and water that has been through a fire still lies on the ground.

## Rain

```swift
let recipe = try EffectGraph.rain.rainfall()                        // 25 mm an hour
var tops = try TopMap(middle: [0, 0], size: [24, 24], cell: 0.06, ground: 0)
tops.cover(obstacle)                                                // whatever keeps it off the ground
let track = try ThinTrack(.init(ground: .init(tops: tops, uneven: recipe.uneven, soaks: recipe.soaks), rate: recipe.rain.rate, pace: recipe.pace, before: recipe.before))
track.go(to: tick)
let seconds = Double(tick) / 120
scene.rain = [SceneRain(id: id, fall: recipe.rain, tops: tops, seconds: seconds, strength: recipe.strength, open: recipe.streak, spray: spray)]
scene.wetness = SceneWetness(tops: tops, depths: track.depths, film: track.film(at: tick), seconds: seconds, rate: recipe.rain.rate)
```

- **`RainFall`** has as many drops of each size as [Marshall and Palmer](https://en.wikipedia.org/wiki/Raindrop_size_distribution) counted, and each falls as fast as Atlas and others measured in 1973. Where the drops are follows from the time alone,
  so that nothing is simulated or kept. They are made for the camera when a picture is drawn, up to 14 m away: far ones are fewer and larger, and each stands for those left out, so that the light they bend stays the same.
- **`TopMap`** is what lies under the open sky, as heights in a grid. A drop ends there, with a splash, and under a roof it is dry. `cover(boxes:_:_:)` takes many boxes at once, as pieces that fall: 65,536 in 2 ms.
- **A drop in a picture** is a streak as long as it falls while the shutter is open, and there for only a part of that time, so it is faint. `strength` makes it plainer.
- **`ThinWater`** is what lies on the tops, tenths of a millimetre up to centimetres deep. It runs downhill as a film does, or as shallow water where it is deeper (Manning), soaks in or runs over the edge, and stays in the hollows. `uneven` is how deep
  these are. `ThinTrack` takes it along a timeline in steps of 4 ticks, the same bit for bit however one gets to a tick. With a `pace` of more than 1 it gathers and runs together that many times faster than in truth.
- **`SceneWetness`** makes wet things darker and shinier, on top more than at the sides, and puddles into mirrors with rings where drops fall. A film of less than half a
  millimetre follows the grain of what it lies on, so high places stay duller than the puddles between them. Outside of the grid the film alone is there.
- **`WheelSpray`** throws up the water that lies in a tyre's way, all of it: width × depth × speed. `WheelSpray.litres(_:)` is how much, `drops(at:wind:ground:wheels:)` the drops, each of which stands for many, and `mist(_:)` the grams a second that are too
  fine to fall. Those belong into the air of the node **Wheels**, whose **Mist** says how much of them. Tyres leave their tracks in the water (`ThinTrack.wheels`).
- **The node** is **Rain**, the ready graph `EffectGraph.rain`, `isRain` tells it from air and water, and `rainfall()` is what it comes to. It takes **Wind**.
- It sounds through a `WaterVoice` as other drops do.
- **Room for the drops** is laid out once, for some 32,000 of them, so that a picture with more or fewer does not lay out the scene again. Call `SceneGPU.prepareGeometry(scene:hidden:)` with what is hidden, as it will be drawn.

## Clouds and fog

```swift
let recipe = try EffectGraph.cloud.clouded()                        // or .fog, or .cloud(file: "/clouds/heap.vdb")
if case .made(let form) = recipe.source {
  let cloud = try form.bricks(at: seconds).placed(object.transform.matrix)
  scene.smoke = [SceneSmoke(id: id, volume: try AirVolume(cloud, on: device), look: recipe.look)]
}
let file = try VDBFile(url)                                         // what other programs write
let (heap, halvings) = try file.cloud("density")
let bytes = try VDBFile.data(air.numbers(), origin: air.origin, cell: air.cell, cells: air.cells)   // an AirVolume, for them
```

- **`CloudBricks`** is a cloud as numbers, in blocks of 32 cells a side (`block`) of which only those are kept that hold anything, at most 3,840 (`most`). `AirVolume(_:on:)` lays them out as the air's own picture, so all that
  shows smoke shows clouds. `placed(_:)` puts it where an object stands: moved or evenly scaled its numbers stay as they are, turned or stretched it is sampled anew.
- **`CloudForm`** is a ball or a box filled with billows: rounded cells of noise in up to ten sizes, each half as large as the one before. `bricks(at:)` works it out on the processor, a row of bricks on each core. The same numbers
  give the same cloud. With a `pace` its bulges come and go, with a `drift` the wind draws them through its shape, and `moves` says whether it is another one at another time.
- **`VDBFile`** reads files of OpenVDB, versions 222 to 225, with a reader of its own: grids of floats and half floats in the usual tree (5, 4, 3), plain, zipped or packed with Blosc's LZ4. `grids` says what is in a file, and
  `cloud(_:up:most:)` gives one as bricks, `halvings` times at half its fineness if it would have too many. It gives up with a reason on anything else. It copies the numbers as half floats, so within 1/2,048 of what
  the file says, and exactly those that the file has as half floats. Up is z in files that Blender wrote and y in others, or as told.
- **`VDBFile.data(…)`** writes smoke, a cloud or a fire as such a file, in metres with y up: the grid `density` in grams of soot for each cubic metre, or `density` times as much, and where something burns `temperature` in
  kelvins and `flame` in megawatts. The numbers are half floats, zipped, and cells without anything are left out. The same cloud gives the same bytes, so a file can be named after what is in it.
- **`CloudFiles`** is one file, or the row of numbered ones that show one after the other, so many a second.
- **The nodes** are **Cloud** and **Cloud File**, both with a **Smoke** look after them. `isCloud` tells such a graph from air, water and rain, and `clouded()` is what it comes to. A scene with one is saved with version 18.
- How thick a cloud is, is a length: `distance` is how far one can see in it (what is left of light after that is a fiftieth), as with `StudioWorld.mist`.

Read in a debug build on an M4 Max, a cloud of 300 x 300 x 300 cells with 11.5 million in use takes 0.013 s (half floats, 21 MB) to 0.020 s (floats, 40 MB). At 1,000 places it differed from OpenVDB's own numbers by at most
1.2 millionths of the largest value for half floats, and by 1/3,000 of the value for floats.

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
| Smoke in a closed box, 10 s | within 0.04% | 1% |
| What an uneven source gives in 1 s | 0.3% more than it says | 1% |
| Air squeezed | 0.03% | 0.2% |
| Smoke inside a moving ball | none | none |
| Used blocks against the full box | 0.56% apart | 1% |
| Air that falls in through an open top, after 1 s | 9% of its motion left | under 25% |

Fires of the tests. **A** is natural gas on a square burner of 0.3 m, as McCaffrey's; **B** are round burners.

| Fire | Result | Target |
|---|---|---|
| A: speed on the axis, 14, 33 and 57 kW | 13%, 11% and 13% off the measured line | 15% |
| A: how much hotter than the air, same fires | 6%, 12% and 12% off | 15% |
| Mean height of the flame, B, A and B: 20, 33 and 100 kW | 0.65, 0.67 and 0.87 m; by Heskestad's formula 0.57, 0.61 and 0.97 m | 15% |
| The ready fire, 50 kW of wood on 0.5 m | 0.53 m high, by the formula 0.61 m; burns 49 kW | 20%; 5% |
| B: puffs a second, 0.2, 0.5 and 1 m wide | 3.1, 2.1 and 1.5; by 1.5/√width 3.4, 2.1 and 1.5 | 20% |
| Heat given off against fuel burnt | 1% apart | 2% |
| Heat and soot in a closed box | within 1% | |
| The same steps twice | the same bits | |

| Wood | Result | Measured by others |
|---|---|---|
| Heat on it that lights it after a while | not at 9 kW/m²; at 14 after 196 s, at 20 after 89 s, at 30 after 52 s | from 12 ± 2 kW/m² on |
| Its skin as it lights | 690 to 730 K | 570 to 640 K |
| It chars at 25, 50 and 75 kW/m² | 1.05, 0.75 and 0.75 mm a minute | 0.6 to 0.8 mm a minute in fires |
| Glowing char | 1180 to 1290 K | 1020 to 1220 K for embers |
| A pile in cells of 2, 1.5 and 1 cm, burnt after 6 s | 13%, 13% and 14% | alike |
| Motion of air around a ball, and around its `SolidField` | 0.7% apart | |

Sources: [McCaffrey, NBSIR 79-1910](https://nvlpubs.nist.gov/nistpubs/Legacy/IR/nbsir79-1910.pdf);
[Heskestad's height](https://files.thunderheadeng.com/femtc/2011_d1-03-mcgrattan-paper.pdf);
[puffs](https://arxiv.org/pdf/1803.10400);
wood: [charring](https://link.springer.com/article/10.1007/s10694-018-0787-y), [lighting](https://webharvest.gov/peth04/20041014213512/http:/www.fire.nist.gov/bfrlpubs/flamespread/Abstract/Babrauskas%20Abstract.pdf),
[embers](https://publish.csiro.au/WF/WF23151). Chosen, not measured: how fast wood turns to gas at a heat (within what gives the numbers above), 35 W/m²K from flames to skin,
how much longer char lasts among other coals, what bark adds, and how many embers fly. How hot these are follows from the heat that burning char gives and loses in moving air.

| Fireball | Width, by 5.8·m^⅓ m | 95% burnt after, by 1.07·m^0.181 s |
|---|---|---|
| 0.31 kg of petrol | 3.2 m, 3.9 m | 0.77 s, 0.87 s |
| 1 kg of petrol | 4.8 m, 5.8 m | 0.96 s, 1.07 s |
| The same in cells of 10 cm, not 18 | 4.8 m | 0.83 s |
| 1 kg of propane | 4.9 m, 5.8 m | 1.04 s, 1.07 s |
| 6.2 kg of petrol | 8.8 m, 10.7 m | 1.58 s, 1.49 s |
| 279 kg of propane, against a trial with as much | 38.6 m, measured 35.0 and 40.7 m | 3.5 s, seen for 3.0 and 3.8 s |

The width is that of a circle as large as the area seen from the side inside of the line where some 40 kW come off a square metre, as the trials measured it. The tests allow 25%.
Sources: the review [RR1185](https://www.hse.gov.uk/research/assets/docs/rr1185.pdf) for both formulas, of which that for the time comes from fireballs of 0.31 to 6.2 kg, and
[the trial](https://www.icheme.org/media/10224/xv-paper-09.pdf). How fast the fuel is thrown, how large its cloud is and how long it takes to come were chosen so that these come out.
How fast sparks cool and how much they bounce are chosen, not measured.

| Picture | Result |
|---|---|
| A slab of smoke against Beer's law | path tracer within 0.4%, viewport within 1% |
| Smoke in the viewport against the path tracer, up to 2 g/m³ | 2% off on average, at most 8% |
| A flame on a wall against a lamp as bright | within 1% |
| Fire in the viewport against the path tracer | 3.0% off on average |
| A thin flame with its glow gathered in sheets against one without | 3% darker, by what the sheets keep of their own light |
| The light of the ready fire with cells of 5, 3, 2 and 1.25 cm | within 5% of their mean; it was 2.7 times as bright with the finest before |
| The light of flames in a wind of 5 m/s with the shutter open for a whole picture | 2% more than with none |
| A flame one cell thick, moved by any part of a cell | shines within 1% as much |
| Char at 1000, 1200 and 1400 K against a black body | 4%, 3% and 2% brighter |
| Coals on a floor, viewport against path tracer | 4 to 18% darker |
| The ready campfire after 8, 16, 30 and 60 s at night, viewport against path tracer | flames 6 to 8% darker; all but the sky 3 to 10% off; the ground around it 1.04 to 1.4 times as bright, see Limits |
| Its ground under the usual sky before it burns, viewport against path tracer | 1 to 7% brighter |
| An ember against a glowing ball of its size, path tracer, near, far and in flight | within 3% |
| How far hot air shifts an edge behind it, against Snell's law | viewport 2%, path tracer 0.3% off |

| Of water | Result |
|---|---|
| A wall of water let go, against Martin and Moyce 1952, "An Experimental Study of the Collapse of Liquid Columns on a Rigid Horizontal Plane" | its front within 3.9% |
| Crates of 250, 500 and 800 kg/m³ in cells of 2 cm | 24.3, 49.2 and 80.1% of them under water |
| 184 l that slosh for 10 s | the same number of particles, and they fill what they should to within 0.07% |
| Water that swings to and fro in a tank | in 1.176 s, by the formula for it 1.180 s |
| A jet of 1.257 l/s | 1.256 l come in a second |
| Water in a box and around a ball | at most 3.5 mm inside of a solid with cells of 2 cm |
| What light is left behind water, viewport and still | within 5% of Beer's law and Fresnel's together |
| Pools as the camera sees them, viewport against still | within 9% |

| Of rain and of water on fire | Result |
|---|---|
| Drops of each size in the air, against the law of Marshall and Palmer | within 0.6% |
| Water that these drops bring down at 5, 25 and 100 mm/h | 5.9, 28 and 103 mm/h; the law itself gives 5.9, 28 and 105 |
| Water on a slope, against the formula for a film | 0.802 mm deep, by the formula 0.800 mm |
| A flat yard with hollows of 20 mm after 5 minutes of 25 mm/h | 57% of it under more than 1 mm; worked out in shorter steps 51% |
| Water in a yard with a kerb after a shower | all of it still there, but for what soaked in and ran off |
| A tyre 20 cm wide in 3 mm of water at 80 km/h | throws up 13.3 l/s |
| Water over the burning campfire, three pours each | After ten litres 48 kW go down to 0.2 to 0.5 kW and glow by 1% as much. Five leave two to six times as much glowing |
| Five litres | the flames go, but what stayed dry glows again |
| A shower, viewport against still | 0.84 times as much light in the drops |

| Time | |
|---|---|
| A step, for each million cells | 1.3 ms at 128 cells a side, 2.9 ms at 256 with every cell in use |
| The standard smoke after 8 s: 1.3 of 2.6 million cells, 137 MB | 2.8 ms a step |
| Viewport, 800 × 900 | 0.16 ms without smoke, 1.0 ms with it, 1.6 ms with its light worked out anew |
| Path tracer, one sample | 4.3 ms |
| A step with fire, for each million cells | 1.9 to 2.0 ms |
| Viewport, 1600 × 1000 | 0.4 ms without a fire, 3.6 ms with one that stands still, 5.5 ms while it burns |
| The ready campfire in an app's viewport of 1920 × 1080, a release build | 2.6 ms a step, and 7.2 ms for a picture: 3.6 ms of it are all surfaces with the light on them. At 60 pictures a second that is 12.3 of 16.7 ms |
| The ready explosion there, 1 kg of petrol | about 10 ms a step in its first tenth of a second, then 3 to 5 ms; 5 to 6 ms for a picture |
| The ready tyre smoke there, a car that spins its wheels for 6 to 8 s: 1.9 to 2.3 million of 16.8 million cells | 3 to 4 ms a step, of which one is enough for a picture; 2.5 to 3 ms more for a picture |
| The ready dust there after 8 s: 4.2 million cells | 5.2 ms a step, 3 ms more for a picture |
| A step of a million particles of water, with their pressure | 5.3 ms, with spray 5.6 ms |
| The surface of a million particles, 585,000 triangles | 3.7 ms |
| The ready tank of 2 × 1 × 2 m there with a crate in it: 250,000 particles | 2.4 ms a step, 2 to 4 ms for a picture |
| A step of thin water on 512 × 512 cells, on one core of the processor | 0.7 ms |
| The drops off four wheels at 80 km/h, 19,000 | 1.6 ms |
| Drops and splashes for a picture at 25 mm/h, on the processor | 2 to 3 ms |
| The ready rain in an app's window of 1280 × 800, a release build | 13 ms for a whole picture, against 4.5 ms without rain; the wet ground is about 3 ms of it |
| Packing a picture of a fire, 124 bricks of smoke and 75 of flames | 33 MB to 3.2 MB, at 1.5 GB/s; unpacked at 7.6 GB/s |
| Keeping a whole air of 56 MB | 2 ms, and 4 ms of the GPU; going back to it 2 ms and 11 ms of the GPU |

## Limits

- A mesh can only be in the way as a `SolidField`, for which it must be closed, though its pieces may lie in each other. What is thinner than two of its cells is lost.
- The viewport's mirrors and glass do not show smoke and flames: a fire in them is a soft bright spot. The path tracer's show both.
- In very dense smoke (8 g/m³) the viewport is up to about 22% off the path tracer.
- The path tracer's denoiser knows nothing of smoke. It smooths smoke before the sky and leaves its grain before things, so a line shows between the two, and
  dark smoke before a fireball gets blue and green specks. A still or a film with smoke looks better without it and with more samples: the campfire at 1920 × 1080 takes 1024.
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
- How long a step is makes a difference: with steps half as long the campfire burns 15 to 20% weaker, and at the change its heat jumps by up to 9%, which is heard. So a
  tick is one step until air goes beyond twelve cells in it, 10.8 m/s with cells of 7.5 mm. Then it is two or more, and fewer again only when the air has been far
  slower for some seconds.
- The viewport's light close to a tall dense flame is up to about 17% too bright.
- Flames do not shade the scene's own lights.

Of things that burn:

- They keep their shape: logs neither get thinner nor fall in as they burn.
- All of them burn as wood does: there is no plastic, cloth or paper yet.
- The ground around a campfire at night is brighter in the viewport than in the path tracer: 1.3 to 1.4 times while it burns high, 1.1 to 1.2 times when only small flames
  are left deep in the pile. The balls of light that stand for the flames are as large as the gaps between the logs, so that logs close to them throw no shadow.
- An ember can be up to a third too bright or too dark in the viewport, which has one ray for each pixel.
- At most 262,144 points of skin and 2048 embers for each effect.

Of fireballs and sparks:

- In the viewport the light of a ball full of soot is 5 to 25% too bright. Where one side of it has burnt out, that side is not as dark as it should be: up to a fifth of the bright side
  instead of a tenth.
- Fireballs of a few kilograms are about a fifth narrower than the formula says.
- No pressure wave and no shock in the picture. The push on loose things is a setting, not a result.
- Sparks throw no light on what is around them, and do not split.
- At most 2048 sparks and embers are shown at once.

Of what goes along with a car:

- A car is in the way as one box and four wheels: air does not go through its frame.
- What the box leaves behind is gone. With 40 m that is seen only behind a car that goes on smoking for longer than that.
- Dust leaves no layer on what it settles on.

Of water:

- No open sea, no film that runs down a wall or a pane, and no surface tension: drops do not cling, and a thin jet does not neck in.
- A wall has to be at least a cell thick to hold water.
- How much air water catches, and so how much it foams and how loud it is, is chosen and not measured.
- At most 32 solid and floating things in one room, and 12 million cells.
- The path tracer does not know one see-through thing inside another: where water touches the glass it stands in, light bends a little wrong.
- What floats does not turn as easily as it should while it is wholly under water: the water that it drags around in it is not there as a mass of its own.
- A picture is not kept on the disk. A long timeline of water that no longer fits into memory is worked out again from the last of the moments that are kept every second.

Of water on fire:

- What boils is not taken from the water, and steam does not turn back into drops or wet anything.
- `Rain` does not reach a fire.

Of rain:

- One rain for a scene (`SceneWetness`), on a grid of at most 512 cells a side.
- How dark and how shiny a wet thing gets is by its colour and roughness alone, chosen by eye: stone, wood and cloth get wet alike.
- What moves stops drops, but leaves no dry place under it.
- The path tracer's drops throw no shadow, and mirrors show none in the viewport.
- How much of the spray floats as mist, a tenth from 80 km/h on, is chosen and not measured.

Of clouds:

- Only how thick a cloud is, is read from a file. Its temperature, flames and speed are left out.
- What Metal draws gives a way of light the sky's light after 256 meetings, so the shadows of a cloud that is many times thicker than its `distance` are lighter than they should be.

## Tests

`MetalGraphicsEffectsTests` (`CloudBricksTests`, `CloudGraphTests`, `VDBFileTests` and `VDBWriterTests` for clouds, whose files `Tools/cloud-files.py` writes with Blender's OpenVDB, `AirSolverTests` and `FireTests` for the tables above, `AirVolumeTests`, `AirMomentTests` for whole airs and an open shutter, `AirFollowTests` for a box that goes along, settling and rest,
`EffectTrackTests` and `EffectStoreTests` for what is kept, `EffectGraphTests`, `BurningTests` for what burns, `ExplosionTests` for fireballs and sparks,
`WaterTests` for the table above, `WaterSurfaceTests`, `WaterSprayTests`, `VesselTests`, `WaterTrackTests` and `WaterGraphTests`, and `WaterTimeTests`, which runs alone,
`WetFireTests` for water on fire, `RainFallTests`, `ThinWaterTests`, `WheelSprayTests` and `RainGraphTests` for rain),
`MetalGraphicsRenderingTests.BurningGPUTests` (char, glow, coals, embers and shimmer against what is right),
`MetalGraphicsRenderingTests.AirSmokeGPUTests` (slabs, white smoke in even light that cannot be seen, shadows, hiding,
clicks), `MetalGraphicsRenderingTests.AirFireGPUTests` (glow, light on a wall, viewport against path tracer), `MetalGraphicsRenderingTests.SceneWaterTests` (glass, colour by depth, pools
in the viewport and in a still) and `MetalGraphicsRenderingTests.WaterBodiesTests` (what floats, in both worlds of solid bodies),
`MetalGraphicsRenderingTests.SceneRainTests` (drops and spray in the viewport and in a still) and `MetalGraphicsRenderingTests.SceneWetnessTests` (dark, shiny, puddles).
