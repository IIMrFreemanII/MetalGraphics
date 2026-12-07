---
category: Chat
---

# PlanChecklist

A card (radius 6, padding 10) with a headline title and a "2 of 5" count in secondary caption, then rows at least 20 tall: a 12 px glyph (tertiary circle, accent dot, success check) and callout text (label; medium while in progress; secondary when completed).

Mirrors `PlanChecklist, PlanItem` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `title` | string | Default "Plan". |
| `items` | { text: string; status: "pending" \| "inProgress" \| "completed" }[] |  |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<PlanChecklist items={[
  { text: "Read Scene.metal", status: "completed" },
  { text: "Change the cube material", status: "completed" },
  { text: "Rebuild the shaders", status: "inProgress" },
  { text: "Check the render", status: "pending" },
]} />
```
