# Varnish, water and glass

How the viewport shows what has a coat or lets light through, how close that comes to a still of the path
tracer, what it costs, and where the two still differ. In `Shaders/Studio.metal`, `light()` draws the viewport
and `studioPath` a still.

## In the viewport

- **A coat** (varnish, a wet road) mirrors as much of the sky as its roughness lets it, and what lies under it
  loses that much, once on the way in and once on the way out (`portions`).
- **Glass** is looked through by the way that light takes: bent at each side, or mirrored back in, through up to
  8 sides (`GLASS_SIDES`) to the first thing that is no glass. That one is lit there and mirrors what stands
  around it. Glass needs a thickness: a pane is a flat cube, not a plane.
- **What stands in glass**, like a table that a tile has sunk into by half a millimetre, is darker than under it:
  there is no far side that sends light back, and the near side mirrors much of the thing's own light back to it.
- **Frost** spreads light where it leaves the glass. Each pixel follows 4 ways from there (`FROST_WAYS`), and the
  16 pixels of a block of four by four all follow different ones, the same in every frame, so nothing flickers.
  A pass over the finished picture (`studioBlend`) gives each of them the mean of those around it, and no pattern
  is left. Where the blur is narrower than a pixel, there is one way and no mean. What frosted glass sends back is
  spread as well (`strewn`), by one way for each pixel.
- **Reflections** go through glass too: a mirror, varnish and glass itself show what is behind glass that they
  mirror.
- **Lamps with a size** and the sun of a sky picture shine through glass (`admitted`). What a ball bends goes
  elsewhere, and it leaves a shadow.

A scene gets shaders with only what it needs (`StudioVariant` in `SceneGPU.swift`). One without coats, glass and
patterns has the same pictures as before, bit for bit.

## In a still

- Frosted glass sends light from facet to facet until it is away from them (`frosted`, after Heitz and others,
  2016). Before, light that met a second facet was dropped: more than half of it with much frost, and three
  quarters at a flat angle.
- The sides of glass are not counted with the bounces that `maxBounces` allows. After 16 of them light goes straight on.
- Glass that stands on something, or carries it, has a side in the same place. A ray looks for both of them
  (`Edge`, `touches`); it was chance before, and a dark floor under a glass cube let light in from below.

## Measured

Light in the viewport divided by light in a still, for large surfaces under an even sky, seen from above, aslant
and at a flat angle (pitch 1.4, 0.5 and 0.25). Both columns are measured against the same still, that of now:

| | Before | Now |
|---|---|---|
| Black under a coat of roughness 0.05 | 1.04, 1.03, 1.01 | 1.00, 1.01, 1.00 |
| Black under a coat of 0.3 | 1.04, 1.05, 1.32 | 1.00, 0.98, 0.99 |
| Black under a coat of 0.5 | 1.10, 1.33, 2.37 | 0.99, 1.01, 1.02 |
| Grey under a coat of 0.15 | 1.11, 1.14, 1.19 | 1.00, 1.01, 1.01 |
| Grey under a coat of 0.5 | 1.14, 1.25, 1.97 | 0.99, 1.01, 1.01 |
| A road under 0.4 mm of water | 1.04, 1.04, 1.13 | 0.99, 1.01, 1.02 |
| A clear pane | 0.04, 0.09, 0.29 | 1.01, 1.01, 1.01 |
| A clear pane, 1 m above a black floor | 0.44, 0.61, 0.85 | 1.01, 1.02, 1.01 |
| A clear pane, 1 m above a grey floor | 0.15, 0.28, 0.62 | 1.06, 1.07, 1.04 |
| A pane with frost of 0.45 | 1.01, 0.98, 0.84 | 1.01, 1.01, 1.01 |
| A pane with frost of 0.45, 1 m above a black floor | 2.09, 0.80, 0.58 | 1.06, 1.01, 1.02 |
| A pane with frost of 0.45, 1 m above a grey floor | 1.53, 0.92, 0.69 | 1.15, 1.06, 1.05 |
| A pane with frost of 0.9, 1 m above a black floor | 2.93, 1.96, 1.49 | 1.02, 1.02, 1.04 |
| A grey table in a clear tile | 0.28, 0.46, 0.79 | 0.97, 0.97, 0.99 |
| A grey table in a tile with frost of 0.45 | 2.81, 2.40, 1.69 | 0.94, 0.95, 0.95 |

Stills changed as well: one of a pane with frost of 0.9 had 0.47, 0.31 and 0.22 of the light that it has now.

What a picture of 1920 × 1080 costs, in ms of the GPU of an M4 Max:

| | Viewport, before → now | A sample of a still, before → now |
|---|---|---|
| Plain things, a sun | 0.50 → 0.50 | 2.26 → 2.12 |
| Varnished and wet things, a sun | 0.57 → 0.60 | 2.40 → 2.28 |
| The same under a sky picture | 0.56 → 0.56 | 1.91 → 1.86 |
| Five things of clear glass, a sun | 0.56 → 1.94 | 2.95 → 4.66 |
| The same with an area lamp | 1.71 → 5.19 | 3.00 → 4.89 |
| A frosted ball and pane beside varnished things, a sun | 0.89 → 3.36 | 3.19 → 5.39 |
| Four frosted panes, a sun | 1.05 → 4.53 | 3.92 → 8.52 |
| A frosted pane over the whole picture, a sun | 2.42 → 13.2 | 7.36 → 17.4 |
| The same with an area lamp | 5.74 → 18.9 | 7.06 → 17.8 |

In the Renderer at 1280 × 800, the café racer's headlamp takes 5.5 ms instead of 4.9 and the board of its materials,
with a frosted ball and tile, 7.2 instead of 5.5.

The first scene with clear glass takes 0.8 s to make its shaders ready, and the first with frosted glass 2.2 s (one
with varnish 1.6 s, which was 2.0). macOS keeps them until the shaders change.

## Limits

In the viewport:

- What lies under a thing gets all of the sky's light, as if the thing were not there. A light grey floor under a
  large pane is up to 9% too bright for it, under a frosted one up to 15%.
- Light that goes into a small frosted block by one side and out by another is missing: its sides are too dark.
- Frost makes what is right behind it softer than it is by up to two pixels, and what stands in the glass is not
  blurred at all. Far behind much frost, a thin dark thing leaves faint streaks, as 64 ways are not all there are.
- Things that are seen through frosted glass mirror the sky and not each other. What is seen through glass mirrors
  other glass as if only the sky were behind that.
- The reflection in a rough coat is one ray, mixed with the blurred sky: its edges stay sharp.
- Curved glass throws no bright spot of a lamp, only a shadow with a lighter middle.
- What is only partly glass gets no light of lamps where it is seen through other glass.
- Fires cast a full shadow through glass.

In both:

- Lamps without a size, the sun of the lights among them, cast a full shadow through glass.
- A still finds the light of a lamp with a size behind glass by chance, and that of the sun in a sky picture behind
  frosted glass: that shows as bright dots until it has very many samples. Through clear glass it aims at that sun.

## Tests

`MetalGraphicsRenderingTests.CoatAndGlassTests` compares the viewport with a still: varnish, wet roads, clear and
frosted panes over floors, what glass bends and blurs, glass on a floor and around a table, glass in a mirror, a
lamp behind a pane, and that frost neither gains nor loses light. `SkyPictureTests` has frosted glass before the
sun, `MaterialSurfaceTests` the way to measure (`SurfaceStage.light`).
