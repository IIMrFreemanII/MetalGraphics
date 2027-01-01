## graphify

This project has a knowledge graph at graphify-out/ with god nodes, community structure, and cross-file relationships.

Rules:
- For codebase questions, first run `graphify query "<question>"` when graphify-out/graph.json exists. Use `graphify path "<A>" "<B>"` for relationships and `graphify explain "<concept>"` for focused concepts. These return a scoped subgraph, usually much smaller than GRAPH_REPORT.md or raw grep output. Don't skip the graph for grep.
- graphify-out/ is not committed: when graphify-out/graph.json is missing, build it with `graphify update .` (AST only, no API cost), then query.
- Read graphify-out/GRAPH_REPORT.md only for broad architecture review or when query/path/explain do not surface enough context.
- After modifying code, run `graphify update .` to keep the graph current (AST-only, no API cost).

## Build

One SwiftPM package, no Xcode project; apps run with `swift run <App>`. The `MetalShaders` plugin (`Plugins/`) compiles `Sources/MetalGraphicsCore/Shaders/*.metal` into the core's `Bundle.module`; the demo's images are plain files in `Sources/Demo/Resources/`, loaded with `Image(name, bundle: .module)`.

## Performance

Before implementing or changing any feature in MetalGraphicsLib, Demo or ReactiveUIMacros, load the `performance` skill (`.claude/skills/performance/SKILL.md`) and apply its checklist. Report the change's per-frame cost (section 8 of the skill) in the final summary.

Benchmarks against SwiftUI live in `Benchmarks/` and run with `python3 Tools/bench/run.py` (`--matrix quick|full`; regression check: `--check` against `Benchmarks/baselines/`). Run them only when the user asks. How, what is measured, baselines: `docs/Benchmarking.md`.

## Hot reload

Debug builds reload Swift (via InjectionNext), shaders and the ReactiveUI macros live, and restore the selected tab from `UIStorage`, in the apps here and in apps in repositories of their own. Iterate that way instead of relaunching: `launch` with `hotReload: true` and `build: true`, then save. Setup, limits and what still needs a relaunch: `docs/HotReload.md`.

## Writing UI

The retained UI looks like SwiftUI and is not: a `@Component`'s `body` is read by a macro and never run, state writes are compiled into setters, nothing is diffed, and a body holds only the library's elements. Before writing or changing UI code in any target (a view, a `@Component`, an element class, a window, an immediate frame), load the `ui-authoring` skill (`.claude/skills/ui-authoring/SKILL.md`): which kind of code to write, the model, the SwiftUI habits that don't carry over, and what has actually gone wrong. Its examples compile and run in `SkillExamplesTests`; writing an element class: `docs/CustomElements.md`.

## Design system

Everything draws with a `Theme`. Never hard-code a UI colour; use a role. Translucent windows: `RetainedScene(..., chrome: .translucent)`. Tokens, switching, chrome, glass: `docs/DesignSystem.md`.

Before building or restyling any UI in MetalGraphicsLib, Demo, Editor or Storybook, load the `design-system` skill (`.claude/skills/design-system/SKILL.md`) and apply its checklist: match the design canvas "MetalGraphics Frosted Glass", reuse the library's components (every one has a story in the Storybook), never an app-local copy of one; take every colour, size and font from the theme. A component the design system has and the library lacks goes into the library, public, with the web version's props and a story. `DesignLintTests` fails on a colour written out; a deliberate one carries `// design: <reason>`. Name the board the change matches, and any departure from it, in the final summary.

## Storybook

A new or changed component gets its story in `Sources/Storybook/Stories`; `ComponentGoldenTests` keep a golden of each, light and dark, and `ParityTests` fail when a component of `DesignSystemWeb/meta.mjs` has no Swift story. Writing stories, the addons, keys and tests: `docs/Storybook.md`.

`ImmediateStorybook` is the same gallery in immediate mode (`ImmediateUI` only, held to its data-oriented rules). A component added to the Storybook gets its immediate story too; `ImmediateStorybookTests.ParityTests` fail otherwise. Guide: `docs/ImmediateStorybook.md`.

## Threading

Every window runs its frames on a thread of its own; the main thread handles AppKit. What runs where, how the two post to each other, and the rules for code in a tree: `docs/Threading.md`. An AppKit view inside the UI (`NativeView`, `ui.nativeView`): `docs/NativeViews.md`.

## Docking

`DockArea`, `DockSpace`, `DockWindows`; what survives a move between windows: `docs/Docking.md`.

## UI tests

Check UI changes with the headless tests (the `ui-tests` skill, `.claude/skills/ui-tests/SKILL.md`): no window, synthetic input, fake clock, golden PNGs, seconds per run. `MetalGraphicsLibTests` tests trees with `UIHarness`. `DemoTests` runs the whole app in memory with `HeadlessApp` (`docs/HeadlessApp.md`); give a feature an end-to-end test there. Launch the real app only for what neither covers (real `NSEvent`s, AppKit windowing, real threads, hot reload, frame pacing) and for a final check.

Run the tests the change can break, not everything. The whole suite, or several targets, run with `python3 Tools/test.py` (`Tools/test.py StorybookTests DemoTests` for some): it builds once, then runs shards in parallel processes, each with its own globals and temporary folder. About a minute for everything, against about 8 minutes for the serial `swift test`. It exits 1 on any failure; a failing shard keeps its log and temporary folder (snapshot diffs). `--plan` shows the shards. Use plain `swift test --filter` for one class or test. A test or picture that fails with "macOS stopped the GPU" is most likely not at fault: `docs/GPUStops.md`. `Tools/test.py` is also every app's runner (`Templates/App/Tools` has a byte-identical copy and a `test.json`; `Tools/test-consumers.py` warns when an app's copy differs). By what the change touches:

| Change | Run |
|---|---|
| Inside one widget (a caret, a row's look) | its test file, the story test file of its group (`--filter ImmediateStorybookTests.ControlStoryTests`, or the retained one), smoke (`swift run Smoke --app <App>`, or `--filter <App>Tests.SmokeTests`). About a minute. |
| Immediate frame passes (layout, draw, input routing, scroll, hashing) | the above, all of `ImmediateUITests`, the release budgets (`ImmediateBudgetTests\|ImmediatePassBenchTests`, serially: they time themselves). |
| `MetalGraphicsCore` (text, theme, renderer, input) | everything, `python3 Tools/test.py`: every UI sits on it. |
| Retained UI only | `python3 Tools/test.py MetalGraphicsLibTests StorybookTests`, smoke. |
| Public API, a product's behaviour, `Templates/App` or the plugin's MCP server | the above, and `python3 Tools/test-consumers.py`: `Examples/*`, the apps beside this repository (the Renderer, the Editor, AIStudio) and a freshly scaffolded app, built, tested and smoke-checked against this checkout (about 10 minutes, 5 of them AIStudio's, by the steps in its `Tools/consumer.json`; `--only` picks some). |

The release budgets run only for changes to per-frame passes or that add per-frame work. A live check through MCP only for a visual change or what headless tests cannot reach. A new test is run against the old code (red, then green) only when the bug is subtle. The repo has no CI, so name what was not run in the summary.

## Renderer and Editor

Both live in repositories of their own beside this one since December 2026 (`../Renderer`, `../Editor`; GitHub `IIMrFreemanII/Renderer` and `IIMrFreemanII/Editor`; `docs/ConsumerProjectsPlan.md`), built on this library by path. `EditorCore` (the editor's UI-free model, and the LSP client the agents' code tools use) and `MetalGraphicsRendering` (the scene renderer) stay here; `EDITOR_SLOW_TESTS=1` runs `EditorCore`'s LSP tests against the real sourcekit-lsp. A change to public API is checked against them with `python3 Tools/test-consumers.py`. A change an app must follow (a removed or renamed public API, a product split) gets a line under **Breaking** in `CHANGELOG.md`.

## Text editor

`TextEditor` (styled, editable text on a `TextDocument`; only the lines in view are shaped): `docs/TextEditor.md`.

## Node graph

`NodeGraph` (node cards and wires, panned, zoomed and wired, with groups, Reroutes, collapsed cards, run states, previews and a minimap; controlled: edits go to the app through `onEdit`; the `graph.*` commands): `docs/NodeGraph.md`.

## Media views

`ImageViewer` (zoom, pan, compare), `MaskPainter` (an inpainting mask), `MediaPlayer` (audio drawn, video through AVKit), `Waveform` and `SpectrumView` (what is heard, by frequency); the `image.*`, `mask.*`, `media.*` commands: `docs/MediaViews.md`.

## Immediate mode

`ImmediateUI` is a second UI on `MetalGraphicsCore`: the app's code runs every frame. It never imports `MetalGraphicsLib`. It is written data-oriented (flat columns of plain values, indices, linear passes, no allocation in steady state): keep it so, and keep `ImmediateBudgetTests` and `ImmediatePassBenchTests` green in release builds. Guide: `docs/ImmediateMode.md`; porting the rest of the retained UI: `docs/ImmediateParityPlan.md`.

## Charts

Both UIs draw charts with one engine (`MetalGraphicsCore/Charts`). Colours from the theme's `chart` palette (`.chart(i)`, `.chartRamp`). Every chart is reachable through the `chart.*` commands by its title. Guide, costs and limits: `docs/Charts.md`.

## Profiler

Build with `MG_PROFILER=1 swift build --scratch-path .build/profiler --product <App>`; `swift run Profiler` attaches to such a build. Without the flag the call sites (`Profiler.zone("name") { … }`, `begin`/`end`, `counter`, `redraw`, `withCause`) compile to nothing. Zone budgets in tests: `python3 Tools/test.py --profiler <targets>`. A new pass worth timing gets a zone named after it. Guide, format, costs: `docs/Profiler.md`.

## App graph

`AppGraph` turns a running app into a queryable graph, built on demand with no per-frame cost. A new model or panel adds its nodes in a provider. Model, queries, costs, providers: `docs/AppGraph.md`.

## Machines

An assembly may hold a `Machine { … }`: gears, cranks, springs, clutches and cylinders that move by the forces in them. The solver is `MetalGraphicsMachines` (CPU, doubles, `-O` in debug builds too, nothing allocated per step); the recipe, `Gear` and `Solids` are in `MetalGraphicsRendering`. Guide and tests: `docs/Machines.md`.

`MetalGraphicsSound` makes their sound from what the solver writes down, and that of fire from its heat (`SoundTrack`, `FireTrack`, `SoundScene`, `SoundStream`), measures it and writes WAV and MP4 files; beside the frame, on the app's own threads: `docs/Sound.md`.

## Solid bodies

`MetalGraphicsPhysics` holds two worlds of solid things, both a `SolidWorld`: `BodyWorld` (small steps with soft contacts on the GPU, up to 65,536 bodies, cloth, soft bodies and balloons: every new scene) and `RigidWorld` (scenes saved before it, and workcells; it stays as it is). The same bodies and pushes must give the same bits, however one gets to a tick, and a scene without anything new keeps its bits: what is new in a kernel that every scene runs has a text of its own, function and kernel (a flag known at compile time is not enough). The shaders are `Shaders/{Bodies,Contacts,Exact,Joints,Links,Press,Ties}.metal`, `Shaders/{Cloth,ClothThings,ClothSharp}.metal` for cloth, `Shaders/{Soft,Rubs,Gas}.metal` for what is soft or blown up, and `Shaders/Weave.metal` for cloth on joints; the sums of all but exact shapes, ties, cloth, soft bodies and joints that are solved at once are once more in Swift, as `BodyReference` in the tests: change both together, and keep to what the translator for NVIDIA GPUs knows. What moves by itself, exact shapes, joints and ropes (`LinkPlan`, `BodyRope`, `RopeMesh`, `ObjectRope`), cloth (`BodyCloth`, `BodyCover`, `BodyTrain`, `ClothPasses`; its mesh: `ObjectCloth`, `SheetMesh`, `SoftSurface`, `SurfaceWays`, `FinerSurface`, `HullMesh`), soft bodies and balloons (`BodySoft`, `ClothGas`; their mesh: `ObjectSoft`, `SoftFilling`), ties, and a car or anything else with a solver of its own among them (`BodyGuest`, `VehicleGuest`), measurements, limits, rules: `docs/Physics.md`. A change to it runs `python3 Tools/test.py MetalGraphicsPhysicsTests MetalGraphicsGeometryTests.RopeMeshTests MetalGraphicsRenderingTests.ObjectRopeTests MetalGraphicsRenderingTests.Rigid MetalGraphicsRenderingTests.WaterBodiesTests MetalGraphicsRenderingTests.VehicleGuestTests`, `python3 Tools/headless.py test MetalGraphicsPhysicsTests`, and in the Renderer `RendererTests.RigidPlaybackTests RendererTests.BodyPlaybackTests RendererTests.BodySettingsTests RendererTests.BodyCastTests RendererTests.PushingThingsTests RendererTests.CarAmongBodiesTests`. Cloth also runs `MetalGraphicsGeometryTests.TrianglesTests MetalGraphicsGeometryTests.SurfaceWaysTests MetalGraphicsGeometryTests.FinerSurfaceTests MetalGraphicsGeometryTests.HullMeshTests MetalGraphicsRenderingTests.ObjectClothTests`, and in the Renderer `RendererTests.Cloth`. Soft bodies and balloons also run `MetalGraphicsGeometryTests.SoftFillingTests MetalGraphicsRenderingTests.ObjectSoftTests`, and in the Renderer `RendererTests.Soft`. A new kind of scene, or a change to what stands between which barriers, runs once with `METAL_ORDER=reverse` on the stand-in (`docs/Physics.md` ▸ How it is checked). Pieces and copies as bodies (`MeshPieces`, `SharedFaces`, `ObjectPieces`, `CopyPlaces`) also run `MetalGraphicsGeometryTests.MeshPiecesTests MetalGraphicsGeometryTests.SharedFacesTests MetalGraphicsRenderingTests.ObjectPiecesTests MetalGraphicsRenderingTests.CopyTrackTests MetalGraphicsRenderingTests.TurnedCopyTests`. `MetalGraphicsSimulation` is what it shares with air, water and hair (work in pieces, kernels, distances): a change to that also runs `MetalGraphicsEffectsTests MetalGraphicsHairTests`.

## Shapes

`RigOperator.shape` moves the points of an assembly's part by data of its surface: faces, lids, soft parts without bones. `ShapeBlend` (`MetalGraphicsGeometry`) works the points out on the CPU, only when an amount changes; relief on what bends is cut once at rest and taken along on the GPU (`reliefBends`, `reliefPose` in `Studio.metal`). `RigOperator.look` sets the `driven` numbers of a part's material the same way: the program keeps its length and only that material is written. A scene where nothing bends must keep its pictures bit for bit. Guide, costs: `docs/Shapes.md`. A change to it runs `python3 Tools/test.py MetalGraphicsGeometryTests.ShapeBlendTests MetalGraphicsRenderingTests.AssemblyShapeTests MetalGraphicsRenderingTests.DrivenMaterialTests MetalGraphicsRenderingTests.ReliefTests`, and in the Renderer `RendererTests.FaceRigTests`.

## Hair

`MetalGraphicsHair` holds hair as data and makes it from a graph of nodes (`GroomGraph`, `GroomCook`, `Shaders/Groom.metal`; the graph itself is `MetalGraphicsNodes`), moves it along a timeline (`HairMotion`, `Shaders/HairSolver.metal`, in Swift too: `HairKernel`), and draws nothing; `MetalGraphicsRendering` traces it (`Shaders/HairFibre.h`, `Shaders/Hair.h`, `SceneHair`) and grows it on objects (`SceneGroom`, `GroomRoom`). A scene without hair must keep its pictures bit for bit, and the same groom must give the same bits. Guide, measurements: `docs/Hair.md`. A change to it runs `python3 Tools/test.py MetalGraphicsHairTests MetalGraphicsRenderingTests.HairTracingTests MetalGraphicsRenderingTests.SceneGroomTests`, and to `Studio.metal` or `SceneGPU` also `MetalGraphicsRenderingTests`.

## Skies and lamps

`StudioWorld` lights a scene from all sides: a picture, or one that is worked out from a few numbers (`MadeSky`: `StudioSky`, soft boxes; `DaySky` in `MetalGraphicsEffects`, the sky by the hour with the light of its sun). `SceneLight.angle` and `radius` give a lamp a size, `StudioWorld.backdrop` is what only a camera sees, `StudioWorld.mist` haze, mist or fog over the whole scene; Metal draws none of them yet and names them. Scenes without them are saved as before. `SceneLamps.swift` holds the other things that a lamp does and where it stands (on things and their copies), `LampBeam.swift` measured beams and the colour of a temperature; only the path tracer on NVIDIA GPUs draws most of it. `StudioWorld.photo` (`ScenePhoto.swift`) is a photograph or a film that things are laid over, and `SceneObject.standsIn` says that an object is there for something in it; Metal draws neither. Guide, checks, limits: `docs/Skies.md`. A change to it runs `python3 Tools/test.py MetalGraphicsEffectsTests.DaySkyTests MetalGraphicsRenderingTests.MadeSkyTests MetalGraphicsRenderingTests.SceneTests MetalGraphicsRenderingTests.LampBeamTests MetalGraphicsRenderingTests.SceneLampsTests MetalGraphicsRenderingTests.ScenePhotoTests MetalGraphicsRenderingTests.SceneLightingGPUTests`.

## Surfaces with layers

`SurfaceLayers` adds coloured varnish, flakes, thin films, a second shine, clay, what is in glass (its depth, thin sheets, parted colours) and holes to a material, most with a socket of its name; only the path tracer on NVIDIA GPUs draws them, Metal leaves them out and its pictures stay bit for bit.
Guide, ranges, files: `docs/Surfaces.md`. A change to it runs `python3 Tools/test.py MetalGraphicsRenderingTests.SurfaceLayersTests MetalGraphicsRenderingTests.FilledAndHoledTests MetalGraphicsRenderingTests.LayeredPresetTests MetalGraphicsRenderingTests.MaterialSurfaceTests MetalGraphicsRenderingTests.ClothAndSkinTests`.

## Varnish, water and glass

The viewport (`light()` in `Studio.metal`) shows coats and glass within about 10% of a still (`studioPath`), judged by the light of large surfaces from above and at a flat angle. A scene without coats, glass and patterns must keep its pictures bit for bit. How, measurements, costs, limits: `docs/CoatsAndGlass.md`. A change to either runs `python3 Tools/test.py MetalGraphicsRenderingTests`.

## Effects

`MetalGraphicsEffects` works out air that carries smoke and heat, and burns fuel, on the GPU (`AirSolver`, `Shaders/Air.metal`) and holds how an effect is made (`EffectGraph`, a graph of `MetalGraphicsNodes`) and what is kept of it along a timeline, in memory and on disk (`EffectTrack`, `EffectMemory`, `EffectStore`). It draws nothing; `MetalGraphicsRendering` shows it (`Shaders/Volume.h`, `SceneSmoke`). The same box and steps must give the same bits, and a scene without effects must keep its pictures bit for bit. Guide, measurements, limits: `docs/Effects.md`. A change to it runs `python3 Tools/test.py MetalGraphicsEffectsTests MetalGraphicsRenderingTests.AirSmokeGPUTests MetalGraphicsRenderingTests.AirFireGPUTests`, and to `Studio.metal` or `SceneGPU` also `MetalGraphicsRenderingTests`.

## Quads along the form

`Geometry.inQuads(edge:along:around:)` asks for a closed surface in quads whose rows follow a recipe's curves and axes; `Geometry.laid()` and `Assembly.laid()` do the work where the recipe's result is read, never in a frame. The solver is `MetalGraphicsQuads` (CPU, doubles, `-O` in debug builds too, the same bits every run). Guide, limits, measurements: `docs/QuadLayout.md`. A change to it runs `python3 Tools/test.py MetalGraphicsQuadsTests MetalGraphicsRenderingTests.QuadLayoutTests`, and in the Renderer `RendererTests.HipBoneTests`.

## Operations on a mesh

`MetalGraphicsGeometry` holds a polygon mesh in flat arrays (`PolyMesh`) and works out lists of operations on it (`GeometryGraph`, `GeometryCook`); the graph itself is `MetalGraphicsNodes`, which effects use too, so a change to it runs their tests as well; `SceneObject.operations` keeps a list in a scene, `Geometry.operations { MeshStep(…) }` calls the same steps in a recipe. No Metal, never in a frame, never on the main thread; the same list must give the same bits, and scenes without operations are saved and drawn as before. Guide, how to add a step, limits: `docs/Operations.md`. A change to it runs `python3 Tools/test.py MetalGraphicsGeometryTests MetalGraphicsRenderingTests.ObjectOperationsTests MetalGraphicsRenderingTests.OperationRecipeTests`, and in the Renderer `RendererTests.OperationCommandTests`.

## Agent module

The Renderer's and the Storybook's Claude agents run on `MetalGraphicsAgent` (Foundation only) and `MetalGraphicsAgentUI` (the chat panel). An app adopts it with an `AgentSessionHost` and an `AgentPanelHost`. Guide: `docs/AgentModule.md`; tools plan: `docs/AgentToolsPlan.md`.

## App shell

`RetainedApplication.run(scenes:launch:…setup:menus:)`: scenes (`.group`, `.single`, `.settings`, `withMinimumSize`), the menu bar an app fills (`AppMenuBar`: standard items by `StandardItem`, `addMenu`, live `addCommand(…enabled:checked:title:)`, dynamic submenus and sections that `native menus` sees), `Windows.setTitle(_:edited:for:)`, `AppLaunch` (`.headless`), lifecycle hooks. Menus are AppKit, validated when they open: no per-frame cost. `docs/AppShell.md`; tests in `RetainedApplicationTests`.

## Apps on the library

Apps built on MetalGraphics live in repositories of their own beside this one and depend on it by path (`../MetalGraphics`) while developing. Plan and status: `docs/ConsumerProjectsPlan.md`. What Claude needs in such an app ships as the Claude plugin in `ClaudePlugin/` (marketplace: `.claude-plugin/marketplace.json`): the skills `ui-authoring`, `design-system`, `ui-tests`, `performance`, `app-control`, written for an app author (library paths as `<MetalGraphics>/…`), and an MCP server built from the app's own package. This repository's `.claude/skills` of the same names point at those and add what holds only here: guidance for app authors goes in the plugin, library-only guidance here. `ClaudePluginTests` checks the plugin's paths and links. Apps' tests and smoke checks use the products `MetalGraphicsTesting`, `MetalGraphicsSmoke` and `MetalGraphicsSmokeInProcess`. A new app starts from `Templates/App` with `python3 Tools/new-app.py <Name> [folder]` (default `../<Name>`): it copies and names the template, installs the Claude plugin for it (`--no-plugin` skips that), commits, builds, and runs its tests and smoke checks (about 30 s). A change to the template is checked by scaffolding one.

## Automation

For interactive app control and offscreen MCP testing, read [.claude/skills/app-control/SKILL.md](.claude/skills/app-control/SKILL.md). `.mcp.json` registers the server (`mcp__metalgraphics__*` tools); build the desired app, or `launch` with `build: true`. After a code change, `relaunch` the session: it rebuilds and comes back with its state. Read an action's `changes`, wait with `until`/`wait`, check layout with `audit` and idle/frame cost with `perf` before taking screenshots. Public integration and tool examples are in [docs/Automation.md](docs/Automation.md).

Every feature in Demo, Storybook, ImmediateStorybook, Agent or Profiler ships with MCP support in the same change: its actions and state as registered `command` operations (the UI's own paths, one undo step per edit), its controls reachable by label (text, a field's prompt, or `.help` on an icon), a line in `docs/Automation.md` and the app-control skill, and a test through the commands or `HeadlessAutomation`. Give it a smoke check in its app's suite in `Sources/SmokeChecks` (a `Scenario` of steps in a result builder, or a JSON file in `Tests/SmokeScenarios/<App>`) and run `swift run Smoke` (all five apps headless through MCP, ~6 s; in memory: `swift test --filter SmokeTests`) with the tests. Writing checks, isolation, workers: `docs/Smoke.md`. Check it live through MCP (`Tools/mcp_client.py`); `uidrive` only for real `NSEvent`s and AppKit windowing.
