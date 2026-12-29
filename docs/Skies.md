# Skies, studios and lamps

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

## A photograph

`StudioWorld.photo` is a photograph that things are laid over. The camera sees it behind everything, as high as the picture and in its middle. `ScenePhoto` also says how it was taken, as far as that is known: the focal length for
35 mm film, which way the camera looked and where the sun stood, but not when or where. For a film it names the file, and `Film.picture(at:)` says which of its pictures there is when.

`ScenePhoto.marks` is what somebody marked in it to find where its camera stood: edges that run side by side in reality, along the ground (`x`, `z`) or upright (`up`), a `horizon`, a `length` in metres and the place
that is the scene's `origin`. The library keeps the marks. Finding the camera is the app's work.

An object with `standsIn` is there for a thing that the photograph shows, such as a road, a wall or a parked car. The camera sees the photograph in its place, with the shadows, the reflections and the light of all else on it. Mirrors
see it look like the photograph too. Parts and copies stand in with what they belong to. How dark shadows on it are depends on its material, so that should be like the real thing's.

Metal does not draw this yet: it shows the sky, and what stands in as a thing like all others. A scene that has a photograph or something that stands in has version 16.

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

## Lamps of all kinds

```swift
// A headlamp on a part of a car. Its place and direction are in the space of that part.
var lamp = SceneLight(kind: .spot, name: "Headlamp", direction: [0, 0, 1], position: [0, 0, 0.5], intensity: 40)
lamp.profile = LampBeam(.lowBeam)
lamp.mount = LampMount(car.id, part: "headlamp")
lamp.temperature = 4300
scene.lights.append(lamp)
```

- **Kinds.** Beside suns, bulbs, spots and rectangles (`area`) there are `disc`, an ellipse of `size`, and `tube`, `length` long and round, with `radius`. `direction` is where a disc shines, and for a tube it runs along the tube.
- **Colour.** `temperature` is in kelvin (1000 to 12000): the colour of a glowing body or of daylight, as bright as white. `color` is then a filter over it.
- **Beams.** `profile` is how a spot shares its light among directions: one of ours by name (`LampBeam.Kind`: `downlight`, `pinSpot`, `flood`, `wallWasher`, `street`, `lowBeam`, `highBeam`, `shade`) or a maker's IES file
  (`LampBeam(ies:name:)`). Only the shape counts: the brightest direction gives `intensity`, and `spotAngle` does not count. In the lamp's own frame x is its left, y up and z where it shines. The angles of a type C file count
  away from that axis, and round it from the lamp's left (0) towards its top (90). Files of types A and B are turned into the same.
- **Pictures.** `picture` is a slide before a spot, over all of its cone, or what an area or a disc shows. White lets all light through.
- **Edges.** A spot without a `profile` fades from the edge of its cone inwards, over `softness` of it: 0.2 (`usualSoftness`) when it is nil, 0 for an edge that ends at once. `cone` has the cosines of both ends. A scene with a
  `softness` is saved with version 19. The cone goes out from the middle of the lamp, however large its `radius` is: others blur the rim by the size of the lamp.
- **Shaping.** `doors` (`BarnDoors`) are four leaves that cut the beam of any lamp but a sun. `spread` (1 to 180 degrees) narrows an area or a disc, as a grid does. `roll` turns a lamp round its direction, clockwise seen from behind.
- **On things.** `mount` (`LampMount`) puts a lamp on an object or on a part of an assembly. It goes with that, and there is one more for each copy of it. A part has its `size` in its space, so a position on it is scaled
  by that. `lampPlaces()` says where every lamp stands in a posed scene, and `seated(_:on:)` gives a lamp's numbers for taking it on or off a thing without moving it.
- **Who is lit and seen.** `lights` says which objects a lamp shines on, `shadows` which of them throw shadows in its light (`ObjectSet`: `only` or `except`). A scene has at most four different sets of shadows.
  `SceneObject.seen` (`ObjectSeen`) says whether the camera and mirrors see an object, and whether it throws a shadow.
- **Layers.** Lamps with the same `layer` share one when a picture is taken apart into its lights.
- **How many.** A scene keeps 256 lamps (`RenderScene.maxLights`), 16,384 with those on copies (`RenderScene.mostLamps`).
- **Metal** draws eight (`drawnLights(around:)`): of more, the suns and then those that give most to what the camera looks at. It folds `temperature` into the colour, draws a disc as a rectangle that is as large, a tube as a point,
  and a spot with a `profile` as a plain spot as wide as the beam reaches, or as a point. It leaves out `picture`, `doors`, `spread`, `roll`, `lights`, `shadows` and `seen`. The path tracer on NVIDIA GPUs draws all the lamps.

A scene that has more than eight lamps, or uses any of this, is saved with version 14. Others are saved as before.

## Tests

`python3 Tools/test.py MetalGraphicsEffectsTests.DaySkyTests MetalGraphicsRenderingTests.MadeSkyTests MetalGraphicsRenderingTests.SceneTests MetalGraphicsRenderingTests.LampBeamTests MetalGraphicsRenderingTests.SceneLampsTests MetalGraphicsRenderingTests.SceneLightingGPUTests`
