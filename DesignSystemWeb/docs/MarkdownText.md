---
category: Chat
---

# MarkdownText

Markdown as the chat shows it: paragraphs, headings, lists (one nesting level), fenced code (mono on `fill`, radius 5, padding 8), inline code, bold, italic, links and quotes with a 2 pt separator bar. A styled link takes its hue, medium weight, no underline; hovered it underlines; struck it is line-through in the secondary label. An unstyled link is the accent, underlined.

Mirrors `MarkdownText, MarkdownLinkStyle` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `markdown` | string | The source. |
| `links` | Record<string, { hue: string; struck?: boolean; help?: string }> | Style per URL; `hue` is a palette hue name, `help` a tooltip. |
| `hoveredLink` | string | The URL drawn as hovered. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<MarkdownText
  markdown={"## Result\n\nI set **Cube** to red in [Scene.metal](file:Scene.metal); `update_objects` succeeded.\n\n- Cube\n- Key Light"}
  links={{ "file:Scene.metal": { hue: "badgeStruct" } }}
/>
```
