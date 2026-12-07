---
category: Chat
---

# ChatMessage

One message of a conversation: a subheadline semibold secondary title with a caption detail trailing. `user` sits on `fill` (radius 10, padding 10), `assistant` has no background (horizontal padding 10), `system` is a centred tertiary callout with no header; `dimmed` is half opacity.

Mirrors `ChatMessage, ChatRole` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `role` | "user" \| "assistant" \| "system" |  |
| `title` | string | The sender's name. |
| `detail` | string | Trailing caption: a time, a model. |
| `dimmed` | boolean | Opacity 0.5. |
| `children` | ReactNode | The message body. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<ChatMessage role="user" title="You" detail="10:42">
  Make the cube red.
</ChatMessage>
```
