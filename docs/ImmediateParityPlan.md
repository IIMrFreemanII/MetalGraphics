# Immediate-mode parity plan

Status: built (Q0–Q9), except a measured run of the new `s10-rich` benchmark (see *Q9* under *As built*). Follows `docs/ImmediateModePlan.md` (P0–P7, built), whose as-built notes and
`ImmediateParityTests.exempt` list what `ImmediateUI` still lacks next to the retained UI. This
plan ports all of it, except what gains nothing from immediate mode (*Out of scope*, below).

## What is missing

Compared folder by folder with `Sources/MetalGraphicsLib/RetainedModeUI`:

| Retained | Immediate today | Phase |
|---|---|---|
| `ThemeIcon` images, `Image` (bitmap, SVG; `resizable`, `aspectRatio`, fit/fill) | none; chevrons, checkmarks and close marks are text glyphs; `NodeKind.icon` is reserved but unused | Q1 |
| `AnimatedIcon` (host hover/press, `active`, `loop`, entrance) | none (exempt) | Q1 |
| `.shadow(color:radius:x:y:)` (`ShadowElement`) | none | Q2 |
| `EffectElement` scale (through transitions), `.transition(_:)`, `UITransition` | `offset` and `opacity` only; nothing animates in or out | Q2 |
| `Picker` menu style | `segmented` only | Q3 |
| `ColorPicker`, `ColorWell`, `ColorPickerPanel` | none (exempt) | Q3 |
| `DatePicker`, `CalendarView`, `TimePanel` | none (exempt) | Q3 |
| `VectorCanvas`, `VectorShape` (fill, stroke, trim, rotate, scale, exact hit), `Path` | none | Q4 |
| `NavigationStack` (path, back button, Escape and ⌘[, kept pages), `NavigationSplitView` | `sidebar`, `navigationBar` only | Q5 |
| `PresentedWindows` (popovers, menus, sheets in child windows), `DockWindows`, `FloatingPanel`, `DropMarkers` | overlays inside the window only; `dockArea` cannot float or tear out | Q6 |
| `TapGesture(count:)`, `DragGesture`, `.onKeyPress` scoped to focus, menu shortcuts that fire | `clicked`, `draggable`, `takeKey`; a menu item's shortcut is drawn only | Q7 |
| `GeometryReader`, `.onGeometryChange`, `ViewThatFits` | none | Q7 |
| `TextEditor` soft wrap and folding; `LayoutOutline` | none | Q8 |

## Out of scope (stay exempt)

The Renderer's chat (`ChatMessage`, `MarkdownText`, `ThinkingBlock`, `ToolCallCard`,
`PlanChecklist`, `DiffView`, `ApprovalCard`, `ChatComposer`, `ReferenceChip`, `MentionPopup`)
and the Editor's chrome (`StatusBar`, `CompletionList`): each is one app's own screen, mostly
static, where immediate mode saves nothing. An immediate app that wants one embeds the retained
component; `ImmediateRegion` already does the reverse, and a retained element in an immediate
window is not planned. These stay in `exempt` with their reasons; everything else leaves it.

## Rules every phase keeps

The rules of `docs/ImmediateModePlan.md` (*Data-oriented design*) and the `performance` skill's
section 7b, restated where this plan stretches them:

- **Plain columns.** A new node payload is a `BitwiseCopyable` struct in a `Column`, indexed by an
  `Int32` from the node (`-1` for none, so nodes that do not use it pay one word). No class,
  `any`, `String` or stored closure per node or widget.
- **State by id in a `Pool`.** Variable-length state (an animated icon's parts, a calendar's
  days) goes in one shared column per kind with a `(start, count)` range in the pool entry, not
  an array per entry.
- **Share UI-free models through the core.** Where the retained code holds logic that is not
  about elements (HSB conversion, calendar math, an animated glyph's evaluation, child-window
  hosting), it moves to `MetalGraphicsCore` first, in a refactor PR with no behaviour change,
  and both UIs use it, as P0 did. The retained tests must pass unchanged across the move.
- **Zero steady-state allocation.** Each new widget joins `ImmediateBudgetTests` (a screen of it,
  stepped 100 frames in release, `AllocationCounter` reports 0) and `ImmediatePassBenchTests` if
  it adds a node kind or a pass.
- **Idle means idle.** Something that moves (an icon's spring, a transition, a caret) asks for a
  frame or sets a wake time only while it moves; `ImmediateContent.isIdle` is tested for it.
- **Every phase ships complete:** goldens light and dark, an automation item for each control
  (found by label, `act` works, its value reported), a story in Storybook's *Immediate* group,
  a check in `Tools/smoke.py`, its row moved out of `exempt` and into `counterparts` in
  `ImmediateParityTests`, and lines in `docs/ImmediateMode.md`, `docs/Automation.md` and the
  `app-control` skill. One PR per phase (Q0 may be two), merged before the next starts unless
  marked parallel.

## Order

```
Q0 core moves ──┬─ Q1 icons, images ──┬─ Q2 effects, transitions ── Q5 navigation
                │                     ├─ Q3 pickers
                │                     └─ Q4 vector canvas
                └─ Q6 child windows, floating docks (needs Q1 for its chrome)
Q7 input and geometry   (independent)
Q8 editor wrap, folding, outline   (independent)
Q9 wrap-up
```

Q2, Q3 and Q4 touch separate files once Q1 has landed and can run as parallel sessions; so can
Q7 and Q8 at any time.

## Q0. Core moves (refactor, no behaviour change)

Move out of `MetalGraphicsLib`, into `MetalGraphicsCore`, with `package` or `public` access as
the users need:

1. **Colour math.** `rgbFromHSB`, `hsbFromRGB` and the swatch table from `Form/ColorPicker.swift`
   → `Sources/MetalGraphicsCore/Theme/ColorModel.swift` (`HSBColor`, `ColorSwatches.standard`).
2. **Calendar math.** The month grid, range clamping and "keep the time when the day changes"
   logic from `Form/DatePicker.swift` → `Sources/MetalGraphicsCore/Time/CalendarMonth.swift` (a new folder): a value type built from
   `(month, calendar, range)` holding the first weekday, day count and the enabled span, so a
   widget needs no `Date` arithmetic per frame. Weekday symbols are read once per calendar.
3. **Animated glyph player.** The evaluation half of `Renderable/AnimatedIcon.swift` (flags,
   computed part styles, transitions, CSS animations, poses, the morph spring; about 700 of its
   1089 lines) → `Sources/MetalGraphicsCore/Theme/AnimatedGlyphPlayer.swift`, a struct driven by
   `(hovered, pressed, active, loop, mounted, now)` that outputs one `GlyphPose` per part and
   `isMoving` / `settlesAt`. Its arrays become fixed-capacity storage sized by the largest glyph
   (measured by a test over `AnimatedGlyph.allCases`), so the player is `BitwiseCopyable` and
   fits a `Pool`. Morph paths stay in a cache keyed by pose (as `morphPaths` is now). The
   retained `AnimatedIcon` keeps its element half: host following, layout, drawing.
4. **Child-window hosting.** `PresentedWindowRequest`, `PresentedWindowHost`,
   `AppKitPresentedWindows` and `HeadlessPresentedWindows`, and the main-thread half of
   `DockWindows`, → `Sources/MetalGraphicsCore/Window/`. They already hold only handles and values; what binds them
   to a `PresentationRoot` stays in the library behind a small protocol (`PresentedContent`)
   that `ImmediateContent` will also adopt in Q6.

Tests: the whole retained suite, `DemoTests`, `StorybookTests` and the goldens unchanged; a core
unit test each for `HSBColor` round trips, `CalendarMonth` at month and range edges, and the
player against the retained icon's poses for a scripted hover, press and loop.

## Q1. Icons, images, animated icons

**Node.** `NodeKind.icon` (reserved) draws a `ThemeIcon` and `NodeKind.image` (new) a bitmap or
baked SVG. Payload `ImagePayload { source: Int32, tint: float4, template: Bool, mode: UInt8,
uvMin, uvMax }` in a column. `source` indexes a per-context `ImageTable`: slot `i < ThemeIcon.count`
is that icon's `SVGIcon`, filled on first use; app images are registered once and get the next
slots.

**API.**

```swift
ui.icon(.chevronRight, size: 12, color: .secondaryLabel)
let logo = ui.images.register("logo", bundle: .module)   // once, an ImageHandle (Int32)
ui.image(logo, .frame(width: 64, height: 64), mode: .fit)     // .natural, .fit, .fill, .stretch
ui.animatedIcon(.folder, active: isOpen, loop: false, color: .hue(.folder))
```

`image` sizes like the retained `Image`: natural size until it is given a frame, then fitted or
filled to its proportions (one more `case` in the measure scan). `animatedIcon` keeps an
`AnimatedGlyphPlayer` in a pool by id; its host is the innermost interactive node recorded around
it (a stack of `Interaction` slots the context already keeps while recording), whose hover and
press drive the player, as the retained host does. Static icons that are not moving draw from a
pose cache keyed by `(glyph, flags)`, so a list of resting animated icons costs what static ones
do. A moving one asks for a frame until `settlesAt`.

**Replace the text glyphs** in `disclosure`, the checkbox, `outline`, `table`'s sort header,
`dockArea`'s tab close, `menuItem`'s checkmark, `sheet` and `findBar`'s buttons and `stepper`
with icons (animated where the retained control animates). Goldens are regenerated once, in
this PR, and compared side by side with the retained ones in the Storybook story.

**Automation.** Images and icons are `Image` items, labelled by `help` or by name; the parity
test's `Icon` counterpart becomes `icon(_:size:color:)`, and `AnimatedIcon` leaves `exempt`.

**Cost.** Per icon: one node, one payload, its glyph quads (one per SVG layer). Per moving
animated icon: one player step (parts × properties) and a pose lookup. Tests: budget screen
with 200 icons and 20 animated ones hovering in turn, allocation 0 once the pose cache is warm.

## Q2. Shadows, scale, transitions

**Shadow.** `Style.shadow(color:radius:x:y:)` → a `ShadowPayload` column, `-1` on nodes without
one. The draw pass, which walks nodes in pre-order, pushes the shadow with `Graphics2D.addShadow`
when it enters such a node and pops it at the node's subtree end, so every shape under it casts
its own shadow, as the retained `ShadowElement` (and SwiftUI without a compositing group) does.
Shadowed nodes are never culled, as in the retained renderer.

**Scale.** `Style.scale(_:anchor:)` composes into the `EffectState` the draw pass already carries
(opacity and offset today). Purely visual: layout and hit-testing see the laid-out rect, as the
retained effects do. (The retained UI rotates only vector shapes; so will this, in Q4.)

**Transitions.** `Style.transition(_ t: UITransition)` on a node with an id, plus
`ui.withAnimation(.spring) { … }`-style scoping through the existing `animated`.

- *Insertion*: a transitioning id not seen last frame starts a 0 → 1 progress in a pool entry;
  the node is drawn with `mix(insertion state, identity, progress)`.
- *Removal*: when a transitioning id that was drawn last frame is not recorded, its subtree
  becomes a **ghost**: its nodes (rects, paint, text payloads; text copied from last frame's
  arena into a ghost arena) are copied once into a ghost buffer and drawn, non-interactive and
  taking no space, at their last rects with `mix(identity, removal state, progress)` until the
  progress ends. Re-recording the id during its removal cancels the ghost and starts an
  insertion from where the removal was, like the retained `TransitionElement`.
- Cost: nothing per frame for nodes without a transition; one ghost copy, O(subtree), per
  removal; a few multiply-adds per ghost node per frame while it plays.

Tests: goldens mid-transition at fixed clock steps, list rows inserted and removed with
`.opacity.combined(with: .slide)`, a removal interrupted by a re-insertion, idle after the last
transition ends, allocation 0 once the ghost buffer has grown.

## Q3. Pickers

**Menu picker.** `ui.picker("Level", selection: &level, count: 3, style: .menu) { i in
ui.text(names[i]) }` opens a menu overlay with a checkmark icon on the selection, keyboard
navigable (arrows, Return, Escape); `.segmented` keeps today's `segmented`, `.inline` a radio
list. The parity counterpart of `Picker` becomes `picker(…)`.

**Colour.** `ui.colorWell("Tint", color: &tint, supportsOpacity: true)` draws the well and opens
`ui.colorPickerPanel(color: &tint, supportsOpacity:)` in a popover: the swatch grid (from
`ColorSwatches.standard`, the selection ringed) and hue, saturation, brightness and opacity
sliders. The panel keeps its `HSBColor` in a pool by id, so hue survives a grey; the binding is
written only when the value changes. `ColorPicker` = `labeled` + `colorWell`.

**Date and time.** `ui.datePicker("Due", date: &due, in: range, components: [.date,
.hourAndMinute], style: .compact | .graphical)`. Compact shows a date pill and a time pill that
open `ui.calendar(…)` and `ui.timePanel(…)` in popovers; graphical shows the calendar inline. The
calendar holds a `CalendarMonth` for the shown month in its pool entry, rebuilt only when the
month changes; day numbers are written into the arena as integers, weekday symbols come from a
per-context table filled once. Out-of-range days are disabled.

**Automation.** `ColorWell` reports its value as `#rrggbbaa`, `DatePicker` as an ISO 8601 date,
and both accept `act type` with the same text, through a `command`-free path (the widget parses
it as the user's input). Smoke: open each, pick, read the value.

Tests: picking by click and by keys, range limits, opacity off, goldens of each open state,
budget screen with a calendar open (allocation 0 while the month stays).

## Q4. Vector canvas

```swift
ui.canvas("gauge", width: 24, height: 24, .frame(width: 48, height: 48)) { c in
  c.circle(center: float2(12, 12), radius: hovered ? 10 : 8).fill(.accent)
  c.path(arc).stroke(.label, lineWidth: 2).trim(to: progress).rotation(degrees: -90)
  c.line(from: a, to: b, width: 1, color: .separator)
}
```

The canvas is one node; its shapes are rows of a `VectorShapeRow` column (kind, geometry,
fill, stroke, trim, rotation, scale, anchor) in the node's range, recorded in order and drawn as
`VectorItem`s through `Graphics2D.draw(vector:)`. Circles, ellipses, rounded rectangles and lines
are analytic, so changing them each frame is free; a `Path` is built once by the app
(`ui.paths.make { p in … }` → a `PathHandle`) and baked once by `VectorBaker`; drawing a handle
with a new transform, colour or trim never re-bakes, as the retained `VectorShape` promises.
`c.hovered(shape)` and `c.clicked(shape)` hit-test exactly inside the outline, last drawn first.
Laid out like an image: natural size, or fitted keeping its proportions; clipped to its rect.

The Demo's frame-time graph moves to `c.line` segments. Tests: goldens against the retained
`VectorCanvas` story drawn the same way, exact hit on a ring, budget with 500 animated analytic
shapes (allocation 0) and a path redrawn with a new trim each frame (no re-bake: a counter in
the baker).

## Q5. Navigation

**Stack.** The app owns the path, any array of its values:

```swift
ui.navigationStack("routes", depth: path.count, onBack: { path.removeLast() }) { level in
  if level == 0 { routeList() } else { routeDetail(path[level - 1]) }
}
```

The top page is recorded; the bar shows its `ui.navigationTitle(…)` and a back button (the
`chevronLeft` icon from Q1); Escape and ⌘[ call `onBack`. Covered pages are not recorded, but
keep their widget state: each level is an id scope, and the stack **pins** the scopes of the
covered levels so `Pool` eviction skips their entries (a scope hash stored with each pool entry;
eviction checks it against a small pinned set). A push slides the new page in and a pop slides
the old one out as a ghost, with Q2's transitions.

**Split view.** `ui.splitView("mail", selection: &box) { sidebarLinks } detail: { box in … }`
as the retained two-column `NavigationSplitView`: a link in the sidebar selects, and is
highlighted; the detail column shows the selection's page, or a placeholder while nothing is
selected; the detail column is itself a navigation stack, so links in it push there. The
selection is the app's, so restoring it from storage is assigning it.

Automation: the back button is labelled `Back`, the title is the navigation bar's label, the
path depth is in `items` as the stack's value. Tests: push three, pop with each of the three
ways, a text field's text and a scroll offset on a covered page survive, transitions at fixed
clock steps, idle after.

## Q6. Child windows and floating docks

**One recorder, several targets.** A child window of an immediate window runs on the same
thread (`WindowHandle(childOf:)`, as retained presentations do). Its content is an
`ImmediateContent` with no frame closure of its own: when the parent records a presentation in
`.window` style, the context switches its target to the child's node columns for that subtree
and back after it (ids stay in one namespace, so state and focus move with the widget). The
child lays out and draws its own nodes in its own frame. Its input is hit-tested against its own
last rects and read back when the parent records the subtree next frame; input in the child
requests a parent frame. No closure is stored and nothing is recorded twice.

- `popover`, `menu`, `contextMenu` and `sheet` gain `presentation: .inWindow | .window`
  (default `.inWindow`, as today); `.window` opens through the core's `PresentedWindowHost`
  (moved in Q0), so popovers can leave the parent's bounds and menus look native-sized.
- **Floating panels.** `dockArea` draws `DockLayout`'s floating hosts (already in the core model)
  as in-window glass panels with a title bar, moved by dragging (offset while dragging, written
  to the layout on release, per the performance skill) — the `FloatingPanel` component.
- **Tear-out.** Dragging a tab out of the window makes a floating host a child window through
  the same targets, as `DockWindows` does for the retained dock; dropping it back over a group
  re-docks it.
- **Drop markers.** The tint gives way to the retained zone markers (`DropMarkers`), drawn with
  Q1's icons.

`HeadlessPresentedWindows` makes all of it testable headless: automation lists the child
windows and their items, `act` reaches them. Tests: a popover past the window edge, a menu in a
window picked by keys, a sheet in a window, float, move and re-dock a panel, tear one out and
back, close the parent with children open; idle with a child window open and nothing moving.

## Q7. Input and geometry

- **Clicks and drags on any interactive node.** `Interaction` gains `clickCount` (from
  `Input.clickCount`, so `doubleClicked` is `clicked && clickCount == 2`), `secondaryClicked`,
  and `dragging` / `dragTranslation` / `dragEnded` past a minimum distance, as `DragGesture`;
  a drag that started is not also a click (the retained rule).
- **Scoped keys.** `ui.keyScope("editor") { … }` makes `takeKey` inside it see a press only when
  focus is inside the scope, or, with nothing focused, when no focusable widget encloses it: the
  retained `KeyPressElement` rule. `takeKey` outside any scope keeps today's window-wide meaning.
- **Shortcuts that fire.** A `Shortcut` value (`.init("s", .command)`) is what `menuItem(_:shortcut:)`
  draws and what `ui.shortcut(_:)` takes, so one constant serves both; `menuItem` with a shortcut
  also fires on the key while its menu is closed, through a per-frame shortcut table the menu
  bar's recording fills (a menu's items are recorded closed, as a cheap list, when they carry
  shortcuts).
- **Geometry.** `ui.lastRect(id)` returns where a widget was laid out last frame (a lookup in the
  hit table already kept); `ui.geometry("chart") { size in … }` hands its content last frame's
  size and asks for one more frame when it changes, so it settles in one extra frame (documented
  lag, the frame hash stops it). `ui.firstThatFits(.horizontal) { … } or: { … }` records each
  candidate under a `fits` node; the measure scan picks the first whose ideal size fits and
  flags the rest skipped (not drawn, not hit), so all keep state, as in the retained
  `ViewThatFits`; cost: every candidate recorded each frame, said in the guide.

Tests: double-click, right-click, drag threshold, a key scope with and without focus, a shortcut
with its menu closed, a geometry reader settling in one frame, `firstThatFits` at two widths.

## Q8. Editor wrap and folding, layout outline

- **Soft wrap.** A `VisualLineMap` in the core (`Sources/MetalGraphicsCore/TextEditor/Model`): per logical line, its number
  of visual rows at a given width, with prefix sums in a Fenwick tree, so row ↔ line lookups are
  O(log n). Updated per edited line; a width change re-measures lazily from the viewport out.
  Monospaced, as the immediate editor is; the retained editor keeps its own shaped layout. Caret
  movement by visual row, Home/End on visual lines.
- **Folding.** `ImmediateTextEditor.foldRanges` (provided by the app or a styler) and a collapsed
  set; collapsed lines count zero rows in the same map, so wrapping and folding share one
  index. Gutter chevrons (Q1 icons), ⌥⌘← / ⌥⌘→ as in the retained editor.
- **Layout outline.** `ui.debugOutline = true`, or `METALGRAPHICS_LAYOUT_OUTLINE=1`, strokes every
  node's rect tinted by kind and labels interactive ones, as `LayoutOutline` does; a
  `demo.immediateOutline` command toggles it live.
- **Hot reload.** Check (drive-app, debug build) that an InjectionNext reload of a file holding a
  frame closure shows on the next frame and keeps pool state; note the result in
  `docs/HotReload.md`.

Tests: wrap at two widths, caret across wrapped rows, fold and unfold with edits inside and
around the range, the editor budget test still at zero allocations with wrapping on.

## Q9. Wrap-up

- `ImmediateParityTests.exempt` holds only the out-of-scope chat and editor-chrome components;
  each counterpart also gets a one-line use in a compiled test, so a renamed function breaks
  the build rather than leaving a stale name in the table.
- A benchmark scenario for the new cost centres, `s10`: a list of rows with animated icons,
  shadows and transitions on insert and remove, in all three apps; run the matrix
  (`Tools/bench/run.py --matrix quick --visible` on a quiet machine) and store the immediate
  baselines still missing from P7.
- Docs: `docs/ImmediateMode.md` widget table and sections; the status line of this plan becomes
  "built", with as-built notes per phase, as `docs/ImmediateModePlan.md` has.

## Risks

- **Ghosts and arenas.** A ghost outlives the frame its text was written in; copying text into
  a ghost arena is the price. If removals are frequent and large (a list cleared at once), cap
  ghosts by count and drop the oldest; say so in the guide.
- **Pinned scopes keep state alive** for every covered navigation page; a deep stack keeps all of
  it. That is the retained behaviour too (covered pages stay mounted), so it is accepted.
- **Child windows on one thread.** The parent and child frames alternate on one thread, so a
  heavy parent slows its popover, exactly as in the retained UI. Recording into another target
  must not leak the target switch on an early return: the switch is scoped by a closure, never
  by paired calls.
- **Animated glyph player size.** If the largest glyph makes the fixed-capacity player large,
  split it: the player keeps per-part indices into a shared column, as the rules above allow.

## As built

**Q0** was not a PR of its own: each phase moved what it needed. The animated glyph player and
the vector primitives moved with Q1 (`AnimatedGlyphPlayer`, `AnimatedGlyphPlayer+Draw`,
`VectorPrimitive`, `VectorPath` in the core; the retained `AnimatedIcon`, `VectorShape` and `Path`
are thin elements over them, every retained golden unchanged). The player holds arrays and
morph paths, so it is not `BitwiseCopyable`: the immediate side keeps one per icon in a plain array
indexed by the icon's pool slot, made when an icon first appears and reused after. The colour and
calendar math moved with Q3; child-window hosting moves with Q6.

**Q1.** `icon(_:size:color:)` and `image(_:mode:tint:)` are image nodes (`NodeKind.image`) over a
per-context image table loaded once (theme icons on first use, app images by `loadImage`);
`animatedIcon(_:active:loop:mount:size:color:)` is `NodeKind.icon`, its host the innermost open
interactive container, its id the glyph under the nearest container with an id. Disclosure and
outline chevrons and the table's sort mark are animated icons; menu checkmarks, the checkbox mark
and dock close marks are static icons. `button(_:_:content:)` was added for icon buttons, and
buttons now carry a style's effects. Release: 200 icon rows and 200 resting animated icons
allocate nothing per frame.

**Q2.** Shadows and scale are a per-node `EffectPayload` (`-1` for none) drawn through an effect
stack in the draw scan; shadows use the clip outside the shadowed node, as the retained renderer
does. Transitions keep last frame's node columns (swapped at the start of each frame, not copied)
so a removed subtree can be copied into ghost columns; ghosts are drawn after the content and
before overlays, capped at 32. Insertion skips the window's first frame. A warm removal and
re-insertion of 25 rows allocates nothing.

**Q3** (a Sonnet subagent, reviewed). As planned, with the automation change that any control with
a text value reports it, so the pickers are `Button` items whose value is the selected title,
`#rrggbbaa` or an ISO date. The menu aligns to its button's leading edge (overlays have no trailing
placement), and time steppers are labelled "Hour" and "Minute" with the value beside them, since a
label is a widget's id.

**Q4.** `canvas(_:width:height:mode:)` records shapes as plain `CanvasRow`s in the node columns and
draws them through the core's `Graphics2D.draw(_:paint:placement:)`. The map each draw returns is
kept per row, so next frame `hovered` tests the exact outline; every shape under the pointer
answers true (the last drawn is on top). A path handle holds two `VectorPath`s, one for fills and
one for strokes, since a path keeps one bake.

**Q5.** `navigationStack(_:depth:title:onBack:page:)` records the top page inside a transition
whose removal is set when the depth changes (covered on a push, off-stage on a pop). Covered pages
keep state without being recorded: the stack pins the frame their entries were last touched in,
and pool eviction skips entries touched in a pinned frame, so nothing per entry is stored. Back is
reported after the page is recorded, so the page closure never sees a path the app has already
popped. `splitView` composes the sidebar, a hairline and the detail; the selection is the app's.

**Q7** (a Sonnet subagent, reviewed). `Interaction` gained `clickCount`, `doubleClicked`,
`secondaryClicked`, `dragging`, `dragTranslation` and `dragEnded`; a press that moved 3 points is a
drag and not a click, for every widget, as in the retained UI. `pressable` takes any content.
`keyScope` decides by where focus was last frame. `Shortcut` values drive both `shortcut(_:)` and
`menuItem(_:checked:shortcut:)`; a closed menu runs its content in a pass where menu items record
nothing and only answer their shortcut. `geometry` hands its content last frame's size and settles
in one extra frame; `lastRect` reads last frame's rects. `firstThatFits` records every candidate
(each keeps its state) and hides all but the winner with a new `hidden` flag (`NodeFlags` is now
16 bits), which layout, drawing, hashing, hit-testing and automation skip. With `.both`, the width
pass keeps the candidates that fit the width and the height pass picks the first of those.

**Q8** (a Sonnet subagent, reviewed). `VisualLineMap` (core) holds rows per line in a Fenwick tree;
soft wrap and folding share it (a hidden line is 0 rows). The immediate editor is monospaced and
counts a tab as one column. A width change re-measures the lines in view first, then 2 000 lines a
frame. Gutter chevrons are animated icons labelled "Fold N"; ⌥⌘← / ⌥⌘→ fold and unfold at the
caret; an edit in a collapsed range unfolds it. `debugOutline` (or `METALGRAPHICS_LAYOUT_OUTLINE=1`)
strokes node rects by kind. Hot reload of an immediate window's closure is documented but not
checked live.

**Q6.** The AppKit presentation host (`PresentedWindows`, `PresentationKind`,
`PresentationWindowStyle`, `PresentedWindowRequest`, `AppKitPresentedWindows`) moved into the core
(a Sonnet subagent); events reach a window's content through a `PresentedWindowReceiver`
protocol, which `RetainedContent` and the immediate child content adopt. The plan's "one recorder,
several targets" gave way to something simpler: a windowed presentation gets an `ImmediateContent`
and context of its own in the child window (same thread), running a content closure taken as an
autoclosure, so it is made only when the window opens and a steady frame makes no closure. The
presenter and the child wake each other by invalidating each other's content; the thread resumes
whichever has work. A presentation not recorded in a frame closes, as a removed retained one does.
As in the retained UI, a click on the presenter while a presentation is up goes to the
presentation as a click outside. Floating panels and drop markers (a Sonnet subagent) follow the
retained dock: drops land on a hovered marker, not on a group's outer quarter as before. Tear-out
uses the core's `move(_, to: .newHost(id))`; `DockStore` and `dockWindows` show detached hosts in
floating windows and dock them back on close. Not built: resizing a float, cancelling a float move
with Escape, docking along the whole host's edge.

**Q9.** `ImmediateParityTests` now also fails if `exempt` names anything but the Renderer's chat and
the Editor's chrome, and one screen in it uses every counterpart this plan added, so a rename
breaks the build. `s10-rich` (a Sonnet subagent) runs in all three benchmark apps: cards with
animated chevrons and shadows, one row inserted and one removed with an opacity + slide
transition every 0.5 s. It is in the quick and full matrices and in `--check`, which reports SKIP
until baselines are stored. Not done: the measured run. On this machine every run was marked
invalid (the bench windows count as hidden), as with P7's matrix, so a run on a quiet machine
with `python3 Tools/bench/run.py --matrix quick --visible`, then
`python3 Tools/bench/run.py --check --update-baseline`, is still needed; that run should also
confirm the retained rows animate when the bench's timer, not a tap, triggers the edit.
