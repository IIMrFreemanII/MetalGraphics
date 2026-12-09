---
category: Charts
---

# Sparkline

A line with no axes, for a row or a tile. Monotone curve, 1.5 wide, in a series colour; optionally filled below with a fading gradient.

Mirrors `Sparkline` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `values` | number[] |  |
| `width, height` | number | 96 × 28 by default. |
| `color` | number | Series colour index, 0 to 7. |
| `area` | boolean | Fill below the line. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<Sparkline values={[3, 5, 4, 8, 7, 11, 9, 14]} color={2} area />
```
