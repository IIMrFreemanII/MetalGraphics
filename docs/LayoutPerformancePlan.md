# Closing the gaps the SwiftUI benchmarks found

Status: phases 0–4 built (3 in two parts), and part of 5 (see "Progress" at the end). Each phase is
checked with `python3 Tools/bench/run.py --check` and the quick matrix (`docs/Benchmarking.md`).

[Benchmarks.md](Benchmarks.md) shows MetalGraphics well ahead on animations (4–9×), glass
(5–9×) and fan-out (2–3.6×), and behind wherever the tree has to be laid out again:

| scenario | MetalGraphics UI CPU / tick | SwiftUI | gap |
|---|---:|---:|---:|
| s4 scroll, 10k rows | 6.4 ms | 4.9 ms | 1.3× slower |
| s4 scroll, 100k rows | 12.5 ms | 5.0 ms | 2.5× slower |
| s5 keyed edits, 1000 rows | 5.2 ms | 2.5 ms | 2× slower |
| s2 small change over 500 static rows | 6.3 ms | 3.4 ms | 1.9× slower |
| s7 window resize, 200-element form | 60.7 ms | 4.9 ms | 12× slower, hitches every frame |
| footprint, an empty window | 288 MB | 24 MB | 12× larger |

The plan works on two levels. It removes the wasted work, so less runs. And it stores the data
that the hot passes touch the way those passes read it, so what still runs is cheap. The second
level is the data-oriented part, and the next section explains why it is needed here.

## What the profiles show

Release builds, each scenario sampled for 4 s on its window thread (`sample`).

**Where the frame goes, callees included:**

| scenario | where the frame goes |
|---|---|
| s4 scroll, 10k | 95 % in a full layout pass every frame. 72 % of it is `Text.shape` → `shapeParagraph`: Core Text builds an attributed string and a typesetter for rows that were shaped before. 19 % is `LazyStack.rebuildStarts`. |
| s4 scroll, 100k | 97 % layout. 68 % is `LazyStack.rebuildStarts`: a walk over all 100k items, twice per pass, each a dictionary lookup and a copy of the item. |
| s5 edits | 93 % layout, 86 % of it shaping the rows already on screen, again. |
| s2 redraw, 500 | 92 % layout, almost all of it the walk: `StackElement.layout`, `shareSpace` and `calcPosition` over 500 rows. Shaping is only 7 %. |
| s7 resize | 99 % layout, 97 % of it shaping. 43 % is building typesetters alone. |

**What the CPU does, by the function at the top of the stack:**

| scenario | ARC | exclusivity checks | struct copies | hashing | casts, generics | Core Text, CF | own code |
|---|---:|---:|---:|---:|---:|---:|---:|
| s2 redraw, 500 | **36.5 %** | **20.6 %** | 7.2 % | 0.5 % | 1.9 % | 1.6 % | 31.6 % |
| s4 scroll, 100k | 15.4 % | 5.3 % | 2.2 % | **28.5 %** | 8.3 % | 14.5 % | 24.4 % |
| s4 scroll, 10k | 7.6 % | 2.9 % | 4.2 % | 11.1 % | 4.1 % | **39.5 %** | 26.5 % |
| s5 edits | 5.9 % | 2.0 % | 2.5 % | 5.5 % | 2.0 % | **48.5 %** | 28.5 % |
| s7 resize | 4.1 % | 1.6 % | 2.9 % | 4.2 % | 0.6 % | **51.2 %** | 30.8 % |

The second table is what calls for a data-oriented design. In s2, a walk over a tree that
changes nothing, two thirds of the time is Swift's runtime and a third is layout logic:

- **ARC, mostly the slow path.** `swift::RefCounts::incrementSlow` and `doDecrementSlow` are
  the top two symbols. `UIElement.parent` is `weak` (`UIElement.swift:22`). A weakly referenced
  object gets a side table, and from then on every retain and release of it goes through that
  table. Every element with a child is weakly referenced, so the whole tree pays the slow path,
  and the walk retains and releases each element it visits.
- **Exclusivity checks.** `swift_beginAccess` and `swift_endAccess` run on every read or write
  of a class's stored `var` that the compiler cannot prove safe: `self.live`, `self.sizes`,
  `self.lengths` and `measureCache` on every element, in every pass.
- **Struct copies.** `Text.resolveStyle` copies a `TextEnvironment` (fonts, colours, paints)
  and compares it field by field, on every measure.
- **Dictionaries.** `LazyStack` finds each row's length by hashing its id (`lengths[item.id]`),
  100k times a pass.
- **Pointer chasing.** Each element is a separate heap object, so a walk jumps around memory
  through virtual calls (`calcSize`, `sizeThatFits` and `measure` on each).

Removing wasted work (shaping again, laying everything out) fixes s4, s5 and s7, where Core Text
dominates. s2, s6 and s8 are walks, and there layout's own logic is only a third of the cost.
The rest goes when the hot data lives in flat arrays indexed by integers, not in objects
reached through references.

## Data-oriented principles for this work

The library already does this for drawing: `effectOrder`/`effectParents` and
`clipOrder`/`clipParents` are flat arrays resolved parents-first in one linear pass
(`UIContext.rebuildTreeOrder`). The plan carries the same approach into layout, text and lists:

1. **Elements are handles to data.** A `UIElement` stays the API, and it owns its logic and
   its cold state. The state every pass reads lives in per-window arrays indexed by the
   element's node index: parent, dirty bit, last proposal, size, position and measure cache.
   The index is assigned when the tree order is rebuilt, as `effectOrder` is.
2. **Integers, not references, in hot loops.** Parents are `Int32` indices, styles are
   interned ids, and strings are referred to by an id or hash. A loop over indices retains
   nothing and needs no exclusivity checks, if it works on a buffer it owns
   (`withUnsafeMutableBufferPointer`) or on `@exclusivity(unchecked)` storage.
3. **Struct of arrays, in the order of the pass.** Tree order is parents first, so passes are
   forward (sizes bottom-up, positions top-down) over contiguous memory. Dirty flags are a
   bitset, so finding work is a scan of words.
4. **Batch by kind.** Collect what needs the same work, such as texts to shape or rows that
   came into view, into an array and process it in one loop. Large batches can then be spread
   over threads (Core Text shaping is thread-safe).
5. **Tables, not per-object caches.** Shaped text lives in a per-thread table keyed by
   (string, style id, width), with glyphs in a shared arena. Two rows showing the same string
   share one shaping, and a recycled row finds its text already shaped.
6. **Measure before and after each step** with the CPU table above. The goal is less time in
   ARC, exclusivity checks, copies and hashing, not just a lower total.

Everything stays behind today's API (`UIElement`, `calcSize`, the macros), and the phases
migrate in place. No phase is a rewrite that has to land at once.

## Phase 0: stop paying the runtime on every walk (s2, every scenario)

Small changes with broad effect. Do them first, so later measurements show the real costs.

1. **`parent` without a side table.** Children are owned by their parent, so the parent always
   outlives the reference. Make `UIElement.parent` `unowned(unsafe)`, cleared on unmount.
   Phase 3 then moves it to an index. Check that nothing else takes `weak` references to
   elements on hot objects (`LazyStack.context`, theme observers); those that must stay weak
   should point at something cold. This should remove most of s2's 36 % ARC.
2. **Exclusivity checks off the hot properties.** Mark the scratch arrays used in layout
   passes `@exclusivity(unchecked)`: `StackElement.live`, `sizes`, `lengths`, `minLengths`,
   `maxLengths`, `order`, `crossOffsets`, and `measureCache` and the layout fields on
   `UIElement`. Each is touched only by its own element on the window's thread. Make hot leaf
   classes `final`, so calls to them are direct.
3. **Iterate without retaining.** In `StackElement.layout` and `shareSpace`, `LazyStack` and
   `UIContext` passes, loop over `children` through a buffer pointer, not `for child in`, so
   each step does not retain and release the element.
4. **Intern text styles.**
   - A per-thread `TextStyleTable` maps a `TextEnvironment` to a `UInt32` id.
   - `Text` keeps the id of its resolved style and its scope's generation.
   - `resolveStyle` compares two integers instead of copying and comparing the struct, and
     resolves only when the scope changed.

Measure: s2 at 500 rows, expecting 6.3 → about 3 ms, with ARC and exclusivity under 15 % together.

## Phase 1: shape text once, in a table (s4, s5, s7)

1. **Collapse widths that change nothing.** Today `Text` keeps 3 layouts keyed by the exact
   size offered (`shapedCapacity`, `shape(for:)`). An `HStack` asks a flexible text for 4 sizes
   per pass (0, ∞, its share, its final width), so the entries are evicted in a cycle and
   every row is shaped again on every pass. Treat every width at or above the ideal width as ∞:
   then a text needs 2 entries, and it stays shaped until its text or style changes.
2. **A shaping table per thread, glyphs in an arena.**
   - `TextShapeCache` maps (string hash and length, style id, width class) to an entry. The
     width class is ∞ or the exact width.
   - The entry is a range in a glyph arena (one `[GlyphPlacement]` per thread, with
     line records as ranges into it), plus its size and the typesetter, kept for re-breaking.
   - `TextLayout` becomes a small value: an entry id, size, `fontScale` and flags. It no
     longer holds `[TextLine]` with `[glyph]` arrays, so no per-text allocation or ARC.
   - `Graphics2D.draw(textLayout:)` reads glyphs from the arena range.
   - Entries are evicted LRU by arena bytes, and a frame's entries are pinned while it draws.
3. **Re-break, don't re-shape.** A new width for a known (string, style) only breaks lines
   (`CTTypesetterSuggestLineBreak`, `CTTypesetterCreateLine`) on the kept typesetter. This is
   what s7 needs, since every width there is new.
4. **Shape in batches.**
   - Texts that miss the table during a pass are measured in one go, at the end of the
     pass's sizing or ahead of it, for rows built in `LazyStack.build`.
   - Over a threshold, such as launching s1 with 10k rows (869 ms), the batch is shaped in
     parallel over a few threads, and the results are installed on the window thread.

Tests:
- a counter of `shapeParagraph` calls: a row of `HStack { Text; Text }` laid out twice shapes
  each text once; another width that fits shapes nothing; two rows with the same string shape
  once;
- the arena reuses space after eviction (no growth over 10k scrolled rows);
- goldens unchanged.

Expected: s4 at 10k and s5 to about 2 ms, s7 down by more than half, and Core Text under 10 %
of a scroll frame.

## Phase 2: lists as arrays (s4)

1. **Find the per-frame layout pass while scrolling.** `ScrollView.setOffset` asks only for
   `.hitGrid` and `.render`, so something else asks for `.layout` on every scroll frame, likely
   the build-and-mount path for rows that come into view. Add a debug-only record of who asks
   for `.layout` (the caller's file and line, under `METALGRAPHICS_PROFILE`), and remove the
   cause. Goal: scrolling rows that keep their lengths runs no layout pass.
2. **Struct of arrays in `LazyStack`.**
   - `ids: [T.ID]` and `lengths: [Float]` by index, with NaN for unmeasured rows. The
     id → index dictionary is used only to find a row by id: `scrollTo`, insert and remove.
   - Row starts go in a Fenwick tree (binary indexed tree) over `lengths + spacing`. A
     measured row updates in O(log n), and "the row at offset y" is an O(log n) descent.
     `rebuildStarts`, an O(n) walk run twice per pass, goes away.
   - Unmeasured rows count as the running estimate. The tree stores measured rows' deviation
     from the estimate, so a new estimate is one multiply, not a rebuild.
   - Rows are visited by index in hot loops, so `T` items are not copied.
3. **Rows that come into view are a batch.** Building rows collects the new ones. Their texts
   are shaped through phase 1's batch, they are sized once, then placed. Rows already built
   are not sized again unless they are dirty (phase 3), or their cross proposal changed.

Tests:
- in `UIHarness`, scrolling a 100k-row `LazyVStack` for 50 frames runs 0 layout passes once its
  rows are measured;
- a row coming into view calls `calcSize` on that row alone;
- the Fenwick tree against a plain prefix sum, with random edits (property test).

Expected: s4 at 100k the same as at 10k, both under SwiftUI's 5 ms, with hashing under 2 %.

## Phase 3: incremental layout on a per-window layout store (s2, s5, s6, s8)

The largest change. It changes the layout contract, so it gets its own PR and a careful review.

1. **`LayoutStore`.** It is per `UIContext`, rebuilt with the tree order (`rebuildTreeOrder`
   already walks every element and assigns order). Arrays indexed by node:
   - `parent: [Int32]` and `subtreeEnd: [Int32]` (the tree in pre-order: a node's subtree is
     `index ..< subtreeEnd[index]`);
   - `dirty: Bitset` and `boundary: Bitset`;
   - `proposal: [ProposedSize]` and `size: [float2]`, as of the last pass;
   - `localOrigin: [float2]` and `origin: [float2]`;
   - the measure cache entries, today the `MeasureCache` in each element.

   Each `UIElement` keeps its `nodeIndex`. Its virtual `calcSize`/`sizeThatFits` stay the
   source of layout logic, and the state they produce lands in the store.
2. **Marking.**
   - `context.invalidate(.layout, from: element)` sets the element's dirty bit and walks
     `parent` indices up, stopping at a node already marked or at a boundary. That is an
     integer walk, with no weak loads.
   - The setters in `UIElement+ReactiveSetters.swift` and the macro-generated ones pass the
     element they already hold.
   - A bare `invalidate(.layout)` still means everything, for window size, theme, title bar
     and code not yet migrated.
3. **Skipping.**
   - A final `UIElement.layout(_ proposal:)` wraps `calcSize`. When the node is clean and the
     proposal equals `proposal[node]`, it returns `size[node]` without descending.
   - Parents call it instead of `child.calcSize` (mechanical, across `Layout/` and the
     components).
   - Measure caches survive across passes for clean nodes.
4. **Boundaries.** A node whose size cannot depend on its content is a boundary: a fixed
   `.frame(width:height:)`, a `ScrollView`'s content, a lazy row of fixed length, the root.
   Marking stops there, and the pass lays the boundary out again in place with its stored
   proposal. In s2 the animated bar sits in a fixed frame, so one frame lays out one row.
5. **Positions as local offsets.**
   - `calcPosition` writes `localOrigin` relative to the parent.
   - Absolute `origin` is resolved in one forward pass over the store, parents first,
     `origin[i] = origin[parent[i]] + localOrigin[i]`, only over the subtrees that moved.
   - Moving a subtree is one write; scrolling moves one node.
   - Hit-testing and drawing read `origin` from the store.
   - This also removes the 14 % `calcPosition` walk from s2.
6. **Correctness.**
   - Anything reading layout input from outside its subtree is marked by whoever changes that
     input: `GeometryReader`, `TextScope`/`TextStyleElement` changes (its subtree), theme
     changes (everything), lazy stacks (their viewport).
   - `METALGRAPHICS_LAYOUT_VERIFY=1` runs a full pass after each incremental one and asserts
     equal sizes and origins. Run it over the full test suite and the Demo.

Tests:
- a counter of `calcSize` calls: animating one row's bar in a 500-row stack lays out that row's
  subtree only, and inserting into a lazy stack sizes the new row only;
- `LAYOUT_VERIFY` over the full suite;
- goldens and `HeadlessApp` tests unchanged.

Expected: s2 at 500 rows under 1 ms, s5 under 1 ms, and s6 and s8 down in step. A frame costs in
proportion to what changed, and the remaining walk is integer loops over arrays.

## Phase 4: live resize (s7)

After phases 1 and 3, a resize still lays out every element, since every width really changes,
but it no longer shapes text that fits, and the walk is cheap. Measure s7 again and then decide
between:

- skipping nodes whose proposal changed but whose size cannot (fixed frames, a text that fit
  before and still fits: one compare against its ideal width in the store);
- re-breaking, in one batch, only the paragraphs whose width crossed a break.

Target: under 8 ms per frame, so a live resize keeps 60 fps.

## Phase 5: memory

An empty window costs 288 MB. 218 MB of that is Metal memory the process owns
(`footprint`'s "graphics"), and 40 MB is drawables. Reading the code, the library's own
resources for one empty 2000 × 1400 px window come to about 60 MB:

| resource | where | size | what is wrong |
|---|---|---:|---|
| glyph and icon SDF atlas | `SDFBaker.swift` (`SDFAtlas`) | 32 MiB, once per app | fixed at 4096² r16Float, whatever the content |
| vector SDF atlas | `VectorBaker.swift` (`DynamicSDFAtlas`), made in `Graphics2D.init` | 16 MiB per window | made up front even when nothing draws a vector path; every popover, menu and dock window pays it again |
| canvas, for partial rendering | `Graphics2D.swift` | 10.7 MiB per window | a fourth full-frame copy next to the drawables |
| drawables | `RetainedLayerView.swift` | 3 × 11.2 MB per window | `maximumDrawableCount` left at 3 |
| glass atlas and scratch | `Graphics2D.swift` | ~6 MB typical, up to ~100 MB | grows by 1.25× and never shrinks; a full-window glass with a small blur sigma is not downsampled |

That leaves about 150 MB that no allocation in the library accounts for. So the phase starts by
measuring:

1. **Account for it.** Log `MTLDevice.currentAllocatedSize` after the first frame, with each big
   texture's size, under `METALGRAPHICS_PROFILE`. Take an Xcode Metal memory capture of an empty
   window.
   - If the device reports about 60 MB, the rest is driver memory. Likely sources: each
     `Graphics2D` loading the metallib again and building its own pipelines, a command queue per
     window, and the freed-allocation pool. Share the library and pipelines across windows (one
     per device, as `SharedGPUWork` already shares a queue), and try an `MTLBinaryArchive` for
     the uber-kernel specialisations.
   - If the device reports more, find the allocation the survey missed before changing anything.
2. **Make the library's own resources fit their content.**
   - The SDF atlas starts small and grows by doubling, up to 4096² (32 MiB → 2 MiB for a
     typical UI). Done: 4096 wide, from 256 rows tall; see "Phase 5, part 2".
   - The vector atlas is made on first use.
   - Glass textures shrink back after some seconds below half their use.
   - Full-window glass is always downsampled at least 2×.
3. **Consider, measured:**
   - `maximumDrawableCount = 2` saves 11 MB per window, kept only if `--check` frame times and
     the hitch trace hold.
   - Skip the canvas while partial rendering is off, or while a frame redraws most of the window
     anyway.
4. **Element size, data-oriented.** Phase 3 moves layout state out of `UIElement` into the
   store. Measure bytes per element before and after with s1 at 10k rows (265 MB today), and
   split rarely used fields into side tables, as `LayoutTraits` already does.

Target: an empty window under 100 MB, and each extra window (popover, menu, dock window) under
30 MB.

## Measuring and guarding

- Each phase:
  - profiles before and after with `sample` on the window thread, and reports both tables
    above: where the frame goes, and what the CPU does (ARC, exclusivity, copies, hashing,
    Core Text, own code). A split script goes into `Tools/bench/`;
  - runs `run.py --check`, and updates the baseline in the same PR when the numbers move on
    purpose;
  - regenerates `docs/Benchmarks.md` with `--matrix quick`.
- Add s7 resize and s4 at 100k rows to the regression check (`CHECK_CONFIGS` in
  `Tools/bench/run.py`).
- The counters the tests use (shapings, layout passes, `calcSize` calls, nodes visited) go into
  `METALGRAPHICS_PROFILE`'s print, so a live app shows them.
- Per-frame cost, per the performance skill:
  - phase 0 removes per-element runtime overhead;
  - phase 1 replaces shaping with a table lookup;
  - phase 2 replaces an O(n) walk with O(log n) queries;
  - phase 3 adds one bit test and one proposal compare per visited node, and stops visiting
    clean subtrees;
  - none of them allocates per frame. The arena and the store grow with slack and are reused.

## Order

| phase | size | depends on | wins |
|---|---|---|---|
| 0. Runtime off the walk | small | — | s2 about 2×, every scenario some |
| 1. Shape text once, in a table | medium | 0 (style ids) | s4, s5 and s7, the largest part |
| 2. Lists as arrays | small–medium | — | s4, especially at 100k rows |
| 5. Memory | small–medium | — | footprint, launch |
| 3. Incremental layout on a store | large | 0, 1 | s2, s5, s6 and s8; cost scales with change |
| 4. Live resize | small | 1, 3 | s7 to 60 fps |

Phase 0 goes first. After it, phases 1, 2 and 5 touch separate files (`Text`/`TextLayout`,
`LazyStack`/`ScrollView`, `Graphics2D` and the renderer) and can go in parallel. Phase 3
follows them.

## Progress

### Phases 0–2 (built together: they share `UIElement`, `Text` and the tests)

UI-thread CPU per tick, median of 3 runs, before → after (`run.py --check`):

| scenario | before | after |
|---|---:|---:|
| s4 scroll, 10k rows | 6.5 ms | 1.7 ms |
| s4 scroll, 100k rows | 12.5 ms | 0.9 ms |
| s5 keyed edits | 4.9 ms | 1.4 ms |
| s2 redraw, 500 rows | 6.2 ms | 4.7 ms |
| s8, 3 windows | 6.4 ms | 4.6 ms |
| s7 resize | 60.7 ms | 27.9 ms |

What was built, and where it departs from the plan:

- **Phase 0.**
  - `UIElement.parent` reads an `unowned(unsafe)` container, cleared on unmount. An
    overlay's anchor is the one `weak` reference left (`OverlayLayer.mountedFrom`).
  - `StackElement`'s scratch arrays and `UIElement.measureCache` are
    `@exclusivity(unchecked)`.
  - Text scopes are interned per thread (`TextStyleTable`, `TextScope.currentID`), so a
    measure compares two integers.
  - Not done: loops through buffer pointers. With the fast ARC path the remaining retains
    are cheap, and phase 3 removes most of the walk.
  - `ModelObservers` keeps its `weak` element references, deliberately (a window freed without
    unmounting), so components that read a model still get side tables.
- **Phase 1.**
  - A proposal with room for the ideal layout returns it (`Text.idealLayout`).
  - The attributed string and typesetter are kept per text (`ShapingSource`), so a new width
    only breaks lines.
  - Not built: the per-thread shaping table with a glyph arena, and batch or parallel shaping.
    With shaping gone from scroll and edit frames they no longer pay for themselves. Revisit if
    first-frame cost (s1 at 10k rows) matters.
- **Phase 2.**
  - The per-frame layout pass while scrolling was each row's component building its body on
    first mount through `setChild`, which asked for a full layout and tree rebuild. Content set
    while an element mounts (`UIElement.isMounting`) now asks for nothing, since whoever mounts
    the element lays it out.
  - `LazyStack` keeps lengths by index, with prefix sums in a Fenwick tree (`PrefixSums`).
  - Rows already built are still sized each pass; phase 3 makes that a skip.
- Tests: `LayoutCostTests` (shapings counted, layout passes while scrolling, prefix sums
  against a walk, rows of mixed lengths).
- The regression check now includes s4 at 100k rows and s7 resize.

### Phase 3: incremental layout

UI-thread CPU per tick (`run.py --check`, with phase 4): s2 redraw 4.4 → 3.2 ms, s8 with 3 windows
4.5 → 3.2 ms.
On the window thread s2 went from 678 to 393 samples in 4 s, and layout from 83 % of a frame to
25 %. What remains is drawing 500 rows of text and the position walk.

- **Skipping.**
  - `UIElement.layoutSize(_:)` wraps `calcSize` and skips an element that is clean, sized in
    the current layout epoch, offered the same proposal, and still holding the size it
    committed.
  - Containers call it in place of `child.calcSize` (69 call sites, mechanical).
  - Forced re-measures outside a pass (`ScrollView.contentSizeDidChange`, a text field's
    height, editor attachments) use `relayoutSize`, which skips nothing in its subtree.
- **Marking.**
  - `UIContext.invalidateLayout(of:)` marks an element and its containers.
  - Any other `invalidate(.layout)` starts a new epoch, so the next pass sizes everything, as
    before. That keeps every unmigrated call site correct.
  - Migrated: the reactive setters for an element's own size and spacing (frame, flex frame,
    padding, stacks, grids, spacer, aspect ratio, image, scroll axes, layout priority), `Text`'s
    own style and text, and `LazyStack`'s insert, remove and new items.
  - Since December 2026 also changes of children: `MultiChildElement`'s `replaceChildren`,
    `insertChild` and `remove(at:)`, `SingleChildElement.setChild` (and so every `@Component`
    branch swap and list row insert or remove through them), and a navigation stack's pages
    and bar items. Each marks its element and asks for `.treeOrder` apart. A token streamed
    into a 2,000-turn `ChatTranscript` (`TranscriptMeasureTests`) sized 284 elements before,
    every built row, and 37 after.
- **Departure from the plan.**
  - The state sits on each element (`needsLayout`, and the proposal, size and epoch of its last
    sizing), not in a per-window struct of arrays.
  - Positions were still a full walk at first; part 2 below skips it.
  - Measure caches stay per pass. A dirty container re-measures only its direct children, which
    was enough for s2.
- **Checks.**
  - `METALGRAPHICS_LAYOUT_VERIFY=1` lays the tree out again after each pass and logs any
    element whose size or placement differs.
  - Over the full suite it logged 975 differences, skipping on or off: layouts that settled
    over two passes. Part 2 below removes them.
  - `LayoutCostTests` counts sized elements: a bar's new width sizes under 12 of an 800-element
    tree, and an insert into a 1000-row lazy list sizes under 20.

### Phase 3, part 2: positions, and layouts settled in one pass

- **The position walk skips clean subtrees.**
  - Containers position children through `UIElement.layoutPosition(_:)` (and `place`, which
    calls it), not `calcPosition`: 80 call sites, mechanical.
  - It skips an element put where it was last time (`positionedOrigin`) with nothing in its
    subtree sized since (`needsPosition`).
  - Sizing an element marks it and its containers. Inside a pass's sizing the walk up stops at a
    container this sizing already marked, so it is O(1) amortised; elsewhere it goes to the root.
    `invalidateLayout(of:)` marks too.
  - Skips only during a pass's positioning, and not in an animated pass, where moves slide.
    Positioning outside a pass (scrolling, a field re-placing its text) is never skipped.
  - Always positioned, with their containers: elements that set `positionsEveryPass` (lazy
    stacks and the editor's text, which read the scroll viewport), and any element whose
    `calcPosition` recorded title-bar drag regions, noticed by the count of regions, so app
    code (the Renderer's title bar) needs nothing. Overlays are always positioned, since their
    anchors are elsewhere.
  - `LazyGridElement` reads no viewport and is skipped like any container.
- **Measured on s2 redraw (500 rows).**
  - Timed in-process, the position walk went from 2.1 ms to 8 µs per pass.
  - The frame's `update` phase (`METALGRAPHICS_PROFILE`) went from 2.2 ms to 0.06 ms.
  - `Tools/bench/profile.py`: 470 → 365 window-thread samples in 4 s, `update` 45 % → 1.5 %.
  - But `run.py --check`'s UI CPU per tick for s2 did not move, A/B in one build (3.67 and
    3.47 ms walking, 3.62 and 3.63 ms skipping). In the same runs every later phase (render,
    grid mapping, upload, encode) ran up to twice as slow, including phases that touch no
    element. The core seems to clock down once the frame does less, but that is not proven.
  - The full check passes: s8 with 3 windows 2.8 → 2.2 ms UI CPU per tick, s2 3.3 → 3.5 ms
    (within its noise), the rest unchanged or better.
- **Layouts settled in one pass.** `METALGRAPHICS_LAYOUT_VERIFY=1` now also compares where
  each element ends up in the window. Over the full suite it logs 0 differences, skipping on
  or off (975 before, 4587 counting window origins). The causes:
  - **Title-bar placement** (dock tab groups, `NavigationColumn`, `Sidebar`; nearly all of
    them, including the dock panels, flex frames, stacks and scroll views inside). Whether an
    element touches the window's top is known only once it is positioned, and it sized from
    the last pass's answer, then asked for another pass. Each of them fills what it is offered,
    so its own size does not depend on that answer: `TitleBarPlacement.settle` now has it
    re-size itself in place (`UIElement.resizeInPlace`, its last proposal) before it positions
    its children. Only one offered no length, whose size then moves, still has the tree laid
    out once more (intended, and logged by verify mode if it ever happens in a test).
  - **The editor's gutter** measured its digits in the layout's font, which the text brings up
    to date only when it is sized, after the gutter. It reads the font the editor resolved in
    the same pass.
  - **The editor's text height** came from estimated line heights; positioning shapes the
    lines in view, which measures them, and the scroll view learned their real height only
    at the next edit. `TextEditor.calcPosition` now hands it over at once
    (`ScrollView.contentSizeDidChange`, as an edit does), up to 3 rounds.
  - **Lazy stacks' rows measured in a pass** (December 2026). Rows a lazy stack builds while
    it is positioned (what the viewport turns out to show) are measured there; when they are
    unlike its estimate it asked for `invalidate(.layout)`, which the pass then cleared as it
    ended, so the stack's length, what followed it and a transcript's bottom offset stayed at
    the estimate until something else changed (1,290 differences over the suite, nearly all
    `ChatTranscript` rows). `.layout` is now taken off before each pass, not after: a request
    made inside one runs another, incremental pass in the same frame (the stack calls
    `invalidateLayout(of: self)`, so only it and its containers are sized again), at most
    `UIContext.layoutPassesPerFrame` (4) a frame, the rest on the next. A stack asks again only
    for rows measured for the first time, so the passes end.
- `LayoutCostTests`: a bar changing width among 300 static rows positions under 20 elements
  (1807 with skipping off), and rows below a taller element move, checked by verify mode. The
  verify pass no longer counts in the cost counters.
- Per-frame cost: one integer compare per placed child, a flag write per sized element, and
  a count compare per positioned element; no allocation. Idle is unchanged: positioning runs
  only inside layout passes.

### Phase 4: live resize

s7 resize: 27.8 → 3.5 ms UI-thread CPU per tick (60.7 ms before phase 0; SwiftUI 4.9 ms), and
no more late frames. Every width still changes, so every text is laid out again, but:

- **Heights collapse.** A stack asks a text for many heights at each width: none, zero, each
  row's. Lines break by width alone, so the layout at a width with no height limit answers
  every height it fits in. One it does not fit depends only on how many lines fit, which is
  the cache key (`Text.cut`).
- **Width 0 is its own case.** There every cluster is a line, so it is shaped as asked, which
  stops at the first line past the height, and kept by height (`narrowLayout`).
- **Cutting is cached.** `ParagraphShaper.truncatedLine` keeps the width-independent part of a
  cut (the rest of the paragraph as a line, and the ellipsis) in the `ShapingSource`, so a new
  width only truncates again.
- **Placing is cheaper.** Placing a line reads run attributes straight from Core Text's
  dictionaries instead of bridging them to Swift, and keeps glyph scratch on the stack.

The scroll frame time it was checked against: alternating builds at the same moment, `main`
(phases 0–2) measured 0.93 ms per frame and this build 0.86 ms. The earlier baseline's 0.71 ms
was a quiet moment, so the baseline is re-taken.

### Phase 5, part 1: memory

- The vector atlas (16 MiB per window) is made on first use, so footprint fell 5–14 % across
  the check.
- Measured with `MTLDevice.currentAllocatedSize`, one empty window's first frame adds about
  210 MB of footprint whatever the window's size. Only 48 MB of that is device allocations: the
  glyph atlas, the vector atlas, the canvas.
- The other ~160 MB is a fixed, once-per-process cost outside `currentAllocatedSize`. A second
  window adds about 27 MB, all of it its own textures.
- That points at driver memory for the uber-kernel pipelines (compiled binaries, or scratch for
  register spills), which only an Xcode GPU capture's shader statistics can show. That and a
  growable glyph atlas (shared across window threads, so it needs pages or a sparse texture)
  remain.

### Phase 5, part 2: the driver pool, and a glyph atlas that grows

- **The fixed ~160 MB is the GPU driver's, not the pipelines'.** Measured one step at a time
  with `phys_footprint`, in a bare probe and in a headless `Graphics2D`:
  - Building all ten pipelines (every `compute2D`, `compute2DCells` and `backdrop2D`
    specialisation, the blur, damage and bake kernels) costs about 14 MB, mostly the shader
    compiler service. The library is loaded once per window, but that costs nothing measurable.
  - The process's first GPU submission of any kind adds about 160 MB: a one-buffer blit fill,
    a trivial kernel and the uber-kernel cost the same, and a render pass more (about 230 MB).
    Metal 4 (`MTL4CommandQueue` with a command allocator), `maxCommandBufferCount = 1` and
    unretained command buffers make no difference. So it is not compiled binaries or scratch
    for register spills.
  - `footprint <pid>` lists it as "Owned physical footprint (unmapped) (graphics)", all of it
    reclaimable, and leaves it out of its own headline number. `phys_footprint`, which Activity
    Monitor and the benchmarks report, counts it.
  - The driver gives it back about a second after the last submission. So an idle window, whose
    display link has paused, does not pay it: the baseline's s1 (a static window, idle while it
    is measured) was 102 MB, the scenarios that keep drawing 260–290 MB.
  - Nothing in the API shrinks it, so it stays. Going idle is the lever, and the library
    already does that. Sharing pipelines across windows would save almost nothing.
- **The glyph and icon atlas fits its content.** `SDFAtlas` is 4096 texels wide, starts 256
  rows tall (2 MiB) and doubles its height when a region does not fit, up to 4096 rows
  (32 MiB, as before).
  - Growing makes a new texture. The next flush of the shared bake queue first copies the old
    texture into the new one's top rows, then bakes into it.
  - Regions keep their texels. Their coordinates are now in texels, sampled with a
    `coord::pixel` sampler, so they stay valid as the height changes.
  - Frames sample the texture `SharedGPUWork.wait` returns. It is taken under the same lock as
    the generation the frame waits on, so a frame never binds a texture whose copy has not
    run. Frames already in flight keep the old texture, which their command buffers hold.
  - `SDFAtlasTests` checks that text baked before a growth draws the same pixels after it.
- **Result.** Footprint fell by 30–40 MB in every check scenario. The idle empty window (s1)
  went from 102 to 72 MB, under the 100 MB target. While a window draws, the driver's pool
  comes on top, which the library cannot avoid.
- **Per-frame cost.** None added. A frame keeps one more texture reference. A growth costs one
  blit of the old atlas (at most 16 MiB) on the bake queue, at most four times per process.

### Drawing only what shows

- **Why s2 cost more than SwiftUI.** A profile of s2 (500 rows of eight labels) put 64 % of
  its frame in `Text.render`, almost all of it `Graphics2D.appendText` copying every glyph of
  every label into the frame, though only about 30 of the 500 rows fit in the scroll view.
  Glyphs outside it were dropped only at the end, when shapes are filed into the tile grid.
  SwiftUI touches only the dot and the bar: the rows stay in Core Animation layers.
- **The cull.** A drawable says where it draws: `UIRenderableElement.paintBounds`, nil by
  default (may draw anywhere, never culled). `Text` (its box, at the size it animates to, plus
  a line's ascent for overhanging glyphs), `Rectangle`, `Background` and `Image` report theirs.
  `UIContext.render` applies the effects above an element to that rect and skips the element
  when it misses its resolved clip, or the window. Elements casting a shadow or blurred reach
  past their bounds and are always drawn.
- **Tests.** `LayoutCostTests` counts what is skipped for 500 rows in a 300-point scroll view
  (over 3700 of 4000 texts, scrolled to the top or far down), and renders a scene of clipped,
  offset, italic, shadowed and rounded content at several scroll offsets with culling on and
  off, which must match pixel for pixel. Shrinking `Text`'s overhang below its glyphs fails it.
- **Result**, frame median against `main` at the same moment: s2 0.57 → 0.36 ms, s8 (three
  windows) 0.88 → 0.38 ms; s4 (a lazy list, already only its visible rows) and s7 (all of it
  visible) unchanged. In process, without the rest of the frame, drawing the s2 tree is 8×
  cheaper.
- **Per-frame cost.** Per drawn element under a clip or in the window: one virtual
  `paintBounds` read, the effect applied to two points, four compares. No allocation; the
  skipped elements save their whole draw. Work now scales with what shows, not the tree.
