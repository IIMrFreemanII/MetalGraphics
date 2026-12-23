---
name: app-control
description: Control and test an app built on MetalGraphics through its MCP automation bridge (the mcp__metalgraphics__* tools). Use for live or headless app inspection, clicking and typing by label, screenshots, layout audits, idle and frame-cost checks, native menus and file dialogs, relaunching after an edit, and adding an app's own commands.
---

# Driving an app on MetalGraphics

`<MetalGraphics>` is the library's checkout: `../MetalGraphics` beside your app when the app
depends on it by path, else `.build/checkouts/MetalGraphics`. The general rules (the automation
contract, what every feature ships with, the verify loop) are the `automation-first` skill's; this
page is how this library does them.

Headless is the default for UI, layout, input and rendering checks. Use live mode for AppKit
windows, native menus and dialogs, and visible presentation. Follow a mode the user asks for.

## Connect

This plugin registers the `metalgraphics` MCP server: it builds the library's
`MetalGraphicsMCP` inside your app's package (`swift build --product MetalGraphicsMCP`, a few
seconds the first time), so it always matches the library version your app uses. Call the
`mcp__metalgraphics__*` tools directly; screenshots come back as images. After a rebuild of the
server, reconnect with `/mcp`.

Call `apps` first. Attach to a running session, or `launch` the app with the absolute path of its
built executable (`<your app>/.build/debug/MyApp`), `mode: "headless"` or `"live"`, and
`build: true` to build it first. Headless sessions take width, height, scale and a light or dark
theme. Every launched session, live too, has preferences of its own: it neither reads nor changes
the user's. Close it with `session_close` when done.

## Inspect and act

1. `windows`, then use the returned window ID when there is more than one.
2. `inspect` with a label or type filter and a limit. Use element IDs when labels repeat.
3. `act`: `click`, `type`, `key`, `drag`, `scroll`, `pointer` (hover), by element ID or exact
   label. Points are window content coordinates, y down. A press by label lands on its target
   (scrolled clear when needed) or fails with `element_covered`, naming what is on top.
4. `batch` for an ordered sequence; it stops at the first error and reports what completed.
5. Read the result's `changes` first (`added`, `removed`, `changed`, `focus`, windows `opened`
   or `closed`): most checks need no `inspect` afterwards. For what happens later, give the
   request an `until` condition or call `wait` (an element, a command's result, or `idle: true`).
   Never sleep and re-inspect.
6. `assert` with an `expected` object; `capture` for visual questions (PNG, element crop,
   `reference` compare); `audit` before a screenshot for layout: truncated text, clipped or
   overlapping controls, small hit areas, controls with no usable label.

Labels come from a control's text, a field's prompt, a list row's label, or an icon's `.help`
tooltip. When a label matches several elements, `type` narrows them, and `within` keeps the one
beside another label (`"label": "Delete", "within": "Milk"`).

A node graph (`NodeGraph`) shows each card in view as an item of type `GraphNode` (its title) and
each socket as a `GraphSocket` (`title.socket`), and each group by its title bar as a
`GraphGroup`, a card's chevron as a `GraphNodeToggle` (`Collapse title`, `Expand title`) and the
minimap as a `GraphMinimap` (`Minimap`), so `act` clicks and drags them by label; the `graph.*`
commands (`graph.inspect`, `select`, `viewport` (also `center`), `move`, `connect`, `disconnect`,
`delete`, `group`, `moveGroup`, `resizeGroup`, `collapse`, `reroute`) edit it through the app's own
`onEdit`, when the app serves them. `graph.inspect` reports each card's `kind`, `collapsed`, run
`state` and `preview`.

Media views (`<MetalGraphics>/docs/MediaViews.md`) are found by label:
- an `ImageViewer`'s image (`label image`) and, in split mode, its divider (`label divider`);
- a `MaskPainter`'s canvas (`label canvas`): drag on it to paint;
- an audio `MediaPlayer`'s `Play`/`Pause` button and its waveform (`label waveform`).

The commands are `image.inspect`, `zoom`, `pan` and `split`; `mask.inspect` and `stroke`;
`media.inspect`, `play`, `pause`, `toggle` and `seek`.

A `ChatTranscript` is found by its label (`transcript`, the newest when left out): `transcript.list`,
`transcript.inspect` (`rows`, `built`, `offset`, `scrollable`, `pinned`, `atBottom`, `firstVisible`,
`jumpShown`) and `transcript.scroll` (`to`: `top` or `bottom`; `id` or `index` with `anchor`; `by`
points down, as the wheel). Its button is `Jump to latest`.

An AppKit view in the tree (`NativeView`, a web view or a PDF) is one element of type `NativeView`,
named by its host's `label`; its `value` says where the view was placed (`frame`, `clip`) or
`hidden`, and its `lag`. What is inside the view is not in the tree, and `capture` does not show it
(the view is AppKit's, over the Metal layer): drive and read it through the app's own commands.

## Edit, relaunch, measure

- **Hot reload**, the fastest loop: `launch` with `hotReload: true` (and `build: true`), and each
  saved Swift file or shader, the app's or the library's, is in the running session in 1–3 s, state
  outside the trees kept. `logs` with `search: "🔥"` shows `rebuilt the UI tree` or the compile
  error. A new stored property, `@State` or override needs `relaunch`. It needs InjectionNext in
  `/Applications` and the app's `-interposable` linker flag: `<MetalGraphics>/docs/HotReload.md`.
- **Edit loop.** After changing the app's code, `relaunch` its session: it rebuilds, saves the
  session's state, and comes back with the windows, layout, preferences and the app's own state
  (`state.save`/`state.restore` commands). A compile error comes back as `errors` and the old
  session keeps running.
- **Logs.** `logs` returns the app's output since the last call; `errors: true` keeps problems.
- **Performance.** `perf` with `duration: 1` should show `idle: true` and no frames drawn once
  settled; without `duration`, it reports the frames since the last call (mean, max, slow).
- **Menus and dialogs.** `act` `key` with `command` runs the menu item with that shortcut;
  `native` `menus`/`menu` lists and invokes menu items, `dialogs`/`dialog` answers open and save
  panels (the app needs `AutomationFileDialogs`). `menus` shows each item as it would look opened:
  dynamic items built, `enabled`/`checked`/title read from the app; `menu` refuses a disabled item
  (`menu_disabled`). The app's menu bar: `<MetalGraphics>/docs/AppShell.md`.

## Your app's own commands

Every action a user can take ships with a registered `command` on the UI's own path (one undo step
per edit), reachable controls by label, a line in the app's `docs/Automation.md`, a test through
the commands or `HeadlessApp`, and a smoke check (`ui-tests`). `command` without a name lists what
the app registered. How to register commands, state save and restore, file dialogs:
`<MetalGraphics>/docs/Automation.md` ▸ Integrate another application; a complete small client:
`<MetalGraphics>/Examples/ViewportClient`.

## The Agent app

The library's Agent app (`swift run Agent` in `<MetalGraphics>`) is a chat that drives running
apps over their agent link: your app serves one in debug builds when it calls
`AgentCommandApp.serve`. It runs Claude Code with the app's own tools (`ui_*`, `perf`,
`app_logs`, `app_commands`, `app_command`; the `graph_*` tools when `serve` is given the app's
graph providers, `graph:`), relaunches the app inside a turn, and undoes a turn.
Point it at your app once with its sidebar's "Add App Folder…" (or `agent.apps.add` with the
package folder): it then builds and starts the app there. Its agent reads your CLAUDE.md and these
skills, can read `<MetalGraphics>` but not change it, and refuses an app built against another
library version. `<MetalGraphics>/docs/AgentModule.md`.

## Failures

On a timeout or disconnect, inspect the session and its state before retrying a mutation: it may
have taken effect. Report partial batch completion as it is. In the summary, state live or
headless, the workflows checked, and anything not reachable.
