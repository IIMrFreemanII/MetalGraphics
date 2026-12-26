# Shapes that move a mesh

`RigOperator.shape` moves the points of one part of an assembly as far as its controls say: a smile, a lid that closes, a cheek that
fills. Each shape is data of the surface's own points, made by the recipe that makes the surface, so both stay together when the form
changes. Use it where no bones are, or where bones would pull the skin the wrong way; the Renderer's bust moves its whole face with it
(`docs/Concepts/Head/BaseMesh/Face` there).

```swift
var face = try SurfaceModel(surface)
try face.set(AttributeKey<PointDomain, SIMD3<Float>>("smile"), ways)     // how far each point goes at 1, in metres
try face.set(AttributeKey<PointDomain, Float>("blink"), shares)          // how much of a turn each point takes

Assembly("Face") {
  RigControl("Smile Left", 0, in: -1...1)
  RigControl("Blink Left", 0, in: 0...1)
  RigControl("Stretch Left", 0, in: 0...1)
  Prototype("skin", try face.geometry())
  Joint("Head")
  Part("Skin", .mesh("skin"), on: "Head", material: "Skin")
  RigOperator.shape("smile", of: "Skin", by: [Drive("Smile Left")],
    times: [Drive("Stretch Left", gain: -0.4, offset: 1)],               // the less, the more the mouth is stretched already
    within: 0...1, side: ShapeSide([1, 0, 0], blend: 0.012))             // the left half, passing into the right one
  RigOperator.shape("blink", of: "Skin", by: [Drive("Blink Left")],
    about: ShapeTurn(eye, axis: [1, 0, 0]), side: ShapeSide([1, 0, 0]))  // on the ball and not through it
}
```

- **How far**: the sum of the drives in `by`, times every drive in `times`, kept `within` its limits. One shape may be asked for more than
  once, with other drives and sides.
- **Vectors or a turn**: without `about` the points go along the vectors. With it each takes its share of a turn of so many degrees round
  a line: lids on an eyeball, a jaw on its hinge. Half of a turn is on the arc, where half of a vector would cut it short.
- **Order**: shapes work in the recipe's order, each from where the ones before it left the points. Put the jaw last, and lips that smile
  open with it.
- **Halves**: `ShapeSide` gives a control one half of symmetric data. Both halves always come to a whole, across `blend` metres.
- Numbers and vectors survive `subdivide`, so give them to the base mesh.

The part needs a `.mesh` with a surface of its own, without copies, and cannot be a skin over joints as well. Missing data, a wrong count
or a drive out of range is an error when the recipe is read.

## Relief on what bends

Relief (`MaterialRelief`) is cut once, on the surface at rest. When the surface bends, by shapes, by joints or by a baked motion, the
cut points go along: pores, creases and brows stretch and turn with the skin and keep their own shadows. The figures of a crowd share
one rest and show relief as bumps.

## Materials that follow controls

`RigOperator.look` sets a number of a part's material as far as controls say: a wrinkle that comes with a frown, a blush, a lamp that warms
up. The number is a `driven` node of the material's graph, found by its name.

```swift
var g = SurfaceWriter()
let frown = g.times(g.image(lines), g.driven("Frown Left"))              // 0 where nothing sets it, within 0...1
look.graph = g.graph(["height": g.minus(pores, g.times(frown, g.number(0.001)))])

RigOperator.look("Frown Left", of: "Skin", by: [Drive("Brow Lower Left", gain: 1.7)], within: 0...1)
```

- **How far**: as for a shape, the drives in `by` summed, times those in `times`, kept `within`. A node has limits of its own too
  (`driven(_:_:within:)`).
- **Several in one picture**: `along(_:_:)` is a dot product. The picture times itself or as it is, along a vector of three driven numbers,
  takes a kind of wrinkle from each channel for one look at the picture.
- **Relief** counts a driven number with all it can become. Its depth and the way it was cut stay as they are while a control moves; the cut
  points only go to other heights. So give a driven number the narrowest limits it needs.
- A material that has no node of that name stays as it is: a rig can be made before its material, and dressed in another one.
- Two parts of one material can be driven apart: each has its own numbers. A scene with such a material is saved as version 8.

## What it costs

Nothing while nothing moves: the same amounts give the same motion, and neither the points nor the relief are worked out again. When a
control moves, per frame:

| | Cost |
|---|---|
| `ShapeBlend.pose`, on the CPU | 1.0 ms for 32,400 points of which half move (M-series, optimised). It grows with the points a shape reaches, not with those of the part |
| Memory | One block of 64 bytes for each point, handed on as the part's `VertexMotion`; the rest is kept in a `ShapeBlend.Room` |
| A material's driven numbers | Its program is worked out again and written over the old one: 0.8 ms for a graph of 73 nodes with 13 driven ones, in a debug build. Nothing is allocated on the GPU, no other material is touched |
| Relief | Three passes on the GPU over its patches (zone `relief`) instead of cutting it again, and a refit of the ray tracing structure |

`MetalGraphicsGeometry` is optimised in debug builds too, so a debug app moves as quickly.

## Making good shapes

Measure them; a face that looks right at rest hides a lot.

- Tell the points that matter (each ring of a lip or lid) where they go, and let the skin around take the smoothest field through them.
  Pin what is stiff, chin and nose, all the way round: a field without a pin there overshoots.
- For each triangle compare its sides with those at rest: more than about 2.5 times as long looks like rubber, less than a third like a
  crease. A normal that turns against its neighbour is a fold.
- Try strong poses together, not one by one. Where two shapes ask for the same skin, let one give way with `times`.

## Tests

`python3 Tools/test.py MetalGraphicsGeometryTests.ShapeBlendTests MetalGraphicsRenderingTests.AssemblyShapeTests MetalGraphicsRenderingTests.DrivenMaterialTests MetalGraphicsRenderingTests.ReliefTests`,
and in the Renderer `RendererTests.FaceRigTests`.
