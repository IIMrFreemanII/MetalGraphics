# Plan: profiling SwiftUI, the retained UI and the immediate UI side by side

Status: built (branch `feat/ui-profile-comparison`); M6 ran in a short form. What each
milestone found is under it.

## Goal

`docs/Benchmarks.md` already says **how much** each UI costs per frame (UI CPU per tick, total
CPU with WindowServer, memory, idle) for the same ten screens. This plan adds **where** that
cost goes, measured with profiling tools the same way for all three apps:

- per frame, the time in each phase (state and diffing, layout, building the drawing, encoding
  and committing, text, GPU, compositing);
- allocations per frame (count and bytes);
- the hottest symbols per scenario;
- the cost outside the app's process (WindowServer, GPU).

The output is a report, `docs/ProfileComparison.md`, that a sceptical reader can trust, plus a
list of the hot spots in our two UIs worth fixing.

## What exists

| Piece | What it gives | Gap |
|---|---|---|
| `Benchmarks/` (three apps, `BenchKit`, `SCENARIOS.md`) | The same screens, drivers and data in SwiftUI, retained and immediate | none |
| `Tools/bench/run.py` | Totals per tick, 2–3 runs, cores and heat checked | totals only |
| `run.py --capture` | A `.mgtrace` of each measured period, retained and immediate only (zones, samples, allocations) | **no SwiftUI capture**; the sampler's own cost is not measured |
| `run.py --trace metal\|hitches\|time` | An Instruments trace per run | traces are saved but never read into numbers |
| `ProfilerModel` | Reads `.mgtrace`: zone stats, samples, flame graph, `SampleCategory` (ARC, malloc, hashing…) | categories describe the *kind* of cost, not the frame *phase*; nothing knows SwiftUI's symbols |
| Profiler app | Opens any `.mgtrace`, Compare tab between two | Compare matches zones by name, and SwiftUI would have none |

`ProfilerRuntime` depends on nothing, and `MG_PROFILER=1` already sets the define for every
target, so `BenchSwiftUI` can link it and record the same file format.

## Method

One method for all three, cross-checked by a second where the first can't reach:

1. **Our sampler, in process, for every app.** Same rate, same threads (the UI thread: SwiftUI's
   main thread; each retained or immediate window's thread), same duration. Each sample's
   stack goes into one **phase** by a shared table (below). Phase share × measured CPU per tick
   = milliseconds per phase per frame. Because SwiftUI has no zones, our two UIs are broken
   down by samples too, so the headline numbers come from the same method; their zones then
   serve as a check on how accurate the sampling is.
2. **Zones, retained and immediate only.** Exact times per pass (`update`, `layout`, `render`,
   `record`, `encode`, `gpuWait`…), shown as a second, finer table for our two UIs.
3. **Allocations**, from `malloc_logger` in every process (it hooks libmalloc, so it sees
   SwiftUI's allocations as well as ours): count and bytes per frame, top allocating stacks.
4. **Instruments, out of process**, for what an in-process sampler cannot see:
   - Time Profiler over all processes: WindowServer's CPU per frame. SwiftUI's rendering is
     largely there.
   - Metal System Trace: GPU time per frame (ours in-process, SwiftUI's in WindowServer).
   - Animation Hitches: presented frames and hitches.

   These come from `run.py --trace` runs, separate from the sampler runs.

### The phase table

| Phase | Retained (zone / symbols) | Immediate | SwiftUI (symbols) |
|---|---|---|---|
| Driver | the scenario's tick (`BenchKit`) | same | same |
| State, diffing | `@Model`/`@State` writes, `ListRows` diff, `animations` | `record` (the frame closure), `hash` | `AG::Graph::*`, `ViewGraph`, view `body` getters, Observation |
| Layout | `layout` | `immediateLayout` | `*Layout*`, `sizeThatFits`, `placeSubviews`, `StackLayout`… |
| Text | Core Text, our shaping | same | Core Text, `TextLayout`… |
| Build drawing | `render`, `paintOrder`, `gridMapping`, `gridBuffers` | `draw`, `gridMapping`, `gridBuffers` | `DisplayList`, `RB::*` (RenderBox) |
| Encode, commit | `upload`, `encode` | same | `CA::Transaction::commit`, `CA::Context::*`, `CA::Layer::*` |
| GPU wait | `gpuWait` | same | — (in WindowServer) |
| Allocation, ARC | `malloc`, `swift_retain`/`release` (also counted inside each phase) | same | same |
| Other | the rest, listed by its top symbols | same | same |

The table lives in `ProfilerModel` as data (`FramePhase`, matched on zone first, then on symbol
and module), with unit tests on recorded stacks. Unmatched samples are reported, never
dropped: a scenario whose "Other" is over 15 % of its samples gets its table extended before
its numbers are published.

## Fairness rules

The `SwiftUIComparisonPlan.md` rules, plus:

- **Same display rate.** Our UIs draw at most 60 frames a second and SwiftUI may draw 120, so
  runs are made with the display set to 60 Hz (System Settings ▸ Displays). The report records
  the rate, and refuses to rewrite the published tables at any other.
- **Sampler cost measured, not assumed.** Each scenario is also run without capture; the report
  shows each app's CPU per tick with and without the sampler. Phase *shares* come from the
  capture runs; phase *milliseconds* are those shares × the CPU per tick of the run without the sampler.
- **Enough samples.** At 1 kHz a 0.4 ms frame gives about 24 samples a second. Captures run
  20 s at 4 kHz (about 2 000 samples on the UI thread for a 0.4 ms frame). The report gives
  each phase a ± from the sample count. A phase under 30 samples shows as "<", not as a number.
- **Release builds**, quiet windows, performance-core check and the rotation of apps between
  runs, as `run.py` does today. AC power, little else running.
- **Same threads.** Only the UI thread(s) are sampled in every app. Work SwiftUI sends to other
  threads (text layout, image decoding) is sampled too where its threads can be named, and
  shown as its own row, never folded into the UI thread's.

## Milestones

### M1 — SwiftUI records a `.mgtrace`

- `BenchSwiftUI` links `ProfilerRuntime`; `--capture PATH` works as in the other two apps
  (`ProfilerSampler`, `ProfilerAllocations`, `ProfilerFileSink`, measured period only).
- The main thread registers as sampled (`Profiler.registerThread("main", sampled: true)`).
- Frames: `frameBegin`/`frameEnd` from the run-loop observers `ThreadProbe` already installs
  (woke / about to sleep), so a "frame" is one main-thread wake, as it is for SwiftUI.
- Zones it can see without private API: `driver` (the scenario's tick), and `commit` between
  observers placed just before and after Core Animation's commit observer (order 2 000 000).
- `run.py --capture` includes SwiftUI.
- Test: `BenchKitTests` (or a new target) records a SwiftUI capture of s2 for 1 s and reads
  frames, samples and allocations back with `ProfilerModel`.

### M2 — The phase table

- `FramePhase` and `PhaseBreakdown` in `ProfilerModel`: per capture, per thread, sample counts
  and shares per phase, per frame, with the unmatched symbols listed.
- Fixture stacks for each phase from real captures of all three apps (symbolicated, trimmed),
  under `Tests/ProfilerModelTests/Fixtures`.
- The Profiler shows the breakdown: a "Phases" view in Stats, and Compare by phase rather than
  by zone name, so a SwiftUI capture compares against a retained one. Every feature here ships
  with its `profiler.*` command (`profiler.phases`), labels, docs and a smoke check.

### M3 — Accuracy and overhead

- For retained and immediate captures, compare each phase's sample-based ms with its zones'
  exact ms. Accept a sampling rate and duration when they agree within 10 % (or 0.02 ms) on
  s2, s4 and s6. Write down the result.
- Measure the sampler's cost per app: CPU per tick with and without capture, 3 runs each.
- Check the allocation hook's cost the same way; if it moves CPU per tick by over 10 %,
  allocations get runs of their own.

**Done.** `profile_compare.py --method`, kept in `docs/benchmarks/profile-method.json`:

- *Agreement:* 152 of 154 phase checks on s2, s4 and s6 agree within 10 % (or 0.02 ms) at
  4 kHz; the two misses are 0.02–0.03 ms in one retained s6 run. Sampled by zone alone is
  compared, since sampling by symbol moves Core Text inside a layout zone to "text".
- *Element trees:* the first check found a retained s4 capture costing +235 %: building and
  JSON-encoding the element tree on the window thread each time rows scroll in. Benchmark
  captures now leave trees out (`ProfilerRecorder.Options.trees`, `--capture-trees`).
- *The clock:* macOS sets the performance cores' clock by load, and in these runs it went from
  1.6 GHz (our light UI threads, plain) through 2.8 GHz (the same threads with a 4 kHz sampler
  keeping the core busy) to 4.1 GHz (SwiftUI). Milliseconds compared across that are meaningless:
  plain runs looked slower than captures, and allocations-only runs looked 64 % dearer. Every
  CPU time is now scaled to 3 GHz by its run's measured clock (`REF_GHZ`, `clock_ghz`), since a
  frame's cost follows cycles.
- *Efficiency cores:* macOS keeps light runs on the efficiency cores, wholly or partway through.
  Not because the windows are transparent: a visible s2 window, the app in front
  (`lsappinfo front`), still ran 97 % of its time there; s2 needs 3 % of a core and makes every
  frame even there. Comparisons use the runs with at least 90 % of their CPU time on the
  performance cores (`P_CORE_MIN`) where a point has any. A point with none keeps its
  efficiency-core runs, at their measured ms, labelled **E** in every table and compared only
  with another E (`point_value`). Counting instructions instead of time would make them
  comparable; not done.
- *Sampler and allocations, in cycles:* in s6 the sampler adds 0–4 % and the allocation hook
  1–8 %. Light scenarios kept too few runs to say. The profile's capture still runs the sampler
  alone and a second, shorter capture counts allocations, so the hook never touches the shares.

### M4 — Instruments, read into numbers

- `Tools/bench/xctrace_read.py`: `xctrace export` of the `--trace` runs into per-run JSON:
  WindowServer CPU ms per frame (Time Profiler, all processes), GPU ms per frame (Metal System
  Trace), hitches per minute (Animation Hitches).
- `test_bench.py` covers the parsers against small exported tables checked into
  `Tools/bench/fixtures`.

**Done**, read against real traces (`xctrace` 27.2): the GPU numbers come from
`metal-gpu-intervals`, the hitches from `hitches`. Both count only the measured period: `run.py`
adds the Points of Interest instrument, which records BenchKit's `measure` signpost interval.
The GPU time is the app's and WindowServer's, per 60 Hz tick; SwiftUI's app GPU time is 0, as
WindowServer renders its layers. WindowServer's CPU stays with `run.py`'s own measure, not Time
Profiler. Traces are 100–300 MB each, so each is deleted once read (`--keep-traces` keeps them).
The parser tests use small inline tables rather than fixture files.

### M5 — The report

- `Tools/bench/profile_report.py` (or a small Swift tool on `ProfilerModel`, if parsing
  `.mgtrace` in Python is the harder path) writes `docs/ProfileComparison.md`:
  - per scenario: a table of ms per frame by phase, three apps side by side, with ± and the
    sampler-free CPU per tick it is scaled to;
  - allocations per frame and bytes per frame;
  - the 10 hottest symbols per app;
  - WindowServer and GPU ms per frame from M4, so SwiftUI's out-of-process cost is shown;
  - retained and immediate: the exact zone table;
  - what the run could not see, said in the report.
- `run.py --profile` runs it all: the plain runs, the capture runs, the trace runs, the report.

**Done** in `profile_compare.py` (`write_report`), checked on a real run of s2 and s6. Beyond
the list: every app CPU time is scaled to 3 GHz (M3), each table shows the measured ms, clock and
runs kept, a scenario with no run on the performance cores still gets its phases, and the report
says that hitches are counted against the display's refresh.

### M6 — Run it and read it

- Scenarios s1–s10 at their default sizes (the `quick` matrix), 3 apps, display at 60 Hz:
  plain 2 × 6 s, capture 1 × 20 s, traces 1 × 6 s per template. About 45–60 minutes.
- Then s2, s4 and s6 swept over their sizes (`full` sizes), to see which phase grows with N.
- Findings in the report: for each scenario, where each UI's time goes and why the ratio is
  what it is (s3's 15.8× and s6's 4.0×, s7's 1.0× with twice the total CPU); a ranked list of
  hot spots in the retained and immediate UIs, each a candidate follow-up.

**Done, short.** The full run (45–60 minutes, or 90 with the method check) was cut to a
20-minute budget: s1–s10, 3 apps, visible windows, display at 120 Hz, plain 1 × 4 s, capture
1 × 6 s, allocations 1 × 8 s, no Instruments traces; it took 31 minutes, 20 efficiency-core runs
retried once. The sweep over sizes was not run. Report: [ProfileComparison.md](ProfileComparison.md)
(commit and settings in its header). One run per point, so its totals are rough; the phase
shares, from thousands of samples each, are not.

Most light points ran on the efficiency cores (**E**) in every UI, SwiftUI's included, so the
light scenarios compare E with E; s6 and s7 ran on the performance cores for all three.

Where each UI's time goes (UI CPU per tick, ms; E unscaled, the rest at 3 GHz):

| | SwiftUI | Retained | Immediate | What decides it |
| --- | ---: | ---: | ---: | --- |
| s2 redraw (E) | 3.4 | 2.5 | 4.1 | SwiftUI: AttributeGraph updates (state 1.8 ms). Retained: building the drawing (2.2 ms), every Text's `paintBounds` read each frame to cull 4,000 static labels (8 a row). Immediate: rebuilding and measuring 500 rows (state 1.5, layout 0.4, drawing 1.9) |
| s3 animations (E) | 6.0 | 0.6 | 0.5 | SwiftUI ~10×: building the drawing (3.1 ms, CFString compares in it) and 2,000 allocations a frame against our 49 |
| s4 scroll (E) | 5.3 | 2.0 | 1.1 | Retained: 0.5 ms in the driver's scroll step and 0.45 in state, casts and releases (`swift_dynamicCastClass`, `swift_release`), 237 allocations a frame |
| s5 edits (E) | 2.7 | 1.3 | 0.5 | Retained: state 0.29 and layout 0.24 against immediate's 0.06 and 0.03; malloc and ARC 13.5 % |
| s6 fan-out | 9.7 | 2.8 | 2.6 | All three shape text (2.0–3.0 ms of Core Text's `OTL::GlyphLookups`). SwiftUI adds 5.2 ms of AttributeGraph state |
| s7 resize | 4.4 | 2.6 | 0.9 | Retained: layout 1.6 ms with 6,344 allocations a frame (dictionary lookups); immediate lays out in 0.1 |
| s8 three windows (E) | 5.6 | 7.1 | 9.1 | s2 three times: ours redraw every row per window; SwiftUI's state is shared work on one thread |
| s9 glass (E) | 4.0 | 0.6 | 0.6 | SwiftUI: state 1.8, drawing 1.3; ours draw the blur on the GPU |
| s10 rich (E for ours) | 4.3 | 2.8 E | 3.3 E | Building the drawing in all three; SwiftUI inserts sublayers (`CA::Layer::insert_sublayer`); retained animates glyph poses (`AnimatedGlyphPlayer.updatePoses`); immediate rebuilds state (1.2 ms) |

Hot spots in our two UIs, ranked by what fixing them would save, each a candidate follow-up.
Their causes and the plan to fix them, with a seventh both UIs share in `Graphics2D.endFrame`:
[HotSpotsPlan.md](HotSpotsPlan.md).

1. **Text shaping (both, s6: 2.1 ms of 2.8).** Core Text's glyph lookups for short labels whose
   text changes every frame. A fast path for plain ASCII in a font without contextual
   substitutions, or a cache of shaped runs by string, would remove most of it.
2. **Retained culling of static text (s2: 2.2 ms, s8: 5.9).** `UIContext.render` reads every
   Text's `paintBounds` each frame (`Text.paintBounds` is the top leaf: it copies the layout) to
   cull rows that did not change. Storing the bounds when the text is laid out, or not walking a
   subtree nothing in has changed, would make a small change cost a small frame.
3. **Immediate rebuild of large static content (s2: 3.9 ms, s8: 9.1).** Rebuilding, measuring and
   drawing all 500 rows every frame: `Column.append`, `ImmediateContext.measure`,
   `swift_beginAccess`. Expected of immediate mode; reusing a subtree's draw list when its inputs
   hash the same is the usual answer.
4. **Retained layout on resize (s7: 1.6 ms, 6,344 allocations a frame).** Immediate does the same
   layout in 0.1 ms; the dictionary lookups and allocations say a per-pass cache is rebuilt.
5. **Exclusivity checks (`swift_beginAccess`) in both,** among the top leaves of every scenario.
   Hot class properties read in loops; moving them to locals or `final` storage, or building the
   hot modules with `-enforce-exclusivity=unchecked`, would remove them.
6. **Retained scrolling and edits (s4, s5):** dynamic casts, releases and 237 allocations a frame
   while scrolling; malloc and ARC 13.5 % of s5.

## Not in scope

- Changing any UI's code to be faster (findings only; fixes are follow-ups).
- Private SwiftUI API or swizzling to time SwiftUI's internals: phases come from symbols only.
- Other Macs: one machine, as the benchmarks are.
- Headless runs: SwiftUI has no headless mode and offscreen SwiftUI windows count as hidden, so
  every run uses real, quiet windows.

## Open questions

- **Display rate:** switching the display to 60 Hz is a manual step in System Settings, so you
  make it before M6. Fallback: run at 120 Hz and report per frame drawn, not per tick.
- **Instruments:** Time Profiler over all processes and Metal System Trace traces are large
  (hundreds of MB per run) and slow to export. Default: traces only for M6's quick matrix, not the
  sweeps.
- **Processor Trace** (M4 Macs, Instruments) would time SwiftUI's phases exactly rather than
  by sampling. Default: not used; reconsider if M3 finds sampling too coarse.
