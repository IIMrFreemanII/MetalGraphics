# Surfaces with layers

What a surface can have besides colour, shine, varnish and cloth, after [OpenPBR](https://academysoftwarefoundation.github.io/OpenPBR/): varnish with a colour, flakes, thin films,
a second shine, clay, what is in its glass, and holes. `SurfaceLayers` in `MetalGraphicsRendering` holds them. **Only the path tracer on NVIDIA GPUs draws them so far: Metal leaves them out.**

```swift
var finish = SurfaceFinish(color: [0.4, 0.05, 0.04], roughness: 0.4)
finish.coat = 1
var layers = SurfaceLayers()
layers.coatDarkening = 1
layers.flakes = 0.3
layers.flakeColor = [1, 0.8, 0.4]
finish.layers = layers
let material = SceneMaterial(finish)                    // material.hasLayers
```

## What there is

Each is as good as not there where it is nil. Each has a socket of its name, so a number, a pattern or a picture can feed it. Colours are display sRGB.

| Name | What it does | Range | Default | In OpenPBR |
|---|---|---|---|---|
| `diffuseRoughness` | How rough what is matt is by itself: clay, plaster and dust look flat for it, with bright edges | 0...1 | 0 | `base_diffuse_roughness` |
| `edgeColor` | What a metal mirrors at its edge; gold and copper have a colour of their own there | colour | white | `specular_color` of a metal |
| `haze` | How much of the shine is a second one: skin, and polish that is not quite even | 0...1 | 0 | none |
| `hazeRoughness` | How rough that second shine is | 0...1 | 0.5 | none |
| `coatColor` | The varnish's colour | colour | white | `coat_color` |
| `coatIor` | How much the varnish bends light | 1...3 | 1.5 | `coat_ior` |
| `coatDarkening` | How much darker and deeper what lies below looks for the light that the varnish sends back down | 0...1 | 0 | `coat_darkening` |
| `film` | How much of the surface has a film below the varnish, so thin that it has colours | 0...1 | 0 | `thin_film_weight` |
| `filmThickness` | How thick the film is, in nanometres | 0...3000 | 500 | `thin_film_thickness`, in µm there |
| `filmIor` | How much the film bends light | 1...3 | 1.4 | `thin_film_ior` |
| `flakes` | How much of the paint flakes of metal cover | 0...1 | 0 | none |
| `flakeSize` | How large one flake is, in metres | 0.000005...0.02 | 0.0002 | none |
| `flakeRoughness` | How far the flakes lean | 0...1 | 0.3 | none |
| `flakeColor` | The colour of the flakes | colour | 0.9, 0.9, 0.92 | none |

The varnish is the material's `coat`, so `coatColor`, `coatIor` and `coatDarkening` show only with one. What lies below it counts its `ior` against the varnish's: where both are the same, as with paint
and varnish of 1.5, nothing is mirrored between them, so the paint has no shine of its own any more. Metal's picture still has it, as a broad glow around the varnish's highlight.

`SurfaceLayers.sockets` lists them in the order in which the path tracer knows them, after those of `MaterialCompiler`, each with its default and range.
`layers[name]` reads and writes one by its name, `value(of:)` gives the default where nothing is set.

A material `hasLayers` when it has one that changes how it looks: a `diffuseRoughness`, `haze`, `coatDarkening`, `film` or `flakes` above 0, an `edgeColor`, `coatColor` or `coatIor`
other than the default, or a node that feeds any of them. The others, such as `filmThickness` alone, change nothing.

## What is in glass

These say more about a material with `transmission`. They are the same all over a surface, so no node can feed them. None of them is a layer: `hasLayers` stays false, and `fillsGlass` says
that there is one.

| Name | What it does | Range | Default | In OpenPBR |
|---|---|---|---|---|
| `transmissionDepth` | How far light has to go in there to get the base colour, in metres. With 0 it gets that at each side it goes through, however thick the glass is | 0...100 | 0 | `transmission_depth` |
| `dispersion` | How far it parts colours: 20 divided by its Abbe number. Window glass has 0.3, heavy crystal 0.6 | 0...1 | 0 | `transmission_dispersion_scale` |
| `thin` | From 0.5 on it is a sheet without a thickness: a window, a bulb, a bubble. It bends nothing, and nothing can be in it | 0...1 | 0 | `geometry_thin_walled` |
| `rank` | Which of two counts where they overlap: the higher one, and of two that are the same the one into which light comes last | 0...100 | 0 | none |

Water in a glass: let its outline lie exactly on the inside of the glass, or reach a little into it, and give the glass the higher `rank` if it reaches in. A gap between them would be a layer of
air, which shines like silver. Light remembers four things that it is in at once. An object made of closed shells that overlap counts once.

### Milk, wax, jade and dirty water

In these light goes only so far before it is thrown aside, and leaves them somewhere else than where it came in. `isCloudy` says that a material is such glass or such a liquid. It has to be closed, as a sheet (`thin`) has no
inside. The rest stays as in clear glass: `ior`, `roughness`, and `baseColor` with `transmissionDepth`, which say only what is lost on the way, not what is thrown aside.

| Name | What it does | Range | Default |
|---|---|---|---|
| `scatterDepth` | How far light gets in there on average before it is thrown aside, in metres. With 0 it goes straight on | 0...100 | 0 |
| `scatterColor` | Which colours are thrown aside more than others, white for all alike. Thin milk throws blue more: it looks blue, and light through it is orange | colour | white |
| `scatterOnwards` | How much of that light still goes on about as it came: the cosine on average. With 0 it goes to all sides alike | -0.95...0.95 | 0 |

A metre throws aside `scatterColor` (in linear light) / `scatterDepth`, and takes -ln(`baseColor`) / `transmissionDepth`. Measured numbers, both for a millimetre of red, green and blue light:

| | Thrown aside | Taken | `ior` |
|---|---|---|---|
| Whole milk | 2.55, 3.21, 3.77 | 0.0011, 0.0024, 0.014 | 1.3 to 1.35 |
| Skimmed milk | 0.70, 1.22, 1.90 | 0.0014, 0.0025, 0.0142 | 1.3 to 1.35 |
| Marble | 2.19, 2.62, 3.00 | 0.0021, 0.0041, 0.0071 | 1.5 |

They are those of Jensen and others (2001), who measured them as if light went to all sides alike: use them with a `scatterOnwards` of 0. With g there instead, a thing looks about the same when it throws aside 1 / (1 - g) times
as much, and takes longer to draw. OpenPBR says the same with other words, `transmission_scatter` for so much as is thrown aside along `transmission_depth`, and `transmission_scatter_anisotropy`.

Three presets use it: `milk` with a slider **Cream** that makes it yellow, `jade` with **Polish**, and `dirtyWater` with **Mud**. The two liquids have no wear and no dust. `wax` stays the quicker kind with a soft skin
(`subsurface`), which needs no closed shape and shows nothing behind it.

## Holes

| Name | What it does | Range | Default | In OpenPBR |
|---|---|---|---|---|
| `opacity` | How much of the surface is there. It has a socket, so a pattern or a picture can feed it | 0...1 | 1 | `geometry_opacity` |
| `opacityCut` | Where less than this is there it is a hole, and everything else is all there. With 0 it can be there in part, as gauze is | 0...1 | 0 | none |

A picture for it has the role `SceneImage.Role.opacity`: how clear the picture is counts, and where all of it is solid how bright it is, as in a mask. `SceneMaterial.opacityMap` is one that lies as the
mesh's texture coordinates say, as an imported model has it. All of these are multiplied. `hasHoles` says whether a material has any.

## Another look for each copy

A node `varied` (`MaterialGraph.Node.Kind.varied`) is a number 0...1 that is another one for each copy or object, so that no two of a hundred thousand pebbles look alike. The parts of an assembly share theirs: a car that is copied has one colour, and the next one another. `SceneObject.variedNumbers` says which numbers an object has,
one for each of its copies or one for itself. A number stays with its copy: more copies, a larger distance, undo, saving and opening, or baking the copies leave those of the others as they are. That is because a copy is called by what
made it, not by its order: by the try of **Scatter**, or by the point, edge or face of **Copy** (`CopyPlaces.names`). An `array` step makes one mesh, so it has one number; build a wall of bricks with **Copy** on points.

For a colour, send the number through a `ramp`. Add it, times a length, to `position` and feed that to the patterns, so that no two planks have the same grain. `SurfaceWriter.varied(seed:)` is the node and `moved(_:by:)` is that sum.
Another `seed` gives another number that has nothing to do with the first, for a second thing that differs.

Four presets use it:

| Preset | Control | What differs from copy to copy |
|---|---|---|
| `pebbles` | Wet, 0 | The colour, spots and perhaps a vein of each stone |
| `autumnLeaves` | Season, 0.5 | How far each leaf has turned, and its spots |
| `bricks` | Pits, 0.5 | How hard each brick was fired, and its grit and pits |
| `planks` | Grain, 0.6 | The rings, pores and tone of each board |

Pictures have a setting `patches` (`SurfaceWriter.image(…, patches: true)`): each bit of a large surface is taken from another place of the picture, turned another way, so that nothing repeats. It is for gravel, concrete or grass, not for
what has a direction, as wood or bricks in a picture, or for letters. It works for pictures that lie `sides`, `flat` or `mapped`, and not for one that shows once.

Only the path tracer on NVIDIA GPUs draws both. Metal draws a `varied` node as 0.5, and pictures as they were. A scene with either is saved with version 15. A scene without a `varied` node keeps no names in
its file, and its copies are called by their order. When the material of what is copied becomes varied, `SceneObject.links(among:)` changes: an app works the operations out again, and the copies have their names.

## Colours at the points of a mesh, and a second set of coordinates

A mesh can bring a colour for each of its points (`SceneMesh.colors`, linear light, 0 or more), as scans, painted models and simulations have them. A node `painted` is that colour, times a tint
(`SurfaceWriter.painted(_:)`), and feeds whatever a colour can feed. On a mesh without colours it is the tint alone. The sockets for colour and glow hold a value to 0...1, so a colour above 1 counts only on its way through other nodes.

`SceneMesh.uv2` is a second set of texture coordinates. A picture that lies `mapped` takes it with the setting `second` (`SurfaceWriter.image(…, second: true)`): a baked shadow or a large stain over small tiles.

Only the path tracer on NVIDIA GPUs draws both. Metal draws `painted` as its tint, and such a picture by the first coordinates. A scene with either, or with a mesh that has them, is saved with version 19.

A picture of normals with the role `.normal` leans up with its green, as the files of others have it, and one without a role, such as `SurfaceModel.bakeNormals` makes, leans down.

## Files and programs

A scene with a material that has `layers`, an `opacityMap`, or a graph that feeds one, is saved with version 12, and one with glass that throws light aside with version 18. Other scenes are saved as before.

A material's program ends with five rows for its layers, colours in linear light there, and the flag 16 of its first row says so. `SceneMaterial.program()` writes them. Its steps know each socket by a number, which `SceneMaterial.step(for: "roughness")` tells.
An `opacity` that nodes feed is a part of its own after them: a row that says how many constants and steps it has, and the flag 32. What is in glass and an even opacity need no program.
What Metal draws is the same material without the rows and without the patterns that feed the layers and the opacity, with 0.5 for `varied` and without patches (`SurfaceKey`).
A `varied` node is step 24 with its seed in `data.x`, and a picture in patches has the option 512 in `code.w` of its step.
A `painted` node is step 25 with its tint in linear light in `data`, and a picture by the second coordinates has the option 1024.

## Presets

Of `SurfacePreset`, these have layers: `skin`, `carPaint`, `candyPaint`, `chameleon`, `varnishedWood`, `oilFilm`, `anodized`, `clay`, `lacquer`, `pebbles` and `bricks`. Without them each still has its colour
and shine. `velvet` and `smudgedGlass` came with the same set and have none, nor have `milk`, `jade` and `dirtyWater`, which are cloudy inside. Where a preset wears, flakes come off with the varnish.

What is polished gets smudges from `SurfaceWriter.smudged(clean, most, much:)`: a roughness of `clean`, and up to `most` more in patches and wiped streaks, as much as the node `much`
says. Car paint, candy paint, chameleon paint, varnished wood and piano lacquer have them in their varnish, smudged glass in the glass itself.

## Tests

`python3 Tools/test.py MetalGraphicsRenderingTests.SurfaceLayersTests MetalGraphicsRenderingTests.FilledAndHoledTests MetalGraphicsRenderingTests.LayeredPresetTests MetalGraphicsRenderingTests.MaterialSurfaceTests MetalGraphicsRenderingTests.ClothAndSkinTests MetalGraphicsRenderingTests.VariedCopiesTests`
