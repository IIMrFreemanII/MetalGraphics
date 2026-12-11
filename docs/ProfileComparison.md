# SwiftUI, the retained UI and the immediate UI, by phase

Where each UI's frame goes, measured the same way for all three: stack samples of the UI thread(s) at 4000 Hz sorted into phases (`ProfilerModel`'s `FramePhase`; docs/Profiler.md, *CPU time by phase*), scaled to the CPU per tick of runs made without the profiler. The plan and the method: [UIProfileComparisonPlan.md](UIProfileComparisonPlan.md), whose M6 section reads these tables and ranks the hot spots; the totals of the same screens: [Benchmarks.md](Benchmarks.md).

- **Machine:** Mac16,5; display 120 Hz; windows visible
- **Commit:** 65b5a8d21388; 2026-12-11T09:38:55+00:00
- **Runs:** 1 plain run(s) per point; one capture of samples (6 s) and one of allocations per point

> **Display at 120 Hz.** Our UIs draw at most 60 frames a second; SwiftUI may draw up to 120, so a SwiftUI tick can hold two frames. The numbers are per 60 Hz tick, not per frame drawn. Set the display to 60 Hz (System Settings ▸ Displays) for a like-for-like run.

## How to read this

Each table is milliseconds of UI-thread CPU per 60 Hz tick, scaled to a 3 GHz clock: macOS sets the cores' clock by load (1.6 to 4.1 GHz in these runs: a light UI thread runs slow, a busy one fast), and a frame's cost follows cycles, so each run's time is multiplied by its measured clock and divided by 3; the measured ms and clock are in each table. **UI CPU per tick** is the median of the plain runs with at least 90 % of their CPU time on the performance cores. **E** marks a point with no such run: macOS keeps a light app on the efficiency cores whatever its windows, and its number is the measured ms there, unscaled and several times what the performance cores take, so compare it only with another E. Both count every UI thread together: SwiftUI's main thread, each window's thread in ours. Each phase is its share of the capture's running samples times that number, ± one standard error of the share; "<" marks a phase with under 30 samples. The profiler's own samples are left out of the shares and shown as their part of the capture. **Host thread** is our apps' main thread (AppKit; SwiftUI has none apart from its UI thread), **other threads** the process's remaining CPU, **WindowServer** what WindowServer added (SwiftUI renders through it), all per tick. **Allocations** are per frame (median), where a SwiftUI frame is one wake of its main thread. The profiler's own cost on the thread is its own phase, never part of a UI's.

## Method checks

What capturing costs (UI CPU per tick in ms at 3 GHz, the median of the runs with at least 90 % of their CPU time on the performance cores; **E**: no run was, measured ms on the efficiency cores; the runs used in brackets, and a cost only between runs on the same kind of core) and whether the samples agree with our zones (exact times). From `profile_compare.py --method`.

| scenario | app | plain | capture | sampler only | allocations only |
| --- | --- | ---: | ---: | ---: | ---: |
| s2-redraw | Retained | 0.563 [2/2] | 0.587 (+4 %) [1/3] | 0.527 (-6 %) [2/2] | – [0/0] |
| s2-redraw | SwiftUI | 0.793 [2/2] | – [0/3] | 0.854 (+8 %) [1/1] | – [0/0] |
| s2-redraw | Immediate | 1.655 [1/3] | 1.419 (-14 %) [3/3] | 1.477 (-11 %) [3/3] | – [0/0] |
| s4-scroll | Retained | 0.622 [2/2] | – [0/2] | – [0/1] | – [0/0] |
| s4-scroll | SwiftUI | – [0/3] | 1.502 [3/3] | 1.638 [3/3] | – [0/0] |
| s4-scroll | Immediate | 0.379 [2/2] | 0.323 (-15 %) [1/1] | 0.373 (-1 %) [1/1] | – [0/0] |
| s6-fanout | Retained | 2.860 [2/3] | 3.068 (+7 %) [3/3] | 2.876 (+1 %) [3/3] | 2.888 (+1 %) [3/3] |
| s6-fanout | SwiftUI | 10.058 [3/3] | 11.004 (+9 %) [3/3] | 10.127 (+1 %) [3/3] | 10.817 (+8 %) [3/3] |
| s6-fanout | Immediate | 2.586 [3/3] | 2.768 (+7 %) [3/3] | 2.676 (+3 %) [3/3] | 2.628 (+2 %) [3/3] |

Sampled against zone time, per phase of our UIs: 152 of 154 within 10 % (or 0.02 ms).

| run | phase | sampled ms | zone ms |
| --- | --- | ---: | ---: |
| metalgraphics/s6-fanout-n100-w1-r2 | build drawing | 0.105 | 0.085 |
| metalgraphics/s6-fanout-n100-w1-r2 | driver | 0.064 | 0.037 |

## Summary

UI CPU per tick (ms at 3 GHz) and its largest phase.

| scenario | n | SwiftUI ms | SwiftUI top phase | Retained ms | Retained top phase | Immediate ms | Immediate top phase |
| --- | ---: | ---: | --- | ---: | --- | ---: | --- |
| s1-static | 1000 | – **E** | other (26 %) | – **E** | – | – **E** | – |
| s2-redraw | 500 | 3.416 **E** | state, diffing (53 %) | 2.532 **E** | build drawing (88 %) | 4.067 **E** | build drawing (48 %) |
| s3-animations | 100 | 6.006 **E** | build drawing (52 %) | 0.625 **E** | build drawing (39 %) | 0.502 **E** | build drawing (36 %) |
| s4-scroll | 10000 | 5.286 **E** | build drawing (39 %) | 1.959 **E** | driver (25 %) | 1.121 **E** | build drawing (38 %) |
| s5-edits | 1000 | 2.706 **E** | state, diffing (45 %) | 1.285 **E** | state, diffing (22 %) | 0.543 **E** | build drawing (37 %) |
| s6-fanout | 100 | 9.730 | state, diffing (53 %) | 2.834 | text (73 %) | 2.575 | text (81 %) |
| s7-resize | 200 | 4.435 | build drawing (33 %) | 2.625 | layout (62 %) | 0.915 | text (27 %) |
| s8-windows | 500 | 5.590 **E** | state, diffing (63 %) | 7.078 **E** | build drawing (83 %) | 9.117 **E** | build drawing (51 %) |
| s9-glass | 5 | 4.006 **E** | state, diffing (46 %) | 0.606 **E** | build drawing (47 %) | 0.638 **E** | build drawing (42 %) |
| s10-rich | 200 | 4.272 | build drawing (70 %) | 2.828 **E** | build drawing (77 %) | 3.269 **E** | build drawing (48 %) |

## s1-static — N rows, then nothing changes

| ms per tick at 3 GHz (E: measured, efficiency cores) | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| **UI CPU per tick** | **–** **E** | **–** **E** | **–** **E** |
| measured: ms, clock, runs, on P-cores | – at – GHz, 1 run(s), 3 % | – at – GHz, 1 run(s), 17 % | – at – GHz, 1 run(s), 3 % |
| host thread | – | – | – |
| other threads | – | – | – |
| WindowServer (measured ms; its clock is not known) | 0.000 | 0.000 | 0.000 |
| capture's own UI CPU per tick | – | – | – |

| per frame | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| frames recorded | 10 | 0 | 0 |
| allocations (median) | 7 | 0 | 0 |
| bytes allocated (median) | 216 | 0 | 0 |
| malloc and ARC, share of CPU | 10.3 % | 0.0 % | 0.0 % |

Hottest leaf symbols (samples):

- **SwiftUI:** `specialized static ProfilerImages.snapshot()` 13, `0x189a87228` 3, `JSONWriter.serializeString(_:)` 3, `_StringGuts.validateCharacterIndex(_:)` 2, `_StringGuts.validateScalarIndex(_:)` 2
- **Retained:** –
- **Immediate:** –

## s2-redraw — a dot and a bar animating over N static rows

| ms per tick at 3 GHz (E: measured, efficiency cores) | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| **UI CPU per tick** | **3.416** **E** | **2.532** **E** | **4.067** **E** |
| measured: ms, clock, runs, on P-cores | 3.416 at 1.52 GHz, 1 run(s), 1 % | 2.532 at 1.51 GHz, 1 run(s), 0 % | 4.067 at 2.38 GHz, 1 run(s), 2 % |
| state, diffing | 1.824 ± 0.026 | 0.028 ± 0.005 | 1.482 ± 0.031 |
| layout | 0.120 ± 0.010 | 0.036 ± 0.006 | 0.421 ± 0.020 |
| build drawing | 0.402 ± 0.017 | 2.224 ± 0.015 | 1.944 ± 0.032 |
| encode, commit | 0.750 ± 0.022 | 0.058 ± 0.007 | 0.091 ± 0.010 |
| GPU wait | 0 | < 0.021 | < 0.005 |
| run loop | 0.107 ± 0.009 | < 0.013 | < 0.004 |
| profiler | 0.8 % of the capture | 0 | 0.1 % of the capture |
| other | 0.212 ± 0.013 | 0.152 ± 0.011 | 0.120 ± 0.011 |
| host thread | 0.000 | 0.068 | 0.081 |
| other threads | 1.414 | 0.789 | 0.865 |
| WindowServer (measured ms; its clock is not known) | 1.341 | 1.344 | 0.248 |
| capture's own UI CPU per tick | 2.158 E (-37 %) | 1.767 E (-30 %) | 1.407 |

| per frame | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| frames recorded | 1136 | 384 | 385 |
| allocations (median) | 222 | 51 | 51 |
| bytes allocated (median) | 32324 | 44678 | 44678 |
| malloc and ARC, share of CPU | 2.6 % | 2.9 % | 1.4 % |

Exact zone time per frame of our UIs (ms), for comparison with the sampled phases:

| zones | state, diffing | layout | build drawing | encode, commit | GPU wait |
| --- | ---: | ---: | ---: | ---: | ---: |
| Retained | 0.019 | 0.035 | 1.679 | 0.049 | 0.016 |
| Immediate | 0.931 | 0.269 | 1.229 | 0.062 | 0.003 |

Hottest leaf symbols (samples):

- **SwiftUI:** `AG::Subgraph::update(unsigned int)` 1036, `mach_timebase_info_trap` 352, `AGGraphGetValue` 242, `AG::Graph::UpdateStack::update()` 216, `objc_msgSend` 129
- **Retained:** `Text.paintBounds.getter` 1008, `UIContext.render(root:_:)` 740, `swift_beginAccess` 200, `specialized MutableCollection<>._insertionSort(within:sorted` 121, `Graphics2D.appendText(_:at:color:paints:scale:blur:shadow:)` 82
- **Immediate:** `swift_beginAccess` 596, `specialized Column.append(_:)` 522, `ImmediateContext.measure(axis:_:)` 284, `Graphics2D.appendText(_:at:color:paints:scale:blur:shadow:)` 249, `<deduplicated_symbol>` 195

## s3-animations — N squares animating

| ms per tick at 3 GHz (E: measured, efficiency cores) | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| **UI CPU per tick** | **6.006** **E** | **0.625** **E** | **0.502** **E** |
| measured: ms, clock, runs, on P-cores | 6.006 at 2.10 GHz, 1 run(s), 3 % | 0.625 at 1.85 GHz, 1 run(s), 1 % | 0.502 at 2.27 GHz, 1 run(s), 1 % |
| state, diffing | 1.857 ± 0.036 | 0.107 ± 0.007 | 0.037 ± 0.004 |
| layout | 0.050 ± 0.007 | 0 | < 0.010 |
| build drawing | 3.128 ± 0.039 | 0.245 ± 0.010 | 0.185 ± 0.008 |
| encode, commit | 0.858 ± 0.027 | 0.085 ± 0.007 | 0.079 ± 0.006 |
| GPU wait | 0 | 0.021 ± 0.004 | 0.035 ± 0.004 |
| run loop | 0.035 ± 0.006 | < 0.014 | < 0.015 |
| profiler | 0.5 % of the capture | 0.2 % of the capture | 1.1 % of the capture |
| other | 0.078 ± 0.009 | 0.153 ± 0.008 | 0.141 ± 0.007 |
| host thread | 0.000 | 0.074 | 0.065 |
| other threads | 0.076 | 1.033 | 0.828 |
| WindowServer (measured ms; its clock is not known) | 1.199 | 0.606 | 0.288 |
| capture's own UI CPU per tick | 2.265 | 0.599 E (-4 %) | 0.568 E (+13 %) |

| per frame | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| frames recorded | 765 | 385 | 385 |
| allocations (median) | 1965 | 49 | 49 |
| bytes allocated (median) | 249164 | 44614 | 44614 |
| malloc and ARC, share of CPU | 8.7 % | 5.1 % | 4.1 % |

Exact zone time per frame of our UIs (ms), for comparison with the sampled phases:

| zones | state, diffing | layout | build drawing | encode, commit | GPU wait |
| --- | ---: | ---: | ---: | ---: | ---: |
| Retained | 0.115 | – | 0.261 | 0.087 | 0.029 |
| Immediate | 0.071 | 0.016 | 0.217 | 0.097 | 0.035 |

Hottest leaf symbols (samples):

- **SwiftUI:** `objc_msgSend` 293, `__CF_IS_OBJC` 184, `__CFStringEqual` 159, `<deduplicated_symbol>` 151, `-[__NSCFString isEqual:]` 103
- **Retained:** `mach_timebase_info_trap` 111, `swift_beginAccess` 104, `host_request_notification` 57, `initializeWithCopy for Animator.Running` 55, `vm_copy` 28
- **Immediate:** `mach_timebase_info_trap` 99, `host_request_notification` 75, `swift_beginAccess` 39, `objc_msgSend` 22, `<deduplicated_symbol>` 21

## s4-scroll — scrolling a lazy list of N rows

| ms per tick at 3 GHz (E: measured, efficiency cores) | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| **UI CPU per tick** | **5.286** **E** | **1.959** **E** | **1.121** **E** |
| measured: ms, clock, runs, on P-cores | 5.286 at 2.10 GHz, 1 run(s), 4 % | 1.959 at 1.51 GHz, 1 run(s), 1 % | 1.121 at 1.59 GHz, 1 run(s), 0 % |
| driver | < 0.027 | 0.489 ± 0.015 | < 0.003 |
| state, diffing | 1.184 ± 0.035 | 0.451 ± 0.015 | 0.103 ± 0.008 |
| layout | 0.847 ± 0.031 | < 0.001 | 0.141 ± 0.009 |
| text | 0.288 ± 0.019 | 0.218 ± 0.011 | 0.133 ± 0.009 |
| build drawing | 2.084 ± 0.041 | 0.476 ± 0.015 | 0.427 ± 0.013 |
| encode, commit | 0.639 ± 0.027 | 0.114 ± 0.008 | 0.102 ± 0.008 |
| GPU wait | 0 | 0.039 ± 0.005 | 0.030 ± 0.004 |
| run loop | 0.055 ± 0.008 | < 0.010 | 0.029 ± 0.004 |
| profiler | 0.6 % of the capture | 0.3 % of the capture | 0.3 % of the capture |
| other | 0.162 ± 0.014 | 0.162 ± 0.010 | 0.152 ± 0.009 |
| host thread | 0.000 | 0.069 | 0.064 |
| other threads | 0.082 | 0.862 | 1.147 |
| WindowServer (measured ms; its clock is not known) | 2.004 | 1.962 | 1.646 |
| capture's own UI CPU per tick | 1.394 | 1.818 E (-7 %) | 1.144 E (+2 %) |

| per frame | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| frames recorded | 791 | 373 | 385 |
| allocations (median) | 92 | 237 | 130 |
| bytes allocated (median) | 6685 | 84049 | 57605 |
| malloc and ARC, share of CPU | 8.1 % | 11.3 % | 4.9 % |

Exact zone time per frame of our UIs (ms), for comparison with the sampled phases:

| zones | driver | state, diffing | layout | build drawing | encode, commit | GPU wait |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Retained | 0.787 | 0.504 | – | 0.528 | 0.126 | 0.038 |
| Immediate | 0.005 | 0.101 | 0.282 | 0.438 | 0.105 | 0.034 |

Hottest leaf symbols (samples):

- **SwiftUI:** `AG::Graph::UpdateStack::update()` 197, `objc_msgSend` 189, `<deduplicated_symbol>` 131, `AG::Graph::propagate_dirty(AG::AttributeID)` 107, `mach_timebase_info_trap` 100
- **Retained:** `swift_beginAccess` 262, `swift_release` 158, `swift_dynamicCastClass` 118, `mach_timebase_info_trap` 92, `host_request_notification` 86
- **Immediate:** `swift_beginAccess` 148, `specialized MutableCollection<>._insertionSort(within:sorted` 78, `mach_timebase_info_trap` 73, `GraphicsGrid2D.mapShapeBoundingBoxToGrid(_:_:contentHash:)` 66, `<deduplicated_symbol>` 44

## s5-edits — a keyed list edited every tick

| ms per tick at 3 GHz (E: measured, efficiency cores) | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| **UI CPU per tick** | **2.706** **E** | **1.285** **E** | **0.543** **E** |
| measured: ms, clock, runs, on P-cores | 2.706 at 2.08 GHz, 1 run(s), 3 % | 1.285 at 1.88 GHz, 1 run(s), 3 % | 0.543 at 1.95 GHz, 1 run(s), 3 % |
| driver | 0.163 ± 0.011 | 0.244 ± 0.010 | 0.032 ± 0.004 |
| state, diffing | 1.238 ± 0.023 | 0.286 ± 0.011 | 0.056 ± 0.005 |
| layout | 0.473 ± 0.017 | 0.243 ± 0.010 | 0.025 ± 0.004 |
| text | 0.033 ± 0.005 | < 0.008 | < 0.004 |
| build drawing | 0.285 ± 0.014 | 0.265 ± 0.011 | 0.200 ± 0.008 |
| encode, commit | 0.343 ± 0.015 | 0.050 ± 0.005 | 0.024 ± 0.003 |
| GPU wait | 0 | < 0.002 | < 0.002 |
| run loop | 0.045 ± 0.006 | < 0.014 | < 0.010 |
| profiler | 1.1 % of the capture | 0.3 % of the capture | 0.7 % of the capture |
| other | 0.125 ± 0.010 | 0.173 ± 0.009 | 0.191 ± 0.008 |
| host thread | 0.000 | 0.092 | 0.069 |
| other threads | 0.077 | 0.263 | 0.241 |
| WindowServer (measured ms; its clock is not known) | 1.343 | 0.177 | 0.000 |
| capture's own UI CPU per tick | 1.927 E (-29 %) | 1.307 E (+2 %) | 0.529 E (-3 %) |

| per frame | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| frames recorded | 567 | 376 | 377 |
| allocations (median) | 1043 | 28 | 20 |
| bytes allocated (median) | 130792 | 53810 | 1910 |
| malloc and ARC, share of CPU | 11.4 % | 13.5 % | 2.7 % |

Exact zone time per frame of our UIs (ms), for comparison with the sampled phases:

| zones | driver | state, diffing | layout | build drawing | encode, commit | GPU wait |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Retained | 0.305 | 0.363 | 0.310 | 0.335 | 0.053 | 0.002 |
| Immediate | 0.020 | 0.083 | 0.039 | 0.245 | 0.032 | 0.002 |

Hottest leaf symbols (samples):

- **SwiftUI:** `AG::Graph::propagate_dirty(AG::AttributeID)` 198, `AG::Graph::UpdateStack::update()` 127, `<deduplicated_symbol>` 114, `mach_timebase_info_trap` 106, `objc_msgSend` 91
- **Retained:** `swift_beginAccess` 234, `mach_timebase_info_trap` 149, `specialized MutableCollection<>._insertionSort(within:sorted` 77, `swift_release` 74, `host_request_notification` 73
- **Immediate:** `mach_timebase_info_trap` 152, `swift_beginAccess` 118, `host_request_notification` 54, `GraphicsGrid2D.mapShapeBoundingBoxToGrid(_:_:contentHash:)` 49, `specialized MutableCollection<>._insertionSort(within:sorted` 45

## s6-fanout — one model value read by N views

| ms per tick at 3 GHz (E: measured, efficiency cores) | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| **UI CPU per tick** | **9.730** | **2.834** | **2.575** |
| measured: ms, clock, runs, on P-cores | 8.275 at 3.53 GHz, 1 run(s), 100 % | 4.892 at 1.74 GHz, 1 run(s), 100 % | 4.771 at 1.62 GHz, 1 run(s), 99 % |
| driver | 0.059 ± 0.007 | 0.045 ± 0.005 | < 0.002 |
| state, diffing | 5.183 ± 0.045 | < 0.004 | < 0.011 |
| layout | 0.207 ± 0.013 | 0.576 ± 0.016 | 0.369 ± 0.013 |
| text | 2.957 ± 0.041 | 2.064 ± 0.018 | 2.078 ± 0.015 |
| build drawing | 1.179 ± 0.029 | 0.078 ± 0.006 | 0.086 ± 0.007 |
| encode, commit | 0.118 ± 0.010 | < 0.015 | < 0.012 |
| GPU wait | 0 | < 0.001 | < 0.001 |
| run loop | < 0.006 | < 0.004 | < 0.002 |
| profiler | 0.1 % of the capture | 0.1 % of the capture | 0 |
| other | < 0.022 | 0.046 ± 0.005 | < 0.013 |
| host thread | 0.000 | 0.018 | 0.017 |
| other threads | 0.000 | 0.175 | 0.170 |
| WindowServer (measured ms; its clock is not known) | 2.789 | 0.598 | 1.598 |
| capture's own UI CPU per tick | 9.996 (+3 %) | 2.934 (+4 %) | 2.652 (+3 %) |

| per frame | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| frames recorded | 684 | 384 | 383 |
| allocations (median) | 24406 | 4857 | 4755 |
| bytes allocated (median) | 10703541 | 6232647 | 6219779 |
| malloc and ARC, share of CPU | 7.9 % | 9.5 % | 4.9 % |

Exact zone time per frame of our UIs (ms), for comparison with the sampled phases:

| zones | driver | state, diffing | layout | build drawing | encode, commit | GPU wait |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Retained | 0.039 | 0.003 | 3.093 | 0.090 | 0.015 | 0.003 |
| Immediate | 0.000 | 0.018 | 2.957 | 0.095 | 0.015 | 0.003 |

Hottest leaf symbols (samples):

- **SwiftUI:** `void OTL::GlyphLookups::SetLookupInRange<false>(std::__1::pa` 700, `objc_msgSend` 416, `<deduplicated_symbol>` 403, `_platform_strchr` 248, `void std::__1::__introsort<std::__1::_ClassicAlgPolicy, OTL:` 197
- **Retained:** `void OTL::GlyphLookups::SetLookupInRange<false>(std::__1::pa` 1078, `void std::__1::__introsort<std::__1::_ClassicAlgPolicy, OTL:` 240, `void std::__1::vector<CFRange, TInlineBufferAllocator<CFRang` 224, `std::__1::vector<CFRange, TInlineBufferAllocator<CFRange, 64` 186, `OTL::GSUB::ApplyLookups(TRunGlue&, int, OTL::GlyphLookups&, ` 183
- **Immediate:** `void OTL::GlyphLookups::SetLookupInRange<false>(std::__1::pa` 1132, `void std::__1::__introsort<std::__1::_ClassicAlgPolicy, OTL:` 280, `std::__1::vector<CFRange, TInlineBufferAllocator<CFRange, 64` 223, `void std::__1::vector<CFRange, TInlineBufferAllocator<CFRang` 220, `OTL::GSUB::ApplyLookups(TRunGlue&, int, OTL::GlyphLookups&, ` 191

## s7-resize — the window's width animating

| ms per tick at 3 GHz (E: measured, efficiency cores) | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| **UI CPU per tick** | **4.435** | **2.625** | **0.915** |
| measured: ms, clock, runs, on P-cores | 5.204 at 2.56 GHz, 1 run(s), 99 % | 2.972 at 2.65 GHz, 1 run(s), 100 % | 1.149 at 2.39 GHz, 1 run(s), 99 % |
| driver | 0.842 ± 0.022 | 0 | 0 |
| state, diffing | 0.366 ± 0.015 | < 0.008 | 0.037 ± 0.004 |
| layout | 0.396 ± 0.016 | 1.619 ± 0.022 | 0.103 ± 0.007 |
| text | 0.360 ± 0.015 | 0.519 ± 0.018 | 0.251 ± 0.010 |
| build drawing | 1.474 ± 0.026 | 0.192 ± 0.012 | 0.228 ± 0.010 |
| encode, commit | 0.686 ± 0.020 | 0.218 ± 0.012 | 0.211 ± 0.009 |
| GPU wait | 0 | < 0.005 | < 0.005 |
| run loop | 0.035 ± 0.005 | < 0.005 | < 0.002 |
| profiler | 0.3 % of the capture | 0 | 0 |
| other | 0.276 ± 0.013 | 0.059 ± 0.007 | 0.078 ± 0.006 |
| host thread | 0.000 | 1.354 | 1.306 |
| other threads | 0.195 | 1.011 | 1.049 |
| WindowServer (measured ms; its clock is not known) | 2.076 | 1.070 | 0.000 |
| capture's own UI CPU per tick | 4.728 (+7 %) | 2.724 (+4 %) | 1.198 (+31 %) |

| per frame | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| frames recorded | 1126 | 348 | 347 |
| allocations (median) | 35 | 6344 | 182 |
| bytes allocated (median) | 9888 | 2858181 | 59813 |
| malloc and ARC, share of CPU | 6.1 % | 15.4 % | 4.8 % |

Exact zone time per frame of our UIs (ms), for comparison with the sampled phases:

| zones | state, diffing | layout | build drawing | encode, commit | GPU wait |
| --- | ---: | ---: | ---: | ---: | ---: |
| Retained | 0.005 | 2.039 | 0.162 | 0.039 | 0.005 |
| Immediate | 0.050 | 0.478 | 0.287 | 0.052 | 0.008 |

Hottest leaf symbols (samples):

- **SwiftUI:** `objc_msgSend` 403, `A8_mark_constmask(BltDepth const*, BltOp const*, MODE)` 400, `mach_timebase_info_trap` 186, `AG::Graph::UpdateStack::update()` 167, `draw_glyph_bitmap_run_with_compositing` 164
- **Retained:** `swift_beginAccess` 263, `mach_timebase_info_trap` 216, `specialized __RawDictionaryStorage.find<A>(_:hashValue:)` 152, `<deduplicated_symbol>` 131, `swift_release` 114
- **Immediate:** `mach_timebase_info_trap` 275, `void OTL::GlyphLookups::SetLookupInRange<false>(std::__1::pa` 93, `swift_beginAccess` 80, `<deduplicated_symbol>` 55, `specialized MutableCollection<>._insertionSort(within:sorted` 40

## s8-windows — s2 in three windows

| ms per tick at 3 GHz (E: measured, efficiency cores) | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| **UI CPU per tick** | **5.590** **E** | **7.078** **E** | **9.117** **E** |
| measured: ms, clock, runs, on P-cores | 5.590 at 2.18 GHz, 1 run(s), 37 % | 7.078 at 1.48 GHz, 1 run(s), 9 % | 9.117 at 2.38 GHz, 1 run(s), 47 % |
| state, diffing | 3.520 ± 0.036 | 0.106 ± 0.012 | 3.130 ± 0.043 |
| layout | 0.207 ± 0.014 | 0.139 ± 0.013 | 0.989 ± 0.028 |
| build drawing | 0.653 ± 0.024 | 5.884 ± 0.036 | 4.673 ± 0.045 |
| encode, commit | 0.832 ± 0.026 | 0.269 ± 0.018 | 0.243 ± 0.015 |
| GPU wait | 0 | 0.069 ± 0.009 | < 0.015 |
| run loop | 0.094 ± 0.009 | 0.071 ± 0.010 | < 0.004 |
| profiler | 0.5 % of the capture | 0.2 % of the capture | 0.0 % of the capture |
| other | 0.285 ± 0.016 | 0.540 ± 0.026 | 0.062 ± 0.007 |
| host thread | 0.000 | 0.068 | 0.063 |
| other threads | 1.418 | 1.504 | 0.996 |
| WindowServer (measured ms; its clock is not known) | 1.540 | 1.224 | 0.352 |
| capture's own UI CPU per tick | 3.484 E (-38 %) | 5.404 E (-24 %) | 4.379 |

| per frame | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| frames recorded | 764 | 1134 | 1101 |
| allocations (median) | 541 | 51 | 51 |
| bytes allocated (median) | 91236 | 44678 | 44678 |
| malloc and ARC, share of CPU | 3.2 % | 4.2 % | 1.7 % |

Exact zone time per frame of our UIs (ms), for comparison with the sampled phases:

| zones | state, diffing | layout | build drawing | encode, commit | GPU wait |
| --- | ---: | ---: | ---: | ---: | ---: |
| Retained | 0.015 | 0.025 | 1.628 | 0.071 | 0.015 |
| Immediate | 0.807 | 0.244 | 1.190 | 0.062 | 0.004 |

Hottest leaf symbols (samples):

- **SwiftUI:** `AG::Subgraph::update(unsigned int)` 1693, `mach_timebase_info_trap` 292, `AG::Graph::UpdateStack::update()` 287, `AGGraphGetValue` 273, `AG::Graph::resolve_offset(AG::AttributeID, AGSwiftMetadata c` 218
- **Retained:** `Text.paintBounds.getter` 1526, `UIContext.render(root:_:)` 972, `swift_beginAccess` 489, `mach_timebase_info_trap` 177, `Graphics2D.appendText(_:at:color:paints:scale:blur:shadow:)` 168
- **Immediate:** `swift_beginAccess` 1806, `specialized Column.append(_:)` 1249, `ImmediateContext.measure(axis:_:)` 764, `Graphics2D.appendText(_:at:color:paints:scale:blur:shadow:)` 680, `<deduplicated_symbol>` 576

## s9-glass — frosted panels over moving stripes

| ms per tick at 3 GHz (E: measured, efficiency cores) | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| **UI CPU per tick** | **4.006** **E** | **0.606** **E** | **0.638** **E** |
| measured: ms, clock, runs, on P-cores | 4.006 at 1.33 GHz, 1 run(s), 2 % | 0.606 at 1.50 GHz, 1 run(s), 1 % | 0.638 at 1.48 GHz, 1 run(s), 1 % |
| state, diffing | 1.839 ± 0.027 | 0.015 ± 0.003 | 0.043 ± 0.005 |
| layout | 0.063 ± 0.007 | 0 | 0.020 ± 0.003 |
| build drawing | 1.294 ± 0.025 | 0.288 ± 0.009 | 0.270 ± 0.009 |
| encode, commit | 0.527 ± 0.018 | 0.108 ± 0.007 | 0.112 ± 0.007 |
| GPU wait | 0 | 0.029 ± 0.004 | 0.031 ± 0.004 |
| run loop | 0.123 ± 0.009 | 0.015 ± 0.003 | 0.021 ± 0.003 |
| profiler | 0.7 % of the capture | 0.3 % of the capture | 1.0 % of the capture |
| other | 0.160 ± 0.011 | 0.149 ± 0.008 | 0.140 ± 0.008 |
| host thread | 0.000 | 0.069 | 0.068 |
| other threads | 0.058 | 0.810 | 0.792 |
| WindowServer (measured ms; its clock is not known) | 1.220 | 1.463 | 1.619 |
| capture's own UI CPU per tick | 3.212 E (-20 %) | 0.652 E (+8 %) | 0.741 E (+16 %) |

| per frame | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| frames recorded | 1136 | 385 | 385 |
| allocations (median) | 863 | 54 | 54 |
| bytes allocated (median) | 150364 | 44798 | 44798 |
| malloc and ARC, share of CPU | 10.4 % | 3.7 % | 3.1 % |

Exact zone time per frame of our UIs (ms), for comparison with the sampled phases:

| zones | state, diffing | layout | build drawing | encode, commit | GPU wait |
| --- | ---: | ---: | ---: | ---: | ---: |
| Retained | 0.025 | – | 0.383 | 0.133 | 0.042 |
| Immediate | 0.071 | 0.020 | 0.366 | 0.136 | 0.038 |

Hottest leaf symbols (samples):

- **SwiftUI:** `AGGraphGetValue` 222, `mach_timebase_info_trap` 207, `objc_msgSend` 158, `AG::Graph::UpdateStack::update()` 139, `<deduplicated_symbol>` 137
- **Retained:** `mach_timebase_info_trap` 184, `swift_beginAccess` 82, `GraphicsGrid2D.mapShapeBoundingBoxToGrid(_:_:contentHash:)` 48, `host_request_notification` 41, `vm_copy` 31
- **Immediate:** `mach_timebase_info_trap` 120, `swift_beginAccess` 86, `host_request_notification` 60, `GraphicsGrid2D.mapShapeBoundingBoxToGrid(_:_:contentHash:)` 43, `<deduplicated_symbol>` 31

## s10-rich — cards with shadows, insertions and removals

| ms per tick at 3 GHz (E: measured, efficiency cores) | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| **UI CPU per tick** | **4.272** | **2.828** **E** | **3.269** **E** |
| measured: ms, clock, runs, on P-cores | 5.465 at 2.35 GHz, 1 run(s), 95 % | 2.828 at 1.58 GHz, 1 run(s), 1 % | 3.269 at 1.64 GHz, 1 run(s), 1 % |
| driver | 0.079 ± 0.007 | < 0.018 | < 0.004 |
| state, diffing | 0.742 ± 0.020 | 0.068 ± 0.007 | 1.211 ± 0.025 |
| layout | 0.069 ± 0.007 | 0.133 ± 0.010 | 0.103 ± 0.009 |
| text | < 0.010 | < 0.016 | < 0.006 |
| build drawing | 3.013 ± 0.024 | 2.175 ± 0.020 | 1.586 ± 0.026 |
| encode, commit | 0.300 ± 0.014 | 0.157 ± 0.011 | 0.172 ± 0.012 |
| GPU wait | 0 | 0.028 ± 0.005 | 0.028 ± 0.005 |
| run loop | < 0.015 | 0.057 ± 0.007 | < 0.019 |
| profiler | 0.3 % of the capture | 0.1 % of the capture | 0.1 % of the capture |
| other | 0.044 ± 0.005 | 0.176 ± 0.012 | 0.142 ± 0.011 |
| host thread | 0.000 | 0.061 | 0.069 |
| other threads | 0.013 | 0.738 | 0.756 |
| WindowServer (measured ms; its clock is not known) | 1.024 | 1.178 | 1.297 |
| capture's own UI CPU per tick | 4.162 (-3 %) | 2.133 E (-25 %) | 2.395 E (-27 %) |

| per frame | SwiftUI | Retained | Immediate |
| --- | ---: | ---: | ---: |
| frames recorded | 976 | 385 | 385 |
| allocations (median) | 2119 | 55 | 55 |
| bytes allocated (median) | 381923 | 44739 | 44739 |
| malloc and ARC, share of CPU | 13.0 % | 7.8 % | 10.4 % |

Exact zone time per frame of our UIs (ms), for comparison with the sampled phases:

| zones | driver | state, diffing | layout | build drawing | encode, commit | GPU wait |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Retained | 0.020 | 0.064 | 0.119 | 1.780 | 0.120 | 0.024 |
| Immediate | 0.004 | 0.945 | 0.086 | 1.248 | 0.115 | 0.028 |

Hottest leaf symbols (samples):

- **SwiftUI:** `CA::Layer::insert_sublayer(CA::Transaction*, CALayer*, unsig` 530, `objc_msgSend` 462, `swift_release` 189, `AG::Graph::UpdateStack::update()` 148, `swift_beginAccess` 141
- **Retained:** `swift_beginAccess` 535, `AnimatedGlyphPlayer.updatePoses()` 303, `Graphics2D.appendText(_:at:color:paints:scale:blur:shadow:)` 190, `Graphics2D.endFrame()` 158, `specialized MutableCollection<>._insertionSort(within:sorted` 145
- **Immediate:** `swift_beginAccess` 365, `Graphics2D.endFrame()` 196, `Graphics2D.appendText(_:at:color:paints:scale:blur:shadow:)` 180, `specialized Column.append(_:)` 162, `<deduplicated_symbol>` 153

## What this does not see

- GPU work and WindowServer's compositing are outside the sampled threads: WindowServer's CPU is in each table, GPU time only where a trace was taken.
- SwiftUI's phases come from its symbols (`PhaseTable.rules`), ours from zones; both are samples, so a phase under 30 samples is shown as an upper bound.
- Kernel stubs in the shared cache are named offline by their nearest exported symbol, so a system call can read as the wrong one; it counts in the phase of its callers.
- Hitches are Animation Hitches' own: a frame late for the display's refresh, so at 120 Hz a frame over 8.3 ms counts, where at 60 Hz it would need 16.7 ms.
- WindowServer's CPU is measured ms at whatever clock it ran; only the app's own times are scaled to 3 GHz.
- One machine, one run of each capture.
