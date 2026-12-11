# Plan: the hot spots the profile comparison found

Status: built, except the three steps gated on measurement (H2.3, H6.5, H7.4); see Results.

## Goal

[ProfileComparison.md](ProfileComparison.md) and the M6 section of
[UIProfileComparisonPlan.md](UIProfileComparisonPlan.md) name six places where our two UIs spend
their frame time, plus a seventh that both share. This plan gives each one:
- its cause, from the captured stacks and the code (file:line as of commit 7a58158);
- what to change, in steps from cheap to deep;
- what the change should save;
- how to prove the saving.

The aim is to make the cost of a frame follow the size of the change, not the size of the tree.
s2, a dot and a bar moving over 500 static rows, should cost about what the dot and the bar do.

## Measuring

Each step is measured before and after on its own scenarios. The table lists them; the commands:

- **Where time goes:** `profile_compare.py --scenarios <its scenarios> --runs 3`, read with
  `swift run mgtrace phases` and `mgtrace stacks FILE --top 10`.
  - Compare the times scaled to 3 GHz for points on the performance cores, and an **E** point
    only with another E.
  - Allocations per frame come from the allocations pass.
- **Regression:** `python3 Tools/bench/run.py --check` for anything that touches the frame
  (performance skill §7). Immediate changes must keep
  `ImmediateBudgetTests|ImmediatePassBenchTests` green in release, with no allocation in a
  steady frame.
- **Tests:** the CLAUDE.md table by what the step touches. `MetalGraphicsCore` (text, Graphics2D)
  means the whole suite.

Benchmarks run only when the user asks for them (standing rule), so every step's measurement is
an ask.

| Hot spot | Scenarios | Now (UI CPU per tick) |
| --- | --- | --- |
| H1 text shaping | s6, s7 | 2.1 of 2.8 ms (retained), 2.1 of 2.6 (immediate) |
| H2 retained render of static rows | s2, s8 | 2.2 ms E (s2), 5.9 ms E (s8) |
| H3 immediate rebuild of static rows | s2, s8 | 3.9 ms E (s2), 9.1 ms E (s8) |
| H4 retained layout on resize | s7 | 1.6 ms, 6,344 allocations a frame |
| H5 exclusivity checks | all | `swift_beginAccess` among the top leaves almost everywhere |
| H6 retained scrolling and edits | s4, s5 | 2.0 ms E (s4), 1.3 ms E (s5) |
| H7 shared: `Graphics2D.endFrame` | all | grid mapping, glyph hashing and per-cell sorts every frame |

---

## H1 — Text shaping

**Cause.** Shaping one label is one Core Text typesetter:
- `Text.layoutText` (Text.swift:472-481) builds a `ShapingSource` (TextLayout.swift:274-317): an
  `NSMutableAttributedString` and a `CTTypesetterCreateWithAttributedString` (:310).
- Any change to the text drops it (`runs` didSet → `styleDirty`, Text.swift:34-35, 256-264), so
  a label that changes every frame builds a typesetter every frame.
- Core Text then runs JetBrains Mono's default GSUB features, `calt` and `liga`. Nothing turns
  them off, and we keep them on purpose (TextFont.swift:15-16). That is the
  `OTL::GlyphLookups::SetLookupInRange` at the top of s6.

Nothing shares shaped text between labels. The immediate `TextCache`
(ImmediateUI/Frame/TextCache.swift:34-37) keeps finished layouts by (text hash, font, width).
But it never passes a `source`, so a new width for the same text shapes it again from scratch
(LayoutPasses.swift:493-503).

**Steps.**

1. **A shared shaping cache, one per thread.**
   - Key: (UTF-8 bytes, font key, scale, features).
   - Value: the shaping, independent of width. That means the `ShapingSource` (typesetter and
     faces), or better, the glyphs, advances and clusters per run it yields.
   - It lives in `CoreThreadState`, as the per-thread glyph cache does (CoreThreadState.swift:42).
   - Size: an LRU of a few hundred entries, evicted by frames unused, as `TextCache` is.
   - Retained `Text` and the immediate `measureText` both ask it before building a source.
   - Fan-out screens, where many labels show the same string, shape it once.
2. **The immediate UI keeps its source across widths.** It gets the source from step 1, so a new
   wrap width only breaks lines again, as in the retained UI.
3. **A fast path past Core Text** for one-line runs that need no substitution.
   - From the font's GSUB coverage, list the characters that can take part in a `calt` or
     `liga` lookup. In JetBrains Mono these are mostly operators: `-`, `>`, `=`, `!`, `<`, `|`,
     `&`, `:`, `.`, `/`, `*`, `+`.
   - A run with none of them maps characters to glyphs with `CTFontGetGlyphsForCharacters`.
     Advances come from the face's metrics, which in a monospaced face is one advance.
   - No typesetter, no attributed string.
   - Most labels (words, numbers) take this path.
   - Output must match Core Text glyph for glyph. A test compares the two over a corpus of words,
     numbers and code-like strings.

**Saving.**
- Step 1 makes repeated strings free.
- Step 3 cuts first-time shaping of plain text to a table lookup per character.
- Together, s6's 2.1 ms of text should fall below 0.3 ms in both UIs.
- Step 2 removes reshaping on resize in the immediate UI.

**Done (steps 1 and 2).** `ShapingCache` (TextLayout.swift) in `CoreThreadState.shapingCache`: 512 entries,
least recently used by a use counter, runs stored and compared on a hash hit.
`ShapingSource.shared(runs:scale:)` is what `shapeParagraph` (when it gets no source of its own) and the
retained `Text` ask. A shared source's `cutLines` hold lines that depend only on its string, so one
thread's texts can share it; `TextFont.systemFamily` changes flush every cache (`FontManager.facesGeneration`).
Step 3 is not done. Tests: `ShapingCacheTests`.

**Done (step 3).** `FastShapingTriggers` (FastShaping.swift) reads GSUB, GPOS and GDEF once per
font file and feature settings (`FontManager.fastShapingTriggers(for:)`) into a bitset over glyph
ids: the primary coverage of every lookup that can fire (features on by default, the face's own
settings such as `tnum` from `monospacedDigit()`, feature variations, orphan lookups, and what
each nests) and the GDEF marks. Opt-in features (`ss01`…, `cvXX`, `frac`, `zero`, `case`…) are
left out (`FastShaping.excludesOptInFeatures`): with them, nearly every JetBrains Mono glyph is a
trigger. A face with AAT tables, a legacy `kern`, a setting it cannot map or a table it cannot
parse is never fast. `fastLayoutText` takes one line of Latin, Greek, Cyrillic, punctuation and
symbols with no kerning, tracking, trigger or missing glyph, and builds the same `TextLayout` as
`place`; the core `layoutText` and the retained `Text` try it before any `ShapingSource` exists.
53 % of a generated corpus takes it in JetBrains Mono (words with `i`, `j`, `:` or `.` still go
through Core Text, by `ccmp`, `locl` and `calt`); SF and New York kern nearly every glyph and
never take it. Release: 0.27 µs per plain label against 4.0–4.2 µs through Core Text. Tests:
`FastShapingTests` (field-for-field equality with Core Text over the corpus, in every bundled
weight and in SF and New York).

**Risks.**
- Step 3 must never change a glyph. The trigger set is derived from the font, not hard-coded, and
  any face it cannot read falls back to Core Text.
- The cache costs memory: cap it and count it in `perf`.

---

## H2 — Retained render of static rows

**Cause.** In s2, `UIContext.render` (UIContext.swift:935-1087) walks every entry of
`paintOrder`, about 4,000 labels (8 per row × 500), every frame.

For each it calls `paintsOutside` (:917-931), which reads `Text.paintBounds`
(Text.swift:529-536). That reads `self.layout.lines.first?.baseline`, copying a `TextLine` with
two arrays, plus `fontScale` and `layout.size`.

Nothing skips a subtree that lies wholly outside the clip, and nothing replays the drawing of an
element that did not change. Every visible label appends its glyphs again (`Text.render` →
`Graphics2D.appendText`), and H7 then hashes and files them again.

**Steps.**

1. **Cheap bounds.** `Text` stores its paint extent (overhang, extent) whenever its layout or
   font scale changes. `paintBounds` becomes position plus two stored vectors, with no array
   copy. `render` takes the layout without copying it.
2. **Skip whole subtrees.**
   - `collect` already flattens the tree. It also records, for each container, the index in
     `paintOrder` where its subtree ends, and keeps the subtree's paint bounds once placed (the
     union of its children's, updated by `place`).
   - `render` tests a container's bounds against the clip and jumps to its subtree end when they
     miss.
   - This is the shape the code already uses for effects and clips: flat arrays with parent
     indices (performance skill §3).
   - In s2 the walk drops from about 4,000 labels to the 30 or so visible rows.
3. **Later: replay unchanged drawing.** An element that did not change since last frame copies
   its last frame's shapes instead of appending them again. This needs Graphics2D to take a
   block of shapes with its depths shifted (see H7), and a dirty flag per element, set by the
   same setters that invalidate `.render`.
   - Worth it only if steps 1–2 leave the visible rows' drawing significant.

**Done.** Step 1 (H2.1): `Text` stores `layoutFirstBaseline` and `layoutSize` in a `didSet` on
`layout`; `paintBounds` reads them and copies no `TextLine`. Test: `HotSpotRetainedTests`.

**Done (step 2).** `collect` records a `PaintGroup` for every element with two or more paint
entries: its range in `paintOrder`, the clip and effect it is drawn under, the effects pushed
inside it, and its bounds; `paintGroupHead[i]` is the outermost group starting at entry `i`. A
group holding a shadow, blur, effect, the dragged element or the drag preview, or a clip with no
clip above it, is never skipped. Bounds stay current by a stamp: `layoutPosition` stamps the
element and its containers up to the first already stamped (`ThreadState.positionMarkEpoch`), and
each render refreshes only stamped groups. `render` tests a group's bounds against its clip or
the window and jumps past it on a miss; it skips only what the per-entry rules would have culled
one by one, so no state differs. A 500-row list scrolled to the middle walks under 120 of about
2,000 entries, and a still frame refreshes no group. `METALGRAPHICS_RENDER_VERIFY=1` compares
the drawn sequence with a walk that skips nothing; `skipsPaintSubtrees` turns it off. Step 3 is
not done (see Results). Tests: `HotSpotRetainedRound2Tests`.

**Saving.** Steps 1–2 should bring s2 from 2.2 to about 0.3 ms (E) and s8 from 5.9 to about
1 ms. The work becomes proportional to what is on screen.

**Risks.** Subtree bounds must cover everything a subtree draws:
- shadows, blur and effects already stop culling (UIContext.swift:971, 1004) and must stop the
  subtree skip too;
- an overhang larger than its parent's frame needs the union, not the frame.

A debug check (`METALGRAPHICS_RENDER_VERIFY=1`, like the layout one) renders with and without
the skip and compares.

---

## H3 — Immediate rebuild of static rows

**Cause.** `ui.scroll` (ImmediateUI/Widgets/Containers.swift:96-108) records, measures, places and
draws every row every frame:
- Layout runs its four passes over all nodes (LayoutPasses.swift:51-58).
- `render` has no clip test (Draw.swift:56-69, 190-243). Every off-screen glyph is appended to
  Graphics2D and dropped only when it is filed into the grid (Graphics2D.swift:726-730).

`hashFrame` (Draw.swift:514-602) decides only whether to present. With anything animating, the
frame is drawn in full. The lazy `ui.list` (Widgets/Lists.swift:15-59) records only visible rows,
but s2 uses the eager scroll, as the retained s2 uses an eager `VList`.

**Steps.**

1. **Cull at draw time.** `render` tests each node's rect, clipped, against the current clip.
   When it misses and nothing in the subtree escapes its rect (no shadow, effect or overlay), it
   jumps to `nodes.end[i]`. This is one comparison per node and keeps the four linear passes.
   In s2 it removes most of the 1.9 ms of drawing and the matching share of H7.
2. **Memoised subtrees: `ui.memo(id, key) { … }`.**
   - When `key` (a hash the caller passes, such as the row's data) equals last frame's, the
     node range recorded inside is copied from last frame's columns (a memcpy per column, the
     text payloads included) instead of running the closure.
   - The range is marked clean, so layout reuses its sizes when the offered size is the same.
   - It is data-oriented: ranges of columns, no objects.
   - Rows of a static list skip record and layout entirely.
   - This is an opt-in API; the eager `scroll` stays as it is.
3. **The benchmark:** use `ui.memo` per row in s2 and s8, as a real app with static rows would,
   and say so in SCENARIOS.md. The retained twin gets the same in H2.

**Saving.** Step 1 takes s2 from 3.9 to about 2 ms (E). Step 2 takes recording and layout of
static rows (about 1.9 ms) close to zero, so s2 ends below 0.5 ms and s8 below 1.5 ms.

**Risks.**
- Step 2 copies node ranges whose indices shift: parent, end and payload indices are relative
  within the range and rebased on copy.
- Interaction state in a memoised row (hover, focus) still lives in pools by id, so it carries
  over. But a row whose look depends on hover must put the hover in its key; the docs say so.
- `ImmediateBudgetTests` gain a memo case: no allocation in a steady frame.

**Done (step 1).** `computeReach` (Draw.swift), one backward pass after layout and slides
(about 2 ns/node), sets two `NodeFlags` bits: `.escapes` (an effect, a stroke over 4 pt, text
outside its box, or a child outside its rect; a clipping node does not collect it) and
`.holdsDrawing` (an overlay, canvas, chart or animated icon at or under the node). `render`
skips to `end[i]` when neither is set, no effect is active and the rect, 3 pt larger, misses the
clip. Both bits are masked out of the frame hash. A caller that renders by hand without
`endFrame` never culls (`reachIsValid`). `rows-10k` draw: 152 → 56 ns/node with the pass on
(9,272 of 10,002 nodes culled); `ImmediatePassBenchTests` calls `render` by hand, so its budgets
do not include culling. Tests: `ImmediateCullTests` (pixel parity culled vs not, a shadow just
outside the clip, overlays kept).

**Done (steps 2 and 3).** `ui.memo(id, key:) { … }` / `ui.memo(index:key:)` (Widgets/Memo.swift,
`MemoKey` for allocation-free keys). A `Pool<MemoState>` keeps each memo's node range, side-column
slices, arena span and focus span from last frame. With the key unchanged, the range is copied
from `previousNodes`: one append per node and side column, the arena bytes moved, and one pass
rebasing parent, child, sibling, end and payload indices; its Tab ids and interaction slots are
kept alive. The closure runs instead when the key changed, when hover, press, focus or the
pointer is in the range (and the frame after), on any key or text input, on a theme change, when
its content animates, asked for a frame, or used state a copy cannot carry (overlays, rich text,
canvas, chart, icon, scroll, list, captures, theme scopes, focusables in a `keyScope`). Layout
keeps a clean copy's measured sizes when it is offered the same room, and moves its rects with
the root. `rows-10k-memo`: record 61 → 47 ns/node, layout 24 → 6; draw unchanged. A steady
frame allocates nothing (`ImmediateBudgetTests.testMemoisedRowsAllocateNothing`). Step 3:
BenchImmediate's s2 and s8 wrap each stress row in `ui.memo`, keyed by the row and what it reads
(Benchmarks/SCENARIOS.md says so). Tests: `ImmediateMemoTests`.

---

## H4 — Retained layout on resize

**Cause.** A live resize offers each label two new widths a frame (Text.swift:92-94). The
4-entry width cache (Text.swift:86-87, 410-426) misses every time, so `shapeParagraph`
(TextLayout.swift:319-395) breaks and places every line again. The typesetter is kept, so this
is not shaping.

`ParagraphShaper.place` (TextLayout.swift:473-555):
- looks up every glyph's metrics in a Swift dictionary through a thread-local read
  (`FontManager.glyphMetrics`, SDFFont.swift:214-217: the `__RawDictionaryStorage.find` in the
  profile);
- takes a lock per run for the face key (SDFFont.swift:178-183);
- bridges `CTLineGetGlyphRuns` to a Swift array (:474);
- grows `TextLine.glyphs` one append at a time (:528).

That is most of the 6,344 allocations a frame.

**Steps.**

1. **Glyph metrics by index.**
   - Each resolved face gets a flat `ContiguousArray<GlyphMetrics>` indexed by glyph id, with a
     sentinel for unresolved, filled on first use.
   - It lives per thread, as the glyph dictionary does now.
   - A lookup becomes a load. Every text layout in both UIs gains, including the immediate s7's
     0.25 ms of text.
2. **No needless allocation in `place`:**
   - read runs with `CFArrayGetCount`/`CFArrayGetValueAtIndex`;
   - `reserveCapacity` the glyph count of the line;
   - compute the run index once, not twice (:482, :505);
   - cache the face key per `CTFont` for the duration of the paragraph, so the lock is taken
     once per paragraph.
3. **Reuse lines when the breaks do not move.**
   - Before placing, collect the line breaks for the new width with
     `CTTypesetterSuggestLineBreak`, which is cheap.
   - If they equal the breaks of the nearest cached width, keep those placed lines and only
     align them again.
   - During a resize most new widths break the same way, so most frames place nothing.

**Done (steps 1 to 3).** Glyph metrics are read from `CoreThreadState.glyphTables` (pages of 256, NaN
sentinel); `place` reads runs as a CFArray, reserves glyphs, finds a run's index once and a font's face key
once per paragraph; `Text.layout(width:)` takes the breaks of a new width (`ShapingSource.lineBreaks`) and,
without a line limit, reuses the lines of a kept width that broke the same way, aligned again
(`TextLayout.align`). Tests: `TextPlacementGoldenTests` (digests of 54 layouts taken before the change),
`ShapingCacheTests`.

**Saving.** s7's retained layout should go from 1.6 ms to under 0.3 ms, and its allocations
from about 6,300 to tens.

**Risks.**
- Justified or centred text still needs aligning again; step 3 keeps that.
- A face with a huge glyph count (CJK fallbacks) gets an array sized to it: allocate lazily in
  pages of 256 glyphs.

---

## H5 — Exclusivity checks

**Cause.**
- Dynamic exclusivity checking is on in release, the Swift default. No target sets
  `-enforce-exclusivity` (Package.swift:10-13, 63-83).
- Every access to a stored property of a class that the compiler cannot prove exclusive costs a
  `swift_beginAccess` call.
- The hot ones:
  - `ImmediateContext`, a final class whose ~30 node columns are stored properties:
    - `append` makes 19 column appends through `self.nodes` (ImmediateContext.swift:487-527,
      Nodes.swift:402-433);
    - `render` reads the scratch-clip columns per node (Draw.swift:109-126, 270-317);
    - `measureText` reaches `self.textCache` and `self.fonts` (LayoutPasses.swift:472-487).
  - `Graphics2D`, a public non-final class: `appendText` appends a glyph to `self.glyphs` per
    glyph and reads `depth`, `size` and `theme` each time (Graphics2D.swift:1956-2023).
  - `GraphicsGrid2D`, non-final: `shapesPerCell` is mutated per filed shape
    (GraphicsGrid2D.swift:229-230).
  - Retained: `Text.render` reads `Graphics2D.size` through an access check per label.

**Steps.**

1. **Find the ceiling.** Build the release bench apps once with
   `-Xswiftc -enforce-exclusivity=unchecked` and profile s2, s6 and s10. That says how much
   step 2 can win at most.
   - Do not ship the flag. `unsafeFlags` in Package.swift would stop the package being used as
     a versioned dependency.
2. **Take the accesses out of the loops:**
   - `Graphics2D.appendText` reserves the line's glyph count once, then writes through
     `withUnsafeMutableBufferPointer` with `depth`, `size` and colour in locals.
   - `ImmediateContext.append`, `render` and the layout passes hoist the column base pointers
     they use into locals at the top of the pass, as `measure` and `distribute` already do
     (LayoutPasses.swift:73-76, 180-183).
   - The four scratch-clip columns `render` does not yet copy into locals
     (Draw.swift:20-22, 50) get the same treatment.
   - `mapShapeBoundingBoxToGrid` gets the cell arrays' storage once per shape.
3. **Mark `Graphics2D` and `GraphicsGrid2D` `final`.** Nothing in Sources, Tests or Benchmarks
   subclasses them at 7a58158. That devirtualises calls and lets the compiler prove more accesses
   exclusive.

**Saving.** Unknown until step 1 measures it. The profiles suggest 5–15 % of the UI thread in
the scenarios where it tops the leaves (s2, s8, s10).

**Risks.** Low. Pointer code must stay inside the passes that own the columns, and the budgets
tests guard it.

**Done (steps 2 and 3).** `Graphics2D` and `GraphicsGrid2D` are `final`. `appendText` reads
depth, scale and size once and swaps its arrays out of `self` for the call;
`mapShapeBoundingBoxToGrid` reads the grid once and takes the cell storage once per shape. In
ImmediateUI, `render`/`drawNode`/`popClips` keep the clip columns in a `DrawScan` value, and
`measure`/`measureText` and the id stack read their columns once. The immediate hoists are within
noise in `ImmediatePassBenchTests`. Step 1 (the ceiling) is measured separately.

**Measured (step 1).** `ImmediatePassBenchTests`, release, built with and without
`-enforce-exclusivity=unchecked` (`--scratch-path .build/unchecked`), median of three runs, ns/node:

| Scene | Pass | Checked | Unchecked | Change |
| --- | --- | --- | --- | --- |
| rows-10k | record | 60.7 | 38.4 | −37 % |
| rows-10k | layout | 23.3 | 21.4 | −8 % |
| rows-10k | draw | 110.8 | 83.0 | −25 % |
| rows-1k | record | 70.6 | 49.4 | −30 % |
| rows-1k | draw | 223.0 | 158.4 | −29 % |
| deep-1k | record | 62.7 | 37.6 | −40 % |
| deep-1k | draw | 100.2 | 63.0 | −37 % |

The ceiling is far above the 5–15 % guessed: a quarter to two fifths of recording and drawing is
access checks, while hashing and layout (pointer loops already) barely move. The flag is not
shipped (`unsafeFlags`). What is left is in `ImmediateContext.append`/`open`/`appendText` (each
`self.nodes.append` is an access) and in `Graphics2D`'s appends: the next step is
`@exclusivity(unchecked)` on those few stored properties, each one argued in a comment, or
record through a pointer taken once per frame.

**Done (step 4, the exemption).** `@exclusivity(unchecked)` on what a frame touches per node or
per shape:
- `ImmediateContext`: the node columns (this frame's and last), the container and id stacks, the
  pools, the draw and clip scratch columns, memo state, fonts, images, and the inputs widgets read
  (`size`, `input`, `frame`, `origin`, the hover, focus and key ids);
- `TextCache`: its table and columns, probed per text node per frame;
- `Graphics2D`: the shape arrays with their hashes and upload keys, the draw log, depth, clips,
  shadows, blur, size, theme, text foreground and pixel scale.

One comment per class argues it:
- each object belongs to one window's thread;
- no mutating method of these types runs a caller's closure that could reach the same property
  (`Column`, `Nodes`, `Pool`, `IDTable` take none; `fileShapes` walks `drawLog` in place and reads
  only the clips meanwhile);
- Swift begins an `inout` access only after evaluating the arguments.

Pointers hoisted once per pass were not needed on top: what stayed checked after the attributes,
found by counting `swift_beginAccess` calls per function in the release test binary, is per frame
or in branches the rows don't take (images, icons, charts).

Two limits:
- **The attribute covers only accesses compiled in the declaring module.** Another module
  reading `renderer.size` is still checked. An `@inlinable` getter compiled in the declaring
  module carries the unchecked access across, as `Graphics2D.halfSize` and
  `currentTextForeground` do (step 5).
- **Debug builds lose the check on these properties too.**

`ImmediatePassBenchTests`, release, median of three runs, ns/node, against the unchecked build
measured in the same sitting:

| Scene | Pass | Before | After | Unchecked ceiling |
| --- | --- | ---: | ---: | ---: |
| rows-10k | record | 61.4 | 46.1 | 37.0 |
| rows-10k | layout | 23.5 | 19.9 | 21.4 |
| rows-10k | draw | 112.2 | 87.6 | 80.9 |
| rows-10k-memo | record | 43.8 | 33.6 | 33.2 |
| rows-1k | record | 70.7 | 59.3 | 46.1 |
| rows-1k | draw | 229.8 | 197.1 | 155.9 |
| deep-1k | record | 62.7 | 49.6 | 38.4 |
| deep-1k | draw | 99.8 | 83.3 | 63.2 |

That is 45–100 % of what the global flag would win (most of it for the 10k rows and memoised rows, under half for rows-1k draw and deep-1k). The rest, with no runtime checks left on
those paths, is the code around the checks that the global flag lets the optimiser simplify.

**Done (step 5, the retained UI).** The same treatment for the retained passes, found by
counting checks per function and then sampling `RetainedPassBenchTests` (the redraw screen,
8,512 elements, timed per element in release):
- `UIElement`: mounted, leaving, hidden, container, role bits, stack axis, traits, placement,
  `positionsEveryPass`;
- `SingleChildElement.child`;
- `Frame`'s width, height, alignment and committed sizes;
- `StackElement.spacing`;
- `Text`'s layout caches (`shaped`, `narrowest`, `cut`, `narrowCut`, `ideal`), its resolved style
  and presented colour;
- `UIContext`'s paint-order, clip, effect and paint-group tables;
- `ThreadState`'s pass counters and scratch;
- in Core: `GraphicsGrid2D`'s cells (filing every shape) and `FastShapingState` (per label shaped).

`Text.render` reads the renderer through the new inlinable `halfSize` and
`currentTextForeground`. The argument is at the top of `UIElement`. Before / after / unchecked
build, ns per element:

| Pass | Before | After | Unchecked ceiling |
| --- | ---: | ---: | ---: |
| Full layout | 350.5 | 192.1 | 187.4 |
| Render walk | 27.3 | 20.3 | 20.4 |
| Draw (walk, filing, encoding) | 75.3 | 55.2 | 53.7 |
| The bar's frame (s2) | 130.6 | 136.3 | 130.7 |

That is 90–100 % of the ceiling. The bar's frame does not move even with checks off
everywhere: its cost is elsewhere. The grid change also helps immediate draw (deep-1k 83 → 70
ns/node).

---

## H6 — Retained scrolling and edits

**Cause, s4 (scrolling a lazy list of 10,000 rows).** Each 20 pt tick against 22 pt rows brings
new rows in.

- **Synchronous work at the write.** `ScrollView.scrollTo` (ScrollView.swift:155-170) runs, at
  the write itself and outside the frame:
  - `positionContent` (:133-149), which forces positioning through the whole content
    (UIElement.swift:311-334);
  - `LazyStack.calcPosition` → `build` (LazyStack.swift:326-354, 240-260), which creates,
    mounts and unmounts rows;
  - `sizeBuiltRows` and `place`.

  That is the 0.5 ms in the driver.
- **A full tree-order rebuild every tick.** Every mount and unmount, and `build` itself,
  invalidates `.treeOrder`. The next frame runs `collect` over the whole tree
  (UIContext.swift:1508-1594, 1620-1750):
  - up to ten dynamic casts per element (`swift_dynamicCastClass`), each followed by a registry
    dictionary lookup;
  - eight arrays reallocated with `Array(repeating:)` (:1574-1581).
- **Rows built fresh.** Only 256 retired rows are kept (LazyStack.swift:29, 265-278). With
  10,000 rows, most incoming rows are built from scratch, text shaping included.
- **The scroll indicator's fade-out restarts on every tick** (ScrollView.swift:295-310), so the
  animator never goes idle while scrolling.

**Cause, s5 (an edit every tick).**
- Every insert, remove or move dirties `LazyStack`'s index. The next layout rebuilds it over
  every row: a dictionary lookup per row for its length, and two prefix-sum trees
  (LazyStack.swift:152-165, 420-432).
- A move goes through the full `setItems` (`moveRows`, CodeGen.swift:754-755), which adds
  `Set(items.map(\.id))` and a loop over all built rows (LazyStack.swift:91-94).
- Every edit also invalidates `.treeOrder`, so a full `collect` follows.

**Steps.**

1. **Cheap fixes:**
   - `collect` reuses its eight per-rebuild arrays (`removeAll(keepingCapacity:)` then fill).
   - Each `UIElement` carries a bitmask of its roles (renderable, hittable, scroll, key,
     focusable, shadow, blur, theme scope, text style), set once at init. `collect` tests bits
     instead of casting, and casts only on a hit with `unsafeDowncast`.
   - The scroll indicator extends its fade deadline instead of restarting the animation.
2. **Deferred scroll positioning.** `setOffset` stores the offset and marks the content's
   position dirty. The frame positions it once, so several writes in a tick cost one pass and
   the driver's write costs nothing.
3. **An index without hashing.**
   - `LazyStack` keeps `lengthAt` in step with every insert, remove and move: a memmove of
     floats.
   - Its prefix sums are rebuilt from the array with no dictionary lookups, a pure pass over
     10,000 floats, about 10 µs.
   - A move gets its own incremental path in `LazyStack` and in the macro's `moveRows`, instead
     of falling back to `setItems`.
4. **Splice the tree order.**
   - With the subtree ranges from H2 step 2, a `LazyStack` that mounts or unmounts rows replaces
     only its own range in `paintOrder` and the other flat lists.
   - A row's entries are collected from the row alone. The whole-tree `collect` is kept for
     everything else.
5. **Later: reuse rows.**
   - A retired row is rebound to a new item instead of a new row being created, as table views
     reuse cells. The row's component takes the new item through the same path an `@State`
     change takes, and lays out again.
   - This removes element creation and most mounting while scrolling.
   - It is the largest change here and is planned last, behind steps 1–4.

**Done.**
- Step 1: `collect` reuses its eight arrays and tests `UIElement.roleBits` (computed once, bit
  15) instead of casting, `unsafeDowncast` on a hit. The scroll indicator holds its fade with
  a hold animation re-armed from `lastFlash`, so a scroll tick starts no animation.
- Step 3: `LazyStack.lengthAt` follows insert, remove and move; `rebuildIndex` is one pass
  over it. `LazyStack.moveRows(fromOffsets:toOffset:)` / `moveRow(from:to:)` move in place; the
  macro's `moveRows` calls them for `LazyVStack`, `LazyHStack` and `Table` (`Table.moveRows`
  forwards), and still rebuilds `VList`/`HList` whole.
- Tests: `HotSpotRetainedTests`.

**Done (steps 2 and 4).**
- Step 2: `ScrollView.setOffset` stores the clamped offset and queues the view once
  (`UIContext.scrollPositionPending`); `UIContext.flushScrollPositions()` positions each queued
  view once, in `update` before layout, and at the start of everything that reads positions
  (`routeScroll`, `routeFocus`, `routeDrop`, `rebuildHitGrid`, `ensureTreeOrder`).
  `scrollTo(contentRect:)` (so `ScrollViewProxy.scrollTo(id)`) and `scrollToVisible` flush at
  once. `contentOrigin` measures from the offset last positioned, so a read before a flush is
  consistent. A hover change after a write made outside the frame can come one frame later.
- Step 4: `LazyStack` splices its rows (`TreeRowSplicing`): while it builds or drops rows, a
  `.treeOrder` from inside it collects only its rows and rotates them into place in the paint,
  hit, effect and foreground lists and the paint groups, shifting the indices after them, with
  no allocation. Rows that add clips, shadows, blur, theme scopes, scroll views, key handlers,
  drop targets or focusables, or hold another lazy stack or the dragged element, fall back to the
  full `collect`. `METALGRAPHICS_TREE_VERIFY=1` rebuilds in full after each batch and compares
  every list; `METALGRAPHICS_TREE_SPLICE=0` turns splicing off. Step 5 is not done (see
  Results).
- Tests: `HotSpotRetainedRound2Tests`.

**Saving.**
- s4 from 2.0 ms (E) to about 0.8 with steps 1–4, and further with step 5.
- s5 from 1.3 ms (E) to about 0.5 with steps 1, 3 and 4.
- The driver's 0.5 ms moves into the frame and shrinks with step 2.

**Risks.**
- Splicing must keep paint order, hit order and focus order exactly as a full `collect` would.
  A verify switch (`METALGRAPHICS_TREE_VERIFY=1`) runs both and compares.
- Row reuse must reset per-row state (focus, hover, text selection) that is not part of the
  item.

---

## H7 — Shared: `Graphics2D.endFrame`

**Cause.** Both UIs pay this every frame anything changed:

- `beginFrame` clears every shape list (Graphics2D.swift:534-556), and every shape is appended
  again.
- `endFrame` (:828-883):
  - resets the grid (GraphicsGrid2D.swift:97-102) and hashes every clip again;
  - files every shape into every cell it covers (`mapToGrid`, :709-732;
    `mapShapeBoundingBoxToGrid`, GraphicsGrid2D.swift:185-236);
  - computes every glyph's content hash again, over seven fields (ContentHash.swift:79-90);
  - sorts every cell by depth with the standard library sort (`sortShapesByDepth`,
    GraphicsGrid2D.swift:104-115);
  - uploads every shape buffer in full.
- Only the GPU work is limited, by the per-cell hashes (dirty cells, `takeDamage`,
  Graphics2D.swift:1180-1200).

The sort exists because shapes are filed type by type (circles, squares, lines, glyphs, …). A
cell therefore holds several ascending runs of depth that must be merged into descending order.

**Steps.**

1. **File in depth order, sort nothing.**
   - Graphics2D appends one `(type, index)` entry to a draw-order log at every draw, since the
     depth counter already increments per draw (:206).
   - `endFrame` files shapes by walking that log backwards, so each cell receives its shapes
     topmost-first and the per-cell sort goes.
   - One extra 4-byte append per draw; the sort was the most-sampled grid function in s2, s4, s5
     and s10.
2. **Hash at append.** The glyph's content hash is computed where the glyph is built, from
   values already in registers, and stored next to it (one `UInt64` per glyph). `endFrame`
   reads it instead of hashing seven fields again. The same applies to the other shape types
   whose hash is costly (vectors, images).
3. **Upload only what changed.** Shape buffers are rewritten from the first changed index (the
   first index whose content hash differs from last frame's at the same index), not from zero.
   This needs step 2's stored hashes. It pays off where the prefix is stable, as in static rows
   drawn before a moving dot.
4. **Later, with H2 step 3 and H3 step 2:** blocks of shapes replayed from last frame carry
   their stored hashes and grid filings, so a replayed block is neither hashed nor re-filed.

**Saving.** Step 1 removes the sort, about 4–5 % of the UI thread in the light scenarios. Step 2
removes glyph hashing (169 samples of 2,900 in the immediate s2). Step 3 shrinks the memmove
(61 samples in s10).

**Risks.** The draw-order log must stay consistent with shadows, blur and clip pushes, which
also take depths. The GPU goldens (`ComponentGoldenTests`, the UI tests) catch any ordering
change.

**Done (steps 1 to 3).** Every append logs `type << 28 | index` (`drawLog`); `fileShapes` walks
it backwards, so cells fill topmost first and `sortShapesByDepth` is gone. Shapes of equal depth
(a text's glyphs and underline, an icon's layers) are filed in (type, index) order, as the old
stable sort left them; `METALGRAPHICS_GRID_VERIFY=1` checks every cell against the old sort in
debug builds, and the whole suite passes with it on. Glyph, image and vector hashes are stored at
append. Glyphs, images and vectors are uploaded from the first shape whose key (content hash,
depth, and the texture slot for images) differs from last frame's; a grown buffer is copied
whole. Circles, squares, lines and glasses are still copied whole (few, and their hashes leave
out bytes they upload). Tests: `RendererFilingTests`.

---

## Results

Built on `perf/hot-spots`: H1.1–H1.3, H2.1–H2.2, H3.1–H3.3, H4.1–H4.3, H5.1 (measured), H5.2–H5.3,
H6.1–H6.4, H7.1–H7.3. The whole suite passes with every debug check on
(`METALGRAPHICS_RENDER_VERIFY`, `METALGRAPHICS_TREE_VERIFY`, `METALGRAPHICS_LAYOUT_VERIFY`,
`METALGRAPHICS_GRID_VERIFY`), as do the release budgets and smoke for every app.

Measured in release tests (not in the apps):

| What | Before | After |
| --- | --- | --- |
| Immediate draw, `rows-10k`, with culling (H3.1) | 152 ns/node | 56 ns/node |
| Immediate record, `rows-10k`, memoised rows (H3.2) | 61 ns/node | 47 ns/node |
| Immediate layout, `rows-10k`, memoised rows (H3.2) | 24 ns/node | 6 ns/node |
| Shaping a plain label (H1.3) | 4.0–4.2 µs | 0.27 µs |
| Retained render walk, 500 rows scrolled to the middle (H2.2) | ~2,000 entries | < 120 entries |
| Exclusivity checks, immediate record and draw (H5.1) | — | 24–40 % of the pass |
| Immediate record / draw, `rows-10k`, hot properties unchecked (H5 step 4) | 61 / 112 ns/node | 46 / 88 ns/node |

**In the apps.** `profile_compare.py`, retained and immediate, 1 plain run of 4 s per point,
against the M6 run of the comparison (`results/profile-m6`, before any of this). UI CPU per
60 Hz tick, ms at 3 GHz; **E**: the run stayed on the efficiency cores, measured ms unscaled,
comparable only with another E and noisy (the clock there varies). Retained s2 and s8 are from a
second run after the fix below (`results/profile-hotspots-fix`), the rest from
`results/profile-hotspots`.

| Scenario | Retained before | Retained after | Immediate before | Immediate after |
| --- | ---: | ---: | ---: | ---: |
| s2 redraw | 2.5 E | 0.80 E | 4.1 E | 1.79 E (memoised rows) |
| s4 scroll | 2.0 E | 1.77 E | 1.1 E | 0.95 E |
| s5 edits | 1.3 E | 0.70 E | 0.5 E | 0.53 E |
| s6 fan-out | 2.8 | 2.84 | 2.6 | 2.67 |
| s7 resize | 2.6 | 1.85 | 0.9 | 0.64 |
| s8 windows | 7.1 E | 3.03 E | 9.1 E | 5.34 E (memoised rows) |

What the profile showed, and what was done about it:
- **Retained s2/s8, fixed.** The first after-run had retained s2 at 2.08 E, most of it in
  `Text.paintBounds` and `refreshPaintGroup`: the bar animating its width lays the stack around
  it out again in place each frame, and positioning an element stamped its whole subtree for a
  bounds recompute, so all 507 groups were recomputed every frame. An element positioned where
  it was now stamps only the path to it (`layoutPosition`, `markPaintBoundsMoved(_:subtree:)`);
  507 groups refreshed per frame became 3 (`testAContainerLaidOutAgainInPlaceRefreshesOnlyThePathToWhatChanged`).
- **s6, unchanged.** Every s6 label is `"\(index): \(value)"`, and `:` is a `calt` trigger in
  JetBrains Mono, so none takes the H1.3 fast path; the value changes every tick, so the shaping
  cache misses too. Text is still about 75 % of the frame, in Core Text's GSUB. This plan's s6
  estimate assumed labels without triggers. Covering it needs the chaining-context lookups of
  `:` and `.` evaluated (does the context around them match?), not just their coverage.
- **The top leaf everywhere is `swift_beginAccess`**, as H5.1 measured.

**Gated steps, decided:**
- H2.3 (replay unchanged drawing) and H7.4 (replay blocks): not now. Drawing the visible rows
  is now retained s2's largest phase (67 %, in `mapShapeBoundingBoxToGrid`, `fileShapes` and
  `appendText`), but the frame is 0.8 ms on the efficiency cores. Exclusivity checks come first:
  they are the top leaf of the same frames and cheaper to remove.
- H6.5 (reuse rows): not now. Retained s4 still spends 37 % in state and diffing, with
  `swift_dynamicCastClass` among its top leaves (rows built as they scroll in), so it may pay;
  measure again after the exclusivity work.

**Exclusivity, done (H5 step 4).** `ImmediateContext`, `TextCache` and `Graphics2D` skip the
runtime check on what they touch per node or per shape. In the release pass bench:
- immediate record −25 % (rows-10k, 61 → 46 ns/node);
- draw −22 % (112 → 88);
- layout −15 % (23.5 → 19.9).

That is 45–100 % of the global flag's ceiling; details under H5.

**Retained, done (H5 step 5).** On the redraw screen, in `RetainedPassBenchTests`:
- full layout 351 → 192 ns per element;
- the render walk 27 → 20;
- draw 75 → 55.

That is 90–100 % of the ceiling. The redraw bar's own frame is unchanged even with checks off
everywhere, so what is left of retained s2 is not exclusivity. Neither step has been re-profiled
in the apps.

## Order

Steps are grouped so each group is one PR with its tests and a before/after profile.

| # | Group | Steps | Touches | Risk |
| --- | --- | --- | --- | --- |
| 1 | Quick wins, retained | H2.1, H6.1 | MetalGraphicsLib | low |
| 2 | Quick wins, text placing | H4.1, H4.2 | MetalGraphicsCore (whole suite) | low |
| 3 | Renderer | H7.1, H7.2 | MetalGraphicsCore (whole suite, goldens) | medium |
| 4 | Immediate culling | H3.1 | ImmediateUI (budgets) | low |
| 5 | Shaping cache | H1.1, H1.2 | MetalGraphicsCore, ImmediateUI | medium |
| 6 | Exclusivity | H5.1 (measure), then H5.2, H5.3 | Core, ImmediateUI | low |
| 7 | Scroll and edits | H6.2, H6.3 | MetalGraphicsLib, ReactiveUI macros | medium |
| 8 | Subtree skip | H2.2, then H6.4 on top | MetalGraphicsLib | medium |
| 9 | Line reuse on resize | H4.3 | MetalGraphicsCore | medium |
| 10 | Text fast path | H1.3 | MetalGraphicsCore | high: glyph identity |
| 11 | Memoised immediate rows | H3.2, H3.3 | ImmediateUI, benchmarks | high |
| 12 | Replay and reuse | H2.3, H6.5, H7.3, H7.4 | everything | high |

Groups 1–4 are independent of each other and can run in parallel. Group 8 needs nothing earlier
but is the base for H6.4. Groups 10–12 go last: each needs the cheaper steps measured first, to
know it is still worth its risk.

## Not in scope

- SwiftUI's side: its AttributeGraph cost is the comparison's subject, not ours to fix.
- GPU time. The traces put our apps' GPU work under 2 ms per tick in every scenario traced.
  This plan is about the UI thread.
- Turning ligatures off. JetBrains Mono keeps them by design; H1 works around their cost
  without changing a glyph.

## Open questions

- **H1 step 1, what to cache:** whole `ShapingSource`s (simple: typesetters are reference
  types, but each holds an attributed string), or the glyphs per run they produce (more work,
  much smaller). Decide after measuring the cache's hit rate on s6 and in the Editor.
- **H3 step 2, the API:** `ui.memo(id, key)` with an explicit key, or a key hashed from the
  closure's captured values (not possible in Swift without macros). Default: explicit.
- **H6 step 5:** whether row reuse belongs in `LazyStack` or in the `@Component` macro's list
  support. Decide when steps 1–4 are measured.
