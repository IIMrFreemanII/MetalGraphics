---
category: Chat
---

# ChoiceCard

A question from an agent with the answers it offers, on a card with a 1 pt accent border (radius 6, padding 10, gap 8): the question in headline, "Choose one" or "Choose any" in tertiary subheadline, the options as ListRows (26 tall, 38 with a description under the label; picked rows use the selection style), an optional Other field (placeholder "Other…"), then Submit (bordered prominent, right-aligned) which stays disabled until a choice or text exists. Once resolved, only the question and "Answered: A, B" (typed text in curly quotes) or "Cancelled" in secondary callout remain.

Mirrors `ChoiceCard, ChoiceOption, ChoiceAnswer, ChoiceResolution` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `question` | string |  |
| `options` | { label: string; description?: string }[] | Two to four answers. |
| `allowOther` | boolean | Adds the Other text field. |
| `multiSelect` | boolean | "Choose any" instead of "Choose one". |
| `selected` | string[] | Labels drawn picked (static). |
| `otherText` | string | Text in the Other field. |
| `resolved` | { answered: { choices: string[]; text?: string } } \| "cancelled" | Replaces the options with the answer. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<ChoiceCard question="Which style should the button use?" options={[{ label: "Bordered" }, { label: "Prominent", description: "Filled with the accent" }]} selected={["Bordered"]} allowOther />
```
