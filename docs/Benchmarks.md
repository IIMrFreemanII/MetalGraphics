# MetalGraphics vs SwiftUI benchmarks

- **Machine:** Mac16,5, Apple M4 Max, Version 27.2.1 (Build 26B131), display 120 Hz
- **Commit:** 49d0e174cc97 (dirty tree)
- **Date:** 2026-12-08T12:59:00+00:00
- **Other work on the Mac:** one-minute load average while measuring, median 2.6, max 3.3 (16 cores); above 2, other processes may have skewed these numbers
- **Runs per point:** up to 3; duration 4 s after 2 s warm-up

## How to read this

**CPU per tick** is the CPU time the UI thread spends in one 60 Hz tick. SwiftUI's UI thread is the main thread; MetalGraphics runs every window on a thread of its own, and with several windows the table shows the busiest one. **Late ticks** are gaps between ticks over 25 ms (a hitch the thread caused), per minute, summed over UI threads. **WindowServer CPU** is what WindowServer used while measuring less what it used in the 2 s before the run with no benchmark app open: it serves the whole screen, so its raw figure is mostly other apps'. **Total CPU** is the app plus that, because SwiftUI renders through Core Animation's render server and its cost would otherwise be hidden; a `*` means WindowServer's number was unavailable and the total is the app alone. **MetalGraphics frame ms** are the library's own frame times and have no SwiftUI equivalent. **Quiet CPU** is the app's CPU once the driver has stopped (about 0 for an app that goes idle). Ratios are SwiftUI / MetalGraphics, so above 1 means MetalGraphics is cheaper. Every figure is the median over runs; the spread (min–max) is shown for UI CPU median.

**Display at 120 Hz.** MetalGraphics draws at most 60 frames a second (its display link is fixed at 60), while SwiftUI's animations and scrolling may draw up to 120, so a SwiftUI tick can hold more than one frame and its CPU figures include that extra work. Set the display to 60 Hz (System Settings > Displays > Refresh rate) for a like-for-like run.

## Summary

Default variants only; ratio is SwiftUI / MetalGraphics UI CPU per tick.

| scenario | n | windows | MG UI CPU ms | SwiftUI UI CPU ms | ratio | MG total CPU % | SwiftUI total CPU % | MG late/min | SwiftUI late/min |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| s1-static | 1000 | 1 | 0.00 | 0.00 | – | 1.1 | 3.2 | 0.0 | 0.0 |
| s2-redraw | 500 | 1 | 3.62 | 1.53 | 0.4× | 36.0 | 31.2 | 0.0 | 15.0 |
| s3-animations | 100 | 1 | 0.52 | 4.02 | 7.7× | 21.3 | 38.7 | 0.0 | 0.0 |
| s4-scroll | 10000 | 1 | 1.59 | 2.76 | 1.7× | 26.3 | 26.1 | 0.0 | 0.0 |
| s5-edits | 1000 | 1 | 1.31 | 2.45 | 1.9× | 10.5 | 15.4 | 0.0 | 0.0 |
| s6-fanout | 100 | 1 | 4.68 | 8.42 | 1.8× | 42.0 | 61.7 | 0.0 | 0.0 |
| s7-resize | 200 | 1 | 3.59 | 4.78 | 1.3× | 51.2 | 44.8 | 0.0 | 0.0 |
| s8-windows | 500 | 3 | 1.68 | 4.92 | 2.9× | 66.0 | 48.1 | 0.0 | 15.0 |
| s9-glass | 5 | 1 | 0.23 | 1.49 | 6.4× | 13.9 | 26.1 | 0.0 | 15.0 |

## s1-static — N rows of a swatch and two labels, then nothing changes (mount, first frame, idle)

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 1 | metalgraphics | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.3 | 0.8 | 1.1 | 0.3 | 72 | 357 | 0.00 | 0.00 |
| 1000 | 1 | swiftui | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.4 | 2.8 | 3.2 | 0.8 | 115 | 377 | – | – |

## s2-redraw — a dot and a bar animating forever over N rows of static labels

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 1 | metalgraphics | 3.62 (1.85–3.77) | 4.25 | 4.63 | 3.60 | 0.0 | 22.0 | 12.9 | 36.0 | 26.9 | 264 | 165 | 3.43 | 4.08 |
| 500 | 1 | swiftui | 1.53 (1.34–3.10) | 4.71 | 5.46 | 1.51 | 15.0 | 17.7 | 11.4 | 31.2 | 21.4 | 223 | 541 | – | – |

## s3-animations — N small squares, each animating its offset and colour

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 1 | metalgraphics | 0.52 (0.50–0.54) | 0.82 | 0.90 | 0.49 | 0.0 | 7.2 | 14.1 | 21.3 | 7.0 | 243 | 134 | 0.37 | 0.61 |
| 100 | 1 | swiftui | 4.02 (3.66–4.53) | 6.17 | 6.62 | 3.98 | 0.0 | 24.3 | 11.7 | 38.7 | 28.2 | 22 | 145 | – | – |

## s4-scroll — a long list scrolled at a fixed speed

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 10000 | 1 | metalgraphics | 1.59 (0.91–1.81) | 2.25 | 2.39 | 1.57 | 0.0 | 13.0 | 12.7 | 26.3 | 0.1 | 248 | 158 | 0.74 | 0.98 |
| 10000 | 1 | swiftui | 2.76 (2.62–3.35) | 5.50 | 6.12 | 2.72 | 0.0 | 20.6 | 7.5 | 26.1 | 1.4 | 30 | 161 | – | – |

## s5-edits — a keyed list; one row inserted, removed or moved per tick

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 1 | metalgraphics | 1.31 (1.28–1.34) | 2.52 | 2.91 | 1.29 | 0.0 | 10.5 | 0.0 | 10.5 | 0.0 | 234 | 141 | 0.95 | 1.37 |
| 1000 | 1 | swiftui | 2.45 (2.39–2.51) | 3.80 | 8.30 | 2.43 | 0.0 | 15.4 | 0.0 | 15.4 | 0.0 | 27 | 172 | – | – |

## s6-fanout — one model value written every tick, read by N views

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 1 | metalgraphics | 4.68 (4.49–4.88) | 5.13 | 5.44 | 4.67 | 0.0 | 29.2 | 12.8 | 42.0 | 0.1 | 243 | 167 | 4.57 | 5.02 |
| 100 | 1 | swiftui | 8.42 (8.27–8.58) | 8.80 | 8.94 | 8.41 | 0.0 | 50.9 | 10.8 | 61.7 | 0.8 | 30 | 176 | – | – |

## s7-resize — live window resize over a form of about N elements

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 200 | 1 | metalgraphics | 3.59 (3.16–3.88) | 4.40 | 5.03 | 3.63 | 0.0 | 34.6 | 12.7 | 51.2 | 0.0 | 278 | 152 | 3.24 | 4.01 |
| 200 | 1 | swiftui | 4.78 (4.62–4.95) | 6.25 | 7.08 | 4.97 | 0.0 | 30.1 | 14.7 | 44.8 | 0.0 | 40 | 202 | – | – |

## s8-windows — the s2 screen in several windows at once

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 3 | metalgraphics | 1.68 (1.67–1.70) | 5.78 | 6.06 | 1.66 | 0.0 | 57.9 | 8.2 | 66.0 | 37.6 | 415 | 171 | 1.60 | 6.14 |
| 500 | 3 | swiftui | 4.92 (1.84–5.06) | 8.11 | 8.53 | 4.91 | 15.0 | 38.7 | 11.7 | 48.1 | 41.2 | 572 | 1362 | – | – |

## s9-glass — N frosted-glass panels over moving stripes

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 5 | 1 | metalgraphics | 0.23 (0.22–0.25) | 0.47 | 0.67 | 0.20 | 0.0 | 6.0 | 8.0 | 13.9 | 6.4 | 244 | 149 | 0.14 | 0.34 |
| 5 | 1 | swiftui | 1.49 (1.16–3.46) | 4.55 | 4.92 | 1.45 | 15.0 | 14.1 | 12.0 | 26.1 | 17.1 | 26 | 152 | – | – |

## Not measured here

GPU time per frame and hitches as presented on screen come from the optional `--trace` recordings (`run.py --trace metal|hitches|time`); open them in Instruments.

No traces were found in the given results.

## Invalid or errored runs

Left out of every figure above; a point keeps the runs that were valid.

None.
