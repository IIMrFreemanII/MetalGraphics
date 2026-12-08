# Plan: an immediate-mode UI, beside the retained one

Status: built (P0–P7), except the final benchmark run (see *P7* below). *As built* at the end lists where the build departs from this plan.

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
| Implementation style | **Data-oriented** throughout `ImmediateUI` (and the core APIs it adds): flat arrays of plain values, indices instead of references, linear passes, no allocation or reference counting in steady state, every pass measured. The rules are in *Data-oriented design* below and are part of each phase's review. |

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

1. **Begin.** Swap the node buffers (this frame's become last frame's) and reset the frame
   arena. Both are pointer swaps and count resets, not frees. Read `Input`.
2. **Record.** Run the app's closure. Each call appends one node to the node columns (see
   *Data-oriented design*) and returns at once. Nodes are appended in pre-order (a parent
   before its children), with parent, first-child and next-sibling as `Int32` indices.
   Interactive widgets decide their result here (see *Interaction*).
3. **Measure.** One **backward** scan over the node arrays. Pre-order reversed puts every child
   before its parent, so each node's size is computed from its children's without recursion,
   using the proposed-size rules the retained layout uses (fixed, flexible, min/max, ideal,
   spacers taking leftover space). Containers whose children compete for space (stacks with
   flexible children) get a second, local pass over just their children.
4. **Place.** One **forward** scan gives each node its rect from its parent's rect.
5. **Draw.** One forward scan in paint order (overlay layers recorded into their own range,
   drawn last) emits shape instances straight into `Graphics2D`'s instance buffers through a
   bulk API added to the core (`Graphics2D.append(_: UnsafeBufferPointer<ShapeInstance>)`,
   one call per run of same-kind nodes), not one method call per shape. Text, the glass pass
   and clips go through the existing calls. The content hash and damage regions come for free
   from `Graphics2D`.
6. **End.** Drop per-ID state nobody touched for N frames. Publish the text input snapshot,
   and report `needsNextFrame` if an animation, caret or `.continuous` mode wants another frame.

### Identity and state

- A widget's id is a hash of the id stack and its key: its label by default, or an explicit
  `id:` value. Loops wrap rows in `ui.id(row.id) { … }`. A debug check reports two widgets
  with the same id in one frame, with both call sites.
- State the widget owns (scroll offset, text field editing state, open/closed, hover and press
  animation progress, column widths) lives in typed pools, one per kind of state (a scroll pool,
  a text-field pool, an animation pool), each a flat array of plain structs. An open-addressing
  hash table (flat `keys: [UInt64]`, `slots: [Int32]`, linear probing) maps an id to its slot
  in a pool, so there's no `Dictionary`, no boxing, and a lookup is one probe sequence in
  contiguous memory. Each slot keeps the frame that last touched it. Eviction is a scan of the
  pool's `lastFrame` column, with the freed slots pushed on a free list.
- Ids are 64-bit hashes (wyhash of the parent id and the key bytes). Labels are hashed from
  their UTF-8 bytes in place, without building a `String`.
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
width), with the same frame-stamp eviction, in the same kind of open-addressing table. A
label that did not change costs one hash and one probe. Cached glyph runs live in one glyph
arena (positions and atlas indices as columns) and are referenced by (offset, count), not as
one array object per layout.

Text for the frame goes into a UTF-8 byte arena that is reset in Begin, and nodes refer to it
by (offset, length). `ui.text` takes an `ImText` that conforms to
`ExpressibleByStringInterpolation` and writes its pieces (integers, floats with a format,
substrings) straight into the arena. So `ui.text("Frame \(stats.frame)")` allocates nothing and
creates no `String`. A plain `String` argument is copied into the arena once. Text fields and the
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

## Data-oriented design

The point of the immediate implementation is speed, so it's written the data-oriented way from
its first line. These rules hold for all of `ImmediateUI` and for the bulk APIs it adds to the
core, and each phase's review checks them.

### Data layout

- **Structure of arrays for nodes.** A node is a row across columns, not an object. The hot
  columns, read by every pass, are small and fixed-size: `kind: [UInt8]`, `flags: [UInt8]`,
  `parent`, `firstChild`, `nextSibling`, `childCount: [Int32]`, `id: [UInt64]`,
  `size: [float2]`, `rect: [float4]`. Cold data, read only by the kind that needs it (text
  range and style, image handle, stack spacing and alignment, frame constraints, colours), sits
  in per-kind side columns, referenced by a `payload: [Int32]` index. Measure touches sizes
  and constraints, place touches rects, draw touches rects and paint payloads: none of them
  drags in the others' bytes.
- **Indices, not references.** Nodes, pool slots, glyph runs and text ranges refer to each
  other by `Int32` index or (offset, count). There are no classes per node or per widget, no
  `weak`, no closures stored past the call, and no `any` existentials or protocol dispatch on
  the hot path. Every element type is a trivial, `BitwiseCopyable` struct, so arrays of them
  are plain memory with no retain or release.
- **Small, closed enums.** A node kind is a `UInt8` raw-value enum. Branching on kind is one
  `switch` in each pass, never an enum with payloads in a hot array.
- **Hot and cold split for state.** Interaction state checked by every widget (hot id, active
  id, focused id, pointer position and buttons) is a few fields on the context. Per-widget
  state lives in the typed pools, and only the widgets that have it look it up.

### Memory

- **Nothing is allocated in steady state.** Columns, pools, arenas and the hash tables grow to a
  high-water mark and keep their capacity. A frame resets counts, it never frees. Growth
  doubles and is rare, and the debug build logs it with the frame that caused it.
- **Two frame buffers, swapped.** Last frame's columns stay readable for interaction and
  automation, and swapping them is a pointer exchange, not a copy.
- **No copy-on-write traps.** The context owns its columns uniquely. Hot loops run inside
  `withUnsafeMutableBufferPointer`, so there are no uniqueness checks or bounds checks per
  element in release builds, and arrays are never copied into locals that would trigger a copy.
- **No hidden ARC.** The `ImmediateContext` is a `final class`, passed as `borrowing`/`inout`
  where Swift allows. Inside a frame, nothing retains or releases per node. That's checked
  with the allocation and retain counters below, not assumed.

### Code

- **Linear passes, no recursion.** Measure is a backward scan, place and draw are forward
  scans, eviction is a column scan. Nested closures in the API are non-escaping, run on the
  stack, and only append rows.
- **Inlinable API across modules.** `ImmediateUI` is a separate module, so the small widget
  calls (`text`, `rect`, `hstack`, `button`) are `@inlinable`, with their internals
  `@usableFromInline`. The app's call then compiles down to appends into the columns, with no
  cross-module call per widget. Generic helpers are specialized, never passed through `any`.
- **Batch by kind.** Draw emits runs of same-kind shape instances through one bulk append
  (above), and text runs as one call per run, so the GPU-side batching in `Graphics2D` sees
  the same, or fewer, state changes as the retained renderer.
- **Do less, not just faster.** Lazy lists record only visible rows. Text layouts come from the
  cache. Nodes the clip rect excludes are measured and placed but not drawn.
- **One thread, no synchronization.** A context belongs to its window's thread. The hot path has
  no locks, no atomics and no actor hops. Data from other threads arrives through
  `WindowHandle.post` before the frame starts.
- **SIMD types throughout.** Positions, sizes, rects and colours are `float2`/`float4`, so
  layout arithmetic vectorizes and the columns match what the shaders read.

### Measured, with budgets

- **Per-pass micro-benchmarks.** `ImmediateUIBenchTests` time record, measure, place, draw and
  evict on synthetic trees (1k, 10k, 100k nodes; flat, deep, text-heavy) and report
  nanoseconds per node per pass. P1 records the first numbers as budgets, and the test fails
  when a pass gets more than 15 % slower than its budget, in Release only.
- **Zero-allocation and zero-ARC tests.** After warm-up, a frame of each bench screen must make
  no heap allocations (a malloc-zone counter around `frame`) and no retains of context-owned
  objects (counted in a debug-instrumented build).
- **Cache behaviour.** A text-cache hit rate of at least 99 % in steady state, and id-table
  probe lengths reported in the debug overlay.
- **Profiled with Instruments,** not guessed. The `FrameProfiler` phases (record, measure, place,
  draw, encode) show in the bench report, and a CPU Counters / Time Profiler pass goes with each
  phase's PR whenever its budgets move.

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
`python3 Tools/bench/run.py --check` for the retained app where it touches shared code. From
P1 on, each phase also keeps `ImmediateUIBenchTests` within budget and the zero-allocation
tests green, and its review checks the *Data-oriented design* rules. A new widget that needs
a new kind of state adds a typed pool, never a class.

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
The data layer first, then the widgets on it. The node columns, the frame arena and
`ImText`, the open-addressing id table and typed pools, the backward and forward passes, the
bulk `Graphics2D.append` in the core, the glyph arena and text cache. Then `ImmediateContext`,
`ImmediateWindow`/scene, both modes, `ImmediateHarness` with goldens, the automation snapshot
and actions, the W1 widgets, `ImmediateLayoutParityTests` for W1, and `docs/ImmediateMode.md`.
Also `ImmediateUIBenchTests` with their first budgets, the zero-allocation and zero-ARC tests,
and a "Data-oriented rules" section in the performance skill, so later phases are reviewed
against it.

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
  frame it is woken. That is the model. Each of those is one linear scan over contiguous columns
  of plain values. In steady state it allocates nothing and does no reference counting: columns
  and pools keep their capacity, text lives in a per-frame byte arena (interpolation included),
  closures are non-escaping, and text layouts come from the cache. Budgets per pass, in
  nanoseconds per node, are tested.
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
- **Swift hides costs** (retain/release, copy-on-write checks, existential boxing, generics that
  aren't specialized across modules) that a data-oriented layout alone does not remove.
  Mitigation: the zero-ARC and zero-allocation tests, `@inlinable` API, and the Release
  disassembly of the record and measure loops checked once in P1.
- **Columns make the code harder to read** than one struct per widget. Mitigation: accessors
  that read a node's row by index, and the pass functions kept short, one per node kind.
- **Broad parity is large** (around 60 widgets). Mitigation: P2's numbers come first, and the
  order of P3–P6 can change after them.

## As built

**P0** (core split). `MetalGraphicsCore` holds what the plan lists. The host types moved under
neutral names (`AppScene`, `MetalApplication`, `MetalWindowView`); the retained library keeps
`RetainedScene`, `RetainedApplication` and `RetainedLayerView` as typealiases. Per-thread state
split into `CoreThreadState` (executor, theme, glyphs) and the retained `ThreadState`, which keeps
a reference to the core one so reading through it costs one thread lookup. The theme store
notifies listeners; `Graphics2D` has a per-window `uiCache` slot. Internal core declarations the
library uses became `package`. `EditorStyling` stayed retained (it reads the editor's layout).
`ComponentMetrics` was not pulled out: the immediate widgets read the theme's spacing and radii
directly, which is where the retained components take theirs.

**P1** (data layer, W1). As planned, with these differences:
- *No double buffer.* Automation reads between frames, when the columns hold the last frame, and
  interaction reads each widget's last rect from its pool slot, so one set of columns is enough.
- *Hit-testing* runs at the start of a frame against last frame's columns with this frame's
  pointer, so a press and release that arrive in one frame still click.
- *Bulk `Graphics2D.append` deferred.* `ImmediatePassBenchTests` shows the draw pass is
  `Graphics2D`'s frame work (grid mapping, upload, encode), not the per-call overhead a bulk
  append would remove; it lands if a profile says otherwise.
- *Glyph runs* are the core's `TextLayout` values kept in one contiguous array by cache slot,
  rather than a glyph arena of their own; the per-frame columns are plain values.
- *Budgets* allow 1.5× the first measurement, not 15 %: run-to-run noise on one Mac is larger.
- *Zero-allocation* is checked in release builds; a debug build boxes closure captures.
- *Alignment*: one `alignment` per node (see `docs/ImmediateMode.md`, *Layout*).
- MCP reads immediate windows through `AutomationItemSource`, a core protocol, so the automation
  layer handles both kinds of window without depending on either UI's internals beyond it.

**P2** (lists, animation, the bench app). `ui.list` (lazy, fixed row height), `ui.grid`,
`ui.repeating` and `ui.animated`; `Benchmarks/BenchImmediate` for s1–s9 (no retained import);
the runner, report and regression check take a third app, `immediate`, with variants `full` and
`continuous` (`docs/Benchmarking.md`). The order of P3–P5 changes: the Storybook group needs an
immediate region inside Storybook's retained canvas, so it lands with the bridge (P5).

First quick matrix (Mac16,5, M4 Max, 120 Hz display, load average about 3.7), UI CPU per tick,
Immediate / MetalGraphics. **Taken before #49**, which found that macOS often keeps a quiet run's
app on the efficiency cores (several times slower) and now repeats such runs: these numbers may
reflect which cores each run got as much as either UI. A re-run after #49 kept too few valid points
on this machine to publish (most runs stayed on the efficiency cores through three retries); its
two valid immediate points were s6 fanout **0.9×** (a tie, not 1.3×) and s7 resize **0.4×**. P7
re-runs the matrix on a quiet machine and stores the immediate baselines then; until it does,
`--check` reports the immediate configs as having no baseline.

| Scenario | Expected | Measured |
|---|---|---|
| s1 static | equal while idle | equal (both 0, idle) |
| s2 redraw | retained wins | retained wins, 1.4× |
| s3 animations | immediate wins or ties | tie, 0.9× |
| s4 scroll | close | **immediate wins, 0.3×**: it records 40 rows, the retained list moves elements in and out |
| s5 edits | immediate wins | immediate wins, 0.5× |
| s6 fanout | immediate wins clearly | **retained wins, 1.3×**: every cell's text changes every tick, so both shape 100 strings a frame, and the immediate text cache also takes 100 new entries a frame |
| s7 resize | close | **immediate wins, 0.3×** |
| s8 windows | as s2 | retained wins, 1.6× |
| s9 glass | equal | equal, 1.0× |

s6 was the surprise in the first run; in the valid re-run point it is a tie. Either way its cost is
shaping every cell's changed text, which observation does not save; a text cache that keeps fewer
one-frame entries is a follow-up (P7).

**P3** (controls). `textField` (typing, selection, input methods through `TextInputSnapshot`,
⌘A/C/X/V, a blinking caret by wake time, focus gained selects all), `toggle` (switch, checkbox),
`toggleChip`, `slider`, `stepper`, `segmented`, `progress`, `disclosure`, `labeled`, `form`,
`section`, `formRow`; keyboard focus (Tab order, Space/Return/arrows). Goldens light and dark.
The Storybook group moved to P5 (it needs the bridge). Known gaps: the disclosure chevron and the
checkbox mark are text glyphs until there is an icon API; the section header is `.headline`, a
size above the retained callout-semibold; the focus ring sits on the control's own bounds.

**P4** (overlays). Popover, menu and menu items, context menu, sheet, alert, find bar and
tooltips. An overlay subtree is left out of its parent's layout and placed against its anchor
(the node recorded before it) or the window in the same forward pass; it is drawn after the rest
and hit first; a modal one takes every press. Presentation takes `isPresented: Bool` and an
`onDismiss` closure rather than an `inout Bool`: the content (a Close button) may change the same
state, which an `inout` held across the call would make an exclusivity violation. Menus open as
overlays in the window, not as child windows (`PresentedWindows`); a popover cannot leave the
window's bounds.

**P5** (embedding). `ImmediateBridge` with `ImmediateRegion`. The region runs its frame in a
retained frame observer, after the update and layout, not in `render`: frames that update without
drawing (automation's) must still reach its input. It draws in the retained render, offset to its
position, inside the retained clip (restored after), and keeps the window's frames coming with
`UIContext.requestFrame()` while it animates or in `.continuous` mode. Two library additions made
this possible: frame observers and `requestFrame()` on `UIContext`, and `currentClipIndex` /
`currentClipBounds` on `Graphics2D`. `ImmediateContext` gained `origin`, `pointer`,
`pointerAllowed` and `keysAllowed`. The Demo's *Immediate* page holds a live frame-time graph; the
Storybook's *Immediate* group shows every widget family through regions, and retained and
immediate controls side by side.

**P6** (heavy widgets). `textEditor` over an app-owned `ImmediateTextEditor` (the core's
`EditorState` and `TextDocument`, an optional styler with per-line start states invalidated on
edit, scratch spans: a steady frame allocates nothing, tested in release); visible lines are
written into the frame arena from the document's UTF-16 without a `String`; monospaced caret and
selection geometry; commands through `EditorState.perform`. `table` (sort, selection, keys,
resizable columns), `outline`, `sidebar`/`sidebarLink`, `navigationBar`, `draggable`/`dropTarget`
(written by one Sonnet subagent) and `dockArea` over `DockLayout` (splits with draggable
dividers, tabs, close, re-docking a dragged tab onto a group or an edge; written by another),
both reviewed. Out of scope here: floating dock hosts and dragging a panel out to a window of its
own (the retained `DockWindows`), the editor's soft wrap, folding and LSP features, and icons
(chevrons and close marks are text glyphs).

**P7** (wrap-up). `ImmediateParityTests` fails when a design-system component has neither an
immediate counterpart nor a stated reason; the reasons it lists are the gaps: the colour and date
pickers (not built yet), animated icons (no icon node), floating dock panels and drop markers,
and the chat and editor-chrome components that gain nothing from immediate mode. The project
skills (`performance`, `app-control`, `ui-tests`, `design-system`, `drive-app`) and `CLAUDE.md`
cover `ImmediateUI`.

Not done: the full three-way benchmark matrix and the immediate baselines. On this machine
macOS kept most quiet runs on the efficiency cores even after #49's retries, which left too few
valid points; a run on a quiet machine, or with `--visible` (the apps in front, which the
scheduler keeps on the performance cores, but which takes over the screen), is still needed
before `docs/Benchmarks.md` can state conclusions. Until then the measured evidence is the first
(pre-#49) table under *P2* and its two valid post-#49 points. Also open: a text cache that keeps
fewer one-frame entries (s6). Porting the rest of the retained UI (icons and images, the colour
and date pickers, shadows and transitions, vector canvas, navigation, child windows and floating
docks, gestures and geometry, editor wrap and folding) is planned in `docs/ImmediateParityPlan.md`.
