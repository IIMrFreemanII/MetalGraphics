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

Typing inserts into the focused control. To replace a value, click the field, send key `a` with modifier `command`, then type. Use actual `act` interactions to verify buttons, fields and gizmos. Use registered `command` operations to prepare scene fixtures or inspect model state.

Responses distinguish input/layout completion from GPU completion. Use `wait: "gpu"` on an action or `capture` when the pixels matter. A live input response does not claim that WindowServer has presented the frame. Headless `step` advances the fake clock with `frames` and `dt`; bounded settling is available. Inspect `settled`/`idle` and timeouts instead of inserting fixed sleeps. Animated scenes may deliberately remain active.

## Renderer commands

Call `command` without a name to discover registered operations. Renderer includes `scene.inspect`, `scene.select`, `scene.add`, `scene.transform`, `scene.light`, `scene.shadows`, `scene.undo`, `scene.redo`, `scene.save`, `scene.open`, `scene.duplicate`, `scene.delete`, and camera operations.

`scene.transform` accepts object `id` (defaults to selection), `position`, `rotation` in degrees, `scale`, `color`, and `name`. Supply one `group` UUID for a gesture's repeated transforms when using commands. UI gestures already group their undo. File commands take an explicit absolute `path`. `camera.inspect` discovers per-viewport IDs; camera commands take `viewportID` when multiple views exist. Camera yaw/pitch use radians.

## Renderer agent requests

Renderer handles Ask Agent submissions automatically through the selected installed, signed-in Codex or Claude Code CLI. Do not start a second consumer or ask the user to return to chat for each submission. Inspect progress, terminal results, and the frozen `agent: {provider, model}` selection through MCP. Provider and model are separate settings; Codex and Claude are connected. Claude uses `claude auth login`; do not ask for tokens or copy credentials. The Ask Agent Provider and Model pickers change future submissions immediately; existing requests retain their original selection. Model options use Codex’s local cache plus Provider default and Custom… (Model ID). Claude offers Sonnet, Opus, Haiku, Provider default, and Custom…; models require access on the user’s Claude account. Use actual picker interactions for UI switching tests, and preserve existing queued/running request selections. Future adapters implement `SceneAgentBackend` and register in `SceneAgentBackends` with a corresponding available entry in `SceneAgentCatalog`, keeping queue/validation/undo shared. Never substitute a different provider or feed Claude model IDs to Codex. For external/manual queue handling or deterministic tests, launch the app with `METALGRAPHICS_AGENT_AUTOMATIC=0` in the app/server environment; this does not disable MCP. Automatic handling also works headlessly and without the MCP endpoint enabled. Configuration and sign-in guidance are in [Renderer.md](../../../docs/Renderer.md#ask-an-agent).

When the user asks you to handle a request manually, discover `agent.requests` through `command` and claim the intended queued request using `agent.claim` with `requestID` and a descriptive `consumer`. The returned scene, `selectedIDs`, camera, documentID, and revision are frozen at submission. Use these IDs to resolve “this” or “these”; current selection may have changed. Respect existing claims. In automatic mode queued requests wait for the single provider worker; in external mode they wait for a client. Never duplicate an already running request.

Submit all edits for the request through `agent.apply` with `requestID`, `claimToken`, `operations`, and a short result `message`. This is a single atomic undo step. Do not substitute `batch` or several `scene.transform` calls: those can partially apply and bypass request cancellation/conflict checks. `agent.fail` reports an inability to fulfill a claimed request. Cancellation or `scene_conflict` ends that attempt; inspect the changed state and explain the conflict rather than silently rebasing the captured request. The user can submit a new request. Every queued request retains its submission revision, so an earlier successful request can invalidate later queued snapshots too. An identical completion retry is idempotent.

For direct edits without a queued request, `scene.inspect` supplies `documentID` and scene `revision`; `scene.applyPatch` accepts those as `documentID` and `expectedRevision` plus explicit-ID operations. Headless `automationRevision` tracks transport operations separately. `scene.select` accepts `ids` for multi-selection. Patch schemas and examples are in [Automation.md](../../../docs/Automation.md).

To test navigation through real input, use `act` with right-button `mouseDown`, `pointer` motion, and `keyDown`/`keyUp` for WASD/QE. Headless `step` advances held movement; release keys and the mouse in cleanup. Held inputs default to zero settling frames. Click and drag accept `modifiers` and `button`, so Command-click tests actual multi-selection. The viewport only flies while right mouse is captured; prompt typing must not move it.

## Native windows and dialogs

Live `window` supports open (scene ID), activate, resize (size), and close. `native` supports:

- `menus` to discover paths, enabled state and key equivalents.
- `menu` with `path: "File > Save Scene As…"` to invoke a menu. The response can be queued because its handler may open a modal loop.
- `dialogs` to inspect active native panels and their IDs.
- `dialog` with the discovered `dialog` ID, `response: "accept"` or `"cancel"`, and an absolute file `path` when choosing a file. Alert responses may use a button title.

Programmatic file selection requires the app's public `AutomationFileDialogs` integration. Inspect `canChooseURL` and the actual error for unsupported native surfaces. Renderer and Editor use the integration. Use bounded discovery polling for a queued native dialog. Inspect modal state before sending retained UI actions when a window is blocked.

## Lifecycle and failures

Close test processes through `session_close` when done. This tool closes processes launched by that MCP server. Attached app windows can be closed through the window action within the user's task. Temporary documents and logs remain available at the returned directory for inspection.

On timeout or disconnect, inspect the app/session and current state before retrying a mutation. Completed work may have taken effect. Reconnect by rediscovering the session. Report partial batch completion accurately. The traditional `uidrive` remains available for checking actual NSEvent translation or WindowServer behavior when that is the verification goal.

When reporting results, state live/headless mode, actual workflows checked, any unsupported surface, and measured timings only when measured. Use focused automated tests for reproducible regressions. See [Automation documentation](../../../docs/Automation.md) for the public integration and runnable Python example.
