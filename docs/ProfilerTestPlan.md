# Profiler test plan

This plan tests every Profiler feature at the layer where its bugs would show, and makes each
test fail when the feature breaks. It covers the recording runtime, the capture model and the
app. The app is covered through commands, real pointer input, goldens, smoke checks and one
live, real-process run.

## Status (built 2026-12-10)

All eight milestones are built, on one branch with a commit each (one PR rather than eight).
80 new tests (70 in `ProfilerAppTests`, 6 in `ProfilerModelTests`, 3 instrumentation, 1
runtime), 22 goldens, 3 smoke checks, the opt-in end-to-end test and `Tools/profiler_live_check.py`.
How to run each layer: `docs/Profiler.md` ▸ Testing.

The tests found eight bugs, each fixed with its test red first:

1. A relaunched target was recorded again with the allocation hook on, whatever the recording
   had (only the sampler was carried over).
2. The frames header's statistics dropped their last update inside the quarter-second throttle:
   a capture opened soon after launch kept "no frames".
3. The elapsed time in Stop stood still while the app drew nothing (an idle app sends no data).
4. `profiler.flameFocus`, `profiler.spikes` and `profiler.useAsBaseline` accepted bad arguments
   (a malformed path, any count, an empty capture).
5. `docs/Automation.md` named error codes (`target_not_found`, `zone_not_found`) the code never
   answers.
6. A profiling build ignored `METALGRAPHICS_PROFILER_DIRECTORY`, so an isolated Profiler could not
   find the apps it launched.
7. `Target` was not a label through MCP: the chip's text hid its `.help`.
8. The open and save panels were modal: while one was up the app answered no automation and
   `native` could not reach it.

Departures from the plan below:

- One PR, not one per milestone.
- Dropped: the `Tracks` scroll keeping its place (an immediate scroll offset the tests cannot
  read), the samples graph's "symbolicating" state (synthetic captures resolve at once; the
  end-to-end test covers real symbolication), and a model-side reconnect test (the app tests
  restart a real server).
- The live check's audit found the library `Table`'s column grips too small (8 pt) and partly
  under the sort areas beside them, in Stats and Compare. Fixed in `MetalGraphicsLib`: the grips
  are 12 pt and the sort areas stop at their edges (`TableHeaderAuditTests`); every tab now
  audits clean.
- Not reached: the Renderer's traffic lights and a real mouse in the title-bar strip. Captures
  hold window content only, so these need a screenshot or `uidrive`.

## What "properly tested" means here

A feature counts as tested when:

1. **Its logic** has a unit test on known numbers (model or session).
2. **Its control** is driven by real input in the headless app (`HeadlessApp`: click, drag,
   scroll, keys). The test checks the visible result and the session state, not only the
   command.
3. **Its command** is tested, including invalid arguments, and appears in a smoke check.
4. **What it looks like** is a golden in light and dark, if it draws something of its own.
5. **Running it costs nothing** when nothing happens: the app goes idle, and steady frames
   don't allocate.
6. **What headless can't reach** (real processes, sockets across processes, AppKit panels, the
   real title bar) is covered once, by an opt-in slow test or a scripted live check.

For subtle wiring, each new test is checked once against broken code: comment out the line it
guards, see it go red, then restore the line.

## Where it stands (2026-12-10)

| Target | Tests | Strong on | Weak on |
| --- | --- | --- | --- |
| `ProfilerRuntimeTests` | 27 | rings, drops, strings, trees, server ops, sampler, allocation hook, images | GPU timestamp passes only in `MetalGraphicsLibTests` |
| `ProfilerModelTests` | 53 | decoding (byte-split, sessions, remap), analysis on known numbers, connection, symbolicator | damaged files (only the missing magic is tested), large analyses |
| `ProfilerAppTests` | 67 + 10 smoke checks | header (11 + goldens), dock and tabs moved by commands and drags, commands, agent tools, attach/record via an in-process server, a faked launch | **the frame strip and timeline wired to the session**, the zone inspector UI, reconnecting, goldens beyond the header |
| `ImmediateUITests` (profiling widgets) | 16 | `frameStrip`, `timelineTrack` and flame graph hit-testing, pan/zoom, light/dark parity, zero allocations | — (the widgets alone; nothing checks the app acts on their results) |
| Instrumentation | 3 + 1 + 6 | a retained frame's zones/redraws, an immediate frame's passes, `profile_self` | `@Model write`, `withCause` attribution, trees after a tree-order rebuild |

The biggest hole: `FramesView.stripFrame` and `TimelineView.apply` / `pan` turn widget results
into selection, follow, scroll, zoom and pan. No test clicks the real `Frames` strip or
`Timeline` in the app. Only the session's math (`testZoomAndPanMath`) and the widgets alone are
covered.

## Feature matrix

Each row lists what exists, what is missing, and where the new tests go. **New** files are named;
the rest extend the file named.

### Recording (ProfilerRuntime, instrumentation)

| Feature | Today | Missing → add |
| --- | --- | --- |
| Zones, frames, rings, drops, strings | `ProfilerRecorderTests` (14) | — |
| Server: hello/start/stop/tree/images, one client | `ProfilerServerTests` (4) | A client that disconnects in the middle of a chunk; a `tree` request while not recording |
| Sampler | `ProfilerSamplerTests` (3) | The main thread is sampled; a sampled thread that exits mid-recording |
| Allocation hook | `ProfilerAllocationsTests` (3) | Two recordings back to back leave one hook (the count is not doubled) |
| Redraw causes | macro expansion tests; one retained frame | Under `--profiler`, `ProfilerInstrumentationTests`: a `@State` write is attributed by name, a `@Model` write is `model write`, `withCause` attributes the invalidations inside it, and the tree is re-sent after a tree-order rebuild |
| GPU passes | synthetic data, analysis | Under `--profiler`, the headless offscreen Metal frame yields a `frame` GPU pass with a positive duration |
| Off cost | — | A build without the flag: `nm` finds no `Profiler.zone` calls in a hot function (a one-off check script in `Tools/`, not a test) |

### Capture model (ProfilerModel)

| Feature | Today | Missing → add |
| --- | --- | --- |
| Decode, sessions, remap, save/load | `CaptureTests` (14) | **Damaged files:** truncated at every chunk boundary and at random offsets, a length field past the end, an unknown chunk kind. Each must decode what comes before the damage and never crash (seeded fuzz, 500 cases, in `CaptureTests`) |
| Analysis | `AnalysisTests` (14) | Two sessions in one capture: frame stats and flame rows don't mix ids; a range selection across a session boundary |
| Connection | `ConnectionTests` (5) | A server that restarts at the same path (the reconnect path, seen from the model) |
| Symbolicator | `SymbolicatorTests` (11) | — |
| Scale | a million events decode fast | Analysis on a 50k-frame synthetic capture stays under a time budget (frame stats, zone stats, flame rows; release only, like the immediate budgets) |

### App: session and connection lifecycle

| Feature | Today | Missing → add |
| --- | --- | --- |
| List, attach, record, stop, detach | `ProfilerCommandsTests`, `ProfilerLiveTests` (in-process `ProfilerServer`) | — |
| Launch | faked build and start; a failed build | Opt-in real build (see *Slow tests*) |
| **Reconnecting** | none | `ProfilerLiveTests`: stop the server while recording → `status` is `reconnecting` and the header shows it in warning. Start a server again for the same app → it reattaches, a second session starts in the same capture, and the frame count keeps growing |
| Target exits | none | The server goes away for good → `status` ends in `attached` or `idle` (whichever the code means), the capture is kept, and Save still works |
| Drops | header test with a set notice | Make a real ring overflow through the in-process server → `dropped` > 0 and the header shows "▲ … dropped" |
| Detach while recording | none | Recording stops, the capture stays, and Follow turns off and is disabled |
| Attach to another target | none | The new attach replaces the old one, the capture starts over, and no events from the old target arrive |

### App: header

Mostly done (`ProfilerHeaderTests`, 11 tests and two goldens). Add:

- the **Target menu** opened by pointer: its items, and that every running build listed comes
  from `profiler.list` (two in-process servers);
- **Record → Stop by pointer** against an in-process server, with the elapsed clock inside Stop
  stepping on the fake clock (`0:00` → `0:02`);
- **Compare with Baseline…** with no baseline: it asks for a file. It must go through the file
  panel seam, which needs a stub. Check that the seam is called; the panel itself is covered by
  the live check.

### App: frame strip (new file `ProfilerStripTests.swift`)

All by real input on the `Frames` strip, over a fixed synthetic capture:

1. A click on a bar selects that frame. The timeline, the inspector and `selectedFrame` follow.
2. A drag across bars selects a range. The header's `summaryOf` becomes `range`, and the Stats
   and Flame tabs count only those frames.
3. The wheel scrolls by whole frames. A click after scrolling still picks the bar under the
   pointer (no off-by-scroll).
4. While recording with Follow on, the strip pins the newest frame. A click or a scroll turns
   Follow off; `profiler.follow on` brings it back and the strip jumps to the end.
5. `profiler.selectFrames` on a frame scrolled out of view scrolls it into view (`revealFrame`).
6. Wakes are dashed and frames over 16.7 ms get the red dot (golden, below).

### App: timeline (new file `ProfilerTimelineTests.swift`)

1. A click on a zone selects it. The inspector shows it, and `selectedZone` names the thread and
   index.
2. A drag and a sideways scroll pan `visible` by the right number of milliseconds.
3. ⌥-scroll zooms about the pointer: the time under the pointer stays put.
4. Picking another frame resets the visible window to that frame.
5. Lanes appear only with their data: `GPU` only with GPU passes, `Samples` only with samples,
   `Allocations` only with the malloc counters (a capture recorded without them has none).
6. The vertical scroll of `Tracks` keeps its place when a new frame is picked.

### App: zone inspector (new file `ZoneInspectorTests.swift`)

1. Empty state with no zone selected.
2. A selected zone shows its duration and self time, the count, mean and p95 over the
   selection, the histogram, its children and this frame's redraws. Values come from known
   synthetic numbers.
3. A range selection changes the statistics but not the zone.
4. Clicking a child selects it, if the inspector supports that; if not, write down that it
   doesn't and leave it out.

### App: dock tabs (extend `DockTabsTests`)

| Tab | Today | Missing → add |
| --- | --- | --- |
| Flame graph | zones of the selection, the Source picker, Reset | **Clicking a row focuses it** by pointer (`flameFocus` becomes that path, and Reset clears it); samples with symbolication pending show the pending state, then the names |
| Stats | listing, row → zone, sort by header | Sort direction toggles on a second click; a range changes the numbers |
| Redraws | tree, why-it-redrew, the Metric picker | **`Window wireframe`** shows the selected element's frame; clicking a wireframe rect selects that element; a capture from an immediate window says it has no tree |
| Allocations | charts the counters; the empty state | — |
| Compare | baseline flow, Swap, Only ±5% | A baseline from another app still compares by zone name; `no_baseline` through the command |

### App: panels and docking

Strong already (sashes by pointer, moves by drag and command, reset). Add:

- **The layout survives a relaunch**: move Stats beside Flame, send Compare to a window of its
  own, `relaunch` the headless app, and the same groups, front tabs and sizes come back. (Only
  the front tab is tested today.)
- A tab dropped by pointer on the **inspector's** and the **timeline's** edge markers (the
  tests cover only a tab group's).

### App: files and state

| Feature | Today | Missing → add |
| --- | --- | --- |
| Save/open, baseline from file | round trip; smoke check | **A damaged file** opens what it can and shows a notice, or refuses with a notice. Never a crash or an empty window with no message |
| Save while recording | none | Saves the frames so far; recording goes on |
| `state.save` / `state.restore` | capture, selection, tab, Follow | The selected zone and the visible window (if they are meant to be restored; check against `docs/Automation.md`) |
| Reveal in Finder | label only | Through a seam (the `NSWorkspace` call) checked once; the real thing in the live check |

### App: automation and agent

| Feature | Today | Missing → add |
| --- | --- | --- |
| `profiler.*` commands (30) | most have a test | **A table test** (`ProfilerCommandsTests`) that runs every registered command with valid and invalid arguments. It fails when a command is added without a row, so a new command can't land untested |
| Labels | `audit` in smoke | `audit` reports nothing on each tab and with the attach sheet open (smoke) |
| Agent tools | `ProfilerAgentTests` (7) | `profile_select` with a `tab` moved to a window of its own still brings it forward |
| Coverage | `Tools/coverage.py` (Profiler has no menus) | Run it in milestone 7; it should list no Profiler gaps |

### Non-functional

| Check | Today | Add |
| --- | --- | --- |
| Idle | empty, synthetic, every tab | Idle **while recording with no frames arriving** (an attached, silent server): only the clock in Stop redraws, once a second |
| Header rate | none | Fed 120 frames/s on the fake clock, the header re-renders at most 4 times a second |
| Live notifications | none | `changes` notifies at most 30 Hz under a burst |
| Large capture | none | A 50k-frame synthetic capture: open it, select a range of 10k, switch every tab. Each step's frame stays under a budget (release, serial, like `ImmediateBudgetTests`) |
| Allocations | the widgets alone | A steady frame of the Profiler window, recording with nothing new, allocates nothing in the strip's and timeline's immediate frames (`--profiler` off; the `ImmediateBudgetTests` method) |
| Dogfood | none | `python3 Tools/test.py --profiler ProfilerAppTests`: `ProfileCapture.record` around switching tabs on a large capture, with a `layout` p95 budget |

### Goldens (new file `ProfilerGoldenTests.swift`)

Fixed seed, 1240×840, light and dark. Each shot is clipped to its panel, so a change elsewhere
doesn't redraw every PNG:

- the frame strip with a selection and a range, wakes and slow frames;
- the timeline with every lane;
- the zone inspector;
- each tab: Flame graph (zones, and samples), Stats, Redraws with the wireframe, Allocations,
  Compare;
- the empty window, and the attach sheet.

That is about 11 shots × 2 appearances = 22 PNGs.

### Slow and live (opt-in)

**`PROFILER_SLOW_TESTS=1`** (as `EDITOR_SLOW_TESTS`), `ProfilerEndToEndTests`, skipped
otherwise:

1. `profiler.launch` Demo (debug): a real `MG_PROFILER=1` build in `.build/profiler`, a real
   process and socket. `wait` for `recording`, then 2 s of frames.
2. Real window zones (`update`, `render`, `encode`), GPU `frame` passes, element trees, and
   samples that symbolicate with `atos -p` (a `thread_start` frame by name).
3. Kill and restart the Demo: `reconnecting`, then a second session in the same capture.
4. Stop, save, open: the same frame count.

**Live MCP check** (one script, `Tools/profiler_live_check.py`, on `Tools/mcp_client.py`), for
what nothing above reaches:

- the native Open, Save and Open Baseline panels through `native`;
- Reveal in Finder;
- traffic lights centred in the Profiler, Editor and **Renderer** (the Renderer is unchecked
  since #149);
- a real-mouse click in the taller title-bar strip (`uidrive`): the header's controls get it,
  and an empty part drags the window;
- `perf` idle after Stop; `audit` clean on each tab.

## Milestones

Each milestone is its own PR (feature-pr), with scoped runs.

| # | Work | New tests (about) | Run |
| --- | --- | --- | --- |
| 1 | Strip and timeline wired by real input (`ProfilerStripTests`, `ProfilerTimelineTests`) | 12 | `swift test --filter ProfilerAppTests`, smoke Profiler |
| 2 | Zone inspector, plus the tab interactions not yet driven | 10 | same |
| 3 | Connection lifecycle: reconnect, exit, drops, detach, another target | 6 | `ProfilerAppTests`, `ProfilerModelTests` |
| 4 | Damaged files (model fuzz plus app notice), save while recording, relaunch layout, state | 7 | `ProfilerModelTests`, `ProfilerAppTests` |
| 5 | Goldens | 22 PNGs | `--filter ProfilerGoldenTests` |
| 6 | Non-functional: idle while recording, the 4 Hz / 30 Hz caps, large-capture budgets, allocations, dogfood | 6 | release `--filter ProfilerBudgetTests` serially; `Tools/test.py --profiler ProfilerAppTests` |
| 7 | Instrumentation under `--profiler`; the command table test; smoke checks for strip, timeline, inspector, reconnect; coverage | 8 + 4 smoke | `Tools/test.py --profiler MetalGraphicsLibTests ProfilerAppTests`, `swift run Smoke --app Profiler`, `Tools/coverage.py` |
| 8 | Slow end-to-end test and the live MCP script | 1 + script | `PROFILER_SLOW_TESTS=1 swift test --filter ProfilerEndToEndTests`; the script |

About 70 new tests, 22 goldens, 4 smoke checks, one slow test and one live script.

Some milestones may expose bugs, most likely 3 (reconnect) and 4 (damaged files). Each bug gets
fixed in the same PR as its test, red first.

## Not in scope

- Benchmarks (`Tools/bench/run.py`), which run only on request.
- The Agent app's chat, which is tested in `MetalGraphicsAgentTests`. Only the Profiler's agent
  link and tools are covered here.
