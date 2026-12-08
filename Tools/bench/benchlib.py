"""Shared helpers for the benchmark scripts: reading the result JSONs, extracting metrics,
aggregating runs. Standard library only. The JSON is `BenchResult` in
Benchmarks/BenchKit/BenchRun.swift."""
from __future__ import annotations

import json
import re
import statistics
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

APPS = ("metalgraphics", "swiftui")


# ---------------------------------------------------------------- reading

def load_results(paths_or_dirs):
    """Every `*.json` result under the given files/dirs (recursive). Files without a "schema"
    key (meta.json, baselines) and unreadable files are skipped. Each result gets `_path`."""
    files = []
    for p in paths_or_dirs:
        p = Path(p)
        if p.is_dir():
            files.extend(sorted(p.rglob("*.json")))
        elif p.is_file():
            files.append(p)
    results = []
    for f in files:
        try:
            data = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        if not isinstance(data, dict) or "schema" not in data:
            continue
        data["_path"] = str(f)
        results.append(data)
    return results


def config_key(result):
    return (result.get("scenario"), result.get("n"), result.get("windows", 1), result.get("variant", ""))


def config_name(key):
    """`s4-scroll-n10000-w1`, with `-<variant>` when there is one."""
    scenario, n, windows, variant = key
    name = "%s-n%s-w%s" % (scenario, n, windows)
    return name + "-" + variant if variant else name


def is_valid(result):
    return result.get("valid", True) is not False and not result.get("error")


def ui_threads(result):
    return [t for t in result.get("threads") or [] if t.get("role") == "ui"]


def host_threads(result):
    return [t for t in result.get("threads") or [] if t.get("role") == "host"]


def machine_id(result):
    m = result.get("machine") or {}
    raw = "%s-%shz" % (m.get("model", "unknown"), m.get("displayHz", 0))
    return re.sub(r"[^A-Za-z0-9._-]", "_", raw)


# ---------------------------------------------------------------- metrics

def _ui_stat(result, field, stat):
    values = []
    for t in ui_threads(result):
        v = (t.get(field) or {}).get(stat)
        if v is not None:
            values.append(v)
    return max(values) if values else None


def _ui_rate(result, field):
    threads = ui_threads(result)
    duration = result.get("duration") or 0
    if not threads or duration <= 0:
        return None
    return sum(t.get(field, 0) for t in threads) / duration * 60.0


def _process(result, field):
    return (result.get("process") or {}).get(field)


def _frames(result, stat):
    frames = result.get("frames")
    if not frames:
        return None
    return (frames.get("ms") or {}).get(stat)


def ws_missing(result):
    return _process(result, "windowServerCpuPercent") is None


def _ws_cpu(result):
    """WindowServer's CPU percent while measuring, less what it used just before the run with
    no benchmark app open (`windowServerIdlePercent`, added by run.py), when known: what the app
    added to it. WindowServer serves the whole screen, so its raw figure is mostly other apps'."""
    ws = _process(result, "windowServerCpuPercent")
    if ws is None:
        return None
    idle = _process(result, "windowServerIdlePercent")
    return max(ws - idle, 0.0) if idle is not None else ws


def _total_cpu(result):
    cpu = _process(result, "cpuPercent")
    if cpu is None:
        return None
    return cpu + (_ws_cpu(result) or 0.0)


_METRICS = {
    "ui_cpu_median": lambda r: _ui_stat(r, "cpuPerTickMs", "median"),
    "ui_cpu_p95": lambda r: _ui_stat(r, "cpuPerTickMs", "p95"),
    "ui_cpu_p99": lambda r: _ui_stat(r, "cpuPerTickMs", "p99"),
    "ui_busy_median": lambda r: _ui_stat(r, "busyPerTickMs", "median"),
    "ui_busy_p95": lambda r: _ui_stat(r, "busyPerTickMs", "p95"),
    "late_ticks_per_min": lambda r: _ui_rate(r, "lateTicks"),
    "missed_ticks_per_min": lambda r: _ui_rate(r, "missedTicks"),
    "cpu_percent": lambda r: _process(r, "cpuPercent"),
    "ws_cpu_percent": _ws_cpu,
    "ws_raw_percent": lambda r: _process(r, "windowServerCpuPercent"),
    "ws_idle_percent": lambda r: _process(r, "windowServerIdlePercent"),
    "total_cpu_percent": _total_cpu,
    "quiet_cpu_percent": lambda r: _process(r, "quietCpuPercent"),
    "footprint_mb": lambda r: _process(r, "footprintMB"),
    "peak_footprint_mb": lambda r: _process(r, "peakFootprintMB"),
    "launch_ms": lambda r: r.get("launchToFirstFrameMs"),
    "content_ms": lambda r: r.get("contentToFirstFrameMs"),
    "frame_median": lambda r: _frames(r, "median"),
    "frame_p95": lambda r: _frames(r, "p95"),
    "frame_p99": lambda r: _frames(r, "p99"),
    "frames_drawn": lambda r: (r.get("frames") or {}).get("drawn"),
}

METRIC_NAMES = tuple(_METRICS)


def metric(result, name):
    """One metric of one run, or None when the run has no such number."""
    value = _METRICS[name](result)
    return None if value is None else float(value)


# ---------------------------------------------------------------- aggregation

def aggregate(results):
    """Groups runs by (app, config key). Per group: `{metric: {"median","min","max","runs"}}`
    over the valid runs, plus the plain ints `"invalid"` (runs excluded for `valid: false` or an
    error), `"valid"` and `"ws_missing"` (valid runs without a WindowServer number)."""
    groups = {}
    for r in results:
        groups.setdefault((r.get("app"), config_key(r)), []).append(r)
    out = {}
    for gkey, runs in groups.items():
        good = [r for r in runs if is_valid(r)]
        entry = {"invalid": len(runs) - len(good), "valid": len(good),
                 "ws_missing": sum(1 for r in good if ws_missing(r))}
        for name in METRIC_NAMES:
            values = [v for v in (metric(r, name) for r in good) if v is not None]
            if values:
                entry[name] = {"median": statistics.median(values), "min": min(values),
                               "max": max(values), "runs": len(values)}
        out[gkey] = entry
    return out
