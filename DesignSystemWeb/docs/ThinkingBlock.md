---
category: Chat
---

# ThinkingBlock

The model's reasoning, folded: a 22-tall header (chevron, then "Thinking…" while streaming, the summary, or "Thought") in italic secondary callout. Expanded, the text in secondary callout beside a 2 pt separator bar, padded 10; with no text, "No thinking text was shared." in the tertiary label.

Mirrors `ThinkingBlock` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `text` | string | The reasoning. |
| `streaming` | boolean | Shows "Thinking…". |
| `summary` | string | The header once it has finished. |
| `expanded` | boolean | Shows the body. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<ThinkingBlock expanded summary="Thought for 4 seconds" text="The cube is a mesh node; its material needs a new base colour." />
```
