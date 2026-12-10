# Immediate Storybook

`swift run ImmediateStorybook` is the design-system gallery of `docs/Storybook.md` written
entirely in immediate mode (`ImmediateUI`, `docs/ImmediateMode.md`): every component's stories,
the args they are drawn with, controls to edit them live, the callbacks they make, the Swift for
them, their node tree and play functions that drive them. It is an executable target
(`Sources/ImmediateStorybook`) whose stories and UI never import `MetalGraphicsLib` (only its app shell does: the menus,
and the agent link through `AgentCommandHost`, which the Agent app drives), tested headlessly
(`Tests/ImmediateStorybookTests`). The retained Storybook stays as it is; this one is held to
its catalog by a parity test and compared with it by a report.

## The window

One window, "Storybook (Immediate)", translucent chrome, kept in `UISceneStorage`.

- **Sidebar**: the components by the design system's groups (Foundations, Animation, Controls, Pickers,
  Lists, Forms, Surfaces, Navigation, Docking, Window, Editor, Chat, Charts) under a "Storybook"
  title, laid out as the retained one: a component's row, led by a chevron that turns down while it
  is open, opens and closes its stories, indented under it; the search field (`Search Stories`, with
  a magnifier) keeps what matches. Opening a component keeps the list's scroll position, and
  animates as the retained one does (0.18 s ease out, the theme's `motion.interaction`): its
  stories sit in a clipped block whose height and opacity follow `ui.animated`, so they fade and
  the rows below slide. The search, which opens everything it finds, is instant.
- **Toolbar**, in the title bar's row, the story's name between its items:
  - Canvas or Docs (`Mode`).
  - Appearance: Auto (the window's), Light, Dark, or Both, light and dark side by side, each a
    `ui.colorScheme` scope over the same args.
  - Background: content, grouped, window, card, or a wallpaper for glass to blur.
  - Width: fit, or 320, 480, 600, 800, 1024.
  - Zoom, 50 to 200 %. Zoomed, the story is drawn scaled with `.hitTesting(false)`: it takes no
    input.
  - Outline: a hairline round every node of the story (`ui.outline(captured:)`), not the chrome.
  - Reset: the story's own args again.
- **Dock area**: the canvas over the addon panels, tabbed at the bottom, a `DockArea` with a
  `DockStore`. Panels move, split, float and tear out into windows of their own (`DockWindows`);
  the layout is kept in storage, written on change only. The Canvas tab has no × and is never
    closed (`DockTabInfo(closable: false)`); a stored layout without it opens as the default. A closed
    addon panel stays closed until the Story menu's **Panels** submenu (Controls, Actions, Source,
    Inspector, Interactions, then Reset Layout) or `storybook.showPanel` puts it back as a tab of the
    addon group (a group along the bottom when that is gone) and shows it.
  - **Controls**: a `form` made from the component's arg types: text and list fields, a toggle, a
    slider, a picker (segments up to four options, a menu past), a date picker, a colour well. An
    edit starts the story afresh (a new `revision`, so its widgets begin with fresh state).
  - **Actions**: what the story's callbacks and written-back args reported, newest first, up to
    200; Clear.
  - **Source**: the Swift for the story with its args, in a read-only `textEditor` styled by
    `SwiftStyler`, rewritten only when the args change.
  - **Inspector**: the capture's nodes (kind, label, frame) as an outline, refreshed when the
    story's frame changes; a click on a row outlines that node on the canvas.
  - **Interactions**: the story's play function, each step pass, running or the reason it failed,
    and Run.
- **Docs**: the component's summary, its file, a props table, then every story in light and dark,
  each copy under its own `id`, with its Swift. Only the stories within a screen of the view are
  recorded; the others are placeholders of their last height (`measured`, `scrollViewport`).

The story, the canvas settings, each story's edited args and the dock layout are kept in the
window's storage (keys prefixed `ImmediateStorybook.`), so a relaunch opens where it was.

### Keys

The Story menu calls the same functions as the toolbar and the commands; its Panels submenu is `showPanel` and `resetLayout`.

| Keys | |
|---|---|
| ⌥⌘↓ ⌥⌘↑ | Next and previous story |
| ⌘1 ⌘2 | Canvas, Docs |
| ⇧⌘L | Next appearance |
| ⌘= ⌘- ⌘0 | Zoom in, out, actual size |
| ⌥⌘O | Outline |
| ⌥⌘R | Reset args |
| ⌘K | Clear actions |

## Writing a story

A component is one `builder.component(...)` call in its group's file under
`Sources/ImmediateStorybook/Stories` (`ControlStories.swift`, `PickerStories.swift`, ...); the
group files are registered in sidebar order in `Catalog.shared`. Everything is a plain value in a
flat array, built once: an `ArgSpec` per prop, a `StorySpec` per state, a `render` function and a
`snippet` function. Arg names are indices into a small enum of constants, so a frame reads
`args[bool: isOn]` with no lookup and no allocation.

```swift
enum ToggleStory {
  static let label = 0, isOn = 1, disabled = 2

  static let args: [ArgSpec] = [
    .text("label", "Show line numbers", "Its label."),
    .bool("isOn", true, "On or off: a binding."),
    .bool("disabled", false, "Greyed, and it takes no clicks."),
  ]

  static let stories: [StorySpec] = [
    StorySpec("On", play: [.click("Show line numbers"), .expectArg("isOn", .bool(false)), .expectAction("isOn changed")]),
    StorySpec("Off", [("isOn", .bool(false))]),
    StorySpec("Disabled", [("disabled", .bool(true))], play: [.click("Show line numbers"), .expectArg("isOn", .bool(true))]),
  ]

  static func render(_ args: inout StoryArgs, _ env: StoryEnv, _ ui: ImmediateContext) {
    var on = args[bool: isOn]
    if ui.toggle(ImText(args[text: label]), isOn: &on, .frame(width: 300).disabled(args[bool: disabled])) {
      args[bool: isOn] = on
    }
  }

  static func snippet(_ args: borrowing StoryArgs, _ out: inout [UInt8]) {
    out.write("ui.toggle(\(swiftString(args[text: label])), isOn: &isOn)")
  }
}

// in ControlStories.register
builder.component(
  .controls, "Toggle", summary: "A switch with a label; a click anywhere on the row flips it.",
  source: "Sources/ImmediateUI/Widgets/Controls.swift",
  args: ToggleStory.args, stories: ToggleStory.stories, render: ToggleStory.render, snippet: ToggleStory.snippet)
```

- **Args** name each prop with its control (text, lines, bool, number with range and step,
  options, date, colour), its default and what it does: Controls and the Docs table are made from
  them. A text arg's string lives in `StoryArgs.texts`; the rest are `ArgValue`s.
- **Stories** name a state: the args they override, how they sit on the canvas (`.centered`,
  `.padded`, `.fullscreen`), and optionally a play function. The first story of a component is
  the one its golden shows.
- **`render`** runs every frame the story is shown, in the canvas's capture. A control binds to
  the args directly; write back only when the widget reports a change, so a steady frame touches
  nothing. A change the story writes back is logged to Actions ("isOn changed") and shown in
  Controls without restarting the story. `env.action("tapped")` logs a callback.
- **`snippet`** writes the Swift the story stands for into a reused byte buffer, for Source and
  Docs.
- The `source` file must exist, and the component, its group and its story names must be the
  retained Storybook's: `ParityTests` fail otherwise. Stories draw with fixed values
  (`Fixtures.swift`: dates, rows, the wallpaper) so goldens never follow the clock.

### Play functions

`.click(label)` and `.hover(label)` send the window's own pointer events (`.pointer`,
`.mouseDown`, `.mouseUp`, through the window's handle) to the middle of the node with that label
inside the story's capture (`ui.nodeCenter(captured:label:)`). `.expect(text)`,
`.expectArg(name, value)` and `.expectAction(name)` check what the story shows, wrote back and
reported. One step per frame, then its check the next frame; an `expect` waits up to ten frames.
A failure ends the run and Interactions shows why. A zoomed story takes no input, so its play
function fails with that reason.

## The Animation group

`Sources/ImmediateStorybook/Stories/AnimationStories.swift`: the retained group's five components,
stories and args (`docs/Storybook.md` ▸ The Animation group), on `ImmediateUI`'s animation API
(`docs/ImmediateMode.md`, the Animation and Effects rows). `Curves` plots the curve as a `ui.chart`
line (`UIAnimation.sample` at 60 points, a spring until it arrives, at most 2 s) with a rule at the
current time while it plays, over a track and dot driven by `ui.play`; `Transitions` is a card under
`ui.transition` with the row below in a `ui.slidingStack`; `StateChanges` is `ui.animated(_:to:animation:)`
(hover scope, size and opacity, restyled text, its size from whole-point fonts and its colour mixed
from two theme roles) and a list of rows under `slidingStack` and `transition(.opacity)`; `Keyframes`
is `ui.keyframes` (shake, pop, pulse) and `animatedIcon`; `AnimationStress` is `count` dots in rows,
offset by 32 phases of one sampled curve, and a `glass(.popover)` card of frame time and FPS over the
last 30 frame intervals, written as interpolated `ImText`, so a running frame allocates nothing.

- **Replay.** The `Replay` button logs `replayed` and bumps the app's `ReplayCounter` (`StoryEnv.replays`,
  kept in the state as `replays`); `storybook.replay` does the same. A story keeps its own clock in an
  `AnimationState` (one per component) that sees the counter move, and turns it, and each lap of
  `running`, into a `trigger` for `play` and `keyframes`, or a change of its scene. The state starts
  afresh with the canvas's `revision` and with a new app.
- **At rest nothing asks for a frame**: the window idles and the goldens hold. `running` loops a
  curve with `.repeatForever(autoreverses:)` and the others play again as each play ends. The stress
  story starts `running` and moves its dots for `frames` frames (240), then holds still with its last
  statistics; Replay runs it again.
- What depends on the curve args (the `UIAnimation`, the plotted points, the chart's config) is a
  `CurveModel`, made when they change and kept by their values (a few at once, for the Docs page);
  the value keyframes are rebuilt when `duration` changes. A frame only looks them up.
- `transition` takes the four eased curves and a duration: Transitions and the StateChanges list ease a
  spring or keyframed `curve` over the time it takes to settle. Their slides use the real `UIAnimation`.
- `AnimationStoryTests` (every story records, lays out and idles at rest; Replay and `storybook.replay`;
  Hide, then Show; List append and remove with a row drawn away from its laid-out place for a frame,
  then settled; `running` keeps frames coming; goldens) and, in release, the stress story in
  `BudgetTests`.

## Automation

The retained Storybook's `storybook.*` commands, with the same names, arguments, errors and
`storybook.inspect` result, so its smoke suite (`ImmediateStorybookSmoke`, `swift run Smoke --app ImmediateStorybook`) runs the same checks
(`Sources/ImmediateStorybook/Automation.swift`; the list and every label in `docs/Automation.md`):

`storybook.inspect` (with `replays`), `select` (`story`), `setMode` (`canvas`, `docs`), `setAppearance` (`auto`,
`light`, `dark`, `both`), `setBackground` (`content`, `grouped`, `window`, `card`, `wallpaper`),
`setWidth` (`fit`, `320` ... `1024`), `zoom` (`to`: `actual`, `in`, `out`), `setArg` (`name`,
`value`), `play` (runs the play function, stepping the app until it ends; at most 5 s live),
`showPanel` (`canvas`, `controls`, `actions`, `source`, `inspector`, `interactions`),
`resetLayout`, `next`, `previous`, `cycleAppearance`, `toggleOutline`, `resetArgs`,
`clearActions`, `replay` (plays the shown Animation story again; answers `{"replays": n}`, or fails with `not_replayable` outside the group), and `state.save` / `state.restore`. Each runs the function the Story menu item or
the panel runs, then answers `storybook.inspect`.

## Tests

`Tests/ImmediateStorybookTests`, on `HeadlessApp` with the app's own scene (`StorybookTestCase`):

- `StorybookE2ETests`: the sidebar and its open and close animation, search, scroll kept, controls, write-back, Actions, relaunch.
- `CanvasSettingsTests`: Both, zoom, outline, width, backgrounds, wallpaper; their commands and
  labels; kept over a relaunch.
- `DocsSourceTests`: the Source panel (read-only, follows the args) and the Docs page.
- `DockPanelsTests`: the default dock, tabs, layout kept, tear-out and dock back, the Inspector,
  every story's play function, the Interactions panel.
- `StorybookAutomationTests`: every command does what its menu item does; errors; save and restore.
- The group tests (`FoundationStoryTests`, `ControlStoryTests`, `SurfaceStoryTests`,
  `ChromeStoryTests`, and for the Chat group and the editor chrome `ChatBasicsStoryTests`,
  `ChatCardStoryTests`, `ChatTextStoryTests`, and for the Charts group `ChartStoryTests`, which also
  drives the `chart.*` commands): every story draws in light and dark, and each component's first story has a
  golden in both looks under `__Snapshots__/<Group>StoryTests/`. Re-record with
  `RECORD_SNAPSHOTS=1 swift test --filter ImmediateStorybookTests` and look at each diff.
- `AnimationStoryTests` for the Animation group (above).
- `ParityTests`: the catalog has the retained catalog's components (every group bar
  Immediate, with no exemptions), in the same groups and order, with the same
  story names in the same order and the same arg names; every `source` file exists; every story
  overrides only its component's args; every component `ImmediateParityTests.counterparts` names
  has a story where the retained Storybook has one. The test target depends on the retained
  `Storybook` module for this.
- `GoldenComparisonTests`: compares each component's immediate golden with the retained one (the
  content box of each, scaled to the other, the share of pixels differing by more than 32 in a
  channel) and prints a summary; it never fails on the numbers.
  `WRITE_COMPARISON=1 swift test --filter GoldenComparisonTests` rewrites
  `docs/ImmediateStorybookComparison.md`.
- `BudgetTests` (release only): see *Costs*.

```
swift test --filter "ImmediateStorybookTests|DesignLintTests"
swift test -c release -Xswiftc -enable-testing --filter "ImmediateStorybookTests.BudgetTests|ImmediateBudgetTests"
```

## Costs

Woken only by input, a command, a story animating or a play step; with nothing changing the
window goes idle. A frame records the chrome, the panels shown (a hidden panel records nothing)
and the story. The Inspector's snapshot and the Source text are rebuilt on change, never per
frame; a story is restarted (not rebuilt) on a new `revision`.

`BudgetTests` hold the whole app to `ImmediateUI`'s rule in a release build: after settling and a
few frames, 10 frames of the window's update and layout (the frame closure with everything it
records; drawing is `Graphics2D`'s) allocate nothing for seven stories (Button/Styles,
Toggle/On, Table/People, CodeEditor/Swift, DockArea/Workspace, Glass/Popover,
CalendarView/October, and from the Chat group and the editor chrome ChatMessage/Assistant,
MarkdownText/Reply, DiffView/Default, CompletionList/Candidates, ToolCallCard/Expanded and
ChatComposer/Running), each in Auto and Both, with every addon panel shown in turn, and for the
Docs page of Toggle.

Two allocators the budget test found, both Swift, not the library: a story's renderer read out of
an `[StoryRender]` (an array of closures hands them out through a reabstraction thunk that
allocates, per story drawn per frame; `catalog.runners[i].run` reads it from a struct field
instead), and a closure kept in a `let` before it is passed (`title:` of the Controls panel's
`picker`; write it at the call). A story change frees slots the pools and the text cache then
sweep (every 60 frames, text after 120): the test warms 200 frames so that amortised cost is not
counted. `BUDGET_TRACE=1` prints the call stacks of the first allocations of an offender.

## Known gaps

- The editor stories have no LSP: `CompletionList` and `StatusBar` are drawn from their args, as
  the retained stories draw them, not fed by a language server.
- The retained Storybook's *Immediate* group has no place here: every story is immediate.
- `Form`, `Scrim` and `Toolbar` are not comparable with the retained goldens by size (`size
  differs` in `docs/ImmediateStorybookComparison.md`): the retained golden of a fullscreen story is
  cropped with a margin that takes in the dock chrome around the canvas, so its content box is the
  whole image; the immediate golden is the bare canvas. `DockRail` compares in light only: the
  retained dark golden's content box is narrower than its light one. The report is for looking
  at, not a gate.
- Idle cost and the MCP commands are checked headless by `swift run Smoke` and in memory by `ImmediateStorybookTests.SmokeTests` (every app must go idle
  alone); a check of the live window (`perf` on real frames) is still run by hand through
  `Tools/mcp_client.py` after a change.
