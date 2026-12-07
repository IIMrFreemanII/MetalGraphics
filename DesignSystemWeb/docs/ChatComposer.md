---
category: Chat
---

# ChatComposer

The message box: a card on `contentBackground` (radius 10, padding 8, 0.5 pt border; `targeted` a 1.5 pt accent border) with an optional caption notice, an attachments row, a 1 to 8 line editor (static here) and a 28-tall bar with `accessories` left and Send right (bordered prominent, disabled unless `canSend`); while `running`, Stop (bordered) comes before it.

Mirrors `ChatComposer` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `running` | boolean | Shows Stop. |
| `canSend` | boolean | Enables Send. |
| `notice` | string | A caption line above. |
| `targeted` | boolean | A 1.5 pt accent border. |
| `attachments` | ReactNode | Chips above the editor. |
| `accessories` | ReactNode | Left of the bar. |
| `placeholder` | string |  |
| `value` | string | The text, drawn static. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<ChatComposer
  canSend
  value="Why is the cube dark?"
  attachments={<ReferenceChip letter="O" hue="badgeStruct" label="Cube" removable />}
/>
```
