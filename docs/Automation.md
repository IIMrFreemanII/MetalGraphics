# Live and headless app automation

`MetalGraphicsAutomation` exposes a running app's retained UI and registered commands through a local socket. `MetalGraphicsMCP` connects those sessions to MCP clients over stdio. Both modes use the real retained input pipeline. Headless sessions render offscreen with Metal and advance a deterministic clock. Live sessions operate on existing window threads and AppKit windows.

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
| `launch` | Requires executable. Optional mode, width, height, scale, theme and working directory; `preferences` (`isolated`, the default, or `user`); `build: true` to `swift build` the product first; `hotReload: true` to reload saved Swift files and shaders in the running app, built for it with `build: true` (`docs/HotReload.md`); `state`, a folder `state save` wrote, restored at launch; `persist: true` to keep it running after the server exits. |
| `relaunch` | Rebuilds the session's product (`build: false` skips), saves its state (`state: false` skips), quits it and launches the new build as before with that state restored. A failed build returns the compiler's `errors` and leaves the session running. Returns the new session; the state folder it saved is deleted once restored, and named under `state` only when it was not. |
| `logs` | The app's output since the last call (`all: true`: from the start), the latest `lines` (100); `errors: true` keeps lines naming an error, warning or failure, `search` those holding a string. |
| `windows` | Requires session. Returns window instance IDs, scenes and sizes. |
| `inspect` | Session, window and optional element/label/type/role filters, `labelContains`, `labelled: true` (only what has a label or takes an action), visibility and limit. Returns IDs, parent IDs, labels, values, state (`enabled`, `focused`, and `selected` for a list row or a picker's segment), geometry and supported actions. |
| `act` | Session, window, action and element/label/point. Supports click (`count` 2 or 3: a double or triple click), type, key, drag and scroll; `modifiers` are held for a click, a drag or a scroll (⌘-scroll zooms a canvas). A trackpad's gestures at the point: `swipe` (two fingers, by `delta` points as they move, with `modifiers`), `pinch` (`amount`: 0.5 opens to half as large again, negative closes) and `smartZoom` (a two-finger double tap). Returns `changes`. An optional `refuse` (`inside`: element type names, `menus`: menu words) makes it fail with `refused_target` instead of reaching those elements, what they presented, the focus inside them, or such menu items: the agent's `ui_act` passes the chat panel. |
| `batch` | Session, optional default window and actions. Each action has an op. Stops at first error and reports completed results, and the whole batch's `changes`. |
| `wait` | A condition, polled until it holds or `timeout` seconds (5) pass; fails with the last observation. See below. |
| `<app>_<tool>` | An app's agent tools, published per launched session from its `agent.tools` (for example `renderer_scene_inspect`, `storybook_story_select`); a call runs the session's `agent.call`. A second session of the same app gets `<app>_<session prefix>_<tool>`, and every one takes an optional `session`. The list changes as sessions open and close (`notifications/tools/list_changed`). |
| `audit` | Layout problems in every window (or one): `truncated` text, controls `clipped` by the window, controls that `overlap`, hit areas under `minTarget` (12 pt, `small`), controls with no label an agent could use (`unlabeled`). `kinds` filters. |
| `perf` | Per window, the frames since the last `perf`: count, drawn, mean and max milliseconds, `slow` (over 16.7 ms), `idle`; and the process's CPU time and percent. A frame's time is its CPU time: it commits its GPU work and goes on, and the next frame waits for that work only before rewriting what it reads (the profiler's `gpuWait`). Live, the first frame drawn after a window was idle runs on a thread and caches gone cold (some 2–13 ms in a debug build): it is counted in `wakes` and `wakeMaxMilliseconds`, not in the mean, max or `slow`. Frames an automation request runs to apply its input are not counted; the frame that draws the result is. `duration` starts the count over and leaves the app alone that long (headless: its own clock) to check that it goes idle; `wait` for `idle` leaves the count alone. |
| `state` | `save`: the windows, the preferences (dock layouts, `UIStorage`, the windows to reopen) and the app's `state.save` command's result, into a folder. `restore` with `path`: puts them back in this session (preferences only into a session's own suite; `only: "app"` for the command alone). Without `path`, `save` writes into the session's folder, which is removed later: give `path` to keep a state. |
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

A `key` with command or control goes to the menu bar first, as a real key press does, live and headless: when an enabled menu item has that shortcut, it runs and the result names it, `"menu": ["Object", "Duplicate Selection"]`; the window does not see the key. The request returns once the item's handler has, live and headless: `completed` is true, or `modal` is true when the item opened a panel, which `native dialogs` and `dialog` answer; so the next request, or a batch's next step, sees what it did. With no enabled item, or with `"menu": false`, the key goes to the window. `native menus` lists each item's `key` and `modifiers`, `enabled`, `checked` and `hidden`, in menu order, the app's items as the user would see them on opening their menu (the library's dynamic submenus and sections built, `enabled`, `checked` and titles read from the app's closures; docs/AppShell.md); `refresh: true` reads each menu as opening it would (its delegate's `menuNeedsUpdate`, then validation: SwiftUI's commands and dynamic submenus show their current titles and states, and AppKit adds what it adds on opening, such as Start Dictation); `separators: true` lists the separators too, in their places (`separator: true`, an empty title, the menu's path then `""`), for a check that compares a whole menu bar. A headless session builds the app's menu bar too (hidden: the process is an accessory). With no key window there, menu items aimed at the first responder (Cut, Copy, Paste, Select All) are disabled, so those keys reach the window's focused element. Apps pass their menus to `AutomationHost.runHeadlessIfRequested(..., menus:)`, the same closure as `RetainedApplication.run`'s; an app whose menus fill an `AppMenuBar` passes it as `AutomationApp(scenes:configure:commands:menus:)`.

The window an `act` acts on is the key window for its tree, as a click on it would make it, also live with the app in the background or the screen locked: a canvas's right-click menu opens and its keys arrive. Actions use window content points with the origin at the top left. Drag uses `to: [x, y]` and optional steps. Scroll uses `delta: [dx, dy]`. Key accepts a character or a name such as return, tab, escape, delete, or left, with modifier names command, shift, option and control. Type inserts text; focus the field and send Command-A first to replace its value.

**Covered targets.** A press by label or ID (`click`, `drag`, `mouseDown`, and the click before `type`) lands on its target or fails. It goes to the target's middle when the target, or something in it, takes a press there. Otherwise it goes to a part of the target that shows, and the result says where: `at: [x, y]`. If none shows, the scroll views around the target are moved until one does, and the result has `scrolled: true`. If that does not help either, they go back to where they were and the request fails with `element_covered`, whose message names what is on top and whose `details` hold both elements (`target`, `by`). Close or move that, or press a `point`: a press by coordinates goes where it is told. What only draws, follows the pointer or has `.allowsHitTesting(false)` covers nothing, and a press on a text goes to the row it is in. An open menu or popover covers everything but what opened it. In an immediate window a press goes to the item's middle, unchecked.

An input response means input and layout were processed. `wait: "gpu"` or `capture` synchronizes rendered pixels. A live GPU capture renders the retained surface into an offscreen target; use the native driver when the verification specifically concerns WindowServer presentation. The bridge does not capture native file-dialog pixels through retained capture; `native dialogs` exposes their structured state.

Headless `act` defers drawing during its intermediate input frames. Every pointer/key transition, layout update, mailbox delivery, and fake-clock tick still runs; pending paint is retained until the action's normal settling phase. Explicit pixel reads force fresh rendering even during a deferred scope. `step` and ordinary `HeadlessApp` input helpers continue rendering each frame, so tests that need to observe intermediate animation frames can drive those directly. `wait: "gpu"` waits for the final rendered result without reading pixels back to the CPU; `capture` performs the readback when an image is requested.

An icon with a tooltip and no text of its own (a dock rail's tile, an icon button with `.help`) is labelled by its tooltip, so `click` with `label: "Inspector"` works. A wrapper that takes presses of its own (a `.contextMenu`'s right click, an `.onHover`) around such a control, with no text of its own beside it, takes the control's label; so a menu labelled "Rig" whose face shows "Crowd" goes by "Rig" alone. A dock tab is labelled by its title and a `TextEditor` by its `label` (the Renderer's chat composer is "Message"); a `Table`'s column grip by the column it resizes ("Resize Name": `drag` it to resize, `click` a title to sort); a form control whose caption sits beside it (a slider in a property row) by its `.accessibilityLabel(_:)` (the Renderer's "Intensity", "Direction X"); other elements can name themselves through the package's `AutomationLabelled`. A key press types what the key does on a US keyboard with its modifiers, as a real one does: ⇧1 is "!", ⌥1 "¡". When a label matches several elements, a `type` in the request narrows them first (`"type": "ListRow"`), and `within` keeps the one beside another label: in a list where every row has a "Delete", `"label": "Delete", "within": "Milk"` is the Milk row's (it shares a container with "Milk" that holds no other "Delete"; a list row named "Milk" is around its own buttons). `act`, `assert`, `capture`, `inspect`, `wait`/`until` and the agent's `ui_*` tools take it; in an immediate window the row must be a labelled item (`ui.listRow`), not a bare `hstack`. Then a control wins, then something that takes a press, then a list row or self-named element, over the text inside or beside it; and wrappers around one control (a row made draggable and given a menu) resolve to the innermost. A label still ambiguous fails with `ambiguous_element`, which lists the matches and says to use an ID or `within`.

Element IDs belong to a mounted element in a particular window. Rebuilding or removing it makes the old ID stale. Labels with multiple matches produce an ambiguity error. Batch operations execute sequentially and retain completed mutations if a later operation fails. Timeouts can occur after some work has executed, so inspect state before retrying.

## A complete headless workflow

This one drives the Renderer, which lives in a repository of its own beside this one since December 2026 (`../Renderer`, launched from there); the calls are the same for any app.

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

The helper also accepts newline-delimited `{"tool": "apps", "arguments": {}}` requests on stdin. Keep it running for the whole workflow so its connections and launched sessions persist. Closing its stdin terminates the MCP server and its owned app processes. Temporary documents and logs are retained for inspection at the returned directory, for a while: a later server's first `launch` removes session folders (`MetalGraphicsMCP-<UUID>` in the temporary folder) that no running session uses and nothing changed for 6 hours, with any state saved there (one that holds a chat stays), so give `state save` a `path` to keep one.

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

### Node graphs

An app with a `NodeGraph` (`docs/NodeGraph.md`; the Storybook's *NodeGraph* story) serves the
`graph.*` commands by merging `NodeGraphAutomation.commands` into its own
(`Sources/MetalGraphicsAutomation/NodeGraphAutomation.swift`). A graph is found by its label
(`graph`; the newest when left out). Each command runs on the graph's own thread through the
paths its input takes, so an edit reaches the app's `onEdit` as a drag would and is applied (or
refused) by the app; each returns `graph.inspect`. By label, each card in view is an item of type
`GraphNode` (its title; value its id; `selected`) and each of its sockets one of type `GraphSocket`
(`title.socket`; value `input` or `output`), and each group by its title bar as a `GraphGroup` (its
title) with a `GraphGroupResize` on its corner (`title resize`); at full detail a card's chevron is a
`GraphNodeToggle` (`Collapse title` or `Expand title`) and, when shown, the minimap a `GraphMinimap`
(`Minimap`): `act` clicks and drags them. A collapsed card has no `GraphSocket` items. The `NodeGraph` element's
`value` has the counts (`nodes`, `links`, `groups`, `selected`, `zoom`).

| Command | Arguments |
| --- | --- |
| `graph.list` | none: `graphs`, the labels of the graphs mounted, newest last |
| `graph.inspect` | `graph`: `nodes` (`id`, `title`, `position`, `size`, `selected`, `inputs` and `outputs` with `name`, `type` and an input's `linked`, `kind` (`card`, `reroute` or `note`, with a note's `text`), `widgets` (`key`, `label`, `value`, `control`: `none`, `toggle`, `field` or `menu` with its `options`), `collapsed`, `state` (null, or `kind` `queued`, `running` with `step` and `total`, `cached`, `done` with `seconds`, `failed` with `message`), and a `preview`'s `placement`, `height` and `image`), `links` (`from`, `output`, `to`, `input`), `groups` (`id`, `title`, `position`, `size`, `hue`, `selected`, `members`), `selection` (`nodes`, `link`, `group`), `viewport` (`offset`, `zoom`), `size`, `wireStyle` (`curved`, `rightAngle`, `straight`), `detail` (`full`, or `title` when zoomed out below `summaryZoom`), `minimap` (`shown`, and its `bounds` in view points); `graph_not_found` lists the labels |
| `graph.select` | `nodes` (ids), `link` (`from`, `output`, `to`, `input`) or `group` (an id); `add: true` adds nodes to the selection; `node_not_found`, `group_not_found` |
| `graph.group` | `nodes` (ids), or none for the selection: ⌘G, a `.group` edit; `nothing_selected` |
| `graph.moveGroup` | `group`, `to` (`[x, y]`, its new top-left): moves it with its cards, as a drag of its title |
| `graph.resizeGroup` | `group`, `size` (`[w, h]`, at least 120 by 80), as a drag of its corner |
| `graph.viewport` | `zoom` (round the middle), `offset` (`[x, y]`), `center` (`[x, y]`, a graph point to show in the middle, at `zoom` when given: a click on the minimap), or `fit`: `true` for everything, `"selection"` |
| `graph.collapse` | `nodes` (ids), or none for the selection; `collapsed` (`true` or `false`), or none to toggle as ⌥C does: a `.collapse` edit (Reroutes do not collapse); `nothing_selected` |
| `graph.reroute` | `to`, `input` (the link arriving there), `at` (`[x, y]`, the Reroute's centre; the middle of the wire when left out): an `.insertReroute`, as ⌥-clicking the wire; `socket_not_found` |
| `graph.move` | `nodes`: `{id: [x, y]}`, the cards' new top-left corners in graph points: one finished move |
| `graph.connect` | `from`, `output`, `to`, `input`: a `.connect` (a `.reconnect` when the input is linked); `socket_not_found` when a socket is missing or the types differ |
| `graph.disconnect` | `to`, `input`: the link arriving there; `socket_not_found` |
| `graph.delete` | `nodes` (ids), or none for the selection, as Delete: the selected wire, else the selected group (its cards stay), else the cards; `nothing_selected` |
| `graph.activate` | `node` (its middle unless `at`), or `at` (a graph point) alone: a double click |
| `graph.setValue` | `node`, `key` (a widget's key, or `text` for a note's words), `value`: a `.setValue`, as editing it on the card; `node_not_found` |
| `graph.edit` | `node`, `key` (a `field` widget's, or `text` for a note): opens the field or editor over it with the keyboard in it, as a click (a note: a double click) does; `type` into it, Return (or a click outside) keeps it |
| `graph.menu` | `node`, `group`, a link (`from`, `output`, `to`, `input`), or none for the canvas, and `at` (a view point; the target's middle when left out): opens the right click's menu there, selecting what it is on; `nothing_selected` when the graph has no menu for it |

### Media views

An app with an `ImageViewer`, a `MaskPainter` or a `MediaPlayer` (`docs/MediaViews.md`; the
Storybook's *Media* stories) serves these by merging `MediaAutomation.commands`
(`Sources/MetalGraphicsAutomation/MediaAutomation.swift`).

**Finding an element.** Each is found by its label: `viewer`, `mask` or `player`, the newest when
left out. Each command runs on the element's own thread through the paths its input takes, so a
change reaches the app's bindings and `onStroke` as a drag would. Each returns the element's
`*.inspect`.

**By label:**
- an `ImageViewerImage` (`label image`), and in split mode an `ImageViewerDivider` (`label divider`);
- a `MaskCanvas` (`label canvas`): drag on it to paint;
- an audio player's `MediaPlayButton` (`Play` or `Pause`) and `Waveform` (`label waveform`);
- a video player's `NativeView`, under its label.

**Errors:** `viewer_not_found`, `mask_not_found` and `player_not_found`, each listing the labels;
`invalid_argument`.

| Command | Arguments |
| --- | --- |
| `image.list`, `mask.list`, `media.list` | none: the labels mounted, newest last |
| `image.inspect` | `viewer`: `mode`, `zoom`, `offset`, `percent` (100 is actual size), `fitted`, `split`, the pixel sizes of `image`, `compare` and `difference`, `frame` (where the image is drawn), `size` |
| `image.zoom` | `to` (a zoom, 1 fitted; `"fit"`; `"actual"`) with an optional `anchor` (`[x, y]` from the middle), or `step` (1 in, -1 out): as ⌘-scroll, F, `0`, `=` `-` |
| `image.pan` | `by` (`[x, y]` view points): as a drag |
| `image.split` | `to` (0 to 1): the divider, as a drag in split mode; `invalid_argument` in another mode |
| `mask.inspect` | `mask`: `strokes` (the count), `brush`, `erasing`, `base`, `image` (pixel size), `coverage` (the share painted) |
| `mask.stroke` | `points` (`[[x, y], …]`, 0 to 1 across and down the image), `width` and `erase` (the painter's when left out): one stroke, as a drag, reported to `onStroke` |
| `media.inspect` | `player`: `kind` (`audio`, `video`), `name`, `duration`, `position` (seconds), `playing`, `muted`, `peaks` (the waveform's count) |
| `media.play`, `media.pause`, `media.toggle` | `player`: as the button or Space |
| `media.seek` | `to` (seconds) or `fraction` (0 to 1): as a press on the waveform |

### Chat transcripts

An app with a `ChatTranscript` serves these by merging `TranscriptAutomation.commands`
(`Sources/MetalGraphicsAutomation/TranscriptAutomation.swift`; the Storybook does, over its
*ChatTranscript* stories). A transcript is found by its `label` (`transcript`, the newest when left
out); each command runs on its window's thread through the paths the wheel and its button take,
then answers `transcript.inspect`. Its button is `Jump to latest` (shown while it does not follow
the bottom). Errors: `transcript_not_found` (with the labels), `invalid_argument`.

| Command | Arguments |
| --- | --- |
| `transcript.list` | none: the labels mounted, newest last |
| `transcript.inspect` | `transcript`: `rows`, `built` (`[first, end)` of the rows built), `offset`, `scrollable`, `pinned`, `atBottom`, `firstVisible` (the top row's id), `jumpShown` |
| `transcript.scroll` | `to` (`top`, `bottom`: pins it), or `id` / `index` with `anchor` (`top`, `center`, `bottom`), reaching rows not built yet, or `by` (points down, as the wheel: off the bottom unpins it) |

### ImmediateStorybook

`swift run ImmediateStorybook` is the same gallery written entirely with the immediate-mode UI (`Sources/ImmediateStorybook`). It registers the `storybook.*` commands above with the same arguments, errors and `inspect` result, plus `state.save` and `state.restore`, and the same Story menu with the same keys. Its window is an immediate window: controls are found by label. Sidebar rows are the component names (`Button`, `Toggle`, `TextField`) and, under an open one, the story names; `Search Stories` is the search field; the bar has the `Mode` tabs `Canvas` and `Docs`, and `Reset`; under the toolbar is a dock (the `Canvas` tab has no `Close Canvas`; the others have `Close <title>`, and Story > Panels or `storybook.showPanel` brings a closed one back): the `Canvas` panel over the tabs `Controls`, `Actions` (with `Clear`), `Source`, `Inspector` and `Interactions` (item type `Tab`; the `Canvas` tab shares its label with the bar's `Canvas` segment, so pick by `type`/position or id). The Inspector lists the story's nodes as `Row N` (a click outlines the node on the canvas); Interactions has `Run`. Panels drag, split, float and tear out into windows; a torn-out panel is a non-modal floating window of its own, and the main window keeps taking input (play functions too). In Controls each arg's control carries the arg's name as its label (`title`, `isOn`, `style`); a story's own widgets keep their own (`Save`, `Show line numbers`, `Input`). The bar also has the canvas settings: pickers `Appearance` (Auto, Light, Dark, Both), `Background` (Content, Grouped, Window, Card, Wallpaper) and `Width` (Fit, 320, 480, 600, 800, 1024) (tap the picker, then the option), `Zoom Out` and `Zoom In` around the percent text, and the `Outline` chip. Each calls the setter the Story menu and the commands call. Besides the shared commands it has `storybook.setBackground` (`background`: `content`, `grouped`, `window`, `card` or `wallpaper`) and `storybook.setWidth` (`width`: `fit`, `320`, `480`, `600`, `800` or `1024`); its `storybook.inspect` also reports `background` and `width`, and `state.save`/`state.restore` carry them. It also has `storybook.play` (runs the shown story's play function, stepping the app until it ends, at most 5 s live; answers `story`, `steps`, `finished`, `passed` and `results`, each "pass" or the reason a step failed; `invalid_argument` when the story has no steps), `storybook.showPanel` (`panel`: `canvas`, `controls`, `actions`, `source`, `inspector` or `interactions`), `storybook.resetLayout` and `storybook.canvasFrame` (the canvas panel's content rectangle in window points, `x`, `y`, `width`, `height`, and `story`, the shown story's own content rectangle inside it, what `parity_compare` crops to; `canvas_not_shown` in Docs mode or when the canvas is closed or in another window); `storybook.inspect` also reports `inspector` (the node count, 0 until the Inspector has been shown) and `play` (the last run's results). In Both the story is drawn twice (light and dark) over the same args. Its state and its commands are tested in `Tests/ImmediateStorybookTests`, and its smoke suite (`ImmediateStorybookSmoke`) runs the Storybook checks on it, plus its play functions.

## The app graph (agent module)

Every app that adopts the agent module (the Storybook, the Agent app's connected apps, the Renderer) answers the `graph.*` commands on its live app graph ([AppGraph.md](AppGraph.md)):

| Command | Arguments and result |
|---|---|
| `graph.query` | `query` (words or `mg://` ids), optional `kinds`, `depth` 1–3, `budget` 300–6000 tokens: the live app graph's matches and their neighbours. Returns `text` (NODE/EDGE lines), `version`, `nodes` (`id`, `kind`, `label`). See [AppGraph.md](AppGraph.md) |
| `graph.explain` | `id` (an `mg://` id or words): one item with its attributes and links |
| `graph.path` | `from`, `to`: the shortest chain of links between two items |
| `graph.report` | optional `since: true` (diff against the selected chat's last turn), `budget`: counts, hubs, groups, bridges |
| `graph.inspect` | none: `version`, `nodes`, `edges`, `kinds`, `providers`, `contributions` (reads per provider) |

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

## Native views

A `NativeView` (an AppKit view in the tree, `docs/NativeViews.md`) is an element of type `NativeView`,
found by its host's `label`. Its `value` says where the UI last placed the view (`frame` and the shown
part `clip`, window points, and `opacity`), or `hidden: true`, and `lag` how far the view has followed
the UI (`placements`, `lastMilliseconds`, `meanMilliseconds`, `maxMilliseconds`). What is inside the
view is not in the tree: drive it with the app's own commands.

## Native file dialogs

Live `native menus` lists menu paths. The app's items are listed as the user would see them on opening their menu: dynamic submenus and sections (`addDynamicSubmenu`, `addDynamicSection`) built, and `enabled`, `checked` and the title read from the app's closures; AppKit's own (Writing Tools, Start Dictation) as they are (`addCommand(_:key:modifiers:enabled:checked:title:action:)`; docs/AppShell.md). Invoke one with `native menu` and a path such as `File > Save Scene As…`; each menu on the path is prepared the same way first, and an item that is disabled now is refused (`menu_disabled`). Invocation returns queued because handlers can enter modal loops. Discover the panel with `native dialogs`, then call `native dialog` with its dialog ID, response accept/cancel, and the absolute selected path. Alerts can be answered using their button titles.

AppKit's remote file chooser has no public selected-URL setter. `AutomationFileDialogs` wraps normal native panels and supplies a validated completion path for automation. Renderer and Editor use it. The bridge checks open-file existence, file/directory mode, content types and destination parent directories. Panels with a custom URL validator and unregistered panels report unsupported automated acceptance. Inspection and cancellation remain available.

## Integrate another application

Add the `MetalGraphicsAutomation` SwiftPM product alongside `MetalGraphicsLib`. Before creating native windows, call:

```swift
if AutomationHost.runHeadlessIfRequested(scenes: scenes, configure: { app in
  app.manageDocking(workspace)
}) { return }
```

During normal AppKit startup, call `AutomationHost.enableLiveIfRequested()`. Hosts created through `RetainedWindowContent` register their windows automatically. Pass the same commands dictionary to both calls for app operations. Each command accepts and returns `AutomationValue`, a Codable JSON value. Command handlers run on the main actor and must marshal changes to a window's executor where required.

A command that changes a model the windows read on their next frame (a dock layout, a selection) and then returns state read from the windows (a mounted panel, a caret) awaits `AutomationHost.settle()` first: headless it steps the app until nothing is left to draw, live it waits until every window is idle (at most 2 s). Outside a session it runs `settleForTesting`, and waits on the windows only while an `AutomationHost.inProcess` request runs: the app's own agent tools having used `inProcess` does not make later commands wait. Without it the result is the state before the change. A headless window's tree lives on the main thread and its posted work runs only when the app steps, so a command must not await work posted there: run it in place when the window's thread is the main one (`OpenFiles.perform`, `DemoWindows.select`). Tests that call commands over their own `HeadlessApp` set `AutomationHost.settleForTesting`.

Use `AutomationFileDialogs.runModal` or `begin` when presenting file panels that need programmatic URL selection. These preserve native selection and cancellation and return the chosen URLs explicitly. The independent `Examples/ViewportClient` package demonstrates both live AppKit and headless integration through public products.

## In an app of its own

The Renderer and the Editor are such apps since December 2026, in repositories of their own beside this one (`../Renderer`, `../Editor`): their commands, labels and keys are in each one's `docs/Automation.md`.

An app in its own repository gets the MCP server and the `app-control` skill from the Claude plugin in `ClaudePlugin/` (enable it in the app's `.claude/settings.json`; `ClaudePlugin/README.md`). Its server is this repository's `MetalGraphicsMCP`, built inside the app's package (`swift build --product MetalGraphicsMCP`), so it matches the library version the app uses. `launch` takes the app's absolute executable path and `build: true` builds it in its own package. The app's smoke checks run with its own `swift run <App>Smoke` (docs/Smoke.md ▸ In your own app).

## Agent workflow and verification

The repository instruction in `AGENTS.md` routes future agents to `.claude/skills/app-control/SKILL.md`. The existing ui-tests and drive-app skills also link to it. Use focused XCTest suites for repeatable failures and the MCP bridge for interactive workflows.

Before intermediate drawing was deferred, two M4 Max runs of five trials each measured median times of 2.4–8.1 ms for three Renderer toolbar selections through a live MCP batch and 74–87 ms headlessly, including headless settling. The current driver took about 690 ms for the same three selections across three trials per run. The second run overlapped the regression suite. These local measurements exclude startup and screenshots. Actual image transport and complex scene rendering add their own costs.

The move/rotate/scale gizmo benchmark uses Debug builds, a 1360×810-point window at 2× scale, 24 input steps per drag, and `wait: "gpu"` on both the tool selection and drag. With one warmup and five alternating live/headless trials, deferring intermediate drawing reduced the median headless sequence from 1,039 ms to 800 ms (23% less elapsed time); the fresh live median was 761 ms. Scene setup, transform assertions, startup, and PNG encoding are excluded. All resulting transforms matched the original workflow. These numbers measure end-to-end MCP latency on the local M4 Max, not GPU frame time.

A subsequent phase profile found 228 ms per drag in input/layout work, versus 15 ms settling and 2 ms reading back the discarded GPU-wait image. Sampling traced the dominant cost to full-window layout after each numeric inspector field update. Text fields now reshape and reposition their own contents when their height is unchanged, preserving the inherited text style; height changes and pending global layout still take the full layout path. Caret scrolling likewise updates locally. This introduces no idle work or new per-frame allocations: each field retains its last layout's text scope, and same-height edits invalidate rendering instead of the whole layout. The cost follows the changed text rather than the full window tree. Headless GPU completion also avoids pixel readback unless a capture is requested.

With those changes, the same five-trial benchmark measured headless medians of 29 ms move, 54 ms rotate, 38 ms scale, and 121 ms for the complete sequence (85% less time than 800 ms). Live mode also benefited from the shared text-field change, measuring 85 ms for the complete sequence. All transforms matched, and the final headless viewport's pixels were byte-for-byte identical to the previous run. Captures still took about 190 ms including PNG transport, measured separately from the action sequence.

In an app launched for automation each window also times its frames for `perf` (two clock reads a frame; one nil check in an ordinary launch). The automation bridge does no per-frame tree inspection while idle. Queries walk the mounted tree on demand. Captures allocate an offscreen target and transfer pixels only when requested. Socket requests are serialized per app, while UI and GPU work remain on their designated executors.

## Smoke check

`swift run Smoke` runs every app's smoke checks against the built apps through `MetalGraphicsMCP`, headless, the way an agent drives them: by label, through registered commands and menu shortcuts. The same checks run in memory under `swift test` (`swift test --filter SmokeTests`, each a Swift Testing case on a new copy of the app). They live in `Sources/SmokeChecks` (one suite per app: scenarios of steps written with a result builder, and plain Swift checks) and `Tests/SmokeScenarios/<App>/*.json` (scenarios as data). Each app is first checked to go idle when left alone; every check starts from the first launch (a `state.restore`, or a new copy for the apps whose session-only state a saved state leaves out); a freshness check proves a fresh copy looks like the first launch; then `audit` lists layout problems (warnings, failures with `--strict`). About 6 s for all five apps with two copies of each; a failure names its step and keeps a capture and the element tree.

```bash
swift run Smoke --build                    # build, then check all five apps
swift run Smoke --app Renderer --check rail
swift run Smoke --scenario Tests/SmokeScenarios/Editor/welcome.json
swift run Smoke --live --app Demo          # real windows, with preferences of their own
swift run Smoke --workers 3 --profile      # more copies per app; time by phase
```

Run it after a change to an app's UI, commands or menus, or to the automation layer, alongside `swift test`. A new feature's MCP support gets a check in its app's suite in `Sources/SmokeChecks`, or a JSON scenario. Writing checks, the step DSL, JSON, isolation, workers and the flags: [Smoke.md](Smoke.md).

## Coverage check

`python3 Tools/coverage.py` launches each app headless (or live, for an app whose `coverage.json` entry has `"launch": {"mode": "live"}`: one with no headless mode) and fails (exit 1) when automation is missing, in about 1 s:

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
