# Skies, studios and lamps with a size

What lights a scene from all sides (`StudioWorld`): the plain sky, a picture, or one that is worked out from a few
numbers. And what a lamp's size is for. In `MetalGraphicsRendering`, but for the day sky, which is
`MetalGraphicsEffects`' `DaySky`: that module is optimised in debug builds too.

```swift
var world = StudioWorld()
try world.make(.studio(StudioSky(.softboxes)))          // or .overhead, .window, .rim, or boxes of your own
try world.make(.day(DaySky(height: 20, heading: 35, haze: 3)))
world.backdrop = .init(bottom: [0.1, 0.1, 0.1], top: [0.3, 0.3, 0.3])
world.mist = .init(distance: 100, drops: 2)
```

- **A made sky is a picture like any other** (1024 x 512 points of light), so all that draws a sky picture draws it. The scene keeps the numbers (`StudioWorld.made`) and makes the
  picture again when it is opened. An image of your own in `StudioWorld.image` takes its place.
- **A studio** is a list of at most 32 soft boxes and dark cards: where each is (`yaw`, `pitch`), how large it looks (`width`, `height` in degrees), over how many degrees its edge
  fades (`soft`), round or not, colour and light. A later one lies over an earlier one. Around them is a dim room: `top`, `level`, `ground`. It is as far away as the sky, so it
  lights all of a scene alike; a box that stands close by is an area lamp.
- **A backdrop** is what a camera sees behind everything, while the sky goes on giving its light. Metal does not draw it yet.

- **Mist** (`StudioWorld.Mist`) lies over the whole scene: haze, mist or fog. `distance` says how far one can see where it is thickest, `base` up to which height that is, and `height` how fast
  it gets thinner above. `drops` is their size: light goes on almost as it came through large ones, so fog is bright around a lamp, and haze shows its beam from the side too. Only the
  path tracer on NVIDIA GPUs draws it. The `haze` of a sky by the hour is something else: it only colours the sky.

A scene without a made sky, a backdrop and mist is saved as before. With one its file has version 12.

## The day sky

`DaySky` has three numbers: how high the sun is (0 to 90 degrees), where, and how hazy it is (1 for air alone, 2 to 3 on a clear day, up to 10). `points(rows:)` is the sky, `sunlight` the
light of the sun itself, for the lamp that stands for it. The sun is not in the picture.

Light is followed through the air for 16 wavelengths from 390 to 705 nm: the sun's (Bruneton's table), scattered by air and by haze, swallowed by ozone, thrown back by the ground, once
exactly and all further times as [Hillaire](https://sebh.github.io/publications/egsr2020.pdf) does. Then it is seen as an eye does and brought to a white of 5500 K. Sun and sky come from
one sum and always fit each other. That is why it is not one of the known formulas for skies: those give the sky alone, and need a file of numbers.

Checked against what others measured:

| | |
|---|---|
| Sun and sky on level ground, against the clear day of the lighting engineers' handbook (IES) | the sun within about 6%, the sky within 2 to 14% |
| How bright each part of the sky is, against the clear sky of the CIE (ISO 15469, type 12) | within 0.35 f-stops |

512 x 256 points take 3 ms on an M4 Max.

Limits: the sun is above the horizon, there are no clouds, and seen from the ground only. Light below the horizon is that of the ground.

## Lamps with a size

`SceneLight.angle` says how wide a sun is, in degrees (the real one: 0.53), and `radius` how large a bulb or a spot is, in metres. 0, which is what an old scene has, is a point:
its shadows have no soft edge. `giveSize()` gives a lamp what a real one has. Rectangles always had their `size`. Metal still draws suns, bulbs and spots as points.

## Tests

`python3 Tools/test.py MetalGraphicsEffectsTests.DaySkyTests MetalGraphicsRenderingTests.MadeSkyTests MetalGraphicsRenderingTests.SceneTests`
