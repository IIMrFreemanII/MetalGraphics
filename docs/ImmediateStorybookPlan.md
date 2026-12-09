# Immediate Storybook plan

Status: built, I0 to I6 (see *As built* at the end). A second Storybook, written from the ground in immediate mode: `swift run
ImmediateStorybook`. It shows every design-system component through its `ImmediateUI`
counterpart (`ImmediateParityTests.counterparts`), with everything the retained Storybook has
(`docs/Storybook.md`): sidebar and search, toolbar, canvas, Controls, Actions, Light / Dark /
Both, backgrounds, widths, zoom, outline, Docs, Source, Inspector, Interactions, addon panels in a
dock that tear out into windows, kept state, keys, menus and the `storybook.*` MCP contract. The
retained Storybook stays as it is.

## Decisions

| | |
|---|---|
| Content | Every component of `DesignSystemWeb/meta.mjs` with an immediate counterpart; the parity test's exempt ones (the Renderer's chat, `CompletionList`, `StatusBar`) stay out. The retained Storybook's *Immediate* group has no place here: every story is immediate. |
| App | A new executable target `ImmediateStorybook` next to `Storybook`. |
| Catalog | Its own, written for immediate mode. A test holds its components, groups and story names to the retained catalog's. |
| Rules | The app keeps `ImmediateUI`'s: plain values in flat arrays, indices, no allocation in a steady frame (a budget test, release build), idle when nothing changes. |
| Goldens | Its own, light and dark, per component; plus a report of how far each is from the retained Storybook's golden for the same story (a report, never a failure). |
| Automation | The retained Storybook's `storybook.*` commands, same names, arguments and results, so `Tools/smoke.py`'s Storybook checks run on both apps. |

## What the library needs first (I0)

Four additions to `ImmediateUI`, public, tested, in the guide. Each is something the retained
library has and an immediate app can't do without.

1. **Theme scope**: `ui.colorScheme(_ appearance: Appearance, _ style: Style = .none) { }` and
   `ui.theme(_ theme: Theme, _ style:) { }`, the retained `.colorScheme` / `ThemeScopeElement`.
   A frame keeps a small table of scoped themes (index 0 is the window's; at most 8 per frame,
   a debug assertion past that); a node column `themeIndex: Int8`, inherited from the parent at
   `open`. The draw scan keeps a theme stack alongside its effect stack: entering a node whose
   index differs sets `graphics.theme`, leaving restores it, so roles, glass materials, icons
   and animated glyphs resolve in the scope. The index goes into the frame hash. The window
   theme changing still redraws; a scoped theme follows `ThemeStore.setThemes`. Text layout is
   unchanged (the type roles are the same in both themes; a debug assertion says so).
2. **Captured subtrees**: `ui.capture(_ id: ImText, _ style:) { }` records its body in a group
   whose node range is remembered for the next frame, and:
   - `ui.outline(captured:)`: the layout outline (the `debugOutline` strokes) over that range
     only, which the Storybook's Outline toggle uses for the story and nothing else.
   - `ui.snapshot(captured:into: inout NodeSnapshot)`: last frame's nodes under it copied into
     the caller's reused arrays (kind, depth, rect, role, label bytes as `(start, count)` into
     one byte array), with no allocation once warm. The Inspector shows this.
   - `ui.nodeCenter(captured:label:) -> float2?`: where a play step's click lands.
3. **No hit testing**: `Style.hitTesting(false)`: a subtree drawn but never hit, hovered or
   focused (the zoomed story, as the retained one).
4. **Read-only editor**: `ImmediateTextEditor.isEditable` (default true). Off, the editor
   selects, copies, scrolls, folds and finds, but typing, paste, cut, delete and undo do
   nothing. The Source panel and the Docs snippets use it with `SwiftStyler`.

Tests: a theme scope inside another, glass and icons in a dark scope in a light window,
side-by-side goldens; outline and snapshot of one capture among several; a hit-test-off button
ignores a click; read-only editor ignores every edit command and keeps selection and copy.
`ImmediateBudgetTests` gain a scoped-theme frame and a snapshot call at zero allocations.

## The app

### Files

```
Sources/ImmediateStorybook/
  ImmediateStorybookApp.swift   @main: headless (AutomationHost) or live, menus, dock windows
  Scenes.swift                  the AppScene ("Storybook (Immediate)", id "immediate-storybook")
  Model/
    Catalog.swift               ComponentRecord, ArgType, StoryRecord, PlayStep, the tables
    Args.swift                  ArgValue, StoryArgs (one story's values), text slots
    Store.swift                 StorybookState and the store (a Mutex) the frame and commands share
    Actions.swift               the Actions ring buffer
    Persistence.swift           UISceneStorage keys, stored args as JSON, on change only
  UI/
    Root.swift                  the frame: title bar toolbar, split view, dock of canvas + panels
    Sidebar.swift Toolbar.swift Canvas.swift
    Controls.swift ActionsPanel.swift SourcePanel.swift InspectorPanel.swift InteractionsPanel.swift
    DocsPage.swift
    Player.swift                play steps, one per frame, through WindowHandle.send
  Stories/
    Foundations.swift Controls.swift Pickers.swift Lists.swift Forms.swift Surfaces.swift
    Navigation.swift Docking.swift Window.swift Editor.swift
    Fixtures.swift              fixed dates, rows, a wallpaper image name
  Automation.swift              storybook.* commands, state.save/restore
  Commands.swift                the Story menu and its keys
  Resources/wallpaper.png
Tests/ImmediateStorybookTests/
```

Dependencies: `ImmediateUI`, `MetalGraphicsCore`, `MetalGraphicsAutomation` (for the host; the
app's own code never imports `MetalGraphicsLib`, and `DesignLintTests` cover the target).

### Data

The catalog is built once at launch into flat arrays of plain values, never edited:

```swift
struct ComponentRecord: BitwiseCopyable {
  var group: StoryGroup              // UInt8 enum, the retained groups minus Chat and Immediate
  var name, summary, source, web: ImText   // literals: point at the binary
  var args: Range32                  // into catalog.argTypes
  var stories: Range32               // into catalog.stories
  var render: Int32                  // into catalog.renderers
  var snippet: Int32                 // into catalog.snippets
}
struct ArgType: BitwiseCopyable { var name, summary: ImText; var control: ControlKind; var initial: ArgValue }
struct StoryRecord: BitwiseCopyable { var name: ImText; var layout: StoryLayout; var overrides: Range32; var play: Range32 }
enum ControlKind: BitwiseCopyable { case text, lines, bool, number(lo: Float, hi: Float, step: Float), options(Range32), date, color }
struct ArgValue: BitwiseCopyable { var kind: UInt8; var number: Double; var color: float4; var slot: Int32 }
  // bool and number in `number`, date as seconds since the reference date, option as an index,
  // text as a slot into StoryArgs.texts
enum PlayStep: BitwiseCopyable { case click(ImText), hover(ImText), expect(ImText), expectArg(Int32, ArgValue), expectAction(ImText) }
```

A component's renderer is a plain function stored once in `catalog.renderers`:
`(inout StoryArgs, StoryEnv, ImmediateContext) -> Void`; a snippet writer is
`(borrowing StoryArgs, inout SnippetText) -> Void`, writing into a reused byte buffer.
`StoryArgs` holds the shown story's `values: [ArgValue]` and `texts: [String]` (a text field
edits `&args.texts[slot]` in place). A story binds its controls straight to the args
(`ui.toggle(…, isOn: &args.bool(1))`), so a write-back needs no binding object: after the
story runs, the frame compares `values` with last frame's copy (a few dozen bytes) and logs a
changed arg to Actions as "isOn changed". `StoryEnv.action("tapped")` logs to the ring buffer
(200 fixed-size entries: a time, the name literal, the value formatted into 48 inline bytes).

`StorybookState` (selection, args, appearance, background, width, zoom, outline, mode, search,
expanded components as a bit set, play results, revision) lives in a `Mutex`, as the Demo's
immediate state does. The frame takes the lock once for its whole run; an automation command
takes it, changes the state, and wakes the window (`requestFrame` through the handle). Picking a
story or editing an arg in Controls moves `revision`; the story is recorded under
`ui.id(selection, revision)`, so a new revision starts its widgets with fresh state and the
pools evict the old (the retained rebuild, the immediate way).

### Window

As the retained Storybook (`docs/Storybook.md`, *The window*):

- **Title bar** (`setTitleBar`): Canvas / Docs, appearance, background, width, zoom, Outline,
  Reset, the story's name between them.
- **Sidebar** (`splitView` + `sidebar`): the groups as sections; a component row opens its stories
  (`disclosure`); the search field keeps what matches. Selection and expanded state survive story
  changes without the scroll jumping (the bug #65 fixed in the retained one gets a test here too).
- **Dock area** (`dockArea`, `DockStore`, `dockWindows`): the canvas over the addon panels, tabbed
  at the bottom, movable, splittable, torn out into windows; the layout kept in storage.
- **Canvas**: the story inside `ui.capture("story")`, laid out `.centered`, `.padded` or
  `.fullscreen`, at the chosen width, scaled by the zoom (`Style.scale` with
  `hitTesting(false)` when not 100 %), over the background (a theme role, or the wallpaper
  image for glass), in the window's theme, light, dark, or both side by side
  (`colorScheme`), with the outline over the capture when on.
- **Controls**: a `form` of the arg types: text and lines `textField`, bool `toggle`, number
  `slider` (and its value), options `picker` (segmented up to 4, menu past), date `datePicker`,
  colour `colorWell`.
- **Actions**: newest first, Clear.
- **Source**: the snippet in a read-only `textEditor` with `SwiftStyler`, rewritten only when the
  args change.
- **Inspector**: the capture's `NodeSnapshot` as an `outline` (kind, label, frame), refreshed when
  the story's frame hash changes.
- **Interactions**: the play steps with pass, running or why it failed, and Run. The player
  sends `.pointer`, `.mouseDown`, `.mouseUp` to the window's own handle at
  `nodeCenter(captured:label:)`, one step per frame, then checks the next frame.
- **Docs**: summary, source file, a props `table`, then every story in light and dark
  (`colorScheme`, each under its own `id`) with its snippet.

Keys and menus as the retained ones (⌥⌘↓ ⌥⌘↑, ⌘1 ⌘2, ⇧⌘L, ⌘= ⌘- ⌘0, ⌥⌘O, ⌥⌘R, ⌘K), through
the Story menu, which calls the same functions as the toolbar and the commands. Storage keys are
the retained ones with an `ImmediateStorybook.` prefix.

## Phases

Each phase is one PR, tested, merged before the next.

| Phase | What | Done when |
|---|---|---|
| **I0** | The library additions above | their tests, goldens and the budget test pass; guide updated |
| **I1** | The app shell: target, catalog types, store, sidebar and search, title-bar toolbar (Canvas only), canvas with the three layouts and widths, Controls, Actions, keys and menu, kept state, `storybook.*` commands and `state.save/restore`; two components (Button, Toggle) to prove it | E2E tests (select, search, edit a control, write-back, Actions, relaunch); `Tools/smoke.py` runs its Storybook checks on `ImmediateStorybook` too; live check through MCP; `perf` idle |
| **I2** | Appearance and canvas: Auto / Light / Dark / Both, backgrounds and the wallpaper, zoom, outline, Reset | goldens of Button in Both, zoomed and outlined; commands for each |
| **I3** | The catalog: every component's stories with the retained story names, group by group (Sonnet workers, one per group file) | the parity test (same components, groups and story names as the retained catalog); every story builds in light and dark; goldens per component; the comparison report |
| **I4** | Docs and Source | Docs shows every story light and dark; Source matches the snippet; `storybook.setMode` |
| **I5** | Dock panels, tear-out, Inspector, Interactions | panels move, split, tear out and dock back; layout kept; Inspector lists the story's nodes; every story's play function passes headlessly |
| **I6** | Wrap-up | a steady frame of the whole Storybook (canvas and every panel) allocates nothing in a release build; `docs/ImmediateStorybook.md`, CLAUDE.md, `docs/Automation.md`, the app-control skill; full tests, smoke, live check, `perf` idle |

## Tests

`Tests/ImmediateStorybookTests`, on `HeadlessApp` with the app's own scene:

- `SmokeTests`: every story records and lays out in light and dark.
- `E2ETests`: sidebar, search, scroll kept, controls, write-back, Actions, Source, Both, Docs,
  Inspector, dock tear-out, play functions, relaunch.
- `GoldenTests`: each component's first story, light and dark, cropped to the capture.
- `ParityTests`: the catalog has the retained catalog's components, groups and story names (read
  from the `Storybook` module, which the test target also depends on), every `source` file exists,
  every counterpart in `ImmediateParityTests.counterparts` is used by some story.
- `GoldenComparisonTests`: writes `docs/ImmediateStorybookComparison.md`, a table per component
  of the share of pixels differing from the retained golden past a tolerance. Never fails.
- `BudgetTests` (release): a steady frame allocates nothing; a story change allocates only what
  the new story's pools need.

## Cost

Woken only by input, a command, a story animating or a play step. A steady frame records the
chrome, the panels shown and the story; a hidden panel records nothing. The Inspector snapshot
and the Source text are rebuilt on change, never per frame. Measured in I6 and stated in the
guide.

## Risks

- **Two themes in one frame.** Text measured under one theme and drawn under the other is fine
  while the type roles match; a theme with other fonts would need the text cache keyed by theme.
  The assertion catches it.
- **Docs page size.** Every story twice is a few thousand nodes for the largest components; the
  Docs page scrolls inside a `scroll`, and a story out of view still records. If a page is slow,
  record a story's frame only when its rect from last frame is in view (`lastRect`).
- **State per story id.** A story recorded twice (Both, Docs) must not share widget state:
  each copy is under its own `id`. A popover or a window presentation opened in one copy belongs
  to that copy.
- **Play functions on real input.** A step and its check are a frame apart; a step that opens a
  window presentation needs the child window's frame too. The player waits up to 10 frames for
  an `expect` before failing.

## As built

- **I0** (#66): theme scopes, captures (`outline(captured:)`, `snapshot(captured:into:)`,
  `nodeCenter(captured:label:)`), `Style.hitTesting(false)` and the read-only editor, with their
  goldens and budget tests.
- **I1** (#67): the app shell: target, catalog types, the `Store` (a `Mutex`), sidebar and search,
  Canvas, Controls, Actions, keys and the Story menu, kept state, the `storybook.*` commands and
  `state.save/restore`; `Tools/smoke.py` runs its Storybook checks on this app too.
- **I2** (#69): Auto / Light / Dark / Both, backgrounds and the wallpaper, widths, zoom, outline,
  Reset, each with its command.
- **I3** (#75, #76): the catalog, a story file per group, registered in sidebar order; every
  design-system component's stories with the retained names; a golden per component.
- **I4** (#70): Docs and Source, `storybook.setMode`.
- **I5** (#74, #77): dock panels, tear-out into windows, the Inspector and Interactions with play
  functions (every story with steps passes headlessly); torn-out panels are non-modal.
- **I6**: `ParityTests` (components, groups, story names and order, arg names, source files,
  counterparts), `GoldenComparisonTests` and `docs/ImmediateStorybookComparison.md`,
  `BudgetTests` (release), and `docs/ImmediateStorybook.md`. The test target also depends on the
  retained `Storybook` module for the parity test; two executable modules link into one test
  bundle without trouble.

Departures from the plan: the parity test is also checked for arg names and group order, not
only components and story names; the budget test measures the window's update and layout
(`ImmediateContent.update` on the Storybook window, forced each frame) as `ImmediateBudgetTests`
do, since drawing allocates in Metal; `BudgetTests` carries its own copy of the allocation
counter because the test targets share no code. The budget test found and fixed two allocators in
the app: the renderer read from an array of closures (a reabstraction thunk per read; now
`Catalog.runners`) and the Controls panel's `title` closure kept in a `let`.

Closed after I6: rounded clips that clip images, first/last text baseline alignment and
`divider(thickness:)` (#79); `datePicker(today:)`, `animatedIcon(trigger: .click)`,
`colorWell(showsLabel:)`, `stepper(showsValue:id:)`, `contextMenu` keeping its anchor's click and
a per-panel dock tab style (#80). The stories use them.

Closed after that: Docs records only the stories near the view (`measured`,
`scrollViewport`, #82); the Chat group and the editor chrome (`CompletionList`, `StatusBar`) with
a rich-text node in the frame passes for `MarkdownText` and the markdown and diff parsers moved
to the core; nine of the twelve size mismatches (the stories and `findBar`, `sidebarLink` matched
to the retained layout).

Known gaps:

- `Form`, `Scrim` and `Toolbar` are still `size differs`: the retained fullscreen goldens take in
  the dock chrome around the canvas.
- A live-window `perf` check is run by hand; the headless idle and MCP checks are in
  `Tools/smoke.py`.
