# Surface construction

These Swift tools extend the [loft and shell API](SurfaceLoft.md) in `MetalGraphicsRendering`. They run when a recipe builds and return a panel or a mesh. A panel can keep its evaluator while the model is under construction. Bake a `Geometry` into a prototype for animation and persistence.

## Rational profiles and surfaces

A quadratic rational curve with the middle weight √½ describes an exact quarter circle. Repeating that row above it gives a quarter cylinder.

```swift
typealias P = SIMD3<Float>
let cage: [P] = [[1,0,0], [1,1,0], [0,1,0]]
let weights: [Float] = [1, sqrt(0.5), 1]
let arc = try NURBSCurve(cage, degree: 2, weights: weights)
let a = arc.point(0.5)
let cylinder = try NURBSSurface(
  [cage, cage.map { $0 + P(0,0,2) }],
  degreeU: 2, degreeV: 1, weights: [weights, weights])
let part = try cylinder.panel.validatedShell(
  24, 4, thickness: 0.025, minimumThickness: 0.024)
```

Every row runs along U. V traverses the rows. The evaluator uses only nonzero basis functions and divides the homogeneous position by its weight after evaluating both axes. Omitted weights are 1. Every supplied weight must be finite and positive. Degrees run from 1 through 32 and must be smaller than the corresponding control count.

Use `knots:` for a curve and `knotsU:`, `knotsV:` for a surface. Omit them for open uniform spacing. A complete knot vector has control count + degree + 1 entries in nondecreasing order. Interior multiplicity cannot exceed the degree. The first and last active spans must have positive width. Parameters from 0 through 1 map to the active knot interval. Finite parameters outside it clamp to the corresponding end. Multiple interior knots can introduce creases.

## Automatic curvature matching and shared topology

```swift
let first = SurfacePanel { u, v in SIMD3<Float>(u,v-1,(v-1)*(v-1)) }
let next = SurfacePanel { u, v in SIMD3<Float>(u,v,-0.15*v) }
let matched = try next.matchedG2(after: first, width: 0.2)
let strip = try first.joinedMesh(
  to: matched, columns: 4, rows: 3, tolerance: 0.002, maxDepth: 5)
```

Use the first patch's V = 1 edge and the following patch's V = 0 edge. Orient U the same way along both edges. A patch with differently oriented parameters can be reindexed with a closure such as `SurfacePanel { u,v in source.point(v,1-u) }`.

`matchedG2` replaces a band of the following patch. If the previous patch is F, a continuation at distance d from the join uses the values F(u,1−d), F(u,1−2d), F(u,1−3d) with coefficients 6, −8, 3. Those coefficients have zeroth, first and second signed moments equal to one. This continues the position and first two derivatives, including mixed derivatives. A quintic fade reaches the original target at the far edge with zero first and second weight derivatives. A regular C² pair therefore meets with G² continuity. Set `speed` to scale the incoming parameter speed. Keep 3 × width × speed ≤ 1 so all samples lie on the previous panel. Verify that the new patch stays regular near sharp turns. An extreme mismatch can fold it.

`joinedMesh` uses a common adaptive grid on the combined patches. The seam appears exactly once as a row of shared vertex IDs. The method rejects excessive sampled error and mismatched seam positions. The default seam tolerance is 10⁻⁶ model units. The result has open exterior edges. This controls the sampled chord error and seam topology. It cannot prove a bound on unsampled high-frequency variations. Supply a sufficiently fine starting grid.

## Contours, holes and wall checks

```swift
typealias UV = SIMD2<Float>
let sheet = SurfacePanel { u,v in SIMD3<Float>(u,v,0.08*u*u) }
let border: [UV] = [[0,0],[1,0],[1,1],[0,1]]
let hole = (0..<48).map { i -> UV in
  let angle = 2 * Float.pi * Float(i) / 48
  return UV(0.5,0.5) + UV(cos(angle),sin(angle)) * 0.21
}
let housing = try sheet.trimmedMesh(
  outer: border, holes: [hole], refinement: 1,
  thickness: 0.01, minimumThickness: 0.009)
```

Pass one simple outer UV polygon with optional disjoint simple holes inside it. Either winding is accepted. A repeated closing vertex is optional. The mesh follows the panel’s du × dv orientation. The decomposition splits vertical slabs, welds their shared segments and flips interior diagonals to improve triangle quality before mapping into 3D. To avoid creating needles from roundoff, U cuts within eight times Float machine epsilon relative to the chart width are grouped. Input vertices are restored before refinement. Each refinement step splits all triangles into four. Supply enough boundary points to resolve curved contours. The mesh preserves the input's polygonal approximation of the boundary.

The implementation limits the input to 4,096 contour points, 512 holes and 500,000 triangles before closing the shell. It rejects crossing, nested or touching loops. Precision-limited features may be rejected. Thickness zero gives an open mesh. Positive thickness offsets along averaged vertex normals and closes the outside rim and each hole.

Many holes need neither a rounded grid nor a turn: points closer than rounding are merged, so they leave no slivers. A contour's own points decide how closely the sheet follows a curved panel. Add points or a `refinement` step where a domed panel is reported as folded. The wall check compares every nearby pair of faces and takes most of the time on large plates. Pass `checksWalls: false` for a plate whose shape is known to be good.

Both `validatedShell` and a positive-thickness `trimmedMesh` test the generated mesh. The tests cover edge pairing, collapsed triangles, reversed offset edges, folded faces, contact between nonadjacent triangles and minimum distance between the two main skins. The minimum defaults to 80% of the requested offset. The narrow rolled lips participate in contact checks but have no skin-to-skin thickness requirement. The kernel reuses the editable surface BVH and checks vertex projections, face crossings and edge pairs in double precision. Faces sharing a vertex are excluded from the pair test. This optional build-time validation checks tessellated geometry and reports errors instead of changing the design to hide a fold.

## Shells with rounded edges

```swift
typealias UV = SIMD2<Float>
// A barrel, u around it and v up it, both in metres.
let body = SurfacePanel { u, v in
  let r = 0.16 + 0.03 * sin(v * 5)
  return SIMD3<Float>(r * sin(u / 0.16), v, r * cos(u / 0.16))
}
let border: [UV] = [[-0.2, 0.05], [0.2, 0.05], [0.2, 0.4], [-0.2, 0.4]]
let opening = (0..<48).map { i -> UV in
  let angle = 2 * Float.pi * Float(i) / 48
  return UV(0.02, 0.22) + UV(cos(angle), sin(angle)) * 0.05
}
let plate = try body.trimmedShell(
  outer: border, holes: [opening], thickness: 0.0065, radius: 0.003, gap: 0.0012,
  spacing: 0.006, rounding: 0.012)
let washer = try Geometry.turned(
  [[0.01, 0], [0.02, 0], [0.02, 0.004], [0.01, 0.004]], rounding: 0.001, axis: [0, 0, 1])
```

`trimmedShell` cuts one closed plate out of a curved body: a free outline, openings, an even wall and edges rounded all the way round. Use it for body panels, covers and caps; `trimmedMesh` suits thin sheets whose edges nobody looks at, and keeps every contour point where you put it. The middle of the plate is a regular grid of the surface, so its reflections run smoothly however the outline turns.

- **`gap`** pulls the outer outline in by half its width. Two plates cut with the same outline from the same body leave a real seam of that width. Openings keep their size. `seam` narrows it by the place on the outline: a hairline to one neighbour, room to move beside another. Both plates at a seam give it the same width there.
- **A slit**, an opening narrower than its two rounded edges, draws a fine line that may end anywhere on the plate. Give it round ends.
- **`radius`** rounds both sides of the wall, up to half the thickness. `edge` gives another radius by the place on the outline, so that a fine seam can run into a thick rim. It changes by at most half of the way along the outline. It never goes below a twentieth of the thickness, so an edge that is sharp in places keeps a hair of roundness there.
- **`rounding`** is how far before a corner of the outline it starts to turn. Left out, corners get just enough for their edge. `outline(_:spacing:rounding:)` returns the same rounded outline, for whatever has to follow the plate's edge.
- **`spacing`** is the size of the triangles. The panel is also sampled about one `spacing` outside the outline, so its surface has to go on there.
- **`flipped`** puts the outside on the other side of the surface.

An outline that turns tighter than its edge, or a body that bends tighter than the wall, throws `SurfaceConstructionError.tight(at:)` with the place in model units. So does a corner that would leave triangles too thin to draw. A larger `rounding` or a smaller `spacing` helps with both. Faces far apart along the plate are not tested for contact: use `SurfaceIndex.crossings` for that.

`Geometry.turned` makes rings, bearings and shafts: an outline of (distance from the axis, place along it) turned around `axis`. An outline that starts and ends on the axis makes a solid, any other a ring. `rounding` rounds its corners as far as their sides allow.

## Soft shapes on a body

```swift
let body = side.shaped(step: 0.004) {
  $0.union(knuckle, .smooth(0.02))
    .subtract(thumb.swept(through: poses).offset(0.001), .smooth(0.008))
}
```

`SurfacePanel.shaped` moves a panel to the surface of a `SignedVolume` built on it: swellings, saddles, grooves, room for a part that moves. The panel arrives in the closure as a volume, solid behind it. The result is a panel with the same parameters, so outlines and openings drawn on the original still fit.

- **Shape the whole body, then cut.** Plates cut with `trimmedShell` from the same shaped panel keep their seam wherever a shape crosses it. A plate cut from the plain panel beside one cut from the shaped panel does not.
- **Points move along the panel's normal only.** There are no overhangs. Keep a join at least as wide as the shape is high.
- **The inner wall follows too.** A groove that turns tighter than the wall is refused. Draw fine lines as slits.
- **`step`** is the length to measure the panel's direction over, about the plates' `spacing`. `flipped` puts the outside on the other side of du × dv, as in `trimmedShell`.
- Where the normal does not meet the shape, the panel's point is not a number, and `trimmedShell` throws.

A volume is joined with `union`, `subtract` and `intersect` and a `SignedVolume.Join`:

| Join | Shape |
|---|---|
| `.sharp` | A crisp edge |
| `.smooth(size)` | Soft, and its curvature starts from nothing, so reflections run on evenly. It fills a corner by up to 3/16 of its size, and clears a cut by as much |
| `.round(radius)` | A quarter circle |
| `.chamfer(size)` | A flat cut across the corner |

The size is how far from the crossing the join begins on each surface, measured at a right angle. The older `union(_:blend:)` reaches as far as `.smooth`, but its curvature jumps where it begins.

`offset` grows or shrinks a volume and `shell` leaves a wall inside its surface. `tube` is a round bar along a line. `swept(through:)` is all the space a part takes in the given poses; it covers nothing between two of them, so space them closer than the room to keep. After a join the distances are a lower bound in places, and an `offset` there moves the surface a little more or less than asked. `remesh` turns any volume into a mesh, which is only as fine as its grid.

## Transverse intersections and rolling fillets

```swift
let base = SurfacePanel { u,v in SIMD3<Float>(u,v,0) }
let wall = SurfacePanel { u,v in SIMD3<Float>(u,0.5,v-0.5) }
let curves = try base.intersectionCurves(
  with: wall, resolution: 16, tolerance: 1e-5)
if let path = curves.first {
  let blend = try base.rollingFillet(to: wall, path: path) { t in
    0.04 + 0.01*t
  }
  let center = blend.centers[0]
  let firstTrim = blend.firstUV
  let secondTrim = blend.secondUV
  let midArc = blend.panel.point(0.5,0.5)
  print(center, firstTrim.count, secondTrim.count, midArc)
}
```

`intersectionCurves` returns chains of `SurfaceContact` values. Each point includes a position and the two input UV coordinates. Cycles repeat their first point. A BVH finds candidate triangle pairs on a regular grid, then a damped solver refines the two UVs against the original evaluators. A spatial hash welds coincident cuts. `resolution` controls discovery, and `tolerance` controls refinement and welding in model units. Keep it smaller than the narrowest gap of interest. A narrow loop between grid samples can be missed. Tangency, coincident sheets and branching intersections are outside the transverse solver's domain. Do not interpret an empty trace as a collision certificate.

`rollingFillet` solves the intersection of two signed normal offsets at each path station. Positive offsets point along du × dv. Use `reverseFirst` or `reverseSecond` to choose the quadrant. The radius closure receives normalized distance along the input trace. Centers advance along U. V follows the circular arc between contacts on the sphere. Variable radii can produce small circles on the spheres. A closed trace requires matching endpoint radii. Both the solver and the blend require regular input surfaces, nonzero radii and room for the offsets inside the unit domains.

Use `firstUV` and `secondUV` to trim the supporting patches. The method supplies the blend and both paths. The author chooses which side of each support to retain. Offset normals use finite differences. Contacts are solved at the returned stations and interpolated between them, so sample densely for changing curvature or fast radius variation.

The solver tries other starting points itself when the first one fails.

`blend.joined(columns:rows:to:)` stitches a fillet that runs all the way round to both supports and returns a `JoinedFillet`: one `PolygonSurface` with shared points and normals across the joins, and the vertex indices of the rims left open (`firstRims`, `secondRim`), to be capped or built on. The outside is the du × dv side of the first surface.

## Hard edges

`SurfaceModel.geometry(creaseAngle: 30)` gives faces that meet at more than 30 degrees their own points, so a plate's rim stays crisp. Without it normals are averaged as before. `creased(_:)` returns the model itself with those points split.

## Checks

From MetalGraphics, run `python3 Tools/test.py MetalGraphicsRenderingTests.SurfaceConstructionTests MetalGraphicsRenderingTests.TrimmedShellTests MetalGraphicsRenderingTests.VolumeJoinTests`. The tests cover exact rational arcs, malformed inputs, seam derivatives, shared adaptive topology, curved circular openings, a genus-two shell, offset failure, closed and open intersections, and variable rolling radii. For rounded shells they cover openings and notches, edge roundness, the width of a seam, an even wall, refused corners with their place, and turned parts. For soft shapes they cover each join's size and curvature, a seam across a swelling, the room left by a sweep, and refused places.
