---
name: app-control
description: Control and test MetalGraphics applications through their MCP automation bridge. Use for live or headless app inspection, control interaction, viewport workflows, screenshots, and native menu/file-dialog checks in Renderer, Editor, Demo, Storybook, ImmediateStorybook, or a client using MetalGraphicsAutomation.
---

# MetalGraphics app control

Use MCP for app interaction when the bridge is available. Headless is the default for retained UI, layout, input, and rendering verification. Use live mode for AppKit windows, native menus/dialogs, and visible presentation. Follow an explicitly requested mode.

The general rules (the contract, what a new feature ships with, the verify loop) are the global `automation-first` skill's; this repository is its reference implementation. This page is what is particular to these five apps (Renderer, Editor, Demo, Storybook, ImmediateStorybook). Before landing a feature, run `swift run Smoke` (or `swift test --filter <App>Tests.SmokeTests` in memory) and `python3 Tools/coverage.py`: the latter fails when a menu item has no command, or a command is undocumented here or in `docs/Automation.md`, or no smoke check or test calls it.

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

Register once. Check available MCP tools before adding configuration again. A client may need to reconnect its MCP servers after registration. In Claude Code the repository's `.mcp.json` registers it (`Tools/mcp-server.sh`, which builds the server when missing): call the `mcp__metalgraphics__*` tools directly, and screenshots come back as images. A rebuilt server is picked up after `/mcp` reconnects. For a session where those tools are unavailable, and for scripted checks, `Tools/mcp_client.py` provides a persistent stdio client using Python's standard library. Its `MCPClient.call` returns the full MCP result including `structuredContent`, `content` images, and `isError`.

Call `apps` first. Attach to the appropriate enabled session, or call `launch` with the absolute built executable path and `mode: "headless"` or `"live"` (`build: true` builds the product first). `launch` returns a session ID, temporary working directory and app log. Headless sessions accept width, height, scale, and light/dark theme. Launched sessions, live too, have preferences of their own (dock layout, viewport options, windows, Renderer chats): a live check neither starts from nor changes the user's; `preferences: "user"` opts out. Running app instances remain distinguishable by session and PID.

## Inspect and act

1. Call `windows` and use the returned instance ID explicitly when more than one window exists.
2. Call `inspect` with a label/type filter and a useful limit. Use returned element IDs when labels repeat. Removed elements produce `stale_element`; inspect again before choosing a replacement.
3. Call `act` with action `click`, `type`, `key`, `drag`, or `scroll`. Target an element ID or exact label. Points use window content coordinates, with y down. Drag uses `to: [x,y]`; scroll uses `delta: [dx,dy]`. Key modifiers are `command`, `shift`, `option`, and `control`.
4. Use `batch` for an ordered sequence. Every action has `op`, such as `act`, `inspect`, `assert`, or `command`. The batch stops at the first error and returns its index and completed results. It does not roll back previous actions.
5. Read the result's `changes` first: `act`, `command`, `batch` and `native menu` report what they did to the windows (`added`, `removed`, `changed` with `from`/`to`, `focus`, windows `opened`/`closed`, or `none`), so most checks need no `inspect` afterwards. For what happens later (a posted task, a chat turn, an animation), give the request an `until` condition, or call `wait`: an element (`label`, `labelContains`, `type`, `element`, optional `expected` fields, or `absent: true`), a command's result (`command`, `arguments`, `expected` by dotted path: `{"running": false}`), or `idle: true`; `timeout` defaults to 5 s, and a timeout returns what was last seen. Never sleep and re-inspect.
6. Check the rest with `inspect` or `assert` with an `expected` object. Request `capture` for visual questions. It returns PNG image content directly and supports an element crop. Optional absolute `reference` path and per-channel `tolerance` compare decoded pixels. For layout, run `audit` before reaching for a screenshot: it reports truncated text, controls clipped by the window, overlapping controls, hit areas under 12 pt and controls with no usable label, as text.

Labels come from a control's text, a text field's prompt, a list row's label, or, for an icon with no text of its own, its tooltip (`.help`). Dock tabs are named by their titles and text editors by their `label` (the chat composer is "Message"). When a label matches several elements, `type` narrows them first (`"type": "ListRow"`); then a control wins, then something that takes a press (or a tooltip-labelled icon), then a list row, over plain text, and nested wrappers resolve to the innermost; otherwise use the ID from `inspect`. `act` with action `pointer` and a `point` hovers (tooltips show after 0.6 s).

`swift run Smoke` checks all five apps headless through MCP in about 6 s (`--app`, `--check`, `--scenario`, `--live`, `--build`, `--strict`, `--workers`, `--profile`, `--json`); the same checks run in memory as `swift test --filter SmokeTests`. Run it after changing an app's UI, commands or menus, and give a new feature a check in its suite in `Sources/SmokeChecks` (a `Scenario` of steps: `Click`, `Run.<group>.<name>(…)`, `Expect`, `Wait`…) or a JSON scenario in `Tests/SmokeScenarios/<App>/`. A failure names its step and keeps a capture and the element tree. Guide: `docs/Smoke.md`.

MCP is the fast path: a live click or key takes ~1–20 ms (with `changes` ~2–6 ms more; `"changes": false` skips them), `inspect` ~8 ms, a live capture ~250 ms and a headless one ~30 ms, against ~230 ms a click with `uidrive`. Keep one session (and one `Tools/mcp_client.py` process) for a whole check.

## Edit, relaunch, measure

- **Edit loop.** After changing an app's code, call `relaunch` on its session: it rebuilds the product, saves the session's state, quits it and launches the new build with the windows, dock layout, preferences and the app's own state back (Renderer: scene, selection, cameras), in about 2 s for an incremental build. A compile error comes back as `errors` and the old session keeps running. `build: false` relaunches the same binary. To keep a setup for later, `state save` returns a folder; `launch` with `state` starts from it, and `state restore` puts it back in a running session. Apps register `state.save`/`state.restore` commands for their own part.
- **Logs.** `logs` returns the app's output since the last call; `errors: true` keeps errors, warnings and failures.
- **Performance.** `perf` returns each window's frames since the last call (count, drawn, mean and max ms, slow over 16.7 ms) and the process's CPU percent; `perf` with `duration: 1` starts the count over, leaves the app alone for that long and should show `idle: true` and, once settled, no frames drawn. Use it to check a change keeps the app idle and its frames cheap. Frame times are CPU time: a frame does not wait for its own GPU work (the next one does, before rewriting its buffers). Live, the first frame drawn after a window was idle is slower (~2–13 ms debug, cold thread and caches): it is reported as `wakes`/`wakeMaxMilliseconds`, apart from the mean, max and `slow`. To time an action's own frames, act, then `perf` without `duration` (a `wait` for `idle` in between leaves the count alone).

Menu shortcuts work live and headless: `act` `key` with `command`/`control` runs the enabled menu item that has the shortcut (⌘D Duplicate, ⌘Z Undo, ⇧⌘S Save As…) and returns its `menu` path; otherwise the key reaches the window, as with real input. The request waits for the item, so a batch's next step sees its result: `completed`, or `modal` when it opened a panel; answer that with `native dialogs`/`dialog`, which work headless too. Keys type what they would on a US keyboard with their modifiers (⌥1 "¡"), and a focused text field takes them first.

`inspect` and `changes` report `selected` for a list row and a picker's segment (the Renderer's Select/Move/Rotate/Scale). A slider or colour well captioned beside it is named by its `.accessibilityLabel` (Renderer: "Intensity", "Light color", "Direction X"). `"menu": false` sends it straight to the window. `native menus` lists shortcuts with their `modifiers`.

Typing inserts into the focused control. To replace a value, click the field, send key `a` with modifier `command`, then type. Use actual `act` interactions to verify buttons, fields and gizmos. Use registered `command` operations to prepare scene fixtures or inspect model state.

Responses distinguish input/layout completion from GPU completion. Use `wait: "gpu"` on an action or `capture` when the pixels matter. A live input response does not claim that WindowServer has presented the frame. Headless `step` advances the fake clock with `frames` and `dt`; bounded settling is available. Inspect `settled`/`idle` and timeouts instead of inserting fixed sleeps. Animated scenes may deliberately remain active.

## Renderer commands

Call `command` without a name to list what is registered; the list is the truth when it differs from this one. Renderer's window is a studio: a title row (scene menu, Select/Move/Rotate/Scale, + Add), an icon rail (Outliner, Inspector, Lights, Shader, Renders) and the viewport with glass overlays. It has no chat panel: the chat is the Agent app's. The rail's icons are clicked by their names (`label: "Lights"`); clicking the shown one folds the side to the rail.

Scene (`scene.*`), all on the shared document and its undo history:

- `inspect` returns the scene, `selectedIDs` (last is primary), `documentID`, `revision` and `viewportOptions` by viewport id (`shading`, `projection`, `grid`, `gizmos`, `hover`).
- `select` takes `id` or `ids`. `add` takes `shape` (`cube`, `sphere`, `plane`) and optional `id` and object fields. `duplicate`, `delete` (`id`), `undo`, `redo`.
- `transform`: `id` (defaults to the selection), `position`, `rotation` in degrees, `scale`, `color`, `name`; one `group` UUID makes repeated transforms one undo step (UI gestures already group).
- `renameObject` `{"id", "name"}`: one undo step; a taken name gets a number.
- Lights: `addLight` (`kind` directional/point/spot, optional `id`, `name`, `direction`, `position`, `color`, `intensity` 0–10000, `range`, `spotAngle` 1–89, `castsShadows`; at most 8), `updateLight` (`id` plus any of those, optional `group`), `removeLight` (`id`). `light` sets the sun's `direction`; `shadows` takes `enabled`.
- `applyPatch`: explicit-ID operations with `documentID` and `expectedRevision` from `inspect`, applied atomically. Schemas in [Automation.md](../../../docs/Automation.md).
- `save`, `open`: an absolute `path`. `new` (File > New Scene) fails with `unsaved_changes` over edits unless `discard: true`.

Workspace (`workspace.*`), the Workspace menu's paths: `inspect` (`railPanel`, `railFolded`, `panels`, `viewports`), `showPanel` (`panel`: Outliner, Inspector, Lights, Shader, Renders), `newViewport` (returns `viewportID`), `resetLayout`.

App graph (`graph.*`, [AppGraph.md](../../../docs/AppGraph.md)), the live app as nodes and links, cheaper than dumping `scene.inspect`, `inspect` or `chat.inspect`: `query` (`query` words or `mg://` ids, `kinds`, `depth` 1–3, `budget` tokens) returns NODE/EDGE lines and `nodes`; `explain` (`id`), `path` (`from`, `to`), `report` (`since: true` diffs against the chat's last turn), `inspect` (counts, providers). Element ids are `mg://element/<inspect id>`, so a found control can be passed to `act` as `element`.

Viewport and camera, routed to a viewport (`viewportID` from `camera.inspect`, optional with one viewport):

- `viewport.setShading` `{"shading": "lit|unlit|normals|wireframe|clay"}`, `viewport.setProjection` `{"projection": "perspective|orthographic"}`, `viewport.setOverlays` with any of `grid`, `gizmos`, `hover`.
- `view.snap` `{"axis": "+x|-x|+y|-y|+z|-z"}`: look down an axis at once.
- `camera.inspect`, `set` (`target`, `distance`, `yaw`, `pitch` in radians with pitch up to ±π/2, `projection`), `orbit`, `pan` (`delta`), `zoom` (`amount`), `look`, `fly`, `frame`.

Keys in the window: Q W E R pick the tool and ⌥1–⌥5 the shading wherever the focus is, unless a text field takes the letter; F frames with the viewport focused.

## Renderer chat

The app's agent session runs Claude Code with the user's sign-in (`claude auth login`; never ask for tokens). Neither the Renderer nor the Storybook docks a chat panel: the chat UI is the Agent app's. Drive the session with `chat.*`, the same paths the Agent app's panel uses; each returns what `chat.inspect` does (title, mode, model, `running`, status, pending approval, the chats, every turn with its blocks):

- `chat.inspect` (optional `chatID`), `chat.new`, `chat.select` (`chatID`), `chat.rename` (`chatID`, `title`; no title restores the automatic one).
- `chat.send` `{"text", "references": ["mg://…"], "images": ["/abs.png"]}` starts a turn, or reaches the running one at its next step. Poll `chat.inspect` until `running` is false.
- `chat.stop`; `chat.mode` (`ask`, `auto`, `plan`); `chat.model` (an alias or ID, empty for the default, Opus 5.5); `chat.effort` (`low`…`max`, empty for the CLI's default). In the chat panel's header the model picker (labelled by its model, `Opus 5.5`) is followed by the effort pill (labelled `Effort` for the default, else `Low`, `Medium`, `High`, `X-High`, `Max`).
- `chat.inspect` reports each turn's token `usage` and the chat's `context` (`used`, `window`); the header's context meter (`25%`, labelled by its help "Context: …") turns warning at 80 % and then runs `chat.summarize`: a summary turn, then a new chat that `continues` the old one.
- `chat.queue` (`text`, `references`; sent after the running turn completes, at once when idle), `chat.unqueue` (`index`), `chat.resend` (`turn`, `text`), `chat.branch` (`turn`: a new chat up to it; `parent` in `chat.inspect`). In the panel: ⌥↩ while a turn runs queues; the "Queued" rows have `Edit` and `Remove from queue`; a turn's footer keeps `Undo Turn` and puts `Rewind to Here`, `Edit` and `Branch` in its `⋯` menu (help "More"); "Branched from …" selects the parent.
- ⌘F opens "Find in chat" (matches per turn, "1 of n", Return/⇧Return, Esc); the chat list's search also matches message text ("in messages"); a chat row's menu has "Export as Markdown…", and `chat.export` (`path`, absolute) writes it; ⌘K opens the slash popup with "Chat: …" items first; ⌘L focuses the composer.
- Typing `/` at the start of the composer opens the slash popup (`/new`, `/mode plan`, `/model …`, `/effort …`, `/verify`, `/branch`, `/summarize`, `/fold all`, the app's actions for the composer's chips, saved prompts); `chat.prompts`, `chat.savePrompt` (`text`, `name`), `chat.deletePrompt` (`name`); "Save as Prompt" is in a turn's `⋯` menu.
- Finished turns but the newest are folded (`folded` in `chat.inspect`; `chat.fold` with `turn`, `folded`; the `Show n steps` / `Hide steps` buttons); runs of 3+ succeeded tool cards collapse to a `n tool calls: …` button; the header's `Jump to a turn` menu lists `Turn n · …` items; ⌥⌘↑/⌥⌘↓ step between turns.
- Each finished turn has a `summary` in `chat.inspect` (files changed with line counts, items touched, `checks` run with `passed`, `unchecked` the app expected), shown as the "Turn summary" card; `chat.verify` (`turn`) runs the unchecked ones without a Claude turn, as the card's `Verify` button does.
- `chat.decide` (`allowOnce`, `allowForTurn`, `deny`) answers a pending approval; `chat.answer` (`choices`, `text`) answers the agent's `ask_user` question (`chat.inspect`'s `pendingQuestion`), as the choice card's rows and Submit do; `chat.undo`, `chat.rewind`, `chat.runPlan` take a `turn` number.

- `chat.events` (the run's recent app events and the chat's idle ones), `chat.inline` (`uri`, `text`: an inline edit whose change is proposed), `chat.accept` / `chat.reject` (the latest proposal).
- `agent.tools` lists the app's agent tools; `agent.call` (`tool`, `arguments`) runs one outside a turn, as Auto, with no Claude usage. `agent.actions` (`uris`) and `agent.act` (`title`, `uris`) list and run the inline actions.
- The agent's `ui_inspect`, `ui_act`, `ui_wait`, `ui_capture` and `ui_audit` drive the app's own interface (labels, `mg://element/…` ids, the short `e12` ids `ui_inspect` gives within the `window` it names, or points; `ui_inspect` folds a control's hit area and text into it, `limit` default 30; `ui_act` returns `changes`); in a Claude turn a repeated read-only call with an unchanged result answers "Unchanged…" (asked again, the full result), while `agent.call` always returns it in full; `story_inspect` lists laid-out or text canvas nodes, `tree: "full"` all; `ui_act` answers `refused_target` inside the chat panel, its cards and the inline prompt, and for Quit/Close/Claude menu keys. Automation's `act` takes the same `refuse` field; `inspect` takes `labelled: true` and `labelContains`. `perf` (`duration` ≤ 5) and `app_logs` (`since`, `errors`, `search`; the app's stdout and stderr, kept from launch) let the agent check its change left the app idle and quiet; the Storybook's agent also has `build` and `run_tests` (`filter` or `affected`), and `board_capture` (`board`, `appearance`, `section`: a design board as a PNG; from a terminal, `storybook_board_capture`), and `code_definition`, `code_references`, `code_hover`, `code_diagnostics` (`file` with `line` and `column` or `symbol`; sourcekit-lsp, empty until its background index is built).
- **The Agent app** (`swift run Agent`, or `launch` its executable): drives a debug Storybook or Renderer over its agent link (debug builds serve one at launch; discovery's `agentLinks()`). `agent.apps`, `agent.launchable` (Storybook, Renderer, ImmediateStorybook, Editor, Demo, `running` or not; the last three serve a link through the generic `AgentCommandHost`, whose tools are `ui_*`, `perf`, `app_logs`, `app_commands` and `app_command`), `agent.launch` (`app`: builds and starts it when not running, then connects; a real `swift build`, so slow), `agent.connect` (`app`: adds a connection and selects it; several apps stay connected), `agent.disconnect` (`app`, default the selected one), `agent.sweeps`, `agent.sweep.start` (`template` or `title`+`prompt`+`uris`, `budget`, `maxTurns`), `agent.sweep.status`/`.pause`/`.resume`/`.cancel` (`id`): read-only sweeps over many items with a report (`/sweep …` in the composer, sweep rows in the sidebar, a report card with "Fix with Claude"), `chat.attach` / `chat.detach` (`app`: another connected app whose tools the chat uses as `<app>_<tool>`; "Also use" toggles above the composer; its references carry `?app=`), `agent.status` (`phase`: launching, connected, building, relaunching, waiting when the app quit: it reattaches to the app's next instance…); at launch it returns to the last app it connected to; a live debug Storybook or Renderer with no Agent app attached opens one (or asks the running one to connect) when an item action, inline edit or Reference in Chat needs it, while headless and test sessions keep running those in the app's own session; `chat.*` drive the connected app's session, and its `app_relaunch` rebuilds and replaces the app inside the turn. An MCP launch of the Agent app publishes the connected app's tools under `agent_<tool>`.

These come from the shared agent module, so the Storybook has the same `chat.*`, `agent.*` and `graph.*` commands. A launched session's agent tools also appear as MCP tools named `<app>_<tool>` (`renderer_scene_inspect`, `storybook_story_select`). A turn costs the user's Claude usage: send one only when the task needs it; prefer `agent.call` to check a tool. More in [Automation.md](../../../docs/Automation.md#chat), [AgentModule.md](../../../docs/AgentModule.md) and [Renderer.md](../../../docs/Renderer.md#chat-with-claude).

To test navigation through real input, use `act` with right-button `mouseDown`, `pointer` motion, and `keyDown`/`keyUp` for WASD/QE. Headless `step` advances held movement; release keys and the mouse in cleanup. Held inputs default to zero settling frames. Click and drag accept `modifiers` and `button`, so Command-click tests actual multi-selection. The viewport only flies while right mouse is captured; prompt typing must not move it.

## Editor, Demo and Storybook commands

Each returns its app's `inspect`; arguments in [Automation.md](../../../docs/Automation.md#editor-operations).

- Editor: `editor.inspect` (folder, tabs, active file, caret, build), `editor.openFolder` (absolute `path`), `editor.closeFolder` (File > Close Folder, ⌃⌘W; saves edits first), `editor.openFile` (`path`, optional `line`, `column`), `editor.selectTab`, `editor.save`, `editor.saveAll`, `editor.closeTab` (an edited tab needs `save` or `discard`), `editor.build`, `editor.run`, `editor.test`, `editor.stop`.
- Demo: `demo.inspect` (pages, scenes, windows), `demo.selectPage` (`page`, optional `window`), `demo.openWindow` (`scene`: main, shared, workspace, immediate), `demo.immediateState` (the immediate window's `clicks`, `name`, `notifications`, `volume`, `about`).

Immediate-mode windows (`ImmediateUI`) and `ImmediateRegion`s inside retained windows have no element tree: automation reads their labelled items, and `inspect`, `act`, `assert`, `capture`, `audit` and `changes` work on them the same way (find controls by label; types `Button`, `Text`, `Toggle`, `Slider`, `TextField`, `ListRow`, `Tab`…). The Demo's `immediate` window and its *Immediate* page are the examples. A translucent immediate window (the ImmediateStorybook's) drags from its title bar's empty parts like a retained one.
- Storybook: `storybook.inspect`, `storybook.select` (`story`: `Component/Story`), `storybook.next`, `storybook.previous`, `storybook.setMode`, `storybook.setAppearance`, `storybook.cycleAppearance`, `storybook.zoom` (`to`: actual, in, out), `storybook.toggleOutline`, `storybook.setArg` (`name`, `value`), `storybook.resetArgs`, `storybook.clearActions`, `storybook.showPanel` (`panel`: canvas, controls, actions, source, inspector, interactions; puts a closed panel back and shows it, as Story > Panels does), `storybook.resetLayout` (Story > Panels > Reset Layout; the Canvas tab has no close ×, the other tabs' crosses are `Close <title>`; `inspect` reports the open `panels`), `storybook.replay` (replays the shown Animation story, as its `Replay` button does; `inspect` reports `replays`; `not_replayable` elsewhere). Claude (no chat panel here: it is the Agent app's): `storybook.highlight` (`uri`: an `mg://canvas/…` node to outline, empty clears), `storybook.inlineEdit` (`action`: open with `uri` and optional `text`, send, accept, reject, stop, openInChat (puts the item in the Agent app's composer), close; `inspect` reports `inline`), plus the shared `chat.*`, `agent.*` and `graph.*`; `agent.call` runs the agent's tools (`story_inspect`, `canvas_capture`, `golden_compare`, `parity_compare`…) without a Claude turn.
- ImmediateStorybook (`.build/debug/ImmediateStorybook`, the immediate-mode Storybook): the same `storybook.*` commands, plus `storybook.canvasFrame` (the canvas panel's rectangle in window points, and `story`, the shown story's own content rectangle: crop a `capture` to it), `storybook.setBackground` (content, grouped, window, card, wallpaper), `storybook.setWidth` (fit, 320…1024), `storybook.play` (runs the shown story's play function, returns each step's result), `storybook.showPanel` (Controls, Actions, Source, Inspector, Interactions) and `storybook.resetLayout`; `inspect` adds `background`, `width`, `inspector` and `play`. Its window is immediate: find controls and sidebar rows by label.
- Charts (both Storybooks' *Charts* group, the Demo's *Frame Stats* page): `chart.list`, `chart.inspect` (`chart`: a title; domains, series, hidden, hover, tooltip lines, brush, point counts), `chart.hover` (`series` + `point`, or `at`), `chart.toggleSeries` (`name`, optional `isolate`), `chart.setZoom` (`from`, `to`), `chart.resetZoom`, `chart.brush` (`from`, `to`, or neither to clear). By label a chart is its title and its legend entries are series names; set the Storybook's appearance to light first, since Both draws every story twice. The Demo adds `framestats.inspect` and `framestats.pause` (`paused`). [docs/Charts.md](../../../docs/Charts.md).

- Profiler (`.build/debug/Profiler`, docs/Profiler.md):
  - **Reading:** `profiler.inspect` (the capture as `frameCount`, status, target, selection, tab), `profiler.list` (running profiling builds), `profiler.frames`, `profiler.zones`, `profiler.flame` (`source`, `limit`), `profiler.spikes`, `profiler.redraws` (`element`), `profiler.compare`. The header's state is `inspect`'s `header` (`summaryOf` live/capture/range, `live` numbers, `followEnabled`, `notice`); `profiler.statusDetails` (optional `open`) returns its details popover's rows. Header labels: `Target`, `Record`/`Stop`, `Follow` (a chip, only while recording), `Status` (opens the details), `Compare with Baseline…` and `Save Capture…` (icon buttons, by `.help`).
  - **Driving:** `profiler.attach` (`pid` or `app`), `profiler.detach`, `profiler.launch` (`app`, `configuration`, `sampler`: builds with `MG_PROFILER=1` in `.build/profiler`, starts it and records; wait on `status`), `profiler.record`, `profiler.stop`, `profiler.follow` (`on`), `profiler.open`, `profiler.save`, `profiler.openBaseline` (`path`), `profiler.useAsBaseline`, `profiler.selectFrames` (`frame`, or `from` and `to`), `profiler.selectZone` (`name`, `frame`), `profiler.timeline` (`start`, `end` ms), `profiler.tab`, `profiler.moveTab` (`tab`, then `to` a tab, `timeline` or `inspector` with optional `zone` center/left/right/top/bottom, or `window: true`: what dragging a tab does; `inspect` reports `tabGroups`), `profiler.flameSource`, `profiler.flameFocus`, `profiler.selectElement`, `profiler.panels` (`details`, `inspector`: the tabs' and the inspector's shares, 0.1–0.9, what the sashes do; reported as `panels`, null and `layout_changed` once the panels are rearranged), `profiler.resetLayout` (the default layout).
  - **Fixtures:** `profiler.synthetic` (`frames`, `seed`, `baseline`) loads a generated capture.
  - **Live check:** launch a profiling build of an app (`MG_PROFILER=1 swift build --scratch-path .build/profiler --product Demo`, then `launch` `.build/profiler/debug/Demo`) and the Profiler, `profiler.attach` and `record`, drive the app (headless: `act` and `step`), then `stop` and read `profiler.zones`.
  - **Agent tools** (published as `profiler_<tool>`): `profile_summary`, `profile_frame`, `profile_spikes`, `profile_redraws`, `profile_compare`, `profile_select`. Every app's agent has `profile_self` (it needs a profiling build).

All six register `state.save` and `state.restore`, so `state` and `relaunch` keep what each shows.

## Native windows and dialogs

Live `window` supports open (scene ID), activate, resize (size), and close. `native` (live and headless) supports:

- `menus` to discover paths, enabled state and key equivalents.
- `menu` with `path: "File > Save Scene As…"` to invoke a menu (or press its shortcut with `act`). The response can be queued because its handler may open a modal loop.
- `dialogs` to inspect active native panels and their IDs.
- `dialog` with the discovered `dialog` ID, `response: "accept"` or `"cancel"`, and an absolute file `path` when choosing a file. Alert responses may use a button title.

Programmatic file selection requires the app's public `AutomationFileDialogs` integration. Inspect `canChooseURL` and the actual error for unsupported native surfaces. Renderer and Editor use the integration. Use bounded discovery polling for a queued native dialog. Inspect modal state before sending retained UI actions when a window is blocked.

## Lifecycle and failures

Close test processes through `session_close` when done; it removes their preferences too. It closes processes launched through MCP (`persist: true` keeps one running after its server exits), never the user's own app instances. Attached app windows can be closed through the window action within the user's task. Temporary documents and logs remain available at the returned directory for inspection.

On timeout or disconnect, inspect the app/session and current state before retrying a mutation. Completed work may have taken effect. Reconnect by rediscovering the session. Report partial batch completion accurately. The traditional `uidrive` remains available for checking actual NSEvent translation or WindowServer behavior when that is the verification goal.

When reporting results, state live/headless mode, actual workflows checked, any unsupported surface, and measured timings only when measured. Use focused automated tests for reproducible regressions. See [Automation documentation](../../../docs/Automation.md) for the public integration and runnable Python example.
