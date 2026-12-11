## graphify

This project has a knowledge graph at graphify-out/ with god nodes, community structure, and cross-file relationships.

Rules:
- For codebase questions, first run `graphify query "<question>"` when graphify-out/graph.json exists. Use `graphify path "<A>" "<B>"` for relationships and `graphify explain "<concept>"` for focused concepts. These return a scoped subgraph, usually much smaller than GRAPH_REPORT.md or raw grep output.
- If graphify-out/wiki/index.md exists, use it for broad navigation instead of raw source browsing.
- Read graphify-out/GRAPH_REPORT.md only for broad architecture review or when query/path/explain do not surface enough context.
- After modifying code, run `graphify update .` to keep the graph current (AST-only, no API cost).

## Build

One SwiftPM package (`Package.swift`), no Xcode project: `swift build`, `swift run Demo` (the demo app, a bare executable), `swift run Editor` (the Swift editor), `swift run Storybook` (the component gallery), `swift run Profiler` (the profiler), `swift test`. Targets live in `Sources/` (`MetalGraphicsCore`, the renderer, text, theme, input and UI-free models every UI shares; `MetalGraphicsLib`, the retained UI on it, which re-exports it; `Demo`, `Editor`, `Storybook`, `Profiler`, `ProfilerRuntime`, `ProfilerModel`, `EditorCore`, `SwiftCodeModel`, `ReactiveUI`, `ReactiveUIMacrosPlugin`) and `Tests/`; `Tools/` holds `uidrive` and `layoutchecks`. The `MetalShaders` plugin (`Plugins/`) compiles `Sources/MetalGraphicsCore/Shaders/*.metal` into the core's `Bundle.module`; the demo's images are plain files in `Sources/Demo/Resources/`, loaded with `Image(name, bundle: .module)`. Opening `Package.swift` in Xcode works too.

## Performance

Before implementing or changing any feature in MetalGraphicsLib, Demo or ReactiveUIMacros, load the `performance` skill (`.claude/skills/performance/SKILL.md`) and apply its checklist. Report the change's per-frame cost (section 8 of the skill) in the final summary.

Benchmarks against SwiftUI live in `Benchmarks/` (two apps drawing the same screens, `BenchKit` measuring both) and run with `python3 Tools/bench/run.py` (`--matrix quick|full`, report in `docs/Benchmarks.md`). Frame-touching changes run the regression check, `python3 Tools/bench/run.py --check`, against `Benchmarks/baselines/`. How, what is measured, baselines: `docs/Benchmarking.md`.

## Hot reload

Debug builds reload Swift (via InjectionNext), shaders and the ReactiveUI macros live, and restore the selected tab from `UIStorage`. Setup, limits and what still needs a relaunch: `docs/HotReload.md`.

## Writing UI

The retained UI looks like SwiftUI and is not: a `@Component`'s `body` is read by a macro and never run, state writes are compiled into setters, nothing is diffed, and a body holds only the library's elements. Before writing or changing UI code in any target (a view, a `@Component`, an element class, a window, an immediate frame), load the `ui-authoring` skill (`.claude/skills/ui-authoring/SKILL.md`): which kind of code to write, the model, the SwiftUI habits that don't carry over, and what has actually gone wrong. Its examples compile and run in `SkillExamplesTests`; writing an element class: `docs/CustomElements.md`.

## Design system

Everything draws with a `Theme` (frosted glass, light and dark, following the system): colour roles as `float4` (`.secondaryLabel`, `.selection`), glass materials by role (`.glass(.popover)`), JetBrains Mono type (bundled; `.system` draws it), radii. Never hard-code a UI colour; use a role. Translucent windows: `RetainedScene(..., chrome: .translucent)`. Tokens, switching, chrome, glass: `docs/DesignSystem.md`.

Before building or restyling any UI in MetalGraphicsLib, Demo, Editor or Storybook, load the `design-system` skill (`.claude/skills/design-system/SKILL.md`) and apply its checklist: match the design canvas "MetalGraphics Frosted Glass", reuse the library's components (`ListRow`, `KindBadge`, `ThemeIcon`, `Form`, `FindBar`, `Menu`, `Tooltip`/`.help`, `Sidebar`, `DockTabBar`, `.glass(role)`… every one has a story in the Storybook), never an app-local copy of one; take every colour, size and font from the theme. A component the design system has and the library lacks goes into the library, public, with the web version's props and a story. `DesignLintTests` fails on a colour written out; a deliberate one carries `// design: <reason>`. Name the board the change matches, and any departure from it, in the final summary.

## Storybook

`swift run Storybook` is a gallery of every design-system component, as Storybook is for the web: stories by group, a canvas in light, dark or both side by side, and addon panels for Controls (the args, edited live), Actions, Source, an Inspector of the element tree and Interactions (play functions driven by real pointer events), plus a Docs page per component. A new or changed component gets its story in `Sources/Storybook/Stories`; `ComponentGoldenTests` keep a golden of each, light and dark, and `ParityTests` fail when a component of `DesignSystemWeb/meta.mjs` has no Swift story. Writing stories, the addons, keys and tests: `docs/Storybook.md`.

`swift run ImmediateStorybook` is the same gallery written from the ground in immediate mode (`Sources/ImmediateStorybook`, `ImmediateUI` only, held to its data-oriented rules): every component's stories with the retained names, args and play functions, the same panels, the same `storybook.*` MCP commands. A component added to the Storybook gets its immediate story too; `ImmediateStorybookTests.ParityTests` fail otherwise. Guide: `docs/ImmediateStorybook.md`; how it was built: `docs/ImmediateStorybookPlan.md`.

## Threading

Every window runs its frames on a thread of its own; the main thread handles AppKit. What runs where, how the two post to each other, and the rules for code in a tree: `docs/Threading.md`.

## Docking

Panels dock, split, tab and float in a `DockArea`, and become windows of their own when dragged out (`DockSpace`, `DockWindows`). The model, what runs where, what survives a move between windows, and the two window looks: `docs/Docking.md`.

## UI tests

Check UI changes with the headless tests (the `ui-tests` skill, `.claude/skills/ui-tests/SKILL.md`): no window, synthetic input, fake clock, golden PNGs, seconds per run. `MetalGraphicsLibTests` tests trees with `UIHarness`. `DemoTests` runs the whole app in memory with `HeadlessApp`: its real scenes, several windows, `openWindow`, dock windows and relaunch, driven by label (`tap("Form")`). See `docs/HeadlessApp.md`. Give a feature an end-to-end test there. Launch the app with `drive-app` only for what neither covers (real `NSEvent`s, AppKit windowing, real threads, hot reload, frame pacing) and for a final check.

Run the tests the change can break, not everything. The whole suite, or several targets, run with `python3 Tools/test.py` (`Tools/test.py StorybookTests DemoTests` for some): it builds once, then runs `swift test --skip-build --filter` in parallel processes, each with its own globals and temporary folder, packed from the last full run's times (`.build/test-times.json`, seeded by `Tools/test-times.json`). About a minute for everything (55 s at `-j 12`, 75 s at `-j 8` on 16 cores, plus the build), against about 8 minutes for the serial `swift test`. It prints one summary and exits 1 on any failure; a failing shard keeps its log and temporary folder (snapshot diffs). `--plan` shows the shards. Use plain `swift test --filter` for one class or test. By what the change touches:

| Change | Run |
|---|---|
| Inside one widget (a caret, a row's look) | its test file, the story test file of its group (`--filter ImmediateStorybookTests.ControlStoryTests`, or the retained one), smoke (`swift run Smoke --app <App>`, or `--filter <App>Tests.SmokeTests`). About a minute. |
| Immediate frame passes (layout, draw, input routing, scroll, hashing) | the above, all of `ImmediateUITests`, the release budgets (`ImmediateBudgetTests\|ImmediatePassBenchTests`, serially: they time themselves). |
| `MetalGraphicsCore` (text, theme, renderer, input) | everything, `python3 Tools/test.py`: every UI sits on it. |
| Retained UI only | `python3 Tools/test.py MetalGraphicsLibTests StorybookTests`, smoke. |

The release budgets run only for changes to per-frame passes or that add per-frame work. A live check through MCP only for a visual change or what headless tests cannot reach. A new test is run against the old code (red, then green) only when the bug is subtle. The repo has no CI, so name what was not run in the summary.

## Editor app

`Editor` (`swift run Editor [folder]`) is a Swift code editor on the library: a navigator, a tab per file (dock panels), open and save, find and replace, quick open, go to line, brackets, pairs and indentation, build/run/test with a console and a Problems list, files reloaded as they change on disk, an outline and folding from swift-syntax (`SwiftCodeModel`, the only target linking its parser), and sourcekit-lsp: completion, hover, go to definition, live diagnostics (`EditorCore/LSP`, `EDITOR_SLOW_TESTS=1` runs it against the real server). `EditorCore` holds its UI-free model (Foundation only, `EditorCoreTests`); `EditorTests` drives the app headlessly over a temporary package. `uidrive --app Editor` drives the real one. Structure, keys, limits: `docs/Editor.md`.

## Text editor

`TextEditor` is multi-line, styled, editable text on a `TextDocument`: code (with `SwiftStyler`), markdown, a console. Only the lines in view are shaped and drawn; input methods work across the window's thread. The layers, indexing, incremental styling, attachments, wakes and costs: `docs/TextEditor.md`.

## Immediate mode

`ImmediateUI` is a second UI on `MetalGraphicsCore`: the app's code runs every frame and
describes what is on screen (`AppScene(_:id:mode:frame:)`, `ui.vstack { ui.text(…); if ui.button(…) {…} }`).
It never imports `MetalGraphicsLib`. It is written data-oriented (flat columns of plain values,
indices, linear passes, no allocation in steady state): keep it so, and keep
`ImmediateBudgetTests` and `ImmediatePassBenchTests` green in release builds. Guide:
`docs/ImmediateMode.md`; plan and benchmark comparison: `docs/ImmediateModePlan.md`; what is
the port of the rest of the retained UI (icons, effects, pickers, canvas, navigation, windows, gestures): `docs/ImmediateParityPlan.md`.

## Charts

Both UIs draw charts with one engine (`MetalGraphicsCore/Charts`, `ChartEngine`): the retained
`Chart { LineMark(…); BarMark(…) }` and the immediate `ui.chart("CPU") { c in c.line(…) }`, a marks
grammar (line, area, bar, rect, point, rule, sector), hover, zoom, pan, brush, legend toggles,
morphs, and decimated live series of 100k+ points. Colours from the theme's `chart` palette
(`.chart(i)`, `.chartRamp`). Every chart is reachable through the `chart.*` commands by its title.
Guide, costs and limits: `docs/Charts.md`; the design: `docs/ChartsPlan.md`.

## Profiler

A profiler of our own. Built with `MG_PROFILER=1` (`MG_PROFILER=1 swift build --scratch-path .build/profiler --product <App>`), every app records zones in its frame passes, GPU pass times, redraws with their causes, element trees, allocations and stack samples. `swift run Profiler` attaches to such a build (or launches one, or opens a `.mgtrace`) and shows a frame strip, a timeline per thread, a flame graph and stats, a redraw heatmap, allocations and a compare. Without the flag the call sites (`Profiler.zone("name") { … }`, `Profiler.begin`/`end`, `counter`, `redraw`, `withCause`) compile to nothing; the recording machinery is `ProfilerRuntime`, a recording read back is `ProfilerModel` (`ProfileCapture.record { … }` budgets zones in tests, run with `python3 Tools/test.py --profiler <targets>`). A new pass worth timing gets a zone named after it. Guide, format, costs: `docs/Profiler.md`; plan: `docs/ProfilerPlan.md`.

## App graph

`AppGraph` turns a running app into a graph an agent queries like graphify (`query`, `explain`, `path`, `report`): the Renderer's scene, its chat's turns and tool calls, the windows' labelled controls, dock panels and frame stats, built on demand with no per-frame cost. The Renderer's chat agent reads it through the `graph_*` tools and a `<graph>` block per message, and automation through `graph.*` commands. A new model or panel adds its nodes in a provider. Model, queries, costs, providers: `docs/AppGraph.md`.

## Agent module

The Renderer's and the Storybook's Claude agents run on one module: `MetalGraphicsAgent` (Foundation only: the session that runs the `claude` CLI, tools and modes, the permission gate for Claude Code's built-in tools, file checkpoints, app events, relaunch and resume, inline edits and actions, the chat model) and `MetalGraphicsAgentUI` (the retained chat panel). An app adopts it with an `AgentSessionHost` and an `AgentPanelHost`. Every app on it has the `chat.*`, `agent.*` and `graph.*` commands, and `MetalGraphicsMCP` publishes each session's agent tools as `<app>_<tool>` MCP tools. Its tools (the app's interface, asking, builds and tests, logs and perf, boards, code navigation, snapshots and recorded plays) are planned in `docs/AgentToolsPlan.md`. `swift run Agent` is the agent apart from the apps: it drives a debug Storybook or Renderer over its agent link and relaunches it without ending the turn (`AgentAppTests`). Guide: `docs/AgentModule.md`; plan: `docs/AgentModulePlan.md`; `MetalGraphicsAgentTests` run in under a second.

## Automation

For interactive app control and offscreen MCP testing, read [.claude/skills/app-control/SKILL.md](.claude/skills/app-control/SKILL.md). `.mcp.json` registers the server (`mcp__metalgraphics__*` tools); build the desired app, or `launch` with `build: true`. After a code change, `relaunch` the session: it rebuilds and comes back with its state. Read an action's `changes`, wait with `until`/`wait`, check layout with `audit` and idle/frame cost with `perf` before taking screenshots. Public integration and tool examples are in [docs/Automation.md](docs/Automation.md).

Every feature in Renderer, Editor, Demo, Storybook or Profiler ships with MCP support in the same change: its actions and state as registered `command` operations (the UI's own paths, one undo step per edit), its controls reachable by label (text, a field's prompt, or `.help` on an icon), a line in `docs/Automation.md` and the app-control skill, and a test through the commands or `HeadlessAutomation`. Give it a smoke check in its app's suite in `Sources/SmokeChecks` (a `Scenario` of steps in a result builder, or a JSON file in `Tests/SmokeScenarios/<App>`) and run `swift run Smoke` (all seven apps headless through MCP, ~6 s; in memory: `swift test --filter SmokeTests`) with the tests. Writing checks, isolation, workers: `docs/Smoke.md`. Check it live through MCP (`Tools/mcp_client.py`); `uidrive` only for real `NSEvent`s and AppKit windowing.
