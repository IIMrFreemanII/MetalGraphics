# Plan: hot spots, round 2

Status: built, except H9.3, H13.2–3, H15.1, H15.3 and the gated steps. H10 was built for text only. See [Results](#results).

## Goal

[HotSpotsPlan.md](HotSpotsPlan.md) (H1–H7) is built, except its three gated steps. This round
starts from a new profile of the retained and immediate UIs, taken after that work:
`results/profile-ri-20261211` (`profile_compare.py --apps metalgraphics,immediate --runs 1
--capture-seconds 8 --traces ""`, transparent windows). Its report is
`results/profile-ri-20261211/ProfileComparison.md`.

That profile names nine places where time still goes. This plan gives each one:
- its cause, from the captured stacks and the code (file:line as of commit 276cea0);
- the steps, from cheap to deep;
- the expected saving;
- how to prove it.

The numbering continues from the first plan, H8 to H16.

**Reading the numbers.** Almost every run in that profile sat on the efficiency cores (**E**).
- Times are UI-thread CPU per 60 Hz tick, in ms.
- An E time is measured on the efficiency cores and is several times what the performance cores
  take. Compare an E figure only with another E figure.
- s6 (immediate) and s7 (retained) ran on the performance cores.
- Allocations were not captured: that pass was cut off at the 20-minute budget.

| Hot spot | Scenarios | Now (UI CPU per tick, phase) |
| --- | --- | --- |
| H8 shaping text with contextual triggers | s6 | retained 3.47 text + 1.11 layout of 4.83 E; immediate 2.06 text of 2.61 |
| H9 immediate memo copies and the frame hash | s2, s8 | state, diffing: 0.71 of 1.50 E (s2), 2.86 of 5.44 E (s8) |
| H10 retained drawing of unchanged elements | s2, s8, s10 | build drawing: 0.49 of 0.83 E, 1.58 of 2.39 E, 1.79 of 2.36 E |
| H11 grid filing and reset, both UIs | all | `mapShapeBoundingBoxToGrid` is a top-5 leaf in 8 of 10 scenarios |
| H12 animated icons | s10 | retained `updatePoses` 433 samples; immediate `setHost` → `restyle` 1.12 state E |
| H13 retained scrolling | s4 | state, diffing: 0.67 of 1.76 E (immediate: 0.07) |
| H14 retained layout on resize | s7 | layout 1.62 + text 0.70 of 3.05 E (immediate: 0.17 + 0.11) |
| H15 per-frame canvas and grid size during resize | s7 | immediate encode, commit 0.80 E |
| H16 profiler readings | all | wrong leaf names, run-loop waits counted as work |

---

## Measuring

- **Where time goes:** `profile_compare.py --apps metalgraphics,immediate --scenarios <its
  scenarios>`, read with `swift run mgtrace phases` and `mgtrace stacks FILE --phase <phase> --top 8`.
  - Each profile run fits the 20-minute budget. Check `--dry-run` first and narrow with
    `--scenarios`, `--runs 1`, `--capture-seconds 8`, `--traces ""`.
  - Keep efficiency-core runs and mark them E; don't retry them.
  - Pass `--out` under `results/`. `--report-only` rewrites `docs/ProfileComparison.md` unless the
    report is copied out and the committed file restored.
- **Release micro-measures** carry most of the proof, because app runs are noisy:
  - `ImmediatePassBenchTests` and `ImmediateBudgetTests` (serially, in release);
  - `RetainedPassBenchTests`;
  - a new micro-measure where a step needs one, named in the step.
- **Benchmarks** (`Tools/bench/run.py`) run only when the user asks for them.
- **Tests:** the CLAUDE.md table, by what each step touches. `MetalGraphicsCore` (text,
  Graphics2D, the grid) means the whole suite (`python3 Tools/test.py`).

---

## H8 — Shaping text with contextual triggers (s6)

**Cause.** Every s6 label is `"\(index): \(value)"`.
- H1.3's fast path (`FastShapingTriggers`, `Sources/MetalGraphicsCore/Graphics/2D/Text/FastShaping.swift`)
  sends any label holding a trigger glyph to Core Text. A trigger is a glyph in the primary
  coverage of a lookup that can fire.
- In JetBrains Mono, `:` and `.` are triggers through `calt` chaining-context lookups, so every
  s6 label takes the full path.
- The value changes every tick, so the shaping cache (H1.1) misses too.
- Core Text then evaluates the font's GSUB: `OTL::GlyphLookups::SetLookupInRange`,
  `GSUB::ApplyLookups`, an introsort, and `CFRange` vectors. That is 72–79 % of the frame in both
  UIs.

A `:` between a digit and a space matches no `calt` rule in this font, so the substitution never
fires. The fast path refuses it only because the trigger set is static: it asks whether a glyph
*could* take part, not whether a rule *matches here*.

**Steps.**

1. **Split triggers by kind.**
   - When the trigger bitset is built, record for each trigger glyph whether every lookup that
     covers it is contextual (GSUB 5/6, GPOS 7/8, chained or not) and reached only through
     `calt`, `liga` or `rlig`-style default features.
   - Such a glyph is "conditional". Any glyph covered by a non-contextual lookup (single,
     ligature, multiple, alternate, pair positioning) stays an unconditional trigger, as now.
2. **Match contexts at the conditional triggers.**
   - For a run whose only triggers are conditional, evaluate at each such position the chain
     rules of the lookups covering it.
   - Formats 1 (glyph sequences), 2 (class definitions) and 3 (coverage per position) check
     backtrack, input and lookahead against the run's nominal glyphs.
   - When no rule of any covering lookup matches anywhere, the run is fast. Any match sends it
     to Core Text, as now.
   - The matcher only answers "does a rule match"; it never applies a substitution. The parsed
     rules are kept per font file and feature settings, alongside the bitset
     (`FontManager.fastShapingTriggers(for:)`).
3. **Keep a negative cache of contexts.** Key: a short hash of (lookup set, the glyph window
   that covers the longest backtrack and lookahead). Repeated labels then skip even the match.
   Only if step 2's matcher shows up in a profile.

**Saving.**
- s6 labels take the fast path: 0.27 µs per label against 4.0–4.2 µs (H1.3's micro-measure).
- Text in s6 should fall from 2.1 ms (immediate, P) to under 0.3 ms, and retained the same.
- Every label with a version number, a time (`12:30`), a ratio or a path segment benefits too.

**Risks.**
- **A wrong "no match" changes glyphs.** `FastShapingTests` already compares the fast path with
  Core Text field for field over a corpus. Add to that corpus strings that sit near every
  conditional trigger's real contexts in JetBrains Mono: `::`, `:=`, `..`, `...`, `.=`, `x:`,
  `a.b`, `1.5`, `12:30`, `-->`. Run it in every bundled weight.
- Skipped lookups (`ignoreMarks` and the other lookup flags) change which glyphs count as
  context. The matcher must apply `lookupFlag` as GSUB does, or treat any lookup with flags it
  does not model as unconditional.
- Any table it cannot parse makes every trigger unconditional, as now.

**Tests.** `FastShapingTests` (extended corpus), `ShapingCacheTests`, `TextPlacementGoldenTests`,
then the whole suite.

---

## H9 — Immediate memo copies and the frame hash (s2, s8)

**Cause.** `ui.memo` (H3.2) copies a static row's nodes from last frame instead of recording
them, but each copy carries a fixed cost.
- `copyMemo` / `copyNodes` (`Sources/ImmediateUI/Widgets/Memo.swift:282`, `:341`) make five
  side-column copies, an arena append, two text-moving loops and 19 node-column copies
  (`copyRange`), then rebase the indices in one pass. That happens for each memo.
- A stress row is about five nodes, so the per-call overhead (capacity checks, column headers,
  small `memmove`s) outweighs the bytes copied.
- s8 does that for 500 rows in 3 windows every frame:
  - `copyNodes` self time: 1,229 samples;
  - `_platform_memmove`: 662;
  - `_platform_strchr`: 698 (a mis-named short-copy routine, see H16);
  - `copyMemo`: 484.
- `hashFrame` (`Sources/ImmediateUI/Frame/Draw.swift:650`) then hashes every node again
  (205–323 samples). Its only use is `needsRender` (`ImmediateContext.swift:456`, `:489`), which
  is always true while anything animates, as the dot and bar in s2 and s8 do.

**Steps.**

1. **One reservation per copy.**
   - `Nodes` gains `appendUninitialized(count)`, which grows every node column once and returns
     their base pointers.
   - `copyNodes` copies each column with one `memcpy` into those pointers and fuses the rebase
     loop with nothing else.
   - Side columns and the text-moving loops are skipped when their range is empty (most rows
     have no metas, images or effects).
   - Micro-measure: `rows-10k-memo` record, in `ImmediatePassBenchTests`.
2. **Batch adjacent copies.**
   - A copy doesn't run at once. It extends a pending batch when:
     - its old node range starts where the batch's ends;
     - its side-column and arena ranges are also contiguous;
     - its parent is the batch's.
   - The batch is copied as one range (one `memcpy` per column, one rebase pass) when it is
     flushed. A flush happens at the next `ImmediateContext.append`, `close()`, `recordMemo`, or
     `endFrame`, or when a copy does not extend it.
   - Linking stays as now: each root of the batch becomes a child of the open container.
   - Debug builds assert there is no pending batch wherever `nodes.count` is read outside those
     points.
   - With this, the 500 rows of an s8 window become one copy per window.
3. **Skip the frame hash when the frame is known to change.**
   - When an animation, a transition or a `requestFrame` asked for this frame and its content
     reads time, `needsRender` is already true. Set a flag and skip `hashFrame`.
   - A frame woken only by input or a model write still hashes.
4. **Later: carry memo hashes.** Each memo keeps the hash of its range with rects relative to its
   root. A copied range adds that hash and its root's offset instead of rehashing its nodes, so
   input-only frames hash in proportion to what was recorded. Only if step 3 leaves `hashFrame`
   visible.

**Saving.**
- Steps 1–2 should take s8's state and diffing from 2.86 ms E to under 0.5, and s2's from 0.71
  to about 0.15.
- Step 3 removes the 0.2–0.3 ms of hashing in animated frames.

**Risks.**
- Step 2 defers writes. Anything reading the node columns between a copy and its flush would
  see the batch missing. The flush points above cover the recording API; the debug assertion
  catches the rest.
- Hover, press and focus in a row stop its memo from copying (unchanged); batches just break
  there.
- Step 3 must not skip the hash when the frame was asked for but nothing visual moves (a
  timer that only polls). Only frames asked for by a running animation or transition count.

**Tests.** `ImmediateMemoTests` (a batch broken by a recorded row, by a hovered row, by a
different parent, nested scroll), `ImmediateBudgetTests.testMemoisedRowsAllocateNothing`, the
release budgets, `ImmediateStorybookTests` story tests, smoke.

---

## H10 — Retained drawing of unchanged elements (s2, s8, s10)

**Cause.** H2.2 skips what lies off screen. Every visible element is still drawn again every
frame, though almost none changed:
- `Text.render` → `Graphics2D.appendText` builds each glyph again (position, size, UVs, colour,
  hash);
- `fileShapes` files each one into the grid again (H11);
- in s10, 200 cards draw their text and shadows again around 200 moving chevrons.

This is now retained s2's, s8's and s10's largest phase (59–76 %). It is the first plan's gated
step H2.3 together with H7.4; the exclusivity work it waited for is done.

**Steps.**

1. **Record what each element drew.**
   - Graphics2D keeps last frame's shape arrays (double-buffered: `beginFrame` swaps instead of
     clearing).
   - An element's `render` is bracketed by `Graphics2D.beginBlock()` / `endBlock()`. These
     return the element's spans: a start and count per shape type, plus its `drawLog` span and
     its first depth.
   - `UIContext` stores each paint entry's spans for the frame.
2. **Replay an unchanged element.**
   - An entry may be replayed when all of these hold:
     - its element did not invalidate `.render` since last frame (a per-element frame stamp, set
       by the setters that invalidate `.render`);
     - its position and effect are the same;
     - its clip is the same;
     - the theme is the same;
     - it holds no time-driven drawing (animated icon, caret, spinner, chart, canvas).
   - Then `render` calls `Graphics2D.replay(spans, depthShift:)` instead of the element's
     `render`. It copies last frame's shapes of each type, their stored hashes and keys, and
     their `drawLog` entries with indices and depths shifted.
   - A replay is a `memcpy` per type and a shift per entry: no glyph is built and nothing is
     hashed.
3. **Coalesce runs.** Consecutive replayable entries whose spans are contiguous in last frame's
   arrays replay as one span (one copy per type). With 30 static rows in view, that is a handful
   of copies a frame.

**Saving.**
- Most of the drawing for s2 (0.49 E), s8 (1.58 E) and s10's static cards goes.
- The grid filing of replayed shapes stays (H11 makes it cheap).
- Expected: build drawing down by 60–80 % in those scenarios.

**Risks.**
- **Stale drawing.** Anything that changes how an element draws without invalidating `.render`
  shows stale output:
  - colours resolved from the theme (covered by the theme serial);
  - environment values read during render;
  - `paints` arrays shared by reference.

  `METALGRAPHICS_RENDER_VERIFY=1` gains a mode that draws every frame both ways and compares
  the shape arrays field for field.
- Depth: a replayed element must get the same depth order relative to its neighbours. Shifting
  by (new first depth − old first depth) keeps it, since an element's shapes take consecutive
  depths.
- Memory: one extra frame of shape arrays per window (a few MB at most in s8).

**Tests.** A new `RetainedReplayTests`, then everything:
- replay on and off draw the same pixels in the component goldens;
- an animated element next to static ones;
- a theme switch;
- a clip change;
- a scroll (positions change, so nothing replays);
- `RENDER_VERIFY` across the whole suite.

---

## H11 — Grid filing and reset, both UIs (all scenarios)

**Cause.** Every shape of every frame is filed into the 50-pt cells it covers.
- `GraphicsGrid2D.mapShapeBoundingBoxToGrid` (`Sources/MetalGraphicsCore/GraphicsGrid2D.swift:213`)
  walks the box with `StepSequence` in float steps. For each step it calls `remap`, `floor` and
  `isBetween` and skips repeats, then appends to that cell's own Swift array (`shapesPerCell[i]`).
- Most glyphs and small shapes fit in one cell, yet each pays the full walk and an `Array.append`
  with its uniqueness and capacity checks.
- `reset()` (:99) clears all about 550 cell arrays every frame, even in a scene of five panels.
- `updateBuffers` (:149) hashes and rebuilds every cell every frame, touched or not.

**Steps.**

1. **Integer cell ranges.**
   - Compute `x0…x1` and `y0…y1` once per shape with one `floor` each, clamped to the grid, and
     loop over integers.
   - When `x0 == x1 && y0 == y1`, file into that cell with no loop.
   - The cell assignment must equal the old walk's, the far-edge rule included. A test compares
     the two over random boxes, cell edges and NaN or huge boxes.
2. **Flat cell storage.**
   - Replace `[[FiledShape]]` with one `FiledShape` buffer laid out by cell: count per cell,
     prefix sums, then fill.
   - `fileShapes` already walks the draw log once in reverse. It walks it twice instead, the
     first time only counting.
   - No per-cell arrays, no per-append checks, one allocation that grows rarely.
   - `reset` becomes clearing the count array.
   - Only if step 1 leaves the filing hot, since it changes `updateBuffers` and the verify
     path's reading of cells.
3. **Touch only what changed.**
   - Keep the list of cells filed this frame and last frame.
   - `reset` clears those cells only.
   - `updateBuffers` rehashes and rewrites only cells in either list; the rest keep their hash
     and buffer rows.

**Saving.**
- The grid's share of build drawing (`mapShapeBoundingBoxToGrid`, `reset`, `updateBuffers`)
  falls by more than half in every scenario.
- The fixed cost of a light frame (s3, s9: about 0.1 ms E) mostly goes.

**Risks.**
- The cell a shape lands in decides what the GPU shades. A one-cell error drops a glyph at a
  cell edge. `METALGRAPHICS_GRID_VERIFY=1` (the first plan's H7.1) gains a check of the cell
  ranges against the old walk.
- The goldens catch any visual change.

**Tests.** `RendererFilingTests`, a new property test of cell ranges, the component goldens,
then the whole suite (MetalGraphicsCore).

---

## H12 — Animated icons (s10)

**Cause.** In `AnimatedGlyphPlayer` (`Sources/MetalGraphicsCore/Theme/AnimatedGlyphPlayer.swift`):
- **Immediate.** `ui.animatedIcon` calls `setHost` every frame (`Sources/ImmediateUI/Widgets/Images.swift:290`).
  - `setHost` (:179) ends in `restyle(animate: true)` (:439) whether or not hover or press
    changed.
  - `restyle` resolves every part's style (`resolve`, :408) and compares every property.
  - That is 1.12 ms E of state and diffing in s10.
- **Retained.** `AnimatedIcon.render` draws through `AnimatedGlyphPlayer+Draw.swift:16`, which
  calls `updatePoses` (:578) for every part on every draw.
  - Each part computes four `presented` values (:529). Each looks up an optional transition and
    an optional animation tuple holding a class reference (retain and release) and evaluates
    keyframes.
  - That is 433 samples, the second leaf of retained s10.

**Steps.**

1. **`setHost` returns early** when `hovered`, `pressed` and the click state are what they were
   and no pulse fired. It then skips `restyle` and only updates `now`.
2. **Poses only for moving parts.**
   - Keep a per-part "moving" bit, set when a transition starts or an animation is assigned, and
     cleared when it ends.
   - `updatePoses` recomputes only parts with the bit set. Other parts keep their pose, which is
     written once, when their computed style changes.
3. **No retain in the hot loop.** Store the running animation's keyframes as an index into the
   style's keyframe table instead of a class reference in an optional tuple, so `presented`
   reads plain values.

**Saving.**
- Step 1 removes almost all of the immediate s10's 1.12 ms E.
- Steps 2–3 cut the retained `updatePoses` by the share of parts that are static (most of a
  chevron's parts).

**Risks.**
- A hover that starts and ends in one frame, or a click detected on release, must still restyle.
  The early return compares the full input, including `hostPressed`.
- The bit must be cleared exactly when a transition or a non-looping animation settles,
  otherwise the pose freezes mid-motion. A test steps a pulse through to rest.

**Tests.** The animated-icon tests in `MetalGraphicsCoreTests` (player), the `AnimatedIcon`
story tests in both storybooks, the icon goldens.

---

## H13 — Retained scrolling (s4)

**Cause.** Positions are absolute. Each element class writes its own absolute position in
`calcPosition` (about 84 overrides), and render and hit-testing read them.
- One scroll tick runs `flushScrollPositions` (`UIContext.swift:588`) → `ScrollView.positionContent`
  (`ScrollView.swift:157`) → `layoutPosition` down the whole content.
- `LazyStack.calcPosition` places every built row: those in view plus up to 64 kept, each
  re-placed with all of its descendants. That is O(built rows × depth) a tick.
- Inside, `StackElement.calcPosition` (`Stack.swift:263`) calls `gatherLiveChildren` (:220).
  This refills two arrays and casts each child (`child is Spacer`: the `swift_dynamicCastClass`
  leaf), though `calcPosition` never reads `isSpacer`.
- Every moved element stamps its paint bounds, so `refreshPaintGroup` (`UIContext.swift:2092`)
  recomputes the bounds of every group in the content each tick.
- The hit grid is rebuilt in full on every scroll.

Immediate s4 costs 0.07 ms in the same phase, because its scroll offset is one value applied
when drawing.

**Steps.**

1. **Positioning without gathering.** `StackElement.calcPosition` iterates `children where
   !isLeaving` directly, with no array refills and no cast. If a role test is ever needed, it
   uses `roleBits`.
2. **Scroll by translation.**
   - The scroll view's content becomes an effect node whose translation is (offset positioned at
     − current offset). A scroll that mounts and unmounts no rows only changes that translation
     and invalidates `.render`.
   - Culling, clips and paint groups already apply effects, so paint-group bounds stay valid and
     nothing re-places.
   - The lazy stack's wanted range is computed from the new viewport (O(log n) through its
     prefix sums).
   - The full `positionContent` runs, setting the translation back to zero, when:
     - rows must mount or unmount;
     - the content holds a nested scroll view or lazy stack whose viewport depends on position;
     - a descendant has `positionsEveryPass` (the TextEditor).
3. **Hit-testing under the translation.**
   - The hit grid stores, per entry, the scroll translation in force when the grid was built.
   - `mapViewToGrid` and pointer routing subtract the current translation, so a scroll doesn't
     rebuild the grid.
   - Positions read by caret and IME rects, `GeometryReader`, popover anchors,
     `scrollTo(id)`, focus rings and drop targets go through one helper, `windowPosition(of:)`
     (layout position plus the enclosing scroll translations).

**Saving.**
- Step 1 removes the cast and array churn under positioning (about a fifth of s4's state phase).
- Steps 2–3 make a scroll tick between mounts cost a translation and a render. s4's state and
  diffing phase, 0.67 ms E, should fall below 0.15. Ticks that mount rows keep today's cost,
  minus step 1.

**Risks.**
- Step 2 changes the meaning of positions inside a scroll view between full passes. Every reader
  of an absolute position must go through `windowPosition(of:)`. Find them with a
  search for reads of `position`, `hitPosition` and `positionedOrigin` outside `calcPosition`.
- A verify switch, `METALGRAPHICS_SCROLL_VERIFY=1`, re-places in full after each translated
  scroll and compares every element's window position and the hit grid.

**Tests.** `HotSpotRetainedRound2Tests`, the ScrollView, LazyStack, Table and List tests, the
TextEditor tests (caret and IME rects while scrolled), `DemoTests`, `EditorTests`, then
`python3 Tools/test.py MetalGraphicsLibTests StorybookTests DemoTests EditorTests`.

---

## H14 — Retained layout on resize (s7)

**Cause.** Part of the gap is different work, not slower code:
- s7's rows hold a label, a value and a 12-word hint.
- The retained `HStack`'s `shareSpace` (`Stack.swift:160`) splits spare width evenly between
  the value and the hint, which are equally flexible. So the hint wraps over most of the
  600–1200 pt sweep, at a new width every frame.
- The immediate layout fills the growing children by their ideal size first, so the hint stays
  on one line except near 600 pt.

The rest is real cost in `Text.layout(width:)` (`Text.swift:425`):
- The width cache matches exact widths only. Line reuse (H4.3) compares breaks against the last
  4 kept widths (`shapedCapacity`, :95). A one-way sweep changes breaks and never comes back to
  a kept entry, so 10–20 hints shape and place each frame.
- Every wrapping hint calls `ShapingSource.lineBreaks` every frame.
- When the width grows, `fastLayout` runs the whole fast pass again to find the text still too
  wide, though a width below its ideal width can never be one line.
- Each field is measured several times per frame (at 0, at ∞, its share, then committed), each
  wrapper layer having its own `MeasureCache` (`ProposedSize.swift:66`).
  - Every lookup reads the layout generation through `ThreadState.current`
    (`pthread_getspecific`), which is the retain and release around it.
  - FlexFrame's bounds and Text's `source` and `resolvedScope` are still exclusivity-checked
    (`swift_beginAccess`).

**Steps.**

1. **Make the benchmark like for like.** Decide which stack behaviour is right, then make both
   benchmark apps lay s7 out the same way. Either give the retained hint the immediate layout's
   result (`.layoutPriority` or ideal widths), or document the difference in
   `Benchmarks/SCENARIOS.md`. Until then s7 compares different work.
2. **No fast pass below the ideal width.** `layout(width:)` skips `fastLayout` when `width` is
   less than the text's one-line ideal width (already cached). One line, no risk.
3. **Breaks as width ranges.**
   - Each kept layout stores the interval of widths over which its breaks hold:
     - from its widest line;
     - to the width at which the next word would fit on a line, from the break positions and
       word widths `lineBreaks` already found.
   - A width inside a kept interval reuses those lines with `align` and calls no `lineBreaks`.
   - During a sweep, a hint then breaks again only when a word crosses a line.
4. **Cheaper measuring.**
   - Read the generation once per layout pass and pass it down instead of calling
     `ThreadState.current` per lookup.
   - Mark FlexFrame's bounds and Text's `source` and `resolvedScope` `@exclusivity(unchecked)`.
     The first plan's H5 rule applies: window-thread-only state.
5. **Later: fewer probes.**
   - `shareSpace` skips the ∞ measure of a FlexFrame whose max is already known.
   - The commit pass reuses the measure pass's shares when the proposal is the same.
   - It touches stack semantics, so run it under `METALGRAPHICS_LAYOUT_VERIFY=1` across the
     suite. Only if steps 2–4 leave layout hot.

**Saving.**
- Step 1 alone may close most of the s7 gap.
- Steps 2–4 should take retained s7's layout and text from 2.3 ms E to under 0.6, with
  `lineBreaks` and placing gone from most frames.

**Risks.**
- **Step 3's interval must be exact.** Shrinking past a word's start, or growing past the first
  word of the next line, must break again. `TextPlacementGoldenTests` gains widths at ±0.5 pt
  around every break of its 54 layouts.
- Step 1 changes a scenario, so its old numbers no longer compare. Say so in `docs/Benchmarks.md`
  when it next runs.

**Tests.** `TextPlacementGoldenTests`, `ShapingCacheTests`, the layout tests with
`METALGRAPHICS_LAYOUT_VERIFY=1`, `RetainedPassBenchTests`, `MetalGraphicsLibTests`, StorybookTests.

---

## H15 — Per-frame canvas and grid size during resize (s7)

**Cause.** In `Graphics2D.swift`:
- `Graphics2D.canvas(width:height:format:)` (:1321) makes a new private texture whenever the
  drawable's size changes, so every frame of a live resize allocates a canvas and shades it in
  full (`needsFullDamage`).
- `fitGrid` rebuilds the grid on every cell-count change.
- Core Animation's new drawable per size (IOSurface creation) is the larger part of the immediate
  s7's 0.80 ms E of encode and commit. It isn't ours, but our two allocations add to it.

The blit allocation seen in `drawData` (`_xzm_malloc_large_huge`) is not a cost of normal
builds. It comes from the profiling build's per-pass counter sampling (`makeBlitEncoder`, :2372,
under `MG_PROFILER` while recording).

**Steps.**

1. **Canvas with slack.**
   - Allocate rounded up (to a multiple of 256 px) and reuse while the drawable fits.
   - Keep the logical size apart, in `canvasSize`.
   - Change the readers of `canvas.width` / `height`: the full-damage dispatch in `encodeFrame`,
     `dirtyRectSpan`'s pixels per point, the present-damage dispatch, and `damageStamps` sizing.
   - Force full damage on a change of logical size, since `texture !== lastTarget` no longer
     catches it.
2. **Grid with slack.** `fitGrid` keeps a larger grid and a logical cell count, rebuilding only
   when the window outgrows it.
3. **Profiling builds: one GPU timestamp per frame for the present blit.** It was a counter
   attachment per pass, so captures stop paying an allocation the plain build never pays.

**Saving.**
- No allocations per resize frame from our side.
- The full-damage shading of a resize frame stays, since the drawable is new anyway.
- A small share of s7's encode and commit.

**Risks.**
- A reader left on `canvas.width` shades or presents the slack. The resize goldens and a test
  that resizes by 1 px steps and compares pixels with a fresh canvas catch it.

**Tests.** Graphics2D and partial-rendering tests, the resize tests in `DemoTests`, the whole
suite.

---

## H16 — Profiler readings

**Cause.** Two problems make profiles misleading:
- **Wrong leaf names.**
  - `Symbolicator` (`Sources/ProfilerModel/Symbolicator.swift`) resolves addresses with `atos -o
    <dylib path>` once the app has exited.
  - For dylibs in the shared cache that file has only exported symbols, so every private kernel
    trap takes the nearest export's name: `mach_timebase_info_trap`,
    `host_request_notification`, `proc_get_dirty`, `thread_get_exception_ports`.
  - These are run-loop waits, `nextDrawable`, IOSurface calls and the bench's own `ThreadProbe`.
    They top the leaf lists in eight scenarios and sent this investigation looking for
    `mach_timebase_info` callers.
  - `_platform_strchr` under `copyNodes` is likely the same mistake for a short-copy routine.
- **Run-loop waits counted as work.**
  - The sampler marks a thread waiting only when its state is not `TH_STATE_RUNNING`.
  - A run loop polling `mach_msg` is "running", and its leaf sits about four frames under
    `__CFRunLoopServiceMachPort`.
  - `Phases.runLoopReach = 3` (`Sources/ProfilerModel/Phases.swift:130`) misses it, so it lands
    in "other".

**Steps.**

1. **Name kernel leaves honestly.** In `Symbolicator.store`/`clean` (:155, :169), any address in
   `libsystem_kernel.dylib` resolved offline is named `kernel trap (libsystem_kernel)`. A name
   resolved live (`atos -p`) is kept.
2. **Run-loop reach.** Raise `runLoopReach` to 5, or classify any `mach_msg*` leaf chain under a
   run-loop frame as `.runLoop`. Re-record `PhaseTests` fixtures where the phase moves.
3. **Later: real names offline.** At record time, store the dyld shared cache's UUID and slide.
   Resolve cache addresses from the cache's local symbols when the same OS build is reading the
   capture.

**Tests.** `PhaseTests`, `CaptureTests`, a `Symbolicator` test with a recorded kernel address.

---

## Order

Each group is one PR with its tests and a before/after profile of its scenarios.

| # | Group | Steps | Touches | Risk |
| --- | --- | --- | --- | --- |
| 1 | Profiler readings | H16.1, H16.2 | ProfilerModel | low |
| 2 | Quick wins | H12.1, H13.1, H14.2 | Core (player), Lib (stack, text) | low |
| 3 | Grid ranges | H11.1, H11.3 | MetalGraphicsCore (whole suite) | medium |
| 4 | Memo copies | H9.1, H9.2, H9.3 | ImmediateUI (budgets) | medium |
| 5 | Measuring and breaks | H14.1, H14.3, H14.4 | Lib, benchmarks | medium |
| 6 | Icon poses | H12.2, H12.3 | MetalGraphicsCore | medium |
| 7 | Contextual triggers | H8.1, H8.2 | MetalGraphicsCore (text) | high: glyph identity |
| 8 | Canvas and grid slack | H15.1–H15.3 | MetalGraphicsCore (renderer) | medium |
| 9 | Scroll by translation | H13.2, H13.3 | MetalGraphicsLib | high |
| 10 | Replay unchanged drawing | H10.1–H10.3 | Core + Lib | high |
| 11 | Gated | H8.3, H9.4, H11.2, H14.5, H16.3 | as above | measured first |

**Sequencing:**
- Group 1 goes first: the rest is measured with it.
- Groups 2 and 4 are independent of each other and of 3.
- Group 3 goes before 10, since a replayed shape is still filed and filing should be cheap first.
- Groups 7, 9 and 10 go last among the built ones. Each needs the cheaper steps measured, to
  know it is still worth its risk.

---

## Not in scope

- Core Animation's drawable and IOSurface work during resize, and the GPU itself: earlier traces
  put our GPU work under 2 ms per tick.
- SwiftUI: this round profiles only our two UIs.
- Turning ligatures off: JetBrains Mono keeps them by design (TextFont.swift); H8 works around
  their cost without changing a glyph.
- The benchmark runner's efficiency-core handling (kept runs marked E). A runner mode that keeps
  them in the report instead of listing them as invalid is a separate change.

## Open questions

- **H14 step 1:** which split of spare width is right for the retained `HStack`: SwiftUI's
  (equal shares among equally flexible children, today's) or the immediate layout's (ideal
  first)? The benchmark should follow the library's intended behaviour, not the other way round.
- **H10:** is a per-element render stamp enough, or do elements read environment values at
  render time that change without invalidating `.render`? The verify mode answers it on the
  suite.
- **H13 step 2:** an effect node per scroll view, or a dedicated scroll translation in
  `UIContext`? An effect node reuses culling and clipping as they are. A dedicated translation
  avoids turning every scroll view into an effect node, at the cost of teaching culling about it.

---

## Results

Built on one branch, `perf/hot-spots-round2`, one commit per group.
- The final profile is `results/profile-final-20261211`, with the same settings as the baseline:
  every scenario, `--runs 1 --capture-seconds 8 --traces ""`, transparent windows.
- Nearly every run in it landed on the efficiency cores again (**E**), so it is compared E with E.
  s7 retained ran 77 % on the performance cores but is still marked E.
- The 20-minute budget cut the capture pass at its last run, immediate s10. The plain pass's
  repeats of E runs used the time. That s10 figure is the capture's own.

### What was built

| Step | What | Measured |
| --- | --- | --- |
| H16.1, H16.2 | libsystem_kernel leaves resolved offline are named `kernel trap (libsystem_kernel)`; `runLoopReach` 5 | s4 leaves read `kernel trap`, not a wrong symbol |
| H12.1, H13.1, H14.2 | a host that stays as it was skips `restyle`; `StackElement.calcPosition` without gathering live children; no fast pass below a one-line text's ideal width | in the totals below |
| H11.1, H11.3, H15.2 | integer cell ranges with a one-cell path; `reset` clears touched cells only; the grid reuses its cell buffer across resizes | the old float walk skipped cells at range edges; the new set is a superset (`GridFilingTests`) |
| H8.1, H8.2 | conditional against unconditional triggers, contexts matched at the conditional ones | fast-path share of the corpus 53 → 57 %; `"12: 345"`, `"0: 1"`, `"1.5"` stay off Core Text |
| H12.2, H12.3 | only moving parts' poses are recomputed; animations as plain slots | 10k `updatePoses` 1.2 → 0.05 ms |
| H14.1, H14.3, H14.4 | breaks held over the width interval that gives them; layout generation read without ARC; s7's like-for-like note in `Benchmarks/SCENARIOS.md` | `lineBreaks` calls over the s7 sweep 319 → 164; layout 207 → 192 ns per element |
| H9.1, H9.2 | adjacent memo copies as one batch, one reservation per copy | `rows-10k-memo` record ~37 → 12.2–13.3 ns per node |
| H10 (text) | an unchanged `Text` of 16 glyphs or more copies last frame's glyphs | a 30-glyph scene's walk −34 %; short labels unchanged (below) |

### By scenario (UI CPU per tick, ms at 3 GHz, all E)

| Scenario | Retained before → after | Immediate before → after | Where |
| --- | --- | --- | --- |
| s2-redraw | 0.825 → 0.939 | 1.504 → 1.164 | immediate state, diffing 0.713 → 0.355 (H9); retained build drawing 0.49 → 0.52, noise |
| s4-scroll | 1.764 → 1.714 | 0.948 → 0.940 | retained state, diffing 0.669 → 0.583 |
| s6-fanout | 4.827 → 1.751 | 2.610 (P) → 1.005 | text 3.470 → < 0.001 and 2.055 → < 0.001 (H8) |
| s7-resize | 3.047 → 2.554 | 1.942 → 1.386 | retained layout 1.619 → 1.232, text 0.699 → 0.538 (H14); immediate encode 0.798 → 0.483 (H15.2) |
| s8-windows | 2.386 → 2.416 | 5.442 → 4.323 | immediate state, diffing 2.860 → 1.709 (H9) |
| s10-rich | 2.356 → 2.170 | 2.827 → 2.345 | retained build drawing 1.788 → 1.597 (H12); immediate state 1.120 → 0.860 (H12.1) |

The immediate s6 baseline ran on the performance cores; the E figure after it is still 2.6× lower.

Release micro-measures on the final branch (`PRINT_BUDGETS=1`, ns per element or node):
- retained `redraw`: layout 172–180, walk 21–23, draw 54–56;
- immediate `rows-10k`: record 47.4, layout 21.6, hash 8.6, draw 88.3;
- `rows-10k-memo`: record 12.2, layout 5.8, hash 8.6, draw 87.6.

### What changed from the plan

- **H10 was built for text only.**
  - The plan replayed whole elements by spans. That needed a per-element render stamp on every
    `.render` setter, and an audit of every element that reads time or the environment at
    render time.
  - Text glyphs are most of "build drawing". A text's glyphs are decided by a key it can compute
    in full: layout version, position, resolved colours, scale, pixel density, window height,
    renderer. So the text path needs no audit, and `METALGRAPHICS_REPLAY_VERIFY=1` builds every
    copy again and compares it. The retained suites pass under it.
  - Shadowed, blurred and decorated text is always built.
  - **Gated at 16 glyphs.** Interleaved in one binary, replaying every short label made the
    redraw bench's walk about 0.5–1 ns per element slower: a 5-glyph label costs less to place
    than to key.
  - So retained s2 and s8, whose rows are short labels, gain nothing from it. That drawing is
    filled shapes and short glyph runs. Element replay (the plan's H10.1–3) is still the way
    to cut it, at the risk the plan names.
- **H13.2–3, scroll by translation: not built.**
  - After H13.1, retained s4 measured 0.30 ms per tick on the performance cores, 0.098 of it
    state and diffing (`results/profile-s4-after`).
  - The translation saves at most that 0.1 ms per scrolling frame. It changes how every caret,
    input-method rect, popover anchor and hit test under a scroll view finds its position.
- **H15.1, canvas with slack: not built.** It needs every kernel and the present blit to map
  pixels through a sub-rect of a larger canvas, for one texture allocation per resize frame.
  H15.2 already took the grid's share: immediate s7 encode 0.80 → 0.48 E.
- **H15.3: not built.** It affects only recording frames of profiling builds.
- **H9.3, skip the frame hash: not built.** No flag says "this frame reads time", and the hash
  is ~9 ns per node (`rows-10k` 8.6).
- **Group 11 (H8.3, H9.4, H11.2, H14.5, H16.3): not built in this round.**
  - H8.3 and H14.5 have nothing left to measure against: s6's text phase is gone, and s7's text
    is 0.54 E.
  - H11.2 is still due. After H11.1/3, `mapShapeBoundingBoxToGrid` is still the second leaf, after
    `kernel trap`, in most scenarios: 626 samples in retained s8, 153–168 in s2.
  - H9.4 and H16.3 are listed under Next.

### Open questions, answered

- **H14 step 1:** the benchmark keeps today's split, and `Benchmarks/SCENARIOS.md` says that the
  two UIs do different text work in s7.
- **H10:** for text, a stamp keyed on everything the glyphs are made from is enough, and the
  verify mode shows it on the suite. For whole elements it is still open.
- **H13 step 2:** moot, H13.2 was not built.

### Next

- Retained s2, s8 and s10 spend 55–77 % of a tick in build drawing: element replay (H10.1–3)
  is the remaining large saving.
- Immediate s8 still spends 1.7 ms E in state and diffing over three windows. Carrying memo
  hashes (H9.4) is the next step there.
- Grid filing is the top leaf of our own code in both UIs: flat cell storage (H11.2).
- `kernel trap` is the top leaf everywhere. Real names offline (H16.3) would say which kernel
  calls those are.

