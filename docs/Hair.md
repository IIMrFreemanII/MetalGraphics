# Hair

Single hairs: curves with a thickness, lit as fibres. `MetalGraphicsHair` holds what a hair is and how it
looks, and draws nothing. `MetalGraphicsRendering` traces it. The plan, after Houdini, with its reasons and
measurements: `docs/HairPlan.md` in the Renderer.

## In a scene

```swift
let strands = try HairStrands(points, perHair: 32)  // SIMD4: the place and the radius, in metres, root first
scene.hair = [SceneHair(id: id, strands: strands, look: .brown, place: transform)]
```

- `HairStrands` is a class. The renderer builds its curves once for each one, so make a new one when a hair
  moved and keep it while only the look or the place changes.
- `HairStrands(buffer:count:points:low:high:release:)` takes points a GPU pass wrote. Each hair takes
  `points + 2` places there: the first and the last point are repeated beyond the ends, mirrored, because the
  curves are Catmull-Rom. `release` is called once nobody shows the hair any more.
- `RenderScene.hair` lives only while the app runs; a scene file does not hold it, only the groom it is made from
  (below). At most 16 at once.
- Only the path tracer shows it (`StudioSettings.mode = .pathTraced`, lit).

## The look

| `HairLook` | Does |
|---|---|
| `melanin`, `redness` | The hair's own colour: 0 white, 0.23 blond, 0.76 brown, 1 black, and how much of it is red |
| `dye` | A colour over it; white is none |
| `roughness`, `roughnessAround` | How sharp the highlight is along the hair and around it |
| `tilt` | The scales, in degrees. They part the white highlight from the coloured one |
| `vary`, `grey` | How much hairs differ from each other, and the share of grey ones |

The model is that of Chiang and others (2016) in the form of pbrt-v4: light mirrored off a fibre, passing
through, mirrored once inside, and all the rest. `Shaders/HairFibre.h` has the formulas and nothing else, so the
tests compile the header by itself; `Shaders/Hair.h` joins them to the ray tracer.

## A groom

A groom is hair as a recipe: a graph of nodes (`GroomGraph`, a `WiredGraph` as for effects and operations) that plants
guides on a skin, styles them, and fills in the hairs between them.

```swift
var hair = SceneObject(shape: .cube, name: "Hair")   // its own shape is not drawn
hair.groom = SceneGroom(on: head.id, graph: graph, look: .brown)
scene.objects.append(hair)

let room = try GroomRoom(on: device)                 // one for a whole app: it keeps the skins and what was worked out
let order = GroomRoom.Order(hair.groom!, on: head, planted: try head.plantedMesh())!
let made = try room.cook(order)                      // waits for the GPU: never on the main thread or in a frame
scene.hair = [SceneHair(id: hair.id, strands: try room.strands(made!, order, on: posedHead), look: hair.groom!.look, place: head.transform.matrix)]
```

| Nodes | Do |
|---|---|
| Scalp, Curves, Guides | The skin inside a closed line, its soft edge, and the guides planted on it, evenly |
| Guide Curves | Guides that follow ready curves, such as those traced through a scanned hairstyle: a set of `SceneGroom.curves` (`GroomCurves`: up to 20,000 curves of up to 64 points, 6 bytes a point) by its name. They turn with the skin under their roots and stay out of the body. A hair takes the shape of the curves whose roots are nearest, so the roots should be spread over the scalp evenly. `locks` gives each curve the number of its lock; see [Locks](#locks) |
| Length, Part, Direction, Lift, Bend, Smooth | Style the guides. Direction lays them on the body and lets them fall |
| Tie, Braid | Take the guides to a band and let them hang from there; see [Ties and braids](#ties-and-braids) |
| Simulate | Lets the guides move with the timeline; see [Moving](#moving) |
| Hair | The hairs between the guides: each follows 1 to 3 of them (`share`), and with `gather` comes closer to them on its way (`within` cm from its root), so that a guide has a strand of its own |
| Clump, Wave, Frizz, Strays, Trim, Thickness | Finish the hairs. Trim cuts by length, and with Level at one height under the top of the head, as scissors do |
| Noise, Random, Along Hair, Picture | Masks: a node with one works only where it is not black |

- The CPU plants, styles the guides and finds each hair's guides and clumps; the GPU makes the hairs
  (`Shaders/Groom.metal`; `GroomKernel.swift` is the same in Swift, for the tests). Each stage is kept (`GroomTrace`), so
  a change works out only what comes after it. Equal orders give the same bits.
- Every step that moves hairs puts their length back afterwards. Hair is kept out of the body by a grid of distances
  around it (`HairSolid`), which an open mesh does not have.
- Hair is planted on the form of the recipe with nothing set (`plantedMesh()`) and styled on the form the object has:
  the same triangles, so each hair keeps its place while the body changes. **Curves are in the coordinates of the
  planted form.** `GroomCurves.carried(from:to:)` takes guide curves to another form of the same skin, for a body that
  is baked. `strands(_:_:on:)` takes finished hair along with a pose: a part of a millisecond, nothing at rest.
- An object with a groom or an effect is a stand-in (`SceneObject.isStandIn`): not drawn, not picked, no operations.
  Hair is hidden with itself or with what it grows on. A scene with a groom is a file of version 10, and of version 11 when
  the hair moves, an object stops it (`SceneObject.stopsHair`) or a clip bends more than 50,000 points.
- Clumps and waves of the same size and seed gather the same hairs: give Wave the Lock of Clump's Size and whole locks
  wave.

## Moving

With a Simulate node between its guides and its hairs a groom moves along a timeline of 120 ticks a second.

```swift
let moving = try room.motion(made!, order, on: head, beside: [comb])!        // nil without a Simulate node
let isThere = try moving.motion.go(to: 240, step: 5) { tick in moving.pose(headAt(tick), beside: [combAt(tick)]) }
scene.hair = [SceneHair(id: hair.id, strands: try moving.strands(headAt(240), beside: [combAt(240)]), look: hair.groom!.look, place: headAt(240).transform.matrix)]
```

- **A tick has the same hair however one gets there.** `go` keeps the state every 60 ticks and goes on from the last one before its goal. Between two calls of `pose`, `step` ticks apart, the skin goes evenly.
  Its last argument may stop it on the way, for a frame that has no more time.
- **The style is what hair comes to rest in.** Each guide is a chain of pieces that bend, and is first bent against its own weight by as much as gravity bends it back. What bending alone cannot carry, **Hold**
  does. A guide is solved in one go for the changes of all its pieces, from the tip to the root and back; its length hardly changes (under 1% in a turn of 80° in 0.35 s).
- **It stays out of its skin** and out of up to `GroomMotion.mostBeside` (8) other objects, by grids of distances. The skin's grid goes with its eight heaviest bones, and near a bent joint differs a little from
  what is drawn.
- **Hairs that touch** share their speed (**Rub**) and push apart where they are denser than in the style (**Volume**), on a grid of whole numbers, so that every run is the same.
- **Hairs follow their guides**, each at its own offset, which turns with the guide. One that is far from its guide stretches where that bends: with a guide for a dozen hairs on a ball the size of a head,
  half of the hairs by less than 0.2% and one in a hundred by 4%. More guides help.
- `measure` says how much hair is in the skin, how much longer it got, how full it is and how fast it goes.
- The kernels are `Shaders/HairSolver.metal`; `HairKernel.swift` is the same in Swift, for the tests and where there is no GPU. The two agree within 0.05 mm for 99 of 100 points over four ticks. Over a longer
  time a hair that touches something may take another side on another GPU.
- The path tracer in Metal shows hair where the shutter opens, without blur.

On an RTX 4090, 5,750 guides of 64 points with 230,000 hairs on a bust that turns its head: 6.4 to 7 ms a tick. Not measured on a Mac yet.

## Ties and braids

A Tie or Braid node takes the guides of its mask along the skin to where its curve begins. Without a mask it takes all of them; at least six are needed.

- **The curve** says where the hair is held and which way it leaves: it goes along the curve for as long as that is, and then falls. Give it `onSkin` false, or it is laid onto the skin.
- **Over the head** a guide goes the way it was combed for `sweep` cm and then straight to the band. `coat` is how thick the hair lies over the skin, `lift` how much higher it stands on its way. What comes from
  further away lies on top, and in the bundle further out. Direction before it decides what goes over an ear and what under it.
- **A shape** (`shape`, from a Guide Curves node) says how high the hair lies instead of `coat`: short curves that stand on the skin all over the head, whose tips are places on the surface of the hair. The hair that
  comes from furthest away lies on that surface and the rest fills the room under it. It holds within 1 to 2 cm of the curves; beyond them `coat` does. Such curves come from a scan or a 3D model of the hairstyle.
- **A tie** is a bundle, `width` cm wide at the band and `full` at its widest, `tail` cm long (0: as long as each hair is), narrower at its end by `taper` and less deep than wide by `flat`. It turns
  down with the radius `bend`; in a turn tighter than it is thick, hair on the inside lies closer together, or it would fold there and fling itself about when it moves. With
  `uneven` the hair that comes from further away ends higher, up to where all hair is of one length.
- **A braid** is three strands that take turns, `length` cm to its band, `width` narrowing by `taper`, with shorter turns the more `tight` it is; behind the band a `tuft` hangs loose. In
  a bend of its strand, hair on the inside lies closer together, so that no strand folds.
- **The hairs** between the guides follow only guides of the same strand that come round the same side of the head. Clump and Wave begin where hair hangs loose, so a wave does not lift it off the head;
  only `head` of a Clump draws it together on its way there, in strands as a comb leaves them. Frizz and Strays fade out at the band, so nothing sticks out from under it. Guides that the mask leaves out hang loose, and those that lie apart from each other are locks of their own. Give Guides and Hair 64 to 96
  points: a braid needs several for each turn.
- **The band** is `loops` turns of `band` mm in `color`, no part of the hair: `Groomed.bands`, each with a look of its own. A scene draws it as one more `SceneHair` with the same `id` and a `part` from 1 on.

With Simulate, the hair on the head stays with the head and only what hangs moves: each guide of a tail from the band on, a braid as one thick rod that its hairs and its band ride along. Strands of a braid do not touch
each other in the simulation. `fixed` keeps all of it still against the head, as a bun is, whose curve winds up.

## Locks

Hair that is traced from a hairstyle with locks needs to know which guides are one lock, or it closes the grooves between them. `GroomCurves.locks` says so:

- A hair follows the guides of one lock only: that of the guide nearest to its root.
- Clump with Follow Guides gathers a whole lock towards the hair in its middle. Its smaller clumps, those of other Clump nodes and the locks of a Wave split locks, and never take hairs of two.
- A hair ends where the way that it was moved onto ends, or before it when the hair is shorter than that way: that gives a lock its point. Without locks a hair goes on straight to its own length.

Broad, shiny ribbons, as in long wavy hair, come from many guides beside each other in a lock (3 to 4 mm between their roots) with `share` 1 and no `gather`, so that a hair keeps the
distance that its root has from its guide, and a second Clump of 4 mm at Tightness 0.1 to 0.2. Follow Guides at more than about 0.5, or from the root on, turns ribbons into strings: keep
it for the tips (Start 0.75). `share` 2 and 3 blend guides that run beside each other at the root and apart further down, and narrow the lock. `gather` is for few guides, far apart: it
gives each a strand of its own.

## Making it look like hair

- Render stills without the denoiser, 128 samples and more: MetalFX takes strands for noise and smears them.
- 48 points a hair suit wavy hair: the curves are shorter, their boxes overlap less, and a picture takes less time than with 32.
- Melanin alone tends to yellow and olive. For auburn take little of it and a dye: melanin 0.06, dye 0.33, 0.24, 0.23,
  roughness 0.2, vary 0.25. More green in the dye turns it yellow, less turns it red.
- Give guides a point about every 1.5 cm. Further apart, long hair dips into the skin between two points and shows it in bands.
- A few degrees of Comb to the back let the hair on both sides of a parting close behind its end.
- Smooth, wide waves: Wave's Lock as large as Clump's Size, Tightness over 0.9, little Curl, and Vary about 0.5. Vary at 1 lets locks
  cross each other, and at 0 all of them swing as one.
- How dense hair looks is its number times its thickness by the area: 100,000 hairs of 80 µm cover a scalp of 550 cm²; one of 800 cm²
  shows skin along a parting and wants 150,000 of 90 µm.

## In the ray tracer

- Curves lie in instances with the mask `0x02`, and everything else in `0x01`. A ray that must not meet hair
  (light under skin, edge wear, the selection outline) asks for `SOLID`.
- A scene without hair uses the shaders it used before, and its pictures are the same bit for bit. The
  variant with hair is compiled when the first hair is shown.
- A ray that leaves a hair starts where the hair ends, by its thickness there, not at the 0.2 mm of a surface.
- Hairs have a limit of bounces of their own, 32. Light hair is made of the light that passes from hair to hair.
- A picture is traced in strips, each a piece of work of its own, and every strip waits for its last ray. With hair in the
  scene that is about 12 ms, so there strips have 50,000 pixels at least: samples take 7–12 times less than in the small
  strips that surfaces get.

## Measured

One M4 Max, debug build, a ball of blond hair 20 cm long that fills most of the picture; single runs.

| 100,000 hairs × points | Structure | After compacting | Build | One sample at 1080p |
|---|---|---|---|---|
| 16 | 257 MB | 108 MB | 26 ms | |
| 32 | 522 MB | 219 MB | 53 ms | 142 ms |
| 64 | 1,052 MB | 441 MB | 127 ms | 148 ms |

- 64 points gain nothing in time for straight hair and cost twice the memory: 32 is the default.
- The structure is not compacted, since it is built again whenever hair moves. Building needs another 174 MB for
  a moment.
- Without hair the same picture takes 6.8 ms a sample.

A groom, 100,000 hairs × 48 points, the same Mac:

| | Person of 10,000 triangles | Scanned bust of 1,950,000 |
|---|---|---|
| First time | 311 ms | 667 ms |
| A step of a slider | 10–13 ms (32 points) | 17–25 ms |
| Along with a pose | 2 ms | 2 ms |
| One sample at 1080p, waves to the chest | about 1.3 s | about 0.8 s |

Roots are within 0.0003 mm of the skin, and no point of a hair lies under it.

## Tests

`MetalGraphicsHairTests` (`HairFibreTests` against a port of pbrt's code, `HairStrandsTests`, `GroomGraphTests`,
`GroomCookTests`: the GPU against Swift, lengths, the hairline, the same bits twice, `GroomTieTests`: all hair goes through its band, three strands that take turns, a flat tail, hair as high as its shape, only what hangs swings, `HairMotionTests`: a hair that bends as a beam does, coming to
rest in the style, a fast turn, the GPU against Swift, seeking, staying out of a head and of a ball),
`MetalGraphicsRenderingTests.HairTracingTests` (where rays meet a hair, that white hair in even light
vanishes, two balls of hair) and `SceneGroomTests` (files, a body that changes and one that moves, hiding, the time of a
slider's step).
