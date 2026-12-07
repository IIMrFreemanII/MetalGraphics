---
category: Chat
---

# DiffView

A file's change on a card (radius 6): a 28-tall mono title with `actions` trailing, then mono 11.5 lines about 16 tall with old and new line numbers and a +/− marker. Added is `success` at 14%, removed `destructive` at 14%, a hunk header `fill` in the secondary label. Past `maxVisibleLines`, a borderless "Show N more lines" button.

Mirrors `DiffView, DiffLine` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `title` | string | Usually a path. |
| `lines` | { kind: "context" \| "added" \| "removed" \| "hunk"; text: string; oldLine?: number; newLine?: number }[] |  |
| `maxVisibleLines` | number | Default 40. |
| `actions` | ReactNode | Trailing buttons. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<DiffView
  title="Scene.metal"
  actions={<Button variant="bordered">Revert</Button>}
  lines={[
    { kind: "hunk", text: "@@ -40,3 +40,3 @@ fragment float4 sceneFragment" },
    { kind: "context", text: "  float3 n = normalize(in.normal);", oldLine: 40, newLine: 40 },
    { kind: "removed", text: "  float3 base = float3(1, 1, 1);", oldLine: 41 },
    { kind: "added", text: "  float3 base = float3(0.9, 0.1, 0.1);", newLine: 41 },
  ]}
/>
```
