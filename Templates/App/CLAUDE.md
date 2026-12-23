# __APP__

__APP__ is a macOS app built on MetalGraphics, the retained-mode Metal UI library in
`__LIBRARY__` (its checkout beside this folder; `<MetalGraphics>` in the plugin's skills).
<!-- Replace this line with what the app is for and who uses it. -->

## Build and test

One SwiftPM package. `swift run __APP__` runs it.

| What | Command |
|---|---|
| Model and logic, no UI (milliseconds) | `python3 Tools/test.py __APP__CoreTests` |
| The app headless: end to end, goldens, design lint, smoke in memory | `python3 Tools/test.py __APP__Tests` |
| The tests a change can break | `python3 Tools/test.py <Target>.<Class> …` |
| Smoke through MCP, as an agent drives it (seconds) | `swift run __APP__Smoke --build` |
| Automation coverage: every command documented and exercised, every menu item mapped, the app idle | `python3 Tools/coverage.py` (after a build) |
| Everything, in parallel | `python3 Tools/test.py` |

Run what a change can break, not everything; before finishing a feature, all of the above.
`Tools/test.py` is the library's parallel runner (builds once, then runs shards in processes of
their own); the file is the library's, kept identical to `__LIBRARY__/Tools/test.py` by its
`Tools/test-consumers.py`, so copy it from there rather than editing it. `Tools/test.json` is its
configuration (keep a target whole with `whole`). Golden images are recorded with
`RECORD_SNAPSHOTS=1 python3 Tools/test.py <the tests>`; read them before committing. Say in the
summary what was not run. A live check through MCP only for a visual change or what the headless
tests cannot reach; a new test is run against the old code (red, then green) only when the bug is
subtle. As the app grows, add a table here of which tests each area's changes run.

## Layout

- `Sources/__APP__Core`: the model and its rules, Foundation only. Logic goes here first.
- `Sources/__APP__`: windows, `@Component`s, `AppActions` (the edits every surface calls) and
  `__APP__Automation` (the commands).
- `Sources/__APP__SmokeChecks`, `Sources/__APP__Smoke`, `Tests/SmokeScenarios/__APP__`: smoke checks.
- `Tests/__APP__CoreTests`, `Tests/__APP__Tests`: unit tests; end-to-end, goldens, design lint.

## Writing UI

The UI looks like SwiftUI and is not: a `@Component`'s `body` is read by a macro and never run,
state writes are compiled into setters, nothing is diffed. Before writing or changing UI code,
load the `metalgraphics:ui-authoring` skill; for its look, `metalgraphics:design-system` (theme
roles only, never a colour written out; reuse the library's components); for anything per frame,
`metalgraphics:performance`; to test it, `metalgraphics:ui-tests`. Report a change's per-frame
cost in the summary.

**A component the library lacks goes into the library** (`__LIBRARY__`), public, with a story,
never into this app as a copy. Edit it there and run its tests; this app picks it up on the next
build.

## Automation

Before adding or changing a feature, invoke the `automation-first` skill. Drive the app with the
`metalgraphics:app-control` skill and the `mcp__metalgraphics__*` tools (`launch` with this
folder's `.build/debug/__APP__` and `build: true`, then `relaunch` after each edit).

Every feature ships, in the same change, with:

- its actions and state as `__app__.*` commands in `__APP__Automation`, calling `AppActions` (the
  UI's own path), and `__app__.inspect` updated;
- every control reachable by label (its text, a field's prompt, or `.help` on an icon);
- a line in `docs/Automation.md`;
- a test (end to end in `Tests/__APP__Tests` through `HeadlessApp` or the commands);
- a smoke check in `Sources/__APP__SmokeChecks/__APP__Smoke.swift`;
- state that survives `relaunch` (`state.save` / `state.restore`);
- its menu items mapped to their commands in `Tools/coverage.json`, and `python3 Tools/coverage.py`
  passing (`Tools/coverage.py` and `Tools/mcp_client.py` are the library's, copied, never edited);
- a live check through MCP once, with `perf` showing the app goes idle.

A model or panel an agent should be able to query adds an `AppGraph` provider (`graph.*`, built on
demand: `__LIBRARY__/docs/AppGraph.md`). A per-frame pass worth timing gets a
`Profiler.zone("name") { … }`, real only in `MG_PROFILER=1` builds; zone budgets run with
`python3 Tools/test.py --profiler <tests>` (`__LIBRARY__/docs/Profiler.md`).

## Hot reload

Iterate on a running app, without relaunching: `launch` with `.build/debug/__APP__`, `build: true`
and `hotReload: true` builds it into `.build/xcode`, then every saved Swift file
and shader, this package's and the library's, is in the running session in 1–3 s (`logs` says so,
or gives the compile error). A new stored property, a new `@State` or a new override needs
`relaunch`. It needs InjectionNext in `/Applications` (it need not run). By hand, and the limits:
`__LIBRARY__/docs/HotReload.md`.

## graphify

A knowledge graph of this project's code lives in `graphify-out/` (not committed: when
`graphify-out/graph.json` is missing, build it with `graphify update .`, AST only, no API cost).

- For codebase questions, first run `graphify query "<question>"`; `graphify path "<A>" "<B>"`
  for relationships, `graphify explain "<concept>"` for one concept. They return a scoped
  subgraph, much smaller than `GRAPH_REPORT.md` or raw grep output. Don't skip the graph for grep.
- Read `graphify-out/GRAPH_REPORT.md` only for a broad architecture review, or when
  query/path/explain don't surface enough.
- After modifying code, run `graphify update .` to keep the graph current.
