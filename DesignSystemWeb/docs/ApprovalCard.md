---
category: Chat
---

# ApprovalCard

A request for permission on a card with a 1 pt warning border (radius 6, padding 10): a headline title, the detail in secondary callout, then Allow (bordered prominent), Allow for This Turn (bordered) and Deny (bordered destructive). Once resolved, the buttons give way to "Allowed", "Allowed for this turn" or "Denied" in secondary callout.

Mirrors `ApprovalCard, ApprovalDecision` in MetalGraphics.

## Props

| Prop | Type | |
|---|---|---|
| `title` | string |  |
| `detail` | string |  |
| `resolved` | "allowOnce" \| "allowForTurn" \| "deny" | Replaces the buttons with the decision. |

Every component also takes `className` and `style`. Most take `state` (`"hover" | "pressed" | "focused" | "disabled"`) to draw a state without a pointer on it.

## Example

```jsx
<ApprovalCard title="Run swift build?" detail="The agent wants to run a shell command in the project folder." />
```
