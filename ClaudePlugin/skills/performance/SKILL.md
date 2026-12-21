---
name: performance
description: Performance checklist for apps built on MetalGraphics. Use before implementing or modifying any feature that runs inside a frame — components, element classes, layout, animation, input, scrolling, lists, custom drawing, immediate-mode UI — and when reviewing a change, to keep per-frame work, allocations, invalidation and GPU cost minimal and the app idle when nothing changes.
---

# Performance in an app on MetalGraphics

Every UI feature runs inside a frame. Decide what a change costs per frame *before* writing it,
follow the patterns the library already uses, and measure when unsure.

`<MetalGraphics>` is the library's checkout: `../MetalGraphics` beside your app when the app
depends on it by path, else `.build/checkouts/MetalGraphics`.

## 1. The frame

At 60–120 Hz the whole frame is 8–16 ms, CPU and GPU. Each window runs its frames on a thread of
its own (`<MetalGraphics>/docs/Threading.md`):

1. The input queued since the last frame is applied.
2. Update: hit-test (only on mouse input), animations, layout (only if pending).
3. Nothing to draw: stop. Nothing encoded or presented.
4. Draw: one compute pass over the shapes, binned into a grid.
5. Nothing to draw and nothing animating: the window pauses until something is posted to it.

**An idle app must do ~nothing.** Anything that invalidates `.render` every frame without a
visible change (a timer, a no-op setter, an animation that never ends) keeps the window running.

**Shared state is contended.** Windows run at once: anything two windows touch per frame (a
static, a shared cache, a lock) slows each the more windows animate. Keep per-frame state in the
window, and state shared between windows in a `@Model`, written on events, not per frame.

## 2. Invalidation: name the narrowest effect

- `@Component` turns each `@State` write into setter calls on exactly the elements that read it:
  writes are cheap, but a write per frame is a frame drawn per frame.
- In an element class: `.render` for paint-only changes (colour, opacity), `.layout` for size,
  inset, spacing, text, `.treeOrder` only when inserting or removing children. Never `.all`. A
  change to one element's size says so with `context.invalidateLayout(of: element)`: what its
  `sizeThatFits` answered is kept from pass to pass until then.
- Skip the write when the value is unchanged, if it can be hit repeatedly (hover, drag).
- A `@Model` write reaches every subscribed component in every window. A read of a computed
  property subscribes to every write to the model: read stored properties in hot components.
- Drags move by offset and commit once: draw the moving thing at an offset, write shared state on
  release, never per move.

## 3. Hot paths: per frame, or per element per frame

- **No heap allocation**: reuse storage (`removeAll(keepingCapacity: true)`); no capturing
  closures, `String` building, `print`, throwaway `map`/`filter` arrays, or boxing into `any P`.
- **Work proportional to change, not tree size**: gate on flags, cache and rebuild on
  invalidation only.
- **Cull**: a custom drawable reports tight `paintBounds` and respects the clip, so it costs
  nothing scrolled out of view.
- **Lists** go through `VList`/`LazyVStack` keyed by `ID`; prefer the generated
  `appendX`/`insertX`/`removeX` over reassigning the whole array (O(n)). Scrolling must not
  rebuild rows or reshape text.
- **Text** shaping is the expensive part: change a `Text`'s string or style only when it changes.
- **GPU**: draw through the library's shapes; never create buffers, encoders or pipelines per
  frame. A custom Metal viewport renders into its own texture once per change.

How the library holds itself to these, with the code to copy: the library's own performance skill
(`<MetalGraphics>/.claude/skills/performance/SKILL.md`) and
`<MetalGraphics>/docs/CustomElements.md`.

## 4. Measure, don't guess

- **Idle and frame cost, live:** `perf` through MCP (`app-control`): `duration: 1` should report
  `idle: true` and no frames once settled; after an action, the mean and max frame times.
- **Several windows:** check a per-frame change with several windows animating at once.
- **Scale:** try a new element with hundreds of rows or shapes before calling it done.
- **Release:** measure frame times in a release build (`swift build -c release`), never in one
  instrumented for code coverage.
- **Profiler:** build with `MG_PROFILER=1 swift build --scratch-path .build/profiler --product
  MyApp`, launch it, and attach the library's Profiler (`swift run Profiler` in `<MetalGraphics>`).
  `<MetalGraphics>/docs/Profiler.md`.

## 5. Tests

- After `settle()`, stepping 30 frames must not draw (`h.renders` unchanged): the `ui-tests`
  skill. Add that check for anything that animates.

## 6. Immediate mode

`ImmediateUI` code runs every frame and is held to data-oriented rules: flat columns of plain
values, no class or closure per widget, `ImText` instead of per-frame `String`s, and a steady frame
that allocates nothing. Read `<MetalGraphics>/docs/ImmediateMode.md` before writing any.

## 7. Before finishing

State in the summary of any feature change:

- what now runs per frame that did not before, and whether it allocates;
- which invalidation kinds the change triggers, and how often;
- whether the app still goes idle when nothing changes;
- how cost scales with element count and window size;
- any deliberate trade-off.
