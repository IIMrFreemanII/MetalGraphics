# MetalGraphics vs SwiftUI benchmarks

- **Machine:** Mac16,5, Apple M4 Max, Version 27.2.1 (Build 26B131), display 120 Hz
- **Commit:** 459c4af69052 (dirty tree)
- **Date:** 2026-12-07T23:32:29+00:00
- **Other work on the Mac:** one-minute load average while measuring, median 2.7, max 6.4 (16 cores); above 2, other processes may have skewed these numbers
- **Runs per point:** up to 3; duration 4 s after 2 s warm-up

## How to read this

**CPU per tick** is the CPU time the UI thread spends in one 60 Hz tick. SwiftUI's UI thread is the main thread; MetalGraphics runs every window on a thread of its own, and with several windows the table shows the busiest one. **Late ticks** are gaps between ticks over 25 ms (a hitch the thread caused), per minute, summed over UI threads. **WindowServer CPU** is what WindowServer used while measuring less what it used in the 2 s before the run with no benchmark app open: it serves the whole screen, so its raw figure is mostly other apps'. **Total CPU** is the app plus that, because SwiftUI renders through Core Animation's render server and its cost would otherwise be hidden; a `*` means WindowServer's number was unavailable and the total is the app alone. **MetalGraphics frame ms** are the library's own frame times and have no SwiftUI equivalent. **Quiet CPU** is the app's CPU once the driver has stopped (about 0 for an app that goes idle). Ratios are SwiftUI / MetalGraphics, so above 1 means MetalGraphics is cheaper. Every figure is the median over runs; the spread (min–max) is shown for UI CPU median.

**Display at 120 Hz.** MetalGraphics draws at most 60 frames a second (its display link is fixed at 60), while SwiftUI's animations and scrolling may draw up to 120, so a SwiftUI tick can hold more than one frame and its CPU figures include that extra work. Set the display to 60 Hz (System Settings > Displays > Refresh rate) for a like-for-like run.

## Summary

Default variants only; ratio is SwiftUI / MetalGraphics UI CPU per tick.

| scenario | n | windows | MG UI CPU ms | SwiftUI UI CPU ms | ratio | MG total CPU % | SwiftUI total CPU % | MG late/min | SwiftUI late/min |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| s1-static | 100 | 1 | 0.00 | 0.00 | – | 0.1 | 0.8 | 0.0 | 0.0 |
| s1-static | 1000 | 1 | 0.00 | 0.00 | – | 2.4 | 0.1 | 0.0 | 0.0 |
| s1-static | 10000 | 1 | 0.00 | 0.00 | – | 0.3 | 0.8 | 0.0 | 0.0 |
| s2-redraw | 0 | 1 | 0.80 | 0.91 | 1.1× | 20.0 | 14.6 | 0.0 | 15.0 |
| s2-redraw | 100 | 1 | 3.07 | 1.59 | 0.5× | 31.7 | 19.8 | 0.0 | 15.0 |
| s2-redraw | 500 | 1 | 6.26 | 3.35 | 0.5× | 44.6 | 33.9 | 0.0 | 15.0 |
| s3-animations | 10 | 1 | 0.41 | 1.76 | 4.3× | 13.9 | 19.6 | 0.0 | 15.0 |
| s3-animations | 100 | 1 | 0.65 | 5.86 | 9.1× | 15.2 | 46.1 | 0.0 | 0.0 |
| s3-animations | 1000 | 1 | 3.30 | 14.54 | 4.4× | 35.6 | 99.0 | 0.0 | 0.0 |
| s4-scroll | 1000 | 1 | 5.96 | 4.72 | 0.8× | 43.8 | 30.3 | 0.0 | 0.0 |
| s4-scroll | 10000 | 1 | 6.43 | 4.91 | 0.8× | 46.8 | 30.2 | 0.0 | 0.0 |
| s4-scroll | 100000 | 1 | 12.46 | 4.99 | 0.4× | 70.6 | 36.7 | 0.0 | 0.0 |
| s5-edits | 1000 | 1 | 5.21 | 2.52 | 0.5× | 33.3 | 24.7 | 0.0 | 0.0 |
| s6-fanout | 10 | 1 | 1.86 | 4.18 | 2.2× | 23.8 | 28.3 | 0.0 | 0.0 |
| s6-fanout | 100 | 1 | 4.70 | 8.61 | 1.8× | 40.7 | 61.4 | 0.0 | 0.0 |
| s6-fanout | 1000 | 1 | 19.91 | 71.48 | 3.6× | 94.5 | 106.1 | 465.0 | 885.0 |
| s7-resize | 200 | 1 | 60.68 | 4.88 | 0.1× | 111.8 | 36.4 | 945.0 | 0.0 |
| s8-windows | 500 | 1 | 6.22 | 3.57 | 0.6× | 44.7 | 44.5 | 0.0 | 15.0 |
| s8-windows | 500 | 3 | 6.48 | 5.18 | 0.8× | 131.3 | 56.2 | 0.0 | 0.0 |
| s8-windows | 500 | 6 | 6.28 | 6.10 | 1.0× | 235.5 | 68.4 | 0.0 | 0.0 |
| s9-glass | 1 | 1 | 0.55 | 2.95 | 5.4× | 31.6 | 39.9 | 0.0 | 15.0 |
| s9-glass | 5 | 1 | 0.43 | 3.81 | 8.8× | 14.7 | 34.6 | 0.0 | 0.0 |
| s9-glass | 20 | 1 | 0.69 | 4.63 | 6.7× | 32.4 | 37.1 | 0.0 | 15.0 |

## s1-static — N rows of a swatch and two labels, then nothing changes (mount, first frame, idle)

![](benchmarks/s1-static.svg)

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 1 | metalgraphics | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.1 | 0.0 | 0.1 | 0.1 | 99 | 144 | 0.00 | 0.00 |
| 100 | 1 | swiftui | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.1 | 0.7 | 0.8 | 0.1 | 34 | 166 | – | – |
| 1000 | 1 | metalgraphics | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.0 | 2.3 | 2.4 | 0.1 | 112 | 211 | 0.00 | 0.00 |
| 1000 | 1 | swiftui | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.1 | 0.0 | 0.1 | 0.1 | 115 | 363 | – | – |
| 10000 | 1 | metalgraphics | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.1 | 0.2 | 0.3 | 0.4 | 265 | 869 | 0.00 | 0.00 |
| 10000 | 1 | metalgraphics (lazy) | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.4 | 0.4 | 0.8 | 0.1 | 99 | 132 | 0.00 | 0.00 |
| 10000 | 1 | swiftui | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.2 | 0.6 | 0.8 | 0.0 | 960 | 2399 | – | – |
| 10000 | 1 | swiftui (lazy) | 0.00 | 0.00 | 0.00 | 0.00 | 0.0 | 0.1 | 0.3 | 0.5 | 0.1 | 27 | 158 | – | – |

## s2-redraw — a dot and a bar animating forever over N rows of static labels

![](benchmarks/s2-redraw.svg)

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 1 | metalgraphics | 0.80 (0.69–0.84) | 1.02 | 1.12 | 0.78 | 0.0 | 10.0 | 10.1 | 20.0 | 7.8 | 288 | 144 | 0.63 | 0.87 |
| 0 | 1 | metalgraphics (full) | 0.67 (0.65–0.69) | 0.97 | 1.08 | 0.65 | 0.0 | 8.7 | 2.0 | 10.6 | 8.3 | 288 | 146 | 0.52 | 0.79 |
| 0 | 1 | swiftui | 0.91 (0.48–1.33) | 1.84 | 2.50 | 0.88 | 15.0 | 6.7 | 7.8 | 14.6 | 8.5 | 24 | 172 | – | – |
| 0 | 1 | swiftui (tuned) | 1.29 (1.22–1.36) | 2.36 | 2.65 | 1.24 | 15.0 | 8.9 | 4.3 | 13.2 | 6.9 | 24 | 159 | – | – |
| 100 | 1 | metalgraphics | 3.07 (1.69–4.45) | 4.68 | 5.25 | 3.06 | 0.0 | 22.3 | 9.3 | 31.7 | 24.1 | 292 | 161 | 2.98 | 4.55 |
| 100 | 1 | metalgraphics (full) | 4.48 (1.94–4.64) | 5.19 | 5.62 | 4.57 | 0.0 | 31.2 | 8.4 | 39.6 | 28.7 | 292 | 159 | 4.43 | 5.23 |
| 100 | 1 | swiftui | 1.59 (1.53–1.66) | 3.02 | 3.54 | 1.53 | 15.0 | 11.8 | 8.0 | 19.8 | 8.7 | 65 | 238 | – | – |
| 100 | 1 | swiftui (tuned) | 1.12 (0.75–1.49) | 2.51 | 2.96 | 1.08 | 7.5 | 8.7 | 6.0 | 14.7 | 7.8 | 76 | 235 | – | – |
| 500 | 1 | metalgraphics | 6.26 (6.24–6.29) | 6.56 | 6.81 | 6.24 | 0.0 | 38.8 | 5.7 | 44.6 | 39.2 | 305 | 180 | 6.19 | 6.47 |
| 500 | 1 | metalgraphics (full) | 5.89 (5.50–6.28) | 6.48 | 6.57 | 5.87 | 0.0 | 38.1 | 5.5 | 43.6 | 39.6 | 305 | 198 | 5.82 | 6.42 |
| 500 | 1 | swiftui | 3.35 (3.00–3.37) | 5.21 | 5.98 | 3.26 | 15.0 | 26.8 | 7.6 | 33.9 | 27.6 | 223 | 565 | – | – |
| 500 | 1 | swiftui (tuned) | 2.69 (2.66–2.82) | 5.16 | 5.75 | 2.62 | 15.0 | 19.1 | 8.4 | 27.5 | 18.4 | 190 | 494 | – | – |

## s3-animations — N small squares, each animating its offset and colour

![](benchmarks/s3-animations.svg)

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 10 | 1 | metalgraphics | 0.41 (0.38–0.45) | 0.60 | 0.66 | 0.37 | 0.0 | 6.9 | 6.5 | 13.9 | 6.5 | 288 | 138 | 0.26 | 0.40 |
| 10 | 1 | swiftui | 1.76 (0.67–1.91) | 2.65 | 3.06 | 1.72 | 15.0 | 11.4 | 8.2 | 19.6 | 9.5 | 20 | 144 | – | – |
| 10 | 1 | swiftui (tuned) | 2.20 (2.19–2.20) | 3.28 | 3.59 | 2.31 | 7.5 | 17.0 | 12.0 | 28.9 | 16.6 | 295 | 150 | – | – |
| 100 | 1 | metalgraphics | 0.65 (0.48–0.66) | 0.88 | 0.95 | 0.62 | 0.0 | 8.5 | 6.6 | 15.2 | 8.9 | 288 | 157 | 0.50 | 0.69 |
| 100 | 1 | swiftui | 5.86 (5.83–5.89) | 7.29 | 8.03 | 5.84 | 0.0 | 35.3 | 10.8 | 46.1 | 34.9 | 22 | 143 | – | – |
| 100 | 1 | swiftui (tuned) | 5.16 (5.07–5.25) | 6.27 | 6.73 | 5.15 | 7.5 | 32.2 | 10.9 | 43.1 | 32.1 | 298 | 172 | – | – |
| 1000 | 1 | metalgraphics | 3.30 (3.22–3.38) | 3.92 | 4.09 | 3.29 | 0.0 | 23.9 | 11.8 | 35.6 | 21.9 | 290 | 139 | 3.17 | 3.76 |
| 1000 | 1 | swiftui | 14.54 (14.49–14.59) | 15.06 | 15.52 | 14.51 | 0.0 | 87.5 | 11.5 | 99.0 | 87.7 | 39 | 179 | – | – |
| 1000 | 1 | swiftui (tuned) | 8.67 (8.64–8.69) | 9.04 | 9.37 | 8.65 | 0.0 | 53.0 | 11.1 | 64.0 | 53.1 | 329 | 176 | – | – |

## s4-scroll — a long list scrolled at a fixed speed

![](benchmarks/s4-scroll.svg)

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 1 | metalgraphics | 5.96 (5.94–5.98) | 6.48 | 6.64 | 5.94 | 0.0 | 34.5 | 9.2 | 43.8 | 3.5 | 292 | 139 | 5.63 | 6.10 |
| 1000 | 1 | swiftui | 4.72 (4.66–4.78) | 6.20 | 6.71 | 4.70 | 0.0 | 27.5 | 2.8 | 30.3 | 0.6 | 29 | 167 | – | – |
| 1000 | 1 | swiftui (list) | 4.76 (3.71–4.98) | 6.41 | 7.00 | 4.74 | 0.0 | 26.6 | 3.5 | 30.2 | 0.1 | 29 | 177 | – | – |
| 10000 | 1 | metalgraphics | 6.43 (6.37–6.49) | 6.97 | 7.12 | 6.42 | 0.0 | 37.1 | 9.8 | 46.8 | 2.5 | 292 | 154 | 6.12 | 6.64 |
| 10000 | 1 | swiftui | 4.91 (4.82–4.99) | 6.30 | 6.68 | 4.90 | 0.0 | 28.8 | 1.5 | 30.2 | 0.6 | 30 | 161 | – | – |
| 10000 | 1 | swiftui (list) | 4.37 (3.85–4.90) | 6.16 | 6.87 | 4.36 | 0.0 | 25.7 | 10.8 | 36.5 | 0.1 | 30 | 160 | – | – |
| 100000 | 1 | metalgraphics | 12.46 (12.44–12.48) | 13.65 | 14.25 | 12.44 | 0.0 | 70.3 | 0.3 | 70.6 | 2.6 | 303 | 168 | 12.20 | 13.35 |
| 100000 | 1 | swiftui | 4.99 (3.84–5.40) | 6.22 | 6.76 | 5.01 | 0.0 | 28.1 | 11.4 | 36.7 | 0.6 | 40 | 183 | – | – |
| 100000 | 1 | swiftui (list) | 5.18 (5.16–5.20) | 6.32 | 7.58 | 5.18 | 0.0 | 28.8 | 9.1 | 37.8 | 0.3 | 50 | 182 | – | – |

## s5-edits — a keyed list; one row inserted, removed or moved per tick

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1000 | 1 | metalgraphics | 5.21 (5.15–5.26) | 5.88 | 6.18 | 5.18 | 0.0 | 31.8 | 1.5 | 33.3 | 0.1 | 279 | 150 | 5.01 | 5.65 |
| 1000 | 1 | swiftui | 2.52 (1.54–2.76) | 4.01 | 8.98 | 2.49 | 0.0 | 16.2 | 10.9 | 24.7 | 0.1 | 27 | 171 | – | – |

## s6-fanout — one model value written every tick, read by N views

![](benchmarks/s6-fanout.svg)

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 10 | 1 | metalgraphics | 1.86 (1.84–1.88) | 2.30 | 2.40 | 1.83 | 0.0 | 15.4 | 8.4 | 23.8 | 0.5 | 288 | 129 | 1.69 | 2.05 |
| 10 | 1 | swiftui | 4.18 (2.81–4.45) | 5.14 | 5.50 | 4.19 | 0.0 | 24.2 | 10.4 | 28.3 | 0.1 | 24 | 156 | – | – |
| 100 | 1 | metalgraphics | 4.70 (4.60–4.80) | 5.19 | 5.31 | 4.68 | 0.0 | 29.8 | 10.8 | 40.7 | 0.1 | 288 | 149 | 4.59 | 5.08 |
| 100 | 1 | swiftui | 8.61 (8.56–8.66) | 8.95 | 9.13 | 8.60 | 0.0 | 51.6 | 9.8 | 61.4 | 0.1 | 30 | 171 | – | – |
| 1000 | 1 | metalgraphics | 19.91 (19.43–20.39) | 20.63 | 21.13 | 19.91 | 465.0 | 91.3 | 3.2 | 94.5 | 0.1 | 283 | 171 | 19.79 | 20.50 |
| 1000 | 1 | swiftui | 71.48 (71.11–71.86) | 73.24 | 75.06 | 71.49 | 885.0 | 100.0 | 6.1 | 106.1 | 0.1 | 96 | 372 | – | – |

## s7-resize — live window resize over a form of about N elements

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 200 | 1 | metalgraphics | 60.68 (60.37–61.00) | 78.90 | 88.00 | 60.85 | 945.0 | 105.1 | 6.7 | 111.8 | 0.1 | 294 | 212 | 60.50 | 80.65 |
| 200 | 1 | swiftui | 4.88 (4.67–5.09) | 6.57 | 7.31 | 5.08 | 0.0 | 30.4 | 6.1 | 36.4 | 0.1 | 41 | 216 | – | – |

## s8-windows — the s2 screen in several windows at once

![](benchmarks/s8-windows.svg)

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 1 | metalgraphics | 6.22 (6.12–6.31) | 6.51 | 6.61 | 6.20 | 0.0 | 39.0 | 5.6 | 44.7 | 39.0 | 305 | 185 | 6.15 | 6.43 |
| 500 | 1 | swiftui | 3.57 | 6.27 | 6.90 | 3.48 | 15.0 | 31.4 | 13.1 | 44.5 | 31.5 | 222 | 547 | – | – |
| 500 | 3 | metalgraphics | 6.48 (6.46–6.50) | 6.85 | 7.06 | 6.47 | 0.0 | 120.3 | 10.9 | 131.3 | 119.7 | 478 | 206 | 6.38 | 6.74 |
| 500 | 3 | swiftui | 5.18 | 8.17 | 8.80 | 5.18 | 0.0 | 41.5 | 14.6 | 56.2 | 44.4 | 571 | 1303 | – | – |
| 500 | 6 | metalgraphics | 6.28 (5.78–6.78) | 7.21 | 7.40 | 6.29 | 0.0 | 235.4 | 0.1 | 235.5 | 237.0 | 739 | 251 | 6.20 | 7.11 |
| 500 | 6 | swiftui | 6.10 | 9.48 | 10.94 | 6.08 | 0.0 | 42.1 | 26.2 | 68.4 | 41.9 | 1162 | 2473 | – | – |

## s9-glass — N frosted-glass panels over moving stripes

![](benchmarks/s9-glass.svg)

| n | windows | app | UI CPU/tick median (ms) | p95 | p99 | busy/tick median | late/min | app CPU % | WindowServer CPU % | total CPU % | quiet CPU % | footprint MB | launch ms | MG frame ms median | MG frame p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1 | metalgraphics | 0.55 (0.49–0.61) | 0.72 | 0.80 | 0.52 | 0.0 | 9.4 | 22.3 | 31.6 | 8.2 | 290 | 136 | 0.39 | 0.61 |
| 1 | 1 | swiftui | 2.95 (2.25–3.64) | 4.27 | 4.70 | 2.90 | 15.0 | 18.0 | 21.9 | 39.9 | 19.3 | 25 | 146 | – | – |
| 1 | 1 | swiftui (material) | 2.79 (2.57–3.63) | 4.19 | 4.61 | 2.75 | 0.0 | 17.3 | 14.3 | 36.4 | 16.7 | 25 | 152 | – | – |
| 5 | 1 | metalgraphics | 0.43 (0.30–0.56) | 0.56 | 0.59 | 0.41 | 0.0 | 6.1 | 8.6 | 14.7 | 9.2 | 290 | 135 | 0.32 | 0.42 |
| 5 | 1 | swiftui | 3.81 | 4.93 | 5.29 | 3.76 | 0.0 | 23.6 | 11.0 | 34.6 | 23.2 | 25 | 164 | – | – |
| 5 | 1 | swiftui (material) | 3.15 (2.54–3.77) | 4.38 | 5.03 | 3.13 | 7.5 | 19.2 | 7.1 | 26.3 | 18.9 | 25 | 191 | – | – |
| 20 | 1 | metalgraphics | 0.69 (0.68–0.69) | 0.94 | 1.01 | 0.67 | 0.0 | 8.5 | 23.9 | 32.4 | 8.7 | 290 | 150 | 0.53 | 0.75 |
| 20 | 1 | swiftui | 4.63 | 6.06 | 6.52 | 4.60 | 15.0 | 27.2 | 9.9 | 37.1 | 28.7 | 29 | 173 | – | – |
| 20 | 1 | swiftui (material) | 4.31 | 5.29 | 5.94 | 4.26 | 0.0 | 24.8 | 13.3 | 38.1 | 24.2 | 26 | 166 | – | – |

## Not measured here

GPU time per frame and hitches as presented on screen come from the optional `--trace` recordings (`run.py --trace metal|hitches|time`); open them in Instruments.

No traces were found in the given results.

## Invalid or errored runs

Left out of every figure above; a point keeps the runs that were valid.

- metalgraphics s2-redraw-n100-w1, run 3: a window was hidden for 1 s while measuring (covered, minimised, or the display slept or locked)
- metalgraphics s2-redraw-n500-w1-full, run 3: a window was hidden for 1 s while measuring (covered, minimised, or the display slept or locked)
- metalgraphics s7-resize-n200-w1, run 2: a window was hidden for 1 s while measuring (covered, minimised, or the display slept or locked)
- metalgraphics s8-windows-n500-w6, run 3: a window was hidden for 2 s while measuring (covered, minimised, or the display slept or locked)
- metalgraphics s9-glass-n1-w1, run 2: a window was hidden for 1 s while measuring (covered, minimised, or the display slept or locked)
- metalgraphics s9-glass-n5-w1, run 3: a window was hidden for 1 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s1-static-n100-w1, run 1: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s1-static-n100-w1, run 3: a window was hidden for 3 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s1-static-n1000-w1, run 1: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s1-static-n1000-w1, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s2-redraw-n0-w1, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s2-redraw-n0-w1-tuned, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s2-redraw-n100-w1-tuned, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s4-scroll-n10000-w1-list, run 2: a window was hidden for 1 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s7-resize-n200-w1, run 2: a window was hidden for 1 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s8-windows-n500-w1, run 2: a window was hidden for 2 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s8-windows-n500-w1, run 3: a window was hidden for 3 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s8-windows-n500-w3, run 2: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s8-windows-n500-w3, run 3: a window was hidden for 1 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s8-windows-n500-w6, run 2: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s8-windows-n500-w6, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s9-glass-n1-w1, run 2: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s9-glass-n20-w1-material, run 2: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s9-glass-n20-w1-material, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s9-glass-n20-w1, run 2: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s9-glass-n20-w1, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s9-glass-n5-w1-material, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s9-glass-n5-w1, run 2: a window was hidden for 3 s while measuring (covered, minimised, or the display slept or locked)
- swiftui s9-glass-n5-w1, run 3: a window was hidden for 4 s while measuring (covered, minimised, or the display slept or locked)
