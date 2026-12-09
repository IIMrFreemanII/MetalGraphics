import { React, cx, type Common } from "../react";
import { Glass } from "./foundation";

// Charts: a marks grammar (line, area, bar, rect, point, rule, sector) over shared scales and axes,
// drawn as inline SVG. Mirrors `Chart { LineMark(...) }` (MetalGraphicsLib/RetainedModeUI/Charts) and
// `ui.chart(...)`. Every colour is a token: series are `--mg-chart-1…8`, ramps `--mg-chart-seq-*` and
// `--mg-chart-div-*`.

export type ChartPoint = { x: number; y: number; size?: number };
export type ChartSeries = { name: string; values: number[] | ChartPoint[] };
export type ChartScaleKind = "linear" | "time" | "band";
export type ChartCurve = "linear" | "monotone" | "step";
export type ChartState = "ready" | "empty" | "loading" | "error";

/** Series colour `i` (0-based), wrapping after eight. */
export const seriesColor = (i: number) => `var(--mg-chart-${(i % 8) + 1})`;

// ── Marks: descriptors the Chart reads from its children; they draw nothing themselves. ──────────

export interface LineMarkProps {
  /** One series by name; all of them when left out. */
  series?: string;
  curve?: ChartCurve;
}
export interface AreaMarkProps {
  series?: string;
  stacking?: "none" | "stacked" | "normalized";
  /** Fade the fill from the series colour to clear. */
  gradient?: boolean;
}
export interface BarMarkProps {
  series?: string;
  stacking?: "grouped" | "stacked";
  orientation?: "vertical" | "horizontal";
}
export interface PointMarkProps {
  series?: string;
  /** Radius range in px for points that carry a `size` (a bubble chart). */
  sizeScale?: [number, number];
}
export interface RectMarkProps {
  /** Rows of cells, row 0 on top. The chart's `categories` label the columns. */
  matrix: number[][];
  ramp?: "sequential" | "diverging";
  rowLabels?: string[];
}
export interface RuleMarkProps {
  y: number;
  label?: string;
  /** A colour role name; the destructive tint when left out. */
  color?: string;
}
export interface SectorMarkProps {
  /** 0 is a pie, 0.6 the default donut, as a fraction of the radius. */
  innerRadius?: number;
}

export const LineMark = (_: LineMarkProps): null => null;
export const AreaMark = (_: AreaMarkProps): null => null;
export const BarMark = (_: BarMarkProps): null => null;
export const PointMark = (_: PointMarkProps): null => null;
export const RectMark = (_: RectMarkProps): null => null;
export const RuleMark = (_: RuleMarkProps): null => null;
export const SectorMark = (_: SectorMarkProps): null => null;

// ── Helpers ─────────────────────────────────────────────────────────────────────────────────────

const PAD = 8; // plot padding
const LEGEND_H = 24;
const CHAR_W = 6; // JetBrains Mono at 10px
const f = (n: number) => (Math.round(n * 100) / 100).toString();

function points(s: ChartSeries): ChartPoint[] {
  return (s.values as Array<number | ChartPoint>).map((v, i) => (typeof v === "number" ? { x: i, y: v } : v));
}

export function formatValue(v: number): string {
  const a = Math.abs(v);
  if (a >= 1e6) return `${f(v / 1e6)}M`;
  if (a >= 1e4) return `${f(v / 1e3)}k`;
  return Number.isInteger(v) ? String(v) : f(v).toString();
}

function formatTime(v: number): string {
  const m = Math.floor(v) % 1440;
  const h = Math.floor(m / 60);
  return `${String(h).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;
}

/** 1, 2, 5 × 10ⁿ steps covering [lo, hi]. */
function niceTicks(lo: number, hi: number, count = 5): number[] {
  if (!(hi > lo)) return [lo];
  const raw = (hi - lo) / count;
  const mag = Math.pow(10, Math.floor(Math.log10(raw)));
  const norm = raw / mag;
  const step = (norm < 1.5 ? 1 : norm < 3.5 ? 2 : norm < 7.5 ? 5 : 10) * mag;
  const out: number[] = [];
  for (let t = Math.ceil(lo / step) * step; t <= hi + step * 1e-6; t += step) out.push(Math.round(t / step) * step);
  return out;
}

function niceDomain(lo: number, hi: number): [number, number] {
  if (!(hi > lo)) return [lo, lo + 1];
  const t = niceTicks(lo, hi);
  const step = t.length > 1 ? t[1] - t[0] : hi - lo;
  return [Math.floor(lo / step) * step, Math.ceil(hi / step) * step];
}

/** A path through `pts` with the given curve (monotone: a cubic Hermite that never overshoots). */
function linePath(pts: Array<[number, number]>, curve: ChartCurve): string {
  if (pts.length === 0) return "";
  let d = `M${f(pts[0][0])} ${f(pts[0][1])}`;
  if (curve === "step") {
    for (let i = 1; i < pts.length; i++) d += `H${f(pts[i][0])}V${f(pts[i][1])}`;
    return d;
  }
  if (curve === "linear" || pts.length < 3) {
    for (let i = 1; i < pts.length; i++) d += `L${f(pts[i][0])} ${f(pts[i][1])}`;
    return d;
  }
  const n = pts.length;
  const dx: number[] = [];
  const m: number[] = [];
  for (let i = 0; i < n - 1; i++) {
    dx.push(pts[i + 1][0] - pts[i][0]);
    m.push((pts[i + 1][1] - pts[i][1]) / (dx[i] || 1));
  }
  const t: number[] = [m[0]];
  for (let i = 1; i < n - 1; i++) t.push(m[i - 1] * m[i] <= 0 ? 0 : (m[i - 1] + m[i]) / 2);
  t.push(m[n - 2]);
  for (let i = 0; i < n - 1; i++) {
    if (m[i] === 0) {
      t[i] = 0;
      t[i + 1] = 0;
      continue;
    }
    const a = t[i] / m[i];
    const b = t[i + 1] / m[i];
    const s = a * a + b * b;
    if (s > 9) {
      const k = 3 / Math.sqrt(s);
      t[i] = k * a * m[i];
      t[i + 1] = k * b * m[i];
    }
  }
  for (let i = 0; i < n - 1; i++) {
    const h = dx[i] / 3;
    d += `C${f(pts[i][0] + h)} ${f(pts[i][1] + t[i] * h)} ${f(pts[i + 1][0] - h)} ${f(pts[i + 1][1] - t[i + 1] * h)} ${f(pts[i + 1][0])} ${f(pts[i + 1][1])}`;
  }
  return d;
}

/** A bar with radius `r` on its top corners only (`top` is the value end, in any direction). */
function barPath(x: number, y: number, w: number, h: number, r: number, end: "top" | "right"): string {
  r = Math.max(0, Math.min(r, w / 2, h / 2));
  if (end === "top") {
    return `M${f(x)} ${f(y + h)}V${f(y + r)}Q${f(x)} ${f(y)} ${f(x + r)} ${f(y)}H${f(x + w - r)}Q${f(x + w)} ${f(y)} ${f(x + w)} ${f(y + r)}V${f(y + h)}Z`;
  }
  return `M${f(x)} ${f(y)}H${f(x + w - r)}Q${f(x + w)} ${f(y)} ${f(x + w)} ${f(y + r)}V${f(y + h - r)}Q${f(x + w)} ${f(y + h)} ${f(x + w - r)} ${f(y + h)}H${f(x)}Z`;
}

/** An annular sector from angle a0 to a1 (radians, 0 at 12 o'clock, clockwise), with an angular pad per edge. */
function sectorPath(cx0: number, cy0: number, r0: number, r1: number, a0: number, a1: number, gap: number): string {
  const pt = (r: number, a: number): [number, number] => [cx0 + r * Math.sin(a), cy0 - r * Math.cos(a)];
  const padO = gap / 2 / r1;
  const padI = r0 > 0 ? gap / 2 / r0 : 0;
  const o0 = a0 + padO;
  const o1 = Math.max(o0, a1 - padO);
  const large = o1 - o0 > Math.PI ? 1 : 0;
  const [ox0, oy0] = pt(r1, o0);
  const [ox1, oy1] = pt(r1, o1);
  if (r0 <= 0) return `M${f(cx0)} ${f(cy0)}L${f(ox0)} ${f(oy0)}A${f(r1)} ${f(r1)} 0 ${large} 1 ${f(ox1)} ${f(oy1)}Z`;
  const i0 = a0 + padI;
  const i1 = Math.max(i0, a1 - padI);
  const [ix0, iy0] = pt(r0, i0);
  const [ix1, iy1] = pt(r0, i1);
  const largeI = i1 - i0 > Math.PI ? 1 : 0;
  return `M${f(ox0)} ${f(oy0)}A${f(r1)} ${f(r1)} 0 ${large} 1 ${f(ox1)} ${f(oy1)}L${f(ix1)} ${f(iy1)}A${f(r0)} ${f(r0)} 0 ${largeI} 0 ${f(ix0)} ${f(iy0)}Z`;
}

const rampVar = (ramp: "sequential" | "diverging", t: number) => {
  const n = ramp === "sequential" ? 7 : 9;
  const i = Math.max(0, Math.min(n - 1, Math.round(t * (n - 1))));
  return `var(--mg-chart-${ramp === "sequential" ? "seq" : "div"}-${i + 1})`;
};

type MarkEl = { kind: string; props: any };
function readMarks(children: React.ReactNode): MarkEl[] {
  const out: MarkEl[] = [];
  React.Children.forEach(children, (c) => {
    if (!React.isValidElement(c)) return;
    const t = c.type as unknown;
    const kind =
      t === LineMark ? "line" : t === AreaMark ? "area" : t === BarMark ? "bar" : t === PointMark ? "point" : t === RectMark ? "rect" : t === RuleMark ? "rule" : t === SectorMark ? "sector" : "";
    if (kind) out.push({ kind, props: c.props });
  });
  return out;
}

// ── Chart ───────────────────────────────────────────────────────────────────────────────────────

export interface ChartProps extends Omit<Common, "state"> {
  width?: number;
  height?: number;
  data?: ChartSeries[];
  categories?: string[];
  xScale?: ChartScaleKind;
  yDomain?: [number, number];
  legend?: "top" | "bottom" | "none";
  grid?: boolean;
  /** Draws the hover state without a pointer: a crosshair, a dot per line and the tooltip card. */
  hoverIndex?: number;
  /** A selected x range, in data units. */
  brush?: [number, number];
  /** Series hidden through the legend. */
  hidden?: string[];
  state?: ChartState;
}

export function Chart({
  width = 360,
  height = 200,
  data = [],
  categories,
  xScale = "linear",
  yDomain,
  legend = "top",
  grid = true,
  hoverIndex,
  brush,
  hidden = [],
  state = "ready",
  className,
  style,
  children,
}: ChartProps) {
  const uid = React.useId().replace(/:/g, "");
  const marks = readMarks(children);
  const kinds = new Set(marks.map((m) => m.kind));
  const sector = marks.find((m) => m.kind === "sector");
  const rect = marks.find((m) => m.kind === "rect");
  const barMark = marks.find((m) => m.kind === "bar");
  const horizontal = barMark?.props.orientation === "horizontal";
  const isBand = !!barMark || xScale === "band";

  // Legend entries: the slices of a sector chart, else the series (the hidden ones too).
  const legendItems: Array<{ name: string; color: string }> = sector
    ? (categories ?? []).map((n, i) => ({ name: n, color: seriesColor(i) }))
    : rect
      ? []
      : data.map((s, i) => ({ name: s.name, color: seriesColor(i) }));
  const legendH = legend === "none" || legendItems.length === 0 ? 0 : LEGEND_H;
  const svgH = height - legendH;

  const visible = data.map((s, i) => ({ s, i })).filter(({ s }) => !hidden.includes(s.name));
  const pick = (name?: string) => (name ? visible.filter(({ s }) => s.name === name) : visible);

  const legendEl =
    legendH > 0 ? (
      <div className="mg-chart__legend" style={{ height: legendH }}>
        {legendItems.map((it) => {
          const off = hidden.includes(it.name);
          return (
            <span key={it.name} className="mg-chart__chip" data-hidden={off ? "" : undefined}>
              <span className="mg-chart__swatch" style={off ? { boxShadow: `inset 0 0 0 1.5px ${it.color}` } : { background: it.color }} />
              <span className="mg-chart__chip-label">{it.name}</span>
            </span>
          );
        })}
      </div>
    ) : null;

  const frame = (inner: React.ReactNode) => (
    <div className={cx("mg-chart", className)} style={{ width, height, ...style }} data-state={state}>
      {legend === "top" && legendEl}
      <div className="mg-chart__plot" style={{ height: svgH }}>
        {inner}
      </div>
      {legend === "bottom" && legendEl}
    </div>
  );

  if (state !== "ready" || (data.length === 0 && !rect)) {
    const st = state === "ready" ? "empty" : state;
    return frame(
      <>
        {st === "loading" && (
          <>
            <div className="mg-chart__skeleton">
              {[0.35, 0.55, 0.8, 0.5, 0.65, 0.4].map((h, i) => (
                <span key={i} style={{ height: `${h * 100}%` }} />
              ))}
            </div>
            <div className="mg-chart__shimmer" />
          </>
        )}
        {st === "empty" && <div className="mg-chart__message">No data</div>}
        {st === "error" && (
          <div className="mg-chart__message" data-kind="error">
            <span aria-hidden>⚠</span> Couldn’t load data
          </div>
        )}
      </>,
    );
  }

  // Sector charts draw no axes.
  if (sector) {
    const s0 = visible[0]?.s ?? data[0];
    const vals = s0 ? points(s0).map((p) => p.y) : [];
    const total = vals.reduce((a, b) => a + Math.max(0, b), 0) || 1;
    const inner = Math.max(0, Math.min(0.95, sector.props.innerRadius ?? 0.6));
    const R = Math.max(0, Math.min(width, svgH) / 2 - PAD);
    const cxp = width / 2;
    const cyp = svgH / 2;
    let a = 0;
    const slices = vals.map((v, i) => {
      const frac = Math.max(0, v) / total;
      const a0 = a;
      a += frac * Math.PI * 2;
      return { i, frac, a0, a1: a };
    });
    const labelR = inner > 0 ? R * (1 + inner) / 2 : R * 0.65;
    return frame(
      <svg width={width} height={svgH} role="img" aria-label="Chart">
        {slices.map(({ i, frac, a0, a1 }) => (
          <path key={i} d={sectorPath(cxp, cyp, R * inner, R, a0, a1, 1.5)} fill={seriesColor(i)} />
        ))}
        {slices
          .filter((sl) => sl.frac >= 0.08)
          .map((sl) => {
            const am = (sl.a0 + sl.a1) / 2;
            return (
              <text key={sl.i} className="mg-chart__slice-label" x={cxp + labelR * Math.sin(am)} y={cyp - labelR * Math.cos(am)} textAnchor="middle" dominantBaseline="central">
                {Math.round(sl.frac * 100)}%
              </text>
            );
          })}
      </svg>,
    );
  }

  // Heatmap: a band scale each way.
  if (rect) {
    const matrix: number[][] = rect.props.matrix;
    const rows = matrix.length;
    const cols = Math.max(0, ...matrix.map((r) => r.length));
    const rowLabels: string[] = rect.props.rowLabels ?? matrix.map((_, i) => String(i + 1));
    const left = Math.max(...rowLabels.map((l) => l.length), 1) * CHAR_W + PAD + 6;
    const bottom = categories ? 18 : 0;
    const pw = width - left - PAD;
    const ph = svgH - PAD - bottom - PAD;
    const flat = matrix.flat();
    const lo = Math.min(...flat);
    const hi = Math.max(...flat);
    const ramp: "sequential" | "diverging" = rect.props.ramp ?? "sequential";
    const cw = pw / Math.max(cols, 1);
    const ch = ph / Math.max(rows, 1);
    const norm = (v: number) => {
      if (ramp === "diverging") {
        const m = Math.max(Math.abs(lo), Math.abs(hi)) || 1;
        return (v / m + 1) / 2;
      }
      return hi > lo ? (v - lo) / (hi - lo) : 0;
    };
    return frame(
      <svg width={width} height={svgH} role="img" aria-label="Chart">
        {matrix.map((row, r) =>
          row.map((v, c) => (
            <rect key={`${r}-${c}`} x={left + c * cw + 0.5} y={PAD + r * ch + 0.5} width={Math.max(0, cw - 1)} height={Math.max(0, ch - 1)} rx={2} fill={rampVar(ramp, norm(v))} />
          )),
        )}
        {rowLabels.map((l, r) => (
          <text key={l + r} className="mg-chart__tick" x={left - 6} y={PAD + r * ch + ch / 2} textAnchor="end" dominantBaseline="central">
            {l}
          </text>
        ))}
        {categories?.map((l, c) => (
          <text key={l + c} className="mg-chart__tick" x={left + c * cw + cw / 2} y={PAD + ph + 12} textAnchor="middle">
            {l}
          </text>
        ))}
      </svg>,
    );
  }

  // ── Cartesian ───────────────────────────────────────────────────────────────────────────────
  const ptsOf = (s: ChartSeries) => points(s);
  const nCats = Math.max(categories?.length ?? 0, ...data.map((s) => s.values.length));
  const areaMarks = marks.filter((m) => m.kind === "area");
  const barMarks = marks.filter((m) => m.kind === "bar");
  const ruleMarks = marks.filter((m) => m.kind === "rule");
  const normalized = areaMarks.some((m) => m.props.stacking === "normalized");
  const areaStacked = areaMarks.some((m) => m.props.stacking === "stacked" || m.props.stacking === "normalized");
  const barStacked = barMarks.some((m) => m.props.stacking === "stacked");

  // Y extent over everything drawn.
  let yLo = 0;
  let yHi = 0;
  let any = false;
  const grow = (v: number) => {
    if (!any) {
      yLo = v;
      yHi = v;
      any = true;
    } else {
      yLo = Math.min(yLo, v);
      yHi = Math.max(yHi, v);
    }
  };
  for (const m of marks) {
    if (m.kind === "line" || m.kind === "point") pick(m.props.series).forEach(({ s }) => ptsOf(s).forEach((p) => grow(p.y)));
  }
  if (areaMarks.length) {
    for (const m of areaMarks) {
      const list = pick(m.props.series);
      if (normalized) continue;
      if (m.props.stacking === "stacked") {
        for (let i = 0; i < nCats; i++) grow(list.reduce((t, { s }) => t + (ptsOf(s)[i]?.y ?? 0), 0));
      } else list.forEach(({ s }) => ptsOf(s).forEach((p) => grow(p.y)));
      grow(0);
    }
  }
  if (barMarks.length) {
    grow(0);
    for (const m of barMarks) {
      const list = pick(m.props.series);
      if (m.props.stacking === "stacked") for (let i = 0; i < nCats; i++) grow(list.reduce((t, { s }) => t + (ptsOf(s)[i]?.y ?? 0), 0));
      else list.forEach(({ s }) => ptsOf(s).forEach((p) => grow(p.y)));
    }
  }
  ruleMarks.forEach((m) => grow(m.props.y));
  if (!any) grow(0);
  let [dLo, dHi] = normalized ? [0, 1] : yDomain ?? niceDomain(yLo, yHi);
  if (!(dHi > dLo)) dHi = dLo + 1;
  const yTicks = normalized ? [0, 0.25, 0.5, 0.75, 1] : niceTicks(dLo, dHi);
  const fmtY = (v: number) => (normalized ? `${Math.round(v * 100)}%` : formatValue(v));

  // X extent.
  let xLo = Infinity;
  let xHi = -Infinity;
  data.forEach((s) => ptsOf(s).forEach((p) => ((xLo = Math.min(xLo, p.x)), (xHi = Math.max(xHi, p.x)))));
  if (!isFinite(xLo)) [xLo, xHi] = [0, 1];
  if (xHi === xLo) xHi = xLo + 1;
  const xPad = kinds.has("point") && !kinds.has("line") && !kinds.has("area") ? (xHi - xLo) * 0.04 : 0;
  xLo -= xPad;
  xHi += xPad;

  // Layout: a gutter on the left for value (or category) labels, a row below for the others.
  const catLabel = (i: number) => categories?.[i] ?? String(i + 1);
  const xLabel = (v: number) => (xScale === "time" ? formatTime(v) : categories && Number.isInteger(v) ? catLabel(v) : formatValue(v));
  const gutterLabels = horizontal ? Array.from({ length: nCats }, (_, i) => catLabel(i)) : yTicks.map(fmtY);
  const left = Math.max(...gutterLabels.map((l) => l.length), 1) * CHAR_W + PAD + 6;
  const bottom = 18;
  const pL = left;
  const pT = PAD;
  const pW = width - left - PAD;
  const pH = svgH - PAD - bottom;
  const pB = pT + pH;

  const valPos = (v: number) => pB - ((v - dLo) / (dHi - dLo)) * pH; // vertical value axis
  const valPosH = (v: number) => pL + ((v - dLo) / (dHi - dLo)) * pW; // horizontal value axis
  const xPos = (x: number) => (isBand ? pL + ((x + 0.5) / Math.max(nCats, 1)) * pW : pL + ((x - xLo) / (xHi - xLo)) * pW);
  const bandW = pW / Math.max(nCats, 1);
  const bandH = pH / Math.max(nCats, 1);

  const xTicks: number[] = isBand
    ? Array.from({ length: nCats }, (_, i) => i)
    : (() => {
        const t = niceTicks(xLo, xHi, Math.max(2, Math.floor(pW / 70)));
        return categories ? t.filter(Number.isInteger) : t;
      })();

  const hover = hoverIndex !== undefined && hoverIndex >= 0 && hoverIndex < nCats ? hoverIndex : undefined;
  let hoverX = 0;
  if (hover !== undefined) {
    const firstPts = visible[0] ? ptsOf(visible[0].s) : [];
    hoverX = isBand ? xPos(hover) : xPos(firstPts[hover]?.x ?? hover);
  }

  const els: React.ReactNode[] = [];
  let key = 0;

  // Grid and axis labels.
  const gridEls: React.ReactNode[] = [];
  if (horizontal) {
    yTicks.forEach((t) => {
      const x = valPosH(t);
      if (grid) gridEls.push(<line key={`g${key++}`} className="mg-chart__grid" x1={x} x2={x} y1={pT} y2={pB} />);
      gridEls.push(
        <text key={`t${key++}`} className="mg-chart__tick" x={x} y={pB + 12} textAnchor="middle">
          {fmtY(t)}
        </text>,
      );
    });
    for (let i = 0; i < nCats; i++)
      gridEls.push(
        <text key={`c${key++}`} className="mg-chart__tick" x={pL - 6} y={pT + i * bandH + bandH / 2} textAnchor="end" dominantBaseline="central">
          {catLabel(i)}
        </text>,
      );
  } else {
    yTicks.forEach((t) => {
      const y = valPos(t);
      if (grid) gridEls.push(<line key={`g${key++}`} className="mg-chart__grid" x1={pL} x2={pL + pW} y1={y} y2={y} />);
      gridEls.push(
        <text key={`t${key++}`} className="mg-chart__tick" x={pL - 6} y={y} textAnchor="end" dominantBaseline="central">
          {fmtY(t)}
        </text>,
      );
    });
    xTicks.forEach((t) =>
      gridEls.push(
        <text key={`x${key++}`} className="mg-chart__tick" x={xPos(t)} y={pB + 12} textAnchor="middle">
          {isBand ? catLabel(t) : xLabel(t)}
        </text>,
      ),
    );
  }
  els.push(...gridEls);

  // Brush sits behind the marks.
  if (brush && !horizontal) {
    const x0 = Math.max(pL, Math.min(xPos(brush[0]), xPos(brush[1])));
    const x1 = Math.min(pL + pW, Math.max(xPos(brush[0]), xPos(brush[1])));
    els.push(<rect key="brush" className="mg-chart__brush" x={x0} y={pT} width={Math.max(0, x1 - x0)} height={pH} />);
    els.push(<line key="b0" className="mg-chart__brush-edge" x1={x0} x2={x0} y1={pT} y2={pB} />, <line key="b1" className="mg-chart__brush-edge" x1={x1} x2={x1} y1={pT} y2={pB} />);
  }

  const defs: React.ReactNode[] = [];
  const clipId = `${uid}-clip`;
  defs.push(
    <clipPath key="clip" id={clipId}>
      <rect x={pL} y={pT - 2} width={pW} height={pH + 4} />
    </clipPath>,
  );

  // Marks in order.
  marks.forEach((m, mi) => {
    if (m.kind === "area") {
      const list = pick(m.props.series);
      const stacking: string = m.props.stacking ?? "none";
      const base = new Array<number>(nCats).fill(0);
      list.forEach(({ s, i }) => {
        const p = ptsOf(s);
        const tops: Array<[number, number]> = [];
        const bots: Array<[number, number]> = [];
        for (let k = 0; k < p.length; k++) {
          let lo = stacking === "none" ? 0 : base[k];
          let hi = lo + p[k].y;
          if (stacking === "normalized") {
            const tot = list.reduce((t, { s: o }) => t + (ptsOf(o)[k]?.y ?? 0), 0) || 1;
            hi = lo + p[k].y / tot;
          }
          if (stacking !== "none") base[k] = hi;
          tops.push([xPos(p[k].x), valPos(hi)]);
          bots.push([xPos(p[k].x), valPos(lo)]);
        }
        const d = `${linePath(tops, "linear")}${bots
          .slice()
          .reverse()
          .map(([x, y]) => `L${f(x)} ${f(y)}`)
          .join("")}Z`;
        const gid = `${uid}-a${mi}-${i}`;
        if (m.props.gradient)
          defs.push(
            <linearGradient key={gid} id={gid} x1="0" x2="0" y1="0" y2="1">
              <stop offset="0" stopColor={seriesColor(i)} stopOpacity={0.45} />
              <stop offset="1" stopColor={seriesColor(i)} stopOpacity={0.02} />
            </linearGradient>,
          );
        els.push(<path key={`a${mi}-${i}`} d={d} clipPath={`url(#${clipId})`} fill={m.props.gradient ? `url(#${gid})` : seriesColor(i)} fillOpacity={m.props.gradient ? 1 : stacking === "none" ? 0.25 : 0.85} />);
      });
    } else if (m.kind === "bar") {
      const list = pick(m.props.series);
      const stacked = m.props.stacking === "stacked";
      const hz = m.props.orientation === "horizontal";
      const groupN = stacked ? 1 : Math.max(list.length, 1);
      const inner = (hz ? bandH : bandW) * 0.7;
      const barT = Math.max(1, (inner - (groupN - 1) * 2) / groupN);
      const base = new Array<number>(nCats).fill(0);
      list.forEach(({ s, i }, gi) => {
        ptsOf(s).forEach((p, k) => {
          const lo = stacked ? base[k] : 0;
          const hi = lo + p.y;
          if (stacked) base[k] = hi;
          const topMost = !stacked || list.every(({ s: o }, oi) => oi <= gi || !(ptsOf(o)[k]?.y > 0));
          if (hz) {
            const y0 = pT + k * bandH + (bandH - inner) / 2 + (stacked ? 0 : gi * (barT + 2));
            const x0 = valPosH(lo);
            const x1 = valPosH(hi);
            els.push(
              <path key={`b${mi}-${i}-${k}`} d={topMost ? barPath(x0, y0, Math.max(0, x1 - x0), barT, 3, "right") : `M${f(x0)} ${f(y0)}h${f(x1 - x0)}v${f(barT)}h${f(-(x1 - x0))}Z`} fill={seriesColor(i)} />,
            );
          } else {
            const x0 = pL + k * bandW + (bandW - inner) / 2 + (stacked ? 0 : gi * (barT + 2));
            const yA = valPos(lo);
            const yB = valPos(hi);
            els.push(
              <path key={`b${mi}-${i}-${k}`} d={topMost ? barPath(x0, yB, barT, Math.max(0, yA - yB), 3, "top") : `M${f(x0)} ${f(yB)}h${f(barT)}v${f(yA - yB)}h${f(-barT)}Z`} fill={seriesColor(i)} />,
            );
          }
        });
      });
    } else if (m.kind === "line") {
      pick(m.props.series).forEach(({ s, i }) => {
        const pts = ptsOf(s).map((p): [number, number] => [xPos(p.x), valPos(p.y)]);
        els.push(<path key={`l${mi}-${i}`} className="mg-chart__line" d={linePath(pts, m.props.curve ?? "linear")} stroke={seriesColor(i)} />);
      });
    } else if (m.kind === "point") {
      const [r0, r1] = m.props.sizeScale ?? [3, 14];
      const sizes = visible.flatMap(({ s }) => ptsOf(s).map((p) => p.size ?? 0));
      const smax = Math.max(...sizes, 0);
      pick(m.props.series).forEach(({ s, i }) => {
        ptsOf(s).forEach((p, k) => {
          const r = p.size !== undefined && smax > 0 ? r0 + Math.sqrt(p.size / smax) * (r1 - r0) : 3.5;
          els.push(<circle key={`p${mi}-${i}-${k}`} cx={xPos(p.x)} cy={valPos(p.y)} r={r} fill={seriesColor(i)} fillOpacity={p.size !== undefined ? 0.6 : 0.85} stroke={seriesColor(i)} strokeWidth={p.size !== undefined ? 1 : 0} />);
        });
      });
    } else if (m.kind === "rule") {
      const y = valPos(m.props.y);
      const color = m.props.color ? `var(--mg-color-${m.props.color.replace(/([a-z0-9])([A-Z])/g, "$1-$2").toLowerCase()})` : "var(--mg-color-destructive)";
      els.push(<line key={`r${mi}`} className="mg-chart__rule" x1={pL} x2={pL + pW} y1={y} y2={y} stroke={color} />);
      if (m.props.label)
        els.push(
          <text key={`rt${mi}`} className="mg-chart__rule-label" x={pL + pW - 4} y={y - 4} textAnchor="end" fill={color}>
            {m.props.label}
          </text>,
        );
    }
  });

  // Hover: crosshair, a dot per line, the tooltip card.
  let tip: React.ReactNode = null;
  if (hover !== undefined) {
    if (horizontal) {
      const y = pT + hover * bandH + bandH / 2;
      els.push(<line key="ch" className="mg-chart__crosshair" x1={pL} x2={pL + pW} y1={y} y2={y} />);
    } else els.push(<line key="ch" className="mg-chart__crosshair" x1={hoverX} x2={hoverX} y1={pT} y2={pB} />);
    marks
      .filter((m) => m.kind === "line" || m.kind === "point")
      .forEach((m, mi) =>
        pick(m.props.series).forEach(({ s, i }) => {
          const p = ptsOf(s)[hover];
          if (p) els.push(<circle key={`d${mi}-${i}`} className="mg-chart__dot" cx={xPos(p.x)} cy={valPos(p.y)} r={4} fill={seriesColor(i)} />);
        }),
      );
    const rows = visible.map(({ s, i }) => ({ name: s.name, color: seriesColor(i), value: ptsOf(s)[hover]?.y }));
    const firstX = visible[0] ? ptsOf(visible[0].s)[hover]?.x : hover;
    const head = categories?.[hover] ?? (firstX !== undefined ? xLabel(firstX) : "");
    const rowsW = Math.max(...rows.map((r) => r.name.length + String(r.value === undefined ? "" : formatValue(r.value)).length), head.length) * 7 + 44;
    const flip = (horizontal ? pL + pW / 2 : hoverX) + 12 + rowsW > width - 4;
    const tx = horizontal ? pL + 12 : flip ? hoverX - 12 : hoverX + 12;
    tip = (
      <Glass role="tooltip" radius={6} className="mg-chart__tooltip" style={{ left: tx, top: pT + 4, transform: flip && !horizontal ? "translateX(-100%)" : undefined }}>
        <div className="mg-chart__tooltip-head">{head}</div>
        {rows.map((r) => (
          <div key={r.name} className="mg-chart__tooltip-row">
            <span className="mg-chart__swatch" style={{ background: r.color }} />
            <span className="mg-chart__tooltip-name">{r.name}</span>
            <span className="mg-chart__tooltip-value">{r.value === undefined ? "" : formatValue(r.value)}</span>
          </div>
        ))}
      </Glass>
    );
  }

  return frame(
    <>
      <svg width={width} height={svgH} role="img" aria-label="Chart">
        <defs>{defs}</defs>
        {els}
      </svg>
      {tip}
    </>,
  );
}

// ── Sparkline ───────────────────────────────────────────────────────────────────────────────────

/** A line with no axes. Mirrors `Sparkline`. */
export function Sparkline({
  values,
  width = 96,
  height = 28,
  color = 0,
  area = false,
  className,
  style,
}: Common & { values: number[]; width?: number; height?: number; color?: number; area?: boolean }) {
  const uid = React.useId().replace(/:/g, "");
  const lo = Math.min(...values);
  const hi = Math.max(...values);
  const span = hi > lo ? hi - lo : 1;
  const pad = 2;
  const pts = values.map((v, i): [number, number] => [pad + (i / Math.max(values.length - 1, 1)) * (width - pad * 2), height - pad - ((v - lo) / span) * (height - pad * 2)]);
  const d = linePath(pts, "monotone");
  const c = seriesColor(color);
  return (
    <svg className={cx("mg-sparkline", className)} width={width} height={height} style={style} role="img" aria-label="Sparkline">
      {area && pts.length > 0 && (
        <>
          <defs>
            <linearGradient id={`${uid}-g`} x1="0" x2="0" y1="0" y2="1">
              <stop offset="0" stopColor={c} stopOpacity={0.4} />
              <stop offset="1" stopColor={c} stopOpacity={0.02} />
            </linearGradient>
          </defs>
          <path d={`${d}L${f(pts[pts.length - 1][0])} ${height}L${f(pts[0][0])} ${height}Z`} fill={`url(#${uid}-g)`} />
        </>
      )}
      <path className="mg-chart__line" d={d} stroke={c} />
    </svg>
  );
}

// ── StatTile ────────────────────────────────────────────────────────────────────────────────────

/** A figure on a card, with its change and a sparkline. Mirrors `StatTile`. */
export function StatTile({
  title,
  value,
  delta,
  spark,
  width,
  className,
  style,
}: Common & { title: string; value: string; delta?: number; spark?: number[]; width?: number }) {
  const up = (delta ?? 0) >= 0;
  return (
    <div className={cx("mg-stat-tile", className)} style={{ width, ...style }}>
      <div className="mg-stat-tile__text">
        <div className="mg-stat-tile__title">{title}</div>
        <div className="mg-stat-tile__value">{value}</div>
        {delta !== undefined && (
          <div className="mg-stat-tile__delta" data-trend={up ? "up" : "down"}>
            {up ? "▲" : "▼"} {Math.abs(delta)}%
          </div>
        )}
      </div>
      {spark && <Sparkline values={spark} width={72} height={32} color={0} area />}
    </div>
  );
}

// ── Gauge ───────────────────────────────────────────────────────────────────────────────────────

/** One value within a range, as a 270° arc or a bar. Mirrors `Gauge`. */
export function Gauge({
  value,
  min = 0,
  max = 100,
  style: gaugeStyle = "radial",
  thresholds,
  label,
  size,
  className,
  boxStyle: rootStyle,
}: Omit<Common, "style"> & { value: number; min?: number; max?: number; style?: "radial" | "linear"; thresholds?: number[]; label?: string; size?: number; boxStyle?: React.CSSProperties }) {
  const kind: "radial" | "linear" = gaugeStyle === "linear" ? "linear" : "radial";
  const t = Math.max(0, Math.min(1, (value - min) / (max - min || 1)));
  const zones = thresholds && thresholds.length ? [...thresholds].sort((a, b) => a - b) : [];
  const zone = zones.filter((z) => value >= z).length;
  const palette = ["var(--mg-color-success)", "var(--mg-color-warning)", "var(--mg-color-destructive)"];
  const color = zones.length === 0 ? seriesColor(0) : palette[Math.min(2, Math.round((zone / zones.length) * 2))];
  const shown = formatValue(value);
  if (kind === "linear") {
    const w = size ?? 200;
    return (
      <div className={cx("mg-gauge mg-gauge--linear", className)} style={{ width: w, ...rootStyle }}>
        <div className="mg-gauge__row">
          <span className="mg-gauge__label">{label}</span>
          <span className="mg-gauge__value">{shown}</span>
        </div>
        <div className="mg-gauge__bar" role="meter" aria-valuenow={value} aria-valuemin={min} aria-valuemax={max}>
          <span style={{ width: `${t * 100}%`, background: color }} />
          {zones.map((z) => (
            <i key={z} style={{ left: `${((z - min) / (max - min || 1)) * 100}%` }} />
          ))}
        </div>
      </div>
    );
  }
  const S = size ?? 120;
  const sw = 10;
  const r = (S - sw) / 2 - 2;
  const c = S / 2;
  const a0 = (-135 * Math.PI) / 180;
  const sweep = (270 * Math.PI) / 180;
  const pt = (a: number): [number, number] => [c + r * Math.sin(a + Math.PI), c - r * Math.cos(a + Math.PI)];
  const arc = (from: number, to: number) => {
    const [x0, y0] = pt(from);
    const [x1, y1] = pt(to);
    return `M${f(x0)} ${f(y0)}A${r} ${r} 0 ${to - from > Math.PI ? 1 : 0} 1 ${f(x1)} ${f(y1)}`;
  };
  return (
    <div className={cx("mg-gauge mg-gauge--radial", className)} style={{ width: S, height: S, ...rootStyle }} role="meter" aria-valuenow={value} aria-valuemin={min} aria-valuemax={max}>
      <svg width={S} height={S}>
        <path className="mg-gauge__track" d={arc(a0, a0 + sweep)} strokeWidth={sw} />
        {t > 0 && <path d={arc(a0, a0 + sweep * t)} fill="none" stroke={color} strokeWidth={sw} strokeLinecap="round" />}
      </svg>
      <div className="mg-gauge__center">
        <div className="mg-gauge__value">{shown}</div>
        <div className="mg-gauge__label">{label}</div>
      </div>
    </div>
  );
}
