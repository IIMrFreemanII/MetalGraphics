import * as React from "react";
import { MGRoot, Gauge } from "@metalgraphics/frosted-glass";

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

export const Radial = () => (
  <Both>
    <Row>
      <Gauge value={42} label="CPU" thresholds={[60, 85]} />
      <Gauge value={72} label="Disk" thresholds={[60, 85]} />
      <Gauge value={93} label="Memory" thresholds={[60, 85]} />
    </Row>
    <Gauge value={64} label="Load" />
  </Both>
);
export const Linear = () => (
  <Both>
    <Gauge style="linear" value={38} label="Battery" thresholds={[20, 50]} size={220} />
    <Gauge style="linear" value={91} label="Storage" thresholds={[60, 85]} size={220} />
    <Gauge style="linear" value={55} label="Progress" size={220} />
  </Both>
);
