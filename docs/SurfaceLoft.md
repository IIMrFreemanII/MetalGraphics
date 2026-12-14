# Surface lofts and trimmed panels

Import `MetalGraphicsRendering`. These APIs evaluate when a Swift recipe builds. Store the resulting `Geometry` as an assembly prototype to share the mesh across animated instances.

For rational profiles, automatic G² matching, holes, intersecting panels, rolling fillets and wall validation, see [Surface construction](SurfaceConstruction.md).

## Build an open-ended shell

This example builds two elliptical rims, a broader center and an asymmetric crest. All lengths are in model units.

```swift
let loft = try SurfaceLoft {
  try SurfaceProfile.ellipse(center: [0, 0, 0], radii: [0.8, 1])
  try SurfaceProfile.ellipse(center: [0, 0.6, 0], radii: [1, 0.9])
  try SurfaceProfile.ellipse(center: [0, 1, 0], radii: [0.8, 0.9])
  SurfaceRail(u: 0.1, offsets: [.zero, [0.05, 0, 0], .zero])
}
let geometry = try loft.panel.adaptiveShell(
  12, 3, tolerance: 0.01, wrapped: true, thickness: 0.04,
  gap: 0.003, radius: { _, v in 0.004 + v * 0.003 })
```

The inner and outer faces meet at the two rounded rims. The result is a closed mesh with a through-hole. Use `geometry.surface?.halfEdges()` to check for unpaired edges and `SurfaceIndex` to test self-intersections.

## Shape the guides

- `SurfaceProfile.bSpline(cage)` takes at least three 3D control points. A periodic cubic B-spline gives continuous position, tangent and second derivative around the loop. The cage controls the curve indirectly.
- `SurfaceProfile.bezier(points)` expects one start anchor, outgoing handle and next incoming handle per span. The final span ends at the first anchor. Align handles deliberately at joins. Creases are possible.
- `SurfaceProfile.ellipse(center:radii:segments:)` constructs a cubic approximation in XZ. Front is +Z at `u = 0`, right is +X at `u = 0.25`. The default 16 spans interpolate both axes.
- Orient every profile in the same direction and place landmarks at matching fractions of a turn. Profiles may use different span counts. The loft splits cubics at the union of their parameter boundaries before interpolating their controls longitudinally.
- Each `SurfaceRail` adds one displacement per station in the profile coordinate frame. A single rail falls to zero on the far side. Neighboring rails interpolate periodically with a quintic ease. Supply a zero-offset rail to pin a silhouette. Fractions 0 and 1 coincide and duplicate rail angles are rejected.
- The builder accepts expressions, loops and conditionals. For arrays use `SurfaceLoft(profiles:knots:rails:)`. Optional strictly increasing knots set the longitudinal spline parameter. A common chord-length sequence is useful for unequally spaced profiles.

`loft.point(u, station)` uses fractional station indices. `loft.panel` maps the first and last stations to v = 0 and 1. For smooth derivatives use the original knot parameter. With uneven knots, station indices change parameter speed at the joins.

## Check continuity

`loft.jet(u, knot: t)` returns position and the first two derivatives along the loft. `loft.sectionJet(u, knot: t)` differentiates around the profile in turns. For a curvature comb, draw a segment from `jet.position` to `jet.position + k * scale` when `jet.curvatureVector` returns a value `k`. The vector has units of inverse length and is undefined at zero speed. The display scale has units of length squared.

`SurfacePanel.blend(from:to:)` makes a quintic bridge between two boundaries. Both closures receive u and return a `SurfaceJet`. Express derivatives with respect to the bridge's v, directed from the first boundary toward the second. For a linear reparameterization with slope s, multiply the first derivative by s and the second by s². Matching all three quantities yields C² continuity, which implies G² for regular surfaces. Sharp Bézier joins, cut lines, mesh normals and separate fillets require their own checks.

## Fit secondary parts

- `panel.offset(distance, step:)` follows the unit normal du × dv. `panel.displaced(step:by:)` takes a signed distance function for a recess or raised insert. Step sizes are in source parameter units. Provide an evaluator that wraps or clamps near the trim because finite differences sample across it.
- `panel.between(_:_:)` joins two trim curves. `panel.trimmed(bottom:top:left:right:)` maps four UV boundaries with Coons interpolation. Horizontal curves both run left to right. Vertical curves both run bottom to top. Match corners within 10⁻⁶ in UV and avoid folded mappings. Split complex regions into regular patches.
- `panel.sampling(_:_:tolerance:maxDepth:trim:)` exposes the nonuniform grid, `measuredError` and `reachedTolerance`. Refinement splits whole grid lines, so adjoining triangles share every edge. The stopping test samples trimmed edge and diagonal midpoint deviations from linear chords. Small features between samples can be missed. Seed enough rows and columns for the shortest repeating detail.
- `adaptiveShell` uses this grid up to the refinement budget. It accepts the same trim, gap, thickness and variable radius controls as `shell`. Tolerance applies to the sampled design surface. The separate `segments` parameter controls the rim. For a strict tolerance check `reachedTolerance` before accepting a shell.
- Keep each rim radius below half the wall thickness and leave enough room in the first grid interval for the bevel and half-gap. Excessive refinement at a rim can cause a fold. When two parts require matching seams, use a shared parameter sequence for the common edge.

Assembly validation and the live assembly editor share `AssemblyDefinition.maximumSourceBytes` (128 KiB of UTF-8). Stored assembly recipes contain the baked geometry and never evaluate Swift during decoding.

