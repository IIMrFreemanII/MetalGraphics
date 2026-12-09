---
category: Chat
---

# InlinePrompt

A small popover for editing in place with an agent, on popover glass (radius 10, padding 8, at most 360 wide): a one-line instruction field and Send (bordered prominent); while running, the field is locked and a spinner, the status and Stop (bordered) show; a proposal shows a DiffView or a values card (title, then name, before, a chevron and after per row) over Accept (bordered prominent), Reject (bordered) and Open in Chat (borderless); once answered, "Accepted" or "Rejected" in secondary callout over the free field.

Mirrors `InlinePrompt, InlinePromptState` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `phase` | "idle" \| "running" \| "diff" \| "values" \| "accepted" \| "rejected" | Where the round trip is; the Swift InlinePromptState. |
| `placeholder` | string | What the empty field says. |
| `value` | string | The instruction typed so far; Send is off while empty. |
| `status` | string | What the agent is doing, while running. |
| `diff` | { file: string; lines: DiffLine[] } | The proposed source edit, for phase diff. |
| `values` | { title: string; rows: { name, before, after }[] } | The proposed values, for phase values. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<InlinePrompt
  phase="values"
  value="Make the cube red"
  values={{ title: "Cube", rows: [{ name: "color", before: "#808080", after: "#E03030" }] }}
/>
```
