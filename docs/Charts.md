# Charts

Charts for both UIs: a marks grammar (line, area, bar, rect, point, rule, sector) over shared scales
and axes, drawn by one engine in `MetalGraphicsCore/Charts`. The retained `Chart` element and the
immediate `ui.chart` each own a `ChartEngine`, hand it their marks, size, pointer and clock, and
draw it into `Graphics2D`, so a chart looks and behaves the same in both, to the pixel. The design
and the decisions behind it: `docs/ChartsPlan.md`.

## Retained

```swift
Chart {
  AreaMark(cpu).gradient()
  LineMark(cpu).interpolation(.monotone)
  RuleMark(y: 80, label: "limit")
}
.chartXScale(.time, domain: .follow(60))   // a live window over the newest minute
.chartLegend(.top)
.chartInteractions(.all)                   // hover, zoom, pan, brush, legend, keys
.chartTitle("CPU")                          // its label to automation
.onBrush { range in … }
```

| Mark | Draws |
| --- | --- |
| `LineMark(series)` | a line; `.interpolation(.linear / .monotone / .step)`, `.lineWidth` |
| `AreaMark(series, stacking:)` | the area under it, or stacked (`.stacked`, `.normalized`); `.gradient()` fades it to clear |
| `BarMark(series, stacking:, orientation:, width:)` | a bar per category (with `.chartCategories`), side by side or stacked, vertical or horizontal; on a linear x, `width` data units wide (a histogram from `ChartBinning.bin`) |
| `PointMark(series)` | a dot per point; a bubble, sized by area, when the series has sizes; past 5,000 points in view, a density grid |
| `RectMark(matrix, ramp:)` | a heatmap's cells, in the theme's sequential or diverging ramp |
| `RuleMark(y:)`, `RuleMark(x:)` | a line across the plot, with an optional label |
| `SectorMark(series, innerRadius:)` | a pie's slices (a donut with a hole), named by `.chartCategories`; shares inside the slices with room, names in the legend |

Every mark takes `.series(i)` (its colour and legend entry; by default its data's order),
`.foregroundStyle(color)`, `.opacity`, `.cornerRadius`, `.symbolSize`, `.annotation`. The chart takes
`.chartXScale(type, domain:)`, `.chartYScale`, `.chartCategories`, `.chartSeriesNames`,
`.chartLegend(.top / .bottom / .none)`, `.chartInteractions`, `.chartAnimation(duration, appear:)`,
`.chartValueSuffix`, `.chartAxes(x:y:grid:)`, `.chartTitle`, and the callbacks `.onChartHover`,
`.onBrush`, `.onSeriesToggle`. `chart.update { … }` replaces the marks (a morph when they are the
same kinds). `ChartPlot` is the plot alone, without a legend.

Presets: `Sparkline(series, area:, size:)`, `StatTile(title, value:, delta:, spark:, width:)` (the
title, value and change on the left, a 72 × 32 sparkline found by the tile's title on the right, as
the board lays it out), `Gauge(value:, in:, style: .radial / .linear, thresholds:, label:)`.

The legend wraps its entries into rows where they would not fit the chart's width (a flow layout
in the retained UI, rows measured by `ChartEngine.legendNameWidth` in the immediate one). A
`.follow(span)` window starts at the first point and fills from the left until the data spans it,
then follows the last point. The brush is drawn under the marks, as on the board.

## Immediate

```swift
var config = ChartConfig()
config.xDomain = .follow(60)
config.legend = .top
config.interactions = .all
let r = ui.chart("CPU", .frame(height: 200), config: config) { c in
  c.area(cpu, gradient: true)
  c.line(cpu, curve: .monotone)
  c.rule(y: 80, label: "limit")
}
if let h = r.hovered { … }        // series, index, x, y
if r.brushChanged { … r.brushed }
```

`c.line`, `c.area`, `c.bar`, `c.point`, `c.rect`, `c.rule(y:)`, `c.rule(x:)`, `c.sector`, with the
retained marks' options as arguments. `ui.sparkline`, `ui.statTile` and `ui.gauge` are the presets.
The chart is a node of its own kind (`NodeKind.chart`); what it keeps across frames (its engine, the
zoom, hidden series, the brush, a morph) is in a pool slot by id. Its legend's entries are
`pressable`s labelled by series name. A zoomable chart takes the wheel before the scroll views round
it (`NodeFlags.takesWheel`).

## Data

- `ChartSeriesStore`: x, y and an optional size per point, in columns, owned by the app and read by
  reference. `append` is the cheap path; with a `capacity` the store is a ring that drops its oldest
  point. Changes are told apart: `version` moves on every change, `resetVersion` on all but an
  append, so a live chart decimates only what was appended. Stores tell their observers (a
  retained chart redraws); write them on the window's thread.
- `ChartMatrix`: a heatmap's rows × columns with their labels.
- `ChartSamples`: seeded data (walks, categories, a normal sample, clusters, a grid, a feed of
  100,000 points), what the storybooks, the Demo and the tests draw, so goldens never follow a
  random number.

## Colours

The theme's `chart` palette (`ThemeChartColors`), light and dark: eight series colours in order
(`.chart(i)`, wrapping round), and the `sequential` and `diverging` ramps (`.chartRamp(.sequential, t)`).
They resolve when drawn, like roles, so an appearance change rebuilds nothing. Exported to the web
as `--mg-chart-1…8`, `--mg-chart-seq-1…7`, `--mg-chart-div-1…9`. Grids are `.separator`, tick labels
`.tertiaryLabel`, the crosshair `.secondaryLabel`, the brush `.selection`, the tooltip
`.glass(.tooltip)`.

## Interaction

| Input | Does |
| --- | --- |
| Hover | Nearest x for lines, areas and bars (all visible series at it in the tooltip), nearest point for a scatter, the cell of a heatmap, the slice of a pie (lifted out) |
| Scroll, pinch | Zooms x about the pointer, within the data (`.zoomX`) |
| Drag | Pans a zoomed chart (`.panX`); otherwise, or with ⇧, brushes an x range (`.brushX`) |
| Double click | Resets the zoom and clears the brush |
| Legend click, ⌥-click | Hides or shows a series; shows only it (`.legendToggle`) |
| ←, →, Escape, =, −, 0 | Steps the hovered point, clears, zooms in, out, resets (`.keyboard`, after a click) |

A change of data (not an append) or of the hidden series morphs over `animationDuration` (0.35 s):
primitives of the same count move, others grow from the baseline.

## How it draws

`ChartEngine.prepare` rebuilds its primitives only when the marks, config, data, size or hidden
series changed, and its overlay (crosshair, tooltip, brush) only when the hover or brush did; `draw`
replays them. Lines are one analytic rounded box per segment (`Graphics2D.draw(stroke:)`), bars and
cells rounded rects, points ellipses, and two analytic shapes were added for charts:

- `draw(sector:)`, a ring's sector (`VectorItem.Kind.annularSector`): pies, donuts, gauges.
- `draw(areaSlice:)`, a vertical strip of an area between two sloped edges, with an optional
  gradient (`VectorItem.Kind.areaSlice`). Its vertical edges are hard and half open, so strips butt
  with no seam.

Neither is baked into the SDF atlas, so a live area or a morphing donut costs one item write each.

**Decimation** (`ChartDecimator`): a sorted series with more than two points per column in view is
thinned to the first, lowest, highest and last point of each column (M4): every peak survives, and at
most four points per pixel column are drawn, whatever the data. Columns sit on an absolute grid, so
when a window follows a live series at a constant span, the columns already made stay right and an
append folds in only the new points.

## Costs

- **Idle**: nothing. A chart with no hover, stream or morph causes no frame.
- **Hover**: one overlay rebuild and redraw; hit testing is a binary search on x (lines, bars), a
  band lookup (bars, heatmaps), an angle (pies), or a scan of the visible points (scatter).
- **Streaming**: decimation of the appended points only, O(new), then O(width) primitives. The GPU
  cost follows the plot's width, not the data's size.
- **A data change**: one full pass, O(n), once per version.
- **Allocation**: none in a steady immediate frame (`ImmediateChartTests`); text layouts are cached by
  string, tick labels by value.

## Automation

`chart.list`, `chart.inspect`, `chart.hover`, `chart.toggleSeries`, `chart.setZoom`, `chart.resetZoom`,
`chart.brush`, for retained and immediate charts alike, found by title in `ChartRegistry` and run on
their own thread (`docs/Automation.md` ▸ Charts). The Demo's *Frame Stats* page adds
`framestats.inspect` and `framestats.pause`.

## Storybook

The *Charts* group, in both storybooks with the same components, stories, args and play functions:
`LineChart`, `AreaChart`, `BarChart`, `Histogram`, `ScatterChart`, `Heatmap`, `PieChart`, `Gauge`,
`Sparkline`, `StatTile`, `StreamingChart` (100,000 points; *Live* appends 1,000 a frame for 240
frames, then holds still) and `Dashboard`. Stories pin numbers to en_US_POSIX and dates to UTC.

## Tests

- `MetalGraphicsLibTests/Charts/ChartEngineTests`: scales, ticks, the formatter's locale,
  decimation (extremes kept, the incremental pass equals a full one, a stream reads only its
  appends), stacks, bins, hover, the legend, zoom, brush, an unchanged update doing nothing, morphs,
  pies, the theme's colours.
- `ChartElementTests`: the retained chart through real pointer and key input, and a golden.
- `ImmediateUITests/ImmediateChartTests`: hover, the legend, the wheel taken before a scroll view,
  gauges, and no allocation in a steady frame (release builds).
- `StorybookTests/ChartAutomationTests`, `ImmediateStorybookTests/ChartStoryTests`: every story in
  light and dark, play functions, goldens, and the `chart.*` commands.
- `DemoTests/FrameStatsE2ETests`: the Frame Stats page samples, pauses and goes idle.
- `Sources/SmokeChecks`: the Storybooks' charts by label and command; the Demo's Frame Stats page.

## Web

`DesignSystemWeb/src/components/charts.tsx` has the web twins (`Chart` with its marks,
`Sparkline`, `StatTile`, `Gauge`), with their previews in `.design-sync/previews/`, and
`DesignSystemWeb/boards/ChartsBoard.html` is the Charts board: every kind and state, light beside
dark, the Dashboard composite and the measurements.

## Limits

- One x axis and one y axis; no secondary axis, no log x for bars.
- Stacked series are matched by point index, not by x.
- Monotone curves are drawn only for undecimated data; a decimated line is straight between points.
- Legend entries and the tooltip are not localized beyond the locale's numbers and dates.
- The Frame Stats page counts every window's frames together, its own redraws included.
