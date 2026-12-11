#!/usr/bin/env python3
"""Profiles SwiftUI, the retained UI and the immediate UI side by side: where each one's frame
goes, by phase, measured the same way for all three (docs/UIProfileComparisonPlan.md).

    python3 Tools/bench/run.py --profile                     # everything, then the report
    python3 Tools/bench/profile_compare.py --method          # M3: sampling accuracy and cost

Passes, each into its own folder under results/profile-<stamp>/, with run.py's runner (cores
checked, apps rotated between runs). The windows are visible by default (`--quiet off`): with
run.py's transparent windows macOS put most light runs on the efficiency cores.

- plain: release builds, no profiler: the CPU per tick the phases are scaled to.
- capture: profiling builds (`MG_PROFILER=1`, .build/profiler) with `--capture`: a `.mgtrace`
  per run, read by `mgtrace phases`.
- --method adds sampler-only and allocations-only captures, three runs of each, to measure
  what each costs, and checks our UIs' sampled phases against their zones.

Needs the sandbox off (SwiftPM, the apps' windows). Standard library only.
"""
from __future__ import annotations

import argparse
import datetime
import json
import statistics
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import benchlib  # noqa: E402
import run as bench  # noqa: E402

REPO = bench.REPO
MG, SW, IM = bench.MG, bench.SW, bench.IM
ALL = bench.ALL
CAPTURE_HZ = 4000
MGTRACE = REPO / ".build" / "release" / "mgtrace"

# The scenarios M3 checks the method on: a small change in a big tree, scrolling, fan-out.
METHOD_SCENARIOS = ("s2-redraw", "s4-scroll", "s6-fanout")


class Pass:
    """One kind of run: how the app is built and what it records."""

    def __init__(self, name, capture=False, args=(), runs=1, duration=6.0):
        self.name, self.capture, self.args, self.runs, self.duration = name, capture, tuple(args), runs, duration


def method_passes(runs=3, duration=8.0):
    return [
        Pass("plain", runs=runs, duration=duration),
        Pass("capture", capture=True, args=("--sample-hz", str(CAPTURE_HZ)), runs=runs, duration=duration),
        Pass("sampler-only", capture=True, args=("--sample-hz", str(CAPTURE_HZ), "--capture-allocations", "off"),
             runs=runs, duration=duration),
        Pass("allocations-only", capture=True, args=("--sample-hz", "0"), runs=runs, duration=duration),
    ]


def profile_passes(plain_runs=3, plain_seconds=6.0, capture_seconds=20.0, allocation_seconds=8.0):
    """Plain runs for CPU per tick; a capture of samples only for the phases, so the allocation
    hook (1-8 % in s6, in cycles: `--method`) never touches the shares; a capture of allocations
    only for the counts."""
    return [
        Pass("plain", runs=plain_runs, duration=plain_seconds),
        Pass("capture", capture=True, args=("--sample-hz", str(CAPTURE_HZ), "--capture-allocations", "off"),
             runs=1, duration=capture_seconds),
        Pass("allocations", capture=True, args=("--sample-hz", "0"), runs=1, duration=allocation_seconds),
    ]


# ---------------------------------------------------------------- numbers from a run

def ticks(result):
    return max((t.get("ticks") or 0 for t in result.get("threads") or []), default=0)


def ui_cpu_per_tick(result):
    """CPU per tick of every UI thread together, as a mean (the phases are shares of a mean)."""
    n = ticks(result)
    return sum(t.get("cpuTotalMs", 0) for t in benchlib.ui_threads(result)) / n if n else None


def host_cpu_per_tick(result):
    n = ticks(result)
    return sum(t.get("cpuTotalMs", 0) for t in benchlib.host_threads(result)) / n if n else None


def other_cpu_per_tick(result):
    """The process's CPU outside its probed threads, per tick: work sent to other threads."""
    n = ticks(result)
    total = (result.get("process") or {}).get("cpuMs")
    if not n or total is None:
        return None
    probed = sum(t.get("cpuTotalMs", 0) for t in result.get("threads") or [])
    return max(total - probed, 0) / n


# The clock every CPU time is scaled to. macOS sets the performance cores' clock by load, from
# about 1.6 to 4.1 GHz: a light UI thread runs slow, SwiftUI's busy one fast, and a capture's
# sampler speeds up the thread it samples. A frame's cost follows cycles (docs/Benchmarking.md:
# s7 is 1.7 ms at 4.0 GHz and 3.2 ms at 2.2 GHz, 7 million cycles either way), so times are
# compared as ms at this clock.
REF_GHZ = 3.0


def clock_ghz(result):
    """The process's mean clock over the measured span: each kind of core's clock, weighted by
    the share of CPU time on it. None when the run does not say."""
    pr = result.get("process") or {}
    share, p, e = pr.get("performanceCoreShare"), pr.get("performanceClockGHz"), pr.get("efficiencyClockGHz")
    if share is None or p is None:
        return None
    return share * p + (1 - share) * (e if e is not None else p)


def at_ref_clock(fn):
    """`fn` (ms per tick of a run) as ms at `REF_GHZ`; None when the run has no clock."""
    def scaled(result):
        ms, ghz = fn(result), clock_ghz(result)
        return ms * ghz / REF_GHZ if ms is not None and ghz else None
    return scaled


ui_ref = at_ref_clock(lambda r: ui_cpu_per_tick(r))


def median(values):
    """The middle of a point's runs: one run macOS slowed down moves it less than a mean."""
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else None


# ---------------------------------------------------------------- running

def configs_for(scenarios):
    by_id = {c.scenario: c for c in bench.quick_matrix()}
    missing = [s for s in scenarios if s not in by_id]
    if missing:
        sys.exit("unknown scenario(s): %s" % ", ".join(missing))
    return [by_id[s] for s in scenarios]


def build(apps, need_capture, need_plain):
    if need_plain:
        bench.CAPTURE = False
        bench.build(apps)
    if need_capture:
        bench.CAPTURE = True
        bench.build(apps)
    print("building mgtrace ...", flush=True)
    r = subprocess.run(["swift", "build", "-c", "release", "--product", "mgtrace"], cwd=str(REPO))
    if r.returncode != 0:
        sys.exit("build of mgtrace failed")


def run_pass(p, configs, apps, out):
    """Runs one pass's plan into out/<pass>."""
    bench.CAPTURE = p.capture
    bench.CAPTURE_ARGS = p.args
    planned = bench.plan_runs(configs, apps, p.runs)
    folder = out / p.name
    folder.mkdir(parents=True, exist_ok=True)
    print("== %s: %d runs of %.0f s" % (p.name, len(planned), p.duration), flush=True)
    bench.execute(planned, folder, p.duration, bench.DEFAULT_WARMUP)
    bench.retry_efficiency_runs(planned, folder, p.duration, bench.DEFAULT_WARMUP)
    bench.CAPTURE, bench.CAPTURE_ARGS = False, ()


def read_phases(folder):
    """`mgtrace phases` of every capture under `folder`, by file stem (app/stem)."""
    files = sorted(folder.glob("*/*.mgtrace"))
    saved = folder / "phases.json"
    if saved.exists() and all(saved.stat().st_mtime >= f.stat().st_mtime for f in files):
        return json.loads(saved.read_text())  # symbolicating every capture again takes minutes
    if not files:
        return {}
    r = subprocess.run([str(MGTRACE), "phases"] + [str(f) for f in files], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("mgtrace phases failed: %s" % r.stderr[-400:])
    out = {}
    for report in json.loads(r.stdout):
        path = Path(report["file"])
        out["%s/%s" % (path.parent.name, path.stem)] = report
    saved.write_text(json.dumps(out, indent=1, sort_keys=True))
    return out


# The share of a run's CPU time that must be on the performance cores for it to count. run.py
# repeats runs macOS kept *mostly* on the efficiency cores; one moved there for part of its time
# is valid but 2-4x slower, and comparing a capture with a plain run needs both on the same cores.
P_CORE_MIN = 0.9


def on_performance_cores(result):
    share = (result.get("process") or {}).get("performanceCoreShare")
    return share is None or share >= P_CORE_MIN


def usable(result):
    """Valid, or invalid only for running mostly on the efficiency cores: macOS keeps a light
    app's threads there whatever its windows (visible and in front included), so such a run is
    kept and labelled rather than lost. Heat, a hidden window or an error still rule it out."""
    if benchlib.is_valid(result):
        return True
    notes = result.get("notes") or []
    return (not result.get("error") and result.get("thermal") in ("nominal", "fair")
            and any("efficiency cores" in n for n in notes) and not any("hidden" in n for n in notes))


def results_by_point(folder, dropped=None):
    """Usable results of a pass by (app, scenario): the runs on the performance cores where a
    point has any, else its others (`on_efficiency_cores`, labelled E in the report).
    `dropped` (a dict) counts the runs left out of points that had both."""
    groups = {}
    for r in benchlib.load_results([folder]):
        if usable(r):
            groups.setdefault((r["app"], r["scenario"]), []).append(r)
    points = {}
    for key, runs in groups.items():
        fast = [r for r in runs if on_performance_cores(r)]
        points[key] = fast or runs
        if fast and len(fast) < len(runs) and dropped is not None:
            dropped[key] = len(runs) - len(fast)
    return points


def on_efficiency_cores(runs):
    """Whether a point's runs are the ones off the performance cores (none of them is on)."""
    return bool(runs) and not any(on_performance_cores(r) for r in runs)


def point_value(runs, fn=None):
    """A point's ms per tick and whether it is labelled E: runs on the performance cores give the
    median at `REF_GHZ`; runs off them the median measured ms, unscaled (an efficiency core's
    cycles buy less, so no clock makes them comparable)."""
    fn = fn or ui_cpu_per_tick
    if not runs:
        return None, False
    if on_efficiency_cores(runs):
        return median(fn(r) for r in runs), True
    return median(at_ref_clock(fn)(r) for r in runs), False


def p_share(runs):
    return median((r.get("process") or {}).get("performanceCoreShare") for r in runs)


# ---------------------------------------------------------------- the method check (M3)

def method_summary(out, apps, scenarios):
    """Per scenario and app: UI CPU per tick plain and in each capture pass (the cost of the
    sampler and of the allocation hook), and for our UIs each phase's sampled ms per frame
    against its zones' exact ms."""
    passes = ("plain", "capture", "sampler-only", "allocations-only")
    dropped = {p: {} for p in passes}
    points = {p: results_by_point(out / p, dropped[p]) for p in passes}
    phases = read_phases(out / "capture")
    rows = []
    for scenario in scenarios:
        for app in apps:
            row = {"scenario": scenario, "app": app}
            for p in passes:
                runs = points[p].get((app, scenario), [])
                row[p], row[p + "E"] = point_value(runs)
                row[p + "Ms"] = median(ui_cpu_per_tick(r) for r in runs)
                row[p + "GHz"] = median(clock_ghz(r) for r in runs)
                row[p + "Runs"] = len(runs)
                row[p + "Dropped"] = dropped[p].get((app, scenario), 0)
            base = row["plain"]
            for p in passes[1:]:
                # Only like with like: both on the performance cores, or both off them.
                same = row[p + "E"] == row["plainE"]
                row[p + "Overhead"] = (row[p] / base - 1) if base and row[p] is not None and same else None
            agreement = []
            for key, report in phases.items():
                if not key.startswith(app + "/") or not key.split("/", 1)[1].startswith(scenario + "-"):
                    continue
                # Sampled by zone alone against the zones' exact time: both count Core Text in a
                # layout zone as layout. Only precise zones (ours, and every app's driver).
                zones = report["zones"]["msPerFrame"]
                sampled = report["phases"].get("byZoneMsPerFrame") or {}
                for name in sorted(set(zones) & set(sampled)):
                    agreement.append({"phase": name, "sampledMs": sampled[name], "zoneMs": zones[name], "run": key})
            row["agreement"] = agreement
            rows.append(row)
    return rows


def agreement_ok(a, tolerance=0.10, floor_ms=0.02):
    return abs(a["sampledMs"] - a["zoneMs"]) <= max(tolerance * a["zoneMs"], floor_ms)


def print_method(rows):
    print("\nUI CPU per tick (median ms at %g GHz of the runs on the performance cores; E: none was, measured ms "
          "on the efficiency cores) and what the capture adds:" % REF_GHZ)
    print("%-12s %-14s %8s %8s %8s %8s %8s %8s %8s" % (
        "scenario", "app", "plain", "capture", "+%", "sampler", "+%", "allocs", "+%"))
    for r in rows:
        def f(name):
            v = r[name]
            return "%7.3f%s" % (v, "E" if r.get(name + "E") else " ") if v is not None else "%8s" % "-"

        def pct(v):
            return "%7.1f%%" % (100 * v) if v is not None else "%8s" % "-"
        print("%-12s %-14s %s %s %s %s %s %s %s" % (
            r["scenario"], r["app"], f("plain"), f("capture"), pct(r["captureOverhead"]),
            f("sampler-only"), pct(r["sampler-onlyOverhead"]), f("allocations-only"), pct(r["allocations-onlyOverhead"])))
    print("\nSampled against zone time per phase (ours only; within 10 %% or 0.02 ms passes):")
    for r in rows:
        for a in r["agreement"]:
            if a["zoneMs"] < 0.005 and a["sampledMs"] < 0.005:
                continue
            print("  %-12s %-14s %-16s sampled %.3f  zones %.3f  %s" % (
                r["scenario"], r["app"], a["phase"], a["sampledMs"], a["zoneMs"], "ok" if agreement_ok(a) else "OFF"))


def method_main(args):
    apps = bench.parse_apps(args.apps, "--apps")
    scenarios = [s for s in (args.scenarios or ",".join(METHOD_SCENARIOS)).split(",") if s]
    configs = configs_for(scenarios)
    passes = method_passes(runs=args.runs or 3, duration=args.duration or 8.0)
    out = Path(args.out) if args.out else REPO / "results" / ("profile-method-" + bench.utc_stamp())
    if args.dry_run:
        total = sum(len(bench.plan_runs(configs, apps, p.runs)) * (p.duration + bench.DEFAULT_WARMUP + bench.OVERHEAD_PER_RUN)
                    for p in passes)
        print("%d passes, about %.0f minutes" % (len(passes), total / 60))
        return 0
    if not args.report_only:
        if not args.no_build:
            build(list(apps), need_capture=True, need_plain=True)
        out.mkdir(parents=True, exist_ok=True)
        write_meta(out, args)
        awake = keep_awake()
        try:
            for p in passes:
                run_pass(p, configs, apps, out)
        finally:
            if awake:
                awake.terminate()
    rows = method_summary(out, apps, scenarios)
    (out / "method.json").write_text(json.dumps(rows, indent=1, sort_keys=True))
    print_method(rows)
    if args.keep:
        target = REPO / "docs" / "benchmarks" / "profile-method.json"
        target.write_text(json.dumps({"meta": json.loads((out / "meta.json").read_text()), "rows": rows}, indent=1, sort_keys=True))
        print("\nkept in %s" % target.relative_to(REPO))
    return 0


# ---------------------------------------------------------------- shared

def keep_awake():
    try:
        return subprocess.Popen(["/usr/bin/caffeinate", "-d", "-i"])
    except OSError:
        return None


def write_meta(out, args):
    git = bench.git_info()
    (out / "meta.json").write_text(json.dumps({
        "commit": git["commit"], "dirty": git["dirty"],
        "date": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
        "machine": bench.hw_model(), "displayHz": display_hz(), "captureHz": CAPTURE_HZ,
        "args": vars(args)}, indent=1, sort_keys=True, default=str))


def display_hz():
    """The main display's refresh rate, from system_profiler; None when it does not say."""
    try:
        text = subprocess.run(["system_profiler", "SPDisplaysDataType"], capture_output=True, text=True, timeout=30).stdout
    except (OSError, subprocess.TimeoutExpired):
        return None
    import re
    rates = [float(m) for m in re.findall(r"@\s*([\d.]+)\s*Hz", text)]
    return int(round(max(rates))) if rates else None


def make_parser():
    p = argparse.ArgumentParser(description="Profile SwiftUI, the retained UI and the immediate UI by phase.")
    p.add_argument("--method", action="store_true", help="check the method: sampling against zones, and the cost of capturing")
    p.add_argument("--apps", default=",".join(ALL))
    p.add_argument("--scenarios", help="comma list of scenario ids")
    p.add_argument("--runs", type=int, help="runs per point and pass")
    p.add_argument("--duration", type=float, help="measured seconds per run")
    p.add_argument("--out", help="output folder")
    p.add_argument("--no-build", action="store_true")
    p.add_argument("--keep", action="store_true", help="--method: keep the summary in docs/benchmarks/profile-method.json")
    p.add_argument("--dry-run", action="store_true")
    p.add_argument("--capture-seconds", type=float, default=20.0, help="measured seconds of each capture (default 20)")
    p.add_argument("--traces", default="metal,hitches",
                   help="comma list of Instruments traces per point: metal, hitches (default both; empty for none)")
    p.add_argument("--keep-traces", action="store_true", help="keep each Instruments trace (100-300 MB) after reading it")
    p.add_argument("--quiet", choices=("off", "transparent"), default="off",
                   help="the windows: off (visible, the default: transparent windows' apps landed on the "
                        "efficiency cores) or transparent (run.py's default)")
    p.add_argument("--report-only", action="store_true", help="rewrite the report (or with --method, the summary) from --out's results")
    return p


# ---------------------------------------------------------------- the profile and its report (M5)

APP_NAMES = {SW: "SwiftUI", MG: "Retained", IM: "Immediate"}
APP_ORDER = (SW, MG, IM)
PHASES = ("driver", "state, diffing", "layout", "text", "build drawing", "encode, commit", "GPU wait",
          "run loop", "profiler", "other")
TICK_MS = 1000.0 / 60.0
MIN_SAMPLES = 30


def capture_report(phases, app, scenario):
    """The capture of `app` running `scenario` (the first, when there are several)."""
    for key in sorted(phases):
        if key.startswith(app + "/") and key.split("/", 1)[1].startswith(scenario + "-"):
            return phases[key]
    return None


def phase_cell(report, phase, cpu):
    """A phase's milliseconds per tick: its share of the running samples that are not the
    profiler's own × the plain run's UI CPU per tick (which has no profiler), with a ± of one
    standard error of the share; "<" under MIN_SAMPLES samples. The profiler's row is its share
    of the capture, as a percentage: its cost, not the UI's."""
    if report is None or cpu is None:
        return "–"
    rows = {r["phase"]: r for r in report["phases"]["rows"]}
    row = rows.get(phase)
    running = report["phases"]["running"]
    if row is None or running == 0:
        return "–"
    if row["samples"] == 0:
        return "0"
    if phase == "profiler":
        return "%.1f %% of the capture" % (100 * row["samples"] / running)
    counted = running - (rows.get("profiler") or {}).get("samples", 0)
    if counted <= 0:
        return "–"
    p = row["samples"] / counted
    if row["samples"] < MIN_SAMPLES:
        return "< %.3f" % max(p * cpu, 0.001)
    err = (p * (1 - p) / counted) ** 0.5 * cpu
    return "%.3f ± %.3f" % (p * cpu, err)


def fmt(v, digits=3):
    return ("%%.%df" % digits) % v if v is not None else "–"


def scenario_title(scenario):
    titles = {
        "s1-static": "N rows, then nothing changes", "s2-redraw": "a dot and a bar animating over N static rows",
        "s3-animations": "N squares animating", "s4-scroll": "scrolling a lazy list of N rows",
        "s5-edits": "a keyed list edited every tick", "s6-fanout": "one model value read by N views",
        "s7-resize": "the window's width animating", "s8-windows": "s2 in three windows",
        "s9-glass": "frosted panels over moving stripes", "s10-rich": "cards with shadows, insertions and removals",
    }
    return titles.get(scenario, scenario)


def load_traces(out):
    path = out / "traces" / "summary.json"
    return json.loads(path.read_text()) if path.exists() else {}


def write_report(out, target, method=None):
    """docs/ProfileComparison.md from a profile's folder: per scenario, each app's UI-thread CPU
    per tick by phase (shares from the captures, scaled to the plain runs), what runs beside the
    UI thread, allocations, the hottest symbols, the exact zone times of our two UIs and the
    Instruments numbers when traced."""
    meta = json.loads((out / "meta.json").read_text())
    plain = results_by_point(out / "plain")
    phases = read_phases(out / "capture")
    # Allocation counts from the pass without the sampler, when there is one.
    for key, report in (read_phases(out / "allocations") if (out / "allocations").is_dir() else {}).items():
        if key in phases:
            for name in ("mallocsPerFrameMedian", "bytesPerFrameMedian"):
                phases[key][name] = report.get(name)
    captured = results_by_point(out / "capture")
    traces = load_traces(out)
    scenarios = [c.scenario for c in bench.quick_matrix() if any(k[1] == c.scenario for k in list(plain) + list(captured))]
    any_result = next((r for runs in plain.values() for r in runs), {})
    hz = (any_result.get("machine") or {}).get("displayHz")
    lines = []
    w = lines.append
    w("# SwiftUI, the retained UI and the immediate UI, by phase")
    w("")
    w("Where each UI's frame goes, measured the same way for all three: stack samples of the UI "
      "thread(s) at %d Hz sorted into phases (`ProfilerModel`'s `FramePhase`; docs/Profiler.md, "
      "*CPU time by phase*), scaled to the CPU per tick of runs made without the profiler. The plan "
      "and the method: [UIProfileComparisonPlan.md](UIProfileComparisonPlan.md), whose M6 section reads "
      "these tables and ranks the hot spots; the totals of the same screens: [Benchmarks.md](Benchmarks.md)." % meta.get("captureHz", CAPTURE_HZ))
    w("")
    w("- **Machine:** %s; display %s Hz; windows %s" % (meta.get("machine", "?"), hz or "?",
      {"off": "visible", "transparent": "transparent (quiet)"}.get((meta.get("args") or {}).get("quiet"), "transparent (quiet)")))
    w("- **Commit:** %s%s; %s" % (meta.get("commit", "?")[:12], " (dirty tree)" if meta.get("dirty") else "", meta.get("date", "?")))
    plain_runs = max((len(v) for v in plain.values()), default=0)
    w("- **Runs:** %d plain run(s) per point; one capture of samples (%.0f s) and one of allocations per point" % (
        plain_runs, (meta.get("args") or {}).get("capture_seconds") or 20))
    w("")
    if hz and hz != 60:
        w("> **Display at %d Hz.** Our UIs draw at most 60 frames a second; SwiftUI may draw up to %d, "
          "so a SwiftUI tick can hold two frames. The numbers are per 60 Hz tick, not per frame drawn. "
          "Set the display to 60 Hz (System Settings ▸ Displays) for a like-for-like run." % (hz, hz))
        w("")
    w("## How to read this")
    w("")
    w("Each table is milliseconds of UI-thread CPU per 60 Hz tick, scaled to a %g GHz clock: macOS "
      "sets the cores' clock by load (1.6 to 4.1 GHz in these runs: a light UI thread runs slow, a busy "
      "one fast), and a frame's cost follows cycles, so each run's time is multiplied by its measured "
      "clock and divided by %g; the measured ms and clock are in each table. **UI CPU per tick** is the median of "
      "the plain runs with at least %d %% of their CPU time on the performance cores. **E** marks a point "
      "with no such run: macOS keeps a light app on the efficiency cores whatever its windows, and its "
      "number is the measured ms there, unscaled and several times what the performance cores take, so "
      "compare it only with another E. Both count every UI thread together: SwiftUI's main thread, each window's thread in ours. "
      "Each phase is its share of the capture's running samples times that number, ± one standard "
      "error of the share; \"<\" marks a phase with under %d samples. The profiler's own samples are "
      "left out of the shares and shown as their part of the capture. **Host thread** is our apps' "
      "main thread (AppKit; SwiftUI has none apart from its UI thread), **other threads** the process's "
      "remaining CPU, **WindowServer** what WindowServer added (SwiftUI renders through it), all per tick. "
      "**Allocations** are per frame (median), where a SwiftUI frame is one wake of its main thread. "
      "The profiler's own cost on the thread is its own phase, never part of a UI's." % (REF_GHZ, REF_GHZ, round(100 * P_CORE_MIN), MIN_SAMPLES))
    w("")
    if method:
        w(method_section(method))
    w("## Summary")
    w("")
    w("UI CPU per tick (ms at %g GHz) and its largest phase." % REF_GHZ)
    w("")
    w("| scenario | n | " + " | ".join("%s ms | %s top phase" % (APP_NAMES[a], APP_NAMES[a]) for a in APP_ORDER) + " |")
    w("| --- | ---: | " + " | ".join("---: | ---" for _ in APP_ORDER) + " |")
    for scenario in scenarios:
        cells = []
        n = next((r["n"] for a in APP_ORDER for r in plain.get((a, scenario), []) + captured.get((a, scenario), [])), "")
        for a in APP_ORDER:
            cpu, ecore = point_value(plain.get((a, scenario), []))
            rep = capture_report(phases, a, scenario)
            top = "–"
            if rep and rep["phases"]["running"] > 0:
                rows = [r for r in rep["phases"]["rows"] if r["phase"] not in ("profiler",)]
                best = max(rows, key=lambda r: r["share"])
                top = "%s (%.0f %%)" % (best["phase"], 100 * best["share"])
            cells.append("%s%s | %s" % (fmt(cpu), " **E**" if ecore else "", top))
        w("| %s | %s | %s |" % (scenario, n, " | ".join(cells)))
    w("")
    for scenario in scenarios:
        w(scenario_section(scenario, plain, captured, phases, traces))
    w("## What this does not see")
    w("")
    w("- GPU work and WindowServer's compositing are outside the sampled threads: WindowServer's CPU "
      "is in each table, GPU time only where a trace was taken.")
    w("- SwiftUI's phases come from its symbols (`PhaseTable.rules`), ours from zones; both are "
      "samples, so a phase under %d samples is shown as an upper bound." % MIN_SAMPLES)
    w("- Kernel stubs in the shared cache are named offline by their nearest exported symbol, so a "
      "system call can read as the wrong one; it counts in the phase of its callers.")
    w("- Hitches are Animation Hitches' own: a frame late for the display's refresh, so at 120 Hz a "
      "frame over 8.3 ms counts, where at 60 Hz it would need 16.7 ms.")
    w("- WindowServer's CPU is measured ms at whatever clock it ran; only the app's own times are "
      "scaled to %g GHz." % REF_GHZ)
    w("- One machine, one run of each capture.")
    w("")
    target.write_text("\n".join(lines))
    return target


def method_section(method):
    rows = method.get("rows") or method
    out = ["## Method checks", "",
           "What capturing costs (UI CPU per tick in ms at %g GHz, the median of the runs with at least %d %% of their CPU "
           "time on the performance cores; **E**: no run was, measured ms on the efficiency cores; the runs "
           "used in brackets, and a cost only between runs on the same kind of core) and whether the samples "
           "agree with our zones (exact times). From `profile_compare.py --method`." % (REF_GHZ, round(100 * P_CORE_MIN)), "",
           "| scenario | app | plain | capture | sampler only | allocations only |",
           "| --- | --- | ---: | ---: | ---: | ---: |"]
    for r in rows:
        def cell(name):
            v, o = r.get(name), r.get(name + "Overhead")
            kept = "[%d/%d]" % (r.get(name + "Runs", 0), r.get(name + "Runs", 0) + r.get(name + "Dropped", 0))
            if v is None:
                return "– " + kept
            return (fmt(v) + (" **E**" if r.get(name + "E") else "")
                    + (" (%+.0f %%)" % (100 * o) if o is not None and name != "plain" else "") + " " + kept)
        out.append("| %s | %s | %s | %s | %s | %s |" % (r["scenario"], APP_NAMES.get(r["app"], r["app"]), cell("plain"),
                                                        cell("capture"), cell("sampler-only"), cell("allocations-only")))
    checks = [a for r in rows for a in r.get("agreement", []) if a["zoneMs"] >= 0.005 or a["sampledMs"] >= 0.005]
    ok = sum(1 for a in checks if agreement_ok(a))
    out += ["", "Sampled against zone time, per phase of our UIs: %d of %d within 10 %% (or 0.02 ms)." % (ok, len(checks)), ""]
    off = [a for a in checks if not agreement_ok(a)]
    if off:
        out += ["| run | phase | sampled ms | zone ms |", "| --- | --- | ---: | ---: |"]
        out += ["| %s | %s | %.3f | %.3f |" % (a["run"], a["phase"], a["sampledMs"], a["zoneMs"]) for a in off]
        out.append("")
    return "\n".join(out)


def scenario_section(scenario, plain, captured, phases, traces):
    out = ["## %s — %s" % (scenario, scenario_title(scenario)), ""]
    reports = {a: capture_report(phases, a, scenario) for a in APP_ORDER}
    runs = {a: plain.get((a, scenario), []) for a in APP_ORDER}
    value = {a: point_value(runs[a]) for a in APP_ORDER}
    cpu = {a: value[a][0] for a in APP_ORDER}
    ecore = {a: value[a][1] for a in APP_ORDER}
    cap = {a: point_value(captured.get((a, scenario), [])) for a in APP_ORDER}
    out.append("| ms per tick at %g GHz (E: measured, efficiency cores) | " % REF_GHZ + " | ".join(APP_NAMES[a] for a in APP_ORDER) + " |")
    out.append("| --- | " + " | ".join("---:" for _ in APP_ORDER) + " |")
    out.append("| **UI CPU per tick** | " + " | ".join(
        "**%s**%s" % (fmt(cpu[a]), " **E**" if ecore[a] else "") for a in APP_ORDER) + " |")
    out.append("| measured: ms, clock, runs, on P-cores | " + " | ".join(
        "%s at %s GHz, %d run(s), %.0f %%" % (fmt(median(ui_cpu_per_tick(r) for r in runs[a])), fmt(median(clock_ghz(r) for r in runs[a]), 2),
                                             len(runs[a]), 100 * (p_share(runs[a]) or 0))
        if runs[a] else "no usable run" for a in APP_ORDER) + " |")
    for phase in PHASES:
        cells = [phase_cell(reports[a], phase, cpu[a]) for a in APP_ORDER]
        if all(c in ("0", "–") for c in cells):
            continue
        out.append("| %s | %s |" % (phase, " | ".join(cells)))
    def per_tick(fn):
        return [fmt(point_value(runs[a], fn)[0]) for a in APP_ORDER]
    out.append("| host thread | %s |" % " | ".join(per_tick(host_cpu_per_tick)))
    out.append("| other threads | %s |" % " | ".join(per_tick(other_cpu_per_tick)))
    ws = [median((benchlib.metric(r, "ws_cpu_percent") or 0) / 100 * TICK_MS for r in plain.get((a, scenario), []))
          if plain.get((a, scenario)) else None for a in APP_ORDER]
    out.append("| WindowServer (measured ms; its clock is not known) | %s |" % " | ".join(fmt(v) for v in ws))
    def capture_cell(a):
        v, e = cap[a]
        if v is None:
            return "–"
        label = fmt(v) + (" E" if e else "")
        return label + (" (%+.0f %%)" % (100 * (v / cpu[a] - 1)) if cpu[a] and e == ecore[a] else "")
    out.append("| capture's own UI CPU per tick | %s |" % " | ".join(capture_cell(a) for a in APP_ORDER))
    out.append("")
    out.append("| per frame | " + " | ".join(APP_NAMES[a] for a in APP_ORDER) + " |")
    out.append("| --- | " + " | ".join("---:" for _ in APP_ORDER) + " |")
    out.append("| frames recorded | %s |" % " | ".join(str(reports[a]["phases"]["frames"]) if reports[a] else "–" for a in APP_ORDER))
    out.append("| allocations (median) | %s |" % " | ".join(fmt(reports[a]["mallocsPerFrameMedian"], 0) if reports[a] else "–" for a in APP_ORDER))
    out.append("| bytes allocated (median) | %s |" % " | ".join(fmt(reports[a]["bytesPerFrameMedian"], 0) if reports[a] else "–" for a in APP_ORDER))
    out.append("| malloc and ARC, share of CPU | %s |" % " | ".join(
        "%.1f %%" % (100 * reports[a]["phases"]["allocationARCShare"]) if reports[a] else "–" for a in APP_ORDER))
    t = traces.get(scenario) or {}
    for key, label, digits in (("gpuMsPerTick", "GPU ms per tick, the app (Metal System Trace)", 3),
                               ("windowServerGpuMsPerTick", "GPU ms per tick, WindowServer (every window)", 3),
                               ("hitchesPerMinute", "hitches per minute (Animation Hitches)", 1)):
        if any(key in (t.get(a) or {}) for a in APP_ORDER):
            out.append("| %s | %s |" % (label, " | ".join(fmt((t.get(a) or {}).get(key), digits) for a in APP_ORDER)))
    out.append("")
    zone_rows = [a for a in (MG, IM) if reports.get(a) and reports[a]["zones"]["msPerFrame"]]
    if zone_rows:
        out.append("Exact zone time per frame of our UIs (ms), for comparison with the sampled phases:")
        out.append("")
        names = [p for p in PHASES if any(p in reports[a]["zones"]["msPerFrame"] for a in zone_rows)]
        out.append("| zones | " + " | ".join(names) + " |")
        out.append("| --- | " + " | ".join("---:" for _ in names) + " |")
        for a in zone_rows:
            z = reports[a]["zones"]["msPerFrame"]
            out.append("| %s | %s |" % (APP_NAMES[a], " | ".join(fmt(z.get(p)) for p in names)))
        out.append("")
    out.append("Hottest leaf symbols (samples):")
    out.append("")
    for a in APP_ORDER:
        if reports[a]:
            top = ", ".join("`%s` %d" % (h["symbol"][:60].replace("|", "\\|"), h["samples"]) for h in reports[a]["hottest"][:5])
            out.append("- **%s:** %s" % (APP_NAMES[a], top or "–"))
    out.append("")
    return "\n".join(out)


def profile_main(args):
    apps = bench.parse_apps(args.apps, "--apps")
    scenarios = [s for s in args.scenarios.split(",") if s] if args.scenarios else [c.scenario for c in bench.quick_matrix()]
    configs = configs_for(scenarios)
    passes = profile_passes(plain_runs=args.runs or 3, plain_seconds=args.duration or 6.0,
                            capture_seconds=args.capture_seconds)
    out = Path(args.out) if args.out else REPO / "results" / ("profile-" + bench.utc_stamp())
    if args.report_only:
        target = write_report(out, REPO / "docs" / "ProfileComparison.md", load_method())
        print("wrote %s" % target.relative_to(REPO))
        return 0
    if args.dry_run:
        total = sum(len(bench.plan_runs(configs, apps, p.runs)) * (p.duration + bench.DEFAULT_WARMUP + bench.OVERHEAD_PER_RUN)
                    for p in passes)
        traced = len(configs) * len(apps) * len(args.traces) * (6 + bench.DEFAULT_WARMUP + 20)
        print("%d passes and %d trace runs, about %.0f minutes" % (len(passes), len(configs) * len(apps) * len(args.traces),
                                                                 (total + traced) / 60))
        return 0
    if not bench.on_ac_power():
        print("WARNING: not on AC power; results will be unreliable", file=sys.stderr)
    if not args.no_build:
        build(list(apps), need_capture=True, need_plain=True)
    out.mkdir(parents=True, exist_ok=True)
    write_meta(out, args)
    awake = keep_awake()
    try:
        for p in passes:
            run_pass(p, configs, apps, out)
        if args.traces:
            import xctrace_read
            xctrace_read.trace_pass(configs, apps, out, args.traces, keep=args.keep_traces)
    finally:
        if awake:
            awake.terminate()
    full = set(apps) == set(ALL) and not args.scenarios
    target = REPO / "docs" / "ProfileComparison.md" if full else out / "ProfileComparison.md"
    write_report(out, target, load_method())
    print("wrote %s" % target)
    return 0


def load_method():
    path = REPO / "docs" / "benchmarks" / "profile-method.json"
    return json.loads(path.read_text()) if path.exists() else None


def main(argv=None):
    args = make_parser().parse_args(argv)
    args.traces = [t for t in (args.traces or "").split(",") if t]
    bench.QUIET = args.quiet
    # A light app stays on the efficiency cores on a retry too; one retry, and the rest labelled E.
    bench.CORE_RETRIES = 1
    if args.method:
        return method_main(args)
    return profile_main(args)


if __name__ == "__main__":
    sys.exit(main())
