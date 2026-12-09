---
category: Charts
---

# Gauge

One value in a range: a 270° radial arc with the value inside, or a linear bar with its label and value above. Thresholds split the range into zones and the fill takes success, warning or destructive as the value crosses them; without thresholds it is the first series colour.

Mirrors `Gauge` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `value, min, max` | number | min 0 and max 100 by default. |
| `style` | "radial" \| "linear" | Radial by default. |
| `thresholds` | number[] | Zone boundaries in value units, e.g. [60, 85]. |
| `label` | string |  |
| `size` | number | Radial: the box side (120). Linear: the width (200). |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<Gauge value={72} thresholds={[60, 85]} label="Disk" />
```
