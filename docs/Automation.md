# Live and headless app automation

`MetalGraphicsAutomation` exposes a running app's retained UI and registered commands through a local socket. `MetalGraphicsMCP` connects those sessions to MCP clients over stdio. Both modes use the real retained input pipeline. Headless sessions render offscreen with Metal and advance a deterministic clock. Live sessions operate on existing window threads and AppKit windows.

## Renderer selection and agent editing

`scene.inspect` returns `selectedIDs` (ordered, last is primary), legacy `selection`, `documentID`, and a monotonic scene `revision`. Manual selection/navigation leave that revision alone; scene edits, agent camera edits, undo, and redo advance it. Opening/replacing a document changes its identity. Headless transport metadata uses `automationRevision` and preserves the application revision.

Select several objects with `scene.select` arguments `{"ids":["UUID-1","UUID-2"]}`, or toggle one with `{"id":"UUID-1","extending":true}`. Actual viewport and scene-row selection uses Command-click. Duplicate/delete operate on all selected IDs; Inspector and gizmos edit the primary.

Use `command` named `scene.applyPatch` for one atomic undo step:

```json
{
  "documentID": "DOCUMENT-UUID-FROM-SCENE-INSPECT",
  "expectedRevision": 12,
  "operations": [
    {"op":"transform","id":"OBJECT-UUID","position":[1,2,3],"scale":[2,2,2]},
    {"op":"transform","id":"OTHER-UUID","color":[0.2,0.4,0.8]},
    {"op":"shadows","enabled":true}
  ]
}
```

The 1–256 operations are validated on a copy and committed together under the document lock. Invalid fields, missing IDs, nonfinite values, and noninvertible transforms reject the entire patch. `scene_conflict` means identity or revision changed. No-op patches preserve history and revision. Supported operations:

| `op` | Fields |
| --- | --- |
| `transform` | Required `id`; optional `position`, `rotation` (degrees), `scale`, `color` (RGB 0…1), `name` |
| `add` | Required `shape` (`cube`, `sphere`, `plane`); optional unique `id` and the object fields above |
| `delete` | Required `id` |
| `light` | Required nonzero finite `direction` |
| `shadows` | Required boolean `enabled` |

### Chat

An app's agent session is driven by `chat.*` commands, the same paths the Agent app's chat panel uses (the apps have no chat panel of their own). Each returns the chat as `chat.inspect` does: its ID, title, mode, model, whether a turn runs, the live status, whether an approval is pending, the chats, and every turn with its message, references, plan, status, `canUndo`, and blocks (text, thinking, tool calls with summary/status/result/touched URIs, renders, diffs, approvals, proposals, mid-turn messages and notices).

| Command | Arguments |
| --- | --- |
| `chat.inspect` | Optional `chatID` (default: the selected chat) |
| `chat.new`, `chat.select` | `chatID` for select |
| `chat.send` | `text`; optional `references` (`mg://` URIs) and `images` (absolute PNG paths). Starts a turn, or reaches the running turn of that chat at its next step |
| `chat.stop` | Interrupts the running turn |
| `chat.mode`, `chat.model`, `chat.effort` | `mode`: `ask`, `auto` or `plan`; `model`: an alias or ID, empty for the default (`claude-opus-5-5`, Opus 5.5); `effort`: `low`, `medium`, `high`, `xhigh` or `max`, empty or `default` for the CLI's own. `chat.inspect` reports `model` (as set, or null), `runsModel` (what turns run) and `effort`; a new chat takes both from the one before |
| `chat.decide` | `decision`: `allowOnce`, `allowForTurn` or `deny`, for the pending approval |
| `agent.apps` (Agent app) | the apps serving an agent link (`app`, `pid`), the connected one and the status |
| (Agent app socket) | a live Agent app publishes a record of mode `agent-app` (not an automation session; `AutomationDiscovery.agentApps()`); its one op, `agent.connectTo {app}`, is what an app with no Agent app attached sends to bring it |
| `agent.sweeps` (Agent app) | the connected (or `app`'s) templates (`id`, `title`, `batch`, `items`) and runs (`id`, `chatID`, `title`, `state`, `done`, `total`, `spentUSD`, `turns`, `findings`, `reportPath`) |
| `agent.sweep.start` (Agent app) | `template` (with optional `uris`), or `title`, `prompt`, `uris`, `batch`; optional `budget` (USD) and `maxTurns`: starts a read-only sweep in a chat of its own; returns the run. `agent.sweep.status {id}` adds its `findings` (`uri`, `severity`, `note`); `agent.sweep.pause`, `.resume`, `.cancel {id}`. `chat.inspect` on a sweep chat reports `sweep` |
| `agent.launchable` (Agent app) | the apps it can build and start (Storybook, Renderer, ImmediateStorybook, Editor, Demo, and those added from a folder) plus any other serving a link: `app`, `running`, `pid`, `folder` (for an app in a package of its own) |
| `agent.apps.add` (Agent app) | `folder` (absolute): a Swift package beside the library (an app in a repository of its own); its executable products but the `…Smoke` runners become launchable, built and started in that folder. "Add App Folder…" in the sidebar. Fails with `no_package` or `no_executable`. Apps connected from another folder are remembered too. |
| `agent.apps.forget` (Agent app) | `app`: forgets an app added from a folder (its sidebar row's "Forget"). |
| `agent.launch` (Agent app) | `app`: connect to it, building (`swift build --product`) and starting it first when it is not running; fails with `build_failed` (the build's summary), `launch_failed`, `launch_timeout`, `not_launchable` or `no_source` (a release build) |
| `agent.connect` / `agent.disconnect` (Agent app) | `app`: connect to that app, keeping the others, and select it (its own session and chats); `agent.disconnect` takes an optional `app` (default: the selected one); `agent.apps` and `agent.status` list `connections`; `agent.status` reports `phase` (disconnected, launching, connected, building, relaunching, waiting: the app quit and it reattaches to its next instance, failed), `status`, `connected`, `launching`, `tools` |
| `chat.answer` | `choices` (labels of the options) and/or `text` (when the question allows an answer of the user's own), for the pending `ask_user` question; `chat.inspect` reports it as `pendingQuestion` (`question`, `options`, `allowOther`, `multiSelect`) |
| `chat.undo`, `chat.rewind`, `chat.runPlan` | `turn`: the turn number |
| `chat.export` | `path` (absolute): writes the chat as Markdown (messages, replies, tool lines, diffs, checks, the summary), its renders and images in a `<name> files/` folder beside it; returns `path` |
| `chat.prompts`, `chat.savePrompt`, `chat.deletePrompt` | the saved prompts (`name`, `text`; `prompts.json` beside the app's chats); `savePrompt` takes `text` and optional `name` (default: the text's first line; an existing name is replaced); `deletePrompt` takes `name` |
| `chat.attach` / `chat.detach` | `app`: another connected app whose tools this chat uses, as `<app>_<tool>` (the Agent app refuses an app that is not connected or is the chat's own); `chat.inspect` reports `apps` |
| `chat.queue` / `chat.unqueue` | `text`, optional `references`: queues a message to start the next turn once the running one completes (sent at once when none runs; a stopped or failed turn leaves the queue); `index`: removes one. `chat.inspect` reports `queued` (`text`, `references`) |
| `chat.resend` | `turn`, optional `text`: rewinds to before that turn and sends its message again, or `text` instead |
| `chat.branch` | `turn`: a new chat holding the turns up to it in a fresh Claude Code session (seeded as a rewind is), with the same mode, model and effort; the chat itself stays. Returns the new chat; `chat.inspect` reports `parent` (`chatID`, `title`, `turn`) |
| `chat.fold` | `turn`, `folded`: folds or unfolds a turn (a folded one shows its message, final reply and summary card; "Show n steps" opens it). `chat.inspect`'s turns report `folded`: by default every finished turn but the newest is folded |
| `chat.summarize` | none (optional `chatID`): Claude summarizes the chat in a short turn, then a new chat starts that carries the summary into its first turn (`continues`); returns the new chat. `busy` while a turn runs, `invalid_arguments` with no turns, `summary_failed` when the turn gave no text. `chat.inspect` reports each turn's `usage` (`input`, `output`, `cacheRead`, `cacheCreation`, `context`, `contextWindow`), the chat's `context` (`used`, `window`: how full its Claude Code session is) and `continues` (`chatID`, `title`) |
| `chat.verify` | `turn`: runs the checks that turn's summary lists as not run (through the app's tools, no Claude turn) and moves each into its checks; `busy` while a turn runs, `invalid_arguments` when there is nothing to verify. Each turn in `chat.inspect` has `summary`: null, or `files` (`path`, `added`, `removed`, `created`), `items` (URIs), `checks` (`tool`, `title`, `passed`: true, false or null for a capture or render, `detail`), `unchecked` (`tool`, `title`, `reason`), `verifying` |
| `chat.events` | none: the run's `recent` app events and the chat's `idle` ones (events that arrived with no turn running) |
| `chat.inline` | `uri` (an `mg://` reference), `text`: an inline edit in a hidden chat; its changes are proposed, not made |
| `chat.accept`, `chat.reject` | none: the chat's latest pending change proposal |
| `agent.tools` | none: the app's agent tools (`name`, `description`, `inputSchema`, `effect`) |
| `agent.call` | `tool`, `arguments`: one tool call outside a chat turn, run as Auto; answers `content`, `isError`, `touched` |
| (agent `ui_*` tools) | through `agent.call`: `ui_inspect`, `ui_act`, `ui_wait`, `ui_capture`, `ui_audit` drive the app's own interface from its agent, on these same operations in process (`ui_inspect` ids are short, `e12`, within the `window` it names, and the other tools take them back); `ui_act` refuses the chat panel, its cards, the inline prompt and Quit/Close/Claude menu keys ([AgentModule.md](AgentModule.md#the-apps-interface-ui_)) |
| `agent.actions`, `agent.act` | optional `uris`; `title` and `uris`: the inline actions for those items, and running one |

These commands come from the shared agent module (`MetalGraphicsAgent`), so every app that adopts it has them; see
[AgentModule.md](AgentModule.md).

A turn runs Claude Code with the user's sign-in; a headless launch works the same way. `Tools/mcp_client.py` can send a message and poll `chat.inspect` until `running` is false. The tools the agent itself calls, its tool bridge and references are described in [Renderer.md](Renderer.md#chat-with-claude).

### Viewport shading, projection and views

Routed to a viewport like the `camera.*` commands (`viewportID` optional with one viewport):

- `viewport.setShading` `{"shading": "clay"}`: `lit`, `unlit`, `normals`, `wireframe`, `clay`.
- `viewport.setProjection` `{"projection": "orthographic"}`: or `perspective`.
- `viewport.setOverlays` `{"grid": false, "hover": false}`: any of `grid`, `gizmos`, `hover`.
- `view.snap` `{"axis": "+y"}`: look down an axis at once (`+x -x +y -y +z -z`), no animation.
- `scene.renameObject` `{"id": "<uuid>", "name": "Hero"}`: one undo step; a taken name gets a number.
- `camera.set` also takes `"projection"`, and pitch may reach ±π/2. Camera snapshots carry
  `projection`; `scene.inspect` adds `viewportOptions`, by viewport id: `shading`, `projection`,
  `grid`, `gizmos`, `hover`.
- The chat's `render_view` tool takes an optional `shading` (default `lit`).

### Held input and free flight

Both live and headless `act` accept `click`/`drag` with `button: "left"|"right"|"middle"` and `modifiers`. For held gestures, send `mouseDown`, `pointer`, `mouseUp`, `keyDown`, and `keyUp`. Right mouse captured in the viewport enables look; WASD moves relative to the camera, Q/E vertically, Shift boosts speed. Release every held key/button in cleanup. Escape, focus loss and unmount stop navigation. F frames the primary selection when the viewport has keyboard focus.

Headless held inputs default to zero settling frames. Use `step` with `frames` and `dt` to advance movement deterministically, then release and settle. Direct `camera.look` accepts `delta` in points; `camera.fly` accepts `local: [right,up,forward]`, `dt` in 0…0.1 seconds and optional positive `speed` (default 3 units/second, maximum 1000). Both retain existing camera inspection and per-viewport routing.

## Build and connect

```sh
swift build --product MetalGraphicsMCP
swift build --product Renderer
codex mcp add metalgraphics -- "$PWD/.build/debug/MetalGraphicsMCP"
```

Claude Code finds the server in the repository's `.mcp.json` (approve it once when asked): it runs `Tools/mcp-server.sh`, which builds the server when it is missing, and the tools appear as `mcp__metalgraphics__*`. A server rebuilt since the session started is picked up after `/mcp` reconnects it. `Tools/mcp_client.py` drives the same server from a Python script, for scripted checks such as the coverage check; `MCPDriver` (`Sources/MetalGraphicsSmoke`) is the Swift client the smoke checks use.

The MCP server implements protocol initialization, tool discovery and tool calls, including structured results and PNG image content. It supports protocol versions 2024-11-05, 2025-03-26, 2025-06-18 and 2025-11-25. The server binary depends on the small automation protocol target. Applications link the automation bridge and core UI library.

Call `apps` to discover explicitly enabled instances, or `launch` to start an app with the bridge enabled. Launch takes the absolute path of a built executable and mode `headless` (default) or `live`. It returns a session ID, log path, and temporary directory. Headless launch also accepts width, height, scale, and theme (`light` or `dark`). The runtime requires macOS and Metal; Renderer scenes also require Metal 4 and ray tracing support.

For an independently launched live app:

```sh
METALGRAPHICS_AUTOMATION_MODE=live .build/debug/Renderer
```

An ordinary launch opens no automation listener. Enabled instances publish user-only Unix sockets under `/tmp/metalgraphics-automation-<uid>`. The listener checks the connecting user's identity. Each process hosts one headless app, so multiple sessions use separate processes.

A launched session's preferences are its own, live too: `METALGRAPHICS_DEFAULTS_SUITE` names a `UserDefaults` suite that `UIStorage`, dock layouts, the windows to reopen and the Renderer's recent scenes use in place of the app's domain, and the Renderer's chats go to the session folder. So a live check neither starts from nor changes the user's layout, viewport options or chats. `preferences: "user"` (live only) uses the user's. `session_close` removes the suite.

## Tool interface

| Tool | Arguments and behavior |
| --- | --- |
| `apps` | Lists enabled app instances with session, mode and process ID. |
| `launch` | Requires executable. Optional mode, width, height, scale, theme and working directory; `preferences` (`isolated`, the default, or `user`); `build: true` to `swift build` the product first; `state`, a folder `state save` wrote, restored at launch; `persist: true` to keep it running after the server exits. |
| `relaunch` | Rebuilds the session's product (`build: false` skips), saves its state (`state: false` skips), quits it and launches the new build as before with that state restored. A failed build returns the compiler's `errors` and leaves the session running. Returns the new session. |
| `logs` | The app's output since the last call (`all: true`: from the start), the latest `lines` (100); `errors: true` keeps lines naming an error, warning or failure, `search` those holding a string. |
| `windows` | Requires session. Returns window instance IDs, scenes and sizes. |
| `inspect` | Session, window and optional element/label/type/role filters, `labelContains`, `labelled: true` (only what has a label or takes an action), visibility and limit. Returns IDs, parent IDs, labels, values, state (`enabled`, `focused`, and `selected` for a list row or a picker's segment), geometry and supported actions. |
| `act` | Session, window, action and element/label/point. Supports click, type, key, drag and scroll. Returns `changes`. An optional `refuse` (`inside`: element type names, `menus`: menu words) makes it fail with `refused_target` instead of reaching those elements, what they presented, the focus inside them, or such menu items: the agent's `ui_act` passes the chat panel. |
| `batch` | Session, optional default window and actions. Each action has an op. Stops at first error and reports completed results, and the whole batch's `changes`. |
| `wait` | A condition, polled until it holds or `timeout` seconds (5) pass; fails with the last observation. See below. |
| `<app>_<tool>` | An app's agent tools, published per launched session from its `agent.tools` (for example `renderer_scene_inspect`, `storybook_story_select`); a call runs the session's `agent.call`. A second session of the same app gets `<app>_<session prefix>_<tool>`, and every one takes an optional `session`. The list changes as sessions open and close (`notifications/tools/list_changed`). |
| `audit` | Layout problems in every window (or one): `truncated` text, controls `clipped` by the window, controls that `overlap`, hit areas under `minTarget` (12 pt, `small`), controls with no label an agent could use (`unlabeled`). `kinds` filters. |
| `perf` | Per window, the frames since the last `perf`: count, drawn, mean and max milliseconds, `slow` (over 16.7 ms), `idle`; and the process's CPU time and percent. A frame's time is its CPU time: it commits its GPU work and goes on, and the next frame waits for that work only before rewriting what it reads (the profiler's `gpuWait`). Live, the first frame drawn after a window was idle runs on a thread and caches gone cold (some 2–13 ms in a debug build): it is counted in `wakes` and `wakeMaxMilliseconds`, not in the mean, max or `slow`. Frames an automation request runs to apply its input are not counted; the frame that draws the result is. `duration` starts the count over and leaves the app alone that long (headless: its own clock) to check that it goes idle; `wait` for `idle` leaves the count alone. |
| `state` | `save`: the windows, the preferences (dock layouts, `UIStorage`, the windows to reopen) and the app's `state.save` command's result, into a folder. `restore` with `path`: puts them back in this session (preferences only into a session's own suite; `only: "app"` for the command alone). |
| `assert` | Session, window, element/label and expected fields. Returns observed state on mismatch. |
| `capture` | Session, window and optional element/label crop. Returns PNG image content. Optional reference path and tolerance compare decoded pixels. |
| `step` | Headless clock advancement with frames and dt. Or settle=true with maxFrames. |
| `command` | Session, name and arguments. Omit name to list registered commands. |
| `native` | Menus/menu/dialogs/dialog operations, live and headless. |
| `window` | Open a scene, activate, resize or close a window. |
| `session_close` | Closes a process launched through MCP (by any server), and removes its preferences suite. |

**Changes.** `act`, `command`, `batch` and `native menu` return `changes`: what the request did to the windows, so no `inspect` is needed after it. Each visible element with a label or a value is compared before and after: `added`, `removed` and `changed` (with each field's `from` and `to`: `label`, `value`, `enabled`, `selected`), at most 40 of each (`more` counts the rest); `focus` when focus moved; `opened` and `closed` windows; `{"none": true}` when nothing changed. Elements nested in one another under one label (a row and the wrappers that make it draggable) count once, as does a text already in the label around it. Live, the windows are read after a frame; work an app does later (a posted `Task`) needs `until`. `"changes": false` skips the two reads (about 2–6 ms on the Renderer).

**Waiting.** `wait`, or `until` on `act`, `command`, `batch` and `native` (checked after the request), takes one condition:

- an element: `label`, `labelContains`, `type` or `element` (an ID), with optional `expected` fields (`{"value": "Ada", "enabled": true}`), or `absent: true` for none visible;
- a command: `command` and `arguments`, with `expected` fields of its result by dotted path (`{"running": false}`, `{"objects.0.name": "Cube"}`);
- `idle: true`: nothing left to draw or animate.

Headless, each poll advances the fake clock one frame, so animations and timers run; live, polls are 16 ms apart. A timeout returns `wait_timeout` with what was last observed; on `until`, the request's own result is kept beside the error.

**Rebuild and relaunch.** `relaunch` is the edit loop: change the code, `relaunch`, and the app is back where it was. It builds first, so a compile error returns the errors and leaves the old app running. The saved state brings back the windows, the dock layout, `UIStorage` values and viewport options at launch, then the app's own part through its `state.restore` command once the windows are up. The Renderer's is the scene (and the file it came from), the selection and each viewport's camera; the undo history is not kept and the scene counts as saved. Apps register `state.save` (given `directory`, returning anything JSON) and `state.restore` (given that) among their commands.

A `key` with command or control goes to the menu bar first, as a real key press does, live and headless: when an enabled menu item has that shortcut, it runs and the result names it, `"menu": ["Object", "Duplicate Selection"]`; the window does not see the key. The request returns once the item's handler has, live and headless: `completed` is true, or `modal` is true when the item opened a panel, which `native dialogs` and `dialog` answer; so the next request, or a batch's next step, sees what it did. With no enabled item, or with `"menu": false`, the key goes to the window. `native menus` lists each item's `key` and `modifiers`. A headless session builds the app's menu bar too (hidden: the process is an accessory). With no key window there, menu items aimed at the first responder (Cut, Copy, Paste, Select All) are disabled, so those keys reach the window's focused element. Apps pass their menus to `AutomationHost.runHeadlessIfRequested(..., menus:)`, the same closure as `RetainedApplication.run`'s.

Actions use window content points with the origin at the top left. Drag uses `to: [x, y]` and optional steps. Scroll uses `delta: [dx, dy]`. Key accepts a character or a name such as return, tab, escape, delete, or left, with modifier names command, shift, option and control. Type inserts text; focus the field and send Command-A first to replace its value.

An input response means input and layout were processed. `wait: "gpu"` or `capture` synchronizes rendered pixels. A live GPU capture renders the retained surface into an offscreen target; use the native driver when the verification specifically concerns WindowServer presentation. The bridge does not capture native file-dialog pixels through retained capture; `native dialogs` exposes their structured state.

Headless `act` defers drawing during its intermediate input frames. Every pointer/key transition, layout update, mailbox delivery, and fake-clock tick still runs; pending paint is retained until the action's normal settling phase. Explicit pixel reads force fresh rendering even during a deferred scope. `step` and ordinary `HeadlessApp` input helpers continue rendering each frame, so tests that need to observe intermediate animation frames can drive those directly. `wait: "gpu"` waits for the final rendered result without reading pixels back to the CPU; `capture` performs the readback when an image is requested.

An icon with a tooltip and no text of its own (a dock rail's tile, an icon button with `.help`) is labelled by its tooltip, so `click` with `label: "Inspector"` works. A dock tab is labelled by its title and a `TextEditor` by its `label` (the Renderer's chat composer is "Message"); a `Table`'s column grip by the column it resizes ("Resize Name": `drag` it to resize, `click` a title to sort); a form control whose caption sits beside it (a slider in a property row) by its `.accessibilityLabel(_:)` (the Renderer's "Intensity", "Direction X"); other elements can name themselves through the package's `AutomationLabelled`. A key press types what the key does on a US keyboard with its modifiers, as a real one does: ⇧1 is "!", ⌥1 "¡". When a label matches several elements, a `type` in the request narrows them first (`"type": "ListRow"`), and `within` keeps the one beside another label: in a list where every row has a "Delete", `"label": "Delete", "within": "Milk"` is the Milk row's (it shares a container with "Milk" that holds no other "Delete"; a list row named "Milk" is around its own buttons). `act`, `assert`, `capture`, `inspect`, `wait`/`until` and the agent's `ui_*` tools take it; in an immediate window the row must be a labelled item (`ui.listRow`), not a bare `hstack`. Then a control wins, then something that takes a press, then a list row or self-named element, over the text inside or beside it; and wrappers around one control (a row made draggable and given a menu) resolve to the innermost. A label still ambiguous fails with `ambiguous_element`, which lists the matches and says to use an ID or `within`.

Element IDs belong to a mounted element in a particular window. Rebuilding or removing it makes the old ID stale. Labels with multiple matches produce an ambiguity error. Batch operations execute sequentially and retain completed mutations if a later operation fails. Timeouts can occur after some work has executed, so inspect state before retrying.

## A complete headless workflow

The Python helper starts one persistent MCP server and returns full MCP responses. From the repository root:

```python
from pathlib import Path
from Tools.mcp_client import MCPClient

root = Path.cwd()
with MCPClient() as client:
    launched = client.call("launch", executable=str(root / ".build/debug/Renderer"),
                           mode="headless", width=1000, height=720)
    assert not launched.get("isError"), launched
    session = launched["structuredContent"]["session"]
    windows = client.call("windows", session=session)["structuredContent"]["windows"]
    window = windows[0]["id"]
    result = client.call("batch", session=session, window=window, actions=[
        {"op": "act", "action": "click", "label": "Rotate"},
        {"op": "act", "action": "click", "label": "Scale"},
        {"op": "act", "action": "click", "label": "Move"},
        {"op": "inspect", "label": "Move"},
    ])
    assert not result.get("isError"), result
    screenshot = client.call("capture", session=session, window=window)
    # screenshot["content"] includes an image block with base64 PNG data.
    client.call("session_close", session=session)
```

The helper also accepts newline-delimited `{"tool": "apps", "arguments": {}}` requests on stdin. Keep it running for the whole workflow so its connections and launched sessions persist. Closing its stdin terminates the MCP server and its owned app processes. Temporary documents and logs are retained for inspection at the returned directory.

## Renderer operations

The commands update the same document model and undo history as the UI. `command` with no name lists them; `Tools/coverage.py` fails when one is missing from this page.

| Command | Arguments |
| --- | --- |
| `scene.inspect` | none: the scene, `selectedIDs`, `documentID`, `revision`, `viewportOptions` |
| `scene.select` | `id` (null clears), `ids`, `extending` |
| `scene.add` | `shape` (`cube`, `sphere`, `plane`); optional `id`, `name`, `position`, `rotation`, `scale`, `color` |
| `scene.transform` | optional `id` (default: the selection), `position`, `rotation` (degrees), `scale`, `color`, `name`, `group` |
| `scene.renameObject` | `id`, `name` |
| `scene.duplicate`, `scene.delete` | the selection, or `id` |
| `scene.undo`, `scene.redo` | none |
| `scene.light` | `direction` (the sun) |
| `scene.shadows` | `enabled` |
| `scene.addLight`, `scene.updateLight`, `scene.removeLight` | `kind`, `id`, `name`, `direction`, `position`, `color`, `intensity`, `range`, `spotAngle`, `castsShadows`, `group` (see the app-control skill) |
| `scene.applyPatch` | `documentID`, `expectedRevision`, `operations` (above) |
| `scene.save`, `scene.open` | `path` (absolute) |
| `scene.new` | optional `discard`: File > New Scene. Fails with `unsaved_changes` while the scene is edited, unless `discard` is true (the menu asks in a modal instead) |
| `workspace.inspect` | none: `railPanel` (the rail's shown panel), `railFolded`, `panels`, `viewports` (their panel ids) |
| `workspace.showPanel` | `panel`: `Outliner`, `Inspector`, `Lights`, `Shader` or `Renders` (Workspace > Show …) |
| `workspace.newViewport` | none: Workspace > New Viewport; returns its `viewportID` too |
| `workspace.resetLayout` | none: Workspace > Reset Panel Layout |
| `camera.inspect` | none: the mounted viewports' cameras |
| `camera.set` | `target`, `distance`, `yaw`, `pitch` (radians), `projection`; `viewportID` |
| `camera.orbit`, `camera.pan` | `delta` |
| `camera.zoom` | `amount` |
| `camera.frame` | none: frames the selection |
| `camera.look`, `camera.fly` | see "Held input and free flight" |
| `viewport.setShading`, `viewport.setProjection`, `viewport.setOverlays`, `view.snap` | see "Viewport shading, projection and views" |
| `chat.*` | see "Chat" |
| `graph.query` | `query` (words or `mg://` ids), optional `kinds`, `depth` 1–3, `budget` 300–6000 tokens: the live app graph's matches and their neighbours. Returns `text` (NODE/EDGE lines), `version`, `nodes` (`id`, `kind`, `label`). See [AppGraph.md](AppGraph.md) |
| `graph.explain` | `id` (an `mg://` id or words): one item with its attributes and links |
| `graph.path` | `from`, `to`: the shortest chain of links between two items |
| `graph.report` | optional `since: true` (diff against the selected chat's last turn), `budget`: counts, hubs, groups, bridges |
| `graph.inspect` | none: `version`, `nodes`, `edges`, `kinds`, `providers`, `contributions` (reads per provider) |
| `state.save`, `state.restore` | the scene, its file, the selection and the cameras, for `state` and `relaunch` |

`scene.add` requires shape (cube, sphere or plane). Add and transform accept optional name, position, rotation in degrees, scale, and color. `scene.transform` defaults to the selection; supply id to address another object. A group UUID merges consecutive changes into one undo entry. `scene.light` takes direction, `scene.shadows` takes enabled, and file commands require an absolute path. `scene.select` takes id or null to clear selection.

Camera inspection returns mounted viewport IDs. Use viewportID when more than one is mounted. Camera set accepts target, distance, yaw and pitch; angles are radians. Orbit and pan accept delta; zoom accepts amount. Camera changes execute on the viewport's owning thread.

## Editor operations

Each runs what the menu, the keys or the navigator run (`IDE`, `OpenFiles`, `BuildController`) and returns `editor.inspect`. A relative `path` is resolved against the open folder.

| Command | Arguments |
| --- | --- |
| `editor.inspect` | none: `folder`, `scanned`, `activeFile`, `cursor` (`line`, `column`, from 1), `dirty`, `tabs` (`id`, `path`, `title`, `dirty`, `selected`, `active`), `build` (`state`, `summary`) |
| `editor.openFolder` | `path` (absolute): File > Open Folder… without the picker; `folder_not_found` |
| `editor.closeFolder` | none: File > Close Folder (⌃⌘W): edits saved, every file tab closed, a build or run stopped, the navigator, outline, console and problems emptied, and no folder at the next launch; no folder open: nothing |
| `editor.openFile` | `path`; optional `line`, `column` (from 1) for the caret; `file_not_found` |
| `editor.selectTab` | `path` of an open tab; `file_not_open` |
| `editor.save` | optional `path` (default: the active tab): ⌘S; `save_failed`, `file_not_open` |
| `editor.saveAll` | none: ⌘⌥S, returns once every file is written |
| `editor.closeTab` | optional `path`; an edited tab needs `save: true` or `discard: true` (the alert's buttons), else `unsaved_changes` |
| `editor.build`, `editor.test`, `editor.stop` | none: ⌘B, ⌘U, ⌘. |
| `editor.run` | optional `product`: ⌘R |
| `state.save`, `state.restore` | the folder, the open files and the active one (not unsaved text or carets) |

## Demo operations

| Command | Arguments |
| --- | --- |
| `demo.inspect` | none: `selectedPage`, `pages` (`id`, `title`), `scenes`, `windows` (`window`, `scene`, `selectedPage`) |
| `demo.selectPage` | `page` (its id or title, any case); optional `window` (an id from `demo.inspect`; default: every Demos window); `page_not_found` |
| `demo.openWindow` | `scene`: `main` (File > New Window), `shared` (Open Shared State Window), `workspace` (Open Workspace Window) or `immediate` (the immediate-mode window) |
| `demo.immediateState` | none: `clicks`, the immediate window's counter (its `Increment` and `Reset` buttons); `name`, `notifications`, `volume`, its `Name` field, `Notifications` toggle and `Volume` slider; `about`, whether its About sheet (Actions ▸ About) is showing |
| `framestats.inspect` | none: `paused`, `samples` (taken so far), `attached` (whether the Frame Stats page is shown), `last` (`frames`, `drawn`, `wakes`, `averageMilliseconds`, `maxMilliseconds` of the last tenth of a second; the first frames after idle are left out unless no other frame ran, as in an idle app, whose redraws are all wakes) |
| `framestats.pause` | `paused`: true or false, what the page's `Pause sampling` toggle sets; a resume wakes the page |
| `state.save`, `state.restore` | the selected page, shown again in every Demos window and in those opened after |

The *Frame Stats* page (`demo.selectPage page: "Frame Stats"`) plots every window's frames with the chart library: the charts `Frame time` (average and slowest per sample, the `60 Hz` rule) and `Frames` (drawn and not drawn), the `fps` gauge and the `Pause sampling` toggle. Its charts answer the `chart.*` commands below.

## Profiler operations

The Profiler (`swift run Profiler`, docs/Profiler.md) attaches to a profiling build (one made with `MG_PROFILER=1`) or opens a `.mgtrace`. Each command runs the function its control runs. `profiler.inspect` reports the capture as `frameCount`, because the automation host adds its own `frames`. The open and save panels (from the empty state, the Target menu, Compare and the details) are not modal: `native` lists, accepts or cancels them while the app keeps answering.

| Command | Arguments |
| --- | --- |
| `profiler.inspect` | none: `status` (idle, attached, recording, launching, reconnecting, failed), `target` (`app`, `pid`), `captureName`, `captureURL`, `frameCount`, `drawn`, `sessions`, `threads`, `selectedFrame`, `range` (`from`, `to`), `selectedZone` (`thread`, `index`, `name`), `follow`, `tab`, `visible` (`start`, `end` ms), `baseline`, `flameSource`, `flameFocus`, `selectedElement`, `redrawMetric`, `dropped`, `revision`, `panels` (`details`, `inspector`; null once the panels are moved out of the default arrangement), `header` (what the header shows: `state`, `notice`, `follow`, `followEnabled` (only while recording), `detailsOpen`, `summaryOf` (`live`, `capture` or `range`; null with no frames) and `live`: `meanMs`, `p95Ms`, `fps`, `frames`, `total`, `notDrawn`, `elapsedSeconds`, `bytes`, `dropped`, `sparkPoints`, and the two lines as `text` and `second`), `tabGroups` (each dock group holding a tab: `host`, its `tabs` in order, the `front` one) |
| `profiler.list` | none: `targets`, the running profiling builds (`app`, `pid`, `configuration`, `socket`) |
| `profiler.attach` / `profiler.detach` | `pid` or `app`; `not_found` when no such build runs, `attach_failed` when it does not answer |
| `profiler.launch` | `app`, optional `configuration` (`debug`/`release`) and `sampler`: builds it with `MG_PROFILER=1` in `.build/profiler`, starts it, attaches and records. It returns at once; watch `status` with `wait` |
| `profiler.record` / `profiler.stop` | `record` takes optional `sampler` and `allocations` (both on by default) |
| `profiler.follow` | `on`: follow the newest frame while recording (true) or stay (false), what the `Follow` chip does |
| `profiler.statusDetails` | optional `open` (true or false: the header's details popover, what clicking `Status` does; `no_frames` with nothing captured): the popover's fields, `state`, `elapsed`, `notice`, `open` and `sections` (`Target`, `Connection`, `Frame time · …`, `Capture`), each with `rows` (`title`, `value`, `warns`) |
| `profiler.open` / `profiler.save` / `profiler.openBaseline` | `path` of a `.mgtrace` |
| `profiler.synthetic` | optional `frames`, `seed`, and `baseline` (true loads it as the baseline): a generated capture, for demos and tests |
| `profiler.useAsBaseline` | none: the capture on screen becomes the baseline; `baseline_failed` when it has no frames |
| `profiler.selectFrames` | `frame`, or `from` and `to` (inclusive); none clears the range |
| `profiler.selectZone` | `name`, optional `frame` (default: the selected one); `not_found` |
| `profiler.timeline` | `start`, `end` (ms from the capture's start) |
| `profiler.tab` | `tab`: `flame`, `stats`, `redraws`, `allocations`, `compare`: brings it to the front of its dock group, as clicking its tab does |
| `profiler.moveTab` | `tab`, and `to` (another tab, `timeline` or `inspector`) with optional `zone` (`center`, the default, joins that group; `left`, `right`, `top`, `bottom` docks beside it), or `window: true` (a window of its own): what dragging the tab does; the moved tab becomes `tab`. `invalid_argument` for an unknown tab, target or zone |
| `profiler.panels` | `details` (the tabs' share of the height) and/or `inspector` (the zone inspector's share of the width), each 0.1–0.9: what dragging the sashes does; `profiler.inspect` reports both as `panels`. `layout_changed` once the panels are moved out of the default arrangement (`profiler.resetLayout` first) |
| `profiler.resetLayout` | none: the default layout: the tabs in one group under the timeline, the default sizes, no tab in a window of its own |
| `profiler.flameSource` / `profiler.flameFocus` | `source` (`zones`/`samples`); `path`, an array of names (empty or none resets; anything else is `invalid_argument`) |
| `profiler.selectElement` | `element`, an element id from `profiler.redraws` |
| `profiler.frames` | optional `from`, `to`: frame statistics (`count`, `drawn`, `meanMs`, `p50Ms`, `p95Ms`, `maxMs`, `slow`, `wakes`, `histogram`) |
| `profiler.zones` | optional `from`, `to`, `top`: per zone `count`, `totalMs`, `selfMs`, `meanMs`, `p95Ms`, `maxMs` |
| `profiler.flame` | optional `source`, `limit` (200): rows (`depth`, `name`, `x0`, `x1`, `totalMs`, `selfMs`), widest first when cut, with `total` and `symbolicating` (samples are named in the background) |
| `profiler.spikes` | optional `count` (1–100, default 5): the slowest frames and the zones that grew in them |
| `profiler.redraws` | optional `element`: per-element counts (`type`, `count`, `layouts`, `renders`, `lastCause`), or that element's trail |
| `profiler.compare` | none: the baseline against the capture (`a`, `b` frame stats; `rows` with `aMeanMs`, `bMeanMs`, `deltaPercent`); `by: "phases"`: `rows` of `phase`, `aMsPerFrame`, `bMsPerFrame`, `deltaPercent` (CPU by phase, so captures with no zones in common compare); `no_baseline` |
| `profiler.phases` | optional `from`, `to` (default: the selected frames), `baseline: true` for the baseline's: the UI threads' CPU time by phase from the samples (`threads`, `frames`, `running`, `waiting`, `intervalMs`, `allocationARCShare`, `rows` of `phase`, `samples`, `share`, `msPerFrame`, `unmatched` symbols of `other`); every symbol resolved first; `no_baseline` |
| `profiler.statsView` / `profiler.compareBy` | `view` / `by`: `zones` or `phases`: what the Stats tab lists and what Compare matches by (`inspect`'s `statsView`, `compareBy`; kept by `state.save`) |
| `state.save`, `state.restore` | the capture file, the selection, the tab and Follow |

Controls are found by their labels:

- **Title bar:** `Target` (a menu with `Attach…`, `Launch…`, `Open Capture…`, `Save Capture…`, `Open Baseline…` and each running build), `Record`/`Stop` (the elapsed time inside Stop), `Follow` (a chip, enabled while recording), `Status` (the sparkline `Frame time`, a chart, and the numbers: opens the details popover, whose rows are found by their titles and which has `Save Capture…` and `Reveal in Finder`), and the icon buttons `Compare with Baseline…` and `Save Capture…` (by their `.help`). Narrow windows drop the sparkline (under 900 pt), the second lines (under 800) and the p95 (under 680); the buttons stay.
- **Frames and timeline:** the `Frames` strip, the `Timeline` with a track per thread, `GPU`, `Samples`, `Allocations`, `Dirty cells`.
- **Dock tabs:** `Flame graph`, `Stats`, `Redraws`, `Allocations`, `Compare` (item type `Tab`), each a dock panel of its own: drag a tab (`act drag` from its label) to reorder it, onto another group's middle or edge marker, or out of the window into a window of its own (`profiler.moveTab` does the same). None can be closed.
- **Panels:** the timeline, the tabs and the zone inspector are dock panels; the sash between two resizes them (drag it, `act drag`; it has no label).
- **In the tabs:** `Source` (`Zones`/`Samples`), `Reset`, `Metric` (`Layout`/`Draw`/`Redraws`), `Window wireframe`, `Why it redrew`, `Open Baseline…`, `Use This Capture as Baseline`, `Only ±5%`, `Swap`.
- **Attach sheet:** `Attach to an App`, `App`, `Configuration`, `Build & Launch`, `Attach`.

The Profiler serves an agent link like the other apps; the chat itself is the Agent app's. An MCP launch of the Profiler publishes these tools as `profiler_<tool>`:

- `profile_summary`, `profile_frame` (`frame`), `profile_spikes`, `profile_redraws` (`element`) and `profile_compare` read the capture;
- `profile_select` (`frame`, `zone`, `tab`) shows something in the window;
- the shared `ui_*`, `perf`, `profile_self`, `app_logs` and `graph_*` tools come with them.

Every app on the agent module has `profile_self` (`seconds`, 0.2–10): it records its own frames in process and returns a summary. It needs a build made with `MG_PROFILER=1`.

## Storybook operations

Each runs the function the Story menu item or the Controls panel runs and returns `storybook.inspect`.

| Command | Arguments |
| --- | --- |
| `storybook.inspect` | none: `story` (`component`, `name`, `id`), `stories`, `mode`, `appearance`, `zoom`, `outline`, `args`, `actions` (a count), `replays` |
| `storybook.select` | `story`: `Component/Story`, or a story name only one story has; `story_not_found` lists them |
| `storybook.next`, `storybook.previous` | none: Next Story, Previous Story |
| `storybook.setMode` | `mode`: `canvas` or `docs` |
| `storybook.setAppearance` | `appearance`: `auto`, `light`, `dark` or `both` |
| `storybook.cycleAppearance` | none: Cycle Appearance |
| `storybook.zoom` | `to`: `actual`, `in` or `out` (Actual Size, Zoom In, Zoom Out) |
| `storybook.toggleOutline`, `storybook.resetArgs`, `storybook.clearActions` | none: the menu items of those names |
| `storybook.showPanel` | `panel`: `canvas`, `controls`, `actions`, `source`, `inspector` or `interactions` (Story > Panels > …): selects its tab, putting a closed panel back beside the others first; `invalid_argument` otherwise |
| `storybook.resetLayout` | none: Story > Panels > Reset Layout, the default dock layout |

In both Storybooks `storybook.inspect` reports `panels`, the open panels in that order. A dock tab's cross, retained or immediate, is `Close <title>`; the Canvas has none.
| `storybook.replay` | none: plays the shown Animation story again, as its `Replay` button does; answers `replays` (the count). `not_replayable` on a story outside the Animation group |
| `storybook.setArg` | `name`, `value` read as the arg's control reads it (text, bool, number clamped to its range, an option, an ISO 8601 date, an RGBA array) |
| `state.save`, `state.restore` | the story, mode, appearance, zoom and outline |

### Claude

The Storybook's agent has the shared module's commands (`chat.*`, `agent.*`, `graph.*`, see "Chat" above) and
these tools, callable through `agent.call` or, from a terminal Claude Code, as `storybook_<tool>` MCP tools:
`story_select`, `story_inspect`, `story_set_args`, `canvas_capture`, `golden_compare`, `interactions_run`,
`parity_compare`, `design_reference`, `theme_tokens`, `ref_read`, `golden_update` (always asks) and `app_relaunch`.
`parity_compare` crops both pictures to the story with 16 points around it (the immediate side by `storybook.canvasFrame`'s
`story`), and compares their content boxes, so its share is the two UIs' real difference (the golden comparison's
numbers, `docs/ImmediateStorybookComparison.md`); a few percent of text and edge rounding is normal.
`story_inspect` lists the canvas nodes laid out or holding text; `tree: "full"` adds the wrappers. In a Claude turn,
a repeated read-only call with the same result answers "Unchanged" (`AgentModule.md` ▸ Smaller results); `agent.call`
always returns the full result.
Its graph adds groups, components, stories, args, goldens, parity results and the last hot reload
(`mg://reload`). How to use it: [Storybook.md](Storybook.md#claude).

| Command | Arguments |
| --- | --- |
| `storybook.highlight` | `uri`: an `mg://canvas/<Component>/<Story>/<path>` node to outline on the canvas; empty clears. `inspect` reports `highlight` |
| `storybook.inlineEdit` | `action`: `open` (`uri`, optional `text` to send at once), `send` (`text`), `accept`, `reject`, `stop`, `openInChat` or `close`. `inspect` reports `inline` (`uri`, `state`: idle, running, proposal, accepted, rejected; `chatID`) |

The Storybook has no chat panel: the chat is the Agent app's (its composer is labelled `Message` there). The inline
prompt's field is `Instruction`, its buttons `Send`, `Stop`, `Accept`, `Reject`, `Open in Chat` (hands the item to
the Agent app's composer) and `Close`; menu items carry the action titles.

### Charts

Every app with charts (the Storybooks' *Charts* group, the Demo's *Frame Stats* page) serves the
`chart.*` commands (`Sources/MetalGraphicsAutomation/ChartAutomation.swift`), for retained and
immediate charts alike. A chart is found by its title (`chartTitle(_:)`, or `ui.chart`'s label);
each command runs on the chart's own thread through the paths its input takes (a hover, a legend
click, a scroll, a drag), reports to the chart's callbacks as that input would, and returns
`chart.inspect`. By label, a chart's plot is its title (an `Image` in an immediate window, a
`ChartPlot` in a retained one), its legend entries are the series names (or a pie's slices), and
its tooltip text is in `chart.inspect`'s `tooltip`.

| Command | Arguments |
| --- | --- |
| `chart.list` | none: `charts`, the titles of the charts alive, newest last |
| `chart.inspect` | `chart`: `xDomain`, `yDomain`, `zoomed`, `series`, `hidden`, `hover` (`series`, `index`, `x`, `y`) or null, `tooltip` (its lines), `brush` or null, `marks`, `inputPoints`, `drawnPoints` (after decimation), `primitives`, `plot` (x, y, width, height in the chart); `chart_not_found` lists the titles |
| `chart.hover` | `chart`, `series` and `point` (an index), or `at` (`[x, y]` in the chart); `point: -1` ends the hover |
| `chart.toggleSeries` | `chart`, `name` (a legend entry); optional `isolate` (⌥-click: show only it); `series_not_found` |
| `chart.setZoom` | `chart`, `from`, `to` in x data units, kept within the data |
| `chart.resetZoom` | `chart`: a double click's reset |
| `chart.brush` | `chart`, `from` and `to` in x data units; neither clears it (Escape) |

### ImmediateStorybook

`swift run ImmediateStorybook` is the same gallery written entirely with the immediate-mode UI (`Sources/ImmediateStorybook`). It registers the `storybook.*` commands above with the same arguments, errors and `inspect` result, plus `state.save` and `state.restore`, and the same Story menu with the same keys. Its window is an immediate window: controls are found by label. Sidebar rows are the component names (`Button`, `Toggle`, `TextField`) and, under an open one, the story names; `Search Stories` is the search field; the bar has the `Mode` tabs `Canvas` and `Docs`, and `Reset`; under the toolbar is a dock (the `Canvas` tab has no `Close Canvas`; the others have `Close <title>`, and Story > Panels or `storybook.showPanel` brings a closed one back): the `Canvas` panel over the tabs `Controls`, `Actions` (with `Clear`), `Source`, `Inspector` and `Interactions` (item type `Tab`; the `Canvas` tab shares its label with the bar's `Canvas` segment, so pick by `type`/position or id). The Inspector lists the story's nodes as `Row N` (a click outlines the node on the canvas); Interactions has `Run`. Panels drag, split, float and tear out into windows; a torn-out panel is a non-modal floating window of its own, and the main window keeps taking input (play functions too). In Controls each arg's control carries the arg's name as its label (`title`, `isOn`, `style`); a story's own widgets keep their own (`Save`, `Show line numbers`, `Input`). The bar also has the canvas settings: pickers `Appearance` (Auto, Light, Dark, Both), `Background` (Content, Grouped, Window, Card, Wallpaper) and `Width` (Fit, 320, 480, 600, 800, 1024) (tap the picker, then the option), `Zoom Out` and `Zoom In` around the percent text, and the `Outline` chip. Each calls the setter the Story menu and the commands call. Besides the shared commands it has `storybook.setBackground` (`background`: `content`, `grouped`, `window`, `card` or `wallpaper`) and `storybook.setWidth` (`width`: `fit`, `320`, `480`, `600`, `800` or `1024`); its `storybook.inspect` also reports `background` and `width`, and `state.save`/`state.restore` carry them. It also has `storybook.play` (runs the shown story's play function, stepping the app until it ends, at most 5 s live; answers `story`, `steps`, `finished`, `passed` and `results`, each "pass" or the reason a step failed; `invalid_argument` when the story has no steps), `storybook.showPanel` (`panel`: `canvas`, `controls`, `actions`, `source`, `inspector` or `interactions`), `storybook.resetLayout` and `storybook.canvasFrame` (the canvas panel's content rectangle in window points, `x`, `y`, `width`, `height`, and `story`, the shown story's own content rectangle inside it, what `parity_compare` crops to; `canvas_not_shown` in Docs mode or when the canvas is closed or in another window); `storybook.inspect` also reports `inspector` (the node count, 0 until the Inspector has been shown) and `play` (the last run's results). In Both the story is drawn twice (light and dark) over the same args. Its state and its commands are tested in `Tests/ImmediateStorybookTests`, and its smoke suite (`ImmediateStorybookSmoke`) runs the Storybook checks on it, plus its play functions.

## Immediate-mode windows

A window of `ImmediateUI` (`AppScene(_:id:mode:frame:)`, `docs/ImmediateMode.md`) keeps no element
tree: automation reads the flat list of labelled items its last frame drew (`AutomationItemSource`).
`inspect`, `act` by label or id, `assert`, `capture` crops, `audit` and an action's `changes` work
as on a retained window. A control is found by its label (a button's title, a `.help`); a text by
its string. Ids are `<window>:e<key>`, the key being the widget's id, stable while it is drawn.
Types are `Button`, `Text`, `Toggle`, `Slider`, `TextField`, `Group`, `ListRow`, `Image` (an icon,
image or animated icon with a `.help` label)… A subtree playing its removal transition is not an
item: only what the last frame recorded is.

The pickers report a text value (type `Button`, found by their label; a `Text` of the same
label sits beside them, so filter by type): a menu `picker`'s is the selected title (its options
are `MenuItem`s while it is open, found by title, the checked one with value 1), a `colorWell` /
`colorPicker`'s is `#rrggbbaa` in lowercase (its swatches are `Swatch 0`…`Swatch 47`, row by row;
the panel's sliders are `Hue`, `Saturation`, `Brightness`, `Opacity`), and a `datePicker`'s is the
ISO 8601 local date `yyyy-MM-dd'T'HH:mm`. A date picker's pills are Buttons named `<label> date`
and `<label> time` (clicking opens the popover); a calendar's days are Buttons named by their day
number (`Previous month 30` and `Next month 2` for the neighbouring months' days; disabled when
outside the range), its header buttons `Previous Month` and `Next Month`, and the time panel's
steppers `Hour` and `Minute` with `Increment` and `Decrement` keys. The Demo's immediate window
has a `Level` picker, a `Tint` well and a `Due` date; the Demo's smoke suite opens each and picks.

A `dockArea`'s floating tree is a `Group` item `Floating <title of its shown panel>` and its title bar a `Button` `Move <title>` (drag it to move the float; the layout is written on release); while a tab is dragged, the drop markers over the group under the pointer are `Button`s `Dock here`, `Dock left`, `Dock right`, `Dock top` and `Dock bottom` (value 1 for the one the pointer is on).

A presentation in a window of its own (`presentInWindow`, a torn-out dock panel) is a window of its own in `windows` (scene `presentation`), read and driven like any immediate window; `act key escape` there dismisses it. The Demo's immediate window has an `Inspector Window` button (`demo.immediateState` reports `inspector`).

A `pressable` (any content that takes clicks and drags) is a `Button` item by its label; a `firstThatFits` candidate that is not shown is not an item.

In a translucent immediate window (`chrome: .translucent`) a press on the title bar's empty parts drags the window, as in a retained one: a control in the bar's row keeps its press. Headless, `HeadlessWindow.isTitleBarDragRegion(_:)` says where, and such a press is counted in `titleBarPresses` instead of reaching the frame.

An `ImmediateRegion` inside a retained window is read the same way: its items join the window's
elements in `inspect`, are found by label for `act`, `assert` and `capture`, and appear in an
action's `changes`. The Demo's *Immediate* page (`demo.selectPage page: Immediate`) has one.

## Native file dialogs

Live `native menus` lists menu paths. Invoke one with `native menu` and a path such as `File > Save Scene As…`. Invocation returns queued because handlers can enter modal loops. Discover the panel with `native dialogs`, then call `native dialog` with its dialog ID, response accept/cancel, and the absolute selected path. Alerts can be answered using their button titles.

AppKit's remote file chooser has no public selected-URL setter. `AutomationFileDialogs` wraps normal native panels and supplies a validated completion path for automation. Renderer and Editor use it. The bridge checks open-file existence, file/directory mode, content types and destination parent directories. Panels with a custom URL validator and unregistered panels report unsupported automated acceptance. Inspection and cancellation remain available.

## Integrate another application

Add the `MetalGraphicsAutomation` SwiftPM product alongside `MetalGraphicsLib`. Before creating native windows, call:

```swift
if AutomationHost.runHeadlessIfRequested(scenes: scenes, configure: { app in
  app.manageDocking(workspace)
}) { return }
```

During normal AppKit startup, call `AutomationHost.enableLiveIfRequested()`. Hosts created through `RetainedWindowContent` register their windows automatically. Pass the same commands dictionary to both calls for app operations. Each command accepts and returns `AutomationValue`, a Codable JSON value. Command handlers run on the main actor and must marshal changes to a window's executor where required.

A command that changes a model the windows read on their next frame (a dock layout, a selection) and then returns state read from the windows (a mounted panel, a caret) awaits `AutomationHost.settle()` first: headless it steps the app until nothing is left to draw, live it waits until every window is idle (at most 2 s). Without it the result is the state before the change. A headless window's tree lives on the main thread and its posted work runs only when the app steps, so a command must not await work posted there: run it in place when the window's thread is the main one (`OpenFiles.perform`, `DemoWindows.select`). Tests that call commands over their own `HeadlessApp` set `AutomationHost.settleForTesting`.

Use `AutomationFileDialogs.runModal` or `begin` when presenting file panels that need programmatic URL selection. These preserve native selection and cancellation and return the chosen URLs explicitly. The independent `Examples/ViewportClient` package demonstrates both live AppKit and headless integration through public products.

## In an app of its own

An app in its own repository gets the MCP server and the `app-control` skill from the Claude plugin in `ClaudePlugin/` (enable it in the app's `.claude/settings.json`; `ClaudePlugin/README.md`). Its server is this repository's `MetalGraphicsMCP`, built inside the app's package (`swift build --product MetalGraphicsMCP`), so it matches the library version the app uses. `launch` takes the app's absolute executable path and `build: true` builds it in its own package. The app's smoke checks run with its own `swift run <App>Smoke` (docs/Smoke.md ▸ In your own app).

## Agent workflow and verification

The repository instruction in `AGENTS.md` routes future agents to `.claude/skills/app-control/SKILL.md`. The existing ui-tests and drive-app skills also link to it. Use focused XCTest suites for repeatable failures and the MCP bridge for interactive workflows.

Before intermediate drawing was deferred, two M4 Max runs of five trials each measured median times of 2.4–8.1 ms for three Renderer toolbar selections through a live MCP batch and 74–87 ms headlessly, including headless settling. The current driver took about 690 ms for the same three selections across three trials per run. The second run overlapped the regression suite. These local measurements exclude startup and screenshots. Actual image transport and complex scene rendering add their own costs.

The move/rotate/scale gizmo benchmark uses Debug builds, a 1360×810-point window at 2× scale, 24 input steps per drag, and `wait: "gpu"` on both the tool selection and drag. With one warmup and five alternating live/headless trials, deferring intermediate drawing reduced the median headless sequence from 1,039 ms to 800 ms (23% less elapsed time); the fresh live median was 761 ms. Scene setup, transform assertions, startup, and PNG encoding are excluded. All resulting transforms matched the original workflow. These numbers measure end-to-end MCP latency on the local M4 Max, not GPU frame time.

A subsequent phase profile found 228 ms per drag in input/layout work, versus 15 ms settling and 2 ms reading back the discarded GPU-wait image. Sampling traced the dominant cost to full-window layout after each numeric inspector field update. Text fields now reshape and reposition their own contents when their height is unchanged, preserving the inherited text style; height changes and pending global layout still take the full layout path. Caret scrolling likewise updates locally. This introduces no idle work or new per-frame allocations: each field retains its last layout's text scope, and same-height edits invalidate rendering instead of the whole layout. The cost follows the changed text rather than the full window tree. Headless GPU completion also avoids pixel readback unless a capture is requested.

With those changes, the same five-trial benchmark measured headless medians of 29 ms move, 54 ms rotate, 38 ms scale, and 121 ms for the complete sequence (85% less time than 800 ms). Live mode also benefited from the shared text-field change, measuring 85 ms for the complete sequence. All transforms matched, and the final headless viewport's pixels were byte-for-byte identical to the previous run. Captures still took about 190 ms including PNG transport, measured separately from the action sequence.

In an app launched for automation each window also times its frames for `perf` (two clock reads a frame; one nil check in an ordinary launch). The automation bridge does no per-frame tree inspection while idle. Queries walk the mounted tree on demand. Captures allocate an offscreen target and transfer pixels only when requested. Socket requests are serialized per app, while UI and GPU work remain on their designated executors.

## Smoke check

`swift run Smoke` runs every app's smoke checks against the built apps through `MetalGraphicsMCP`, headless, the way an agent drives them: by label, through registered commands and menu shortcuts. The same checks run in memory under `swift test` (`swift test --filter SmokeTests`, each a Swift Testing case on a new copy of the app). They live in `Sources/SmokeChecks` (one suite per app: scenarios of steps written with a result builder, and plain Swift checks) and `Tests/SmokeScenarios/<App>/*.json` (scenarios as data). Each app is first checked to go idle when left alone; every check starts from the first launch (a `state.restore`, or a new copy for the apps whose session-only state a saved state leaves out); a freshness check proves a fresh copy looks like the first launch; then `audit` lists layout problems (warnings, failures with `--strict`). About 6 s for all seven apps with two copies of each; a failure names its step and keeps a capture and the element tree.

```bash
swift run Smoke --build                    # build, then check all seven apps
swift run Smoke --app Renderer --check rail
swift run Smoke --scenario Tests/SmokeScenarios/Editor/welcome.json
swift run Smoke --live --app Demo          # real windows, with preferences of their own
swift run Smoke --workers 3 --profile      # more copies per app; time by phase
```

Run it after a change to an app's UI, commands or menus, or to the automation layer, alongside `swift test`. A new feature's MCP support gets a check in its app's suite in `Sources/SmokeChecks`, or a JSON scenario. Writing checks, the step DSL, JSON, isolation, workers and the flags: [Smoke.md](Smoke.md).

## Coverage check

`python3 Tools/coverage.py` launches each app headless and fails (exit 1) when automation is missing, in about 1 s:

- a menu item with no command: `Tools/coverage.json` maps each menu path to the command it runs, or ignores it with a reason (AppKit's own items, text editing that reaches the focused field);
- a pattern in `require` with no command: every app registers an `*.inspect`, `state.save` and `state.restore`;
- a command missing from this page and the app-control skill, or called by no smoke check or test (`unexercised` lists the exceptions with their reasons, such as the chat commands that cost a real Claude turn);
- an app that doesn't go idle when left alone; with `--strict`, unlabelled, clipped or overlapping controls.

```bash
python3 Tools/coverage.py                # all five apps
python3 Tools/coverage.py --app Editor   # one app
python3 Tools/coverage.py --json         # a machine-readable report
```

Run it with the tests and the smoke check. A new menu item or command must pass it in the same change.
