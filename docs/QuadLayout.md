# Quads along the form

A mesher's faces follow its grid. `inQuads` asks for the same surface in quads whose rows follow its form instead: round a limb, a
socket or an opening, along an outline and a crease. Use it for an organic body that will be subdivided, bent, edited or looked at in
wireframe. The rows follow what the recipe already knows: its own curves and axes.

```swift
let solid = try volume.remesh(minimum: low, maximum: high, resolution: 128, settled: true)
return try solid.geometry().inQuads(
  edge: 0.02,
  along: [
    .init(outline, closed: true),                                        // everything follows it
    .init(crease, strength: 0.4, falling: [0, 0, -1]),                   // drawn from the front, may give way
  ],
  around: [.init(center: hip, axis: out, radius: 0.1...0.4, along: -0.3...0.05)])
```

- `edge` is the length of a quad's sides. The number of quads is about the surface's area divided by its square.
- A **curve** is a line that rows run along. It need only lie near the surface: every point goes to the nearest place, or falls onto the
  surface the way `falling` points, from outside. `strength` 1 is for an edge that everything should follow, 0.4 for a crease that may
  give way to one.
- **Rings** make rows run round an axis. The axis points out of the body, and what faces the other way is left alone. `radius` and
  `along` bound the part: keep them to the socket or the limb itself, away from where it joins the body.
- With no guides the quads only even out.

Expect a few points where three or five quads meet: only a form with one opening can do without. The end of every limb takes four
of the first kind, and its root four of the second.

## Asked for in the recipe, laid where it is read

`inQuads` only writes the wish down (`Geometry.quads`), so a recipe stays quick as a script. `Geometry.laid()` does the work, and
`Assembly.laid()` does it for every prototype. The Renderer calls them where it reads a recipe's result. A recipe compiled into an app
calls `laid()` itself, off the main thread and once, never in a frame. A geometry that is still to be laid cannot be drawn: it throws
`GeometryInputError.unlaid`.

The surface has to be closed. Groups, channels and what else is set on its points stay with the old mesh, so set them after.

`Geometry.laid()` is a thin wrapper of `QuadLayer.lay` in `MetalGraphicsQuads`, which takes plain points and faces and needs neither
Metal nor the rest of the library.

## How it works

1. **Directions** (`Directions`): four directions at right angles in every triangle, along the guides where there are any and as even
   as they can be elsewhere. The points where they cannot agree are the breaks. They are found on a softened copy of the surface, because the
   small jags that a mesher leaves along a crisp edge would each make a pair of breaks.
2. **Grid** (`WholeGrid`, `Unfolding`): two coordinates along the directions, whole at the breaks and along the guides, one whole number
   per row. They are made whole a few at a time, looking ahead so that no two breaks fall on one place. Triangles that come out folded are opened again.
3. **Reading** (`ReadQuads`): a point where both coordinates are whole, an edge where one is. It counts exactly, so there are no gaps,
   and the result has to have as many openings as the surface.
4. **Settling** (`Settling`): the points even out along the surface and end on the curved surface that the triangles stand for. Points on a
   guide slide along it. Corners close to turning over are put right one by one.

When guides pull too hard against each other for quads of this size, everything is done again with softer guides, three times at most.
Then it throws `QuadLayingError.unlaid`. The same input gives the same quads, bit for bit: Accelerate's solver differs in its last
digits from run to run, so what it returns is rounded (`stepped`).

## What it costs, and how good it is

Measured on an M4 Max, `-O` (the target is optimised in debug builds too):

| Model | Triangles | Quads | Breaks | Time | Corners of 60–120° | Longest to shortest side, worst |
|---|---|---|---|---|---|---|
| Hip bone, 0.78 mm | 126,000 | 87,000 | 30 | 3–4 s | 99.6% | 3.9 |
| Hip bone, 1.55 mm | 126,000 | 22,000 | 30 | 2.5 s | 99.7% | 4.0 |
| Vertebra | 47,000 | 5,100 | 68 | 1.5 s | 99.9% | 1.9 |

At 9 mm the hip bone needed softer guides, and 11 s. Against its triangles the hip bone moved by 0.006 mm on average and 0.4 mm at most,
at 0.78 mm; at 1.55 mm by 0.02 and 1.3 mm.

- It plans the whole surface at once. An edit in one place can shift rows in another.
- A weak curve is followed in part. *Hip bone:* four fifths of its curves' length has an edge within 10° of it.
- `Quads` in a list of operations names all edges that show, a quad's length short of their corners, and puts the points onto them afterwards.
- A crisp edge that no curve names is cut across by the quads, so it gets a little rounder.
- Paper-thin places and quads longer than a feature is wide make it fail or lose the feature.

## Tests

`python3 Tools/test.py MetalGraphicsQuadsTests MetalGraphicsRenderingTests.QuadLayoutTests`: seven solids and what cannot be laid,
then a vertebra with seven limbs from a `SignedVolume`. `QUADS_OUT=<file>` writes the vertebra's two surfaces as JSON, to look at.
In the Renderer `RendererTests.HipBoneTests` lays the hip bone and compares it with its file.
