# Profiler — plan

A profiler of our own, with our own UI: a separate **Profiler app** (`swift run Profiler`) that finds or launches a
MetalGraphics app built with profiling compiled in, streams what its frames do, and shows it live and from saved
captures. It shows instrumented zones on every thread, GPU pass timings, why each frame redrew, allocations and counters,
and a stack sampler's view of what the zones miss. It replaces nothing: `FrameProfiler` (`METALGRAPHICS_PROFILE=1`,
averages printed every two seconds) and `AutomationFrameStats` (the MCP `perf` numbers) stay as they are.

## Status

Planned on 2026-12-10 against `main` at 59ba8e4, and built the same day, milestones 0–10. The design is the
**Profiler** page (group Screens) on the "MetalGraphics Frosted Glass" canvas
(https://claude.ai/artifact/MxLvtzovjjZmjCcsg5ntF7). How to use it is in `docs/Profiler.md`.

It was checked live: a profiling build of the Demo (`MG_PROFILER=1`) was attached, recorded, driven, stopped, saved
and reopened, all through MCP. That run showed:

- zones from every frame pass, GPU passes, samples symbolicated to Swift names, allocation and dirty-cell counters;
- redraws with their causes: `selected`, an `@State` name from the macro, and `opacity`, an animated property.

Departures from the plan:

- **Transport.** One socket per process carries both the control requests and the data, all as chunks
  (`control`/`reply` kinds), instead of a control socket plus a data socket. Discovery is its own folder,
  `/tmp/metalgraphics-profiler-<uid>`, not the automation one.
- **`.mgtrace` files.** A file is the magic followed by the chunks as they arrived, with no footer index. Loading
  it builds the index in one pass (1M events in about 0.7 s in debug).
- **The flag.** Only the call sites are behind `MG_PROFILER`. The recording machinery (`ProfilerRuntime`) is
  always compiled, so its tests run in normal builds.
- **GPU passes.** Timed passes are `frame`, `shapes` and `present` in `Graphics2D`, and `scene` in `SceneGPU`.
  `SceneGPU` reports its whole command buffer from Metal 4 feedback, not a counter heap. Vector bakes are not
  timed separately: that needs `VectorBaker` to take a pass descriptor.
- **Element trees.** Only retained windows send them. Immediate windows send none, and headless windows (not in
  `WindowRegistry`) are not asked.
- **Widgets.** The three widgets are one engine (`MetalGraphicsCore/Profiling`, like `ChartEngine`), drawn by both
  `ui.frameStrip`/`ui.timelineTrack`/`ui.flameGraph` and the retained `FrameStrip`/`TimelineTrack`/`FlameGraph`.
  Their stories sit in a "Profiling" group in both storybooks.
- **Chat.** The Profiler has no in-app chat panel. As `main` now does for every app, it serves an agent link and
  the Agent app holds the chat. Its `profile_*` tools are published over MCP as `profiler_<tool>`.
- **Symbolication.** It runs in the background, from the images the app sends. Until it is done, a sample reads as
  its address.

## Decisions

| Question | Decision |
| --- | --- |
| Where the UI lives | A separate app. It can't skew the frames it measures, and it outlives the target when that crashes or relaunches. |
| UI stack | A retained shell (`DockArea`, `Sidebar`, `Form`, tables), with the timeline, frame strip and flame graph drawn in an `ImmediateRegion`, from flat arrays every frame. |
| What is captured | Instrumented zones and frames, GPU pass timings, redraw causes, allocations and counters, stack samples. |
| Captures | A live ring you can pause and scrub, plus save and load (`.mgtrace`). Two captures can be compared. |
| Builds | Behind a compile flag only (`MG_PROFILER`). Without it the instrumentation compiles to nothing. With it, the instrumentation is in debug and release builds alike. |
| Attaching | The app discovers running profiling builds, and can also build and launch one itself, then reattach after a relaunch or hot reload. |
| `FrameProfiler` | Stays alongside, untouched, for quick checks in normal builds. |
| Sampler | In v1: an in-process stack sampler on the window threads. |
| Targets | Retained apps (Demo, Editor, Storybook, Renderer), immediate apps (ImmediateStorybook, `AppScene` apps), and `BenchMetalGraphics`. |
| Automation | `profiler.*` commands, agent tools that read a capture, and an XCTest helper that asserts zone budgets. |
| Design | Board first: a Profiler board on the "MetalGraphics Frosted Glass" canvas before any UI is built. |

## Architecture

```
 target app (built with MG_PROFILER)                          Profiler app
 ┌──────────────────────────────────────────┐                 ┌────────────────────────────────┐
 │ window threads, main thread, workers      │                 │ ProfilerModel (UI-free)        │
 │   zone/frame/counter/redraw events        │                 │   chunk decoder, string table  │
 │   → per-thread SPSC ring (preallocated)   │                 │   frame index, zone trees      │
 │ sampler thread → sample ring              │   control: JSON │   aggregates, compare          │
 │ Metal completion → GPU pass ring          │ ◀──────────────▶│   capture file read/write      │
 │                                           │   data: binary  │ ProfilerApp                    │
 │ collector thread: drains every ~10 ms,    │ ──────────────▶ │   retained shell               │
 │   writes chunks to the data socket        │                 │   ImmediateRegion timeline     │
 └──────────────────────────────────────────┘                 └────────────────────────────────┘
```

### Targets

| Target | Depends on | Holds |
| --- | --- | --- |
| `ProfilerRuntime` (new) | nothing (Foundation, Darwin, Metal) | the event API, per-thread rings, collector, sampler, malloc hook, the sockets. Every type in it compiles to empty stubs without `MG_PROFILER`. `MetalGraphicsCore` and `ImmediateUI` depend on it. |
| `ProfilerModel` (new) | Foundation | the capture format, decoding, frame and zone indexes, aggregation, compare, symbolication results. Tested in `ProfilerModelTests` (fast, no Metal). |
| `Profiler` (new executable) | `MetalGraphicsLib`, `ImmediateBridge`, `ProfilerModel`, `MetalGraphicsAgentUI` | the app: attach list, recording, views, automation, its agent. |
| `MetalGraphicsLib` / `ImmediateUI` | — | generic components the board calls for (`FrameStrip`, `FlameGraph`, `TimelineTrack`), public, each with a story in both storybooks. Profiler-specific views stay in the app. |

### The flag

`Package.swift` reads `MG_PROFILER` from the environment and adds `.define("MG_PROFILER")` to every target's
`swiftSettings`. Profiling builds use their own scratch path, so switching never rebuilds the normal `.build`:

```bash
MG_PROFILER=1 swift build --scratch-path .build/profiler -c release --product Editor
```

The Profiler app's launch flow runs exactly this, then starts the binary. `Tools/test.py` gets `--profiler`, which
does the same for `ProfilerRuntimeTests` and the budget helper's tests.

### Instrumentation API

```swift
Profiler.frame(window: id)                  // marks a frame boundary on this thread
Profiler.zone("layout") { … }              // closure form, @inline(__always); StaticString names
let z = Profiler.begin("encode"); …; Profiler.end(z)   // for spans that cross a closure
Profiler.counter("dirtyCells", n)
Profiler.redraw(element: id, kind: .layout, cause: .state("isHovered"))
```

- Names are `StaticString`. They're interned by address into a string table that's sent once per name, so a zone
  event is 16 bytes: a timestamp, a name id and a begin/end bit.
- No RAII `~Copyable` guard: Swift may end its lifetime after its last use, so a zone could close early. Closures and
  explicit begin/end pairs only.
- Each thread writes to its own single-producer ring, which is preallocated when the thread registers. A full ring
  drops events and counts the drops, so a frame never blocks or allocates.
- Timestamps are `mach_absolute_time`, which is shared with the Profiler app on the same machine. GPU timestamps are
  converted with `MTLDevice.sampleTimestamps` correlation pairs, taken once a second.

### Where zones go first

| App kind | Zones |
| --- | --- |
| Retained | `RootViewRenderer.frame`, `UIContext.update` (hit-test, animations, layout), `UIContext.render`, `Graphics2D.endFrame` (grid mapping), `GraphicsGrid2D.updateBuffers`, upload, encode, GPU wait: the `FrameProfiler` phases, as zones. Also text shaping (`EditorLayout`), glass passes, image decoding, `TextEditor` styling. |
| Immediate | `ImmediateContext` record, layout, hit-test, frame hash, draw. Zones write into the preallocated ring only, so `ImmediateBudgetTests` stay green with the flag on. |
| Main thread | AppKit event dispatch, posts to and from window threads (`docs/Threading.md`), `DockWindows` moves. |
| Benchmarks | `BenchKit` marks each scenario and phase. `run.py --capture` saves a `.mgtrace` next to its report. |

### GPU pass timings

- `Graphics2D` (Metal 3 command buffers): an `MTLCounterSampleBuffer` with timestamp samples at stage boundaries on
  each render and compute pass encoder (shapes, text, vectors, glass). Apple GPUs sample only at stage boundaries, not
  per draw, so passes are the finest grain available.
- `SceneGPU` (Metal 4): an `MTL4CounterHeap` of timestamps around each pass. The command buffer's
  `gpuStartTime`/`gpuEndTime` stays as the frame total.
- Results are resolved on the completion handler and written to a GPU ring, tagged with the CPU frame that encoded
  them, so the timeline draws the GPU track under the right frame.

### Why it redrew

- `UIContext.invalidate` and `invalidateLayout(of:)` record the element id, the kind (render or layout) and a cause:
  a ReactiveUI state write (the macro passes the property name), an animation tick, input, a theme change, or layout
  propagating from a child.
- `GraphicsGrid2D` records which cells each frame dirtied and the element that dirtied each one.
- Per element per frame: layout calls, layout skips (the `skipsLayout` fast path), draw calls, and shapes emitted.
- The Profiler asks for an element tree snapshot (ids, types, labels, frames, reusing `AutomationInspector`) when it
  attaches and whenever the tree changes, and joins redraw events to it.
- Immediate apps report widget ids with the same events. Their cause is the frame hash changing, plus which widget
  changed it.

### Allocations and counters

- Allocations: a `malloc_logger` hook counts mallocs, frees and bytes per thread, with no stacks, so it stays cheap.
  The counts go into the thread's ring at each frame boundary and plot as series per frame.
- ARC and exclusivity checks have no cheap hook. They come from the sampler instead, split into categories the way
  `Tools/bench/profile.py` already does (ARC, exclusivity, struct copies, hashing, casts, malloc, Core Text).
- Counters: the `FrameProfiler.Count` sizes (elements, shapes, glyphs, vectors, filed shapes, dirty cells, max per
  cell, glass passes), plus any `Profiler.counter`.

### Stack sampler

- A sampler thread running at about 1 kHz: for each registered window thread, `thread_suspend`, `thread_get_state`,
  walk the frame pointers (always present on arm64 Apple platforms), `thread_resume`. Up to 64 frames per sample, into
  a preallocated sample ring.
- While a thread is suspended, the sampler must not allocate, lock or log, or it can deadlock on a lock the suspended
  thread holds. Everything it touches is preallocated, and symbolication happens elsewhere.
- Symbolication happens in the Profiler app, not the target. The target sends its loaded images (path, UUID, slide)
  when the Profiler attaches and whenever `dyld` adds one. The app symbolicates with `atos`-style lookups and
  demangles with `swift_demangle`, caching by image UUID. A hot reload loads a new image, so its symbols come through
  the same path.
- In the UI: a sampled flame graph per frame selection, and samples laid under the zones on the timeline, so time
  inside a zone that has no child zones shows which functions it went to.

### Transport and discovery

- Control goes over `AutomationSocketServer` with mode `"profiler"`, so it uses the same discovery folder and
  user-only socket as the agent link. The commands are attach, detach, start, stop, tree snapshot, image list and
  sampler on/off, as JSON `AutomationValue`s.
- Data goes over a second Unix stream socket named in the control reply, carrying binary chunks: a header (kind,
  thread, length) and a payload of packed events. A 1 MB chunk per ~10 ms drain is the upper bound before events are
  dropped.
- The app lists every published `"profiler"` socket. Launch builds the target with the flag (above), starts it, and
  waits for its socket. When the target relaunches (InjectionNext, `relaunch`), the app keeps the capture and
  continues it with a new session marker.

### Capture model and file

- In the app, the live view keeps a ring of the last N seconds (60 s by default). Pause freezes it, and Save writes
  either the ring or the whole recording.
- `.mgtrace`: a chunked binary file that stores the chunks as they arrived, plus a footer index of frame offsets, the
  string table, the element tree snapshots, the image list and symbols. Loading it is mmap plus building the index,
  with no reparse per view.
- `ProfilerModel` builds frames (begin, end, thread, drawn or skipped, wake), zone trees per frame, aggregates over a
  selection (count, total, self, mean, p50, p95, max), and per-zone deltas between two captures.
- Exporting to Chrome trace JSON (Perfetto) is a small later add-on, not in v1.

## Views

Each one is drawn on the board first (milestone 0), in light and dark.

1. **Attach list.** Running profiling builds (app, pid, windows), and Launch… (app picker, debug or release).
2. **Frame strip.** One bar per frame, coloured by phase, with lines for the 60 and 120 Hz budgets and wakes marked
   apart. Click to select a frame, drag to select a range.
3. **Timeline.** A track per thread (zones nested by depth), then GPU passes, counters as small line charts, and
   samples. Zoom and pan down to microseconds. Hover shows a tooltip with the duration and self time. Click selects a
   zone, and its stats open in the side panel.
4. **Flame graph and stats table.** Zones, or samples, aggregated over the selected frames, as an icicle graph,
   plus a sortable table of count, total, self, mean, p95 and max. Clicking a row highlights that zone on the timeline.
5. **Element heatmap.** The target's element tree and a wireframe of the window, tinted by layout, draw or redraw
   count over the selection. The selected element shows a "why it redrew" trail: each frame and its cause.
6. **Compare.** Two captures, or one against a baseline: per-zone deltas (a table sorted by change) and the two
   frame-time distributions overlaid.

## Automation and the agent

- Commands (the UI's own paths): `profiler.list`, `profiler.attach`, `profiler.launch`, `profiler.record`,
  `profiler.stop`, `profiler.save`, `profiler.open`, `profiler.selectFrames`, `profiler.selectZone`,
  `profiler.zones` (aggregates as JSON), `profiler.redraws`, `profiler.compare`. Every control is reachable by label.
  The commands go in `docs/Automation.md` and the app-control skill, and the app gets a smoke suite in
  `Sources/SmokeChecks` (it attaches to a headless Demo with the flag on, records 1 s, and checks it got frames and
  zones).
- Agent: the Profiler adopts the agent module (`AgentSessionHost`, `AgentPanelHost`) with `profile_*` tools:
  `profile_summary`, `profile_frame` (the zone tree of one frame), `profile_spikes` (the slowest frames and what grew),
  `profile_redraws`, `profile_compare`. Its app graph provider adds capture, frame and hot-zone nodes. The other apps'
  agents get one tool, `profile_self`, that records N seconds of their own app in process and returns the summary.
- Tests: `ProfileCapture.record { … }` in a test support target runs a `UIHarness` or `HeadlessApp` block in process,
  with no socket, and returns the model. For example:
  `XCTAssertLessThan(capture.zone("UIContext.update").p95, .milliseconds(0.5))`. These tests run only in flag builds
  (`Tools/test.py --profiler`).

## Milestones

| # | Milestone | Done when |
| --- | --- | --- |
| 0 | **Profiler board** on the design canvas: attach list, frame strip, timeline, flame graph and table, heatmap, compare, light and dark. | The board is approved, and the components the library lacks are named. |
| 1 | **Runtime and flag**: `ProfilerRuntime`, `MG_PROFILER` in `Package.swift`, rings, collector, control and data sockets, discovery, zones in the retained and immediate frame passes and on the main thread. | `ProfilerRuntimeTests` pass (rings, drops, chunk encoding). `ImmediateBudgetTests` stay green with the flag on and off. A normal build has no profiler symbols. |
| 2 | **Capture model**: the `.mgtrace` format, decoder, frame and zone indexes, aggregates, save and load. | `ProfilerModelTests` cover round trips, aggregates and a 1M-event file loading in under 1 s. |
| 3 | **App shell and timeline**: the attach list (discover and launch), recording, frame strip, timeline in an `ImmediateRegion`, side panel, the `profiler.*` commands, the smoke suite. | The live timeline of the Editor scrolls at 120 Hz with 60 s in the ring. The smoke check and headless tests pass. |
| 4 | **GPU pass timings** in `Graphics2D` and `SceneGPU`, and the GPU track. | Glass, text and shape passes show under their frames in the Storybook and the Renderer. |
| 5 | **Flame graph and stats table**, with `FrameStrip`, `FlameGraph` and `TimelineTrack` in the library, with stories in both storybooks and goldens. | `ParityTests` and `ComponentGoldenTests` pass. |
| 6 | **Redraw causes and element heatmap**, including the ReactiveUI macro passing property names. | Hovering a Demo button shows one render invalidation, caused by `isHovered`, on that element. |
| 7 | **Allocations and counters**: the `malloc_logger` hook and the counter tracks. | The allocations a scroll in the Editor makes per frame show up, and are zero for the immediate apps in steady state. |
| 8 | **Stack sampler**: the sampler thread, image list, symbolication in the app, the sampled flame graph, samples on the timeline, the ARC and category split. | Sampling an Editor scroll at 1 kHz costs under 2% of the window thread, and the top functions match `Tools/bench/profile.py` on the same scenario. |
| 9 | **Compare and benchmarks**: the compare view, baselines, `run.py --capture`. | Two `s4-scroll` captures compare with per-zone deltas. |
| 10 | **Agent and test helper**: the `profile_*` tools, `profile_self`, app graph nodes, `ProfileCapture.record`, docs (`docs/Profiler.md`) and the CLAUDE.md section. | `MetalGraphicsAgentTests` and a budget test written with the helper pass. |

Milestones 4–8 depend only on 1–3 and can be built in parallel, each in its own worktree.

## Cost

- **Flag off:** nothing. Every call compiles away, and there is no per-frame check. This is the build the benchmarks
  and baselines measure.
- **Flag on, nothing attached:** one relaxed atomic load per zone, about 1 ns.
- **Flag on and recording:** about 20–40 ns per zone (two `mach_absolute_time` calls and a 16-byte write). At 500
  zones per frame that's 10–20 µs, or 0.1–0.2% of an 8.3 ms frame. The collector thread runs off the window threads.
  The malloc hook adds about 10 ns per allocation. The sampler suspends each window thread for 10–20 µs per sample,
  so 1–2% at 1 kHz, and it can be turned off from the UI.
- **The Profiler app:** the timeline redraws only while it's live or being navigated, and is idle when paused. Its own
  frames are held to the performance skill's checklist, like any app's.

## Risks

- `malloc_logger` is an exported but undocumented libmalloc hook. If it ever breaks, the fallback is
  `malloc_zone_statistics` per frame (counts for the whole process, not per thread).
- Suspending threads to sample is fragile: anything that allocates or locks while a thread is suspended can deadlock
  the target. The sampler code is kept tiny and preallocated, and is stress-tested in `ProfilerRuntimeTests`.
- GPU counters only sample at stage boundaries on Apple GPUs, so there are no per-draw GPU times.
- With the flag on, release builds keep the zone calls in place, which can block inlining around them. The flag-off
  build is the one to trust for absolute numbers. Profiling builds are for where time goes, not for exact totals.
- The separate scratch path doubles the build cache on disk (`.build/profiler`).
