# Benchmarking against SwiftUI

Three apps draw the same screens and measure them the same way: one with MetalGraphics (the
retained UI, `BenchMetalGraphics`), one with SwiftUI (`BenchSwiftUI`) and one with the
immediate-mode UI (`Benchmarks/BenchImmediate`, app id `immediate`; see
[ImmediateMode.md](ImmediateMode.md)). `Tools/bench/run.py` runs them and `Tools/bench/compare.py` writes the report,
[Benchmarks.md](Benchmarks.md). The plan behind it is in
[SwiftUIComparisonPlan.md](SwiftUIComparisonPlan.md).

## Running

```bash
python3 Tools/bench/run.py --matrix quick
```

```bash
python3 Tools/bench/run.py --matrix full
```

```bash
python3 Tools/bench/run.py --check
```

- Timing: each run warms up 2 s and measures 4 s (240 ticks), then checks that the app goes
  idle (1 s, a second after the driver stops). Each point gets 2 runs, and a third where those disagree by over 10 % (UI CPU
  per tick or app CPU) or one was invalid; `--runs N` fixes the count instead. `--matrix quick`
  takes about 5 minutes and `--matrix full` about 20. Runs go one at a time: running 3 at once
  was tried and moved UI CPU per tick by up to 60 %.
- `--apps metalgraphics,swiftui,immediate` (the default) picks the apps; the report and
  `docs/Benchmarks.md` are only rewritten when all three ran and `--scenarios` is not set.
- `--matrix quick` runs every scenario once at its default size in all three apps and
  rewrites `docs/Benchmarks.md`. `--matrix full` sweeps the sizes, window counts and variants:
  `full` (partial rendering off) runs for both MetalGraphics UIs, `tuned`, `list` and `material`
  for SwiftUI only, `lazy` for all three, and `continuous` (the immediate app drawing a frame every
  refresh) for the immediate app only, on s1-static (1000, 10000), s2-redraw and s6-fanout.
  The report shows the three apps side by side, with the SwiftUI / MetalGraphics and
  Immediate / MetalGraphics ratios.
  `--dry-run` prints the plan and how long it takes. `--scenarios s4-scroll,s8-windows` narrows
  either.
- `--check` is the regression check (below).
- Builds are Release, checked for coverage instrumentation (`nm … | grep ___profc_`), which
  would slow every frame several times over.
- Runs are quiet: each app launches in the background (no focus, Dock icon or menu bar) and
  draws into windows that are 1 % opaque, float above other windows on every Space, and let
  every click through, so nothing gets in the way while the matrix runs. macOS counts such a
  window as shown, so it composites it as it would a visible one; that matters, because SwiftUI
  renders through WindowServer and a hidden window's compositing may be skipped. `--visible`
  shows the windows; the display is kept awake (`caffeinate -d`).
- **Performance or efficiency cores.** macOS often schedules a background app's threads on
  the efficiency cores, where the same frame takes several times longer (s2: about 2.1 ms
  against 0.4 ms) than on the performance cores the app in front gets. Which one a quiet run
  lands on varies from run to run, for both apps, so unchecked it decides the result. Each app
  holds a latency-critical activity (`ProcessInfo.beginActivity`) through the run, which makes
  the performance cores likelier, and records where its measured span ran
  (`process.performanceCoreShare`, and the clock on each kind, from `proc_pid_rusage`). A run
  with under half its CPU time on performance cores is marked invalid, and `run.py` runs it
  again, up to three times (`CORE_RETRIES`); each retry replaces the last, which is kept as
  `*.json.superseded`. Runs with under 50 ms of CPU time are not judged.
- The performance cores' clock varies too (`process.performanceClockGHz`), from about 2 to
  4 GHz on an M4 Max: they share it, and it drops while other work keeps several of them busy.
  A frame's time follows it (s7: 1.7 ms at 4.0 GHz, 3.2 ms at 2.2 GHz). Runs are not rejected
  for it; compare clocks before reading much into a change of under about 1.5×, or run with
  little else going on. The profile comparison (below) scales every app CPU time to 3 GHz by its
  run's clock for this reason.
- `--offscreen` pushes the windows off screen instead (MetalGraphics then draws through a
  testing-only switch, `RootViewRenderer.drawsWhenOccluded`). macOS often counts an off-screen
  SwiftUI window as hidden even then, such runs are marked invalid, and its WindowServer
  figures would understate SwiftUI: use it only to check something quickly.
- A run is marked invalid when the Mac warmed past `fair`, a window was hidden while
  measuring (a locked screen hides them), or it ran mostly on the efficiency cores. Each result records the load average, and the report
  warns when other work was heavy. Run on AC power, ideally with little else going on. Runs
  rotate through the apps (run 1 starts with MetalGraphics, run 2 with SwiftUI, run 3 with the
  immediate app) so drift hits all of them.
- Results land in `results/<timestamp>/` (ignored by git): one JSON per run, and `meta.json`.
- `--trace metal|hitches|time` records an Instruments trace of each run as well, for GPU time
  and presented-frame hitches, which the JSON does not hold.

One run by hand, to look at it:

```bash
swift build -c release --product BenchMetalGraphics && .build/release/BenchMetalGraphics --scenario s4-scroll --duration 5
```

All three apps take `--scenario --n --windows --duration --warmup --variant --out` and print their
result as JSON when `--out` is not given. SwiftPM needs the sandbox off.

Profiler captures: `python3 Tools/bench/run.py --capture …` builds all three apps with the profiler
(`MG_PROFILER=1`, in `.build/profiler`) and saves a `.mgtrace` of each run's measured period next to
its JSON result (`results/<stamp>/<app>/<run>.mgtrace`). Open one in the Profiler (`swift run
Profiler`, File ▸ Open, or the `profiler.open` command). By hand, every app takes `--capture PATH`
and `--sample-hz N` (default 4000; 0 for no sampler), `--capture-allocations on|off` (default on)
and `--capture-trees on|off` (default off: building and encoding element trees costs our UIs'
window threads time SwiftUI never spends); in a build without the profiler they print a note and
write nothing. The setup is BenchKit's `BenchCapture`, the same in all three. SwiftUI reports no frames,
so each wake of its main thread is one, with a `commit` zone around Core Animation's commit
observer; every app has a `driver` zone around its scenario's tick. The sampler adds a little
cost, and the allocation hook a little more where malloc is hot (s6, in cycles: 0–4 % and
1–8 %), so timings of a capturing run are for looking at, not for the tables. `swift run mgtrace
phases FILE…` reads them by phase (docs/UIProfileComparisonPlan.md).

## By phase: where each frame goes

`python3 Tools/bench/run.py --profile` (or `Tools/bench/profile_compare.py`) profiles the three
apps the same way and writes [ProfileComparison.md](ProfileComparison.md): per scenario, each UI's
UI-thread CPU per tick split by phase (driver, state and diffing, layout, text, build drawing,
encode and commit, GPU wait, run loop, profiler, other), what runs beside it (host thread, other
threads, WindowServer), allocations per frame, the hottest symbols, our UIs' exact zone times, and
GPU time and hitches from Instruments. Three passes into `results/profile-<stamp>/`:

- `plain/`: release builds, 3 runs of 6 s: the CPU per tick the phases are scaled to (the median
  of the runs with at least 90 % of their CPU time on the performance cores, scaled to 3 GHz).
  A point with no such run keeps its runs on the efficiency cores, at their measured ms, and the
  report marks it **E**: macOS keeps a light app there (s2 uses 3 % of a core) even with its
  window visible and in front, so a retry rarely helps (one is made, not three). The windows are
  visible (`--quiet off`, the default here; `--quiet transparent` for run.py's).
- `capture/`: profiling builds, one 20 s `--capture` at 4 kHz per point with no allocation hook,
  read with `mgtrace phases` (`phases.json`): the shares.
- `allocations/`: one 8 s capture per point with the allocation hook and no sampler: allocations
  per frame, kept out of the run that gives the shares.
- `traces/`: one plain run per point wrapped in `xctrace record` per template (`--traces
  metal,hitches`, the default; empty for none), read by `Tools/bench/xctrace_read.py`
  (`summary.json`): the app's and WindowServer's GPU time per tick, and the app's hitches per
  minute, over the measured period only (BenchKit's `measure` signpost). Each trace is deleted
  once read; `--keep-traces` keeps them.

About 65 minutes for every scenario (`--dry-run` says); `--scenarios` narrows it, and then the
report goes in the results folder rather than `docs/`. `--report-only --out DIR` rewrites it.
`profile_compare.py --method` checks the method first: what capturing costs (plain against
capture, sampler only and allocations only, 3 runs each on s2, s4 and s6) and whether our UIs'
sampled phases match their zones; `--keep` stores it in `docs/benchmarks/profile-method.json`,
which the report quotes. Set the display to 60 Hz before a run meant for the report: at 120 Hz
SwiftUI may draw two frames a tick (the report says so).

## The scenarios

`Benchmarks/SCENARIOS.md` says exactly what each draws. In short:

| ID | What changes | Shows |
|----|--------------|-------|
| s1-static | Nothing after the first frame | Launch, first frame, memory, idle cost |
| s2-redraw | A dot and a bar animate over N rows of static labels | Cost of a small change in a big tree |
| s3-animations | N squares animate offset and colour | Many animations at once |
| s4-scroll | The driver scrolls a lazy list of N rows | Scrolling |
| s5-edits | The driver inserts, removes or moves a row every tick | Keyed list diffing |
| s6-fanout | The driver writes one model value read by N views | Observation fan-out |
| s7-resize | The driver animates the window's width | Layout |
| s8-windows | s2 in several windows at once | Threads per window vs one main thread |
| s9-glass | N frosted panels over moving stripes | Glass |
| s10-rich | N cards with animated chevrons and shadows; a row removed and one inserted, with transitions, every 0.5 s | Animated icons, shadows, insert/remove transitions |

## What is measured

Each app runs its scenario's driver from a 60 Hz run-loop timer on the thread that runs its UI:
SwiftUI's main thread, or each MetalGraphics window's own thread (`docs/Threading.md`). On that
thread a probe (`BenchKit/ThreadProbe.swift`) records, per tick:

- **CPU per tick**: the thread's own CPU time (`thread_info`), the headline number.
- **Busy per tick**: how long the thread was awake (run-loop observers), waits included.
- **Late and missed ticks**: a tick that fires over 25 ms after the last means the thread was
  busy through a frame.

For the process: CPU percent over the measured span, **WindowServer's CPU** over the same span
(SwiftUI draws through Core Animation's render server, so app CPU alone would flatter it), less
what WindowServer used in the 2 s before the run with no benchmark app open (`run.py` measures
it; WindowServer serves the whole screen, so its raw figure is mostly other apps'),
memory footprint and peak, launch to first frame, and CPU in the 2 s after the driver stops (an
app that goes idle shows about 0). MetalGraphics also reports every frame's time from the library
(`AutomationFrameStats.frameSink`), which SwiftUI has no equivalent of; the regression check uses
it.

Fairness rules (from the plan): Release builds, same window size, font (JetBrains Mono), colours
and data (`BenchKit/BenchSpec.swift`); idiomatic code on both sides, plus SwiftUI's `tuned`
variants where they matter; MetalGraphics' display link runs at 60 Hz, so the numbers are CPU per
frame, not frame rate.

## The regression check

`run.py --check` runs both MetalGraphics UIs, the retained one and the immediate one
(`--check-apps metalgraphics,immediate`, the default; `--check-apps metalgraphics` checks one): s1, s2, s4 (10k and 100k rows), s5, s6, s7, s8 and s10 at fixed sizes, 3 runs of
4 s each, about 4 minutes. It compares against `Benchmarks/baselines/<model>-<hz>hz.json` and
fails when a scenario's median frame time or UI CPU per tick is over 15 % worse, p95 frame time
over 25 % worse, footprint over 20 % larger, or the app no longer goes idle once its driver stops
(over 0.5 % CPU). A failing scenario runs again once before it counts. It refuses to run on
battery.

- Run it after changes to MetalGraphicsLib, ReactiveUI or the shaders that touch the frame
  (the `performance` skill, section 7).
- A Mac with no baseline gets none by itself: `run.py --check --update-baseline` writes one (for
  every app in `--check-apps`; the others' stored numbers stay).
- A baseline file keeps MetalGraphics' numbers under `configs`, as it always did, and the
  immediate app's under `apps.immediate.configs`. A file without the latter still checks
  MetalGraphics; the immediate configs then report "not in baseline" and do not fail.
  Commit a baseline update with the change that moves it on purpose, and say why.
- Baselines are per machine and display rate, never compared across Macs.

## Layout

```
Benchmarks/
  SCENARIOS.md          the spec both apps follow
  BenchKit/             options, shared data and sizes, probes, the run, the result JSON
  BenchMetalGraphics/   the scenarios in MetalGraphics
  BenchSwiftUI/         the scenarios in SwiftUI (the only target importing SwiftUI)
  BenchImmediate/       the scenarios in the immediate-mode UI
  Tests/BenchKitTests/
  baselines/            regression-check baselines, one per machine
Tools/bench/
  run.py  compare.py  benchlib.py  test_bench.py
```
