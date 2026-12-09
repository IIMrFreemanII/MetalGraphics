import * as React from "react";
import { MGRoot, Chart, LineMark, AreaMark, BarMark, PointMark, RectMark, RuleMark, SectorMark } from "@metalgraphics/frosted-glass";

// Each cell shows light and dark side by side: the design system is drawn in both.
const Both = ({ children, surface = "content", pad = 16 }: { children: React.ReactNode; surface?: "content" | "grouped" | "window" | "wallpaper"; pad?: number }) => (
  <div style={{ display: "flex" }}>
    {(["light", "dark"] as const).map((mode) => (
      <MGRoot
        key={mode}
        mode={mode}
        surface={surface === "wallpaper" ? "none" : surface}
        style={{ flex: "1 1 0", minWidth: 0, padding: pad, display: "flex", flexDirection: "column", alignItems: "flex-start", gap: 10 }}
      >
        {children}
      </MGRoot>
    ))}
  </div>
);
const Row = ({ children }: { children: React.ReactNode }) => <div style={{ display: "flex", gap: 12, alignItems: "center", flexWrap: "wrap" }}>{children}</div>;
// A small seeded generator: the previews are the same every render.
const seeded = (seed: number) => () => ((seed = (seed * 16807) % 2147483647) / 2147483647);
const walk = (seed: number, n: number, start: number, step: number, lo = 0, hi = 100) => {
  const r = seeded(seed);
  let v = start;
  return Array.from({ length: n }, () => ((v = Math.max(lo, Math.min(hi, v + (r() - 0.5) * step))), Math.round(v * 10) / 10));
};

const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug"];
const cpu = walk(3, 24, 40, 30);
const mem = walk(7, 24, 55, 14, 20, 90);
const lines = [{ name: "CPU", values: cpu }, { name: "Memory", values: mem }, { name: "Disk", values: walk(11, 24, 25, 10, 5, 60) }];
const stack = [
  { name: "Web", values: [30, 34, 38, 36, 44, 48, 52, 50] },
  { name: "API", values: [20, 22, 21, 26, 28, 27, 31, 33] },
  { name: "Jobs", values: [10, 12, 15, 11, 14, 16, 15, 18] },
];
const r = seeded(21);
const scatter = [
  { name: "Group A", values: Array.from({ length: 24 }, (_, i) => ({ x: 10 + i * 3 + r() * 6, y: 20 + i * 1.6 + r() * 18 })) },
  { name: "Group B", values: Array.from({ length: 24 }, (_, i) => ({ x: 8 + i * 3 + r() * 6, y: 70 - i * 1.4 + r() * 16 })) },
];
const bubbles = [{ name: "Regions", values: Array.from({ length: 12 }, (_, i) => ({ x: 8 + i * 7 + r() * 5, y: 20 + r() * 60, size: 5 + r() * 95 })) }];
const grid = Array.from({ length: 5 }, (_, i) => Array.from({ length: 8 }, (_, j) => Math.round(Math.abs(Math.sin(i * 1.3 + j * 0.7)) * 100)));

export const Lines = () => (
  <Both>
    <Chart width={330} height={190} hoverIndex={14} data={lines}>
      <LineMark curve="monotone" />
      <RuleMark y={80} label="limit" />
    </Chart>
    <Chart width={330} height={150} hidden={["Disk"]} brush={[6, 12]} data={lines}>
      <LineMark curve="step" />
    </Chart>
  </Both>
);
export const Areas = () => (
  <Both>
    <Chart width={330} height={180} categories={months} data={stack}>
      <AreaMark stacking="stacked" />
    </Chart>
    <Chart width={330} height={180} categories={months} data={stack}>
      <AreaMark stacking="normalized" />
    </Chart>
  </Both>
);
export const Bars = () => (
  <Both>
    <Chart width={330} height={180} categories={months} data={stack}>
      <BarMark stacking="grouped" />
    </Chart>
    <Chart width={330} height={180} categories={months} data={stack}>
      <BarMark stacking="stacked" />
    </Chart>
    <Chart width={330} height={190} categories={["Mon", "Tue", "Wed", "Thu", "Fri"]} data={[{ name: "Builds", values: [12, 19, 7, 15, 22] }]} legend="none">
      <BarMark orientation="horizontal" />
    </Chart>
  </Both>
);
export const Points = () => (
  <Both>
    <Chart width={330} height={190} data={scatter}>
      <PointMark />
    </Chart>
    <Chart width={330} height={190} data={bubbles}>
      <PointMark sizeScale={[4, 16]} />
    </Chart>
  </Both>
);
export const Heatmap = () => (
  <Both>
    <Chart width={330} height={170} categories={["A", "B", "C", "D", "E", "F", "G", "H"]} data={[]}>
      <RectMark matrix={grid} rowLabels={["Mon", "Tue", "Wed", "Thu", "Fri"]} />
    </Chart>
    <Chart width={330} height={170} categories={["A", "B", "C", "D", "E", "F", "G", "H"]} data={[]}>
      <RectMark ramp="diverging" matrix={grid.map((row) => row.map((v) => v - 50))} rowLabels={["Mon", "Tue", "Wed", "Thu", "Fri"]} />
    </Chart>
  </Both>
);
export const Sectors = () => (
  <Both>
    <Row>
      <Chart width={200} height={200} categories={["Swift", "Metal", "Docs", "Tests"]} data={[{ name: "Share", values: [46, 24, 18, 12] }]}>
        <SectorMark innerRadius={0.6} />
      </Chart>
      <Chart width={200} height={200} legend="bottom" categories={["Swift", "Metal", "Docs", "Tests"]} data={[{ name: "Share", values: [46, 24, 18, 12] }]}>
        <SectorMark innerRadius={0} />
      </Chart>
    </Row>
  </Both>
);
export const States = () => (
  <Both>
    <Chart width={330} height={140} state="empty" data={lines}><LineMark /></Chart>
    <Chart width={330} height={140} state="loading" data={lines}><LineMark /></Chart>
    <Chart width={330} height={140} state="error" data={lines}><LineMark /></Chart>
  </Both>
);
