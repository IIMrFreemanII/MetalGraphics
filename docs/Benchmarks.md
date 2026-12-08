# MetalGraphics vs SwiftUI benchmarks

- **Machine:** Mac16,5, Apple M4 Max, Version 27.2.1 (Build 26B131), display 120 Hz
- **Commit:** 26268c46d02e (dirty tree)
- **Date:** 2026-12-08T14:28:27+00:00
- **Other work on the Mac:** one-minute load average while measuring, median 3.2, max 4.5 (16 cores); above 2, other processes may have skewed these numbers
- **Runs per point:** up to 3; duration 4 s after 2 s warm-up

## How to read this

**CPU per tick** is the CPU time the UI thread spends in one 60 Hz tick. SwiftUI's UI thread is the main thread; MetalGraphics runs every window on a thread of its own, and with several windows the table shows the busiest one. **Late ticks** are gaps between ticks over 25 ms (a hitch the thread caused), per minute, summed over UI threads. **WindowServer CPU** is what WindowServer used while measuring less what it used in the 2 s before the run with no benchmark app open: it serves the whole screen, so its raw figure is mostly other apps'. **Total CPU** is the app plus that, because SwiftUI renders through Core Animation's render server and its cost would otherwise be hidden; a `*` means WindowServer's number was unavailable and the total is the app alone. **MetalGraphics frame ms** are the library's own frame times and have no SwiftUI equivalent. **Quiet CPU** is the app's CPU once the driver has stopped (about 0 for an app that goes idle). Ratios are SwiftUI / MetalGraphics, so above 1 means MetalGraphics is cheaper. Every figure is the median over runs; the spread (min–max) is shown for UI CPU median.

**Display at 120 Hz.** MetalGraphics draws at most 60 frames a second (its display link is fixed at 60), while SwiftUI's animations and scrolling may draw up to 120, so a SwiftUI tick can hold more than one frame and its CPU figures include that extra work. Set the display to 60 Hz (System Settings > Displays > Refresh rate) for a like-for-like run.

**Cores.** A quiet run's app is in the background, and macOS often keeps it on the efficiency cores, where a frame takes several times longer than on the performance cores the app in front gets. Runs with under half their CPU time on performance cores are left out and run again (see Invalid runs). Median share on performance cores of the runs kept: metalgraphics 100 %, swiftui 100 %.

## Summary

Default variants only; ratio is SwiftUI / MetalGraphics UI CPU per tick.

| scenario | n | windows | MG UI CPU ms | SwiftUI UI CPU ms | ratio | MG total CPU % | SwiftUI total CPU % | MG late/min | SwiftUI late/min |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| s1-static | 1000 | 1 | 0.00 | 0.00 | – | 0.4 | 2.7 | 0.0 | 0.0 |
| s2-redraw | 500 | 1 | 0.41 | 0.60 | 1.4× | 9.1 | 17.5 | 0.0 | 15.0 |
| s3-animations | 100 | 1 | 0.12 | 1.89 | 15.8× | 8.7 | 29.5 | 0.0 | 0.0 |
| s4-scroll | 10000 | 1 | 0.30 | 1.27 | 4.2× | 9.9 | 22.3 | 0.0 | 0.0 |
| s5-edits | 1000 | 1 | 0.28 | 0.50 | 1.8× | 5.6 | 14.6 | 0.0 | 0.0 |
| s6-fanout | 100 | 1 | 2.06 | 8.27 | 4.0× | 15.4 | 58.8 | 0.0 | 0.0 |
| s7-resize | 200 | 1 | 3.49 | 3.59 | 1.0× | 43.0 | 22.2 | 0.0 | 0.0 |
| s8-windows | 500 | 3 | 0.41 | 2.37 | 5.8× | 16.3 | 33.7 | 0.0 | 15.0 |
| s9-glass | 5 | 1 | 0.14 | 0.62 | 4.5× | 12.4 | 19.0 | 0.0 | 15.0 |

## s1-static — N rows of a swatch and two labels, then nothing changes (mount, first frame, idle)

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 1 | metalgraphics | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.0 | 0.4 | 0.4 | 0.0 | 70 | 181 | 0.00 | 0.00 |
| 1000 | 1 | swiftui | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.0 | 2.6 | 2.7 | 0.0 | 115 | 379 | – | – |

## s2-redraw — a dot and a bar animating forever over N rows of static labels

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 1 | metalgraphics | 0.41 (0.36–0.44) | 0.48 | 0.50 | 0.40 | 0.0 | 4.0 | 4.7 | 9.1 | 3.7 | 262 | 154 | 0.36 | 0.41 |
| 500 | 1 | swiftui | 0.60 (0.35–0.87) | 0.94 | 3.09 | 0.58 | 15.0 | 4.7 | 13.9 | 17.5 | 5.3 | 224 | 597 | – | – |

## s3-animations — N small squares, each animating its offset and colour

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 1 | metalgraphics | 0.12 (0.12–0.20) | 0.24 | 0.24 | 0.11 | 0.0 | 2.7 | 5.6 | 8.7 | 2.9 | 242 | 152 | 0.08 | 0.14 |
| 100 | 1 | swiftui | 1.89 (1.56–2.95) | 2.11 | 2.25 | 1.87 | 0.0 | 11.5 | 15.4 | 29.5 | 9.7 | 22 | 146 | – | – |

## s4-scroll — a long list scrolled at a fixed speed

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 10000 | 1 | metalgraphics | 0.30 (0.29–0.44) | 0.54 | 0.57 | 0.29 | 0.0 | 4.1 | 5.9 | 9.9 | 0.0 | 249 | 146 | 0.18 | 0.25 |
| 10000 | 1 | swiftui | 1.27 (0.86–1.69) | 1.63 | 1.87 | 1.26 | 0.0 | 7.8 | 13.7 | 22.3 | 0.0 | 30 | 175 | – | – |

## s5-edits — a keyed list; one row inserted, removed or moved per tick

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 1 | metalgraphics | 0.28 (0.27–0.34) | 0.51 | 0.63 | 0.26 | 0.0 | 2.3 | 3.0 | 5.6 | 0.0 | 224 | 130 | 0.21 | 0.28 |
| 1000 | 1 | swiftui | 0.50 (0.42–0.53) | 0.87 | 2.37 | 0.48 | 0.0 | 3.7 | 11.5 | 14.6 | 0.0 | 27 | 162 | – | – |

## s6-fanout — one model value written every tick, read by N views

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 1 | metalgraphics | 2.06 (2.05–2.08) | 2.25 | 2.38 | 2.05 | 0.0 | 13.8 | 1.7 | 15.4 | 0.0 | 243 | 128 | 2.00 | 2.16 |
| 100 | 1 | swiftui | 8.27 (7.39–8.32) | 8.51 | 8.65 | 8.27 | 0.0 | 49.6 | 14.1 | 58.8 | 0.0 | 30 | 177 | – | – |

## s7-resize — live window resize over a form of about N elements

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 200 | 1 | metalgraphics | 3.49 (2.10–3.69) | 4.25 | 4.87 | 3.55 | 0.0 | 35.4 | 10.2 | 43.0 | 0.0 | 240 | 141 | 3.14 | 3.85 |
| 200 | 1 | swiftui | 3.59 (3.58–3.60) | 4.92 | 5.35 | 3.77 | 0.0 | 22.2 | 0.0 | 22.2 | 0.0 | 40 | 201 | – | – |

## s8-windows — the s2 screen in several windows at once

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 3 | metalgraphics | 0.41 (0.38–0.43) | 0.47 | 0.50 | 0.40 | 0.0 | 10.7 | 5.6 | 16.3 | 10.1 | 405 | 154 | 0.37 | 0.42 |
| 500 | 3 | swiftui | 2.37 (2.15–2.77) | 7.73 | 8.31 | 2.34 | 15.0 | 25.6 | 8.1 | 33.7 | 29.9 | 572 | 1447 | – | – |

## s9-glass — N frosted-glass panels over moving stripes

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 5 | 1 | metalgraphics | 0.14 (0.14–0.14) | 0.66 | 0.79 | 0.13 | 0.0 | 3.0 | 9.4 | 12.4 | 1.9 | 244 | 138 | 0.09 | 0.45 |
| 5 | 1 | swiftui | 0.62 (0.62–0.62) | 0.70 | 0.79 | 0.60 | 15.0 | 3.8 | 15.2 | 19.0 | 3.8 | 26 | 157 | – | – |

## Not measured here

GPU time per frame and hitches as presented on screen come from the optional `--trace` recordings (`run.py --trace metal|hitches|time`); open them in Instruments.

No traces were found in the given results.

## Invalid or errored runs

Left out of every figure above; a point keeps the runs that were valid.

None.
