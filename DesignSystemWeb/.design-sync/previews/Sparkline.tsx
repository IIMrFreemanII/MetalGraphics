import * as React from "react";
import { MGRoot, Sparkline } from "@metalgraphics/frosted-glass";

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

const a = walk(5, 20, 50, 30);
export const Lines = () => (
  <Both>
    <Row>
      <Sparkline values={a} />
      <Sparkline values={a} color={2} area />
      <Sparkline values={walk(9, 20, 40, 25)} color={3} width={140} height={36} area />
    </Row>
  </Both>
);
