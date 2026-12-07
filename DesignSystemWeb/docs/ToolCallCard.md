---
category: Chat
---

# ToolCallCard

A tool call on a card (radius 6, 0.5 pt border): a 28-tall header with a 12 px status glyph (spinner, warning dot, success check, destructive cross, secondary cross, tertiary dash), the mono name, a one-line summary, the duration and a chevron. Expanded, Arguments and Result as mono 11.5 blocks on `fill` (radius 5, padding 6).

Mirrors `ToolCallCard, ToolCallStatus` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `name` | string | The tool, in mono. |
| `summary` | string | One line. |
| `status` | "running" \| "waiting" \| "succeeded" \| "failed" \| "denied" \| "cancelled" |  |
| `duration` | string | Trailing caption. |
| `expanded` | boolean |  |
| `arguments` | string | Shown under Arguments. |
| `result` | string | Shown under Result. |
| `footer` | ReactNode | After the blocks. |
| `media` | ReactNode | Images or other media, before the footer. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<ToolCallCard
  expanded
  name="update_objects"
  summary="Cube → red"
  status="succeeded"
  duration="0.4s"
  arguments={'{ "id": "Cube", "color": "red" }'}
  result="1 object updated"
/>
```
