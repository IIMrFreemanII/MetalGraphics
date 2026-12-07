---
name: app-control
description: Control and test MetalGraphics applications through their MCP automation bridge. Use for live or headless app inspection, control interaction, viewport workflows, screenshots, and native menu/file-dialog checks in Renderer, Editor, Demo, Storybook, or a client using MetalGraphicsAutomation.
---

# MetalGraphics app control

Use MCP for app interaction when the bridge is available. Headless is the default for retained UI, layout, input, and rendering verification. Use live mode for AppKit windows, native menus/dialogs, and visible presentation. Follow an explicitly requested mode.

## Connect

Build the server and the app you need from the repository root:

```sh
swift build --product MetalGraphicsMCP
swift build --product Renderer
```

The stdio server is `.build/debug/MetalGraphicsMCP`. The Codex registration command is:

```sh
codex mcp add metalgraphics -- "$PWD/.build/debug/MetalGraphicsMCP"
```

Register once. Check available MCP tools before adding configuration again. A client may need to reconnect its MCP servers after registration. For a session where those tools are unavailable, `Tools/mcp_client.py` provides a persistent stdio client using Python's standard library. Its `MCPClient.call` returns the full MCP result including `structuredContent`, `content` images, and `isError`.

Call `apps` first. Attach to the appropriate enabled session, or call `launch` with the absolute built executable path and `mode: "headless"` or `"live"`. `launch` returns a session ID, temporary working directory and app log. Headless sessions accept width, height, scale, and light/dark theme. They use isolated preferences. Running app instances remain distinguishable by session and PID.

## Inspect and act

1. Call `windows` and use the returned instance ID explicitly when more than one window exists.
2. Call `inspect` with a label/type filter and a useful limit. Use returned element IDs when labels repeat. Removed elements produce `stale_element`; inspect again before choosing a replacement.
3. Call `act` with action `click`, `type`, `key`, `drag`, or `scroll`. Target an element ID or exact label. Points use window content coordinates, with y down. Drag uses `to: [x,y]`; scroll uses `delta: [dx,dy]`. Key modifiers are `command`, `shift`, `option`, and `control`.
4. Use `batch` for an ordered sequence. Every action has `op`, such as `act`, `inspect`, `assert`, or `command`. The batch stops at the first error and returns its index and completed results. It does not roll back previous actions.
5. Check results using `inspect` or `assert` with an `expected` object. Request `capture` for visual questions. It returns PNG image content directly and supports an element crop. Optional absolute `reference` path and per-channel `tolerance` compare decoded pixels.

Labels come from a control's text, a text field's prompt, a list row's label, or, for an icon with no text of its own, its tooltip (`.help`). Dock tabs are named by their titles and text editors by their `label` (the chat composer is "Message"). When a label matches several elements, `type` narrows them first (`"type": "ListRow"`); then a control wins, then something that takes a press (or a tooltip-labelled icon), then a list row, over plain text, and nested wrappers resolve to the innermost; otherwise use the ID from `inspect`. `act` with action `pointer` and a `point` hovers (tooltips show after 0.6 s).

`python3 Tools/smoke.py` checks all four apps headless through MCP in about 4 s (`--app`, `--live`, `--build`, `--strict`); run it after changing an app's UI, commands or menus, and give a new feature a check there.

MCP is the fast path: a live click or key takes ~1 ms, `inspect` ~8 ms, a live capture ~250 ms and a headless one ~30 ms, against ~230 ms a click with `uidrive`. Keep one `Tools/mcp_client.py` process for a whole check. A live launch uses the user's real preferences (viewport options, dock layout): put back what a run changes.

Menu shortcuts work live and headless: `act` `key` with `command`/`control` runs the enabled menu item that has the shortcut (⌘D Duplicate, ⌘Z Undo, ⇧⌘S Save As…, ⌥⌘C Show/Hide Chat) and returns its `menu` path; otherwise the key reaches the window, as with real input. Headless, the request waits for the item: `completed`, or `modal` when it opened a panel; answer that with `native dialogs`/`dialog`, which work headless too. `"menu": false` sends it straight to the window. `native menus` lists shortcuts with their `modifiers`.

Typing inserts into the focused control. To replace a value, click the field, send key `a` with modifier `command`, then type. Use actual `act` interactions to verify buttons, fields and gizmos. Use registered `command` operations to prepare scene fixtures or inspect model state.

Responses distinguish input/layout completion from GPU completion. Use `wait: "gpu"` on an action or `capture` when the pixels matter. A live input response does not claim that WindowServer has presented the frame. Headless `step` advances the fake clock with `frames` and `dt`; bounded settling is available. Inspect `settled`/`idle` and timeouts instead of inserting fixed sleeps. Animated scenes may deliberately remain active.

## Renderer commands

Call `command` without a name to list what is registered; the list is the truth when it differs from this one. Renderer's window is a chat-centred studio: a title row (scene menu, Select/Move/Rotate/Scale, + Add), an icon rail (Outliner, Inspector, Lights, Shader, Renders), the viewport with glass overlays, and the Chat column. The rail's icons are clicked by their names (`label: "Lights"`); clicking the shown one folds the side to the rail.

Scene (`scene.*`), all on the shared document and its undo history:

- `inspect` returns the scene, `selectedIDs` (last is primary), `documentID`, `revision` and `viewportOptions` by viewport id (`shading`, `projection`, `grid`, `gizmos`, `hover`).
- `select` takes `id` or `ids`. `add` takes `shape` (`cube`, `sphere`, `plane`) and optional `id` and object fields. `duplicate`, `delete` (`id`), `undo`, `redo`.
- `transform`: `id` (defaults to the selection), `position`, `rotation` in degrees, `scale`, `color`, `name`; one `group` UUID makes repeated transforms one undo step (UI gestures already group).
- `renameObject` `{"id", "name"}`: one undo step; a taken name gets a number.
- Lights: `addLight` (`kind` directional/point/spot, optional `id`, `name`, `direction`, `position`, `color`, `intensity` 0–10000, `range`, `spotAngle` 1–89, `castsShadows`; at most 8), `updateLight` (`id` plus any of those, optional `group`), `removeLight` (`id`). `light` sets the sun's `direction`; `shadows` takes `enabled`.
- `applyPatch`: explicit-ID operations with `documentID` and `expectedRevision` from `inspect`, applied atomically. Schemas in [Automation.md](../../../docs/Automation.md).
- `save`, `open`: an absolute `path`.

Viewport and camera, routed to a viewport (`viewportID` from `camera.inspect`, optional with one viewport):

- `viewport.setShading` `{"shading": "lit|unlit|normals|wireframe|clay"}`, `viewport.setProjection` `{"projection": "perspective|orthographic"}`, `viewport.setOverlays` with any of `grid`, `gizmos`, `hover`.
- `view.snap` `{"axis": "+x|-x|+y|-y|+z|-z"}`: look down an axis at once.
- `camera.inspect`, `set` (`target`, `distance`, `yaw`, `pitch` in radians with pitch up to ±π/2, `projection`), `orbit`, `pan` (`delta`), `zoom` (`amount`), `look`, `fly`, `frame`.

Keys in the window: Q W E R pick the tool and ⌥1–⌥5 the shading wherever the focus is, unless a text field takes the letter; F frames with the viewport focused.

## Renderer chat

The Chat column runs Claude Code with the user's sign-in (`claude auth login`; never ask for tokens). Drive it with `chat.*`, the same paths the panel uses; each returns what `chat.inspect` does (title, mode, model, `running`, status, pending approval, the chats, every turn with its blocks):

- `chat.inspect` (optional `chatID`), `chat.new`, `chat.select` (`chatID`), `chat.rename` (`chatID`, `title`; no title restores the automatic one).
- `chat.send` `{"text", "references": ["mg://…"], "images": ["/abs.png"]}` starts a turn, or reaches the running one at its next step. Poll `chat.inspect` until `running` is false.
- `chat.stop`; `chat.mode` (`ask`, `auto`, `plan`); `chat.model` (an alias or ID, empty for the default).
- `chat.decide` (`allowOnce`, `allowForTurn`, `deny`) answers a pending approval; `chat.undo`, `chat.rewind`, `chat.runPlan` take a `turn` number.

A turn costs the user's Claude usage: send one only when the task needs it. More in [Automation.md](../../../docs/Automation.md#chat) and [Renderer.md](../../../docs/Renderer.md#chat-with-claude).

To test navigation through real input, use `act` with right-button `mouseDown`, `pointer` motion, and `keyDown`/`keyUp` for WASD/QE. Headless `step` advances held movement; release keys and the mouse in cleanup. Held inputs default to zero settling frames. Click and drag accept `modifiers` and `button`, so Command-click tests actual multi-selection. The viewport only flies while right mouse is captured; prompt typing must not move it.

## Native windows and dialogs

Live `window` supports open (scene ID), activate, resize (size), and close. `native` (live and headless) supports:

- `menus` to discover paths, enabled state and key equivalents.
- `menu` with `path: "File > Save Scene As…"` to invoke a menu (or press its shortcut with `act`). The response can be queued because its handler may open a modal loop.
- `dialogs` to inspect active native panels and their IDs.
- `dialog` with the discovered `dialog` ID, `response: "accept"` or `"cancel"`, and an absolute file `path` when choosing a file. Alert responses may use a button title.

Programmatic file selection requires the app's public `AutomationFileDialogs` integration. Inspect `canChooseURL` and the actual error for unsupported native surfaces. Renderer and Editor use the integration. Use bounded discovery polling for a queued native dialog. Inspect modal state before sending retained UI actions when a window is blocked.

## Lifecycle and failures

Close test processes through `session_close` when done. This tool closes processes launched by that MCP server. Attached app windows can be closed through the window action within the user's task. Temporary documents and logs remain available at the returned directory for inspection.

On timeout or disconnect, inspect the app/session and current state before retrying a mutation. Completed work may have taken effect. Reconnect by rediscovering the session. Report partial batch completion accurately. The traditional `uidrive` remains available for checking actual NSEvent translation or WindowServer behavior when that is the verification goal.

When reporting results, state live/headless mode, actual workflows checked, any unsupported surface, and measured timings only when measured. Use focused automated tests for reproducible regressions. See [Automation documentation](../../../docs/Automation.md) for the public integration and runnable Python example.
