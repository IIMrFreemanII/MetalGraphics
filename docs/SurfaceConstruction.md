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

From MetalGraphics, run `swift test --filter SurfaceConstructionTests`. The tests cover exact rational arcs, malformed inputs, seam derivatives, shared adaptive topology, curved circular openings, a genus-two shell, offset failure, closed and open intersections, and variable rolling radii.
