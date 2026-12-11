# Profiler

A profiler of our own: a profiling build of any app records what its frames do, and the
**Profiler** app (`swift run Profiler`) shows it, live or from a saved `.mgtrace`:

- a frame strip;
- a timeline of zones on every thread, with stack samples, GPU passes and counters;
- a flame graph and a stats table;
- why each frame redrew, over the element tree;
- allocations;
- a comparison of two captures.

Normal builds carry none of it. The plan and its decisions are in `docs/ProfilerPlan.md`, and the
design is the **Profiler** board on the canvas.

## Profiling builds

```bash
MG_PROFILER=1 swift build --scratch-path .build/profiler --product Editor
.build/profiler/debug/Editor
```

`MG_PROFILER=1` in the environment makes `Package.swift` define `MG_PROFILER` for every target.
Every call site (`Profiler.zone`, `Profiler.begin`/`end`, `Profiler.frameBegin`/`frameEnd`,
`counter`, `redraw`, `withCause`, `gpuPass`, `mark`) is `@inlinable`, with `#if MG_PROFILER` inside.
Without the flag they compile to nothing: no check, no call. A profiling build:

- uses its own scratch path, so switching never rebuilds `.build`;
- works in debug and release (`-c release`);
- serves a socket the Profiler finds.

The Profiler's **Launch…** builds and starts one for you (the first build of a scratch path takes
minutes; later ones are incremental), then attaches and records. The app runs live, in a window
of its own, even when MCP launched the Profiler headless: it takes none of the Profiler's
automation identity (`METALGRAPHICS_AUTOMATION_*`, the agent tool socket), only its isolation
(the preferences suite, the chat folder, the profiler's socket folder). `METALGRAPHICS_PROFILER=0`
turns the socket off. `FrameProfiler` (`METALGRAPHICS_PROFILE=1`, phase averages printed every 2 s) is
separate and unchanged.

```swift
Profiler.zone("layout") { root.layoutSize(proposal) }
Profiler.begin("encode"); defer { Profiler.end("encode") }
Profiler.counter("dirtyCells", grid.dirtyCells.count)
Profiler.withCause("isHovered") { context.invalidate() }   // invalidations inside are attributed to it
```

Names are `StaticString`s. Each is interned once per thread by its address, so a zone event is
24 bytes.

## What is recorded

| Where | What |
| --- | --- |
| Window threads | `frameBegin`/`frameEnd` per window, with drawn and waking flags. Zones: `update` (and `hitTest`, `animations`, `layout`), `render` (`paintOrder`), then Graphics2D's `gpuWait`, `gridMapping`, `gridBuffers`, `upload`, `encode`. Immediate windows add `record`, `immediateLayout` (`layout`, `interaction`, `hash`) and `draw`. |
| Counters | `shapes`, `glyphs`, `vectors`, `filedShapes`, `dirtyCells`, `maxPerCell`, `glassPasses`, `elements`, `layout.sized`, `layout.skipped`; with allocations on, `malloc.count`, `malloc.bytes`, `free.count` per frame and thread. |
| GPU | `frame` (the whole command buffer), plus `shapes` and `present` from timestamp samples at stage boundaries, where the GPU supports them. The Renderer's Metal 4 viewport adds `scene`. Vector bakes are not timed separately. |
| Redraws | Each `invalidateLayout(of:)`, with the element and its type. Each property set through the animator, with the property as cause, or `animation` while it animates. Each `@State` write, with the property's name (the ReactiveUI macro wraps `__update_<name>` in `__profilerCause`). Each `@Model` write is `model write`. An immediate window's frame-hash change is `frame hash`. |
| Element trees | Each retained window's tree (id, parent, type, label, frame), sent when recording starts, on request, and after the tree order is rebuilt. Immediate windows send none. |
| Samples | With the sampler on, about 1,000 stacks a second from each window thread and the main thread, walked by frame pointer, each marked waiting when its thread was off CPU (blocked in the kernel; `ProfilerSampleFlags`), so a breakdown of CPU time leaves those out. The Profiler symbolicates them with `atos`: through the recorded process while it still runs (`atos -p`, which names the shared cache's private functions such as `thread_start`), else from the images the app sends, in the background and only for samples that arrived since the last pass. The samples flame graph counts the samples inside the chosen frames on their threads, so an app that sat idle shows an empty one. |

## The Profiler app

| Area | Does |
| --- | --- |
| Header | The 52 pt row sharing the title bar (the Profiler board's Header). The target chip: what is profiled, with a state dot and line ("Recording · pid 4120 · release", "Capture · Demo · release", a notice with ▲), and its menu (attach, launch, open, save, baseline). Record / Stop with the elapsed time inside Stop. The Follow chip (while recording: keep the newest frame selected). The status group: a sparkline of frame times (the last 3 s while recording, else the capture) and the numbers, the last second's mean (coloured against 8.3 and 16.7 ms), p95 and fps while recording, else the capture's or the selected range's, dimmed; under them frames, size, frames not drawn and dropped events. Clicking it opens the details: target, build and sampler, connection, frame time and the capture file. On the right, Compare with Baseline and Save Capture. Narrow windows drop the sparkline, then the second lines, then the p95. The numbers change at most four times a second. |
| Frame strip | A bar per frame, stacked by phase, with budget lines at 120 and 60 Hz. Wakes are dashed and frames over 16.7 ms get a red dot. Click a frame to pick it, drag to select a range, scroll to move through frames. |
| Panels | The frames and timeline, the tabs under them and the zone inspector beside both are dock panels: drag the sash between two to resize them. Each tab is a panel of its own: drag it along the bar to reorder it, onto a drop marker to show it beside another tab, the timeline or the inspector (Stats next to the flame graph), or out of the window into one of its own. None can be closed; the tab last brought forward is the one `profiler.tab` and the agent report. The layout is saved with the window's dock layout. |
| Timeline | The picked frame on every thread: zones nested by depth, GPU passes, samples coloured by category, and the allocation and dirty-cell lanes. Drag or scroll to pan; ⌥-scroll or pinch to zoom. Click a zone to select it. |
| Zone panel | The selected zone: its duration and self time, statistics and a histogram over the selection, its children, and this frame's redraws. |
| Dock | **Flame graph** (zones or samples), **Stats** (a sortable table of zones, or, switched to **Phases**, the UI threads' CPU time by phase from the samples: see below), **Redraws** (the element tree and a wireframe tinted by cost, and the selected element's trail), **Allocations**, **Compare** (against a baseline, by zone or, with **By phase**, by phase, which also compares a SwiftUI recording with ours). The agent is the Agent app's, over the Profiler's agent link. |

## Automation

The Profiler serves the usual automation, plus `profiler.*` commands; every app on the agent
module also has `profile_self`. The full tables are in `docs/Automation.md` ▸ Profiler operations.

In tests:

```swift
let capture = ProfileCapture.record { app.step(frames: 60) }
XCTAssertLessThan(try XCTUnwrap(capture.zoneStat("layout")).p95Ms, 0.5)
```

`ProfileCapture.record` records in process, with no socket. Its zones exist only in profiling
builds, so budget tests run with `python3 Tools/test.py --profiler <targets>`.

## Testing

The plan, what each layer covers and why: `docs/ProfilerTestPlan.md`.

| Layer | Where | Run |
| --- | --- | --- |
| Recording | `ProfilerRuntimeTests`; the call sites in `MetalGraphicsLibTests.ProfilerInstrumentationTests` (real only in a profiling build) | `swift test --filter ProfilerRuntimeTests`; `python3 Tools/test.py --profiler MetalGraphicsLibTests` |
| Captures | `ProfilerModelTests`, damaged files in `CaptureDamageTests` | `swift test --filter ProfilerModelTests` |
| The app | `ProfilerAppTests`: commands (`ProfilerCommandTableTests` has a row per command), the strip, timeline, inspector, tabs, files and header by pointer, the connection's life against a server in the test process, layout across a relaunch, idle and rate limits, goldens light and dark | `swift test --filter ProfilerAppTests` (`RECORD_SNAPSHOTS=1` records goldens) |
| Budgets | `ProfilerBudgetTests` (release only) and `ProfilerSelfProfileTests` (profiling builds only) | `swift test -c release -Xswiftc -enable-testing --filter ProfilerBudgetTests`; `python3 Tools/test.py --profiler ProfilerAppTests` |
| Smoke | `Sources/SmokeChecks/ProfilerSmoke.swift` | `swift run Smoke --app Profiler` |
| End to end | `ProfilerEndToEndTests`: a real profiling Demo built, launched, recorded, relaunched, saved and reopened | `PROFILER_SLOW_TESTS=1 swift test --filter ProfilerEndToEndTests` |
| Live | `Tools/profiler_live_check.py`: audit and idle per tab, the real open panel through `native`, PNGs | `python3 Tools/profiler_live_check.py [--theme dark]` |

Tests answer the open and save panels and Reveal in Finder through `ProfilerFiles.chooseToOpen`,
`chooseToSave` and `reveal`. The panels are not modal, so the app answers automation while one is
up.

## Format and transport

- **Transport:** one Unix socket per process, at `/tmp/metalgraphics-profiler-<uid>/<pid>.sock`
  (or in `METALGRAPHICS_PROFILER_DIRECTORY`, which the Profiler looks in and passes to the apps it
  launches), announced by `<pid>.json`.
- **Chunks:** everything on the socket is chunks, an 8-byte header (kind, length) and a payload.
  The kinds are `hello`, `thread`, `string`, `events` (packed 24-byte `ProfilerEvent`s),
  `samples`, `images`, `tree`, `dropped`, `end`, and `control`/`reply` for the Profiler's
  requests (`hello`, `start`, `stop`, `tree`, `images`).
- **Captures:** a `.mgtrace` is `MGTRACE1` followed by the chunks as they arrived.
- **Sessions:** a relaunch starts a new `hello` session in the same capture, with its ids
  remapped.
- **Recording:** each thread writes into its own preallocated ring of 32k events, and a
  collector thread drains them every 10 ms. When a ring is full its events are dropped, and the
  drops are reported (the header shows them, with ▲). See `Sources/ProfilerRuntime/ProfilerFormat.swift`.

## Costs

| Situation | Cost |
| --- | --- |
| Normal build | Nothing: the benchmarks and baselines measure this build. |
| Profiling build, not recording | One relaxed atomic load per call site. |
| Recording | About 20–40 ns per event, around 30 events per frame. Recording frames build their encoders from pass descriptors with timestamp sample buffers. |
| Allocation hook | A few atomic adds per malloc. |
| Sampler | Each sampled thread is suspended for some 10–20 µs a sample, 1–2 % at 1 kHz. |

A profiling build's absolute times run a little high, so use the normal build for totals and the
profiling build for where time goes.

## CPU time by phase

The samples say where any UI spends its CPU, ours or SwiftUI's, in one set of phases
(`FramePhase`, `ProfilerModel/Phases.swift`): driver, state and diffing, layout, text, build
drawing, encode and commit, GPU wait, run loop, profiler (the recording's own work) and other.
Only the UI threads count (those frames ran on) and only samples taken while the thread ran
(`ProfilerSampleFlags.waiting` leaves out a sleeping run loop). A sample's phase: the profiler's
frames or Core Text anywhere on its stack; else the innermost precise zone open at it (our zones:
`layout`, `render`, `encode`…); else the innermost symbol of the most specific tier of
`PhaseTable.rules` (a layout under SwiftUI's attribute graph is layout, the attribute graph under
Core Animation's commit is state); else a coarse zone (SwiftUI's `commit`); else other, listed
by symbol so the rules can grow. Milliseconds per frame are samples × the sampling interval over
the frames. `zonePhaseTimes` gives our UIs' exact times per phase from zones, to check the
sampling against (they agreed within 2 % on s2). Stats ▸ Phases, Compare ▸ By phase,
`profiler.phases`, the agent's `profile_phases` and `swift run mgtrace phases FILE…` all read
it; `mgtrace stacks FILE --phase other` shows what the rules miss. The comparison it was built
for: docs/UIProfileComparisonPlan.md.

## Limits

- Stack-boundary sampling gives per-pass GPU times, not per-draw ones.
- `malloc_logger` is an undocumented libmalloc hook.
- The sampler walks frame pointers and needs arm64.
- Immediate windows send no element tree. Headless windows (`HeadlessApp`) are not in
  `WindowRegistry`, so the Profiler cannot ask for their trees.
