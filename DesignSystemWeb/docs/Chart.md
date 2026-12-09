---
category: Charts
---

# Chart

A marks grammar over shared scales and axes, drawn as inline SVG. Children are marks (`LineMark`, `AreaMark`, `BarMark`, `PointMark`, `RectMark`, `RuleMark`, `SectorMark`) and several can share one chart. Series take `--mg-chart-1…8` in order, heatmaps `--mg-chart-seq-*` or `--mg-chart-div-*`. Grid lines 1px separator, tick labels footnote in the tertiary label (no tick marks), line 1.5, bar radius 3 (top corners only), plot padding 8, donut inner radius 0.6, sector gap 1.5. `hoverIndex` draws the hover state: a crosshair, a dot per line and a tooltip card (radius 6, padding 6×8). `brush` selects an x range, `hidden` dims series in the legend, `state` shows empty, loading or error.

Mirrors `Chart { LineMark(...) } (retained) / ui.chart(...) (immediate) — Sources/MetalGraphicsLib/RetainedModeUI/Charts` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `width, height` | number | Outer size in px, legend included. |
| `data` | { name: string; values: number[] \| { x: number; y: number; size?: number }[] }[] | One entry per series; plain numbers take their index as x. |
| `categories` | string[] | Names for bands (bars), heatmap columns and sector slices. |
| `xScale` | "linear" \| "time" \| "band" | Bars always use a band scale. |
| `yDomain` | [number, number] | Fixed value range; nice numbers over the data when left out. |
| `legend` | "top" \| "bottom" \| "none" | A row of chips: an 8px swatch and the name. |
| `grid` | boolean | 1px separator lines at the ticks. |
| `hoverIndex` | number | Draw the hover state at this index. |
| `brush` | [number, number] | A selected x range, in data units. |
| `hidden` | string[] | Series hidden through the legend: dimmed chip, hollow swatch. |
| `state` | "ready" \| "empty" \| "loading" \| "error" | "No data", a shimmer bar over the plot, or a message. |
| `LineMark` | { series?, curve?: "linear" \| "monotone" \| "step" } | All series when `series` is left out. |
| `AreaMark` | { series?, stacking?: "none" \| "stacked" \| "normalized", gradient? } |  |
| `BarMark` | { series?, stacking?: "grouped" \| "stacked", orientation?: "vertical" \| "horizontal" } | A histogram is a BarMark over binned data. |
| `PointMark` | { series?, sizeScale?: [number, number] } | Scatter; a point with `size` is a bubble. |
| `RectMark` | { matrix: number[][], ramp?: "sequential" \| "diverging", rowLabels? } | A heatmap; `categories` label the columns. |
| `RuleMark` | { y: number, label?: string, color?: string } | A dashed horizontal line. |
| `SectorMark` | { innerRadius?: number } | Pie (0) or donut (0.6); slices are the first series, named by `categories`. Percentages inside slices over 8%. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<Chart width={360} height={200} xScale="time" hoverIndex={6}
  data={[
    { name: "CPU", values: [22, 31, 28, 44, 52, 47, 61, 58, 66] },
    { name: "Memory", values: [40, 41, 43, 42, 48, 50, 49, 55, 57] },
  ]}>
  <AreaMark series="CPU" gradient />
  <LineMark curve="monotone" />
  <RuleMark y={80} label="limit" />
</Chart>
```
