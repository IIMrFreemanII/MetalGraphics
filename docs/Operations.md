# Operations on a mesh

A list of steps that change a mesh, one after another: subdivide it, twist it, mirror it. Each step keeps its settings and can be
changed, moved, switched off or taken out later; everything after it is then worked out again. The list is data. It is saved with the
scene, and the same list gives the same mesh, bit for bit.

```swift
var graph = GeometryGraph.list(from: .cube)
let round = try graph.insert(.subdivide)
try graph.set(round, "levels", .number(3))
try graph.insert(.mirror)
let result = try GeometryCook.shared.cook(graph) { throw GeometryFault("This list has a start of its own.") }
let drawn = result.mesh.drawn()          // triangles, normals, UV
```

An object of a scene keeps its list in `SceneObject.operations`, with the mesh or shape it starts from:

```swift
try object.setOperations(graph)          // refuses what moves, is made of parts or shown many times
try object.workOut()                     // takes its time: not on the main thread
object.setStart(mesh)                    // another mesh under the same steps; then `workOut` again
object.bakeOperations()                  // keeps the result, forgets the steps
```

On an error the object stays as it was. With every step off it shows its own mesh again, bit for bit. A file with operations has
version 7; files without are written as before.

## The parts

| Target | Holds |
|---|---|
| `MetalGraphicsNodes` | `WiredGraph`: nodes, settings that differ from the default, wires, checks, JSON. For any kind of graph: an enum that is a `WiredKind` says which nodes there are. [Effects](Effects.md) use it too |
| `MetalGraphicsGeometry` | `PolyMesh`, `PolyTopology`, the operations, `GeometryCook`. No Metal. Optimised in debug builds too |
| `MetalGraphicsRendering` | `ObjectOperations`: where a scene keeps them; recipes' surfaces as a start |

**`PolyMesh`** is a polygon mesh in flat arrays: points, the corners of all faces, where each face begins. Faces have any number of
corners. Under names it carries values (`columns`) for points, edges, faces or corners, and `groups`. UV is `corner.uv`. An edge shows
where faces meet at more than `sharpAngle`, or where the column `edge.hard` says so.

**Identities.** Every point and face has 64 bits of its own, worked out from the step that made it, what it was made from and a
count. So a face that somebody picked is found again after a step further up has changed. `PolyID.text` is how it is written down.

**`GeometryCook`** walks from Output back to the source and works out what it does not know yet. It keeps the result of every step, up
to 1 GB in all; the oldest go first. Cancel the task, or throw from `goOn`, and it stops soon. `StepFault` says which step could not be
done and why; `StepReport` says how many points and faces each gave, how long it took, and what was found of a pick.

## The steps

`OperationKind.definition` has the name, range, unit and help of every setting, so an app can build its controls from it.

| Group | Steps |
|---|---|
| Source | **Object** (its own mesh), **Cube**, **Sphere**, **Cylinder**, **Torus**, **Grid**, **Curve**, **Other Object** |
| Shape | **Subdivide** (Catmull and Clark, with sharp edges), **Smooth**, **Normals**, **Flip** |
| Faces | **Extrude**, **Inset**, **Bridge**, **Loop Cut**, **Slide**, **Bevel**, **Fill**, **Weld**, **Dissolve**, **Delete** |
| Bend | **Transform**, **Twist**, **Bend**, **Taper**, **Lattice**, **Noise** |
| Repeat | **Mirror** (cuts at the mirror and joins there), **Array** (in a line or around an axis), **Scatter** and **Copy** (other objects, on the surface) |
| Combine | **Union**, **Subtract**, **Intersect**, **Blend**, **Merge** with another object; **Clip** at a plane |
| Curves | **Sweep**, **Revolve**, **Loft**: surfaces made of curves; **Fill** makes a face of a closed one |
| Remake | **Reduce**, **Remesh**, **Quads**, **Triangles**, **Shell** |
| Break | **Fracture** |
| UV | **Unwrap**, **Project** |
| Values | **Expression**, **Measure**, **Transfer** |
| Select | **Group**: by hand, or by a rule (facing, inside a box, sharper than, open edges, random, larger than, a named group) |

A **Group** has no input: wired to a step's **Only**, it picks from the mesh that comes into that step. **Soft Edge** lets the change
fade out around the pick, measured along the surface. A pick by hand that has lost some of its faces goes on with the rest, and the
report says how many it found.

## Values and masks

Every element of a mesh can carry numbers under a name. Three steps make them, and any **Mask** takes them: 0 leaves an element alone, 1
does the whole step, 0.5 half of it. Such a step stands in the line, or beside it with only its **Values** wired to a Mask; then it works on the
mesh that comes into that step.

- **Expression** gives each point, edge, face or corner the result of a line of text, `position + normal * wave(position.x * 8) * 0.02`, and
  puts it **Into** `position` or a name of your own.
- **Measure**: how sharply the surface turns, areas, heights, or the distance to another object.
- **Transfer** takes another object's values where its surface is nearest.

```swift
let mask = try graph.add(.expression)
try graph.set(mask, "formula", .text("smoothstep(0, 1, position.y)"))
try graph.connect(WiredPort(mask, "values"), WiredPort(noise, "mask"))
```

An expression reads `position`, `normal`, `number` (which one it is), `count`, `pi`, a group (0 or 1) and every column by its name; `.x`, `.y`, `.z`
are parts. It has `+ - * / %`, comparisons, `&&`, `||`, `!`, `a ? b : c`, and `sin cos tan asin acos atan2 wave exp log pow sqrt abs sign floor ceil
round fract min max clamp mix smoothstep fit length distance dot cross normalize vector random noise`. `wave(x)` goes round once from 0 to 1;
`random(seed)` stays with its element. An `ExpressionFault` says at which letter it is wrong. It runs on the processor, on all cores, with
the same bits every time.

`mesh.numbers("position.y")` is one row of numbers with its range, to list or to colour by; `GeometryCook` works a node beside the line out
as well as one in it.

## Beside the line

Steps go in one line to Output, and into the inputs **With**, **Second** and **Third** another line may lead: the hole of a housing is made in the
same graph as the housing. Such a wire takes the place of the object that the setting names. A node that is wired to nothing is kept and not
worked out. A graph may be empty: its object shows nothing until something is wired to Output (`ObjectOperations.isEmpty`).

## Settings outside, and files

A setting can be given a name of its own and be turned from outside (`ObjectOperations.expose`): a number, or one part of a vector, in one place or
several, each with `times` and `plus`, so the hollow follows the wall. `set(outside:_:)`, `rename(outside:_:)`, `takeBack(_:)`.
`asset` names the file the steps came from; `take(stepsOf:)` gives an object the steps of another that has the same file and keeps its own values.
Change all of this with `object.changeOperations { steps in … }`; when the closure throws, nothing has changed.

## Faces, edges and points

These take the pick of their **Only**; without a wire most take the whole mesh, Bridge, Loop Cut, Slide and Dissolve leave it as it is.

- **Extrude** and **Inset**: faces side by side move as one, and every plane by the whole distance, also round a corner. The faces keep
  their identity, so the next step can pick them again; the new sides get theirs from the edge they stand on. Inset stops just before an
  edge would turn round.
- **Bevel**: a strip of faces along each edge, flat with one segment, else round, by **Profile** anything up to square. **Corners** are pieces
  of a ball or run into each other. It stops by itself where two bevels would meet, and `StepReport.note` says so.
- **Bridge**: two faces, two groups of faces, or two open rings of edges, with the same number of edges. It leaves both ends straight
  out, by **Curve**: between two faces of one wall it is a handle.
- **Loop Cut**: across all quads in the strip that goes through a picked edge. A face that is no quad ends the strip and gets the new
  point on its edge.
- **Slide**: picked edges towards their neighbours, a loop all to one side.
- **Weld** *one* puts the picked points in their middle. **Dissolve** takes edges away and joins the faces.
- Points, edges and faces are moved with **Transform** and a pick.

## One shape with another

A step whose kind `usesOther` names another object of the scene in its setting `with`, by id. There is still one line of steps: the other
object is a value, not a wire. Say which objects there are when working out:

```swift
try graph.set(step, "with", .text(cutter.id.uuidString))
try object.workOut(among: scene.objects)
let made = object.links(among: scene.objects)      // another word later: work it out again
let hidden = scene.hiddenByOperations              // drawn neither in a viewport nor in a render; `hide` = false draws them
let all = object.needs(id, among: scene.objects)   // through others too: refuse two that need each other
```

It is taken with its own operations done, where it stands seen from this object; moving both together changes nothing. Nothing works out
again by itself: compare `links` after a change. `GeometryCook.cook` alone takes the other meshes from `other:`.

- **Union**, **Subtract**, **Intersect** put every place on a grid of whole numbers up to 2²⁷ and decide every side in whole
  numbers, so faces that touch or lie in one plane need no luck. Closed in, closed out. Faces that are not cut keep their identity and
  corners; cut ones stay whole polygons. **Edge** bevels the line where the shapes meet.
- **Blend** measures the distance to both, rounds between them and lays new quads over a grid of **Cell**; the most is 24,000,000 cells.
- **Merge** only puts the meshes together. **Clip** cuts at a plane and closes the cut.
- An open shape is refused: `GeometryFault.open` has the ends of the open edges, `isOther` says whose they are.

`PolyOutline` gives the lines to draw for an object that is not rendered: its sharp edges and its rim from where one looks.

## Curves

A mesh may hold curves (`PolyMesh.lines`): lines through some of its points that no face has been made of. **Curve** starts a list with one, round
or straight through the places of its setting `points` (`.numbers`, x, y and z of one after the other, 2 to 1000 of them); every place keeps its
identity when others come after it.

```swift
var graph = GeometryGraph.list(from: .curve)
try graph.set("curve", "points", .numbers([0, 0, 0,  0.5, 0.3, 0,  1, 0, 0.2]))
try graph.insert(.sweep)                      // a cable
```

- Steps that move, repeat or merge things take curves along, those that need faces refuse with "This is still a curve": then Sweep, Revolve, Loft
  or Fill comes before them.
- **Sweep** draws a circle, a box or another object's curve along each of them, or along the edges that its **Only** picks. It turns no more than the
  curve does, meets in the middle at corners, and a closed one meets itself: a **Twist** is rounded to what fits. The Mask makes it thinner.
- **Revolve** goes around an axis; a point on it becomes one point. With **Caps** the ends go straight to the axis, so the result is closed.
- **Loft** goes from curve to curve, in the order they come in: from the object it names, from Array or from Merge. They may have different numbers of
  points and begin anywhere: corners stay, and it starts where they are nearest to each other.
- An object of a scene whose list ends in a curve has nothing to draw: `ObjectOperations.curve` says so, `hiddenByOperations` holds it, and
  others use it by name. `PolyOutline` draws it.
- **Ropes.** An object whose list has a curve and a Sweep can be a rope (`RigidSettings.rope`, [Physics.md](Physics.md#ropes)). `RopeCurve` takes the curve, lays it in pieces of equal length for so many links, and `RopeMesh` finds in what the
  same steps make of that which link each point goes with. `workOut` first moves the ends of the curve to what they are tied to.
- **The nearest place on a surface.** `NearestPlace(to:positions:indices:scale:within:)` looks at all triangles, 720,000 in 1.6 ms: where a rope or a joint is tied to a thing.

## Remaking

- **Reduce** keeps a part of the triangles. Points only go: those that stay keep place, identity and values, so textures stay where they were. Where
  the surface ends, shows an edge, or UV or a group changes, points go only along that line. It stops, and says so, before the shape would tear.
  The Mask says how freely a place may lose points: 0 leaves it as it is.
- **Remesh** lays even faces of **Cell** over a closed shape, on its surface and along its edges. Values and groups of points and faces come along, UV does not.
- **Quads** lays quads whose rows follow the form, the edges that show, and the curves of an object it names (`docs/QuadLayout.md`). It takes from
  a few hundredths of a second to ten: `OperationKind.isSlow` says that an app should not work it out while a slider moves.
- **Triangles** lays triangles of one size, **Edge** long, on any surface, open or closed: a sheet of one quad becomes thousands of them. Edges that
  show, seams, the ends of the surface and borders of groups stay lines, along which points only slide; UV, values and groups come along.
  On an object that is stretched they are as even as it shows, so moving one of its scales lays them anew (`OperationKind.seesStretch`). **Edge** is in the object's own units. New points have new identities,
  also when another **Edge** lays other ones: `PolyMesh.points(under:of:filling:)` finds what was picked by hand again. Cloth needs such triangles ([Physics.md](Physics.md#cloth)).
- **Shell** gives a surface a wall; every plane moves by the whole thickness. An open one gets sides, a closed one is hollow then.

## Breaking

**Fracture** cuts a closed shape in pieces, each closed, that fit together without a gap. Each face has the number of its piece in the values `piece`;
`PolyMesh.pieces()` gives them one by one. The output **Inside** picks the faces that were not to be seen before.

- Every piece is what lies nearest to one of as many seeds (`FractureCells`), spread evenly over the volume, or by **Denser** more closely around
  a point. A wall between two cells is made once, and one field of noise bends them all: **Roughness**.
- Places are rounded to one grid for all cuts, so both sides of a crack have the same corners.
- A part that a cell cuts off from its own piece is a piece too. When there are more than asked for, the smallest stay on the piece beside them.
  A shape of many loose parts can give more than asked for; the row says so.
- Nothing shows until they move: corners keep the shading of the whole (`corner.shading`, not in `namedColumns`). A later step that moves points drops
  it, and the cracks may show: put it before Fracture. Glass shows its inner walls. A wall starts exactly at the surface, so a viewport rounds a
  few single pixels along a crack to it (about five on a vase that fills the window); rays that are averaged do not show it.
- The inner faces have no UV: give the pick to **Project** or **Unwrap**.
- An **Expression** moves the pieces apart, by a number that all points of a piece share: `position + (vector(fract(piece * 0.618),
  fract(piece * 0.755), fract(piece * 0.57)) - 0.5) * 0.1`. `random(piece)` would tear them, as it differs from point to point.

`MetalGraphicsPhysics` lets them fall: bodies with a `RigidBond` of the same group move as one with the mass of all, each with its own shape for
contacts. When a hit in one tick (1/120 s) would change the speed of the whole by more than `strength` (m/s; lying still is 0.08), they come apart before that
tick, which is then worked out again: pieces keep the speed that broke them. The whole group breaks at once. `broken(_:)` says when. With a `tension` each face that two pieces share gives way by itself, and a hit on
one side leaves the other standing ([Physics.md](Physics.md#ties)). In
a `RigidWorld` loose pieces that go nowhere for half a second sleep until something fast touches them; one whose support leaves slowly stays in the air. In a `BodyWorld`, which takes
sixteen times as many, none does ([Physics.md](Physics.md)). Joints and drives let go of a bond. `RigidShape.convex(fitting:corners:)` finds the hull of a piece: 16 corners are enough, and more lie no better.

### Pieces of one object

A thing can break and stay one object: `RigidSettings.pieces` says that each piece of its mesh is a body, as every brick of an array is.

- **`MeshPieces`** finds the parts of a mesh that hang together, in the order of their first triangle, each with its points, volume and box. Both sides of a rough crack share all their corners, so a piece is told by its
  outline and by what it encloses. Of the very roughest breaks (Roughness 1) now and then two or three pieces stay one.
- **`ObjectPieces`** (`MetalGraphicsRendering`) shows them where their bodies are: `show(on:_:_:)` bends the mesh by one matrix for each piece, so 200 pieces are still one object and one draw. Finding the pieces of
  240,000 triangles took 0.26 s, once.
- `RigidShape.convex(fitting:corners:)` is what a piece is met by, `SharedFaces.between(_:)` finds what holds it to its neighbours.
- `AnimationClip` keeps the way of all pieces, a turn and a place each a sample.

## Copies on a surface

**Scatter** throws up to three objects over the surface, by its area, and **Copy** sets one at every point, edge or face. Neither changes
the mesh: `GeometryResult.copies` has the places, a `CopyPlaces` for each kind, and the object keeps them in `SceneObject.copies`.

```swift
try graph.set(step, "with", .text(stone.id.uuidString))      // "second" and "third" may stay empty
try graph.set(step, "number", .number(100_000))
try hill.workOut(among: scene.objects)
hill.copies.map(\.places.count)
let made = scene.bakeOperations(of: hill.id)                 // each kind an object of its own, after the hill
```

- A copy has a place, a turn and one size. The renderer keeps one mesh for each kind (`PointCloud.placed`): 32 bytes for a copy, and what
  the graphics card needs to find it. Shape and material are the copied object's as it is now, so a new colour works nothing out again.
- Copies belong to the object they stand on: a click on one selects it, and it is hidden, moved and outlined with them.
- Every copy takes its chances from its own number and the Seed. A larger **Number** only adds some; the first stay where they are.
- Every copy has a name (`CopyPlaces.name`), from Scatter's try or from the point, edge or face of Copy, and it keeps it when others are added or go. The `varied` node of a material goes by it
  ([Surfaces.md](Surfaces.md) ▸ Another look for each copy).
- **Distance**, the least there may be, is measured from place to place, straight. When there is no room for all, `StepReport.note` says how many there are.
- They stand upright as the object itself does, with its lowest point on the surface: **Align** leans them with the ground, **Sink** puts part of
  their height in it. The scale of the object they stand on moves them apart but does not stretch them.
- Steps after them do not take them along, and the note says so; only UV steps may follow.
- What has copies on it is copied with them, as a tree with its leaves is, unless that would bring back the object itself.
- A whole assembly can be copied, though it has no mesh that a step could change (`SceneObject.refusesCopies` says what cannot be; for
  other steps it is `refusesOperations`). The copies have all its parts as they stand in a posed scene, and follow when a control or the
  clock moves them. An app that poses assemblies itself tells in `RenderScene.roots` where each stands. A lamp on a part shines from every copy.
- `RenderScene.copyGroups()` is for a renderer that keeps what is copied once: for each set the `objects` of one copy, and where the copies
  are. `withCopies()` is the scene multiplied out, which Metal draws: there what bends has the shape it was made with.
- The most is 1,000,000 copies, counted with all that stands on them. Metal takes 8,000,000 groups of 64 triangles of one set, 14,000,000
  of all, and 2,000,000 places. Sets with relief go without it when they would not fit otherwise (`flatCopies`: then it only tilts the
  light), and what is still too many shows as boxes (`boxedCopies`: of what, and how many).
- `bakeOperations(of:posed:)` makes one object of each part, with all its copies, as the parts stand in `posed`.
- **Copies can fall.** `ObjectCopies.moved(to:)` gives a set other places and leaves the set that was made, which `atRest` has. The renderer writes only the places anew: 10,000 moving stones of 4,000 triangles take
  2 to 5 ms of the graphics card, 0.55 ms to encode, against 0.6–3.3 ms when they stand. A clip keeps their ways (`AnimationClip.copies(at:of:)`, 28 bytes a copy and sample; the file is version 21), and
  `settled` makes the places they have come to the ones they were made with.
- A `.renderscene` file in which an assembly is copied, or something with copies on it, is version 17: older apps cannot show it.

From 20,000 such groups on, `SceneRenderer` finds what shows of the scene with rays, in place of drawing triangles as small as a pixel
(`backend` says `traced`). The picture and its depth are the same but for single pixels on edges, which `TurnedCopyTests` compares.

## By hand

`EditedMesh` finds what the pointer is at, and `SceneDrawOptions.marks` draws it:

```swift
let edited = EditedMesh(result.mesh)                                       // once for each mesh
let view = EditedMesh.View(edited, camera, size: size, transform: object.transform)!
let face = view.element(at: point, .face)                                  // or .edge, .point: up to 10 pt away
let box = view.elements(in: a, b, .edge)                                   // whose middle shows inside the box
let loop = edited.topology.loop(from: edge, in: edited.mesh)
let words = edited.mesh.names(of: box, edited.topology)                    // for a Group's "picked"
let ways = edited.mesh.slideWays(box, edited.topology, forward: true)      // where Slide takes each point: an arrow's direction
let found = try edited.mesh.picked(by: group)                              // what a Group's rule picks of this mesh

var marks = SceneMarks(edited, transform: object.transform.matrix)
(marks.pick, marks.hovered, marks.showsPoints) = (box, .init(.edge, 3), false)
options.marks = marks
```

The marks are drawn over the finished frame in every shading. The mesh hides what lies behind it, unless `seesThrough`; other objects
hide nothing. In a dense mesh lines and points step back.

## In a recipe

A Swift recipe can call the same operations. They are a part of it, so they come out again with every change of a size, and their numbers can
be sliders too:

```swift
let plate = Geometry {
  Extrude(.rectangle(width: Dimension("Width", 1, in: 0.5...2), depth: 1), height: 0.2)
}.operations {
  MeshStep(.subtract, with: Geometry { Extrude(.circle(radius: 0.1), height: 1) })
  MeshStep(.bevel, ["width": .slider("Edge", 0.02, in: 0...0.05), "segments": 3], only: .made)
  MeshStep(.noise, ["height": 0.01], only: ["rule": "facing"], mask: "smoothstep(0.3, 0.5, abs(position.x))")
}
let mesh = try plate.mesh(overrides: ["Edge": 0.04])       // to draw; `polyMesh` gives the faces, groups and values
let pipe = Geometry(.curve, ["points": .places([[0, 0, 0], [0, 1, 0], [1, 1, 0]])]).operations { MeshStep(.sweep, ["radius": 0.05]) }
```

- The words are those of the list: `MeshOperation` has every step and source but Scatter and Copy, which stand objects of a scene on a
  surface, and `OperationKind.definition` says what each has to set. What is wrong is said with the step's name.
- `with` is another recipe in the same space, with sliders and operations of its own. **Sweep** then takes its curve as the profile and
  **Measure** the distance to it, unless told otherwise.
- **Bend**, **Twist** and **Noise** move points, so large flat faces crease. Start from a shape in rows, `Geometry(.cube, ["size": [0.5, 0.05, 0.4],
  "segments": [26, 1, 1]])`, and cut the outline out of it with **Intersect**.
- `only` is what a step before has made (`.made`: new faces, cut edges, the inside of what is broken), or the settings of a **Group**.
  `mask` is a line of an **Expression**.
- Solids that a recipe puts together (`Extrude` after `Extrude`) are cut exactly first, so steps find whole faces and no seams. A rounding
  between solids (`fillet`) exists only as drawn triangles: steps work on those.
- A recipe stays data (`Geometry.operated`). `GeometryRecipe.swift` compiles alone, without this module, for a script that only writes the
  recipe down; `mesh`, `polyMesh` and `buildModel` do the work with `GeometryCook.shared`, which keeps every step. So a slider of a late step
  does only that. Not on the main thread.
- `buildModel` is the way back to a `SurfaceModel`, so that a compiled recipe can go on with it: values, groups of points and identities keep
  their names, groups of edges and faces become values of 0 and 1, and where an edge shows its points are two. `PolyMesh(model)` has the same mesh again.
- `inQuads` may come before operations or after them. `laid()` lays the quads and leaves the operations with their sliders;
  `Assembly.laid()` does the operations of its prototypes too, as an assembly has no sliders.
- Recipes without operations are written, read and drawn as before, bit for bit.

## Adding a step

1. A case in `OperationKind` with its settings. Its raw value is in files: never change it.
2. A function in `Operations/`, called from `OperationKind.perform`. Where points or faces come or go, use `PolyBuilder`: it carries
   values, groups and edges along. New ones get `PolyID.made(by: x.operation, from:, _)`.
3. Refuse with a `GeometryFault` a person understands. Ask `checkSize` before the work, not after: the most is 4,000,000 points.
4. No randomness without a Seed, and nothing that depends on the order of a `Set` or a `Dictionary`.
5. The same word in `MeshOperation`, for recipes; `OperationRecipeTests` fails without it.
6. Tests: closed stays closed (`assertSolid`), values go along, the same twice.

## Limits

One line of steps from a source to Output, with other lines into it; other objects come in by name. They are taken where the scene has them, not where an animation
moves them. A list has at most 256 nodes, a mesh 4,000,000 points. Welding compares places, not surfaces: a distance larger than the smallest faces is refused.

## Measured

The renderer keeps each mesh sorted for the graphics card (`GeometryStore`) and sorts again only the one that changed: with one object
of 100,352 triangles changing beside a million others, a frame takes about 10 ms, where it took 43–45 ms. `workOut(onStep:)` tells which
step is being worked out, so an app can show progress. `GeometryGraph.duplicate(_:)` copies a step with its pick.

The pointer over a mesh of 102,144 edges: 3 ms in a debug build. Without marks nothing is encoded.

Apple M4 Max, release build, the median of 9 to 20 runs. `OPERATION_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter
OperationBenchTests` measures them again and fails above the aim:

| | Took | Aim |
|---|---|---|
| A new number for a step on 50,784 quads until the frame is drawn, 1920 × 1080: Twist, Noise | 14 to 20 ms | 50 ms |
| The same for Bevel, whose result goes round every sharp edge | 31 to 34 ms | 50 ms |
| Subdivide, 50,176 quads once; `SurfaceModel.subdivide` takes 167 ms | 7 ms | 15 ms |
| Subtract, two shapes of 49,728 triangles each | 34 ms | 100 ms |
| A slider of the last step in a recipe with 50,176 quads: its mesh | 7 ms | |

Bevel alone on 50,784 quads: 13 ms. Blend at its standard: 55 ms. Drawing the 200,704 quads that Subdivide makes for the first time: 33 ms.

100,000 stones of three kinds with 224 triangles each on a hill, 1920 × 1080, Apple M4 Max, release build:

| | Graphics card | Processor |
|---|---|---|
| A frame while the view turns, in Classic or Real-time, from 8 to 70 m: median | 4.7 to 6.5 ms | 0.3 ms |
| The slowest of these frames | 12 ms | |
| A frame while the hill moves with all its stones, selected | 7.9 ms | 2.5 ms |
| The view turning, drawn as triangles in place of rays (debug build) | 6 to 30 ms | |

Setting them takes 10 ms, 70 to 280 ms with a least distance: more where they are packed closely.
`COPY_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter TurnedCopyTests/testBench` measures the frames again and fails when
their median is above 16.6 ms. It draws without a pause; in an app stepped by hand the graphics card slows down between frames, and the
same frame takes up to four times as long.

Reduce, a bumpy ball of 86,400 quads to a tenth: 0.4 s, at most 0.12% of its size away. Quads, a cube at 15,000: 1 s.

Fracture, a vase of 7,685 faces, debug build with this module at `-O`: 50 pieces 0.07 s, 300 pieces 0.6 s; volumes add up within 10⁻⁷. The
vase falling 1 m and 6 s in all, 50 pieces with 12 points each: 0.45 s; 200 pieces: 1.6 s. All sleep after 2 to 4 s.

## Tests

`python3 Tools/test.py MetalGraphicsGeometryTests MetalGraphicsRenderingTests.ObjectOperationsTests
MetalGraphicsRenderingTests.OperationRecipeTests MetalGraphicsRenderingTests.EditedMeshTests MetalGraphicsRenderingTests.SceneMarksGPUTests MetalGraphicsRenderingTests.TurnedCopyTests
MetalGraphicsRenderingTests.Rigid`, and in the Renderer
`RendererTests.OperationCommandTests RendererTests.OperationLinkTests RendererTests.OperationScatterTests RendererTests.OperationSampleTests RendererTests.HousingTests`.
