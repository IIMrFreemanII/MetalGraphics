# Consumer projects plan

Status: built (December 2026). The Renderer and the Editor are private repositories of their own (https://github.com/IIMrFreemanII/Renderer, https://github.com/IIMrFreemanII/Editor). Phase 8 has its `CHANGELOG.md`; tagging `0.1.0` is the user's to do. Goal: build apps in their own repositories on MetalGraphics, with
Claude as comfortable in them as it is here: the same skills, the same MCP tools, headless tests
and smoke checks from the first commit, and library changes made in the library, not copied into an
app.

## Decisions

| Question | Decision |
| --- | --- |
| Repositories | One for the library (this one), one per app. Samples stay in `Examples/` here |
| Folder layout | Siblings: `~/xcode-projects/MetalGraphics`, `~/xcode-projects/MyApp`, … |
| Dependency while developing | `.package(name: "MetalGraphics", path: "../MetalGraphics")` |
| Dependency for a release | `.package(url: "https://github.com/IIMrFreemanII/MetalGraphics.git", from: "x.y.z")`, after the library starts tagging |
| Library source in an app session | `permissions.additionalDirectories: ["../MetalGraphics"]` in the app's `.claude/settings.json` |
| How skills reach an app | A Claude Code plugin, `ClaudePlugin/`, in this repo; this repo is its marketplace |
| Which skills go in the plugin | The parts that help someone *using* the library. Library-internal parts (parity, the library's goldens, benches, `Tools/test.py`) stay in `.claude/skills` |
| Consumer docs | Stay in `docs/`. Plugin skills name them as `<MetalGraphics>/docs/…`: the library's checkout is always on disk beside an app (`../MetalGraphics`, or `.build/checkouts/MetalGraphics`), so nothing is copied |
| MCP server in an app | The plugin's `.mcp.json` builds `MetalGraphicsMCP` from the app's own package, so it matches the library version the app uses |
| Tests and smoke in an app | Public products: `MetalGraphicsTesting` (new), `MetalGraphicsSmoke`, `MetalGraphicsSmokeInProcess` |
| New app | `Tools/new-app.sh <Name> [folder]` copies `Templates/App` |
| Keeping apps green | `Tools/test-consumers.py` builds, tests and smoke-checks `Examples/*` and sibling apps; an app with steps of its own names them in `Tools/consumer.json` |
| Agent app | Stays here (`swift run Agent` in `../MetalGraphics`) and drives apps from any repo over the agent link, as the Profiler attaches to any app |
| Agent app vs Claude Code | The Agent app works on a running app: pick, edit, relaunch, undo. Claude Code does library changes, work across repos, commits and pull requests |
| Apps that move out | Renderer (with most of `MetalGraphicsRendering`) and Editor (with `SwiftCodeModel`), each to its own repo |
| Apps that stay | Storybook, ImmediateStorybook, Demo, Profiler, Agent, Benchmarks: the library's docs, tests and tools |

## Apps on the library

| App | Repository | Depends on the library | What `test-consumers.py` runs | Time |
| --- | --- | --- | --- | --- |
| Renderer | `../Renderer`, GitHub `IIMrFreemanII/Renderer` (private) | `.package(path: "../MetalGraphics")` | the defaults: `swift build`, `Tools/test.py`, `swift run RendererSmoke --build`, coverage | 162 s (2026-12-21) |
| Editor | `../Editor`, GitHub `IIMrFreemanII/Editor` (private) | `.package(path: "../MetalGraphics")` | the defaults | 68 s |
| AIStudio | `../AIStudio`, GitHub `IIMrFreemanII/AIStudio` | a path its `Package.swift` finds by walking up to `../MetalGraphics`; `METALGRAPHICS_PATH` overrides it | its `Tools/consumer.json`: `origin/main`, in a copy kept between runs; `scripts/build-app.sh Debug` (xcodebuild: MLX's shaders), `Tools/test.py` on the six targets that use the library, `--smoke-metalgraphics` (`Tools/smoke.py`), `Tools/menubar.py --check`, coverage | warm 166 s; 335–380 s after a library change (what uses the library rebuilds); cold 710 s |

AIStudio is the largest app on the library: an AI image, video and audio studio (mlx-swift,
tree-sitter), moved from SwiftUI to the retained UI in its own `docs/metalgraphics-migration-plan.md`.

## What exists and what is missing

Checked against the code:

- **MCP server:** already works with any app. `AutomationLauncher.launch` takes any absolute
  executable. With `build: true` it runs `swift build` in the nearest folder that holds a
  `Package.swift`, and sessions are found through sockets. Only `Tools/mcp-server.sh`, which builds
  from this checkout, is tied to this repo.
- **`HeadlessApp`:** public, in `MetalGraphicsLib`. It is ready for app tests.
- **`UIHarness` and `assertSnapshot`:** test support in `Tests/MetalGraphicsLibTests/Support`. No
  other package can use them.
- **`MetalGraphicsSmoke` and `MetalGraphicsSmokeInProcess`:** targets, not products.
  `Sources/Smoke/main.swift` holds the option parsing and runs `SmokeSuites.all`, which names the
  seven apps. `SmokePaths` finds scenarios from this repo's root.
- **`DesignLintTests`:** reads this repo's sources only.
- **Skills:**
  - Every skill links `docs/…` by a path relative to this repo.
  - `ui-tests` points at `Tests/MetalGraphicsLibTests/Support/UIHarness.swift` and
    `Tools/test.py`.
  - `design-system` sends new components to `RetainedModeUI/` with `DesignSystemWeb/meta.mjs`
    props and a story. That is library work, done from an app session through
    `additionalDirectories`.
  - `drive-app` is Demo plus `uidrive`.
- **`Examples/ViewportClient`:** already a sibling-style consumer by path. It shows that the shader
  plugin builds in a dependent package.

The Agent app already finds any running app that serves the agent link, wherever it was built.
Each app sends its own project folder over the link, the agent's Claude Code runs there, and
`app_relaunch` builds in that folder. What still assumes this repo:

- **Launch list:** `AgentAppModel.launchable` names five apps and builds them in the Agent app's own
  source folder. An app from another repo can be connected to once running, but not started.
- **App folder:** `AgentCommandHost.sourceRoot(file:)` goes up exactly three folders from the
  calling file, so it is right only for a call in `Sources/<App>/`.
- **Skills:** `ClaudeTransport` starts Claude Code with `--setting-sources ""` and
  `--strict-mcp-config`, so it loads no plugin. `AgentPrompts.repository` lists only
  `<root>/.claude/skills`, so the plugin's skills (phase 2) would be invisible to it.
- **Protected paths:** `AgentBuiltInRules.agentOwnPaths` are relative to the target app's folder.
  From an app repo, the agent module's own code is in `../MetalGraphics` and not covered.
- **Versions:** nothing checks that the Agent app and the target speak the same link protocol.
  That is fine while both build from one checkout, and not once an app pins a tag.
- **Coupling:** `MetalGraphicsAgentCode` (Storybook's code tools) imports `EditorCore`, so
  `EditorCore` cannot leave with the Editor. SwiftPM allows no cycle between packages.

## Target layout

An app:

```
MyApp/
├── Package.swift                 path dependency on ../MetalGraphics
├── CLAUDE.md                     ~20 lines: what it is, build/test commands, app rules
├── .claude/settings.json         plugin enabled, ../MetalGraphics added
├── .gitignore
├── Sources/
│   ├── MyAppCore/                model and logic, Foundation only
│   ├── MyApp/                    App.swift (scene + automation), Commands/, Resources/
│   ├── MyAppSmoke/               main.swift: SmokeMain.run([MyAppSmoke.suite])
│   └── SmokeChecks/              the app's Scenario suite
├── Tests/
│   ├── MyAppCoreTests/
│   ├── MyAppTests/               HeadlessApp end-to-end, UIHarness, goldens, design lint
│   └── SmokeScenarios/MyApp/     JSON scenarios (optional)
└── docs/Automation.md            the app's commands
```

The library adds:

```
.claude-plugin/marketplace.json   the marketplace: one plugin, ./ClaudePlugin
ClaudePlugin/
├── .claude-plugin/plugin.json    version = library version
├── .mcp.json                     metalgraphics → bin/mcp-server.sh
├── bin/mcp-server.sh             builds MetalGraphicsMCP in $CLAUDE_PROJECT_DIR, execs it
└── skills/{ui-authoring,design-system,ui-tests,app-control,performance}/
    ├── SKILL.md
    └── references/*.md           the consumer docs, moved from docs/
Sources/MetalGraphicsTesting/     UIHarness, assertSnapshot, DesignLint (new)
Templates/App/                    the tree above, with placeholders
Tools/new-app.sh
Tools/test-consumers.py
```

## Phases

Each phase lands as its own pull request (the feature-pr flow) and leaves this repo green.

### 0. Spikes (one afternoon, no merge)

Answer these before building on them:

1. **Dependency executables.** In `Examples/ViewportClient`, does
   `swift build --product MetalGraphicsMCP` build the dependency's executable product, and where
   does the binary land? If it doesn't, `bin/mcp-server.sh` falls back to
   `swift build --package-path <checkout>`, with the checkout found in
   `.build/checkouts/MetalGraphics` or a path dependency read from `swift package describe`.
2. **Plugin install.** When the plugin is installed from the GitHub marketplace with source
   `./ClaudePlugin`, what lands in the plugin cache? Do `${CLAUDE_PLUGIN_ROOT}` and
   `${CLAUDE_PROJECT_DIR}` expand in its `.mcp.json`? Can a project enable a marketplace given as
   a local directory? This repo should load its own plugin, so its sessions read the same skill
   files.
3. **Macros.** Does a consumer that imports `ReactiveUI` build its `@Component` macros cleanly,
   using the swift-syntax prebuilts, and how long does a cold build take? `ViewportClient` doesn't
   use `ReactiveUI` yet.
4. **UIHarness API.** Which internal (`@testable`) API does `UIHarness` use? Each use becomes
   `public` or `package` API in phase 1. A regular target can't rely on `@testable` in release
   builds.

Done when each answer is a line in this doc, and the phases below are adjusted to match.

Answers (December 2026):

1. Yes. `swift build --product MetalGraphicsMCP` in `Examples/ViewportClient` builds the
   dependency's executable into the app's own `.build/debug`, in about 5 s.
2. Only the plugin's own folder is copied to the cache. A path outside it fails ("path escapes
   plugin directory"). `${CLAUDE_PLUGIN_ROOT}` and `${CLAUDE_PROJECT_DIR}` expand in a plugin's
   `.mcp.json`, and the server also gets `CLAUDE_PROJECT_DIR` in its environment. A `directory`
   marketplace in settings takes an absolute path. So this repo reads the consumer skills through
   symlinks in `.claude/skills`, not by enabling its own plugin, and apps use the GitHub source.
   Plugin skills are namespaced (`metalgraphics:ui-authoring`), so they never clash with a
   project's own skills.
3. Yes. A consumer with `@Component` builds cold in 18 s, with swift-syntax prebuilt.
4. Three internal members: `Input.textInputs`' setter, `UIElement.forEachChild` and
   `UIContext.overlays`. Since `MetalGraphicsTesting` is a target of this package, `package`
   access covers them, and nothing becomes public: `textInputs` is `public package(set)`,
   `visitChildren` wraps `forEachChild`, and the existing `automationOverlays` serves the overlays.

### 1. Library: test and smoke products

- **`MetalGraphicsTesting`** (new target and product, links XCTest): `UIHarness` and
  `assertSnapshot` move here from `Tests/MetalGraphicsLibTests/Support`. Goldens are found from the
  calling test's `#filePath`, as today. `MetalGraphicsLibTests` imports the product.
- **`DesignLint`** in `MetalGraphicsTesting`: `DesignLint.check(sources:allowing:)`.
  `DesignLintTests` becomes a call to it, and an app's tests make the same call on its own
  `Sources/`.
- **`SmokeMain.run(_ suites:)`** in `MetalGraphicsSmoke`: the option parsing from
  `Sources/Smoke/main.swift` moves here. This repo's `Smoke` becomes
  `SmokeMain.run(SmokeSuites.all)`. Scenario folders are found from the caller's `#filePath`, not
  from `SmokePaths.root`.
- **Products:** `MetalGraphicsSmoke`, `MetalGraphicsSmokeInProcess`, `MetalGraphicsTesting`.
- Tests: `python3 Tools/test.py` (the test support every UI test uses moves), plus
  `swift run Smoke`.

Done when this repo is green and `ViewportClient` has one `UIHarness` test, a design lint test and a
smoke check that use only the products.

### 2. Split the skills

| Skill | Goes to the plugin | Stays in `.claude/skills` |
| --- | --- | --- |
| ui-authoring | All of it. `SkillExamplesTests` keeps compiling its examples, reading the plugin's file | — |
| design-system | Roles, glass, type, reusing components, the lint, light and dark checks. "A missing component goes into `../MetalGraphics`" | How to add a library component: `RetainedModeUI/`, `meta.mjs`, story, parity, goldens |
| ui-tests | `UIHarness`, `HeadlessApp`, snapshots, smoke, which tests to run in an app | `Tools/test.py`, shards, the library's suites and goldens |
| app-control | The tools, sessions, `launch`/`relaunch`, `audit`, `perf` | The built-in apps' commands and panels (Renderer, Storybook…) |
| performance | Per-frame cost, invalidation, allocation in app code, the profiler | Benches, release budgets, macro and shader internals |
| drive-app | — | All of it (Demo and `uidrive`) |

- The consumer docs move to `references/`. This repo's CLAUDE.md and the remaining docs link to
  their new place:
  - `DesignSystem`, `CustomElements`, `Threading`, `HeadlessApp`, `Automation`, `Smoke`,
    `Charts`, `Docking`, `Navigation`, `Modals`, `TextEditor`, `CompileTimeState`, `ImmediateMode`
- Plans and library-internal docs stay in `docs/`.
- In each consumer skill, paths are written for an app: "your app's `Tests/`", not
  `Tests/MetalGraphicsLibTests`.

Done when no consumer skill names a path that only exists here (checked by a test that greps the
plugin), and a session in this repo still loads every skill (spike 2).

As built (phases 2 and 3, one pull request):

- The plugin's skills are rewritten for an app author; the repository's `.claude/skills` of the
  same names are a pointer to them plus the library-only parts (`ui-authoring`,
  `design-system`), or keep their library content with a pointer at the top (`ui-tests`,
  `app-control`, `performance`). `drive-app` stays here only.
- No docs are copied (see Decisions): `<MetalGraphics>/…` paths, checked by `ClaudePluginTests`
  together with the manifests, relative links and the repository skills' pointers.
  `SkillExamplesTests` now reads `ClaudePlugin/skills/ui-authoring`.
- The MCP launcher is `ClaudePlugin/scripts/mcp-server.sh` (claude.ai refuses files in a
  plugin's `bin/`); it runs `swift build --product MetalGraphicsMCP` in `$CLAUDE_PROJECT_DIR`
  every start (a no-op when nothing changed) and execs the result.

### 3. The plugin

- `ClaudePlugin/.claude-plugin/plugin.json`, and `.claude-plugin/marketplace.json` at the root.
- `.mcp.json` runs `bin/mcp-server.sh`, which:
  - builds `MetalGraphicsMCP` in `$CLAUDE_PROJECT_DIR` with build output on stderr, as
    `Tools/mcp-server.sh` does today;
  - prints a clear error when the project doesn't depend on MetalGraphics.
- This repo's `.mcp.json` keeps its own launcher, or moves to the plugin's (spike 2).
- `docs/Automation.md` and `app-control` gain "Using it in your own app".

Done when a fresh session in `ViewportClient` (with its settings enabling the plugin) lists the
plugin's skills and runs `launch` → `inspect` → `capture` on `ViewportClient`.

### 4. Template and scaffold

- `Templates/App`: the app tree above, with `__APP__` placeholders. It includes:
  - a window with a `Theme` and `RetainedScene`, automation on;
  - one example command with its label, and a line in `docs/Automation.md`;
  - one `HeadlessApp` test and one golden;
  - a design lint test;
  - a smoke suite with one scenario;
  - the agent link, served in debug builds (`AgentCommandApp.serve`), so the Agent app can drive
    the app from day one (phase 6);
  - `CLAUDE.md`, `.claude/settings.json` and `.gitignore`.
- `Tools/new-app.sh <Name> [folder]` (default `../<Name>`):
  - copies and renames the template, then runs `git init`;
  - builds, runs `swift test` and `swift run <Name>Smoke`;
  - prints the next steps (creating the GitHub repo is left to the user).
- The template's CLAUDE.md carries the rules that hold in every app:
  - automation first;
  - headless tests first;
  - missing components go to the library;
  - theme roles only;
  - which tests to run for which change.

Done when `Tools/new-app.sh Hello "$TMPDIR/Hello"` gives an app whose tests and smoke check pass,
and a Claude session in it can add a button with its command, test and smoke step, using only the
plugin's skills.

As built (phase 4):

- The scaffold is `Tools/new-app.py` (Python: it renames paths and rewrites tokens), not a shell
  script. It refuses a name whose targets clash with the library's: SwiftPM wants target names
  unique across the package graph, so the app's smoke target is `<App>SmokeChecks`, not
  `SmokeChecks`.
- The app is a small task list: `<App>Core` (`TaskList`, Foundation only), a `@Model` the window
  mirrors, `AppActions` that the buttons and the `<app>.*` commands both call, `state.save` and
  `state.restore`, and the agent link. Its two goldens ship with the template, so a new app's
  first `swift test` passes.
- The library change it needed: `MetalApplication.run(scenes:setup:menus:)` (and
  `RetainedApplication`) were package-only, so no app outside this package could open windows
  from scenes. Both are public now; the rest of the class stays `package`.
- Checked: `python3 Tools/new-app.py Hello <tmp>` builds, passes 8 tests and 3 smoke checks
  through MCP in 33 s; driven live through the plugin's MCP server: launch, a command, typing and
  a click by label, a clean `audit`, `perf` idle, `relaunch` keeping the tasks.
- Not checked yet: a Claude session in the new app with the plugin installed from GitHub (it
  needs this merged first).

### 5. Keep consumers green

- `ViewportClient` moves onto the template's shape: it is the sample in this repo, and
  `test-consumers.py` always checks it.
- `Tools/test-consumers.py`:
  - finds `Examples/*` and the sibling folders whose `Package.swift` depends on MetalGraphics;
  - runs `swift build`, `swift test` and the app's smoke check in each, in parallel, with one log
    per app;
  - `--plan` lists them.
- CLAUDE.md's test table gains a row: a change to public API, or to a product's behaviour, also runs
  `python3 Tools/test-consumers.py`.

Done when it runs `ViewportClient` and one scaffolded app, and fails on a deliberately broken
public API.

As built (phase 5):

- `Tools/test-consumers.py` (`--plan`, `--only`, `--jobs`, `--no-template`) finds `Examples/*`,
  the folders beside this checkout and beside the main one (from a worktree) that depend on it by
  path, and an app scaffolded from the template. A sibling pointed at another checkout is copied
  and pointed here, so a worktree tests its own library.
- `ViewportClient` keeps its shape: it is the sample of hosting `RetainedWindowContent` in a
  window of the app's own, which the template does not show. It is built; it has no tests.
- Checked: both pass (35 s); with `MetalApplication.run` made `package` again, the template fails
  to build and the run exits 1.

Later (2026-12-21), AIStudio joins the check:

- An app names its own steps in `Tools/consumer.json` (build, environment, test, smoke, coverage;
  the format is in the script's docstring), used instead of the defaults. It is read from the
  app's checkout, else from its remote's default branch as last fetched, so a checkout that is
  behind still finds it.
- Discovery also finds a sibling whose manifest takes the library's path from
  `METALGRAPHICS_PATH`. It is copied, its manifest left alone, and run with the variable pointing
  at a link named `MetalGraphics` beside the copy: Xcode names a path package after its folder,
  so through the link every library checkout (a worktree too) builds as `MetalGraphics`. One
  folder per repository: its main checkout, not the worktrees of it beside it. `--from
  NAME=FOLDER` checks another folder's working tree (an app's branch against a library branch).
- `stage.ref` checks a commit (`origin/main`, fetched first) rather than the working tree, which
  for AIStudio is a shared checkout, often behind and holding someone's edits.
- `stage.keep` keeps the copy between runs (`~/Library/Caches/MetalGraphics/consumers/<App>`,
  locked while a run uses it) for an app that builds slowly. Each run rewrites only the files whose
  content changed, so the builds stay incremental. The kept folders (`.build`, the built app) are
  cloned from the sibling the first time (`cp -c -R`), then `stage.reset` removes the module
  caches whose precompiled headers point at the sibling's checkout. `--fresh` starts over.
- Checked (2026-12-21): `python3 Tools/test-consumers.py` passes all five in 627 s: ViewportClient 23 s,
  AIStudio 335 s (after a library change: build 112 s, its six library targets' 269 tests 103 s,
  `--smoke-metalgraphics` 97 s, menu bar 10 s, coverage 10 s), Editor 68 s, Renderer 162 s,
  Template 37 s. AIStudio alone: warm, nothing changed, 166 s; the first run with its `.build`
  cloned from the main checkout's (old) one 622 s; cold, with no `.build` at all, 710 s.

### 6. The Agent app drives apps from any repo

The Agent app is Claude Code with tight integration into these apps. It runs the `claude` CLI and
adds the app's own tools, picking, relaunch mid-turn, undo and rewind, and cards. This phase lets it
do that for an app in its own repo, as it does for Storybook today.

- **Known apps.** `AgentAppModel` remembers every app it connects to: name, project folder and
  executable, all already sent over the link. They are kept in its preferences.
  - The launch list is this repo's built-in apps (when the Agent app runs from a checkout) plus the
    remembered ones.
  - "Add app folder…" reads a folder's executable products
    (`swift package describe --type json`) and adds them.
  - Commands: `agent.apps` gains each app's folder and whether it can be launched, and
    `agent.apps.add` takes `folder`. A line in `docs/Automation.md` and the app-control skill, an
    `AgentAppTests` test, and a step in `AgentAppSmoke`.
- **App folder.** `AgentCommandHost.sourceRoot(file:)` walks up from the calling file to the
  nearest `Package.swift`. `METALGRAPHICS_SOURCE_ROOT` still overrides it.
- **Skills.** The Agent app knows its own checkout, the library root. When the target's folder is
  another one:
  - `AgentPrompts.repository` lists the plugin's skills from `<library>/ClaudePlugin/skills` after
    the target's own;
  - `ClaudeTransport` adds `--add-dir <library>`, so the agent can read them and the library's
    source.

  `--setting-sources ""` stays: the agent remains predictable and ignores the user's own settings.
- **Protected paths.** `agentOwnPaths` are checked against the library root as well as the target's
  folder, by absolute path. An app adds its own agent folder to its rules, as Renderer's and
  Storybook's do now.
- **Link version.** The link's first exchange carries a protocol version. On a mismatch, the Agent
  app lists the app as "built against another MetalGraphics" and refuses to connect, with the two
  versions in the message.
- Tests:
  - `MetalGraphicsAgentTests` for the prompt, the gate and the handshake (`InProcessAgentLink`);
  - `AgentAppTests` for the known apps, with a fake environment;
  - smoke as above.

Done when the Agent app, run here, starts the app from
`Tools/new-app.sh Hello "$TMPDIR/Hello"` from its folder. A chat there changes a label, relaunches
it and carries on in the same turn. The agent lists the plugin's skills and cannot edit
`../MetalGraphics/Sources/MetalGraphicsAgent`.

As built (phase 6):

- `AgentAppModel.KnownApp`: apps connected from another package are remembered (not the built-in
  ones, so a Storybook from a worktree still launches from this checkout); "Add App Folder…"
  (`agent.apps.add`, `agent.apps.forget`) adds a package's executables but its `…Smoke` runners.
  `agent.launch` builds and starts a known app in its folder.
- `AgentProjectRoot` (`package(containing:)`, `library`, `pluginSkills`); `sourceRoot` walks up to
  the nearest `Package.swift`.
- `AgentPrompts.repository` names the plugin's skills with `<MetalGraphics>` spelled out;
  `ClaudeCommand` adds `--add-dir <library>`; `AgentPermissionGate.library` is readable, never
  writable (Edit/Write there are refused with a message to say what the library needs), and its
  agent code is protected by absolute path in commands.
- `AgentLinkWire.protocolVersion` (1) in `agent.host.describe`; `RemoteAppHost` refuses another
  with `protocol_mismatch`.
- Found on the way: the Agent app launched apps with its own automation identity when MCP had
  launched it, so they started headless and never served their link. It now uses
  `AutomationChildEnvironment` (moved from the Profiler's launcher, which shares it).
- Checked: through MCP, a headless Agent app adds a scaffolded app's folder, launches it there
  (5.6 s) and connects with its 22 tools; `agent.call` runs `app_command` and `ui_inspect` in it.
  Not checked: a Claude turn in that chat (it costs the user's usage); the prompt, `--add-dir`
  and the gate are covered by `AgentOtherRepositoryTests`.

### 7. Move Renderer and Editor to their own repos

After phases 1–6, so both start as full consumers: plugin, tests, smoke, Agent app.

**Renderer** gets a repo of its own (name to decide):

- **Moves:**
  - `Sources/Renderer` with its agent folder;
  - `Tests/RendererTests`;
  - `RendererSmoke` and `Tests/SmokeScenarios/Renderer`;
  - the Renderer docs (`Renderer.md`, `RendererPlan.md`, `RendererAgentPlan.md`,
    `RendererRedesignPlan.md`);
  - the scene parts of `MetalGraphicsRendering`: camera, meshes, scene and GPU, gizmo, scene
    shaders, and their tests.
- **Stays:** whatever shows a custom Metal image inside the UI, plus `TestPatternRenderer`, so
  `ViewportClient` still has a viewport sample. Which files those are is the first thing to check.
- **The design board:** "RendererStudio" on the design canvas stays where it is; the Renderer's
  docs link it.
- **`../MetalRenderer`:** stays separate for now. Whether Renderer becomes its UI is a later
  decision.

**Editor** gets a repo of its own:

- **Moves:**
  - `Sources/Editor` and `Sources/SwiftCodeModel`;
  - `Tests/EditorTests`;
  - `EditorSmoke` and `Tests/SmokeScenarios/Editor`;
  - `docs/Editor.md`;
  - the `EDITOR_SLOW_TESTS` LSP tests.
- **Stays:** `EditorCore` and `EditorCoreTests`, because `MetalGraphicsAgentCode` imports it. The
  `TextEditor` element and `docs/TextEditor.md` stay too.

**For both:**

- **History:** `git filter-repo` with each app's paths keeps its history in the new repo. The user
  creates the GitHub repos.
- **This repo drops their traces:**
  - their targets and products;
  - their entries in `SmokeSuites.all` and in the Agent app's built-in launch list;
  - their CLAUDE.md sections;
  - their references in Storybook stories and AppGraph providers;
  - their protected paths in `agentOwnPaths`;
  - links in the remaining docs.
- **Coverage:** `Tools/test-consumers.py` (phase 5) runs both, so a library change is still
  checked against them.
- **Each new repo** gets the template's `CLAUDE.md` and `.claude/settings.json`, with the app's own
  rules carried over from this repo's CLAUDE.md.

Done when:

- both repos build, test and smoke-check against `../MetalGraphics`;
- this repo is green without them (`python3 Tools/test.py`, `swift run Smoke`);
- `test-consumers.py` runs them;
- the Agent app, run here, drives Renderer in its repo, with a relaunch mid-turn.

As built (phase 7):

- `../Renderer` and `../Editor` are git repositories of their own, made with `git filter-branch`
  from this one (31 and 20 commits of their own history), then one commit each that lays them out
  as consumers: `Package.swift` on `../MetalGraphics`, `<App>SmokeChecks` + `<App>Smoke`, CLAUDE.md,
  `.claude/settings.json` with the plugin, `docs/Automation.md` (their sections of this repo's
  Automation doc and app-control skill). Their GitHub repositories (private) were created and pushed the same day: IIMrFreemanII/Renderer and IIMrFreemanII/Editor.
- Departure: `MetalGraphicsRendering` stays here whole. Its scene shaders compile with this
  package's `MetalShaders` plugin, which is not a product, and `ViewportClient` uses the scene
  types; moving it needs the plugin made a product first. Not worth it until a second renderer.
- The library gained the products the apps needed: `AppGraph`, `EditorCore`; and public
  `NSMenu.addCommand`/`addSubmenu`, `UIStorage.defaults` (read), `AutomationFrameStats.isRecording`.
  Their tests' `@testable import` of library modules works across packages (debug builds).
- `AgentSmokeChecks` (MetalGraphicsSmoke) holds the agent smoke helpers both the Storybook and
  the Renderer use; the Renderer's agent checks moved with it.
- Removed here: their targets, smoke suites, the Agent app's built-in launch entries (they are
  added by folder now), coverage entries (they go with the apps), docs; the Storybook's chat
  checks gained `chat.new`/`rename`/`select` (only the Renderer's tests exercised them).
- Checked: `python3 Tools/test.py` (2064 + 157), `swift run Smoke` (5 apps), coverage (only the two
  older `chat.queue`/`chat.resend` gaps), and `python3 Tools/test-consumers.py`: Renderer (build,
  201 tests, smoke) and Editor (build, 69 tests, smoke) against this checkout.

### 8. Versions

- Tag `0.1.0` once phases 1–4 are merged. A `CHANGELOG.md` lists breaking changes per tag, so
  Claude can upgrade an app by reading it.
- An app moves from path to URL dependency when it ships or needs to stand still. Its CLAUDE.md
  says which it uses.

## Later, not in this plan

- ~~Hot reload (InjectionNext) in consumer apps~~: done, `docs/HotReload.md` ▸ In an app's own repository.
- Profiler attach (`MG_PROFILER=1`) and `AppGraph` providers in a consumer: they are expected to
  work, but nothing here tests them.
- A docked chat panel inside a consumer app. Phase 6 covers the Agent app driving it, which is the
  default.
- Moving the whole plugin to its own marketplace repo. Only worth it if apps outside the user's own
  start using it.

## Costs and risks

- **Per frame:** none. This is packaging, tests and tooling; no frame code changes.
- **Build cost:** a consumer's first build compiles swift-syntax for the macros. Spike 3 measures
  it.
- **Moving the consumer docs** changes many links in CLAUDE.md, the skills and the plans. Phase 2
  includes a link check.
- **Path dependencies** let a library change break an app unnoticed until phase 5 runs.
- **The Agent app depends on the `claude` CLI's flags and stream format.** Keep `ClaudeTransport`
  thin and tested, and leave the agent loop, compaction and subagents to Claude Code.
- **Moving Renderer and Editor out** removes their tests from `python3 Tools/test.py`. Until
  `test-consumers.py` is part of the routine for public API changes, a break shows up only in their
  repos.
