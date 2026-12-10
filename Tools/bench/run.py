#!/usr/bin/env python3
"""Runs the MetalGraphics / SwiftUI / immediate-mode benchmark matrix, or the regression
check of the two MetalGraphics UIs (`--check`). See docs/SwiftUIComparisonPlan.md. Standard library only.

    python3 Tools/bench/run.py --dry-run --matrix full
    python3 Tools/bench/run.py --matrix quick
    python3 Tools/bench/run.py --check [--update-baseline]
    python3 Tools/bench/run.py --capture --matrix quick

`--capture` builds the MetalGraphics and immediate apps with the profiler (`MG_PROFILER=1`, in
`.build/profiler`) and saves a profiler recording of each run's measured period as a `.mgtrace`
next to its JSON result (SwiftUI runs have none). Open one with `swift run Profiler`.
"""
from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import time
from collections import namedtuple
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import benchlib  # noqa: E402
from benchlib import REPO  # noqa: E402

MG, SW, IM = "metalgraphics", "swiftui", "immediate"
ALL = (MG, SW, IM)
BOTH = ALL  # old name, kept for importers: "every app"
PRODUCTS = {MG: "BenchMetalGraphics", SW: "BenchSwiftUI", IM: "BenchImmediate"}
TRACE_TEMPLATES = {"metal": "Metal System Trace", "hitches": "Animation Hitches", "time": "Time Profiler"}

Config = namedtuple("Config", "scenario n windows variant apps")
Run = namedtuple("Run", "r config app")

# For the time estimate: launch, the app's 2 s idle check after measuring, exit, and
# WindowServer's idle sample (1 s, at most every WS_IDLE_MAX_AGE s).
OVERHEAD_PER_RUN = 3.0
WS_IDLE_SECONDS = 1.0
WS_IDLE_MAX_AGE = 30.0

# ---------------------------------------------------------------- regression-check thresholds

THRESHOLDS = {
    # now > baseline * ratio ...
    "ratio": {"frame_median": 1.15, "frame_p95": 1.25, "ui_cpu_median": 1.15, "footprint_mb": 1.20},
    # ... and now - baseline > floor (same unit as the metric): tiny baselines are noise
    "floor": {"frame_median": 0.05, "frame_p95": 0.05, "ui_cpu_median": 0.05, "footprint_mb": 1.0},
    # absolute: after the driver stops, the app must be idle
    "quiet_max": 0.5,
    "quiet_scenarios": ("s1-static", "s4-scroll", "s5-edits", "s6-fanout"),
}

# What a baseline file stores per config (aggregated medians).
BASELINE_METRICS = ("frame_median", "frame_p95", "ui_cpu_median", "ui_cpu_p95",
                    "quiet_cpu_percent", "footprint_mb", "cpu_percent")

CHECK_CONFIGS = [
    Config("s1-static", 1000, 1, "", (MG, IM)),
    Config("s2-redraw", 500, 1, "", (MG, IM)),
    Config("s4-scroll", 10000, 1, "", (MG, IM)),
    # A walk over every item per pass once made scrolling 100k rows twice as slow as 10k.
    Config("s4-scroll", 100000, 1, "", (MG, IM)),
    Config("s5-edits", 1000, 1, "", (MG, IM)),
    Config("s6-fanout", 1000, 1, "", (MG, IM)),
    # Live resize: every width changes, so it lays out and re-breaks text every frame.
    Config("s7-resize", 200, 1, "", (MG, IM)),
    Config("s8-windows", 500, 3, "", (MG, IM)),
    # Animated icons, shadows and insert/remove transitions.
    Config("s10-rich", 200, 1, "", (MG, IM)),
]
CHECK_RUNS, CHECK_DURATION, CHECK_WARMUP = 3, 4.0, 2.0
DEFAULT_RUNS, DEFAULT_DURATION, DEFAULT_WARMUP = 2, 4.0, 2.0
# Without --runs: 2 runs per point, and a third where those two disagree by more than this.
ADAPTIVE_TOLERANCE = 0.10
# How many times a run that macOS kept on the efficiency cores is run again. A quiet run's app
# is a background accessory, and macOS often schedules it there, several times slower than
# the performance cores the app in front gets: such a run measures the scheduler, not the app.
CORE_RETRIES = 3


# ---------------------------------------------------------------- the matrix

def _cfg(scenario, ns, variants=(("", ALL),), windows=(1,)):
    out = []
    for w in windows:
        for n in ns:
            for variant, apps in variants:
                out.append(Config(scenario, n, w, variant, tuple(apps)))
    return out


def full_matrix():
    cfgs = []
    cfgs += _cfg("s1-static", (100, 1000, 10000))
    cfgs += _cfg("s1-static", (10000,), (("lazy", ALL),))
    cfgs += _cfg("s1-static", (1000, 10000), (("continuous", (IM,)),))
    cfgs += _cfg("s2-redraw", (0, 100, 500))
    cfgs += _cfg("s2-redraw", (0, 100, 500), (("full", (MG, IM)), ("tuned", (SW,)), ("continuous", (IM,))))
    cfgs += _cfg("s3-animations", (10, 100, 1000))
    cfgs += _cfg("s3-animations", (10, 100, 1000), (("tuned", (SW,)),))
    cfgs += _cfg("s4-scroll", (1000, 10000, 100000))
    cfgs += _cfg("s4-scroll", (1000, 10000, 100000), (("list", (SW,)),))
    cfgs += _cfg("s5-edits", (1000,))
    cfgs += _cfg("s6-fanout", (10, 100, 1000))
    cfgs += _cfg("s6-fanout", (10, 100, 1000), (("continuous", (IM,)),))
    cfgs += _cfg("s7-resize", (200,))
    cfgs += _cfg("s8-windows", (500,), windows=(1, 3, 6))
    cfgs += _cfg("s9-glass", (1, 5, 20))
    cfgs += _cfg("s9-glass", (1, 5, 20), (("material", (SW,)),))
    cfgs += _cfg("s10-rich", (200, 1000))
    return cfgs


QUICK_DEFAULTS = [("s1-static", 1000, 1), ("s2-redraw", 500, 1), ("s3-animations", 100, 1),
                  ("s4-scroll", 10000, 1), ("s5-edits", 1000, 1), ("s6-fanout", 100, 1),
                  ("s7-resize", 200, 1), ("s8-windows", 500, 3), ("s9-glass", 5, 1),
                  ("s10-rich", 200, 1)]


def quick_matrix():
    return [Config(s, n, w, "", ALL) for s, n, w in QUICK_DEFAULTS]


def build_matrix(kind, scenarios=None):
    cfgs = full_matrix() if kind == "full" else quick_matrix()
    if scenarios:
        cfgs = [c for c in cfgs if c.scenario in scenarios]
    return cfgs


def rotated(present, r):
    """`present` rotated left by r - 1 places: run 1 starts with the first app, run 2 with the
    second, and so on around."""
    if not present:
        return []
    k = (r - 1) % len(present)
    return present[k:] + present[:k]


def plan_runs(configs, apps, runs):
    """Run order: per run index, per config, the apps present rotated (run r starts with app
    (r - 1) mod len; see `rotated`) so drift hits
    all of them equally. A config runs only for its own apps."""
    planned = []
    for r in range(1, runs + 1):
        for c in configs:
            present = [a for a in ALL if a in c.apps and a in apps]
            for app in rotated(present, r):
                planned.append(Run(r, c, app))
    return planned


def estimate_seconds(planned, duration, warmup):
    return len(planned) * (warmup + duration + OVERHEAD_PER_RUN)


def run_stem(run):
    c = run.config
    stem = "%s-n%d-w%d" % (c.scenario, c.n, c.windows)
    if c.variant:
        stem += "-" + c.variant
    return "%s-r%d" % (stem, run.r)


def result_path(out_dir, run):
    return Path(out_dir) / run.app / (run_stem(run) + ".json")


# Set by `--capture`: every app is built with the profiler, in its own scratch path, and writes a
# `.mgtrace` per run (SwiftUI's frames are its main thread's wakes: BenchKit's `BenchCapture`).
CAPTURE = False
CAPTURE_APPS = (MG, IM, SW)
PROFILER_SCRATCH = ".build/profiler"


def captures(app):
    return CAPTURE and app in CAPTURE_APPS


def binary_path(app):
    if captures(app):
        return REPO / PROFILER_SCRATCH / "release" / PRODUCTS[app]
    return REPO / ".build" / "release" / PRODUCTS[app]


def capture_path(out_dir, run):
    return Path(out_dir) / run.app / (run_stem(run) + ".mgtrace")


# How the apps keep out of the way (BenchKit's `BenchWindows`): "transparent" (default: on screen,
# 1 % opaque, floating, click-through, never focused; macOS counts it as shown, so it composites
# it as it would a visible window), "offscreen" (`--offscreen`: off every display; macOS may
# count it as hidden and skip compositing it, which hides SwiftUI's render-server cost), or
# "off" (`--visible`).
QUIET = "transparent"
# More arguments for a capturing run (`profile_compare.py`: `--sample-hz`, `--capture-allocations`).
CAPTURE_ARGS = ()


def app_args(run, duration, warmup, out, capture=None):
    c = run.config
    a = ["--scenario", c.scenario, "--n", str(c.n), "--windows", str(c.windows),
         "--duration", str(duration), "--warmup", str(warmup)]
    if c.variant:
        a += ["--variant", c.variant]
    if QUIET != "off":
        a += ["--quiet", QUIET]
    if capture:
        a += ["--capture", str(capture)] + list(CAPTURE_ARGS)
    return a + ["--out", str(out)]


# ---------------------------------------------------------------- environment

def sh(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def on_ac_power():
    try:
        return "AC Power" in sh(["pmset", "-g", "batt"], timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return False


def hw_model():
    try:
        return sh(["sysctl", "-n", "hw.model"], timeout=10).stdout.strip() or "unknown"
    except (OSError, subprocess.SubprocessError):
        return "unknown"


def build(apps):
    for app in apps:
        print("building %s ..." % PRODUCTS[app], flush=True)
        cmd = ["swift", "build", "-c", "release", "--product", PRODUCTS[app]]
        env = None
        if captures(app):
            cmd += ["--scratch-path", PROFILER_SCRATCH]
            env = dict(os.environ, MG_PROFILER="1")
        r = subprocess.run(cmd, cwd=str(REPO), env=env)
        if r.returncode != 0:
            sys.exit("build of %s failed" % PRODUCTS[app])
    verify_no_coverage(apps)


def verify_no_coverage(apps):
    for app in apps:
        binary = binary_path(app)
        if not binary.exists():
            sys.exit("missing binary %s" % binary)
        symbols = sh(["nm", str(binary)]).stdout
        if "___profc_" in symbols:
            sys.exit("%s is built with coverage instrumentation (___profc_ symbols); rebuild without it" % binary)


def git_info():
    def git(*a):
        return sh(["git", *a], cwd=str(REPO)).stdout.strip()
    try:
        return {"commit": git("rev-parse", "HEAD"), "dirty": bool(git("status", "--porcelain"))}
    except (OSError, subprocess.SubprocessError):
        return {"commit": "unknown", "dirty": None}


def utc_stamp():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")


# ---------------------------------------------------------------- running

def write_error_result(path, run, duration, warmup, reason):
    c = run.config
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({
        "schema": 1, "app": run.app, "scenario": c.scenario, "n": c.n, "windows": c.windows,
        "variant": c.variant, "duration": duration, "warmup": warmup, "valid": False, "error": reason,
    }, sort_keys=True, indent=1))


def windowserver_cpu_ms():
    """WindowServer's total CPU milliseconds so far, from `ps` (set-uid), or None."""
    try:
        out = subprocess.run(["/bin/ps", "-axo", "time=,comm="], capture_output=True, text=True).stdout
    except OSError:
        return None
    for line in out.splitlines():
        if line.rstrip().endswith("/WindowServer"):
            total = 0.0
            try:
                for part in line.split()[0].split(":"):
                    total = total * 60 + float(part)
            except ValueError:
                return None
            return total * 1000
    return None


def windowserver_idle_percent(seconds):
    """WindowServer's CPU percent over `seconds` with no benchmark app running: what the rest of
    the screen costs it, taken off each run's WindowServer figure."""
    start = windowserver_cpu_ms()
    time.sleep(seconds)
    end = windowserver_cpu_ms()
    if start is None or end is None:
        return None
    return (end - start) / (seconds * 10.0)


_ws_idle = {"at": None, "value": None}


def recent_windowserver_idle():
    """WindowServer's idle CPU percent, sampled again only when the last sample is older than
    `WS_IDLE_MAX_AGE` seconds: it drifts slowly, and sampling before every run would cost a
    second each."""
    now = time.monotonic()
    if _ws_idle["at"] is None or now - _ws_idle["at"] > WS_IDLE_MAX_AGE:
        _ws_idle["value"] = windowserver_idle_percent(WS_IDLE_SECONDS)
        _ws_idle["at"] = time.monotonic()
    return _ws_idle["value"]


def run_one(run, out_dir, duration, warmup, trace=None, xctrace=None):
    """Runs one app once; returns the result dict (an error result when it failed), with
    WindowServer's idle CPU stored in it as `process.windowServerIdlePercent`. Runs are never
    run in parallel: tried, 3 at a time moved UI CPU per tick by up to 60 %. `trace` names a
    `TRACE_TEMPLATES` key (the trace goes to out_dir/traces); `xctrace` is (template name, trace
    path) for a caller that picks both (`xctrace_read.trace_pass`)."""
    ws_idle = recent_windowserver_idle()
    path = result_path(out_dir, run)
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        path.unlink()
    capture = capture_path(out_dir, run) if captures(run.app) else None
    if capture and capture.exists():
        capture.unlink()
    cmd = [str(binary_path(run.app))] + app_args(run, duration, warmup, path, capture)
    timeout = warmup + duration + 90
    if trace and not xctrace:
        trace_dir = Path(out_dir) / "traces"
        trace_dir.mkdir(parents=True, exist_ok=True)
        xctrace = (TRACE_TEMPLATES[trace], trace_dir / ("%s-%s.trace" % (run.app, run_stem(run))))
    if xctrace:
        template, trace_file = xctrace
        if Path(trace_file).exists():
            shutil.rmtree(trace_file, ignore_errors=True)
        # Points of Interest records BenchKit's `measure` interval, which says where in the trace
        # the measured period is (`xctrace_read.measured_span`).
        cmd = ["xcrun", "xctrace", "record", "--template", template, "--instrument", "Points of Interest",
               "--output", str(trace_file), "--launch", "--"] + cmd
        timeout += 120
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        write_error_result(path, run, duration, warmup, "timeout after %ds" % timeout)
    except OSError as e:
        write_error_result(path, run, duration, warmup, "could not launch: %s" % e)
    else:
        if p.returncode != 0:
            tail = (p.stderr or p.stdout or "").strip()[-200:]
            write_error_result(path, run, duration, warmup, "exit code %d: %s" % (p.returncode, tail))
        elif not path.exists():
            write_error_result(path, run, duration, warmup, "no result file written")
    try:
        result = json.loads(path.read_text())
    except (OSError, ValueError) as e:
        write_error_result(path, run, duration, warmup, "unreadable result: %s" % e)
        return json.loads(path.read_text())
    if isinstance(result.get("process"), dict) and ws_idle is not None:
        result["process"]["windowServerIdlePercent"] = ws_idle
        path.write_text(json.dumps(result, sort_keys=True, indent=1))
    return result


def describe(run):
    c = run.config
    s = "%-13s %-14s n=%-6d w=%d" % (run.app, c.scenario, c.n, c.windows)
    if c.variant:
        s += " [%s]" % c.variant
    return s + " r%d" % run.r


def headline(result):
    if not benchlib.is_valid(result):
        return "ERROR/INVALID: %s" % (result.get("error") or "; ".join(result.get("notes") or []) or "valid=false")
    parts = []
    for name, fmt in (("ui_cpu_median", "ui_cpu %.2f ms"), ("late_ticks_per_min", "late %.1f/min"),
                      ("total_cpu_percent", "total_cpu %.1f%%")):
        v = benchlib.metric(result, name)
        parts.append(fmt % v if v is not None else name + " -")
    return "  ".join(parts)


def execute(planned, out_dir, duration, warmup, trace=None):
    # Keep the display awake: MetalGraphics stops drawing a hidden window, so a display that
    # sleeps or locks mid-matrix leaves its runs measuring nothing (each app marks such a run
    # invalid). A screen the user locks by hand still stops it.
    try:
        awake = subprocess.Popen(["/usr/bin/caffeinate", "-d", "-i"])
    except OSError:
        awake = None
    try:
        for i, run in enumerate(planned):
            result = run_one(run, out_dir, duration, warmup, trace)
            print("[%d/%d] %s  %s" % (i + 1, len(planned), describe(run), headline(result)), flush=True)
    finally:
        if awake is not None:
            awake.terminate()


# ---------------------------------------------------------------- regression check

def summarize(agg, app=MG):
    """`{config name: {metric: median}}` for one app, from `benchlib.aggregate`."""
    out = {}
    for (a, key), entry in agg.items():
        if a != app:
            continue
        out[benchlib.config_name(key)] = {m: entry[m]["median"] for m in BASELINE_METRICS if m in entry}
    return out


def evaluate(baseline_configs, current_configs, thresholds=THRESHOLDS):
    """Compares current medians with the baseline. Returns rows
    `{config, metric, baseline, now, change (percent or None), status, note}` where status is
    PASS, FAIL or SKIP (SKIP: nothing to compare, never a failure). An empty current entry is
    a FAIL (the config produced no valid run)."""
    rows = []

    def row(config, metric, base, now, status, note=""):
        change = None
        if base not in (None, 0) and now is not None:
            change = (now - base) / base * 100.0
        rows.append({"config": config, "metric": metric, "baseline": base, "now": now,
                     "change": change, "status": status, "note": note})

    for config in sorted(current_configs):
        cur = current_configs[config]
        if not cur:
            row(config, "(no valid run)", None, None, "FAIL", "every run was invalid or errored")
            continue
        base = baseline_configs.get(config)
        if base is None:
            row(config, "(config)", None, None, "SKIP", "not in baseline")
        else:
            for m, ratio in thresholds["ratio"].items():
                b, n = base.get(m), cur.get(m)
                if b is None or n is None:
                    continue
                floor = thresholds["floor"].get(m, 0.0)
                bad = n > b * ratio and (n - b) > floor
                row(config, m, b, n, "FAIL" if bad else "PASS", "limit x%.2f" % ratio)
        scenario = re.match(r"^(.*)-n\d+-w\d+", config)
        if scenario and scenario.group(1) in thresholds["quiet_scenarios"]:
            n = cur.get("quiet_cpu_percent")
            if n is not None:
                limit = thresholds["quiet_max"]
                row(config, "quiet_cpu_percent", (base or {}).get("quiet_cpu_percent"), n,
                    "FAIL" if n > limit else "PASS", "limit %.1f%% absolute" % limit)
    return rows


def failing_configs(rows):
    return sorted({r["config"] for r in rows if r["status"] == "FAIL"})


def format_rows(rows):
    def num(v):
        return "-" if v is None else "%.3f" % v
    lines = ["%-26s %-20s %10s %10s %9s  %s" % ("config", "metric", "baseline", "now", "change", "")]
    for r in rows:
        ch = "-" if r["change"] is None else "%+.1f%%" % r["change"]
        lines.append("%-26s %-20s %10s %10s %9s  %s %s" % (
            r["config"], r["metric"], num(r["baseline"]), num(r["now"]), ch, r["status"], r["note"]))
    return "\n".join(lines)


def baseline_path(baseline_dir, machine):
    return Path(baseline_dir) / (machine + ".json")


def load_machine(results):
    for r in results:
        if r.get("machine", {}).get("model"):
            return benchlib.machine_id(r)
    return None


def parse_apps(text, flag):
    apps = tuple(a for a in text.split(",") if a)
    for a in apps:
        if a not in ALL:
            sys.exit("unknown app %s in %s (metalgraphics, swiftui, immediate)" % (a, flag))
    return apps


def stored_configs(data, app):
    """The configs a baseline file holds for `app`. MetalGraphics' are the top-level `configs`
    (so files written before the immediate app keep working); the others sit under
    `apps.<app>.configs`."""
    if app == MG:
        return data.get("configs", {})
    return ((data.get("apps") or {}).get(app) or {}).get("configs", {})


def check_main(args):
    if not on_ac_power():
        print("refusing to run the check on battery: connect AC power (pmset -g batt shows no AC Power)")
        return 2
    check_apps = parse_apps(args.check_apps, "--check-apps")
    if not check_apps:
        print("--check-apps names no app")
        return 2
    runs = args.runs or CHECK_RUNS
    duration = args.duration if args.duration is not None else CHECK_DURATION
    warmup = args.warmup if args.warmup is not None else CHECK_WARMUP
    if not args.no_build:
        build(list(check_apps))
    else:
        verify_no_coverage(check_apps)
    out = Path(args.out) if args.out else REPO / "results" / ("check-" + utc_stamp())
    configs = [c for c in CHECK_CONFIGS if any(a in c.apps for a in check_apps)]
    if args.scenarios:
        keep = {s for s in args.scenarios.split(",") if s}
        configs = [c for c in configs if c.scenario in keep]
        if not configs:
            print("no check configs match --scenarios %s" % args.scenarios)
            return 2
    planned = plan_runs(configs, check_apps, runs)
    execute(planned, out, duration, warmup)
    retry_efficiency_runs(planned, out, duration, warmup)
    results = benchlib.load_results([out])
    machine = load_machine(results)
    if machine is None:
        print("no valid result carries a machine description; nothing to compare")
        return 1
    agg = benchlib.aggregate(results)
    current = {}
    for app in check_apps:
        cur = summarize(agg, app)
        for c in configs:
            if app in c.apps:
                cur.setdefault(benchlib.config_name((c.scenario, c.n, c.windows, c.variant)), {})
        current[app] = cur
    bpath = baseline_path(args.baseline_dir, machine)

    if args.update_baseline:
        # With --scenarios or --check-apps, the other configs and apps keep their stored numbers.
        old = json.loads(bpath.read_text()) if bpath.exists() else {}
        data = {k: v for k, v in old.items() if k not in ("machine", "commit", "date")}
        stamp = {"machine": machine, "commit": git_info()["commit"],
                 "date": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")}
        data.update(stamp)
        for app in check_apps:
            kept = dict(stored_configs(old, app))
            kept.update({k: v for k, v in current[app].items() if v})
            kept = dict(sorted(kept.items()))
            if app == MG:
                data["configs"] = kept
            else:
                data.setdefault("apps", {})[app] = {**stamp, "configs": kept}
                del data["apps"][app]["machine"]
        bpath.parent.mkdir(parents=True, exist_ok=True)
        bpath.write_text(json.dumps(data, indent=1, sort_keys=True) + "\n")
        print(json.dumps(data, indent=1, sort_keys=True))
        print("baseline written to %s" % bpath)
        return 0

    if not bpath.exists():
        print("no baseline for %s; run with --update-baseline" % machine)
        return 2
    stored = json.loads(bpath.read_text())

    def evaluate_all():
        rows = []
        for app in check_apps:
            base = stored_configs(stored, app)
            if not base:
                print("no baseline for %s on %s; run with --check --update-baseline --check-apps %s"
                      % (app, machine, app))
            for r in evaluate(base, current[app]):
                rows.append(dict(r, config=_labelled(app, r["config"], check_apps)))
        return rows

    rows = evaluate_all()
    failing = failing_configs(rows)
    if failing:
        print("re-running %d failing config(s) once: %s" % (len(failing), ", ".join(failing)))
        rerun = out / "rerun"
        again_agg = None
        for app in check_apps:
            again = [c for c in configs if app in c.apps and
                     _labelled(app, benchlib.config_name((c.scenario, c.n, c.windows, c.variant)), check_apps) in failing]
            if again:
                execute(plan_runs(again, (app,), runs), rerun, duration, warmup)
        again_agg = benchlib.aggregate(benchlib.load_results([rerun])) if rerun.exists() else {}
        for app in check_apps:
            second = summarize(again_agg, app)
            for name in list(current[app]):
                if _labelled(app, name, check_apps) in failing:
                    current[app][name] = second.get(name, {})
        rows = evaluate_all()
    print(format_rows(rows))
    failed = failing_configs(rows)
    print("\nFAIL: %s" % ", ".join(failed) if failed else "\nPASS")
    return 1 if failed else 0


def _labelled(app, config, check_apps):
    """Config names are plain for MetalGraphics (as before); other apps get a prefix."""
    return config if app == MG else "%s/%s" % (app, config)


# ---------------------------------------------------------------- matrix mode

def print_plan(planned, duration, warmup, adaptive=False):
    for run in planned:
        print("  " + describe(run))
    secs = estimate_seconds(planned, duration, warmup)
    configs = {(r.config) for r in planned}
    print("%d runs over %d configs; estimated %.0f s (%.1f min) at warmup %g s + duration %g s + %g s overhead%s"
          % (len(planned), len(configs), secs, secs / 60, warmup, duration, OVERHEAD_PER_RUN,
             "; plus a third run where the first two disagree" if adaptive else ""))


def on_efficiency_cores(result):
    """Whether the app marked this run invalid for running mostly on the efficiency cores."""
    return not benchlib.is_valid(result) and any("efficiency cores" in n for n in result.get("notes") or [])


def supersede(path):
    """Sets a result aside, out of every figure: `x.json` becomes `x.json.superseded`."""
    try:
        path.rename(path.with_name(path.name + ".superseded"))
    except OSError:
        pass


def retry_efficiency_runs(planned, out_dir, duration, warmup, trace=None):
    """Runs again, up to `CORE_RETRIES` times, each of `planned` that ran mostly on the
    efficiency cores. Every retry replaces the result before it; one still on the efficiency
    cores after the last stays, and the report lists it as invalid."""
    def stuck(run):
        try:
            return on_efficiency_cores(json.loads(result_path(out_dir, run).read_text()))
        except (OSError, ValueError):
            return False
    pending = [run for run in planned if stuck(run)]
    for attempt in range(1, CORE_RETRIES + 1):
        if not pending:
            return
        print("%d run(s) ran mostly on the efficiency cores; running them again (%d of %d)"
              % (len(pending), attempt, CORE_RETRIES), flush=True)
        retries = [run._replace(r=run.r % 100 + 100 * attempt) for run in pending]
        execute(retries, out_dir, duration, warmup, trace)
        for old in pending:
            supersede(result_path(out_dir, old))
        pending = [run for run in retries if stuck(run)]
    if pending:
        print("%d run(s) stayed on the efficiency cores after %d retries; left out as invalid"
              % (len(pending), CORE_RETRIES), flush=True)


def unsettled(results, tolerance=ADAPTIVE_TOLERANCE):
    """The (app, config key) pairs whose runs disagree: UI CPU per tick or app CPU differ by more
    than `tolerance` between the fastest and slowest run, or a run was invalid."""
    groups = {}
    for r in results:
        groups.setdefault((r.get("app"), benchlib.config_key(r)), []).append(r)
    out = set()
    for key, runs in groups.items():
        if any(not benchlib.is_valid(r) for r in runs):
            out.add(key)
            continue
        for name, floor in (("ui_cpu_median", 0.05), ("cpu_percent", 1.0)):
            values = [v for v in (benchlib.metric(r, name) for r in runs) if v is not None]
            if len(values) >= 2:
                lo, hi = min(values), max(values)
                if hi - lo > floor and hi > lo * (1 + tolerance):
                    out.add(key)
    return out


def matrix_main(args):
    apps = parse_apps(args.apps, "--apps")
    scenarios = [s for s in args.scenarios.split(",") if s] if args.scenarios else None
    configs = build_matrix(args.matrix, scenarios)
    if scenarios and not configs:
        sys.exit("no configs match --scenarios %s" % args.scenarios)
    adaptive = not args.runs
    runs = args.runs or DEFAULT_RUNS
    duration = args.duration if args.duration is not None else DEFAULT_DURATION
    warmup = args.warmup if args.warmup is not None else DEFAULT_WARMUP
    planned = plan_runs(configs, apps, runs)
    if args.dry_run:
        print_plan(planned, duration, warmup, adaptive)
        return 0

    if not on_ac_power():
        print("WARNING: not on AC power; results will be unreliable", file=sys.stderr)
    if not args.no_build:
        build(list(apps))
    else:
        verify_no_coverage(apps)
    out = Path(args.out) if args.out else REPO / "results" / utc_stamp()
    out.mkdir(parents=True, exist_ok=True)
    git = git_info()
    (out / "meta.json").write_text(json.dumps({
        "commit": git["commit"], "dirty": git["dirty"],
        "date": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
        "machine": hw_model(), "args": vars(args)}, indent=1, sort_keys=True, default=str))
    execute(planned, out, duration, warmup, args.trace)
    retry_efficiency_runs(planned, out, duration, warmup, args.trace)
    if adaptive:
        shaky = unsettled(benchlib.load_results([out]))
        extra = [Run(runs + 1, c, app) for c in configs for app in apps
                 if app in c.apps and (app, (c.scenario, c.n, c.windows, c.variant)) in shaky]
        if extra:
            print("a third run for %d point(s) whose first two disagree" % len(extra), flush=True)
            execute(extra, out, duration, warmup, args.trace)
            retry_efficiency_runs(extra, out, duration, warmup, args.trace)

    import compare
    full_report = set(apps) == set(ALL) and not scenarios
    argv = [str(out)]
    if full_report:
        argv += ["--write", str(REPO / "docs" / "Benchmarks.md"),
                 "--charts-dir", str(REPO / "docs" / "benchmarks")]
    compare.main(argv)
    if CAPTURE:
        found = sorted(out.glob("*/*.mgtrace"))
        print("%d profiler capture(s) written under %s (open one with `swift run Profiler`)" % (len(found), out))
    return 0


# ---------------------------------------------------------------- CLI

def make_parser():
    p = argparse.ArgumentParser(
        description="Run the MetalGraphics / SwiftUI / immediate benchmark matrix, or the regression check "
                    "of the two MetalGraphics UIs.")
    p.add_argument("--apps", default=",".join(ALL), help="comma list of apps to run (default: all three)")
    p.add_argument("--check-apps", default="%s,%s" % (MG, IM),
                   help="with --check: comma list of apps to check (default: metalgraphics,immediate)")
    p.add_argument("--scenarios", help="comma list of scenario ids to keep, e.g. s1-static,s4-scroll")
    p.add_argument("--matrix", choices=("full", "quick"), default="full",
                   help="full: every sweep and variant; quick: each scenario once at its default (default: full)")
    p.add_argument("--runs", type=int, help="runs per point (default: 2, and a third where those disagree by over 10%%)")
    p.add_argument("--duration", type=float, help="measured seconds per run (default 4)")
    p.add_argument("--warmup", type=float, help="warm-up seconds per run (default 2)")
    p.add_argument("--out", help="output directory (default results/<UTC timestamp>, results/check-<timestamp> with --check)")
    p.add_argument("--visible", action="store_true",
                   help="show the apps' windows and let them take focus (by default they are 1%% opaque, "
                        "click-through and never focused)")
    p.add_argument("--offscreen", action="store_true",
                   help="push the windows off screen instead; macOS may then skip compositing SwiftUI's "
                        "window, which hides its render-server cost, and such runs can be marked invalid")
    p.add_argument("--no-build", action="store_true", help="skip `swift build -c release` (the coverage check still runs)")
    p.add_argument("--trace", choices=sorted(TRACE_TEMPLATES),
                   help="wrap each run in `xctrace record` (metal: Metal System Trace, hitches: Animation Hitches, time: Time Profiler)")
    p.add_argument("--capture", action="store_true",
                   help="build every app with the profiler (MG_PROFILER=1, .build/profiler) and save a .mgtrace of each "
                        "run's measured period next to its JSON result")
    p.add_argument("--profile", action="store_true",
                   help="profile all three apps by phase instead (plain runs, captures, Instruments traces) and write "
                        "docs/ProfileComparison.md: Tools/bench/profile_compare.py, which takes the remaining arguments")
    p.add_argument("--dry-run", action="store_true", help="print the planned runs and the time estimate, then exit")
    p.add_argument("--check", action="store_true",
                   help="regression check: the --check-apps, compared with the stored baseline "
                        "(exit 0 pass, 1 regression, 2 no baseline or on battery)")
    p.add_argument("--update-baseline", action="store_true", help="with --check: run, then write the baseline file")
    p.add_argument("--baseline-dir", default=str(REPO / "Benchmarks" / "baselines"),
                   help="directory of per-machine baseline files (default Benchmarks/baselines)")
    return p


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if "--profile" in argv:
        import profile_compare
        return profile_compare.main([a for a in argv if a != "--profile"])
    args = make_parser().parse_args(argv)
    global QUIET, CAPTURE
    CAPTURE = args.capture
    if CAPTURE and (args.check or args.trace):
        # A capture runs a profiling build with the sampler on: its numbers are not comparable with
        # the baselines, and an Instruments trace on top would measure both profilers.
        sys.exit("--capture can't be combined with --check or --trace")
    QUIET = "off" if args.visible else ("offscreen" if args.offscreen else "transparent")
    if args.update_baseline and not args.check:
        sys.exit("--update-baseline needs --check")
    return check_main(args) if args.check else matrix_main(args)


if __name__ == "__main__":
    sys.exit(main())
