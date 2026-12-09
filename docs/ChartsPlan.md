# Charts plan

Charts for both UIs: a marks grammar (line, area, bar, rect, point, rule, sector) over shared
scales and axes, drawn by one UI-free engine in `MetalGraphicsCore`, with a retained `Chart`
element and an immediate `ui.chart`. Dashboard sizes are cheap, and one path takes a live series
of 100k+ points. Every chart kind and interaction gets a story in both storybooks and a board on
the design canvas first.

Status: **built** (all six phases, in one change). How to use it, its costs and limits:
`docs/Charts.md`. Departures from this plan are noted where they happened.

## Decisions taken

| Question | Answer |
|---|---|
| Chart kinds | Line, area, sparkline · bar (grouped, stacked, horizontal), histogram · scatter, bubble, heatmap · pie, donut, gauge |
| Interaction | Hover tooltip and crosshair · zoom, pan, brush · legend toggles series · animated data changes |
| API | A marks grammar, one chart model in `MetalGraphicsCore` that both UIs draw |
| Data | Dashboards plus streaming: 100k+ points, min/max decimation per pixel column, appends without a rebuild |
| Design | A web board first (`DesignSystemWeb` plus a **Charts** board on the canvas), then Swift matches it |
| Colour | A new chart palette in the theme: 8 categorical series colours, a sequential and a diverging ramp, light and dark |
| Showcase | A *Dashboard* story, and a live frame-stats panel drawn with the charts |

## What exists today

- No chart, axis or scale code anywhere.
- Retained: `VectorCanvas`, `Path` and `VectorShape` (`RetainedModeUI/Vector`). Paths are
  **baked into the SDF atlas**: good for icons, too slow for a polyline that changes every frame.
- Immediate: `ui.canvas` (flat `CanvasRow`s: circle, ellipse, rect, path, line) and
  `ui.geometry("chart") { size in … }`, which hands its content last frame's size.
- `Graphics2D`: analytic ellipses and rounded boxes (`VectorItem`), and
  `draw(stroke:to:width:color:)`, which draws one segment as one rotated rounded box. That last one
  is what a decimated line is built from: no baking, one item per segment.
- Theme: `ThemePalette` hues (`.hue(.teal)`), used by badges and swatches. No ordered series
  palette and no ramps.

## Layers

```
MetalGraphicsCore/Charts      UI-free: data, scales, ticks, layout, decimation, hit testing,
                              stacking, binning, animation targets, draw emission into Graphics2D
        ▲                     ▲
MetalGraphicsLib/…/Charts     ImmediateUI/Widgets/Chart.swift
  Chart { LineMark … }          ui.chart("cpu") { c in c.line(…) }
  retained elements,            flat mark rows, state in a Pool by id,
  invalidation, UIAnimation     zero allocation in a steady frame
```

Both UIs hand the engine the same `ChartSpec` (marks, scales, axes, legend, interaction state) and
the engine emits the same primitives. So a story renders to the same pixels in both storybooks, and
a test can compare them.

### 1. Core engine (`Sources/MetalGraphicsCore/Charts`)

| File | What |
|---|---|
| `ChartSeries.swift` | Columnar data: `xs`/`ys` as `ContiguousArray<Float>` (or `Double` for time), an optional size and category column, and a `version` counter. `ChartSeriesStore` is a ring buffer an app appends to for streaming: it is app-owned, like a `TextDocument`. |
| `ChartScale.swift` | `linear`, `log`, `sqrt` (bubble area), `time` and `band` (bars, heatmap cells). Domain to range and back, plus `nice()`. |
| `ChartTicks.swift` | Nice numbers (1, 2, 5 × 10ⁿ), time ticks (second, minute, hour, day, month, year by span), and label formatting in `Locale.current` into a fixed buffer, cached per tick value, with no `String` per frame. |
| `ChartLayout.swift` | The plot rect: gutters measured from tick labels in the theme's caption font, then the legend's place (top, bottom, trailing, none). |
| `ChartMarks.swift` | `MarkKind` (line, area, bar, rect, point, rule, sector), each as a plain value: series, encodings (x, y, y0, size, colour by series or by value), stacking (`none`, `stacked`, `normalized`, `centered`), curve (`linear`, `monotone`, `step`), and corner radius for bars. |
| `ChartDecimation.swift` | Min/max/first/last (M4) per pixel column, so peaks survive and the output has at most 4 × width points. Buckets sit on an **absolute** x grid, so when a window slides over a stream only the newest buckets are computed again. The cache is keyed by (series, version, domain, width). |
| `ChartStacking.swift`, `ChartBinning.swift` | Stacked and normalized offsets per x, and histogram bins (fixed count or Freedman–Diaconis). |
| `ChartHitTest.swift` | The nearest x by binary search on sorted xs (lines, bars). A uniform grid over the plot for scatter, built once per data version. Sector by angle. |
| `ChartRenderer.swift` | Emits into `Graphics2D`: grid lines and axes (`stroke`), line segments (`stroke`, round joins as one box per segment), bars and heatmap cells (`roundedRect`), points (ellipses), sectors (new kind, below), area (new kind, below), and labels (`draw(textLayout:)` through a layout cache). |

New analytic `VectorItem` kinds (`Shaders.metal` `compute2D`, Swift layout matched). They are
needed because baking a path per data change is too slow:

- **`annularSector`**: center, inner and outer radius, start and end angle, corner radius. Pie,
  donut and gauge. The SDF is a few `atan2`-free dot products against the two edge normals, with
  a bounding box tight to the sector's extent, not the full circle.
- **`areaSlice`**: one vertical strip from x0 to x1 between a top edge (y0 to y1) and a bottom edge
  (b0 to b1). An area is a run of these, one per decimated column, with an optional vertical
  gradient (two colours). The strips butt exactly: the SDF is evaluated only along the sloped
  edges, and the vertical edges are hard, so no seams show.

Every shape stays in its own small bounding box, so `compute2D`'s per-cell shape count stays low.
A 600 pt chart is about 2,400 line segments at worst after decimation, spread across its row of
cells.

**Scatter beyond about 5k visible points** switches to density: points are binned into a grid of
cells about 4 pt across, and the grid draws as a heatmap in the series colour with alpha by count.
This keeps the shape count bounded. It is a documented mode (`.pointDensity(.automatic)`) that a
story shows.

### 2. Theme: chart colours

`ThemeChartColors` lives in `Theme` beside `palette`, light and dark:

- `series[0…7]`: ordered categorical colours, built from the existing hues (blue, teal, orange,
  pink, purple, green, yellow, gray) and tuned so neighbours stay apart for common colour vision
  deficiencies, with ≥ 3:1 contrast against the grouped background and against `.glass(.popover)`
  in both modes. The `dataviz` skill's validator checks this.
- `sequential[0…6]` (heatmap, density) and `diverging[0…8]` (deltas, correlation).
- Roles: `chartGrid` (from `.separator` at lower alpha), `chartAxis` (`.tertiaryLabel`),
  `chartCrosshair`, `chartBrush` (`.selection` tint), and `chartPositive`/`chartNegative` for
  `StatTile` deltas.

Colours are referenced like hues: `.chart(2)`, `.chartRamp(.sequential, 0.4)`, resolved when drawn.
Charts never write a colour out (`DesignLintTests`). `DesignTokenExportTests` exports them as
`--mg-chart-1…8`, `--mg-chart-seq-*` and `--mg-chart-div-*`.

### 3. Retained API (`Sources/MetalGraphicsLib/RetainedModeUI/Charts`)

```swift
Chart {
  AreaMark(cpu, x: \.time, y: \.value).foregroundStyle(.chart(0).gradient)
  LineMark(cpu, x: \.time, y: \.value).interpolation(.monotone)
  RuleMark(y: 80).foregroundStyle(.chartNegative).annotation("limit")
}
.chartXScale(.time, domain: .follow(last: 60))      // streaming window
.chartYScale(.linear, domain: 0...100)
.chartLegend(.top)
.chartInteraction([.tooltip, .crosshair, .zoomX, .brushX, .legendToggle])
.chartAnimation(.spring())
.onBrush { range in … }
```

- `Chart` is a `UIRenderableElement`. Marks are lightweight descriptors (`@ChartContentBuilder`),
  not elements, so a chart is one element with one `render(_:_:)`.
- Invalidation, narrowest first: hover and crosshair redraw only. A domain change from zoom, pan or
  a streaming tick redraws the plot (the cached decimation is reused when the key matches). A data
  version bump decimates again, and only the tail for a stream. Only a new tick-label width
  re-lays out the gutters.
- The tooltip is the library's `Tooltip`/`.glass(.tooltip)`. Legend entries are `ToggleChip`-like
  rows with a series swatch, labelled by series name, so automation reaches them.
- Animated data changes: values morph by index under the given `UIAnimation`. Marks that appear or
  disappear fade and grow from the baseline. The chart wakes only while a morph runs.
- Presets on top of the grammar, as thin wrappers: `Sparkline(values)`,
  `StatTile(title, value, delta, spark:)` and `Gauge(value, in:, style: .radial | .linear)`.

### 4. Immediate API (`Sources/ImmediateUI/Widgets/Chart.swift`)

```swift
let r = ui.chart("cpu", .frame(height: 180)) { c in
  c.xScale(.time, follow: 60); c.yScale(0, 100)
  c.area(cpuStore, color: .chart(0), gradient: true)
  c.line(cpuStore, color: .chart(0), curve: .monotone)
  c.ruleY(80, color: .chartNegative, label: "limit")
  c.legend(.top)
}
if let p = r.hovered { … }          // series, index, x, y
if let range = r.brushed { … }
```

- Marks are recorded as flat `ChartMarkRow`s (`BitwiseCopyable`) in a `Column`. Data is passed by
  reference: a `ChartSeriesStore`, or an `UnsafeBufferPointer<Float>` for a value valid during the
  frame. It is never copied per frame.
- What a chart keeps across frames lives in a `Pool` by id: the zoomed domain, hidden series, the
  brush, animation from-values, and the decimation cache key and output. A steady frame finds the
  cache valid, emits about 2k primitives, and allocates nothing (`ImmediateChartTests`, added to the
  budget filter in the performance skill).
- Hit testing uses last frame's plot rect, as `ui.geometry` does.
- Labels go into the frame arena (`ImText`), never as a `String`.

### 5. Interaction details (both UIs)

| Interaction | Input | Result |
|---|---|---|
| Tooltip and crosshair | hover | Nearest x (lines and bars), nearest point (scatter, grid lookup) or sector; values of every visible series at that x |
| Zoom | scroll or pinch over the plot, ⌥ for y | Domain scales about the pointer, clamped to the data extent; double-click resets |
| Pan | drag with zoom active | Domain shifts; a stream stops following until reset |
| Brush | ⇧-drag, or drag when `.brushX` is the primary gesture | Range selection in the brush colour; `onBrush` / `r.brushed`; Esc clears |
| Legend toggle | click an entry; ⌥-click isolates | Series hidden, stacks and the y domain recomputed, animated |
| Keyboard | focus the chart, ←/→ | Moves the crosshair point by point (accessibility, and a way to test without a pointer) |

## Design board (phase 0, before Swift)

1. Add the tokens above, then `RECORD_TOKENS=1 swift test --filter DesignTokenExportTests`.
2. `DesignSystemWeb/src/components/charts.tsx` with SVG versions of `Chart` (with marks as
   children), `Sparkline`, `StatTile`, `Gauge`, `ChartLegend` and `ChartTooltip`. Add their CSS in
   `styles.css` (`var(--mg-*)` only), their `meta.mjs` entries, and their
   `.design-sync/previews/*.tsx`.
3. A **Charts** board on the "MetalGraphics Frosted Glass" canvas, light beside dark:
   - a specimen of each kind (multi-series line, stacked area, grouped and stacked bars, horizontal
     bars, histogram, scatter, bubble, heatmap, pie, donut, radial and linear gauge, sparkline);
   - states: rest, hover (crosshair and tooltip), brushing, a series hidden, zoomed, empty
     ("No data"), loading (shimmer on the plot), error;
   - a **Dashboard** composite: a row of `StatTile`s, then line, stacked bars, donut and heatmap on
     glass cards;
   - the measurements, named: plot padding, tick length, gutter rules, legend swatch, bar corner
     radius, line widths (1.5 data, 1 grid, 1 crosshair).
4. **Review gate:** you sign off the board, and then Swift matches it.

## Storybook

A new **Charts** group in both storybooks (`StoryGroup.charts`, retained and immediate), with the
same names, args and play functions in each, so `ParityTests` stay green.

| Component | Stories | Args (Controls) | Play |
|---|---|---|---|
| `LineChart` | Multi-series, Monotone, Step, With rule, Zoomed | series 1–8, points, curve, legend place, interactions | hover → tooltip shows "Series B · 42.0"; scroll → zoomed domain |
| `AreaChart` | Stacked, Normalized, Gradient | stacking, gradient | click legend "Series A" → hidden; expect the stack to recompute |
| `BarChart` | Grouped, Stacked, Horizontal, Negative values | orientation, stacking, corner radius | hover bar → tooltip |
| `Histogram` | Fixed bins, Automatic bins | bin rule, count | — |
| `ScatterChart` | Scatter, Bubble, Density (50k) | points, size encoding, density mode | hover → nearest point |
| `Heatmap` | Sequential, Diverging | ramp, rows × cols | hover cell |
| `PieChart` | Pie, Donut, With labels | inner radius, label place | hover sector → it lifts out |
| `Gauge` | Radial, Linear, Thresholds | value, range, thresholds | slider arg animates the value |
| `Sparkline` · `StatTile` | Up, Down, Flat | delta, points | — |
| `StreamingChart` | 1k/s into 100k, Paused | rate, window, decimation on/off | expect: frame stays under budget; inspector shows the decimated count |
| `Dashboard` | Light, Dark | — | hover across cards; brush the line → the bars filter |

Each story gets a golden, light and dark (`ComponentGoldenTests`). Data comes from deterministic
seeded fixtures (`Stories/ChartFixtures.swift` in each storybook), so goldens are stable.

## Live frame-stats panel

A **Frame stats** panel in the Demo (a dock panel). It plots frame ms (line plus area, a 16.7 ms
rule), drawn versus skipped frames (stacked bars per second), and wakes. The data comes from the
existing frame sink into a `ChartSeriesStore` sampled at 10 Hz.

Trade-off, named: while the panel is visible and unpaused, it keeps the window drawing at the
sample rate, so the app is not idle. It pauses when hidden or covered, and has a Pause toggle. It
does not perturb what it measures by more than one chart redraw per sample (to be measured and
noted).

## Automation (MCP)

- Commands, through the UI's own paths: `chart.inspect` (domain, visible series, hovered point,
  mark and decimated counts, brush), `chart.hover {x}`, `chart.setDomain`, `chart.resetZoom`,
  `chart.toggleSeries {name}` and `chart.brush {from,to}`, for both UIs. The Demo also gets
  `framestats.pause` and `framestats.inspect`.
- Labels: the chart by title (`.help`/label), legend entries by series name, and the tooltip's
  text readable in `inspect`.
- An `AppGraph` provider adds chart nodes (series, domain, counts).
- A line in `docs/Automation.md` and the app-control skill, a `Tools/smoke.py` check (open the
  Charts group, hover, toggle a series, read `chart.inspect`), and a `HeadlessAutomation` test.

## Tests

- **Core** (`MetalGraphicsCoreTests/Charts`): scales round-trip, nice ticks, time ticks across DST,
  decimation keeps every extremum and stays within 4 × width points, the incremental tail equals
  a full recompute, stacking and normalization, binning, and hit testing (nearest x, grid, sector
  angle wrap).
- **Shaders**: goldens for `annularSector` and `areaSlice` at awkward angles and sub-pixel widths,
  and a seam test (a flat area has no lines between slices).
- **Retained** (`UIHarness`): hover, tooltip, zoom, pan, brush, legend, keyboard, morph animation on
  the fake clock, and an invalidation check (hover causes no layout).
- **Immediate**: the same through the immediate harness, plus `ImmediateChartTests` (zero
  allocation in a steady frame and during a hover, release build).
- **Parity**: one spec through both UIs, with draw lists equal and goldens equal.
- **Performance**: a pass bench of 100k points with 1k appends per frame, decimation plus emission
  per frame in µs. Budget to confirm in phase 5: under 0.3 ms per chart on the CPU per streaming
  frame, under 50 µs for a steady dashboard chart. Run `Tools/bench/run.py --check` for
  frame-touching changes.

## Phases (one PR each)

| # | Phase | Lands |
|---|---|---|
| 0 | Board | Chart tokens in the theme, web components, the Charts board on the canvas. **Review gate.** |
| 1 | Core | `MetalGraphicsCore/Charts`: data, scales, ticks, layout, marks, stacking, binning, decimation, hit testing, renderer; `annularSector` and `areaSlice` kinds; core tests |
| 2 | Retained static | `Chart` and every mark, axes, legend, presets (`Sparkline`, `StatTile`, `Gauge`); Charts group in the Storybook with goldens |
| 3 | Retained interactive | Tooltip and crosshair, zoom, pan, brush, legend toggle, keyboard, animated changes; play functions |
| 4 | Immediate | `ui.chart` with everything from phases 2 and 3; Charts group in the ImmediateStorybook; budget and parity tests |
| 5 | Streaming | `ChartSeriesStore`, incremental decimation, density scatter, `StreamingChart` stories, pass bench and budgets |
| 6 | Showcase and automation | Dashboard story, Frame stats panel, `chart.*` commands, AppGraph provider, smoke check, `docs/Charts.md`, `Automation.md`, `Storybook.md` |

## Per-frame cost (target, to confirm)

- **Idle**: nothing. A chart with no hover, no stream and no animation causes no frame.
- **Hover**: one redraw of one chart. Hit testing is O(log n) for lines and bars and O(1) for the
  scatter grid. Nothing is re-laid out.
- **Streaming**: decimation of the new tail buckets only (O(new points)), then emitting O(width)
  primitives. GPU cost grows with plot width, not with data size.
- **Data change**: a full decimation, O(n), once per version.
- **Allocation**: none in a steady immediate frame. Retained allocates only when a mark list or a
  series is replaced.

## Settled details

- **Formatting:** axes and tooltips follow `Locale.current` for decimals, dates and times. The
  formatters are cached per locale, so no `String` is built per frame. Goldens and tests pin
  `en_US_POSIX`.
- **Card:** `Chart` is the plot, axes and legend only. Containers draw the glass card and the
  title, as with other components, and the Dashboard story composes cards around charts.
- **Pie and donut labels:** the percentage sits inside each slice large enough to hold it, and the
  names go in the legend. There are no leader lines.
- **Frame stats panel:** Demo only.

## Open questions

1. Export a chart as PNG/SVG from the Storybook (Source panel), or not now?

## Departures from the plan

- **One change, not six PRs**: built in one go, as asked, with no review gate after phase 0.
- **The board** is `DesignSystemWeb/boards/ChartsBoard.html`, a static page in the repo, not yet a
  board on the "MetalGraphics Frosted Glass" canvas.
- **The tooltip** is drawn by the engine (on `.glass(.tooltip)`, as the library's `Tooltip` looks),
  so both UIs draw it identically; the legend is each UI's own controls, so automation reaches its
  entries by label.
- **Drag**: a plain drag pans a zoomed chart and brushes otherwise; ⇧-drag always brushes.
- **Density** for a scatter switches by the series' size (over 5,000 points), not by the points in
  view.
- **Focus ring**: the immediate chart draws one when it has keyboard focus; the retained one does
  not (its canvas focus has no change notice), though its keys work after a click.
- **Frame Stats** counts every window's frames together, through the one frame sink.
- **The legend wraps** into rows when its entries do not fit; the board's legend is one row that
  clips. Found by a check in real windows: a donut's six entries wrapped letter by letter.
- **The StatTile title font** is the theme's `subheadline`/`title2`/`footnote` (11/17/10), not the
  board's 11/22 bold/10.
