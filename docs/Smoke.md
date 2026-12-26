# Smoke checks

Every app has a smoke suite: its main workflows, driven the way an agent drives them, by label,
through registered commands and menu shortcuts. A check is written once and runs two ways:

| | Over MCP | In memory |
|---|---|---|
| Command | `swift run Smoke` | `swift test --filter SmokeTests` |
| Drives | the built apps, launched through `MetalGraphicsMCP` (headless or `--live`) | each app's `HeadlessApp`, in the test process, through the same automation host |
| Clock | the app's own, headless; real, live | fake: waits advance frames, nothing sleeps |
| Isolation | `state.restore` of the first launch, or a new copy (`isolation: .fresh`) | a new copy of the app per check |
| Parallel | `--workers` copies per app, `--jobs` apps at once | one copy at a time (the library's globals belong to one app) |
| Skips | | checks that need a process (`.needs(.process)`: relaunch) |

Code: `Sources/MetalGraphicsSmoke` (steps, builders, runner, `MCPDriver`; it speaks only the
automation protocol), `Sources/MetalGraphicsSmokeInProcess` (`InProcessDriver`, `InProcessSmoke`
for Swift Testing), `Sources/SmokeChecks` (one suite per app), `Sources/Smoke` (the CLI),
`Tests/SmokeScenarios/<App>/*.json` (scenarios as data), `Tests/<App>Tests/SmokeTests.swift` (the
in-memory cases), `Tests/MetalGraphicsSmokeTests` (the framework's own tests, a fake driver).

## Writing a check

A suite is a list of scenarios and Swift checks:

```swift
public static let suite = SmokeSuite("Renderer", width: 1360, height: 810, scenarios: SmokePaths.scenarios("Renderer"),
                                     stateCommands: ["scene.inspect", "workspace.inspect"]) { ctx in
  Scenario("add, rename and undo an object") {
    let ball = Ref("ball")
    Run.scene.add(shape: "sphere", name: "Smoke Ball").saved(as: ball).until(.shown("Smoke Ball"))
    Run.scene.renameObject(id: ball.id, name: "Smoke Hero")
    Expect(.shown("Smoke Hero"))
    Press("⌘Z").ran("Edit › Undo")
    Wait(.gone("Smoke Hero"))
  }

  Check("commands are registered") { s in
    let missing = wanted.subtracting(try await s.commands())
    try expect(missing.isEmpty, "commands not registered: \(missing.sorted())")
  }
}
```

A **scenario** is a list of steps. They run in order, each after the one before has finished
(headless, an action or command settles the app before it answers; `until` and `Wait` cover what
finishes later), and the first failure stops it: `step 3/6 Run scene.renameObject: object_not_found …`,
with the log of the steps before it, a capture and the element tree.

| Step | |
|---|---|
| `Click(label, type:)`, `Hover(label)`, `TypeText(into:_:)`, `Press("⌘⇧K")` | real input through `act`; a ⌘ key runs its menu item and waits for it |
| `Run.<group>.<name>(args…)`, `command(name, args)` | a registered command; keyword arguments are its JSON arguments |
| `Menu("Story › Panels › Controls")` | a native menu item |
| `Wait(.shown/.gone/.labelContains/.idle/.element(…), timeout:)` | waits (5 s; headless, of the app's time) |
| `Wait(Run.chart.inspect(chart: "Line")) { $0.hover != nil }` | waits for a command's result |
| `Expect(.shown("X"))`, `Expect(.hidden("X"))`, `Expect(.element("Move", type: "HittableView", ["selected": true]))` | holds now |
| `Capture("name")` | a PNG of the window, checked to be a real image, kept in `--out` |
| `Relaunch()` | quits and relaunches with the app's state (a scenario with it says `.needs(.process)`) |
| `Defer { … }` | cleanup, run when the scenario ends (after a failure too), newest first |
| `Custom("name") { s in … }` | plain Swift; the scenario can no longer be saved as JSON |

Modifiers: `.saved(as: ref)` keeps a result (`ref.id`, `ref["objects.0.id"]` in later arguments
and expectations, written `"$ball.id"`); `.until(cond)` waits in the same request; `.expect { $0.shading == "clay"; $0.pitch ≈ .pi / 2 }`
(also `!=`, `.contains`, `.doesNotContain`, `.isGreaterThan`, `count` of an array: `$0.tabs.count == 2`);
`.fails(with: "unsaved_changes")`; `.ran("Edit › Undo")`; `.expectChange(label:_:from:to:)` and
`.expectAdded(label)` on the action's `changes`; `.allowsUnsettled()` for a step that leaves an
animation running (a step that does not settle within 120 frames fails otherwise); `.window("immediate")`
acts in another window (a window ID, or a scene with one open window).

`for`, `if` and `switch` in a scenario unroll when it is built; they cannot see a step's result:
branch on results in `Custom` or a `Check`. `Steps { … }` is a fragment that splices into a scenario.
A step assigned to a `let` inside a scenario is dropped (a builder ignores declarations): save
results with `.saved(as:)`.

A **Check** is plain Swift on a `SmokeSession`: `s.command(name, args)`, `s(step)` (any step,
with its expectations), `s.act`, `s.elements`, `s.shows`, `s.value(of:)`, `s.native`, `s.windows()`,
`s.perf`, `s.capture`, and `s.eventually(message, equals:) { … }`, which polls (in memory, frame by
frame of the app's time, and until as many real seconds are over too: work in the background takes them).

Before a scenario's first step, every command it names is checked against the app's registry:
`unknown command scene.ad, did you mean scene.add?`.

### JSON scenarios

`Tests/SmokeScenarios/<App>/*.json` runs with the app's suite, both ways, without compiling:

```json
{
  "name": "add an object and undo it (JSON)",
  "steps": [
    {"run": "scene.add", "arguments": {"shape": "sphere", "name": "JSON Ball"}, "saveAs": "ball", "until": {"shown": "JSON Ball"}},
    {"run": "scene.renameObject", "arguments": {"id": "$ball.id", "name": "JSON Hero"}},
    {"expect": {"shown": "JSON Hero"}},
    {"press": "⌘Z", "ran": "Edit › Undo"},
    {"wait": {"gone": "JSON Ball", "timeout": 2}}
  ]
}
```

Steps: `click`/`hover` (a label, or `{"label", "type"}`), `type` (`{"into", "text"}`), `press`,
`menu`, `run` (+ `arguments`), `wait` and `expect` (`shown`, `gone`, `labelContains`, `idle`,
`element` + `fields`, or `run` + `expect`), `capture`, `relaunch`, `defer` (a list). On any step:
`window`, `saveAs`, `until`, `expectResult` (`[{"path", "equals" | "notEquals" | "contains" | "excludes" | "approximately" + "tolerance" | "greaterThan"}]`),
`fails`, `ran`, `expectChange`, `allowsUnsettled`. A file's `needs: ["process"]` and
`continuesFromPrevious: true` are its traits. `SmokeCheck.json` writes any scenario without
`Custom` steps out in this form.

## Isolation and parallel copies

Each check starts from the app's first launch. Over MCP a worker saves the first launch's state
(`state save`) and restores it before each check; an app whose session-only state a saved state
deliberately leaves out uses `isolation: .fresh`, a new copy per check (both Storybooks: the
action log, the replay count, open sidebar groups). Live runs always use new copies (a restore
cannot close windows). In memory every check gets a new copy, after the app's `resetForTesting`.
`.continuesFromPrevious` keeps a check on the previous one's worker and state.

The built-in **freshness check** ("a fresh copy matches the first launch") compares the app's
`stateCommands` results (or every `*.inspect` that answers without arguments) and its main window's
visible elements, after a restore or a new copy, with the first launch, leaving out what changes on
its own (revisions, clocks, generated IDs, measured times). A difference is state leaking between
checks: a gap in `state.save/restore` or in the app's reset.

A process holds one app at a time (`HeadlessApp` swaps the library's globals), so parallel copies
are processes: `--workers N` launches N copies of each app over MCP and hands checks to whichever
is free; `--jobs N` checks N apps at once. In-memory cases take a process-wide `SmokeLock`.

## Speed

Runs of consecutive plain steps (input, commands, menus, element waits and expectations) go in
one `batch` request; a batch ends at a step that reads a `$ref` produced inside it, a `Custom` or
`Capture` step, or a command wait. Actions ask for `changes` only when a step checks them. Measured
on this machine (2026-12-09, five apps, 56 checks; the Python smoke this replaced took 17.5 s for
its 46, one shared session per app):

| Run | Time |
|---|---|
| `swift run Smoke` (2 workers, all apps at once) | 5.7 s |
| `--workers 3` | 4.3 s |
| `--workers 1` | 10.6 s |
| `--jobs 1 --workers 1` | 23.4 s |
| `--no-batch` | 5.6 s (Renderer 147 requests instead of 110) |
| `--fresh` (a new copy per check everywhere) | 5.7 s (Renderer's suite 3.0 s instead of 1.6 s) |
| `swift test --filter SmokeTests` | about 32 s of test time in all (ImmediateStorybook 16 s, Storybook 10 s, Demo 3.6 s, Renderer 2.4 s, Editor 0.4 s) |

The two Storybooks dominate: their sidebar and canvas animations are stepped frame by frame.
`--profile` prints each suite's launch, isolation, requests and frames stepped.

## The CLI

```bash
swift run Smoke                                   # all five apps, headless
swift run Smoke --build                           # swift build first
swift run Smoke --app Demo --app Editor           # some apps
swift run Smoke --check rail                      # checks whose name contains "rail"
swift run Smoke --scenario Tests/SmokeScenarios/Editor/welcome.json
swift run Smoke --live --app Demo                 # real windows, one copy, one app at a time
swift run Smoke --watch                           # live and slowed down, every check and step printed
swift run Smoke --watch 1.5 --app Renderer        # 1.5 s after each step
swift run Smoke --workers 3 --jobs 2 --profile
swift run Smoke --fresh                           # a new copy for every check
swift run Smoke --strict                          # layout problems fail
swift run Smoke --json                            # results for an agent
swift run Smoke --out DIR                         # where captures and failure files go
```

Exit status 1 when a check fails. `python3 Tools/coverage.py` reads `Sources/SmokeChecks` and the
JSON scenarios to tell which commands a smoke check exercises (`Run.scene.add(…)` counts as
`scene.add`).

## In your own app

An app in its own package uses the same runner and checks through two products of the library:
`MetalGraphicsSmoke` (suites, checks, the runner's command line `SmokeMain`) and
`MetalGraphicsSmokeInProcess` (the in-memory tests). The app keeps its suite in a library target of its own,
a two-line smoke executable, and a test:

```swift
// Sources/MyAppSmokeChecks/MyAppSmoke.swift (target MyAppSmokeChecks, depends on MetalGraphicsSmoke;
// target names must not clash with the library's, which has a SmokeChecks)
import MetalGraphicsSmoke
public enum MyAppSmoke {
  public static let suite = SmokeSuite("MyApp", width: 1200, height: 800,
                                       scenarios: SmokeScenarios.folder("MyApp")) { _ in
    SmokeCheck("opens") { … }
  }
}

// Sources/MyAppSmoke/main.swift (executable, depends on MyAppSmokeChecks)
import MetalGraphicsSmoke
import MyAppSmokeChecks
await SmokeMain.run([MyAppSmoke.suite], command: "swift run MyAppSmoke")

// Tests/MyAppTests/SmokeTests.swift
@Suite(.serialized) struct SmokeTests {
  @Test(arguments: MyAppSmoke.suite.checkNames(for: .inProcess))
  func smoke(_ check: String) async { await InProcessSmoke.run(check, of: MyAppSmoke.suite, app: MyApp.automation) }
}
```

`SmokeScenarios.folder` finds `Tests/SmokeScenarios/<App>` in the package that holds the calling
file. `swift run MyAppSmoke --build` builds the app and the library's `MetalGraphicsMCP` (an app's
own `swift build` leaves the server out), then takes the same options as `swift run Smoke`.
