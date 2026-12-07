---
category: Chat
---

# ReferenceChip

An 18-tall capsule (radius 4, padding 0 5) on its hue at 14% (24% on hover) with a 12 × 12 tile (radius 3) holding a bold 9 px white letter, a 4 gap and the label in callout (ellipsis past 180). `deleted` strikes the label on `fill` with `note` as its title; `renamed` titles it "Was “previous”". `removable` adds a trailing 8 px ✕.

Mirrors `ReferenceChip, ReferenceChipState` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `letter` | string |  |
| `hue` | palette hue name | As KindBadge. |
| `label` | string |  |
| `state` | "normal" \| "hover" \| "renamed" \| "deleted" |  |
| `previous` | string | The old name of a renamed reference. |
| `note` | string | Why a deleted reference is gone. |
| `removable` | boolean | A trailing ✕. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<div style={{ display: "flex", gap: 6 }}>
  <ReferenceChip letter="O" hue="badgeStruct" label="Cube" />
  <ReferenceChip letter="L" hue="badgeEnum" label="Key Light" state="hover" />
  <ReferenceChip letter="S" hue="badgeMethod" label="Scene.metal:40-80" removable />
</div>
```
