# Plan: MetalGraphics vs SwiftUI speed comparison

Status: built (P0–P6). How to run it and what it measures: [Benchmarking.md](Benchmarking.md);
the latest results: [Benchmarks.md](Benchmarks.md). *As built* below lists where the build
departs from this plan.

## Goal

Measure, on one Mac, how fast the retained-mode UI (MetalGraphicsLib + ReactiveUI
`@Component`, drawn by the `compute2D` pass) is next to SwiftUI on macOS 26. The two apps
draw the same screens. Results must hold up to a sceptical reader, so every number comes from
a framework-neutral source, or from one source applied the same way to both.

Two uses, equally important:
1. **A report**: where we win, where we lose, and by how much (`docs/Benchmarks.md`).
2. **A regression check**: a short MetalGraphics-only run after perf-sensitive changes, which
   fails when a scenario gets slower than its stored baseline (see *Regression check*).

## Decisions

- Both the report and the regression check are in scope from the start; the check is a phase
  of its own, not an optional extra.
- The SwiftUI app lives in this repo, under `Benchmarks/`, and exists only for benchmarks:
  no other target depends on it, and nothing in `Sources/` imports SwiftUI.
- No Editor scenario. The typing scenario (S10) stays a library-level `TextEditor` screen, not
  the Editor app.

## What "speed" means: metrics

| # | Metric | Why | Source (same for both apps) |
|---|--------|-----|-----------------------------|
| M1 | **CPU per frame**: median, p95, p99 ms | The main cost of a frame | `os_signpost` intervals per frame + Time Profiler |
| M2 | **Hitches**: frames late or dropped at the display's rate | What users see | `xctrace` *Animation Hitches* + presented timestamps |
| M3 | **Update latency**: state write to pixels on screen | Responsiveness | Signpost at the write; presentation time of the frame that shows it (see Measurement) |
| M4 | **Process CPU %** over a run, **plus WindowServer CPU** | Total work, incl. what SwiftUI hands to the render server | `task_info` / `proc_pid_rusage` for both processes |
| M5 | **GPU time per frame** | `compute2D` vs Core Animation's render server | *Metal System Trace* |
| M6 | **Idle CPU** with nothing changing | Must be ~0 for both | `proc_pid_rusage` over 10 s |
| M7 | **Launch to first frame**, and **mount time** of a big tree | Start-up, building views | Signposts from `main` to the first presented frame |
| M8 | **Memory**: `phys_footprint`, and bytes per element at scale | Retained trees cost memory | `task_info(TASK_VM_INFO)` |
| M9 | **Scaling**: M1/M4 against N elements and window count | Where each one breaks | Same as above, swept |

SwiftUI renders through Core Animation, so part of its cost lands in WindowServer, outside the
app's process. MetalGraphics draws its own pixels into a `CAMetalLayer`. M4 and M5 therefore
always report app + WindowServer, never the app alone.

## Scenarios

Each one exists in both apps with the same layout, sizes, colours (theme light), font
(JetBrains Mono, registered in both) and window size (960 × 680 pt, one display, 2× scale).
Data comes from one seeded generator.

| ID | Scenario | MetalGraphics side | SwiftUI side | Sweeps |
|----|----------|--------------------|--------------|--------|
| S1 | **Static tree**: N label + rect rows; mount, first frame, then idle | `VStack`/`VList` of `Text` + `Rectangle` | `VStack` / `LazyVStack` | N = 100, 1k, 10k |
| S2 | **One small animation over a big static tree** (`RedrawDemo` stress) | Spinner + sliding bar over 500 rows × 8 labels | Same with `withAnimation` / `TimelineView` | rows = 0, 100, 500; partial rendering on **and** off |
| S3 | **Many animations**: N shapes each animating offset and colour | `UIKeyframes` / animator | `.animation` / `.keyframeAnimator` | N = 10, 100, 1000 |
| S4 | **Scroll a long list** at a fixed speed | `VList`, 10k rows (`ScrollDemo`) | `List` **and** `ScrollView` + `LazyVStack` | 1k, 10k, 100k rows |
| S5 | **Keyed list edits**: insert, remove, shuffle | `@State` array mutations (`insertRow`/`removeRow`) | `ForEach` over `Identifiable` | 1k items, 100 edits |
| S6 | **State fan-out**: one model write read by N views | `@Model` | `@Observable` | N = 10, 100, 1000 |
| S7 | **Live resize**: window width animated 600 → 1200 pt | Layout pass | Layout pass | Form-like screen, ~200 elements |
| S8 | **Several windows** animating S2 at once | Thread per window | All on the main thread | 1, 3, 6 windows |
| S9 | **Frosted glass** panels over moving content | `.glass(.popover)` | `.glassEffect` / `Material` | 1, 5, 20 panels |
| S10 | **Typing** into a 5k-line code document (optional, later) | `TextEditor` + `SwiftStyler` | `TextEditor` (plain) and `NSTextView` wrapper | — |

S8 and S9 show the architecture differences (threads, partial redraw, own glass) and S4 and S10
show the classic SwiftUI weak spots. S1 and S5 are where SwiftUI's diffing may win or match:
report them just as plainly.

## Fairness rules

- **Release builds** of both, no coverage (`nm .build/release/<app> | grep -c ___profc_` = 0),
  no debug overlays: redrawn-area tint off, `METALGRAPHICS_PROFILE` and automation mode off
  for headline runs.
- **Same frame rate.** MetalGraphics' display link is fixed at 60 Hz (`RootViewRenderer.startDisplayLink`);
  SwiftUI runs at up to 120 Hz on ProMotion. Run the headline numbers with the display set to
  60 Hz and report CPU per frame, not FPS. Add a 120 Hz run later as its own row, if the link
  gains a 120 Hz option.
- **Idiomatic code on both sides**, written as an expert in each would write it. For SwiftUI,
  two variants where it matters: *idiomatic* (plain views, `@Observable`) and *tuned*
  (`Equatable` views, `drawingGroup()`, lazy stacks). Report both, never only the slower one.
- **Same pixels.** Before a scenario counts, capture both windows and compare them side by side
  (a test checks size and layout bounds; a person checks the look once).
- **Self-driven input.** Each app runs its script from a timer: scroll deltas, model writes,
  resizes. No real mouse, no `uidrive`, so the input path costs the same in both and runs
  are repeatable.
- **Machine state**: AC power, same display, other apps closed, 10 s warm-up, then 5 runs of
  20 s per point, alternating the two apps. Report median and spread; discard a run whose
  thermal state (`ProcessInfo.thermalState`) left `.nominal`.

## How it is built

### Targets (fenced, see the `build-structure` skill)

```
Benchmarks/                 (new top-level folder, its own targets in Package.swift)
  BenchKit/                 Foundation only: scenario specs, seeded data, timers, signposts,
                            rusage/footprint sampling, JSON result writer
  BenchMetalGraphics/       executable: MetalGraphicsLib + ReactiveUI, one @Component per scenario
  BenchSwiftUI/             executable: SwiftUI App, one View per scenario (benchmarks only)
  baselines/<machine>.json  stored MetalGraphics results the regression check compares to
Tools/bench/
  run.py                    builds Release, runs the matrix, wraps runs in `xctrace record`;
                            `--check` runs the regression check instead
  compare.py                merges JSON + traces → docs/Benchmarks.md tables and charts
```

SwiftUI is imported only by `BenchSwiftUI`, a benchmark-only executable no other target
depends on; nothing in `Sources/` links it. Both executables take the same arguments:

```
BenchMetalGraphics --scenario s4 --n 10000 --duration 20 --windows 1 --out results/s4-mg.json
```

### Measurement

- **Frame signposts** (`OSSignposter`, subsystem `bench`) in both: `frame` intervals and
  `stateWrite` events. MetalGraphics: around `frame(drawable:)`; it already has the phase
  timings of `FrameProfiler` to break M1 down. SwiftUI: a `CADisplayLink`
  (`NSView.displayLink(target:selector:)`) callback marks frame ticks, and Time Profiler gives
  the main-thread time per tick.
- **Presented time.** MetalGraphics: `MTLDrawable.addPresentedHandler` gives `presentedTime`.
  SwiftUI has no such hook, so M2/M3 come from `xctrace` *Animation Hitches* for both. A
  ScreenCaptureKit probe (a third process that watches a 4 × 4 pt marker each app flips on
  every state write) is the fallback ground truth for M3 if the traces disagree.
- **CPU and memory** sampled once a second by `BenchKit` for the app and for WindowServer
  (`proc_pid_rusage`; reading WindowServer needs the run outside the sandbox).
- **GPU**: one *Metal System Trace* per scenario point, read by `compare.py` through
  `xctrace export`.
- **Cross-check** the MetalGraphics numbers against the MCP `perf` tool (`docs/Automation.md`)
  and `METALGRAPHICS_PROFILE=1` once, so the harness is known to agree with what the project
  already measures.

### Output

One JSON per (scenario, N, windows, app, run). `compare.py` writes `docs/Benchmarks.md`: one
table per scenario (median / p95 CPU per frame, hitches per minute, CPU % app + WindowServer,
GPU ms, memory), a scaling chart per sweep, the machine and OS build, and the commit.

## Regression check

The repo has no CI, so the check runs locally on the developer's Mac, as the tests do.

- **What runs**: `BenchMetalGraphics` only, Release, no `xctrace` (signposts, `rusage` and
  footprint only), one short point per scenario: S1 (1k), S2 (500 rows, partial on), S4 (10k),
  S5, S6 (1000), S8 (3 windows), plus idle CPU (M6). 3 runs of 10 s each, about 3 minutes in
  all.
- **Baseline**: `Benchmarks/baselines/<machine>.json`, keyed by the Mac's model and display
  rate, written by `run.py --check --update-baseline` and committed with the change that
  moves it on purpose. A Mac with no baseline gets one on its first run, and the check reports
  "no baseline" instead of passing.
- **Fails when**, for any scenario: median CPU per frame is over 15 % worse, p95 over 25 %
  worse, idle CPU above 0.5 %, footprint over 20 % larger, or the app no longer goes idle.
  Thresholds sit above the run-to-run spread measured in P1; tighten them once the spread is
  known. A failure prints the scenario, both numbers and the `FrameProfiler` phase that grew.
- **When**: the `performance` skill's section 7 and CLAUDE.md call it for changes to
  MetalGraphicsLib, ReactiveUI or the shaders; anyone can run it with
  `python3 Tools/bench/run.py --check`.
- **Comparing with SwiftUI is not part of the check**: SwiftUI changes only with the OS, so
  the full comparison re-runs for the report, on a new macOS or after a large change.

## Phases

| Phase | Work | Done when |
|-------|------|-----------|
| P0 | Agree on metrics and scenarios (this doc) | Done; P1–P6 built too |
| P1 | `BenchKit` + `BenchMetalGraphics` with S1, S2, S4; JSON out; measure run-to-run spread | Numbers match `perf` / `FrameProfiler` within ~10 % |
| P2 | Regression check: `run.py --check`, baselines, thresholds from P1's spread; hooked into the `performance` skill and CLAUDE.md | A deliberate slowdown (a sleep in `frame`) fails the check; reverting passes |
| P3 | `BenchSwiftUI` with S1, S2, S4 (idiomatic + tuned); pixel parity check | Side-by-side captures match |
| P4 | `run.py` full matrix: Release builds, `xctrace` (Hitches, Time Profiler, Metal System Trace), WindowServer sampling | One command runs S1/S2/S4 for both |
| P5 | S3, S5–S9 in both apps; the check gains S5, S6, S8 | Full matrix runs in < 30 min |
| P6 | `compare.py` → `docs/Benchmarks.md`; first report | Report reviewed |
| P7 (opt.) | S10 typing; 120 Hz runs | — |

Rough size: P1–P2 two days, P3–P4 two days, P5 two days, P6 one day.

## As built

- **Hitches** come from the probe's own 60 Hz timer on the UI thread (a tick over 25 ms after
  the last is late), not from `xctrace` *Animation Hitches*, so they count only frames the UI
  thread delayed. Presented-frame hitches and **GPU time** (M2, M5) are in the optional
  `--trace` recordings, read in Instruments; the report does not parse them.
- **WindowServer** CPU is read with `ps` (the only way to read another user's process), and
  `run.py` takes off what WindowServer used in the 2 s before each run with no benchmark app
  open, since it serves the whole screen.
- **Update latency** (M3) is not measured on its own: CPU and busy time per tick, and late ticks,
  stand in for it.
- **`feature-pr`** is a global skill shared by every project, so the check is wired into this
  project's `performance` skill and CLAUDE.md instead.
- **Driver**: both apps run the scenario's step from the probe's run-loop timer on the thread
  that runs their UI (SwiftUI's main thread, each MetalGraphics window's thread); s7's resize
  runs on the main thread in both.
- **S10** (typing) is not built.

## Risks

- **Render-server offload** hides SwiftUI's cost from app-only metrics: handled by always adding
  WindowServer (M4) and by GPU traces (M5), and stated in the report.
- **Partial rendering** gives MetalGraphics a large edge in S2. That edge is real, but S2 also
  runs with partial rendering off so the raw drawing speed is visible too.
- **Text** goes through different shapers (Core Text for SwiftUI, our glyph path); S1/S10 may
  measure shaping more than layout. Split out first-mount from steady-state numbers.
- **`List` on macOS is `NSTableView`-backed** and behaves unlike `LazyVStack`: measure both.
- **Noise**: thermal throttling, Spotlight, ProMotion. Handled by warm-up, alternation,
  repeated runs, and dropping runs that left nominal thermal state.
- **A flaky regression check** gets ignored. Thresholds come from measured spread, the check
  re-runs a failing scenario once before failing, and it refuses to run on battery or with
  thermal state above nominal rather than report noise.
- **Baselines differ per Mac**: one file per machine, never compared across machines.
