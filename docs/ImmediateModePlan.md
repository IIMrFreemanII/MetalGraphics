# Plan: an immediate-mode UI, beside the retained one

Status: planned, nothing built. Each phase lands as its own PR.

## Goal

A second way to build UI on the same renderer: **immediate mode**, where the app's UI code runs
every frame and describes what is on screen now, with no element tree to keep in sync. It is
meant for UI that changes every frame anyway (a game HUD, a live inspector, a profiler graph,
a scrubbed timeline), where diffing and invalidating a retained tree is pure overhead.

It is a separate implementation so the two can be measured against each other. The benchmark
suite that compares retained MetalGraphics with SwiftUI (`docs/Benchmarking.md`) gains a third
app, and the same nine scenarios say where each model wins.

```swift
ImmediateWindow(id: "hud", mode: .continuous) { ui in
  ui.vstack(spacing: 8) {
    ui.text("Frame \(stats.frame)", style: .headline)
    if ui.button("Reset") { stats.reset() }
    ui.slider("Exposure", &camera.exposure, in: 0...4)
    ui.list(id: "rows", count: rows.count, rowHeight: 22) { i in
      ui.listRow(rows[i].title, detail: rows[i].detail)
    }
  }
}
```

## Decisions

These were settled before the plan was written:

| Question | Decision |
|---|---|
| Placement | A new target, `ImmediateUI`. The old prototype in `Sources/MetalGraphicsLib/IMViews` (unused) is deleted. |
| Dependencies | **Split a core target first.** Rendering, theme, input, text and window hosting move out of `MetalGraphicsLib` into `MetalGraphicsCore`, and both UIs build on it. Neither UI target imports the other. |
| Hosting | Both: a window or scene whose whole content is immediate, and a retained element that embeds an immediate region. |
| Scope | Broad parity with the retained library's design-system components (the list in `DesignSystemWeb/meta.mjs`), apart from the chat components (see *Not in scope*). |
| API | Plain calls on a `ui` context: `if ui.button("Save") { … }`, `ui.slider("Volume", &volume)`, nesting through non-escaping closures. No result builders, no per-widget objects. |
| Layout | Two passes, deferred: the frame records a flat list of nodes, then measures them and places them, then draws. Stacks, flexible frames and alignment come out right in the same frame. |
| Redraw | The UI code runs every frame it is woken. `Graphics2D`'s partial rendering still skips GPU work for regions whose draw calls did not change (content hash), and an on-demand window sleeps when nothing is happening. |
| Heavy widgets | Share the UI-free models with the retained library: `TextDocument` and the text model, the `DockLayout` tree, `Theme`, the animation curves. Only the views are new, so the benchmark compares UI layers and not two different editors. |
| Automation and tests | Full, from the first phase: MCP inspection and tapping by label, headless runs and goldens, Storybook stories, `Tools/smoke.py`. |
| Benchmark | A third bench app, `BenchImmediate`, for s1–s9, reported next to retained and SwiftUI. |

## Not in scope

- The chat components (`ChatMessage`, `ThinkingBlock`, `ToolCallCard`, `ChatComposer`…). They
  are the Renderer's and gain nothing from immediate mode. `ParityTests` lists them as exempt.
- `@Component` and ReactiveUI. Immediate code reads plain Swift values; there is nothing to observe.
- Porting Demo, Editor or Renderer screens to immediate mode. The Demo gains one tab that
  shows an embedded region (P5), and that is all.
- Accessibility (VoiceOver). The retained library does not offer it yet either.

## Architecture

### Targets after the split

```
MetalGraphicsCore      math, Graphics2D + shaders, SDF text (SDFFont, TextLayout, LineLayout),
                       images, SVG, Theme (tokens, ThemeStore), Input, KeyCodes, Time,
                       WindowThread, ViewRenderer/RootViewRenderer, RetainedLayerView (the host
                       NSView, renamed MetalWindowView), PresentedWindows, HotReload, FrameProfiler,
                       AutomationFrameStats, Pasteboard, TextInput snapshots, the UI-free models:
                       TextDocument and the rest of TextEditor/Model, the stylers, DockLayout's
                       tree, animation curves and springs, SparseSet
   ▲            ▲
   │            │
MetalGraphicsLib   ImmediateUI        (neither imports the other)
(retained)         (new)
   ▲            ▲
   └─────┬──────┘
   ImmediateBridge    the retained element that embeds an immediate region (P5)
```

`MetalGraphicsLib` re-exports the core (`@_exported import MetalGraphicsCore` in
`Exports.swift`), so Demo, Editor, Storybook, Renderer and the tests keep compiling without
edits. The `MetalShaders` plugin moves to the core target, so `Bundle.module` for the
`.metallib` becomes the core's; apps' own resource bundles do not change.

### The seam: `WindowContent`

Today the window host knows the retained tree directly: `ViewRenderer.uiContext`,
`RootViewRenderer`'s `makeRoot: (WindowScene) -> UIElement`, `ThemeObserver`'s
`themeDidChange(_:_ context: UIContext)`, `RetainedLayerView` asking `DockWindows`, and the
automation inspector walking `UIElement`s. All of these go through one protocol in the core:

```swift
/// What a window draws. The host owns the thread, display link, Input and Graphics2D;
/// the content runs one frame when asked.
public protocol WindowContent: AnyObject {
  /// One frame: read `input`, lay out, draw into `graphics`. Runs on the window's thread.
  func frame(_ frame: inout FrameContext) -> FrameOutcome   // needsNextFrame, cursor, text input snapshot
  func themeDidChange(_ theme: Theme)
  func resize(to size: float2, scale: Float)
  /// A snapshot of what automation can see: id, label, role, rect, value, enabled, selected.
  func automationSnapshot() -> AutomationTree
  /// Automation acting by node id (tap, type, scroll, set value), through the content's own input path.
  func automationPerform(_ action: AutomationAction, on node: AutomationNodeID) -> Bool
}
```

`UIContext` becomes the retained conformance. `ImmediateContext` is the new one. The inspector
in `MetalGraphicsAutomation` reads `AutomationTree` instead of walking `UIElement`, and
`HeadlessWindow`/`HeadlessApp` run any `WindowContent`. Retained-only automation details
(`nearestAncestor`, hit geometry) stay as the retained conformance's own code.

### Immediate frame lifecycle

All of it runs on the window's thread, inside the host's frame:

1. **Begin.** Swap the node buffers (this frame's become last frame's). Read `Input`.
2. **Record.** Run the app's closure. Each call appends a node (a struct) to flat arrays and
   returns at once. Interactive widgets decide their result here (see *Interaction*).
3. **Measure.** A post-order pass over the nodes gives each its size, using the proposed-size
   rules the retained layout uses (fixed, flexible, min/max, ideal, spacers taking leftover space).
4. **Place.** A pre-order pass gives each node its rect.
5. **Draw.** Walk the nodes in paint order (overlay layers last) and call `Graphics2D`:
   `draw(roundedRect:)`, `draw(textLayout:)`, the glass pass, `setClip`. The content hash and
   damage regions come for free from `Graphics2D`.
6. **End.** Drop per-ID state nobody touched for N frames. Publish the text input snapshot,
   and report `needsNextFrame` if an animation, caret or `.continuous` mode wants another frame.

### Identity and state

- A widget's id is a hash of the id stack and its key: its label by default, or an explicit
  `id:` value. Loops wrap rows in `ui.id(row.id) { … }`. A debug check reports two widgets
  with the same id in one frame, with both call sites.
- State the widget owns (scroll offset, text field editing state, open/closed, hover and press
  animation progress, column widths) lives in a per-ID table (`SparseSet`-backed), marked
  with the frame that last touched it.
- State the app owns stays in the app: `ui.slider("Volume", &volume)` writes through `inout`.
  There are no bindings and no observation.

### Interaction

With deferred layout, a widget's rect is unknown while its call runs. The widget hit-tests
against **its rect from last frame**, which is the frame the user actually saw and clicked.
So `ui.button` returns `true` on the frame after the click event arrives, against the right
geometry. A click that changes the layout shows on the next frame. The host requests that
frame at once, so the delay is one display refresh. No second "settle" pass in the same frame
by default; P2 measures whether one is worth it.

Top layers (popovers, menus, sheets, tooltips) get pointer input before what lies under them,
judged from last frame's layer rects. Focus is an id in the context. Tab order is record order.
Keyboard input goes to the focused id, and shortcuts are checked before widgets.

### Text

Shaping text is what immediate mode pays for most, because the UI re-describes every label on
every frame. Laid-out text is cached across frames, keyed by (string hash, font, size, wrap
width), with the same frame-stamp eviction. A label that did not change costs one hash and a
dictionary hit. String storage for the frame is an arena reset in Begin. Text fields and the
multi-line editor use `TextDocument`/`EditorState` from the core and publish
`TextInputSnapshot` like the retained `TextEditor`, so input methods work across threads the
same way (`docs/TextEditor.md`).

### Scrolling and long lists

`ui.scroll(id:) { … }` keeps its offset and last content size in per-ID state.
`ui.list(id:count:rowHeight:) { i in … }` calls the row closure only for rows inside the
viewport (plus overscan), so a 100 000-row list records about 40 rows. Variable row heights
use estimated heights corrected by measured ones, cached by row id. `ui.grid` and
`ui.lazyGrid` do the same in two dimensions.

### Animation

`ui.animated(id, to: target, curve)` returns the current value and keeps the window awake until
it settles, using the core's curves and springs. Hover and press transitions of the built-in
widgets go through it, so idle windows really sleep.

### Modes and idling

- `.onDemand` (default): a frame runs on input, on `ui.wake()`/`WindowHandle.post`, while an
  animation runs, and on resize or theme change. Otherwise the window sleeps, as retained windows do.
- `.continuous`: a frame on every display refresh, for content driven by outside state that
  changes every frame (a simulation, a game). This is the case immediate mode exists for.

### Embedding (`ImmediateBridge`)

`ImmediateRegion(id:mode:) { ui in … }` is a retained element. It lays out like a flexible
frame. When it renders, it runs an immediate frame clipped to its rect with its own
`ImmediateContext`. Pointer events that retained hit-testing gives it are forwarded in local
coordinates. Keys go to it while it holds retained focus. In `.continuous` it asks for a
render every frame, so only its region is damaged and the retained tree around it stays idle.
Its automation nodes join the retained snapshot under the region's node.

### Design system

Same `Theme`, same roles, same JetBrains Mono, same radii. Component metrics (row height,
control sizes, paddings) move out of the retained components into named constants in the core
(`ComponentMetrics`), so both implementations read the same numbers. `DesignLintTests` cover
`ImmediateUI` too. Every widget matches its design-canvas board, light and dark.

## Widget catalogue (broad parity)

Grouped by the phase that builds them. Names follow the retained components and the web design
system, so a story can show both side by side.

| Group | Widgets |
|---|---|
| W1 primitives and layout | `vstack`, `hstack`, `zstack`, `spacer`, `padding`, `frame` (fixed, flexible, min/max), `background`, `border`, `overlay`, `rect`, `circle`, `text`, `image`, `icon` (ThemeIcon, AnimatedIcon), `divider`, `glass(role)`, `clip`, `opacity`, `offset` |
| W2 scroll and lists | `scroll`, `list` (lazy), `grid`, `lazyGrid`, `listRow`, `kindBadge`, scroll indicator, `scrollTo` |
| W3 controls | `button` (all styles), `toggle`, `toggleChip`, `slider`, `stepper`, `picker` (menu and segmented), `textField` (single line), `progress`, `disclosure`, `labeledContent`, `form`, `section`, `formRow`, `colorPicker`, `datePicker` |
| W4 overlays | `tooltip` / `.help`, `popover`, `menu`, `contextMenu`, `sheet`, `alert`, `scrim`, `findBar` |
| W5 heavy | `table` (columns, sort, resize, selection), `outline` (tree), `textEditor` (multi-line, over `TextDocument`, visible lines only, `SwiftStyler`), `dockArea` / `dockTabBar` over `DockLayout` (split, tab, float, drag out to a window), `sidebar`, `navigationBar`, drag and drop within a window |

## Automation and tests

Every phase ships with these, as `CLAUDE.md` requires:

- **Visible to MCP.** Each recorded widget with a label (or a `.help`, or a field's prompt) is a
  node in `automationSnapshot()`, built only when automation asks, from last frame's buffers.
  `act`/`tap` by label synthesize pointer and key events through `Input`, the same path a user
  takes. Immediate apps register `command` operations like the others.
- **Headless.** `ImmediateHarness` (the `UIHarness` counterpart) runs a closure with synthetic
  input, a fake clock and offscreen Metal, and compares golden PNGs. `HeadlessApp` runs
  immediate scenes and windows.
- **Parity tests.** `ImmediateLayoutParityTests` build the same screen in both UIs and require
  the same rects to within 0.5 pt. The comparison is only fair if both lay out alike. An
  immediate `ParityTests` entry fails when a `meta.mjs` component (apart from the exempt chat
  ones) has no immediate widget.
- **Storybook.** An "Immediate" group with a story per widget, and a canvas mode that shows the
  retained and immediate versions side by side. `ComponentGoldenTests` keep goldens of both.
- **Steady-state budget tests.** After warm-up, a frame of each bench screen allocates nothing
  (allocation count around `frame`), and the text cache hit rate stays above 99 %.
- **Smoke and docs.** A check per phase in `Tools/smoke.py`, lines in `docs/Automation.md` and
  the app-control skill, and a `docs/ImmediateMode.md` user guide (written in P1, grown each phase).

## Benchmark

`Benchmarks/BenchImmediate` builds the same nine screens from `BenchKit` (`BenchSpec`,
`BenchData`, `EditScript`), with no numbers of its own, and reports through the same
`BenchRun` and `AutomationFrameStats.frameSink`. `Tools/bench/run.py` learns a third app,
`immediate`. `compare.py` writes three columns, and `--check` keeps baselines for it in
`Benchmarks/baselines/`.

Variants:

- `immediate` (default): `.onDemand`, partial rendering on.
- `immediate/continuous`: runs the frame every refresh, even in s1, to show the textbook cost.
- `immediate/full`: partial rendering off, as retained's `full`.

`FrameProfiler` gains immediate phases (record, measure, place, draw, encode), so the report can
say *where* a frame's time goes in each model.

What we expect, to be confirmed or refuted by the runs:

| Scenario | Expectation |
|---|---|
| s1 static | Equal while idle (`.onDemand` sleeps). `continuous` pays a full record + layout per frame for nothing: the honest worst case. |
| s2 redraw | Retained should win: it re-renders only the dot and bar, while immediate re-records the whole tree. Partial rendering keeps the GPU cost equal, so the gap is CPU. |
| s3 animations | Immediate should win or tie: every square changes every frame, so retained's invalidation bookkeeping buys nothing. |
| s4 scroll | Close. Both virtualize. Immediate skips moving elements in and out of a tree. |
| s5 edits | Immediate should win: no keyed diff, the array is just read again. |
| s6 fanout | Immediate should win clearly: no observers, every cell reads the value when it is drawn. |
| s7 resize | Close. Both lay out everything again. Text cache keys include wrap width, so wrapping hints miss the cache while resizing. |
| s8 windows | As s2, per window. Both run one thread per window. |
| s9 glass | Equal on the GPU (same glass pass). Small CPU difference. |

## Phases

Each phase is its own PR, with its tests, docs and smoke check, and passes
`python3 Tools/bench/run.py --check` for the retained app where it touches shared code.

**P0. Core split, no behaviour change.**
Move the core files into `Sources/MetalGraphicsCore` and the shaders plugin with them. Add
`WindowContent`, make `UIContext` conform, and move `ViewRenderer`, `RootViewRenderer`, the
host view, Headless and the automation inspector onto it. Pull `ComponentMetrics` out of the
retained components. Re-export the core from `MetalGraphicsLib`. Check hot reload
(InjectionNext, shader and macro reload) across the new target. Delete `IMViews`. Done when the
whole test suite, the goldens, `smoke.py` and the retained `--check` are unchanged, and
`build-structure`'s dependency graph shows the core importing nothing from the retained tree.
This is the largest and riskiest step. It may land as two PRs: first the files move, then the
protocol.

**P1. ImmediateUI skeleton with W1.**
`ImmediateContext`, `ImmediateWindow`/scene, both modes, ids and per-ID state, the node
buffers, measure and place, draw, the text cache, `ImmediateHarness` with goldens, the
automation snapshot and actions, the W1 widgets, `ImmediateLayoutParityTests` for W1, and
`docs/ImmediateMode.md`.

**P2. Bench app and first comparison.**
W2 (scroll, lazy list, grid), `glass`, `animated`, then `BenchImmediate` for s1–s9, the
`run.py`/`compare.py` changes, baselines, and a first three-way `docs/Benchmarks.md`. This
comes before the broad catalogue on purpose: if the numbers show immediate mode is not worth
it for some case, that shapes everything after it.

**P3. Controls (W3) and the Storybook group.**
Focus, keyboard navigation, the single-line text field with input methods, the side-by-side
canvas, goldens for each control.

**P4. Overlays (W4).**
Top layers, input priority, menus and popovers as child windows where the retained ones are
(`PresentedWindows`), sheets and alerts.

**P5. Embedding.**
`ImmediateBridge`, `ImmediateRegion`, input and focus forwarding, automation nodes nested in
the retained snapshot. A Demo tab: a live frame-time graph and inspector as an immediate region
inside a retained screen.

**P6. Heavy widgets (W5).**
Table, outline, the multi-line text editor over `TextDocument`, docking over `DockLayout`
including dragging a panel out to its own immediate window, sidebar, navigation bar, drag and drop.

**P7. Wrap-up.**
The full bench matrix in three columns, `docs/Benchmarks.md` with conclusions (where to use
which), the immediate parity test switched to failing, and `CLAUDE.md` and the skills
(`performance`, `design-system`, `ui-tests`, `app-control`) updated to cover `ImmediateUI`.

## Per-frame cost (the performance skill, section 8)

- **Runs per frame.** In an immediate window, all of record + measure + place + draw on every
  frame it is woken. That is the model. In steady state it allocates nothing: node arrays keep
  their capacity, strings live in a per-frame arena, closures are non-escaping, and text layouts
  come from the cache.
- **Invalidation.** None. Nothing is invalidated, everything is re-described. Partial rendering
  limits GPU work to regions whose draw calls changed.
- **Idle.** `.onDemand` windows and regions sleep like retained ones. `.continuous` never
  sleeps, by choice.
- **Scaling.** Linear in *recorded* nodes per frame, which is why lazy lists and grids record
  only what is visible. Window size affects only the GPU and the virtualized row count.
- **Trade-off.** Simpler app code and no bookkeeping, against re-doing work for content that
  did not change. The benchmark exists to put a number on that.

## Risks

- **The core split** touches every target and hot reload. Mitigation: a mechanical first PR,
  the full test and bench check, nothing else in it.
- **Layout drift** between the two solvers would make the comparison meaningless. Mitigation:
  the parity tests, and shared metrics.
- **Id collisions** in loops and repeated labels. Mitigation: the debug check with call sites,
  and docs that show `ui.id`.
- **Text cost** may dominate s2 and s7. Mitigation: cache hit-rate tests. If shaping still
  dominates, add a per-node "unchanged since last frame" fast path.
- **Broad parity is large** (around 60 widgets). Mitigation: P2's numbers come first, and the
  order of P3–P6 can change after them.
