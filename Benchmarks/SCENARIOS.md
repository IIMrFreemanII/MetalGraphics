# Benchmark scenarios

What each scenario draws and does. `BenchMetalGraphics` and `BenchSwiftUI` both build exactly
this, taking every size, speed and piece of data from `BenchKit` (`BenchSpec`, `BenchData`,
`EditScript`), never from numbers of their own. "Accent" is the accent colour (MetalGraphics:
`.accent` role; SwiftUI: `Color.accentColor`). Text is JetBrains Mono at `BenchSpec.fontSize`
(13) unless stated, primary label colour unless stated. Light appearance in both.

Every window: content `BenchSpec.windowWidth` × `windowHeight` (960 × 680 pt), opaque, the
platform's default window background, titled, resizable. Content padding `BenchSpec.padding`
(16) on every side unless stated.

## The row (s1, s4, s5)

`BenchRow` from `BenchData.rows(n)`. Height exactly `rowHeight` (22), horizontal stack, spacing
`rowSpacing` (8), vertically centred, leading aligned:

1. Swatch: `swatchSize` (12) square, corner radius 3, filled with `BenchData.color(hue: row.hue)`.
2. `row.title`, fixed width 120, leading.
3. `row.detail`, secondary label colour.

Rows stack with no spacing between them.

## s1-static: static tree

A vertical scroll view filling the window (with the padding inside it), holding an **eager**
vertical stack of `n` rows. Never scrolled. Nothing changes after the first frame.
Variant `lazy`: the stack is lazy (`LazyVStack` in both; MetalGraphics' `VList` is eager).

## s2-redraw: a small animation over a big static tree

Vertical stack, spacing 12, leading:

1. `Text("Redraw")`.
2. The dot track: a box `dotTravel + 12` wide, 12 high, holding a 12 pt accent circle at its
   leading edge whose x offset animates 0 → `dotTravel` (300), linear, `dotPeriod` (1 s) one
   way, autoreversing, forever, started when the content appears.
3. The bar: an accent rectangle 8 high, leading aligned, whose width animates 0 →
   `barMaxWidth` (300), ease-in-out, `barPeriod` (1.5 s) one way, autoreversing, forever.
4. A vertical scroll view taking the rest of the height, never scrolled, holding an **eager**
   vertical stack, spacing 2, of `n` stress rows. Stress row `r`: a horizontal stack, spacing 0,
   of `labelsPerRow` (8) texts `BenchData.label(row: r, column: c)`, each `labelWidth` (100)
   wide, leading, secondary label colour. Most of them lie below the window.

The stress rows never change, and each is memoised, as an app with static rows would do it:
`BenchImmediate` records each row in a `ui.memo` keyed by its row index and what it reads (the
font, the label count and width), so a frame copies the rows from the frame before instead of
recording and laying them out again; only the dot and the bar change from tick to tick. The
retained twin has no memo: its rows are built once anyway, and its render skips the rows out of
view (H2 of `docs/HotSpotsPlan.md`). Compare immediate s2 and s8 before 2026-12-11 with care:
those runs recorded every row every frame.

Variants: MetalGraphics `full` turns partial rendering off (`Graphics2D.partialRendering`).
SwiftUI `tuned` puts the stress rows in a view of their own with no inputs, marked
`.equatable()`, under `.drawingGroup()`.

## s3-animations: many animations

A grid of `n` squares, 40 per row, spacing `shapeSpacing` (6) both ways, from the top leading
corner of the padded content. Square `i`: `shapeSize` (16), corner radius 4. Each animates two
things together, ease-in-out, `BenchSpec.shapePeriod(i)` one way, autoreversing, forever,
started when the content appears:

- its y offset, 0 → `shapeTravel` (8);
- its fill, `BenchData.color(hue: Double(i) / Double(max(n, 1)))` → the same with `hue + 0.5`.

SwiftUI `tuned`: the grid under `.drawingGroup()`.

## s4-scroll: scrolling a long list

A vertical scroll view filling the window holding a **lazy** stack of `n` rows (the padding
inside the scroll view, around the stack). Every tick the driver sets the scroll offset to
`BenchSpec.scrollOffset(tick:contentHeight:viewportHeight:)` with
`contentHeight = n × rowHeight + 2 × padding` and the scroll view's own height as the viewport,
with no animation.

SwiftUI: `ScrollView` + `LazyVStack`, scrolled through `ScrollPosition`
(`position.scrollTo(y:)`). SwiftUI variant `list`: a `List` of the same rows (plain style, row
insets 0, no separators), scrolled with `ScrollViewReader.scrollTo(id, anchor: .top)` to row
`Int(offset / rowHeight)`, its nearest equivalent.

## s5-edits: keyed list edits

As s4's list (lazy, keyed by `row.id`), not scrolled. Every tick the driver applies
`script.next(count: rows.count)` from one `EditScript(initialCount: n)` to the rows, through the
framework's own incremental path (MetalGraphics: the `@State` array's insert, remove and move
methods; SwiftUI: mutating the array the `ForEach` reads), without animation.

## s6-fanout: one model write, many readers

A shared model (MetalGraphics `@Model`; SwiftUI `@Observable`) with one `Int`, `value`. A
wrapping grid of `n` cells, 10 per row, spacing 4: each cell is a 80 × 22 box with
`Text("\(index): \(model.value)")`, each cell a view or component of its own reading the model
itself. Every tick the driver adds 1 to `value`.

## s7-resize: live resize

A vertical scroll view, never scrolled, holding the form from `BenchData.form(elements: n)`:
sections in a vertical stack, spacing 16. A section: its title (headline weight), then its fields
in a vertical stack, spacing 8. A field: a horizontal stack, spacing 12, top aligned:
`label` (fixed width 100, secondary), a box with `value` (padding 4 × 8, a 1 pt separator-colour
border, corner radius 6, flexible width, at least 120), and `hint` (secondary, 12 pt, wrapping,
flexible width). Every tick the driver, **on the main thread**, sets every window's content size
to `BenchSpec.resizeWidth(tick:)` × `windowHeight`.

The two MetalGraphics UIs do not do the same text work here. The retained `HStack` splits spare
width evenly between equally flexible children (as SwiftUI does), so the hint wraps for most of
the 600–1200 pt sweep; the immediate layout gives growing children their ideal width first, so
its hint stays on one line except near 600 pt. s7's retained and immediate numbers therefore
measure different text work.

## s8-windows: several windows

s2 with `n` stress rows (memoised in `BenchImmediate`, as in s2), in `--windows` windows
(default 3) open at once. The first opens at launch; the others open as soon as the app has
finished launching, each cascaded 22 pt from the last so none is fully covered.

## s9-glass: frosted glass

A full-window background of vertical stripes, `stripeWidth` (24) wide, alternating
`BenchData.color(hue: 0.6)` and `BenchData.color(hue: 0.1)`, moving right at `stripeSpeed` pt/s
forever (a linear x-offset animation of one stripe period, `stripeWidth × 2` / `stripeSpeed`
seconds, repeating without reversing). Over it, `n` glass panels, `panelWidth` × `panelHeight`,
corner radius `panelCornerRadius`, in a wrapping grid (4 per row, spacing 16, padded 16), each
with `Text("Panel \(i)")` centred.

MetalGraphics: `.glass(.popover, in: .rect(cornerRadius:))`. SwiftUI: `.glassEffect(.regular,
in: .rect(cornerRadius:))`; SwiftUI variant `material`: `.background(.regularMaterial, in:
.rect(cornerRadius:))`.

## s10-rich: animated icons, shadows and transitions

A vertical scroll view (padding inside it) holding an **eager** vertical stack, spacing
`richSpacing` (8), of `n` cards, keyed by `row.id`, never scrolled. A card: full width,
`richRowHeight` (36) high, content inset `richInset` (10) either side, horizontal stack, spacing 8,
centred, `BenchData.rows(n)` data, over a `controlBackground` fill with corner radius 8 and a soft
shadow (radius `richShadowRadius` 4, y `richShadowY` 2):

1. A chevron, `richIconSize` (12) square, secondary label colour, turned open when active.
2. `row.title`, fixed width 120, leading.
3. `row.detail`, secondary label colour.

Two timed drivers, from the 60 Hz tick (`BenchSpec.richEdits`, `richSecond`, `richActive`):

- Every `richFlipPeriod` (1 s) the chevrons of one row in ten (`id % 10 == second % 10`) flip
  their `active` state, so a few icons animate at any time. MetalGraphics:
  `AnimatedIcon(.chevronRight, active:)`; immediate: `ui.animatedIcon(.chevronRight, active:)`;
  SwiftUI: `Image(systemName: "chevron.right")` rotated 90 degrees, `.animation(.spring,
  value:)`, its nearest twin (SwiftUI has no animated glyphs).
- Every `richEditPeriod` (0.5 s) one row is removed and one inserted, both at positions from one
  `RichScript(initialCount: n)` (seeded, the same sequence in every app), each with an opacity
  plus slide transition over `richTransition` (0.25 s). MetalGraphics: `.transition(.opacity
  .combined(with: .move(...)))` (it has no `slide`, so a move of the row's width, in from the
  leading edge and out past the trailing one) with the edit inside `withAnimation(.easeInOut)`;
  immediate: `ui.transition("row", .opacity.combined(with: .slide), duration: 0.25)` inside
  `ui.id(index: row.id)`; SwiftUI: `.transition(.opacity.combined(with: .slide))` with the edit in
  `withAnimation(.easeInOut(duration: 0.25))`.

Nothing else moves. The list is eager (not lazy) in all three, because a removed row has to be
recorded for its transition to play out.

## The immediate-mode app

`BenchImmediate` draws the same screens with `ImmediateUI` (`docs/ImmediateMode.md`): one frame
closure per window, taking every number from `BenchKit` as the other two do. Stacks, frames,
padding and fonts are the same; "eager" stacks record every row every frame, "lazy" ones use
`ui.list`, which records only the rows in view. Animations are worked out from the frame's time
(`ui.repeating`) with the retained UI's curves, which keeps the window drawing while they run, as
a running animation does in the other two. s4's driver sets the list's offset; s5's applies the
`EditScript` to a plain array the frame reads; s6's cells read the model's value when they are
recorded. Variants: `full` turns partial rendering off; `continuous` runs a frame every display
refresh, even with nothing changing (the textbook immediate-mode cost).

## The run, in every app

- First thing in `main`: `BenchRun.start(app:options:)` with `"metalgraphics"` or `"swiftui"`.
- `run.contentWillBuild()` where the root content first starts building.
- A `ThreadProbe` (`run.attachProbe`) on every thread that runs UI, role `.ui`, attached on that
  thread once its content is mounted: SwiftUI's main thread (`"main"`); each MetalGraphics
  window's thread (`"window-1"`, `"window-2"`, …). MetalGraphics also attaches one on its main
  thread, role `.host`, `"main"`.
- The scenario's step goes to the probe of the thread that should run it: the UI thread, except
  s7, whose step runs on the main thread. With several windows, every window's probe runs the
  window's own step (s8 has none: its animations run by themselves).
- `run.firstFrameDrawn()` when the first frame is done: MetalGraphics through
  `AutomationFrameStats.frameSink` → `run.recordFrame`, which calls it on the first drawn frame;
  SwiftUI from a run-loop observer, after the first commit that follows the root's `onAppear`.
- The run exits the process itself once it has written its result.
