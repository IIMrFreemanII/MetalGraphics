# Changelog

What changed for apps built on MetalGraphics, by version: what they can use, and what they must
change when they move to it. Apps in repositories of their own (docs/ConsumerProjectsPlan.md)
depend on the library by path while developing (`../MetalGraphics`) and on a tagged version for a
release:

```swift
.package(url: "https://github.com/IIMrFreemanII/MetalGraphics.git", from: "0.1.0")
```

Before moving an app to a new version, read its section: **Breaking** lists what an app must
change. The Claude plugin's version (`ClaudePlugin/.claude-plugin/plugin.json` and
`.claude-plugin/marketplace.json`) follows the library's. A version raises
`AgentLinkWire.protocolVersion` when the agent link changes; the Agent app refuses an app built on
another one.

## 0.1.0 (not tagged yet)

The first version for apps in repositories of their own.

### The library without Metal

Scenes, assemblies, motion, physics, sound and an app's commands build on Linux, without Metal and without windows, and on a Mac with `MG_HEADLESS=1`
([Headless.md](docs/Headless.md)). `Tools/headless.py` builds and tests that. `Packages/LinuxSupport` has what it needs of Apple's `simd`, `os`, `CryptoKit`,
`Compression` and `Accelerate`; its `PictureFiles` also writes and reads OpenEXR files with named layers, and makes Cryptomatte's masks for them. An app without windows serves its commands over MCP with `SessionServer`. For apps with windows nothing changes.
Smoke, fire and hair are worked out there too, by the same code: `MetalStandIn` has the names of Metal that they use, and an app sets `standInDevice` to what is behind them.

New for all: `StudioSettings.quality` says what a path traced picture is for. `SceneGPU` draws the same for both that it has, `reference` and `final`. `KernelProgram` and `KernelMemory` are public: a kernel as Metal text that also runs elsewhere. `OrbitCamera.selectThrough` finds what lies behind a point or a box
on the processor, `Data.packed(_:)` and `unpacked(_:limit:)` squeeze data, and `SceneImage.png(width:height:grey:bytes:)` makes a PNG of numbers. `SceneBody.root` says which object the assembly of a part is.

### What simulations share

`MetalGraphicsSimulation` is a new module with what the simulations on the GPU share: work in numbered pieces, frames, passes, kernels, and how far places are from solid things. `EffectError` and `SolidField` are now names in `MetalGraphicsEffects` for its `SimulationError` and `SolidField`. Nothing changes for apps.

### Many solid bodies at once

`BodyWorld` works out up to 65,536 solid bodies on the GPU, with joints and bonds: 4,000 crates in a heap take about 1 ms a tick on an M4 Max, 64,000 about 5. It goes in small steps with soft contacts, so tall
stacks stand and heavy things rest on light ones, and the same scene comes out the same bit for bit. It and `RigidWorld`, which stays as it is, are both a `SolidWorld`, and `WaterFloats` takes either.
`RenderScene.bodies` (`BodySettings`) says how many small steps a tick has; a scene without it moves as before. A scene that has it is saved with version 20. [docs/Physics.md](docs/Physics.md).

### What pushes, and what breaks

Things that move by themselves push solid bodies (`BodyWorld(…, driven:)`, `places`), and bodies can be met as they are, with holes and hollows (`ExactShape`, `RigidProxy.exact`). Each piece of a mesh can be a body
(`RigidSettings.pieces`, `MeshPieces`, `ObjectPieces`), and so can every copy that Scatter or Copy has set (`ObjectCopies.moved(to:)`). A `BodyTie` holds two bodies at a face that they share (`SharedFaces`) and gives way by itself, at a
strength in MPa (`RigidBond.tension`): a ball makes a hole in a wall and the rest stands. Round things roll out (`RigidSettings.rolling`).

A car goes among all of these and feels them: `VehicleGuest` takes it into a `BodyWorld` as a `BodyGuest`, which anything with a solver of its own can be (`GuestSolver`). `MachineRun(…, led: true)` goes in step with others.

Boxes that rock or fall flat come to rest sooner. A scene whose bodies have no `rolling`, as all that were saved before, keeps its bits. `BodySettings.asShown` says that things without a chosen collider are met by their own form and not by the
box around them; it is true for new settings and missing in scenes of before, which keep their forms. Clips can hold the ways of pieces and copies. A scene that uses any of this is saved with version 21. [docs/Physics.md](docs/Physics.md),
[docs/Machines.md](docs/Machines.md), [docs/Operations.md](docs/Operations.md).

**Breaking:** `RigidProxy` has the new case `exact` and `RigidShape` the new case `.exact(ExactShape)`, which a `switch` over them has to name.

### Joints that hold, and ropes

All joints that hang together are solved at once (`BodySettings.linked`, `BodyWorld(…, linked:)`): 100 kg swing on twenty links of 100 g that get 0.05% longer. New are cones, springs, lines that only hold when they are taut, winches, motors for
cones, `stiffness` and `damping`, and `snapsAt`, the pull in N at which a joint gives way (`BodyWorld.parted`). `RigidSettings.rope` makes a curve with a Sweep along it a rope, a cable or a line, tied to other things or nailed in its place:
`BodyRope` and `RopeLine` make its bodies, `RopeCurve` and `RopeMesh` a mesh that bends with them, `ObjectRope` shows it, and `NearestPlace` finds where on a surface it is tied. Joints and ropes hold to anything that is shown, solid body
or not. Rods that land askew no longer go into the floor.

`BodySettings.linked` is true for new settings and missing in scenes of before, whose joints go as they did, bit for bit. A scene with a rope or with joints that are solved at once is saved with version 22. [docs/Physics.md](docs/Physics.md).

**Breaking:** `RigidJointKind` has the new cases `cone` and `spring`, which a `switch` over it has to name.

### Cloth

`BodyCloth` in a `BodyWorld` is a surface that hangs from what holds it, folds, blows in the wind, and lies on solid things and on itself: `BodyWorld(…, cloths:)`, `points(of:at:)`. 10,000 points take 3 to 4 ms a tick on an M4 Max. `RigidSettings.cloth`
(`RigidCloth`: a fabric, pins, how long it settles first) makes an object cloth, `ObjectCloth` shows it, and `ClothSettings` has silk, cotton, denim, wool, leather and rubber ready. The new operation **Triangles** lays the even triangles that it needs.
`BodyCover` tells cloth what a thing is really like whose body is only a coarse hull, `HullMesh` makes such a hull of many points, and `RigidShape` and what is there already stay as they are. A scene that has cloth is saved with version 23.
What hangs on a thing that jumps, ropes and crates too, now goes along with the jump. [docs/Physics.md](docs/Physics.md#cloth), [docs/Operations.md](docs/Operations.md).

**Fixed:** with `SceneDrawOptions.blends` samples now add up where something bends as well. Pictures of pieces that fly apart, taken with an open shutter, had only their last sample.

**Breaking:** `OperationKind` has the new case `triangles`, which a `switch` over it has to name.

### Soft bodies and balloons

What is soft all through, such as jelly, foam and rubber, is a `BodyCloth` with a `filling` of boxes (`BodyFilling`, `SoftSettings`; `SoftFilling` in `MetalGraphicsGeometry` lays them into a closed surface), and a closed one with a `gas` (`ClothGas`) is a
balloon or a cushion. Both push cloth, ropes and solid things, and are pushed by them: 18,000 boxes take about 4 ms a tick on an M4 Max. `RigidSettings.soft` (`RigidSoft`) and `RigidCloth.gas` make an object one, `ObjectSoft` shows what is soft, and light falls
rightly on what is squashed (`SkinWeight(squashed:_:)`). `ClothSettings` also has latex, vinyl and foil, and `RigidSettings.bends`, `pins` and `settles` speak for cloth and soft things alike. `SoftSurface.even(edge:)` lays any surface anew in even
triangles. A scene that has a soft thing or a balloon is saved with version 24. [docs/Physics.md](docs/Physics.md#soft-bodies).

**Fixed:** cloth that hung on a rope or lay over one tore it apart. Cloth and joints that hold the same are now worked out together ([docs/Physics.md](docs/Physics.md#what-hangs-on-joints)). A cord that runs through the cloth hanging on it no longer
makes that tremble. What holds points of cloth is as hard to turn as these are, and ropes thinner than 4 mm have fewer links of a tenth of a gram, so that a thin string weighs what it says: `RigidSettings.mass` may be as small as 0.00001 kg. So scenes in which a loose thing holds cloth, or cloth touches a rope, go another way than before; all others keep their bits.

### Skies by the hour, studios and lamps with a size

A sky can be worked out from a few numbers and is kept in the scene as these: `StudioWorld.make(_:)` with `.studio(StudioSky)`, a list of soft boxes and dark cards in a dim room, or `.day(DaySky)`
(`MetalGraphicsEffects`), the sky by the height of the sun with the light of that sun. `SceneLight.angle` and `radius` give suns, bulbs and spots a size, and `StudioWorld.backdrop` is what only a camera
sees. `StudioWorld.mist` is haze, mist or fog over the whole scene. Metal draws none of the three yet. A scene that has any of these is saved with version 12. `docs/Skies.md`.

### Lamps of all kinds

`SceneLight` has discs and tubes, a colour `temperature`, measured beams (`profile`, `LampBeam`, also from IES files), a slide or `picture`, `BarnDoors`, `spread` and `roll`. A lamp can sit on an object or a part (`LampMount`;
`RenderScene.lampPlaces()`, `seated(_:on:)`), shine on some things only (`lights`, `shadows`, `ObjectSet`) and have a `layer`. `SceneObject.seen` (`ObjectSeen`) says who sees an object, and `layOutCopies(of:)` says in `kin` what each
copy is of. Metal draws eight lamps (`drawnLights(around:)`) and leaves most of the rest out. A scene that uses any of it is saved with version 14. [docs/Skies.md](docs/Skies.md).

**Breaking:** `SceneLightKind` has the new cases `disc` and `tube`, which a `switch` over it has to name. `RenderScene.maxLights` is 256: Metal draws `mostDrawnLights` of them, eight as before.

### Another look for each copy

A material node `varied` gives a number that is another one for each copy, object or part, and stays with its copy (`SceneObject.variedNumbers`, `CopyPlaces.names`). Pictures have a setting `patches`, so that they do not repeat over a large
surface. New presets: pebbles, autumn leaves, bricks and planks; `SurfaceWriter` has `varied` and `moved`. Only the path tracer on NVIDIA GPUs draws the node and the patches: Metal draws 0.5 and the pictures as before. A scene that has either
is saved with version 15. [docs/Surfaces.md](docs/Surfaces.md).

**Breaking:** `MaterialGraph.Node.Kind` has the new case `varied` and `SurfacePreset` four new ones, which a `switch` over them has to name.

### A photograph that things are laid over

`StudioWorld.photo` (`ScenePhoto`) is a photograph or a film that a camera sees behind everything, with what is known of how it was taken: the focal length, which way the camera looked and where the sun stood. Its `marks` are
edges, lengths and a horizon in it that an app can find its camera from. An object with `SceneObject.standsIn` is there for a thing that the photograph shows. Only the path tracer on NVIDIA GPUs draws both: Metal shows the sky, and what stands in as a thing like all others. A scene that has either is saved with
version 16. `ToneCurve` can be coded. [docs/Skies.md](docs/Skies.md).

Without Apple's frameworks a colour picture with a profile, such as Display P3 from a phone or Adobe RGB, now looks as it does on a Mac (`PictureFile.shown` in `Packages/LinuxSupport`). Before, its numbers were taken as sRGB.

### A camera's lens

`OrbitCamera` has a field of view (`setFieldOfView`, `focalLength(aspect:)` for a full-frame camera), a lean (`roll`) and a shifted lens (`shift`), and `setLevel` turns it level with walls upright.
`place` moves it and leaves its lens. Matrices, clicks, panning, framing and rain follow; `SceneRain.drops` takes `allAround` for a lens that sees everywhere. With the usual values scenes draw as before.

### Cameras that a scene keeps

`RenderScene.cameras` keeps cameras under names (`SceneCamera`, at most 64): where each stands with which lens, how its pictures are taken (`CameraSettings`, `StudioSettings.camera`), and how it goes
along the timeline (`CameraKey`, `view(at:)`, `focus(at:away:)`, `goRound`). `RenderScene.looksSame(as:)` passes over them. A scene that has any is saved with version 13; others stay as they are.

### A camera's settings

`StudioPhoto` (`StudioSettings.photo`) has what a camera adds to a path traced picture: f-stop, focus (`LensFocus`), blades, cat's eye, a light meter, white balance, glare and contrast; `StudioSettings.seen(by:viewportSize:in:focus:)` and `OrbitCamera.lensRadius(fStop:viewportSize:)` work out its lens for any renderer. `StudioPhoto` also has a kind of lens (`StudioLens`: straight, fisheye, panorama), distortion, tilt, squeeze, rolling shutter (`readout`), darker corners (`vignette`), colour fringes and grain, `worn` is `usual` with a little of these, `problem` says what is out of range, and it can be saved. Only the path tracer on NVIDIA GPUs shows all of it. `StudioSettings.noise` ends a still when no pixel is further off than that, in steps of 256 of a display; Metal draws all the samples.

**Breaking:** `ToneCurve` has a new case `agx`, which a `switch` over it has to name; Metal draws it as `filmic`.

### Surfaces with layers

`SurfaceLayers` gives a material a varnish with a colour, flakes, thin films, a second shine and clay, each with a socket of its name (`SceneMaterial.layers`, `SurfaceFinish.layers`,
`MaterialGraph.Node.Kind.layerSockets`). Only the path tracer on NVIDIA GPUs draws them: Metal leaves them out. New presets: car, candy and chameleon paint, varnished wood, oil film,
anodized titanium, velvet, clay, piano lacquer and smudged glass; `skin` now has a second shine. `SurfaceWriter.smudged` says how rough something polished is with smudges on it.
It also says what is in glass (`transmissionDepth`, `dispersion`, `thin`, `rank`) and where a surface has holes (`opacity`, `opacityCut`, `SceneMaterial.opacityMap`, pictures with the role
`SceneImage.Role.opacity`; `SceneImage.isClear` tells whether a file has any). A scene that has any of these is saved with version 12. `docs/Surfaces.md`.

**Breaking:** `SurfacePreset` has ten new cases and `SceneImage.Role` has `opacity`, which a `switch` over them has to name. An app that compiles assemblies from their Swift
(`Geometry.declarationsURL`) has to give the compiler `SurfaceLayers.swift` beside `MaterialRecipe.swift`.

### Clouds, fog and cloudy glass

`EffectGraph.cloud`, `.fog` and `.cloud(file:)` with the nodes **Cloud** and **Cloud File** are clouds without a simulation: `CloudForm` makes one of noise, and `VDBFile` reads what other programs wrote with OpenVDB. Both give
`CloudBricks`, which `AirVolume(_:on:)` shows as smoke. `clouded()` says what such a graph comes to (`CloudRecipe`), and `isCloud` tells it from air. `docs/Effects.md` ▸ Clouds and fog.

Glass and liquids can throw light about inside, as milk, wax and jade do: `SurfaceLayers.scatterDepth`, `scatterColor` and `scatterOnwards`, with the presets `milk`, `jade` and `dirtyWater` (`SurfacePreset.isLiquid`: no
wear and no dust). Only the path tracer on NVIDIA GPUs draws it; Metal shows such things clear. `docs/Surfaces.md`. A scene that has any of these is saved with version 18.

**Breaking:** `EffectNodeKind` has the new cases `cloud` and `cloudFile`, `WiredSetting.Kind` has `file` (a path that the user chooses), and `SurfacePreset` has `milk`, `jade` and `dirtyWater`, which a `switch` over them has to
name.

### Rain, and water on fire

Water puts out fires: `AirInput.water` (`AirWater`) puts the picture of a `WaterSolver` into burning air, which cools, fills with steam (`SmokeLook.with(steam:)`), and wets what glows. `EffectGraph.rain`
and the node **Rain** (`RainFall`, `RainRecipe`, `rainfall()`, `isRain`), `TopMap` for what lies under the open sky, `ThinWater` and `ThinTrack` for the puddles on it, `WheelSpray` for what tyres throw up, and
`RenderScene.rain` (`SceneRain`) and `.wetness` (`SceneWetness`) to show it all. `MachineStir.water` says how wet the road is that a vehicle has by itself, and the node **Wheels** has **Mist**. `WaterTrack.picture(at:floats:input:)` gives
the water of a tick, and `RenderScene.withCopies()` is public. `SceneGPU.prepareGeometry(scene:hidden:)` takes what is hidden
and has room for rain, so that a scene is laid out as it will be drawn. `docs/Effects.md` ▸ Rain, Water on fire.

**Breaking:** `EffectNodeKind` has the new case `rain`, which a `switch` over it has to name, and `EffectNodeKind.oneOf` has it too. `EffectRecipe.Mover` has `mist`. Files of `EffectStore` that an earlier version wrote are thrown away and worked out anew.

### Water

`WaterSolver` works out water on the GPU that pours, splashes and carries things, `WaterSurface` makes one mesh of it for each picture, `WaterTrack` takes it through a timeline, and `RenderScene.water`
(`SceneWater`, `WaterLook`) shows it. The nodes **Tap**, **Filled With Water**, **Water**, **Spray and Foam** and **Water Look**, the ready graphs `EffectGraph.tap`, `.tank` and `.filled(_:size:)`, and
`EffectGraph.water()` for what a graph with a **Water** node comes to; `isWater` tells the two apart. `Vessel` finds what a mesh can hold. Loose things swim: `RigidWorld.push(at:_:)`, `weight(of:)` and
`WaterBody`. `WaterVoice` and the group **Water** of the mixer give it its sound. `docs/Effects.md` ▸ Water, `docs/Sound.md`.

**Breaking:** `EffectNodeKind` has the new cases `tap`, `filled`, `water`, `spray` and `waterLook`, `EffectSocketType` has `stream` and `water`, and `SoundGroup` has `water`, which a `switch` over them has to name.
`EffectNodeKind.single` is only `output` now: a graph has one node of `oneOf`, which is `air` or `water`, and `kept` has all three. `WiredKind` has `oneOf`, empty unless a kind says otherwise.

### Smoke, flames and dust of a drive

What a machine does to the air around it is a `MachineStir`: `MachineRun.stir(at:bodies:)`, in a scene `AssemblyPose.stir(at:_:bodies:)`. The nodes **Wheels**, **Exhaust** and **Dust**, the
ready graphs `EffectGraph.tyreSmoke(of:)`, `exhaust(of:)` and `dust`, and `EffectRecipe.movers` and `rests`. A box of air can go along with what moves (`AirBox.moves`, `AirInput.follows`,
`AirSolver.follow(_:)`), dust sinks (`AirWeather.settling`, **Settling** of the node **Air**), and air in which nothing is left takes no steps (`AirInput.rests`). `EffectTrack` has a `pace`
and `isLean` for air that needs fewer steps and fewer cells, and `AirSolver.thinning` lets smoke fade out where it is too thin to be seen. `SceneAirMark.dusty` marks ground that dust comes up from. `SmokeLook.onwards` (**Onwards** of the node **Smoke Look**) says how much light goes on through smoke the way that it came; only the path tracer on NVIDIA GPUs draws it. `docs/Effects.md` ▸ What moves.

**Breaking:** the soft balls that stood for the smoke of tyres and for the fire at an exhaust are gone, with `TyreSmoke`, `SmokePuff`, `MachineRun.smoke(at:into:)`, `MachineRun.flames(at:into:)`,
`AfterBurn.flame`, `MachineState.Vehicle.smoke`, and `smoke` and `seconds` of `RoadTraces`. A scene shows that smoke only where an app works out the air for it. `RoadTraces.trail` is always there.
`EffectNodeKind` has the new cases `wheels`, `exhaust` and `dust`, which a `switch` over it has to name.

The marks of tyres in path traced pictures blur with distance as in the viewport, also in scenes without layered materials or pictures. A generated body that walks by its plain rig says where its
feet are (`BodySample.feet`, `contacts`). A `MachineRun` that is steered another way from its first tick begins exactly as a new one does. Before, a vehicle stood a hair differently, by where its engine
had been when it was changed, and so drove a hair differently once its scene was opened again.

### Fireballs and sparks

`AirSource.thrown` throws fuel apart as an explosion does, and `AirSource.sparks` (`AirSparks`) lets sparks fly that fall, bounce and cool. The nodes **Burst** and **Sparks**,
and the ready graphs `EffectGraph.explosion` and `EffectGraph.sparks`; `EffectRecipe.sparks`, and `starts` and `thrown` of its sources. Pictures that an
`EffectStore` kept are worked out anew. In the viewport a fire full of soot now lights what is around it from its outside, as in the path tracer: before,
its own smoke swallowed nearly all of that. `docs/Effects.md` ▸ Fireballs and sparks.

**Breaking:** `EffectNodeKind` has the new cases `burst` and `sparks`, which a `switch` over it has to name.

A burst throws loose things: its setting **Push** in m/s, 20 unless set, `EffectGraph.pushes`, `ScenePush` and `MachineBurst`. Those around a vehicle fly without an app's doing; for a `RigidWorld`
the app hands `ScenePush.knock` to `control(at:reading:)`, which now also wakes bodies that sleep. A `RigidWorld` without drives runs up to ten minutes (`duration`, `RigidWorld.ticks(for:)`).

### Hair that grows on an object

`SceneObject.groom` (`SceneGroom`) plants and styles hair on another object by a graph of nodes, and `GroomRoom` works it out and takes it along
with a pose. The object that has it is a stand-in, as one with an effect is (`isStandIn`): an app that skips effects somewhere skips it there too.
A scene with a groom has version 10; others are as before. A Guide Curves node takes its guides from curves that were traced elsewhere
(`SceneGroom.curves`, `GroomCurves`), sorted into locks if they are (`locks`): hair then follows and gathers in one lock. A Clump may gather the hairs of each
guide (`guides`), and Hair brings hairs closer to their guides (`gather`, `within`). `GroomCurves.carried(from:to:)` takes such curves to another form of the
same skin. `docs/Hair.md`.

Hair can move: with the new node **Simulate** it swings along a timeline, falls back into its style and stays out of the skin and of objects with `SceneObject.stopsHair`
(`GroomRoom.motion`, `GroomMotion`, `HairMotion`). Such a scene, and one with a clip that bends more than 50,000 points, is a file of version 11, which older versions of an app cannot open;
others are as before. `SceneObject.moveJoints(_:)` moves a skin without binding it again.

Hair can be tied: the new nodes **Tie** and **Braid** (group Gather, `GroomNodeGroup.gather`) lead it over the head to where a curve begins, hold it with a band and let a tail or a braid of
three strands hang from there, which swings with Simulate. Guide curves that stand on the head can say how high the hair lies there (`shape`), as a 3D model of the hairstyle has it. The bands are `Groomed.bands`, shown as further `SceneHair`s with the same `id` and a `part`.

**Breaking:** `SecondaryControls(.portrait)` no longer brings a cap of hair and ribbons: give the person a groom. The people of a crowd keep theirs. `GroomNodeKind` has the new cases
`simulate`, `tie` and `braid`, and `GroomNodeGroup` has `gather`, which a `switch` over them has to name.

### Materials for a path tracer elsewhere

`SceneMaterial.program(driven:)` gives the steps that the shader runs for a material's patterns, coat, grain and frost (`MaterialStep`), for a renderer
without Metal. `program(driven:pictures:)` takes the numbers that pictures have there; one without a number is as even as its average.
`SceneImage.pixelsOfFile()` gives the numbers of a picture as the shader gets them (`PicturePixels`).
`MaterialRelief.reach(_:)` says how a height fills the depth of a relief, and `VertexMotion.skin` and `joints` what bends a mesh. How relief is cut into triangles is in
`ReliefPlan.swift`, which needs nothing else of the library.
`AirVolume.numbers()` gives a picture of smoke and flames as plain numbers (`AirNumbers`), and `mark` tells it from every other.
`RoadTraces` gives what a machine leaves in a scene in full (`trail`, `marks`, `place`), and `SurfaceState.road` says what its marks lie on.

### Wires that find their socket

A wire let go over a card of a `NodeGraph` that has several sockets for it joins the first input without a wire; it did nothing there before. A wire that
was lifted off and is let go over its own card goes back to where it was. `NodeGraphGeometry.target` takes `isFree`. `NodeGraph.frameMargin` and
`frameMaxZoom` say how much room `frame(_:)` and F leave and how far they zoom in.

### Effects ahead of the timeline

`EffectTrack.prepare(_:input:going:)` works out the picture of a later tick and keeps it, while what is shown stays as it is; `isKept(_:)` says whether a tick
is in memory. `EffectMemory.isFull(since:)` says when another picture would push out one of those just made, `wait()` waits until all is packed, and
`packedBytes` says how full it is, whatever its unpacked copies take. A full
memory lets go of unpacked copies before pictures, and whole airs take a quarter of it instead of half, so that it holds more of the timeline.
`AirSolver.isBusy` says that the next step would wait for the GPU, and `EffectTrack.isAtWork` that it is not through with what it has. `AirVolume.finish()` waits
until a picture is made and throws when macOS stopped the GPU before that; `isWhole` says the same without waiting, `EffectTrack.lost` has the ticks whose pictures are to be made again
and `AirSolver.stopReason` the words. `EffectTrack.solver` is another one after a stop. For effects that are made node by node, `EffectGraph.showsNothing` says that a graph has no
recipe yet because nothing leads to Output. The nodes of `EffectGraph.smoke`, `.fire` and `.campfire` lie in columns that are centred on the tallest.

### One graph for effects and operations

`EffectGraph` is a `WiredGraph` of `MetalGraphicsNodes` now, as `GeometryGraph` is. Files are read as before and give the same air; a setting that
says what is the default anyway is no longer written. `WiredSetting` has `isMain` and `unit`.

**Breaking:** `EffectPort`, `EffectWire`, `EffectValue`, `EffectSetting`, `EffectSocket` and `EffectNodeDefinition` are `WiredPort`, `WiredLink`,
`WiredValue`, `WiredSetting`, `WiredSocket` and `WiredDefinition`: import `MetalGraphicsNodes`. A socket's `type` is `cargo`, and a definition has no
`kind`. What is wrong with a graph is thrown as `WiredError`; `EffectError` is left for the air and for `recipe()`, which throws both.
`WiredSetting.Kind` has `color` and `object`, so a `switch` over it needs them.

### Shapes that move a mesh

`RigOperator.shape` moves the points of a part as far as controls say, along vectors or round a line (`ShapeTurn`), on one side of it
(`ShapeSide`) if asked: the shapes are data of the surface that the recipe makes. `ShapeBlend` in `MetalGraphicsGeometry` does the work
and can be used alone. `docs/Shapes.md`.

Relief on a part that bends is a shape there too, and stretches and turns with it. Until now it showed as bumps. A crowd's figures still
show bumps.

### Materials that follow controls

`RigOperator.look` sets a number of a part's material as far as controls say, relief included: wrinkles that come with a frown. The number is a
node of the new kind `driven` (`SurfaceWriter.driven`), and `dot` (`SurfaceWriter.along`) takes one channel of a picture or a mix of all three.
Older apps do not open a scene that has them. An app with a `switch` over all kinds of nodes gets two more cases. `docs/Shapes.md`.

### Session folders are removed

`relaunch` deletes the state folder it saved once the new session restored it, and no longer returns `state` then; a state that was not
restored stays and is still named. A launcher's first `launch` removes `MetalGraphicsMCP-<UUID>` folders that no running session uses and
nothing changed for 6 hours, unless they hold a chat, with any state saved in them: give `state save` a `path` to keep one. `docs/Automation.md`.

### Operations on a mesh

A scene object can keep a list of operations (`SceneObject.operations`): subdivide, smooth, twist, bend, mirror, array, unwrap and more,
each with settings that can be changed later. New products `MetalGraphicsGeometry` (the mesh, the steps, `GeometryCook`) and
`MetalGraphicsNodes` (nodes and wires as data). Call `workOut()` off the main thread. A scene file with operations has version 7; others
are as before. `docs/Operations.md`.

When one object of a scene changes, only its mesh is sorted for the graphics card again: a slider on one step stays smooth beside a
million other triangles. `workOut` and `result(at:)` take `onStep`, `GeometryGraph` has `duplicate(_:)`.

New steps: `bevel`, and with another object of the scene `union`, `subtract`, `intersect`, `blend`, `merge`; `clip` cuts at a plane. `workOut`
and `result` take `among:`, the scene's objects; `links(among:)` tells when to work out again. What a step uses up is in
`RenderScene.hiddenByOperations` and is not drawn. `PolyOutline` gives lines for it. `ThemeIcon` has `bevel`.

New steps `scatter` and `copy` set copies of other objects on a surface, each with a turn and a size of its own: `SceneObject.copies`,
`CopyPlaces`, `RenderScene.bakeOperations(of:)`. `GeometryNode.others` names all objects that a step uses.

**Breaking**: `PointCloud` has a new case `placed(CopyPlaces)`; a `switch` over it needs one more branch, and `matrix(_:)` gives the place of
any copy with its turn and size. A step can use more than the object in its setting `with`: ask `GeometryNode.others`.

Values: the steps `expression`, `measure` and `transfer`, and a **Mask** on steps that move or cut. A line of steps can lead into `with`, `second`
and `third`. A setting can be turned from outside by a name (`ObjectOperations.expose`, `outside`), objects can share the steps of one file
(`asset`), and a graph may be empty (`isEmpty`). `SceneObject.changeOperations(_:)` changes all of it at once. **Breaking:** a `switch` over
`OperationKind`, `OperationGroup` or `OperationCargo` needs the new cases.

Curves and remaking: a list can start from a `curve`; `sweep`, `revolve` and `loft` make surfaces of curves (`PolyMesh.lines`), and `reduce`,
`remesh`, `quads` and `shell` make the same shape in other faces. An object may be only a curve: `ObjectOperations.curve`, and it is not drawn.
`OperationKind.isSlow` marks a step that an app should not work out while a slider moves. `QuadLayer.lay` takes `goOn`, to end it early.
**Breaking:** `OperationGroup` has `curves` and `remake`, `OperationKind` the steps above, and `WiredSetting.Kind` has `places`: any number of
points. A `switch` over them needs the new cases.

Breaking: the step `fracture` cuts a closed shape in pieces that fit together again (`PolyMesh.pieces()`, `pieceCount`), and
`RigidSettings.bond` holds bodies together as one until something hits them (`RigidWorld.broken(_:)`, `RigidPose.isHeld`). `RigidShape.isSolid` says whether points can be a hull. `RigidShape.convex(fitting:corners:)` finds a hull with few corners for a mesh. Convex hulls meet
in about a third of the time, and fall a little differently than before. Lists of a mesh's values should ask `PolyMesh.namedColumns`: `columns` may also hold how corners shade.
**Breaking:** `OperationGroup` has `break`, `OperationKind` has `fracture`. A vehicle leaves what is held together to the rigid bodies.
`RigidWorld.count` counts one more for each group that is held.

A Swift recipe calls the same steps: `geometry.operations { MeshStep(.bevel, ["width": .slider("Edge", 0.02, in: 0...0.05)], only: .made) }`, or
starts from one of their shapes with `Geometry(.torus)`. `Geometry.polyMesh(overrides:)` gives the faces, `SurfaceModel(_: PolyMesh)` the way back to
a surface. An assembly with such parts needs `Assembly.laid()` before it is compiled, as one with `inQuads` does. Recipes without operations are as before.

### Tables, menus and fields

- `TableColumn.headerColor(_:)` and `.onHeaderTap(_:)`: a coloured title, and a click on it where the column does not sort.
- A `NodeGraph` menu that starts with `MenuSearch()` finds what is typed at once.
- The icon `outside`. **Breaking:** a `switch` over `ThemeIcon` needs it or a `default`.
- Fixed: "1.6" typed over a selected "1" gave ".6": the caret now goes behind a letter that changes nothing.

### Dense rows and searchable menus

- `Toggle(size: .small)`: a 30 × 18 switch; with an empty label, the switch alone.
- `Stepper` with an empty label is its two keys alone. A text field can be 48 pt narrow (it was 60).
- `ListRow.setAccessibilityLabel(_:)` names a row to automation when its text is not enough.
- `MenuSearch()` first in a `Menu` or a context menu: finds the items of the menu and its submenus.
- The icons `grip`, `eye`, `clock`, `warning`, `pickFaces`, `pickEdges` and `pickPoints`. **Breaking:** a `switch` over `ThemeIcon`
  needs the new cases or a `default`.

### Quads along the form

`Geometry.inQuads(edge:along:around:)` asks for a closed surface in quads whose rows follow its outlines, creases and limbs. An app
that runs recipes calls `laid()` on the `Geometry` or `Assembly` it reads, off the main thread, and adds `SurfaceQuads.swift` to the
sources it compiles a recipe with, after `SurfaceMesher.swift`. A geometry that is not laid yet cannot be drawn
(`GeometryInputError.unlaid`). `docs/QuadLayout.md`.

### Hot reload in an app's own repository

An app beside this checkout reloads its own Swift files as it runs, live or headless, with the
library's. Its executable target needs `-Xlinker -interposable` in Debug (`Templates/App` has it):

```swift
linkerSettings: [.unsafeFlags(["-Xlinker", "-interposable"], .when(configuration: .debug))]
```

MCP `launch` takes `hotReload: true`; with `build: true` it builds with
`Tools/hot-reload-build.py` into `.build/xcode`. A `swift build` loads no injection bundle any more.
`docs/HotReload.md`.

### Products an app can depend on

- UI: `MetalGraphicsLib` (with `MetalGraphicsCore`), `ReactiveUI` (`@Component`, `@Model`),
  `ImmediateUI`, `MetalGraphicsRendering` (the scene renderer and `RenderViewport`).
- Automation and agents: `MetalGraphicsAutomation`, `AppGraph`, `MetalGraphicsAgent`,
  `MetalGraphicsAgentUI`, and the executable `MetalGraphicsMCP` (the plugin's MCP server builds it
  in the app's package).
- Tests: `MetalGraphicsTesting` (`UIHarness`, `assertSnapshot`, `DesignLint`, `PackageRoot`),
  `MetalGraphicsSmoke` (suites, checks, `SmokeMain`, `SmokeScenarios`, `AgentSmokeChecks`),
  `MetalGraphicsSmokeInProcess`.
- Editors: `EditorCore` (folders, files, the sourcekit-lsp client, builds).

### Public API new in this version

- Assembly recipes: `Joint(kind: .slide)` (limits and drive in metres), `Drive(rate:)`, `RigControl(keys:)` with `RigKey`, `AssemblyInstance` keys that replace them for one placed assembly, `RigOperator.aim(joint:at:axis:stretch:)`, `Part(transmission:ior:)`. All optional: saved recipes open unchanged. A recipe error names its part and the limit it passed.
- Realistic surfaces, all optional and off by default, so saved scenes look the same: `SceneMaterial` gains a clear coat (`coat`, `coatRoughness`), brushed highlights (`anisotropy`, `grain`, `turned`) and frosted glass (`transmissionRoughness`). `MaterialGraph` runs at every point a ray meets: position, noise, cells, scratches and brushed patterns in metres on the part, ramps and maths, small bumps through `height`, and wear masks (`corners`, `edges`, `facing`). `StudioSettings.tone` (`ToneCurve.filmic`). Ready-made `SurfacePreset`s, `SurfaceFinish`, and `SurfaceWriter` to write a graph in Swift.
- Relief: `SceneMaterial.relief` and `SurfaceFinish.relief` (`MaterialRelief`: depth, level, detail) turn a material's `height` into shape. The renderer cuts the surface into small triangles and moves them, so that outlines are rough and pits shade themselves. `SceneGPU.reliefPolicy` limits the triangles (`.still` cuts them for the camera), `reliefTriangles` and `reliefGrowth` say what came of it. New patterns for heights and colours: `bands`, `knurl` and `weave`, laid from the sides, flat, around an axis or on a disc (`PatternLay`). `SceneObject.applyingRelief()` makes the relief a mesh. Ready-made: `grainedLeather`, `ribbedRubber`, `sandCast`, `knurled`. Scenes with relief, and meshes of 100 000 points or more (now saved as bytes), are file version 5. Without relief a scene renders as before. **Breaking:** a `switch` over `MaterialNode.Kind` needs the three new cases.
- Pictures in materials: `SceneImage(file:as:)` takes a JPEG, PNG, HEIC, TIFF or OpenEXR file for a role (colour, data, normal, height, light) and keeps its bytes. The new node `image` lays one on a part from the sides, flat, around an axis, on a disc or by the part's texture coordinates (`PatternLay.mapped`), in metres; it drives colours, numbers and relief, and the new input `normal` tilts the surface by a normal map. Maps of a `SceneMaterial` and the world take the same images. A scene file holds each picture once, in its list `images` (file version 5), and `SceneImages` does the same for your own coding. On the GPU pictures are compressed, with smaller copies for the distance. Images made from raw pixels work as before. **Breaking:** a `switch` over `MaterialNode.Kind` or `PatternLay` needs the new case.
- Patterns at a distance and in mirrors: bumps too fine for a pixel now roughen the light they no longer tilt, so a surface keeps its shine from near to far. Looks with a `height` or a `normal` picture change a little for it. The viewport's reflections, and what is seen through glass, show patterns (`StudioSettings.reflectedPatterns`, on by default) where they showed the average. While the picture moves each frame works out a quarter of them: draw on while `SceneGPU.isSettling` once it stops.
- Cloth, skin and wax: `SceneMaterial` and `SurfaceFinish` gain `sheen` with `sheenColor` and `sheenRoughness` (fibres that glow at the edge of a shape) and `subsurface` with `subsurfaceRadius` (light that goes in and comes out beside, by how far red, green and blue get in metres; for closed meshes). Patterns can drive `sheen`, `sheenRoughness` and `subsurface`. A still follows the light under the surface; the viewport shows by thickness what a light behind lets through. Patterns, pictures and bumps now stay where they are on a part that bends, relief on such a part shows as bumps, and only a crowd's figures still move through their patterns. Ready-made: `denim`, `wool`, `skin`, `wax`. **Breaking:** a `switch` over `SurfacePreset` needs the four new cases.
- Machines (docs/Machines.md): a new product `MetalGraphicsMachines` (`MachineModel`, `MachineSolver`, `MachineRun`) and, in an assembly, `Machine { … }`: joints that move by torque, inertia, gear teeth with play, cams, springs, clutches, brakes and burning cylinders. `Gear` (involute, spur and helical) and `Solids` make the parts; `PartMaterial(density:)` their masses. `AssemblyPose.evaluate(_:tick:part:)`, `steer`, `retake`, `patience`, `caught`, `machineState`; `AssemblyInstance.keys(keeping:until:)`; keys of an assembly with a machine may lie anywhere up to 600 s. `RigControl(_:on:)` is a switch, and `Part(when:unless:)` shows a part by one. **Breaking:** a `switch` over `AssemblyNode` needs the new case.
- Gearboxes in a machine (docs/Machines.md ▸ A gearbox): `Dogs`, `Groove`, `Notches`, `Ratchet`, `Road`, `Rider`, `Follow` and `Clutch(…pulledBy:drag:)`; `MachineState.gear`, `road` and `ridden`. `RigControl(_:press:)` is a button (`AssemblyInstance.press(_:at:)` gives one press to `steer`), `RigControl(…, whole: true)` counts. `AssemblyDefinition(updating:source:recipe:id:)` makes another assembly that shares the meshes that did not change. An assembly may have 512 prototypes. `Solids` and gears cut their faces into evener triangles, so their meshes differ from before. The solver takes about half the time. **Breaking:** a `switch` over `MachinePart` needs the new cases.
- Large machines (docs/Machines.md ▸ The solver): `Shaft(…, apart: true)`, `MachineModel.cuts` and `MachineGroup` work out two halves of a machine each at its own pace, with a shaft between them; a part may have 96 contacts, an assembly's source 256 KiB. The edges of `Dogs` push the slide and the turning parts alike and no longer depend on the step; `edge` counts both dogs' edges and is 0.5 mm unless you say so (it was 1), so gears go in at higher speeds and shifts run a little differently.
- Vehicles in a machine (docs/Machines.md ▸ A vehicle): `Chassis`, `Wishbones`, `Coilover`, `Tyre`, `WheelBrake`, `AntiRollBar`, `SteeringRack`, `Ground`, `Feeler` and `Differential`; `MachineState.vehicle`. A `Housing` on mounts may stand in the `Chassis`, as an engine does. In the solver `MachineChassis` and `MeshTree`, a tree of triangles that answers what is near a ball
- Bevel gears (docs/Machines.md ▸ Bevel gears): `BevelGear` and `Bevels`. `Weight(_:_:at:size:)` puts a mass in a box, `Follow(…less:)` follows the difference of two joints
- Engines with several cylinders (docs/Machines.md): `Manifold` with a `Pipe` to and from each cylinder, in which the gas has weight, `Cylinder(…phase:valves:)`, `Belt`, and `Cam(…fullness:)` for a flat follower. Exhaust that a nearly shut throttle draws back into the intake no longer burns again, so an engine idles a little slower at the same `idle` gap. `Follow(…every:)` starts over after so much: the teeth on a length of belt
- A car's gearbox (docs/Machines.md ▸ A gearbox): `Synchro`, a cone ring that brings a gear to speed and keeps the sleeve out until it has, and `Gate`, a gear stick with the hand on it. `Notches` hold a slide as well, with places in metres. The edges of `Dogs` may meet in a point. **Breaking** for a `switch` over `MachinePart` or `MachineCoupling` without a `default`: the new cases `synchro` and `gate`
- What lies around a vehicle (docs/Machines.md ▸ What lies around a vehicle): objects of the scene with physics are its ground or lie loose, and push back (`SceneSurroundings`, `AssemblyPose(…among:)`, `strewn`, `MachineWorld`)
- Hair (docs/Hair.md): a new product `MetalGraphicsHair` (`HairStrands`, `HairLook`) and `RenderScene.hair` (`SceneHair`). The path tracer draws every hair as a round curve and lights it as a fibre. Scenes without hair look the same bit for bit
- Effects (docs/Effects.md): a new product `MetalGraphicsEffects`. `AirSolver` works out air that carries smoke and heat around moving objects on the GPU, `EffectGraph` holds how an effect is made. `RenderScene.smoke` (`SceneSmoke`) shows the smoke in the viewport and the path tracer; it shades itself and what is near. `SceneObject.effect` is saved with the scene (file version 6), and such an object is neither drawn nor clicked. Without smoke a scene renders as before
- Fire (docs/Effects.md ▸ Fire): an `AirSource` with a `fuel` (`Fuel.wood`, `.petrol`, `.propane`) burns where it meets oxygen. `EffectGraph.fire`, the nodes **Burner** and **Fire Look**, `EffectRecipe.fuel` and `fire`, `AirSource.plate(cell:)`, `AirSolver.takeBurnt()` and more in `state()`; `SceneSmoke` shows the flames, which light the scene in the viewport and the path tracer
- Effects along a timeline (docs/Effects.md ▸ Along a timeline): `EffectTrack` gives the air of an effect at any tick, the same however one got there, and keeps what it worked out in memory (`EffectMemory`) and, where asked, on disk (`EffectStore`, 10 GB, the oldest go first). `AirSolver.save()` and `restore(_:)` keep a whole air, `volume(moves:)` with `AirMover` shows a picture a little earlier or later for an open shutter, and `AssemblyPose.strewn(at:)` tells where loose things lie at any tick of a take
- **Breaking** for who reads `AirVolume.fire` in a shader: it holds thousands of kelvins times grams of soot, then the grams, then the megawatts; kelvins came first before. Flames shine as much with large cells as with small ones, and when they are moved
- The roar of a fire (docs/Sound.md): `FireTrack` makes it from the heat given off tick by tick. `SoundTape` is what it has in common with a `SoundTrack`, and `SoundGroup.fire` is its place in the mixer
- `SoundLevel` lifts quiet scenes too, down to 25 dB (it was 80), so that a fire is heard at night
- `Driver` (docs/Machines.md ▸ Somebody at the wheel): holds a speed, shifts, and follows a `DrivePath`, saved as `SceneObject.path`
- A `Driver` without a path holds the direction they have while nobody steers, and pulls away with no more revs than the speed needs. A vehicle whose wheels all begin over objects marked as ground falls off their edge (`MachineWorld.ends`); before, level ground lay under everything. `Cylinder(tuning: ["leak": …])` lets gas past the rings
- Tyres that warm up (docs/Machines.md ▸ A vehicle): `Tyre(…pressure:lean:heat:)` with `TyreHeat`, and `MachineState.Vehicle.Wheel.warmth`. A tyre without `heat` is as before
- Brakes that warm up and fade (docs/Machines.md ▸ A vehicle): `Wishbones(…disc:)` with `BrakeDisc`, and `MachineState.Vehicle.Wheel.disc`. Brakes without a disc are as before
- A wet road and the air from the side (docs/Machines.md ▸ A vehicle): `Chassis(…air:water:)` with `AirPush` and `RoadWater`, and `MachineState.Vehicle.water`. A `Driver` goes slower in the wet and gives less throttle in its bends
- What a machine's state shows on its parts (docs/Machines.md ▸ A vehicle): `Chassis(…heat: HeatColours(…))` colours tyres and discs by how warm they are, hot discs glow, and wet ground is dark and mirrors (`SceneObject.state`, `AssemblyPose.leaveTraces`)
- Tyres leave marks on the road where they slide (docs/Machines.md ▸ A vehicle): `MachineRun.marks(at:)`, `SkidMarks`, `MachineState.Vehicle.marks`; an app calls `AssemblyPose.leaveTraces(in:)` on the scene it shows
- Things that burn (docs/Effects.md ▸ Things that burn): `AirBurning` and `BurningSkin` make an object catch fire, char, glow, throw embers and burn down to coals; `SolidField` lets air flow around any closed mesh. `EffectGraph.campfire(wood:lighting:)`, the nodes **Burning** and **Embers** (also in `EffectGraph.fire`), `SceneObject.air` (`SceneAirMark`, scene file version 9), `lasts` of a **Burner**, `FireLook.shimmer`, `FireLook.sheets` (flames show the thin sheets they are made of), `SceneSmoke.burning`, `EffectTrack.crackled(from:)`, and `FireTrack.add(_:pops:from:)` for the crackle. The viewport lights things beside a fire with a quarter of the shadow rays, and does not trace the reflection of rough ones there. Smoke is drawn in a scene without any object, too. A tick of `AirSolver` is one step until air goes beyond twelve cells in it (it was six), so fine cells take less time. The number of steps in a tick seldom changes now: at each change the heat of a fire jumps, which was heard in its roar. **Breaking:** `AirShape` is no longer `Codable` and has a new case `field`; pictures that an `EffectStore` kept are worked out anew
- On a wet road sliding tyres leave no marks: the water boils before their rubber crumbles (docs/Machines.md ▸ A vehicle)
- `MachineModel.drawn` names controls that change only how a machine looks: switching one keeps everything its run knows
- A scene far from the origin is as sharp as one at it. Rays through the picture lost several pixels a few hundred metres out, where a car is after a minute
- A cylinder whose crankpin points straight down at rest fires half a turn on, as one that points up fires at rest. Before, which of its two turns it fired on hung on a rounding error
- `AssemblyPose.journey` says how far a vehicle has gone, for a camera to go with it. `AssemblyInstance.bounds` leaves out parts that a control hides
- The sound of machines (docs/Sound.md): a new product `MetalGraphicsSound`. `SoundTrack` works out what a `MachineRun` sounds like, `SoundScene` what reaches a listener of it, `SoundStream`, `SoundLevel` and `SoundOutput` play it live, `SoundFile` and `MovieFile` write WAV and MP4 files, `SoundMeasure` and `SoundSpectrum` measure it. In a recipe `Exhaust`, `Inlet`, `GearCase` and `FrameTubes`; in the solver `MachineRun.listen(for:)`, `told(from:)`, `changed(since:)` and `MachineModel.voice`. A mixer, `SoundMix`, is saved with a scene (`RenderScene.mix`). **Breaking:** a `switch` over `MachinePart` needs the new cases
- What an engine leaves unburnt catches in its hot exhaust with a bang (docs/Machines.md ▸ What it sounds like): `AfterBurn`
- `SpectrumView` with `SpectrumStore` (docs/MediaViews.md): what is heard, by frequency, as it goes on, with lines for notes that are known
- `AssemblyDefinition.machineBounds(of:)`: where the parts of an assembly's machine lie at rest, for telling what is near them
- `SceneGPU.stopReason` and `onStop` say that macOS stopped the GPU at something a renderer drew, after which it draws nothing any more: go on with another one. `finish()` waits for all that was drawn and throws when any of it was stopped
- Motion blur: `SceneDrawOptions.blends` adds a path-traced sample although objects or the camera have moved, `SceneTransform.mixed(with:_:)`, `RenderScene.unbindRigidPose()`.
- `SignedVolume.remesh` samples its field on all cores, with the same result.
- Raised lettering: `SceneImage.lettering(_:aspect:bevel:rows:font:)` draws a line of text as a height picture with sloped edges, for cast marks and tyre walls. `Lettering.swift` belongs to the files an app compiles live with a recipe.
- The viewport works out new points of patterned surfaces in two steps, those that lie scattered together: a close-up of a costly pattern draws in half the time while the camera moves. The picture is the same.
- Named materials in an assembly: `PartMaterial("paint", .clearCoat, …)` beside its parts and `Part(material:)`; `AssemblyDefinition.materials`, `AssemblyInstance.wearing(_:)` to change them on one placed assembly.
- Shells with rounded edges: `SurfacePanel.trimmedShell(outer:holes:thickness:radius:gap:spacing:rounding:segments:flipped:edge:seam:)` cuts a closed plate with a free outline, openings, an even wall and round edges from a curved body; two plates with the same outline leave a seam as wide as `gap`. `SurfacePanel.outline(_:spacing:rounding:)` returns the rounded outline, `Geometry.turned(_:rounding:sides:segments:axis:at:)` makes rings and shafts. docs/SurfaceConstruction.md.
- `Extrude(…, rounded:)`: corners and circles shaded as smooth curves, and the bevel a rounded edge. Without it, shapes are unchanged.
- `Extrude(…, fillet:)`: a rounded edge between a solid and the ones before it, on unions and subtractions. A cut's rim may run over edges sharper than the radius, beside walls and through plates thinner than it, and where the cut only grazes a side. Solids may have a bevel and square corners.
- Shapes: `RollingFillet.joined(columns:rows:rings:arc:wall:to:)` and `JoinedFillet`, `SurfaceModel.geometry(creaseAngle:)` and `creased(_:)`, `SurfacePanel.trimmedMesh(checksWalls:)`. `rollingFillet` tries other starts itself, `trimmedMesh` merges slivers.
- Rigid parts that move with one joint share a ray-tracing structure: an assembly of thousands of small parts draws in less than half the time. `SceneGPU.tracedInstances` counts what the tracer sees, `SceneObject.body` says what an object moves with. `OrbitCamera.frame` frames an assembly by its parts.
- The app shell (docs/AppShell.md): `RetainedApplication.run(scenes:launch:terminatesAfterLastWindowClosed:shouldClose:shouldQuit:willFinishLaunching:didFinishLaunching:willTerminate:openURLs:setup:menus:)` with `menus: (AppMenuBar) -> Void` (the `(NSMenu, NSMenu)` form still works, built on it). `AppMenuBar`: the `app`, `file`, `edit`, `view`, `window` and a new `help` menu (`NSApp.helpMenu`), `item(_:)` and `index(of:)` of an `AppMenuBar.StandardItem`, `addMenu(_:)` (between View and Window). `NSMenu.addCommand(_:key:modifiers:enabled:checked:title:action:)` (now returns the item; `enabled`, `checked`, `title` closures read when the menu is validated), `insertCommand(…at:action:)`, `addDynamicSubmenu(_:items:)`, `addDynamicSection(items:)`, `insertDynamicSection(at:items:)` over `AppMenuItem` values. `AppScene.Kind.settings` (one fixed window, Settings… ⌘, in the app menu, never restored), `AppScene.withMinimumSize(_:)`, `withResizable(_:)`, `minimumSize`, `isResizable`, `clamped(_:)`. `Windows.setTitle(_:edited:for:)` from any thread, `Windows.title(for:)`, `WindowTitle`; `HeadlessWindow.isEdited`. `AppLaunch` (`.standard`, `.none`, `.headless`, `.background`). `AutomationApp(scenes:configure:commands:menus:)` with an `AppMenuBar` closure. `native menus` lists items validated and dynamic items built; `native menu` refuses a disabled item. Every app's menu bar gains an empty Help menu.
- An app graph for an app on `AgentCommandHost`: `AgentCommandApp.serve(…, graph:)` takes the app's `AppGraphProvider`s, and `AgentCommandHost.installGraph(_:session:)` adds them with the session's chats and app events and the windows; `AgentCommandHost.graph`. The `graph_*` tools and the per-turn `<graph>` block then answer, over the agent link too; without providers, as before.
- `TextFont.registerBundledFonts()`: the bundled JetBrains Mono, known by name to the app's own AppKit views (a terminal, a text view) in this process. The trees never needed it.
- Tokens from a parse made elsewhere (tree-sitter, a language server): `TextDocument.setTokens(_:in:)` stores `DocumentToken`s (document ranges, across lines; the later wins where they overlap) with the lines they fall in, and reshapes only the lines whose tokens changed; a mounted `TextEditor` draws them again.
- Native views in lists: `NativeViewHost.Scrolling.automatic` (the default; `.ui` in rows that scroll, a `LazyVStack`, a `ChatTranscript` or an immediate `scroll`, `.view` elsewhere), `Scrolling.passesScroll(inScrollingRows:)`, `NativeViewPlacement.passesScroll`; `NativeViewHost.contentSize` and `setContentSize(_:)` with `NativeView(_:sizing:)` (`NativeView.Sizing.layout`, `.content`) and `ui.nativeView(_:_:sizesToContent:)`: a view as tall as its content says; `NativeView.isInScrollingRows`.
- `ChatTranscript(_:items:spacing:textSelection:onCreate:)`: a chat's rows over a `LazyVStack`, pinned to the bottom while the user is there (`isPinnedToBottom`, `onPinnedChange`, `scrollToBottom`), a Jump to latest button when not, the visible row kept still when rows above change height (`keepsVisibleRowStill`), `scrollTo(id:anchor:)` and `scrollToRow(at:anchor:)` for rows not built yet (`ChatTranscriptAnchor`), the incremental row edits (`insertRow`, `removeRow`, `moveRows`, `setItems`), text selection across the rows built; `AnyChatTranscript` and its `registry`; the `transcript.*` commands (`TranscriptAutomation`). `ScrollView.contentSizeDidChange(_:offsetBy:)` is public. `LazyStack.builtElement(for:)`. Immediate: `chatTranscript(_:count:spacing:_:row:)`, `chatTranscriptScroll(_:toRow:)`, `chatTranscriptScrollToBottom(_:)`, `chatTranscriptIsPinned(_:)`.
- Selectable text: `.textSelection(.enabled)` (`TextSelectability`) on any element wraps it in a `TextSelectionScope`: drag, double-click a word, triple-click a text, ⌘A, ⌘C (`Pasteboard.write`), one run across every `Text` in it (a `MarkdownText`'s blocks, a transcript's built rows); a drag that starts on a link or button selects and cancels its tap. `Text.selectedRange`, `setSelectedRange(_:active:_:)`, `characterIndex(atLocal:)`, `selectionRects(_:)`; `TextSelectionScope.selectedText`, `select(from:to:_:)`, `selectAll`, `copySelection`, `point(at:)`, `TextSelectionPoint`. Retained only.
- `MarkdownText` grows: code blocks keep their fence's language and are highlighted by `codeStyler` (`(String) -> TextStyler?`, `MarkdownCode.builtInStyler`: Swift and Markdown), with a bar holding the language, the app's `codeActions` (`(MarkdownCodeBlock) -> [UIElement]`, e.g. Run) and Copy (`Pasteboard.write`, then `onCopyCode`); pipe tables (`MarkdownTable`, `MarkdownTableAlignment`), horizontal rules, `~~strikethrough~~` (`MarkdownSpan.strikethrough`), task lists (`- [ ]`, `- [x]`, read-only boxes), images through `attachments` (a `TextAttachmentProvider`, as `TextEditor`'s block attachments), headings to six levels and lists to three. The core's `MarkdownCode.runs(_:styler:)`. Immediate: `MarkdownDocument(_:linkLook:codeStyler:)`, `markdownText(_:_:codeActions:image:)`, `MarkdownCodeRef`, `code(ofCodeBlock:)`, `codeBlockCount`.
- `ChatMessage(role:title:detail:isStreaming:content:actions:)`: an actions slot (the app's copy, retry, edit and branch buttons, shown while the message is hovered, `setActions`, `replaceActions`, `setActionsVisibility`, `ChatMessageActionsVisibility`, `isHovered`) and a streaming indicator (`setStreaming`, `isStreaming`); `TypingIndicator` and the core's `TypingDots`. Immediate: `chatMessage(…streaming:alwaysShowsActions:…actions:)` and `typingIndicator(_:color:)`. An immediate `chatMessage(dimmed: true)` now fades its text too, as the retained one does.
- `WrapStack(alignment:spacing:lineSpacing:) { … }` and `ui.wrapStack(spacing:lineSpacing:alignment:)`: children left to right, wrapping onto the next line when the width runs out (chips, tags, suggestions); `setAlignment`, `setSpacing`, `setLineSpacing`, `lineCount`.
- `WindowChrome.transparent`: a see-through window that draws only what the tree draws (no blur, no title bar
  handling), for an overlay over the desktop in a borderless panel; `WindowChrome.isSeeThrough`.
- `WindowToolbar { … }` and `ui.windowToolbar { … }`: an app's own toolbar in a translucent window's title bar row (the design canvas's unified Window bar), its empty parts dragging the window. `ImmediateContext.titleBar` gives a frame the title bar's insets.
- `RetainedApplication.run(scenes:setup:menus:)` (`MetalApplication`): an app opens its windows
  from scenes. `NSMenu.addCommand(_:key:modifiers:action:)` and `addSubmenu(_:)` fill its menus.
- `UIStorage.defaults` (read), `AutomationFrameStats.isRecording`.
- `NativeViewHost`, `NativeView(host)` and `ui.nativeView(host)`: an AppKit view (a web view, a PDF
  view, a terminal) laid out in the UI, cut to its clip, hidden when not drawn (`docs/NativeViews.md`).
  `Input.lostKeyFocus` and `InputEvent.resignFirstResponder`: when another view in the window
  becomes first responder, both UIs drop their focus; `UIHarness.resignFirstResponder()`.
- `NodeGraph`: a node graph editor's canvas (cards, wires, a dot grid; pan, zoom, select, drag,
  wire), controlled through `onEdit` (`NodeGraphEdit`), with `NodeGraphNode`, `NodeGraphLink`,
  `NodeGraphSelection`, `NodeGraphViewport`, `NodeGraphGeometry` and `NodeGraphDocument`; the
  `graph.*` commands in `NodeGraphAutomation.commands` (`docs/NodeGraph.md`). `NodeSocket.type`
  and `accepts(_:)`; `NodeCardDrawing.draw(…selected:linkedInputs:…)`, and `drawWire`'s `width`,
  `dashed` and `color:` forms, `wireControls`, `wirePoint`. `NodeGraph(…wireStyle:)` with
  `NodeWireStyle` (curved, right-angle, straight), `NodeWireRouter`, `NodeWireRoute`, `NodeWireFrame`,
  `NodeGraphGeometry.route(of:…)`; `summaryZoom` and `NodeCardDetail` (a card zoomed out: its title).
  Groups: `NodeGraph(…groups:)`, `NodeGraphGroup`, `NodeGraphGroupMove`, `NodeGraphGroupPart`,
  `NodeGraphSelection.group`, the edits `.group`, `.moveGroup`, `.resizeGroup`, `.deleteGroup`,
  `NodeGraphGeometry.members`, `groupFrame(around:)`, `groupHandle(at:)`; `graph.group`,
  `graph.moveGroup`, `graph.resizeGroup`. Reroutes, collapsed cards, run states, previews and the
  minimap: `NodeCardContent`'s `kind` (`NodeCardKind`), `isCollapsed`, `state` (`NodeCardState`),
  `preview` (`NodeCardPreview`), `NodeCardContent.reroute(_:hue:type:)`, `NodeCardMetrics`'
  `collapsedWidth`, `rerouteSize`, `overhang(of:)`, `chevron(of:)`; `NodeCardDrawing.draw(…linkCount:)`;
  the edits `.collapse` and `.insertReroute`, `NodeGraphDocument.insertReroute(into:at:)`;
  `NodeGraph(…minimap:)`, `setShowsMinimap`, `setCollapsed`, `toggleCollapseSelection`,
  `insertReroute(into:at:)`, `centre(on:)`, `NodeGraphMinimap`, `NodeGraphViewport.centred(on:in:)`,
  `NodeGraphGeometry.chevron(at:in:)`, `NodeWireRoute.midpoint`; `graph.collapse`, `graph.reroute`,
  `graph.viewport`'s `center`.
  Editing on the canvas: `NodeWidget(…key:control:lines:)` with `NodeWidgetControl` (`.toggle`,
  `.field`, `.menu`), a widget of several `lines` (a multiline string's preview), notes
  (`NodeCardKind.note`, `NodeCardContent.note(_:text:hue:)`, `NodeCardContent.text`), the edit
  `.setValue(node:key:value:)` and `NodeGraphEdit.noteKey`, `NodeGraph.setValue`,
  `beginEditing(node:key:)`; a right click's menu, `NodeGraph(…menu:)` with
  `NodeGraphMenuTarget` and `openMenu(for:at:)`; `NodeGraph(…hiddenWireTypes:)`; the hovered
  wire's label; `NodeCardMetrics.widgetRow`, `wellFrame`, `noteBody`, `noteHeight`,
  `NodeCardLayout.wellWidth`; `graph.setValue`, `graph.edit`, `graph.menu`. Cards a drag let go
  of are drawn there until the app's new nodes arrive. `NodeGraph(…grid:snaps:)`, `setGrid`, `setSnapsToGrid`: a
  body sets the grid and snapping.
- `ExternalItem.text`: plain text dropped on a view, as a `.draggable` string carries out of
  another MetalGraphics view.
- Media views (`docs/MediaViews.md`):
  - `ImageViewer` (zoom, pan, and comparing in split, side-by-side and difference modes), with
    `ImageViewerMode`, `ImageViewerZoom` and `ImageDifference`.
  - `MaskPainter`, with `MaskStroke` and `MaskRaster`.
  - `MediaPlayer` (audio drawn; video in AVKit's `AVPlayerView` through `NativeView`), with
    `MediaKind`, `MediaPlayback`, `AudioFilePlayback`, `VideoFilePlayback` and `AudioWaveform`.
  - `Waveform` and `WaveformDrawing`.
  - `ElementRegistry`.
  - The `image.*`, `mask.*` and `media.*` commands in `MediaAutomation.commands`.
  - `ImageManager.texture(for:)` (an `NSImage` or a `CGImage`) is public.
- `AutomationChildEnvironment`: the environment for an app another app launches.
- Automation's `native menus` with `separators: true` lists the menu bar's separators too, in their
  places, for a check that compares a whole menu bar (AIStudio's `Tools/menubar.py`).
  With `refresh: true` it reads each menu as opening it would (its delegate's `menuNeedsUpdate`,
  then validation), so SwiftUI's commands and dynamic submenus report their current titles,
  `enabled` and `checked`.
- The agent link's `protocolVersion` (1), `AgentProjectRoot`.
- The scene viewport's selection outline: `SceneDrawOptions.selection` (`SceneSelectionStyle`:
  the primary selection's colour, the rest of it, the hovered object's, widths in pixels, and the
  opacity of a hidden part), and `render(...primaryIDs:)` for the primary selection's parts. Every
  backend that traces the scene draws it; the inspection shadings keep their own marks. The scene
  shaders no longer tint selected and hovered objects.
- `RenderViewport.onPointerMove`: the pointer's local point as it moves over a viewport, nil when
  it leaves (hover picking); `PointerHandlers.init()` is public for elements of other modules.
- `ListRow.flash(_:)` and `EditableListRow.flash(_:)`: an accent highlight that fades, for a row
  whose item was chosen elsewhere; its duration is the theme's new `motion.flash`.
- Trees: `TreeRow` (`TreeRowVisibility`, `TreeRowMetrics`), a list row with an arrow, a level, a count
  and an eye, and `EditableListRow(arrowColumn:expanded:)` with `setExpanded` and `onToggle` for the
  row a tree hangs from.
- `SceneDrawOptions.hidden`, and `hiding:` on `OrbitCamera.pick`, `hit` and `SceneGPU.selectThrough`: objects a viewport
  leaves out while they stay in the scene, so hiding one prepares no geometry again.
- `Input.optionPressed` beside `shiftPressed` and `commandPressed`.
- `ScrollViewProxy.scrollTo` reaches a lazy stack's rows that are not built, by their item's id.
- Areas of an assembly: `Part(group: "Left arm/Forearm")` says where in the object a part belongs, for
  a tree of its parts, and `Assembly(_:groups:)` the order to list them in. `AssemblyDefinition.parts` lists the parts with their joint, group, mesh and
  size, and `AssemblyDefinition.objectID(of:in:)` names the scene object a placed assembly's part is
  drawn as. Files and recipes without groups are unchanged.
- Posing a figure: `LimbSolver` (inverse kinematics on an assembly's own controls: the values that
  bring a joint or a socket to a place, or nearest to it, and `LimbReach` with how far off it stays;
  `level:` keeps a foot's sole, `moved:` lets a dragged limb follow in proportion) and `RigControl(lowest: LinkedLimit(…))`, a
  lowest value that depends on another control (`AssemblyInstance.least(of:at:)`). Saved recipes open
  unchanged.
- `TimelineRuler` with `TimelineMark` (ticks, keys and a playhead), `Slider(tint:)` and `setTint`, the
  hues `.cyan`, `.coral` and `.gold`, and the icons `mirror`, `reset`, `key`, `keyFilled`, `expand`,
  `loop`, `playBack`, `figure` and `columns`. **Breaking:** a `switch` over `ThemeHue` or `ThemeIcon` needs the
  new cases.
- The icons `speaker` and `speakerOff`, for sound on and off. **Breaking:** a `switch` over `ThemeIcon` needs the
  two new cases.
- Automation: a button with an `accessibilityLabel` and the wrappers around it go by that label alone. A
  menu labelled "Rig" whose face says "Crowd" used to make a click on another "Crowd" ambiguous.
- Added: `PaneHeader` (a panel's 36 pt header row: title, detail, trailing control, hairline;
  `PaneHeaderMetrics`), `EditableListRow` (a `ListRow` with a `KindBadge` that renames in place),
  `MenuSectionHeader` and `Submenu` for `Menu`, `MenuPanel` and `.contextMenu { }` (with
  `MenuMetrics.submenuDelay`), and the `ThemeIcon` glyphs `play`, `pause`, `stepForward`,
  `stepBack`, `rewind`, `record`, `nodes`, `timeline`, `study`, `braces`, `zoomIn`, `zoomOut` and
  `minus`.
- Added: `Slider.onEditingChanged`; `ColorWell(_:supportsOpacity:label:onColorChange:)` with
  `onEditingChanged`, a control that opens the colour panel (`ColorWell` is now a `FormControl`);
  `NodeCard`, `NodeCardContent`, `NodeSocket`, `NodeWidget`, `NodeCardMetrics`, `NodeCardLayout` and
  `NodeCardDrawing` (cards and wires for node-graph editors, in a view or in a canvas of your own).
  `Submenu` places its panel through `PopoverLayer`'s new `attachment: .beside` and
  `passThrough` options instead of an anchor proxy.
- `Menu(title) { … }` and `.contextMenu { … }` in a `@Component` body: the title is reactive, and
  the items closure is a handler, armed on mount, made each time the menu opens. `Menu.items` and
  `ContextMenuElement.items` (settable), `Menu(_:)` and `contextMenu()` for items set later.
- A handler in a `@Component` body takes a method as well as a closure: by its label
  (`.onTapGesture(perform: self.open)`, `Menu("…", items: self.recentItems)`) or as the one argument
  of a modifier that takes one (`.contextMenu(self.recentItems)`, `.onSubmit(self.save)`). It is
  armed on mount like a closure; before, the reference stayed in the chain and failed to compile.
- `UIElementBuilder` takes an array of elements as an expression: `.contextMenu { self.items() }`.
- A drag can leave its window, as SwiftUI's does: `.draggable(url)` (a file `URL`) or
  `.draggable(text)` (a `String`), or any `DragExportable` payload, goes on as an AppKit drag once
  the pointer leaves the view, so a SwiftUI or AppKit view beside the tree, or another app, takes
  it; the drag in the tree then ends with no drop. Other payloads stay in the tree, as before.
  `UIHarness.exportDrag(at:)` does what the view does, for tests. `WindowContent` has a
  `dragExport` requirement, with a default.
- A `TextField` with no label (a search field, named by its prompt) starts its box at its own
  leading edge: before, a label's 12-point gap stayed in front of it. Unlabelled fields move 12
  points left and grow by as much; goldens with one change.

### Tools

- `python3 Tools/new-app.py <Name> [folder]`: a new app from `Templates/App`, with the Claude
  plugin installed for it.
- `Tools/test.py`, the parallel test runner, works in any Swift package (configured by an optional
  `Tools/test.json`); apps from the template have a copy, and `Tools/test-consumers.py` checks it.
  Selecting a class or a method runs only it (it ran its whole target when that target was not
  split); `alone` runs timing-sensitive classes after the parallel shards; `skip` leaves out
  targets `swift test` cannot run (tests that need Metal shaders only `xcodebuild` compiles, such
  as mlx-swift's), each with its reason.
- `python3 Tools/test-consumers.py`: the apps on the library, built, tested, smoke-checked and
  coverage-checked against a checkout; it warns when an app's copy of `Tools/test.py`,
  `coverage.py` or `mcp_client.py` differs from the library's.
- `test-consumers.py` takes an app's own steps from its `Tools/consumer.json` (build, environment,
  test, smoke, coverage; a commit to check rather than the working tree; a copy kept between runs
  for an app that builds slowly, its `.build` cloned once). It also finds an app whose manifest
  reads `METALGRAPHICS_PATH` (AIStudio), checks one folder per repository, and `--from NAME=FOLDER`
  checks another folder of an app, a worktree say.
- Apps from the template get the coverage check (`Tools/coverage.py`, `coverage.json`), the graph
  hooks in `.claude/settings.json`, and a smoke check of `state.save`/`state.restore`;
  `new-app.py` runs `Tools/test.py` and the coverage check. An app with no headless mode runs the coverage check
  live (`"launch": {"mode": "live"}` in its `coverage.json` entry). `Tools/mcp_client.py` takes a server
  entry in place of a name, for an app whose server comes from the plugin.
- The Claude plugin in `ClaudePlugin/` (marketplace: this repository).
- The Agent app launches and relaunches an app with its own build command and executable when it has them
  (`AgentAppModel.KnownApp.build`, `.executable`; saved entries without them still use `swift build --product` and
  `.build/debug/<App>`), and knows AIStudio beside the library (`../AIStudio`: `scripts/build-app.sh Debug`, then
  `build/AIStudio.app`). `agent.launchable` reports each one's `build` and `executable`.
- Automation's `act` takes `count` with a click (2 or 3: a double or triple click, the presses after the first
  carrying their click count, as AppKit's do), live and headless; so do the MCP server's `act` and the agent's
  `ui_act`.

### Fixed

- The viewport gave rough surfaces as much shine of the sky as smooth ones, and all surfaces a little more of the light that they scatter than there is. A matt black floor was up to
  12 times as bright as in the path tracer when seen at a flat angle, a light grey one up to 2.8 times. Floors of any roughness, black, grey and of metal, are within 8% of it now, from
  above and at a flat angle. **What was too bright gets darker:** matt floors, roads and soil, most of all far from the camera. Clear glass over a rough material no longer loses light.
- Under a picture of the sky the viewport lit a surface only from the one point of it that the surface faces or mirrors, and black where that is straight up: matt floors had between a sixth and nine tenths
  of the light that they have in a still, and a sun in the picture lit nothing. Things get the light of the whole picture now, and its sun is a lamp that casts shadows, lights smoke and glows through
  frosted glass. Grey and metal floors of any roughness are within 10% of a still, from above and at a flat angle, and pure black ones within 12%. **Scenes under a picture get brighter in the viewport.**
  A picture is made ready once, when it is first shown: 7 ms of the GPU and 4 MB for one of 4096 × 2048 (M4 Max).
- Varnished, wet and glass things have the light in the viewport that they have in a still, within 10% from above and at a flat angle (a light floor under frosted glass within 15%). A dull coat was up
  to 2.4 times as bright. **Clear glass in a scene without varnish or patterns showed nothing of what is behind it**, with a twentieth of the light of a still. Now glass bends what is seen through it,
  frost blurs it the more the farther away it is, lamps with a size and the sun of a sky picture shine through, and mirrors and varnish show what is behind glass too. **Looking through glass takes
  time:** at 1920 × 1080 five things of clear glass 1.9 instead of 0.6 ms, four frosted panes 4.5 instead of 1.0 and one that fills the picture 13 instead of 2.4 (M4 Max). Scenes without glass take as
  long as before. `docs/CoatsAndGlass.md`.
- A still lost more than half of the light in glass with much frost, and three quarters at a flat angle. All of it comes through now: **frosted glass gets brighter in renders.** Glass that stands on
  something no longer lets light in from below it, and its sides are no longer counted with the bounces, so a tumbler is not dark any more where one side lies behind many others. A sample of a picture
  with much glass takes 1.6 to 2.5 times as long for it.
- A sky in a file with a sun brighter than 65,504, as photographs of a clear sky have it, was read as infinitely bright there, and a render of a scene under it was black. It is cut off at that number now.
- A render met the sun in a picture of the sky only by chance. Under one as small as the real one, half a degree wide, it had white dots instead of sunlight and shadows, however many samples it
  took: a matt floor had grain of 19 times its own light after 64. Rays aim at that sun now, as they do at the lamps of a scene, and the floor has as little grain as under a lamp, 0.04 of its light.
  Hair, skin, smoke and what is behind it aim at it too, and so does a render under a sun too faint to be a lamp in the viewport, as in the many pictures that cut it off. On average the light is the
  same as before. **A sample takes longer under such a sun:** at 1920 × 1080 1.35 instead of 1.03 ms for a floor, 3.55 instead of 2.27 ms with 24 plain things on it and 15.0 instead
  of 13.0 ms with 24 patterned ones (M4 Max). Under a picture without a sun it takes up to 3% longer, since the shader has grown, and without a picture as long as before; what they show is the same.
  The sun behind frosted glass is still met by chance and leaves single bright pixels.
- A render met the light that polished metal, varnish or clear glass throws onto something else only by chance, from that sun and from small lamps. It left white dots, and more of them the longer a
  render took: 106 of 576,000 pixels around chrome, varnish and brushed metal after 256 samples, 1 now. A ray that has left something rough takes polished things for a little rough, so that it can aim
  at the lamp in them. **The light that they throw is as much as before and softer,** a glow where a flat mirror threw a sharp patch, and it gets sharper with more samples. The sun in a picture of the
  sky shines through clear glass onto what is behind it, where there was a dark shadow with dots in it. Lamps behind glass are as before: one with a size is met by chance, and one without
  does not shine through. What the camera sees directly and in mirrors is as before, and scenes without anything polished are the same to the bit. **A sample takes a little longer:** at 1920 × 1080 3.0
  instead of 2.8 ms with 24 things of chrome under a lamp and 3.6 instead of 3.4 ms in the sun, and with clear glass in the sun 5.0 instead of 4.2 ms for one thing of it and 7.7 instead of
  5.5 ms for twelve (M4 Max). The viewport takes as long as before.
- The light of a sky picture could come out black in the viewport and stay so, when any other texture was made just as the picture was made ready.
- A matt surface in the viewport showed the glint of a lamp on polished things beside it as a sharp bright spot, such as those of a car's rims on the road.
- Air that falls into an effect's box through an open side no longer makes itself faster and faster. A fire that was nearly out could break that way after half a
  minute, with fine cells above all, and its picture failed.
- `AirSolver.volume()` and `sample()` right after `restore(_:)` wait until all of what was kept is back.
- A path-traced sample is worked out in pieces of a few milliseconds, between which other work gets the GPU: when macOS stops one, it more often loses only itself, instead of
  resetting the GPU under every app. The picture is the same, and as fast. Such stops did not become rarer by it: they most likely come from the state that the Mac's GPU is in, and
  end when the Mac is restarted. What is known, and how to look: `docs/GPUStops.md`.
- Once macOS had stopped the GPU, an effect's air stood still for good, and its track gave the system's "MTL4CommandQueueErrorDomain error 1". What had been lost could stay in memory
  or get to the disk as if it were a picture. `EffectTrack` now goes on by itself from the last air that is whole, at most a second of the timeline before while that is in memory, and
  makes the lost pictures again, to the bit as without a stop. `AirMover` takes up its work again, too.
- A height map that was being read when macOS stopped the GPU could come out flat, and a sky black, without a word. They are read again now, up to twice, and so are the smaller sizes of any
  picture, which failed with "Image allocation failed." When all three tries are lost, `SceneImage(file:as:)` or the renderer that shows the picture throws "The GPU could not read this
  picture in 3 tries." Which calls of Core Image say nothing about a stop, for apps that use it: `docs/GPUStops.md`.
- Pictures of a window came slowly through the MCP server: `capture` of one of 1440 × 900 points, with two pixels to a point, took 5.5 s (M4 Max). The end of the answer was looked for
  from its beginning again after each piece of it that arrived. An answer is looked through once now, however long it is, and the same picture takes 0.18 s.
- A smoke check in memory (`eventually`, a condition on a command) gave up after as many frames as its timeout has, which go by in a moment, although the app was still working something
  out in the background. It now waits for as many real seconds, too.
- One click could run two views that lie over each other. A button and `onTap` act as the mouse goes down,
  `onTapGesture`, `onPress` and drags take the press, and each kind looked for its own topmost view: a click on a
  view with `onTapGesture` over a button ran both. A click is now for the topmost view that takes any of these and
  the views it sits in, never for what lies under it. A layer that is meant to let clicks through needs
  `.allowsHitTesting(false)`; one that only hovers still does. A right click runs no `onTap` under a cover either.
- A button in a clickable view clicked the view too, when one acted on the press (`Button`, a control, `onTap`) and
  the other on the release (`onTapGesture`): Pin in a session's row also opened the session, a double click on it
  also renamed it. One click now taps one view, the innermost that taps. **Breaking** for a view that relied on both:
  put both handlers on the same view (`.onTap { }.onTapGesture(count: 2) { }` with nothing between them). An
  `onTapGesture` on a `ListRow` or around a table still runs beside the row's action, so
  `ListRow(action: {}) { … }.onTapGesture { }` works as before, without the row's buttons opening it.
- A click on text beside its links goes to the view around it: a paragraph with a link in a clickable card did
  nothing there. A click that closes a control's popover no longer runs the `onTapGesture` of what is under it.
- Automation: a press by label or ID (`click`, `drag`, `mouseDown`, the click before `type`) no longer reports
  success when something else covers the target and takes it. It goes to a part that shows, scrolls the target
  clear, or fails with `element_covered` and the name of what is on top. A script that clicked a control under an
  open popover to close it presses Escape or a `point` instead.
- Automation and headless queries took an item of a submenu for hidden, since the menu's scroll view seemed to cut
  the panel beside it: `click` by its label did nothing. It is found and clicked by its label now.
- `OrbitCamera.pick` and `hit` found cloth and skinned meshes where they were made rather than where their
  motion had them: a click went through a cape, or missed a moving figure's arm.
- Once an app's own agent tools had used `AutomationHost.inProcess` (`AgentUITools`, an app's `ui_*` tools), every
  later `AutomationHost.settle()` of the app's commands waited for every window to go idle, up to 2 s: a window
  playing a video is never idle, so each such command could take the 2 s, and AIStudio's smoke run took three times
  as long. The backend `inProcess` makes is now used only while one of its requests runs; `settle()` outside them is
  what it was before.
- Automation's `act` on a live window that is not key (an app in the background, a screen that is locked) did
  what a real click there would not: a right click on a canvas (a `NodeGraph`'s menu) and the keys a tree takes only
  while its window is key went nowhere, as `Input.isWindowKey` was false. The window acted on is now the key window
  for its tree, as a click would make it; the pointer stays where it is.
- A stack laid out again because one child changed measured its other children again down their whole subtrees,
  and nested stacks ask a child at more proposals in a pass than the four `measure` kept, so each was measured
  again for every proposal above it: AIStudio's chat column measured its composer's row of buttons 115,000 times a
  pass, 20 ms of every scroll step that brought a row in. `measure` now keeps an element's answers for later passes
  until it is marked (`invalidateLayout(of:)` on it or inside it), sized, mounted again or re-measured by force,
  and holds up to 32 proposals a pass (`MeasureReuseTests`). AIStudio's `--perf-chats` scroll: p95 22 → 11 ms, no
  step over 16 ms (37 of 283 before); switching between kept chats 12 → 2 ms. See **Breaking** for custom
  elements.
- A `MarkdownText` list that reached "10." wrapped its "." onto a line of its own: the marker column was 16 pt
  whatever the markers. It is now as wide as the list's widest marker at each level, so the markers stay on one line
  and the texts line up; the immediate `markdownText` sizes it the same way.
- Scrolling a `ChatTranscript` of long Markdown replies: a row coming into view shaped its texts 128 times for a
  3 kB reply (71 now) and set a highlighted code block's tokens as one typesetter run each (4.5 ms for 22 lines of
  Swift, 0.6 now). A `MarkdownText` list item sets its text past its marker without an `HStack`, which measured the
  text at no width; neighbouring runs that shape alike (`ShapingSource`) are one stretch of the typesetter's
  string, each glyph still drawn as its own run. A scroll step that builds a reply's row takes 7–9 ms with its
  frame drawn, not 9–12 (release), and a streamed token shapes 5 texts, not 6
  (`TranscriptMeasureTests.testScrollingLongRepliesTopToBottom`). For a few hours (MetalGraphics#213) a stack
  asked for its ideal length also sized its children offered no length rather than the one they measured: that
  emptied a fixed-height frame's contents (AIStudio's preset cards) and is undone
  (`LayoutTests.testAStackOfferedNoHeightSizesAFramesContentAtItsHeight`).
- A lazy stack whose rows, built as it was positioned, measured unlike its estimate asked for a
  layout the pass then dropped, so the stack's length, what followed it and a `ChatTranscript`'s
  bottom stayed placed by the estimate until something else changed. A layout asked for inside a
  pass now runs another before the frame draws (`UIContext.layoutPassesPerFrame`, 4 at most),
  and the stack sizes only itself and its containers again.
- Replacing, inserting or removing children (`replaceChildren`, `insertChild`, `remove(at:)`,
  `setChild`, so every `@Component` branch swap and list row change, and a `NavigationStack`'s
  pages) laid the whole window out again; it now sizes only that element and its containers. A
  token streamed into a 2,000-turn `ChatTranscript` sizes 37 elements, not 284 (every built
  row), and takes about 0.95 ms rather than 1.36 (release, median of five runs).
- An icon button named by `.accessibilityLabel` or `.help` inside a `.contextMenu` or an `.onHover` showed in `audit` as
  an unlabeled control: the wrapper took presses of its own and had no text. With no text inside, a wrapper now takes
  the label of the control it holds; a click by that label still goes to the control.
- Escape in a field inside a native view (`NativeView`, `ui.nativeView`) never reached the window: the `MetalWindowView`
  took the field's unhandled `cancelOperation:` for the UI, so a SwiftUI `.cancelAction` button in the view didn't
  fire. A command from a view inside it now goes on up the responder chain.
- A `@Component` mounted while another thread wrote a model it reads kept the old value until the next write: it read the model while it was built and subscribed after. Its mount now reads its models again when any was written meanwhile (`ModelObservers.writes`).
- A right click on a MetalGraphics view makes it the window's first responder, as a left click does, so the menu it
  opens (a `.contextMenu`, a `NodeGraph`'s `menu`) takes ↓, Return and Escape.

- An app with a target named `Agent` can depend on the library: target names are unique across a
  package graph, and the Agent app's target is now `AgentApp` (its product, and so `swift run
  Agent` and `.build/debug/Agent`, keep the name `Agent`).
- `Tools/test.py` runs swift-testing tests declared at top level (`@Test func` outside a type):
  it never listed them, so a target of only such tests ran nothing, and it now runs them as one
  class per target, `<top level>`. A shard of swift-testing tests alone records its times too.
- A tooltip (`.help`) on a control that rebuilds its own row when pressed no longer crashes: the
  window can report a hover leave to a hit view after its owner is freed, so `HelpElement`,
  `Button`, `ListRow`, `Picker`, `ColorWell`, `ReferenceChip`, `Chart`, the mention popup and dock
  tabs hold their owner weakly in their hover callbacks.
- An app that dropped a `NativeViewHost` (a chat closing a web page, a chat surface released with
  its hosts) no longer crashes at the next hit test in the window: the host's container stayed in
  the window, hidden, and read the freed host. The container holds its host weakly, and the host
  takes it, with the app's view, out of the window when it goes.

### Breaking

- `RigOperator` has a new case, `.shape`: a `switch` over every case needs it.
- `SoundPlayer.track` is a `SoundTape`: cast it to `SoundTrack` for what only a machine has, such as its `run`.
- `SoundGroup` has a new case, `.fire`: a `switch` over it needs it or a `default`.
- `SoundLevel` makes sounds below 80 dB louder than before.
- The Vehicle rig is gone: `VehicleFrame`, `MachineFrame.car` and `MachineKind.vehicle`. `RigKind.vehicle` and its
  `MachineSettings` are still read, and draw nothing. Build a vehicle from a `Machine` with a `Chassis`
  (docs/Machines.md ▸ A vehicle).
- `MachinePart` has new cases (`bevels`, `chassis`, `wishbones`, `antiRollBar`, `rack`, `ground`, `differential`, `driver`): a `switch` over it needs them or a `default`
- `AssemblyNode` has a new case, `.material(PartMaterial)`: a `switch` over every case needs it.
- `SurfaceConstructionError` has a new case, `.tight(at:)`: a `switch` over every case needs it.
- `RigOperator` has an `.aim` case: a `switch` over it needs one more case. A joint may slide: code that reads
  `Joint.limits` or a drive as degrees checks `Joint.slides`.
- What a custom element's `sizeThatFits` answers is kept from one layout pass to the next until the element is
  marked (`context.invalidateLayout(of:)` on it or inside it), sized or mounted again: one that reads state it
  changes without marking keeps measuring as before the change. Mark it where the state changes.
- `WindowChrome` has a `.transparent` case: a `switch` over it needs one more case.
- `AppScene.Kind` has a `.settings` case: a `switch` over it needs one more case. Every app's menu bar has a Help menu
  (empty but for the system's search field), after Window: a check that compares a whole menu bar sees it.
- `NativeViewHost`'s default `scrolling` is `.automatic`, not `.view`: in a lazy list's rows (or an immediate scroll view) the wheel over the view now scrolls the list. Pass `scrolling: .view` to keep the old behaviour there.
- `MarkdownBlock.code(String)` is `.code(language:text:)`, and `MarkdownBlock` has `.task`, `.table`, `.rule` and `.image` cases; `MarkdownLinkEvent` has `.copiedCode`. A `switch` over either needs the new cases.
- The Renderer and the Editor left this repository (`../Renderer`, `../Editor`). `SwiftCodeModel`
  went with the Editor. The Agent app no longer launches them by name: add their folders.
- The smoke runner's command line moved into `SmokeMain`; `Sources/Smoke` calls it.
- Test support moved from `Tests/MetalGraphicsLibTests/Support` (and its symlinks) to
  `MetalGraphicsTesting`: a test file imports it.
- `ExternalItem` has a `.text` case, `NodeCardKind` a `.note` case and `NodeGraphEdit` a
  `.setValue` case: a `switch` over one of them needs the new case (`.text` comes only from
  drops, never from a paste).
