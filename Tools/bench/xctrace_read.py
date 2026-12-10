#!/usr/bin/env python3
"""Instruments traces of the benchmark apps, read into numbers (docs/UIProfileComparisonPlan.md,
M4): GPU time per 60 Hz tick from Metal System Trace (the app's, and WindowServer's, which
composites every window and renders SwiftUI's layers), hitches per minute from Animation Hitches.
Both count only the app's measured period: BenchKit's `measure` signpost interval, recorded by
the Points of Interest instrument `run.py` adds to every trace.

    python3 Tools/bench/xctrace_read.py TRACE...          # print what each trace says, as JSON
    python3 Tools/bench/xctrace_read.py --toc TRACE       # the tables a trace holds

`profile_compare.py` calls `trace_pass` to record one trace per app, scenario and template and
writes `traces/summary.json`: {scenario: {app: {"gpuMsPerTick": …, "windowServerGpuMsPerTick": …,
"hitchesPerMinute": …}}}.

`xctrace export` writes XML in which a value seen before is a `ref` to the element with that
`id`; `read_table` resolves them. Standard library only.
"""
from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

TEMPLATES = {"metal": "Metal System Trace", "hitches": "Animation Hitches"}
# What each template's numbers come from: the table schemas tried, in order.
GPU_SCHEMAS = ("metal-gpu-intervals", "metal-gpu-state-intervals", "gpu-intervals")
HITCH_SCHEMAS = ("hitches", "hitches-frame-lifetimes", "hitch-intervals")
NS_PER_MS = 1_000_000
TICK_MS = 1000 / 60
SIGNPOSTS = '/trace-toc/run[@number="1"]/data/table[@schema="os-signpost"][@category="PointsOfInterest"]'


# ---------------------------------------------------------------- XML

def export(trace, xpath=None, toc=False):
    cmd = ["xcrun", "xctrace", "export", "--input", str(trace)]
    cmd += ["--toc"] if toc else ["--xpath", xpath]
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
    if r.returncode != 0:
        raise RuntimeError("xctrace export failed: %s" % (r.stderr or r.stdout)[-300:])
    return r.stdout


def toc_schemas(trace):
    """The schemas of the tables in the trace's first run."""
    root = ET.fromstring(export(trace, toc=True))
    return [t.get("schema") for t in root.iter("table") if t.get("schema")]


def read_table_xml(text):
    """Rows of an exported table as dicts: column mnemonic → (raw text, fmt). `ref`s resolved."""
    root = ET.fromstring(text)
    node = root.find(".//node")
    if node is None:
        return []
    schema = node.find("schema")
    columns = [c.findtext("mnemonic") for c in schema.findall("col")] if schema is not None else []
    seen = {}

    def resolve(element):
        ref = element.get("ref")
        if ref is not None:
            return seen.get(ref, element)
        if element.get("id") is not None:
            seen[element.get("id")] = element
        for child in element:
            resolve(child)
        return element

    rows = []
    for row in node.findall("row"):
        values = {}
        for i, cell in enumerate(list(row)):
            cell = resolve(cell)
            name = columns[i] if i < len(columns) else cell.tag
            values[name] = ((cell.text or "").strip(), cell.get("fmt") or "")
            # Nested values (a thread's process, an interval's parts): keep their text too.
            for child in cell:
                child = resolve(child)
                values.setdefault(name + "." + child.tag, ((child.text or "").strip(), child.get("fmt") or ""))
        rows.append(values)
    return rows


def read_table(trace, schema):
    return read_table_xml(export(trace, xpath='/trace-toc/run[@number="1"]/data/table[@schema="%s"]' % schema))


def measured_span(rows):
    """(start, end) in trace nanoseconds of BenchKit's `measure` signpost interval; None if the
    trace has no such interval."""
    begin = end = None
    for r in rows:
        if r.get("name", ("", ""))[1] != "measure":
            continue
        kind, time = r.get("event-type", ("", ""))[1], number(r.get("time", ("", "")))
        if kind == "Begin" and begin is None:
            begin = time
        elif kind == "End" and begin is not None:
            end = time
    return (begin, end) if begin is not None and end is not None and end > begin else None


def read_measured_span(trace):
    try:
        return measured_span(read_table_xml(export(trace, xpath=SIGNPOSTS)))
    except RuntimeError:
        return None


def of_process(row, process):
    """Whether `row` belongs to `process` (a name such as "BenchSwiftUI"); None matches all."""
    if not process:
        return True
    return any(process in v[1] or process in v[0] for k, v in row.items() if k == "process" or k.endswith(".process"))


def number(cell):
    try:
        return float(cell[0])
    except (TypeError, ValueError, IndexError):
        return None


# ---------------------------------------------------------------- numbers

def gpu_ms_per_tick(rows, process=None, window=None, frames=None):
    """GPU busy time (intervals merged, so overlapping passes count once), clipped to `window`
    ((start, end) ns), per 60 Hz tick of the window; `frames` overrides the count. Without a
    window, the span from the first interval to the last."""
    spans = []
    for r in rows:
        if not of_process(r, process):
            continue
        start = number(r.get("start", ("", "")))
        duration = number(r.get("duration", ("", "")))
        if start is None or duration is None or duration <= 0:
            continue
        lo, hi = start, start + duration
        if window:
            lo, hi = max(lo, window[0]), min(hi, window[1])
            if hi <= lo:
                continue
        spans.append((lo, hi))
    if not spans:
        return 0.0 if window and frames is None else None
    spans.sort()
    busy, (lo, hi) = 0.0, spans[0]
    for s, e in spans[1:]:
        if s > hi:
            busy += hi - lo
            lo, hi = s, e
        else:
            hi = max(hi, e)
    busy += hi - lo
    span = (window[1] - window[0]) if window else (max(e for _, e in spans) - min(s for s, _ in spans))
    count = frames or span / NS_PER_MS / TICK_MS
    return busy / NS_PER_MS / count if count else None


def hitches_per_minute(rows, window=None, seconds=None, process=None):
    """The app's hitches that start inside `window` ((start, end) ns) per minute of it; without
    a window, every row over `seconds`."""
    rows = [r for r in rows if of_process(r, process)]
    if window:
        rows = [r for r in rows if window[0] <= (number(r.get("start", ("", ""))) or -1) < window[1]]
        seconds = (window[1] - window[0]) / 1e9
    if not seconds:
        return None
    return len(rows) / seconds * 60


def summarize(trace, kind, process=None, seconds=None):
    """The numbers a trace of `kind` gives over the measured period: the app's and WindowServer's
    GPU ms per tick, or the app's hitches per minute. `seconds` is used only for a trace without
    the `measure` interval (then the whole trace counts, launch included)."""
    schemas = set(toc_schemas(trace))
    window = read_measured_span(trace)
    span = {"measuredSpan": window is not None}
    if kind == "metal":
        for schema in GPU_SCHEMAS:
            if schema in schemas:
                rows = read_table(trace, schema)
                frames = None if window else (seconds * 60 if seconds else None)
                return {"gpuMsPerTick": gpu_ms_per_tick(rows, process, window, frames),
                        "windowServerGpuMsPerTick": gpu_ms_per_tick(rows, "WindowServer", window, frames),
                        "schema": schema, **span}
        return {"error": "no GPU table (have: %s)" % ", ".join(sorted(schemas))}
    if kind == "hitches":
        for schema in HITCH_SCHEMAS:
            if schema in schemas:
                return {"hitchesPerMinute": hitches_per_minute(read_table(trace, schema), window, seconds, process),
                        "schema": schema, **span}
        return {"error": "no hitch table (have: %s)" % ", ".join(sorted(schemas))}
    raise ValueError(kind)


# ---------------------------------------------------------------- recording

def trace_pass(configs, apps, out, kinds, duration=6.0, keep=False):
    """One trace per config, app and kind, of a plain build, into out/traces; then
    traces/summary.json. Each run is the app's own measured period wrapped by xctrace. A trace
    is 100-300 MB, so each is deleted once read unless `keep`."""
    import run as bench
    folder = Path(out) / "traces"
    folder.mkdir(parents=True, exist_ok=True)
    summary = {}
    bench.CAPTURE, bench.CAPTURE_ARGS = False, ()
    for kind in kinds:
        planned = bench.plan_runs(configs, apps, 1)
        for i, run in enumerate(planned):
            trace = folder / ("%s-%s-%s.trace" % (kind, run.app, run.config.scenario))
            result_dir = folder / kind
            result = bench.run_one(run, result_dir, duration, bench.DEFAULT_WARMUP, trace=None,
                                   xctrace=(TEMPLATES[kind], trace))
            entry = summary.setdefault(run.config.scenario, {}).setdefault(run.app, {})
            if not trace.exists():
                entry[kind + "Error"] = result.get("error") or "no trace written"
            else:
                try:
                    seconds = (result.get("duration") or duration) + bench.DEFAULT_WARMUP
                    numbers = summarize(trace, kind, process=bench.PRODUCTS[run.app], seconds=seconds)
                except Exception as e:  # a trace that cannot be read is reported, not fatal
                    numbers = {"error": str(e)[-200:]}
                if not keep:
                    shutil.rmtree(trace, ignore_errors=True)
                for key, value in numbers.items():
                    entry[key if key not in ("error", "schema", "measuredSpan") else kind + key[0].upper() + key[1:]] = value
            print("[%s %d/%d] %s  %s" % (kind, i + 1, len(planned), bench.describe(run),
                                         json.dumps({k: v for k, v in entry.items() if not k.endswith("Schema")})), flush=True)
    (folder / "summary.json").write_text(json.dumps(summary, indent=1, sort_keys=True))
    return summary


def main(argv=None):
    p = argparse.ArgumentParser(description="Read Instruments traces of the benchmark apps into numbers.")
    p.add_argument("traces", nargs="+")
    p.add_argument("--toc", action="store_true", help="list the trace's table schemas")
    p.add_argument("--kind", choices=sorted(TEMPLATES), help="what to read (default: from the file name)")
    p.add_argument("--process", help="only this process's GPU work")
    p.add_argument("--seconds", type=float, help="the traced span, for rates")
    args = p.parse_args(argv)
    for trace in args.traces:
        if args.toc:
            print("\n".join(toc_schemas(trace)))
            continue
        kind = args.kind or next((k for k in TEMPLATES if Path(trace).name.startswith(k)), None)
        if kind is None:
            sys.exit("say --kind for %s" % trace)
        print(json.dumps({"trace": trace, **summarize(trace, kind, args.process, args.seconds)}, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
