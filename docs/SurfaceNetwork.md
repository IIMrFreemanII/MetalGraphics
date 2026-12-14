# Surface networks and GPU mesh generation

Use `SurfaceNetwork` for regularly connected parametric panels, and `SurfaceMesher` for batched builds from sampled controls. Both are construction tools. The generated `Geometry` and the flat array results are transferable between worker threads. The original `SurfacePanel` closures stay on their authoring thread.

## Orient and blend adjoining panels

```swift
import MetalGraphicsRendering

let a = SurfacePanel { u, v in [u, v, 0] }
let b = SurfacePanel { u, v in [1 + v, 1 - u, 0.005 + 0.01 * v] }
let c = SurfacePanel { u, v in [u, 1 + v, 0.002] }
let d = SurfacePanel { u, v in [1 + u, 1 + v, 0.003] }
let atlas = try SurfaceNetwork.oriented([[a, b], [c, d]], maximumGap: 0.02)
let original = try atlas.audit(blended: false)
let smooth = try atlas.audit()
let shell = try atlas.repairedShell(
  32, 32, thickness: 0.01, minimumThickness: 0.008, radius: 0.001)
let part = shell.geometry
```

Supply a rectangular array of patches. Increasing the column index steps along +U. Increasing the row index steps along +V. The first patch sets the direction of both axes. `oriented` tests each rotation and reflection against the edges of the already oriented left and preceding-row neighbours, keeping the unique lowest sum of squared distances. It fails if no permutation meets the supplied pointwise gap limit or the best match is ambiguous. This is a local decision with caller-specified adjacency. Increase `samples` to test more positions per edge. If parameters are already oriented, use `try SurfaceNetwork(patches: [[a,b],[c,d]])` with a correctly oriented b.

The network's `panel` runs from 0 through 1 on each axis. A band reaches `width` into each tile on either side of an interior seam. The default is 0.18 of one tile. Permitted values run from 0.01 through 0.30. Inside a seam band each panel continues past its boundary using the reflected samples at −d, −2d and −3d, weighted by 6, −8 and 3. Their constant, first and second moments match evaluation at d. A quintic smoothstep interpolates between the two continuations. It has zero first and second derivatives at both edges of the band. The tensor product of these operations blends all four incident patches at an interior corner without choosing a preferred blending direction. In the middle of the corner each tile contributes one quarter of its corner point. Away from the bands, the original analytic evaluators are unchanged.

For C² input the continuation preserves derivatives through order two, so regular joins are G². This requires nondegenerate parameterizations. Large offsets can fold a panel, especially in narrow bands. The procedure assumes four-way interior junctions, a common parameter range, and shared edge correspondence. It cannot infer a missing panel or a T junction. Arbitrary topology and tangencies may still require manually authored trims. See [Surface construction](SurfaceConstruction.md) for hole trimming, transverse intersections and variable-radius fillets.

`audit(samples:blended:)` reports peak sampled seam distance, tangent and normal angles in degrees, and the magnitude of the change in the curvature vector of crossing sections, in inverse model units. It estimates each side independently with one-sided derivative stencils, including both ends of every seam. Floating-point noise and stencil spacing affect these estimates. They diagnose local continuity and do not prove global injectivity or detect every unsampled feature.

`repairedShell` limits the edge radius to 48% of the wall and attempts the requested thickness first. Failed attempts halve the radius, then try a sharp rim. If necessary, the next thickness retains 65%, 30% or 10% of the allowance above the minimum. The first passing mesh, actual radius, wall, gap and attempt count are returned. Every candidate is checked for closure, folds, self-contact and minimum skin separation by `validatedShell`. The checks apply to the tessellated wall. The algorithm preserves the original gap and minimum, and throws when no tested candidate works. A rolled lip has the same thickness exclusion as `validatedShell`.

To edit regions of an existing unit-domain patch, use `try SurfaceNetwork.split(source, columns: 2, rows: 2)`, then `try network.replacing(column: 1, row: 0, with: edited)`. The replacement receives local coordinates from 0 through 1.

## Bake a batch of control grids

```swift
let sampled = try SurfaceCage(panel: atlas.panel, columns: 17, rows: 17)
let plate = try SurfaceCage(panel: a, columns: 5, rows: 4)
let bake = try SurfaceMesher.generate([sampled, plate], subdivisions: 4)
let patch = bake.meshes[0]
let polygons = patch.geometry
let closed = try patch.validatedShell(thickness: 0.01, minimumThickness: 0.008)
```

Alternatively supply row-major positions to `SurfaceCage(positions:columns:rows:wrapped:)`. Columns and rows count control points. A periodic ring omits its repeated end. Subdivision 1 preserves the supplied grid. A factor s produces `(columns - 1) * s + 1` points per open row and `columns * s` per wrapped row. Every original knot is interpolated exactly. Subdivision accepts 1 through 16 with at most 4,096 cages and one million generated vertices per submission.

Each axis uses quintic Hermite interpolation with centered first and second differences at the nodes and extrapolated linear ghost samples on open boundaries. The two adjacent segments share the same endpoint values, slopes and accelerations. The sampled approximation between controls may differ from the input analytic patch. Increase the cage sampling density to reduce approximation error. The GPU evaluates the two basis tables, differentiates the result, and writes positions, normals and local triangle indices for all grids in one command. Normal orientation follows du × dv. `positions`, `normals` and `indices` remain flat arrays until explicitly converted to polygons.

The synchronous call is intended for a construction worker. It reports `backend` as `metal` or `cpu`. The Metal queue, compiled pipeline and high-water buffers are shared and locked across submissions. The CPU uses the same interpolation basis if Metal is unavailable or its command fails. Set `accelerated: false` for an independent CPU result. Both paths check finite positions, normal lengths, indices and nondegenerate faces. Use the validated shell for offset and contact checks. Neither path schedules idle rendering, invalidation or a per-frame task. Build cost grows with output vertex and triangle counts, with a logarithmic GPU search across the batch's vertex ranges.

## Measurement

An optimized Swift microbenchmark on Apple M4 Max generated five wrapped 32 × 9 cages in one batch. The controls used `[r * cos(t), 0.60 * v, r * sin(t)]` at uniformly spaced angles, with `r = 0.12 + 0.07 * v + 0.002 * cageIndex`. Each case warmed up for ten iterations, then timed 100 synchronous calls including table generation, readback and validation. Control sampling, polygon conversion, shell building and viewport rendering are outside these timings.

| Subdivision | Vertices | Triangles | Metal median / p95 | CPU median / p95 |
| --- | ---: | ---: | ---: | ---: |
| 2 | 5,440 | 10,240 | 0.223 / 0.250 ms | 0.171 / 0.174 ms |
| 8 | 83,200 | 163,840 | 0.721 / 0.754 ms | 1.980 / 2.018 ms |

Small jobs may take less time on the CPU. Run `swift test --filter SurfaceNetworkTests` for the orientation, corner, shell, periodic interpolation and CPU–Metal comparisons.
