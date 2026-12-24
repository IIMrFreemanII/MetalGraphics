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
- `RenderScene.hair` lives only while the app runs; a scene file does not hold it. At most 16 at once.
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

## In the ray tracer

- Curves lie in instances with the mask `0x02`, and everything else in `0x01`. A ray that must not meet hair
  (light under skin, edge wear, the selection outline) asks for `SOLID`.
- A scene without hair uses the shaders it used before, and its pictures are the same bit for bit. The
  variant with hair is compiled when the first hair is shown.
- A ray that leaves a hair starts where the hair ends, by its thickness there, not at the 0.2 mm of a surface.
- Hairs have a limit of bounces of their own, 32. Light hair is made of the light that passes from hair to hair.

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

## Tests

`MetalGraphicsHairTests` (`HairFibreTests` against a port of pbrt's code, `HairStrandsTests`) and
`MetalGraphicsRenderingTests.HairTracingTests` (where rays meet a hair, that white hair in even light
vanishes, two balls of hair).
