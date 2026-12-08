# MetalGraphics vs SwiftUI vs immediate-mode benchmarks

- **Machine:** Mac16,5, Apple M4 Max, Version 27.2.1 (Build 26B131), display 120 Hz
- **Commit:** da9d384efa8e (dirty tree)
- **Date:** 2026-12-08T14:45:31+00:00
- **Other work on the Mac:** one-minute load average while measuring, median 3.7, max 5.7 (16 cores); above 2, other processes may have skewed these numbers
- **Runs per point:** up to 3; duration 4 s after 2 s warm-up

## How to read this

**CPU per tick** is the CPU time the UI thread spends in one 60 Hz tick. SwiftUI's UI thread is the main thread; MetalGraphics runs every window on a thread of its own, and with several windows the table shows the busiest one. **Late ticks** are gaps between ticks over 25 ms (a hitch the thread caused), per minute, summed over UI threads. **WindowServer CPU** is what WindowServer used while measuring less what it used in the 2 s before the run with no benchmark app open: it serves the whole screen, so its raw figure is mostly other apps'. **Total CPU** is the app plus that, because SwiftUI renders through Core Animation's render server and its cost would otherwise be hidden; a `*` means WindowServer's number was unavailable and the total is the app alone. **MetalGraphics frame ms** are the library's own frame times and have no SwiftUI equivalent. **Quiet CPU** is the app's CPU once the driver has stopped (about 0 for an app that goes idle). Ratios are SwiftUI / MetalGraphics, so above 1 means MetalGraphics is cheaper; with the immediate-mode app in the run, a second ratio is Immediate / MetalGraphics, above 1 meaning the immediate UI is the more expensive one. Every figure is the median over runs; the spread (min–max) is shown for UI CPU median.

**Display at 120 Hz.** MetalGraphics draws at most 60 frames a second (its display link is fixed at 60), while SwiftUI's animations and scrolling may draw up to 120, so a SwiftUI tick can hold more than one frame and its CPU figures include that extra work. Set the display to 60 Hz (System Settings > Displays > Refresh rate) for a like-for-like run.

## Summary

Default variants only; ratios are SwiftUI / MetalGraphics and Immediate / MetalGraphics UI CPU per tick.

| scenario | n | windows | MG UI CPU ms | SwiftUI UI CPU ms | Immediate UI CPU ms | SwiftUI / MG | Immediate / MG | MG total CPU % | SwiftUI total CPU % | Immediate total CPU % | MG late/min | SwiftUI late/min | Immediate late/min |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| s1-static | 1000 | 1 | 0.00 | 0.00 | 0.00 | – | – | 3.2 | 3.4 | 4.7 | 0.0 | 0.0 | 0.0 |
| s2-redraw | 500 | 1 | 2.20 | 2.21 | 3.11 | 1.0× | 1.4× | 15.7 | 21.1 | 23.2 | 0.0 | 15.0 | 0.0 |
| s3-animations | 100 | 1 | 0.59 | 4.21 | 0.54 | 7.1× | 0.9× | 7.1 | 25.3 | 21.3 | 0.0 | 15.0 | 0.0 |
| s4-scroll | 10000 | 1 | 2.05 | 2.89 | 0.64 | 1.4× | 0.3× | 27.5 | 24.4 | 17.4 | 0.0 | 0.0 | 0.0 |
| s5-edits | 1000 | 1 | 1.14 | 1.98 | 0.54 | 1.7× | 0.5× | 14.0 | 34.8 | 6.8 | 0.0 | 0.0 | 0.0 |
| s6-fanout | 100 | 1 | 3.28 | 8.14 | 4.15 | 2.5× | 1.3× | 38.5 | 56.2 | 30.3 | 0.0 | 0.0 | 0.0 |
| s7-resize | 200 | 1 | 3.51 | 4.65 | 1.09 | 1.3× | 0.3× | 43.1 | 31.4 | 31.0 | 0.0 | 0.0 | 0.0 |
| s8-windows | 500 | 3 | 1.52 | 4.35 | 2.35 | 2.9× | 1.6× | 71.5 | 38.5 | 66.8 | 0.0 | 15.0 | 0.0 |
| s9-glass | 5 | 1 | 0.68 | 2.80 | 0.68 | 4.2× | 1.0× | 29.8 | 25.8 | 29.6 | 0.0 | 7.5 | 0.0 |

## s1-static — N rows of a swatch and two labels, then nothing changes (mount, first frame, idle)

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 1 | metalgraphics | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.0 | 3.1 | 3.2 | 0.0 | 69 | 326 | 0.00 | 0.00 |
| 1000 | 1 | swiftui | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.0 | 3.4 | 3.4 | 0.0 | 116 | 499 | – | – |
| 1000 | 1 | immediate | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.0 | 4.7 | 4.7 | 0.0 | 57 | 155 | – | – |

## s2-redraw — a dot and a bar animating forever over N rows of static labels

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 1 | metalgraphics | 2.20 (0.43–2.29) | 2.63 | 3.02 | 2.17 | 0.0 | 14.4 | 8.1 | 15.7 | 18.4 | 262 | 157 | 2.04 | 2.51 |
| 500 | 1 | swiftui | 2.21 (0.72–3.47) | 4.82 | 5.59 | 2.13 | 15.0 | 18.2 | 4.6 | 21.1 | 23.0 | 223 | 580 | – | – |
| 500 | 1 | immediate | 3.11 (1.09–3.72) | 3.95 | 4.36 | 3.10 | 0.0 | 20.1 | 3.1 | 23.2 | 23.5 | 249 | 154 | – | – |

## s3-animations — N small squares, each animating its offset and colour

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 1 | metalgraphics | 0.59 (0.16–0.65) | 0.75 | 0.79 | 0.56 | 0.0 | 6.9 | 1.7 | 7.1 | 8.2 | 242 | 129 | 0.41 | 0.55 |
| 100 | 1 | swiftui | 4.21 (1.72–6.25) | 6.45 | 7.07 | 4.18 | 15.0 | 24.0 | 3.9 | 25.3 | 31.5 | 22 | 136 | – | – |
| 100 | 1 | immediate | 0.54 (0.17–0.56) | 0.71 | 0.76 | 0.51 | 0.0 | 7.8 | 18.5 | 21.3 | 5.1 | 242 | 134 | – | – |

## s4-scroll — a long list scrolled at a fixed speed

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 10000 | 1 | metalgraphics | 2.05 (0.39–2.24) | 2.53 | 2.62 | 2.05 | 0.0 | 17.9 | 12.6 | 27.5 | 0.0 | 249 | 141 | 0.94 | 1.21 |
| 10000 | 1 | swiftui | 2.89 (1.40–5.02) | 6.25 | 6.77 | 2.87 | 0.0 | 21.0 | 3.3 | 24.4 | 0.0 | 30 | 168 | – | – |
| 10000 | 1 | immediate | 0.64 (0.23–1.14) | 1.20 | 1.39 | 0.61 | 0.0 | 8.5 | 12.6 | 17.4 | 0.0 | 246 | 137 | – | – |

## s5-edits — a keyed list; one row inserted, removed or moved per tick

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 1 | metalgraphics | 1.14 (0.37–1.37) | 2.30 | 2.60 | 1.12 | 0.0 | 8.7 | 5.4 | 14.0 | 0.0 | 233 | 142 | 0.69 | 1.37 |
| 1000 | 1 | swiftui | 1.98 (1.03–2.94) | 3.71 | 7.61 | 1.97 | 0.0 | 14.4 | 20.5 | 34.8 | 0.0 | 27 | 168 | – | – |
| 1000 | 1 | immediate | 0.54 (0.33–0.55) | 0.87 | 1.22 | 0.50 | 0.0 | 4.7 | 2.1 | 6.8 | 0.0 | 223 | 140 | – | – |

## s6-fanout — one model value written every tick, read by N views

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 1 | metalgraphics | 3.28 (3.22–3.35) | 4.09 | 4.53 | 3.27 | 0.0 | 21.6 | 16.9 | 38.5 | 0.0 | 240 | 136 | 3.16 | 3.97 |
| 100 | 1 | swiftui | 8.14 (7.94–8.35) | 8.65 | 8.89 | 8.14 | 0.0 | 49.4 | 6.8 | 56.2 | 0.5 | 30 | 188 | – | – |
| 100 | 1 | immediate | 4.15 (3.49–4.19) | 4.76 | 5.03 | 4.14 | 0.0 | 26.2 | 2.5 | 30.3 | 0.0 | 254 | 127 | – | – |

## s7-resize — live window resize over a form of about N elements

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 200 | 1 | metalgraphics | 3.51 (2.99–3.85) | 4.68 | 5.15 | 3.58 | 0.0 | 36.5 | 4.7 | 43.1 | 0.0 | 253 | 158 | 3.16 | 4.24 |
| 200 | 1 | swiftui | 4.65 (4.43–4.87) | 6.22 | 7.08 | 4.83 | 0.0 | 28.9 | 2.5 | 31.4 | 0.0 | 41 | 207 | – | – |
| 200 | 1 | immediate | 1.09 (0.80–2.05) | 3.63 | 4.36 | 1.11 | 0.0 | 26.8 | 4.2 | 31.0 | 0.0 | 243 | 134 | – | – |

## s8-windows — the s2 screen in several windows at once

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 3 | metalgraphics | 1.52 (0.66–2.91) | 3.07 | 3.17 | 1.70 | 0.0 | 38.3 | 15.2 | 71.5 | 37.0 | 405 | 159 | 1.58 | 3.08 |
| 500 | 3 | swiftui | 4.35 (3.39–5.31) | 7.52 | 8.33 | 4.36 | 15.0 | 31.2 | 7.3 | 38.5 | 37.2 | 571 | 1387 | – | – |
| 500 | 3 | immediate | 2.35 (2.16–3.56) | 4.36 | 4.67 | 2.35 | 0.0 | 60.3 | 11.3 | 66.8 | 65.8 | 368 | 148 | – | – |

## s9-glass — N frosted-glass panels over moving stripes

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 5 | 1 | metalgraphics | 0.68 (0.57–0.70) | 0.79 | 0.89 | 0.66 | 0.0 | 9.4 | 19.3 | 29.8 | 7.8 | 244 | 136 | 0.49 | 0.65 |
| 5 | 1 | swiftui | 2.80 (1.90–3.70) | 4.44 | 4.95 | 2.78 | 7.5 | 17.7 | 8.1 | 25.8 | 17.4 | 26 | 169 | – | – |
| 5 | 1 | immediate | 0.68 (0.40–0.71) | 0.79 | 0.83 | 0.66 | 0.0 | 10.5 | 19.1 | 29.6 | 10.0 | 244 | 137 | – | – |

## Not measured here

GPU time per frame and hitches as presented on screen come from the optional `--trace` recordings (`run.py --trace metal|hitches|time`); open them in Instruments.

No traces were found in the given results.

## Invalid or errored runs

Left out of every figure above; a point keeps the runs that were valid.

- swiftui s5-edits-n1000-w1, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s8-windows-n500-w3, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s9-glass-n5-w1, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
