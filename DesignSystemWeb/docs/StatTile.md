---
category: Charts
---

# StatTile

A figure on a card (radius 10): the title in the secondary label, the value large, its change as ▲ in success or ▼ in destructive, and an optional sparkline.

Mirrors `StatTile` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `title` | string |  |
| `value` | string | Formatted by the caller. |
| `delta` | number | Percent change; negative draws ▼. |
| `spark` | number[] | A sparkline at the trailing edge. |
| `width` | number |  |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<StatTile title="Requests" value="12.4k" delta={8.2} spark={[4, 6, 5, 8, 7, 10, 12]} width={200} />
```
