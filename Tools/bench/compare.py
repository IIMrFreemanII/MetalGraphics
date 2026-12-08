#!/usr/bin/env python3
"""Turns benchmark result JSONs into a Markdown report with SVG charts.

    python3 Tools/bench/compare.py <results dir(s)...> [--write docs/Benchmarks.md] [--charts-dir docs/benchmarks]

Standard library only. Without --write the Markdown goes to stdout.
"""
from __future__ import annotations

import argparse
import json
import math
import os
import re
import sys
from pathlib import Path
from xml.sax.saxutils import escape

sys.path.insert(0, str(Path(__file__).resolve().parent))

import benchlib  # noqa: E402

DASH = "–"
MG, SW, IM = "metalgraphics", "swiftui", "immediate"
APP_ORDER = {MG: 0, SW: 1, IM: 2}

SCENARIO_TEXT = {
    "s1-static": "N rows of a swatch and two labels, then nothing changes (mount, first frame, idle)",
    "s2-redraw": "a dot and a bar animating forever over N rows of static labels",
    "s3-animations": "N small squares, each animating its offset and colour",
    "s4-scroll": "a long list scrolled at a fixed speed",
    "s5-edits": "a keyed list; one row inserted, removed or moved per tick",
    "s6-fanout": "one model value written every tick, read by N views",
    "s7-resize": "live window resize over a form of about N elements",
    "s8-windows": "the s2 screen in several windows at once",
    "s9-glass": "N frosted-glass panels over moving stripes",
    "s10-rich": "N cards with animated icons and shadows; one row inserted and one removed, with transitions, every 0.5 s",
}

COLOURS = ["#2f7ed8", "#e8743b", "#2ca02c", "#9467bd", "#d62728", "#8c564b"]
AXIS = "#888"

HOW_TO_READ = (
    "**CPU per tick** is the CPU time the UI thread spends in one 60 Hz tick. SwiftUI's UI thread is the "
    "main thread; MetalGraphics runs every window on a thread of its own, and with several windows the "
    "table shows the busiest one. **Late ticks** are gaps between ticks over 25 ms (a hitch the thread "
    "caused), per minute, summed over UI threads. **WindowServer CPU** is what WindowServer used while "
    "measuring less what it used in the 2 s before the run with no benchmark app open: it serves the whole "
    "screen, so its raw figure is mostly other apps'. **Total CPU** is the app plus that, because "
    "SwiftUI renders through Core Animation's render server and its cost would otherwise be hidden; a "
    "`*` means WindowServer's number was unavailable and the total is the app alone. **MetalGraphics "
    "frame ms** are the library's own frame times and have no SwiftUI equivalent. **Quiet CPU** is "
    "the app's CPU once the driver has stopped (about 0 for an app that goes idle). Ratios are "
    "SwiftUI / MetalGraphics, so above 1 means MetalGraphics is cheaper; with the immediate-mode app "
    "in the run, a second ratio is Immediate / MetalGraphics, above 1 meaning the immediate UI is the more expensive one. Every figure is the median over "
    "runs; the spread (min–max) is shown for UI CPU median."
)


# ---------------------------------------------------------------- formatting

def fmt(value, digits):
    return DASH if value is None else "%.*f" % (digits, value)


def med(entry, name):
    m = entry.get(name) if entry else None
    return None if m is None else m["median"]


def ui_cpu_cell(entry):
    m = entry.get("ui_cpu_median") if entry else None
    if m is None:
        return DASH
    if m["runs"] > 1 and (m["max"] - m["min"]) > 1e-9:
        return "%.2f (%.2f%s%.2f)" % (m["median"], m["min"], DASH, m["max"])
    return "%.2f" % m["median"]


def app_label(app, variant):
    return "%s (%s)" % (app, variant) if variant else app


def short_n(v):
    v = int(v)
    return "%dk" % (v // 1000) if v >= 1000 and v % 1000 == 0 else str(v)


# ---------------------------------------------------------------- SVG chart

def nice_step(span, target=5):
    raw = span / target
    mag = 10 ** math.floor(math.log10(raw))
    for k in (1, 2, 5, 10):
        if raw <= k * mag:
            return k * mag
    return 10 * mag


def svg_chart(title, xlabel, series, log_x):
    """series: list of (label, [(x, y), ...]). A 640x320 SVG, transparent, mid-grey text."""
    W, H = 640, 320
    left, top, right, bottom = 62, 38, 470, 268
    xs = sorted({x for _, pts in series for x, _ in pts})
    ymax = max([y for _, pts in series for _, y in pts] + [1e-9])
    step = nice_step(ymax)
    ytop = math.ceil(ymax / step - 1e-9) * step
    ytop = ytop or step

    if log_x:
        lo, hi = math.log10(xs[0]), math.log10(xs[-1])
        px = lambda x: left + (math.log10(x) - lo) / (hi - lo) * (right - left)
    else:
        lo, hi = xs[0], xs[-1]
        px = lambda x: left + (x - lo) / (hi - lo) * (right - left)
    py = lambda y: bottom - y / ytop * (bottom - top)

    o = ['<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d" '
         'font-family="sans-serif" font-size="11">' % (W, H, W, H)]
    o.append('<text x="%d" y="20" font-size="13" fill="%s">%s</text>' % (left, AXIS, escape(title)))
    k = 0
    while k * step <= ytop + 1e-9:
        v = k * step
        y = py(v)
        o.append('<line x1="%d" y1="%.1f" x2="%d" y2="%.1f" stroke="%s" stroke-opacity="0.25"/>' % (left, y, right, y, AXIS))
        o.append('<text x="%d" y="%.1f" fill="%s" text-anchor="end">%s</text>' % (left - 6, y + 4, AXIS, "%g" % round(v, 4)))
        k += 1
    o.append('<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s"/>' % (left, top, left, bottom, AXIS))
    o.append('<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s"/>' % (left, bottom, right, bottom, AXIS))
    for x in xs:
        o.append('<line x1="%.1f" y1="%d" x2="%.1f" y2="%d" stroke="%s"/>' % (px(x), bottom, px(x), bottom + 4, AXIS))
        o.append('<text x="%.1f" y="%d" fill="%s" text-anchor="middle">%s</text>' % (px(x), bottom + 17, AXIS, short_n(x)))
    o.append('<text x="%d" y="%d" fill="%s" text-anchor="middle">%s%s</text>'
             % ((left + right) // 2, H - 14, AXIS, escape(xlabel), " (log scale)" if log_x else ""))
    o.append('<text transform="translate(16 %d) rotate(-90)" fill="%s" text-anchor="middle">UI CPU per tick, median (ms)</text>'
             % ((top + bottom) // 2, AXIS))
    for i, (label, pts) in enumerate(series):
        colour = COLOURS[i % len(COLOURS)]
        pts = sorted(pts)
        if len(pts) > 1:
            o.append('<polyline fill="none" stroke="%s" stroke-width="2" points="%s"/>'
                     % (colour, " ".join("%.1f,%.1f" % (px(x), py(y)) for x, y in pts)))
        for x, y in pts:
            o.append('<circle cx="%.1f" cy="%.1f" r="3.5" fill="%s"/>' % (px(x), py(y), colour))
        ly = 52 + i * 20
        o.append('<line x1="486" y1="%d" x2="504" y2="%d" stroke="%s" stroke-width="2"/>' % (ly, ly, colour))
        o.append('<circle cx="495" cy="%d" r="3.5" fill="%s"/>' % (ly, colour))
        o.append('<text x="510" y="%d" fill="%s">%s</text>' % (ly + 4, AXIS, escape(label)))
    o.append("</svg>")
    return "\n".join(o) + "\n"


def chart_for(scenario, entries):
    """entries: {(app, key): aggregate entry} for one scenario. Returns SVG text or None."""
    ns = {key[1] for (_, key) in entries}
    wins = {key[2] for (_, key) in entries}
    if len(ns) >= 2:
        axis, xlabel = 1, "n"
    elif len(wins) >= 2:
        axis, xlabel = 2, "windows"
    else:
        return None
    by_label = {}
    for (app, key), e in entries.items():
        v = med(e, "ui_cpu_median")
        if v is not None:
            by_label.setdefault(app_label(app, key[3]), []).append((key[axis], v))
    if not by_label or len({x for pts in by_label.values() for x, _ in pts}) < 2:
        return None
    order = APP_ORDER
    labels = sorted(by_label, key=lambda l: (l.count("("), order.get(l.split(" ")[0], 9), l))
    xs = [x for pts in by_label.values() for x, _ in pts]
    log_x = min(xs) > 0 and max(xs) / min(xs) >= 100
    return svg_chart("%s: UI CPU per tick vs %s" % (scenario, xlabel), xlabel,
                     [(l, by_label[l]) for l in labels], log_x)


# ---------------------------------------------------------------- report

def read_meta(dirs):
    for d in dirs:
        p = Path(d) / "meta.json"
        if p.is_file():
            try:
                return json.loads(p.read_text())
            except ValueError:
                pass
    return {}


def find_traces(dirs):
    found = []
    for d in dirs:
        if Path(d).is_dir():
            found.extend(p for p in sorted(Path(d).rglob("*.trace"))
                         if not any(part.endswith(".trace") for part in p.relative_to(d).parts[:-1]))
    return found


def table(headers, rows, left=(0,)):
    align = [" --- " if i in left else " ---: " for i in range(len(headers))]
    out = ["| " + " | ".join(headers) + " |", "|" + "|".join(align) + "|"]
    out += ["| " + " | ".join(str(c) for c in r) + " |" for r in rows]
    return out


def _run_index(result):
    m = re.search(r"-r(\d+)\.json$", str(result.get("_path", "")))
    return m.group(1) if m else "?"


def invalid_reason(result):
    """Why a run does not count: its error, a note that explains it, or its thermal state."""
    if result.get("error"):
        return result["error"]
    for note in reversed(result.get("notes") or []):
        if "hidden for" in note or "invalid" in note:
            return note
    if result.get("thermal") not in (None, "nominal", "fair"):
        return "the Mac warmed to %s" % result["thermal"]
    return "marked invalid"


def build_report(paths, charts_rel="benchmarks"):
    """Returns (markdown, {scenario: svg text})."""
    paths = [Path(p) for p in paths]
    dirs = [p for p in paths if p.is_dir()]
    results = benchlib.load_results(paths)
    agg = benchlib.aggregate(results)
    meta = read_meta(dirs)
    good = [r for r in results if benchlib.is_valid(r)]
    first = next((r for r in good if (r.get("machine") or {}).get("model")), None)
    machine = (first or {}).get("machine", {})
    machines = sorted({benchlib.machine_id(r) for r in good if (r.get("machine") or {}).get("model")})
    max_runs = max([e["valid"] for e in agg.values()] + [0])
    durations = sorted({r.get("duration") for r in good if r.get("duration")})
    warmups = sorted({r.get("warmup") for r in good if r.get("warmup") is not None})

    has_im = any(a == IM for (a, _) in agg)
    md = ["# MetalGraphics vs SwiftUI%s benchmarks" % (" vs immediate-mode" if has_im else ""), ""]
    md.append("- **Machine:** %s, %s, %s, display %s Hz" % (
        machine.get("model", "unknown"), machine.get("cpu", "unknown CPU"), machine.get("os", "unknown OS"),
        machine.get("displayHz", "?")))
    if len(machines) > 1:
        md.append("- **Warning:** results come from several machines (%s); do not compare across them" % ", ".join(machines))
    commit = meta.get("commit", "unknown")
    md.append("- **Commit:** %s%s" % (commit[:12], " (dirty tree)" if meta.get("dirty") else ""))
    md.append("- **Date:** %s" % meta.get("date", "unknown"))
    loads = sorted(r["loadAverage"] for r in good if isinstance(r.get("loadAverage"), (int, float)))
    if loads:
        cores = os.cpu_count() or 0
        md.append("- **Other work on the Mac:** one-minute load average while measuring, median %.1f, max %.1f "
                  "(%d cores)%s" % (loads[len(loads) // 2], loads[-1], cores,
                                    "; above 2, other processes may have skewed these numbers" if loads[len(loads) // 2] > 2 else ""))
    md.append("- **Runs per point:** up to %d; duration %s s after %s s warm-up" % (
        max_runs, "/".join("%g" % d for d in durations) or DASH, "/".join("%g" % w for w in warmups) or DASH))
    md += ["", "## How to read this", "", HOW_TO_READ, ""]
    hz = machine.get("displayHz") or 0
    if hz and hz != 60:
        md += ["**Display at %s Hz.** MetalGraphics draws at most 60 frames a second (its display link is "
               "fixed at 60), while SwiftUI's animations and scrolling may draw up to %s, so a SwiftUI "
               "tick can hold more than one frame and its CPU figures include that extra work. Set the "
               "display to 60 Hz (System Settings > Displays > Refresh rate) for a like-for-like run." % (hz, hz), ""]
    shares = {}
    for r in good:
        share = (r.get("process") or {}).get("performanceCoreShare")
        if isinstance(share, (int, float)):
            shares.setdefault(r.get("app"), []).append(share)
    if shares:
        kept = ", ".join("%s %.0f %%" % (app, 100 * sorted(v)[len(v) // 2]) for app, v in sorted(shares.items()))
        md += ["**Cores.** A quiet run's app is in the background, and macOS often keeps it on the efficiency "
               "cores, where a frame takes several times longer than on the performance cores the app in front "
               "gets. Runs with under half their CPU time on performance cores are left out and run again "
               "(see Invalid runs). Median share on performance cores of the runs kept: %s." % kept, ""]

    scenarios = sorted({key[0] for (_, key) in agg})
    by_scenario = {s: {k: v for k, v in agg.items() if k[1][0] == s} for s in scenarios}

    # summary: one row per default config
    md += ["## Summary", "", "Default variants only; %s." % (
        "ratios are SwiftUI / MetalGraphics and Immediate / MetalGraphics UI CPU per tick" if has_im
        else "ratio is SwiftUI / MetalGraphics UI CPU per tick"), ""]
    rows = []
    defaults = sorted({key[:3] for (_, key) in agg if key[3] == ""}, key=lambda k: (k[0], k[1], k[2]))
    ws_star = False

    def total(e):
        nonlocal ws_star
        v = med(e, "total_cpu_percent")
        if v is None:
            return DASH
        star = e.get("ws_missing", 0) > 0
        ws_star = ws_star or star
        return "%.1f%s" % (v, "*" if star else "")

    def ratio_of(x, base):
        return "%.1f×" % (x / base) if base and x is not None else DASH

    for scen, n, w in defaults:
        mg = agg.get((MG, (scen, n, w, "")))
        sw = agg.get((SW, (scen, n, w, "")))
        im = agg.get((IM, (scen, n, w, "")))
        a, b, c = med(mg, "ui_cpu_median"), med(sw, "ui_cpu_median"), med(im, "ui_cpu_median")
        if has_im:
            rows.append([scen, n, w, fmt(a, 2), fmt(b, 2), fmt(c, 2), ratio_of(b, a), ratio_of(c, a),
                         total(mg), total(sw), total(im),
                         fmt(med(mg, "late_ticks_per_min"), 1), fmt(med(sw, "late_ticks_per_min"), 1),
                         fmt(med(im, "late_ticks_per_min"), 1)])
        else:
            rows.append([scen, n, w, fmt(a, 2), fmt(b, 2), ratio_of(b, a), total(mg), total(sw),
                         fmt(med(mg, "late_ticks_per_min"), 1), fmt(med(sw, "late_ticks_per_min"), 1)])
    if has_im:
        md += table(["scenario", "n", "windows", "MG UI CPU ms", "SwiftUI UI CPU ms", "Immediate UI CPU ms",
                     "SwiftUI / MG", "Immediate / MG", "MG total CPU %", "SwiftUI total CPU %",
                     "Immediate total CPU %", "MG late/min", "SwiftUI late/min", "Immediate late/min"], rows)
    else:
        md += table(["scenario", "n", "windows", "MG UI CPU ms", "SwiftUI UI CPU ms", "ratio", "MG total CPU %",
                     "SwiftUI total CPU %", "MG late/min", "SwiftUI late/min"], rows)
    md.append("")
    if ws_star:
        md += ["`*` WindowServer CPU was unavailable for these runs; the total is the app alone.", ""]

    charts = {}
    headers = ["n", "windows", "app", "UI CPU/tick median (ms)", "p95", "p99", "busy/tick median", "late/min",
               "app CPU %", "WindowServer CPU %", "total CPU %", "quiet CPU %", "footprint MB", "launch ms",
               "MG frame ms median", "MG frame p95"]
    for scen in scenarios:
        md += ["## %s — %s" % (scen, SCENARIO_TEXT.get(scen, "")), ""]
        entries = by_scenario[scen]
        svg = chart_for(scen, entries)
        if svg:
            charts[scen] = svg
            md += ["![](%s/%s.svg)" % (charts_rel, scen), ""]
        order = APP_ORDER
        keys = sorted(entries, key=lambda k: (k[1][1], k[1][2], order.get(k[0], 9), k[1][3] != "", k[1][3]))
        rows = []
        for app, key in keys:
            e = entries[(app, key)]
            if not e["valid"]:
                rows.append([key[1], key[2], app_label(app, key[3])] + ["no valid run (%d invalid)" % e["invalid"]]
                            + [DASH] * (len(headers) - 4))
                continue
            tot = fmt(med(e, "total_cpu_percent"), 1) + ("*" if e["ws_missing"] and "total_cpu_percent" in e else "")
            rows.append([key[1], key[2], app_label(app, key[3]), ui_cpu_cell(e),
                         fmt(med(e, "ui_cpu_p95"), 2), fmt(med(e, "ui_cpu_p99"), 2),
                         fmt(med(e, "ui_busy_median"), 2), fmt(med(e, "late_ticks_per_min"), 1),
                         fmt(med(e, "cpu_percent"), 1), fmt(med(e, "ws_cpu_percent"), 1), tot,
                         fmt(med(e, "quiet_cpu_percent"), 1), fmt(med(e, "footprint_mb"), 0),
                         fmt(med(e, "launch_ms"), 0), fmt(med(e, "frame_median"), 2), fmt(med(e, "frame_p95"), 2)])
        md += table(headers, rows, left=(2,))
        md.append("")

    md += ["## Not measured here", "",
           "GPU time per frame and hitches as presented on screen come from the optional `--trace` "
           "recordings (`run.py --trace metal|hitches|time`); open them in Instruments.", ""]
    traces = find_traces(dirs)
    if traces:
        md += ["Traces found:", ""] + ["- `%s`" % t for t in traces] + [""]
    else:
        md += ["No traces were found in the given results.", ""]

    bad = [r for r in results if not benchlib.is_valid(r)]
    md += ["## Invalid or errored runs", "",
           "Left out of every figure above; a point keeps the runs that were valid.", ""]
    if bad:
        for r in bad:
            md.append("- %s %s, run %s: %s" % (r.get("app"), benchlib.config_name(benchlib.config_key(r)),
                                              _run_index(r), invalid_reason(r)))
    else:
        md.append("None.")
    md.append("")
    return "\n".join(md), charts


def main(argv=None):
    ap = argparse.ArgumentParser(description="Merge benchmark result JSONs into a Markdown report with SVG charts.")
    ap.add_argument("paths", nargs="+", help="results directories (or JSON files)")
    ap.add_argument("--write", help="write the Markdown here (default: print to stdout)")
    ap.add_argument("--charts-dir", help="write the SVG charts here (default with --write: a `benchmarks` "
                                         "directory next to the Markdown file)")
    args = ap.parse_args(argv)
    charts_dir = args.charts_dir
    if charts_dir is None and args.write:
        charts_dir = str(Path(args.write).resolve().parent / "benchmarks")
    base = Path(args.write).resolve().parent if args.write else Path.cwd()
    rel = os.path.relpath(Path(charts_dir).resolve(), base) if charts_dir else "benchmarks"
    text, charts = build_report(args.paths, rel.replace(os.sep, "/"))
    if charts_dir:
        Path(charts_dir).mkdir(parents=True, exist_ok=True)
        for scen, svg in charts.items():
            (Path(charts_dir) / (scen + ".svg")).write_text(svg)
    if args.write:
        Path(args.write).parent.mkdir(parents=True, exist_ok=True)
        Path(args.write).write_text(text)
        print("wrote %s and %d chart(s)" % (args.write, len(charts)))
    else:
        print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
