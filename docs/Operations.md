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
| `MetalGraphicsNodes` | `WiredGraph`: nodes, settings that differ from the default, wires, checks, JSON. For any kind of graph: an enum that is a `WiredKind` says which nodes there are |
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
| Source | **Object** (its own mesh), **Cube**, **Sphere**, **Cylinder**, **Torus**, **Grid** |
| Shape | **Subdivide** (Catmull and Clark, with sharp edges), **Smooth**, **Normals**, **Flip** |
| Bend | **Transform**, **Twist**, **Bend**, **Taper**, **Lattice**, **Noise** |
| Repeat | **Mirror** (cuts at the mirror and joins there), **Array** (in a line or around an axis) |
| UV | **Unwrap**, **Project** |
| Select | **Group**: by hand, or by a rule (facing, inside a box, sharper than, open edges, random, larger than, a named group) |

A **Group** has no input: wired to a step's **Only**, it picks from the mesh that comes into that step. **Soft Edge** lets the change
fade out around the pick, measured along the surface. A pick by hand that has lost some of its faces goes on with the rest, and the
report says how many it found.

## Adding a step

1. A case in `OperationKind` with its settings. Its raw value is in files: never change it.
2. A function in `Operations/`, called from `OperationKind.perform`. Where points or faces come or go, use `PolyBuilder`: it carries
   values, groups and edges along. New ones get `PolyID.made(by: x.operation, from:, _)`.
3. Refuse with a `GeometryFault` a person understands. Ask `checkSize` before the work, not after: the most is 4,000,000 points.
4. No randomness without a Seed, and nothing that depends on the order of a `Set` or a `Dictionary`.
5. Tests: closed stays closed (`assertSolid`), values go along, the same twice.

## Limits

One line of steps from a source to Output: no step joins two meshes yet, and none cuts one shape out of another. A list has at most 256
nodes, a mesh 4,000,000 points. Welding compares places, not surfaces: a distance larger than the smallest faces is refused.

## Measured

The renderer keeps each mesh sorted for the graphics card (`GeometryStore`) and sorts again only the one that changed: with one object
of 100,352 triangles changing beside a million others, a frame takes about 10 ms, where it took 43–45 ms. `workOut(onStep:)` tells which
step is being worked out, so an app can show progress. `GeometryGraph.duplicate(_:)` copies a step with its pick.

Subdivide, 50,176 quads once: 4 ms, where `SurfaceModel.subdivide` takes 167 ms. Drawing the 200,704 quads that come out: 33 ms.

## Tests

`python3 Tools/test.py MetalGraphicsGeometryTests MetalGraphicsRenderingTests.ObjectOperationsTests`, and in the Renderer
`RendererTests.OperationCommandTests`.
