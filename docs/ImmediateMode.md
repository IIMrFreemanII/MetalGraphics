# Immediate mode (`ImmediateUI`)

A second way to build UI on the same renderer. The app's UI code is one closure, run every frame
the window is woken, that describes what is on screen now; there is no element tree to keep in
sync. Use it for UI that changes every frame anyway (a HUD, a live inspector, a profiler graph);
use the retained UI (`MetalGraphicsLib`) for documents and forms that sit still. The plan, the
design decisions and the benchmark comparison: [ImmediateModePlan.md](ImmediateModePlan.md). What
is still to port from the retained UI, and how: [ImmediateParityPlan.md](ImmediateParityPlan.md).

`ImmediateUI` depends on `MetalGraphicsCore` only (`Graphics2D`, `Theme`, `Input`, the window
host) and never imports the retained UI.

## A window

```swift
import ImmediateUI

static let hud = AppScene("HUD", id: "hud", mode: .continuous) { ui in
  ui.vstack(.padding(16).spacing(8)) {
    ui.text("Frame \(ui.frame)", role: .headline)
    if ui.button("Reset") { stats.reset() }
  }
}
```

Put it in the scenes `RetainedApplication.run(scenes:)` takes, beside retained ones, or in a
`HeadlessApp` for tests. `MetalWindowContent(sceneID:content:)` hosts one in an AppKit window of
your own.

**Modes.** `.onDemand` (the default) runs a frame on input, on `ui.requestFrame()`, on a post to
the window (`WindowHandle.post`), while something animates and on resize or theme change;
otherwise the window sleeps, as a retained one does. `.continuous` runs every display refresh,
for content driven by outside state that changes every frame.

## A region in a retained tree

`ImmediateRegion` (target `ImmediateBridge`) puts an immediate frame inside a retained tree, for
the one part of a screen that changes every frame:

```swift
import ImmediateBridge

VStack(alignment: .leading) {
  Text("Profiler")
  ImmediateRegion(mode: .continuous) { ui in
    ui.text("Frame \(stats.frame): \(stats.ms, precision: 2) ms")
  }
  .frame(height: 120)
}
```

It fills what it is offered, like a flexible frame. Its frame runs after the retained update
(`UIContext.addFrameObserver`), only when it needs one — the pointer active over it, keys it
holds, something in it animating, every frame in `.continuous` mode — and draws in the retained
render, at its position, inside the clip around it. The pointer reaches it through the retained
hit grid (a retained popover over it takes the pointer first); keys reach it after a press inside
it, until a press elsewhere. Its items join the window's in MCP. An idle region costs nothing. The
Demo's *Immediate* page is one.

## Widgets

| | |
|---|---|
| Containers | `vstack`, `hstack`, `zstack`, `box`, `scroll(_ id:axis:)` |
| Lists | `list(_ id:count:rowHeight:spacing:padding:) { i in }` (records only the rows in view), `grid(count:columns:spacing:) { i in }` |
| Animation | `repeating(period:autoreverses:curve:phase:)` (0 → 1 → 0 forever), `animated(_ id:to:duration:curve:)` (eases to a new target) |
| Primitives | `text(_:role:color:lineLimit:)`, `rect(_ color:)`, `circle(_ color:)`, `divider()`, `spacer(minLength:)` |
| Images | `icon(_ ThemeIcon, size:color:)`, `image(_ handle, mode:tint:)` / `image(_ name, bundle:…)` over `loadImage(named:bundle:)`, `loadImage(svg:)`, `loadImage(nsImage:)` (loaded once; `ImageMode`: `.natural`, `.stretch`, `.fit`, `.fill`), `animatedIcon(_ AnimatedGlyph, active:loop:mount:size:color:)` (plays on its host control's hover and press, holds `active`, asks for frames only while it moves) |
| Effects | `Style.shadow(color:radius:x:y:)` (every shape under it casts its own), `Style.scale(_:anchor:)` (visual only), `transition(_ id:_:duration:curve:) { }` (`.opacity`, `.scale(_:)`, `.offset(x:y:)`, `.move(_ edge)`, `.slide`, `.asymmetric`, `.combined(with:)`): inserted subtrees animate in; a removed one is drawn as a ghost where it was, taking no space and never hit, until its removal ends |
| Controls | `button(_:) -> Bool`, `button(_:_:content:) -> Bool` (draws `content`, found by its label) |
| Toggles | `toggle(_:isOn:style:)` (`.switch` or `.checkbox`), `toggleChip(_:isOn:)`: click or Space flips, true on the change |
| Values | `slider(_:value:in:step:)` (press jumps, drag follows, ← → step), `stepper(_:value:in:step:)` (− and + keys, ↑ ↓), `segmented(_:selection:count:title:)` (← → move), `progress(_:)` (0...1, or nil for indeterminate) |
| Pickers | `picker(_:selection:count:style:title:)` (`.menu`: a pop-up button with a menu, check on the selection, ↑ ↓ move, Return picks, Escape closes; `.segmented`; `.inline`: rows under the label; `Style` nested as `ImmediateContext.PickerStyle`) |
| Colour | `colorWell(_:color:supportsOpacity:)` (a swatch over a checkerboard that opens the panel in a popover), `colorPickerPanel(_ id:color:supportsOpacity:)` (swatch grid and Hue, Saturation, Brightness, Opacity sliders; keeps its `HSBColor` by id so a grey keeps its hue; writes `color` only on a change), `colorPicker(_:color:supportsOpacity:)` (label + well) |
| Date and time | `datePicker(_:date:in:components:style:)` (`.compact`: a date pill and a time pill opening popovers; `.graphical`: the calendar inline), `calendar(_ id:date:in:today:)` (title, ‹ ›, weekdays, 6 × 7 days; out-of-range and other-month days faded and not pickable), `timePanel(_ id:date:)` (hour and minute steppers); a day keeps the time, the time keeps the day, results are clamped to the range. The math is the core's `CalendarMonth` and `HSBColor` |
| Disclosure | `disclosure(_:) { }` (content recorded only while expanded; returns whether it is) |
| Form | `labeled(_:) { }`, `form { }`, `section(_:footer:) { }`, `formRow(_:) { }`: the retained `Form`, `Section` and `LabeledContent` look |
| Overlays | `popover(_:isPresented:placement:onDismiss:)`, `menu(_:) { menuItem(_:checked:shortcut:) … menuDivider() }`, `contextMenu(_:)` (on the widget before it), `sheet(_:isPresented:onDismiss:)`, `alert(_:message:isPresented:onDismiss:actions:)`, `findBar(query:matches:current:)`, tooltips from `.help` after a 0.6 s rest |
| Docking | `dockArea(_ id:layout:host:panel:) -> Bool`: a host of the core's `DockLayout` as tab groups and splits (the retained `DockArea`'s model): click a tab to show it, × closes, drag a divider to resize (60 pt least), drag a tab onto a group's middle to join it or its outer quarter to split; true on the frame the layout changed. No floating trees or windows yet |
| Table | `table(_ id:rows:columns:selection:sort:header:width:cell:) -> Bool` (header click sorts, again reverses; row click and ↑ ↓ select; header dividers resize; only rows in view recorded; `TableSort` is the app's to apply) |
| Outline | `outline(_ id:count:depth:hasChildren:isExpanded:selection:onToggle:row:) -> Bool` (the caller passes its visible rows flat; indicator click or ← → calls `onToggle`; ↑ ↓ select; virtualised) |
| Navigation | `sidebar { }`, `sidebarSection(_:)`, `sidebarLink(_:selected:) -> Bool`, `navigationBar(_:leading:trailing:)`, `navigationStack(_ id:depth:title:onBack:) { level in }` (the app owns the path; only the top page is recorded; Back, Escape and ⌘[ report `onBack` after the page; pushes and pops slide; covered pages keep their widgets' state), `splitView(_ id:sidebarWidth:sidebar:detail:)` |
| Vector canvas | `canvas(_ id:width:height:mode:) { c in c.circle(…).fill(…); c.path(handle).stroke(…).trim(to:).rotation(degrees:) }`: circles, ellipses, rounded rects and lines are analytic; paths come from `path(d:)` / `makePath { }` and never re-bake; a shape's `hovered` / `clicked` hit its exact outline as drawn last frame |
| Drag and drop | `draggable(_ id:payload:) { }` (an `Int` payload; a capsule follows the pointer), `dropTarget(_ id:) { isTargeted in } -> Int?` (the payload on release over it) |
| Code editor | `textEditor(_:editor:)` over an `ImmediateTextEditor` (the core's `EditorState`, an optional `SwiftStyler`): visible lines only, gutter, selection, caret, the editor commands, input methods |
| Identity | `id(_ key:) { }`, `id(index:) { }` |
| State | `scrollOffset(_:)`, `setScrollOffset(_:_:)`, `requestFrame()` |

Every widget takes a `Style`, a plain value built with chained calls: `.frame(width:height:)`,
`.frame(minWidth:maxWidth:…)` (a max of `.infinity` fills), `.fill()`, `.padding(…)`,
`.spacing(_:)`, `.alignment(_:)`, `.offset(x:y:)`, `.background(_:)`, `.border(_:width:)`,
`.cornerRadius(_:)`, `.capsule()`, `.glass(_ role:)`, `.opacity(_:)`, `.shadow(color:radius:x:y:)`,
`.scale(_:anchor:)`, `.clipped()`, `.help(_:)` (the automation label), `.disabled()`.

```swift
ui.hstack(.frame(height: 22).spacing(8)) {
  ui.rect(.accent, .frame(width: 12, height: 12).cornerRadius(3))
  ui.text(row.title, .frame(width: 120, alignment: .leading))
  ui.text(row.detail, color: .secondaryLabel)
}
```

Colours are the theme's roles (`.label`, `.secondaryLabel`, `.accent`, `.separator`,
`.controlBackground`…) and text is set in the theme's type roles (`.body`, `.headline`, `.mono`…)
or a font registered once with `ui.font(_:)`. `DesignLintTests` holds `ImmediateUI` to the same
no-literal-colour rule as the retained library.

### Text without allocating

`ui.text` takes an `ImText`. A literal points at the binary's bytes; an interpolation writes its
pieces straight into the frame's byte arena: `"Frame \(n)"`, `"\(value, precision: 2)"`. A
`String` argument is copied in once (`ImText(string)`). Laid-out text is cached across frames by
(bytes, font, wrap width), so an unchanged label costs a hash and a probe.

### Identity

A widget's id is its label hashed under the ids of the `id { }` blocks around it. Two widgets
with the same label in one frame share state: wrap rows in `ui.id(row.id) { … }` or
`ui.id(index: i) { … }`. Debug builds list such collisions in `ui.duplicates`.

### Interaction

A widget is hit where it was drawn last frame (what is on screen), with this frame's pointer, so
`button` returns true on the frame the click arrives. What the click changes shows next frame,
which the window runs at once.

## Layout

Four linear scans over the frame's nodes (see `ImmediateModePlan.md`, *Data-oriented design*):
widths measured children first, widths handed down, heights measured (text wraps at its final
width), heights handed down and children placed. The rules are the retained layout's for what the
two share (stacks, spacing, padding, fixed and flexible frames, spacers, shapes that fill);
`ImmediateLayoutParityTests` hold them equal.

One difference: a retained stack's alignment (`VStack(alignment:)`) and its frame's are two
things; an immediate node has one `alignment`, used for where its children sit in spare room on
both axes. `VStack(alignment: .center) { … }.frame(maxWidth: .infinity, alignment: .topLeading)`
is `ui.vstack(.fill().alignment(.top)) { … }`.

## Automation and tests

- **MCP**: an immediate window serves its labelled items (`AutomationItemSource`); `inspect`,
  `act` by label, `assert`, `capture`, `audit` and `changes` work on it as on a retained one
  (`docs/Automation.md`, *Immediate-mode windows*). The Demo's `immediate` scene is one.
- **Storybook**: its Immediate group shows every widget family through `ImmediateRegion`, and the retained controls beside the immediate ones (`docs/Storybook.md`).
- **Headless**: `ImmediateHarness` (`Tests/ImmediateUITests/Support`) runs a frame closure with
  synthetic input, a fake clock and offscreen Metal; `HeadlessApp` runs immediate scenes.
- **Goldens**: `ImmediateSnapshotTests`, light and dark.
- **Budgets** (release builds): `ImmediateBudgetTests` (a steady frame allocates nothing, no
  column grows, the text cache answers every label) and `ImmediatePassBenchTests` (nanoseconds
  per node per pass):

  ```bash
  swift test -c release -Xswiftc -enable-testing --filter "ImmediateBudgetTests|ImmediatePassBenchTests"
  ```

## Cost

Per frame woken: record + layout + hash, then, if the hash changed, draw. Measured per node in a
release build (`ImmediatePassBenchTests`): record about 50 ns, layout 13–21 ns, hash 9 ns; draw is
`Graphics2D`'s frame, about 190 ns per node on a 10 000-node screen. An unchanged frame draws
nothing, and an idle `.onDemand` window runs no frames at all.

What the effects add: a node with no effect pays one index per frame. A shadowed or scaled node
pushes one entry on the draw scan's effect stack. A transition costs nothing once settled; while it
plays, a few multiply-adds per drawn node. A removal copies the removed subtree once (its nodes,
paints, texts, images) into the ghost columns, which keep their size across removals, so a warm
removal allocates nothing. Node columns are kept one frame for that copy: twice the column memory,
no extra work. An animated icon at rest draws from its settled pose; a moving one steps its player
(parts × properties) each frame until it settles.
