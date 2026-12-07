---
category: Chat
---

# MentionPopup

The @-mention picker on popover glass (radius 10, 300 wide, at most 260 tall, scrolling): group headers in secondary caption (padding 8 4), rows of `ListRow` with a `KindBadge`, the selected one prominent. With no items, "No matches" in the tertiary label.

Mirrors `MentionPopup, MentionItem` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `items` | { id: string; group: string; letter: string; hue: string; label: string; detail?: string }[] |  |
| `selectedId` | string | The row drawn prominent. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<MentionPopup selectedId="light" items={[
  { id: "cube", group: "Objects", letter: "O", hue: "badgeStruct", label: "Cube" },
  { id: "light", group: "Lights", letter: "L", hue: "badgeEnum", label: "Key Light", detail: "Directional" },
  { id: "scene", group: "Shaders", letter: "S", hue: "badgeMethod", label: "Scene.metal" },
]} />
```
