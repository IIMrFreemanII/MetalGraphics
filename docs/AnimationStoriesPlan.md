# Animation section for both Storybooks: plan

A new **Animation** group in the sidebar of `swift run Storybook` and `swift run ImmediateStorybook`
that shows what the UIs can animate: curves and timing, transitions, state and layout changes,
keyframes and loops, and what it costs. The same components, stories, args and play functions in
both apps (CLAUDE.md ▸ Storybook). Immediate mode gains what it lacks first, so the two match fully.

## Decisions (asked 2026-12-09)

| Question | Answer |
|---|---|
| Which apps | Both, matched: same stories in each |
| Topics | Curves and timing, transitions, state and layout changes, keyframes and loops |
| Trigger | A **Replay** button plays it once; a `running` arg loops it. Still by default, so the window idles and goldens hold (as `StreamingChart/Live`) |
| Layout | A story per concept: one sidebar component per topic, a few stories each, args in Controls |
| Immediate gaps | Add them to `ImmediateUI`: spring curve, value keyframes, animated layout slides, delay |
| Curve view | The curve plotted as a line chart, a playhead on the current time |
| Cost | A stress story: N animating elements with live frame stats |
| Design canvas | Draw an **Animation** board on "MetalGraphics Frosted Glass" first, for review |

## What each UI has today

| | Retained (`MetalGraphicsLib`) | Immediate (`ImmediateUI`) |
|---|---|---|
| Curves | `UIAnimation` linear, easeIn/Out/InOut, `spring(response:dampingFraction:)`, `keyframes([UIKeyframe])` | `Curve` linear, easeIn/Out/InOut |
| Timing | `.delay(_:)`, `.repeatCount(_:autoreverses:)`, `.repeatForever(autoreverses:)` | `repeating(period:autoreverses:curve:phase:)` |
| Implicit / explicit | `.animation(_:value:)` scopes, `withAnimation { }` | `animated(_:to:duration:curve:)` per value |
| Transitions | `.transition(.opacity / .move / .scale / .combined / .asymmetric)` | `transition(_:_:duration:curve:) { }`: `.opacity`, `.scale`, `.offset`, `.move`, `.slide`, `.asymmetric`, `.combined` |
| Layout slides | every move in an animated pass slides (`slideOffset`) | none: layout jumps |
| Value keyframes | `.keyframes(_:trigger:)` (`KeyframeElement`) | none |
| Icons | `AnimatedIcon` | `animatedIcon` |

The Demo's Animation page (`Sources/Demo/AnimationDemo.swift`) shows most of the retained column
already; the stories turn it into components with Controls.

## The section

A `StoryGroup.animation` ("Animation") in both apps, after Foundations. Every component's canvas
has a **Replay** button (label `Replay`, logs `replayed` to Actions) and a `running` arg (off).
Shared args where they apply: `curve` (linear, easeIn, easeOut, easeInOut, spring, keyframes),
`duration` (0.1–2 s), `response` and `damping` (spring), `delay` (0–1 s).

| Component | Stories | Canvas |
|---|---|---|
| **Curves** | Ease in out, Spring, Bouncy spring, Keyframed (overshoot), Delay and repeat | A dot crossing a track; beside it the curve as a `LineMark` of value over time with a `RuleMark` playhead (the shared chart engine, both UIs). `repeat` and `autoreverses` args |
| **Transitions** | Opacity, Move, Scale, Slide, Combined, Asymmetric | A card inserted and removed by a Show/Hide button, a row under it reacting; `edge`, `scale` args |
| **StateChanges** | Scope (a hover card whose padding and fill animate, text snapping), withAnimation (size and dim), List (append and remove, rows sliding), Restyle (font size and colour) | As the Demo's page, one idea per story |
| **Keyframes** | Shake (value keyframes on tap), Pop (keyframed scale), Pulse (repeat forever), Icons (glyph morphs, pointing at `AnimatedIcon`) | One element per story, Replay plays it |
| **AnimationStress** | 100, 1 000, 5 000 | N elements (`count` arg, up to 10 000) moving with the chosen curve while `running`; an overlay of frame time, record/layout/draw split and allocations per frame, read from the window's frame stats (what MCP `perf` reports) |

Goldens are each component's first story at rest (light and dark). Play functions click Replay
and expect `replayed`; a Transitions play clicks Hide and checks the card is gone once settled.

## Phases

Each phase lands as its own PR (`feature-pr`), with tests and docs.

### P0 — Canvas board

Add an **Animation** board to the design canvas (https://claude.ai/artifact/MxLvtzovjjZmjCcsg5ntF7, `project/components/Animation/preview.html`; done),
light and dark: a story canvas with the track and dot, the curve plot and playhead, the Replay
button and `running` toggle, a transition card, and the stress overlay, from the theme's tokens
(`motion`, `.chart(i)`, `.glass(.popover)` for the overlay). You review it before P2.

### P1 — Immediate catches up (`ImmediateUI`)

Held to the data-oriented rules: plain values in pool columns, linear passes, nothing allocated in
steady state; `ImmediateBudgetTests` and `ImmediatePassBenchTests` stay green in release.

As built (`Widgets/Animation.swift`, `Widgets/Keyframes.swift`, `Frame/Slides.swift`), each
evaluated through the core's `package` samplers, so values equal the retained UI's:

1. **Any curve on a value.** `ui.animated(_:to:animation:)` takes a `UIAnimation`: spring,
   keyframe curves, `.delay`, `.repeatCount`, `.repeatForever`.
2. **Replayable plays.** `ui.play(_:trigger:animation:) -> Play` (`progress`, `elapsed`,
   `isPlaying`): 0 → 1 again each time `trigger` changes.
3. **Value keyframes.** `ui.keyframes(_:trigger:_ UIKeyframes) -> KeyframeValues` (`opacity`,
   `offset`, `scale`).
4. **Layout slides.** `ui.slidingStack(_:animation:_:_:)`: a vertical stack whose id'd direct
   children slide from where they were drawn to their new place (a draw offset after layout;
   layout and hits use the new rect). One scan of the stack's children per frame.

Tests: `ImmediateUITests` for each (curve values against retained's at the same times, a spring
resting, keyframes on trigger, a slide's offset decaying to zero, idle after), budgets, a
`docs/ImmediateMode.md` row each, and costs in its Cost section.

### P2 — Retained stories

`Sources/Storybook/Stories/AnimationStories.swift`: the five components above, a `Replay` helper
(a counter in the story's state that the animated views take as their trigger), the curve plot,
the stress overlay. `StoryGroup.animation`. Story tests, goldens, `ParityTests` stays green.

### P3 — Immediate stories

`Sources/ImmediateStorybook/Stories/AnimationStories.swift` with the same names, args and plays,
on P1's API. Immediate `ParityTests` stays green; the stress story joins
`ImmediateStorybookTests.BudgetTests` (no steady-state allocation while running).

### P4 — Automation, smoke, docs

- `storybook.replay` in both apps (replays the shown story); `inspect` adds `animating`.
- `Tools/smoke.py`: select `Curves/Spring`, replay, wait until idle, in both apps.
- `docs/Storybook.md` and `docs/ImmediateStorybook.md` sections, `docs/Automation.md` and the
  app-control skill lines.

## Cost

- At rest (`running` off, nothing replaying): nothing per frame; both apps idle, as the tests check.
- While playing: the animated elements' effects per frame, plus the plot's playhead. The curve's
  points are made once per arg change, not per frame.
- Stress story: cost grows with `count`; the point of the story is to show that number.
- P1 slides: one scan over the scope's nodes per frame while one moves; no cost outside a scope.

## Open points

- Group position: after Foundations (planned) or at the end after Charts.
- Whether `AnimatedIcon` moves from Foundations into Animation, or stays and is linked from
  Keyframes/Icons (planned: stays).
- Exact frame-stat fields the overlay shows, once P0's board settles it.

## Spec (both apps build exactly this)

Shared by both Storybooks: the immediate `ParityTests` compare component names, groups, group
order, story names and order, and arg names. Overrides only name the component's own args.

**Group.** `animation`, titled "Animation", right after `foundations` in both `StoryGroup` enums.

**Shared arg definitions** (same name, control, default and summary wherever listed):

| Arg | Control | Default | Summary |
|---|---|---|---|
| `curve` | options `easeInOut`, `linear`, `easeIn`, `easeOut`, `spring`, `keyframes` | `easeInOut` | The timing curve. |
| `duration` | number 0.1…2, step 0.05 | 0.6 | Seconds, for the eased and keyframed curves. |
| `response` | number 0.1…2, step 0.05 | 0.5 | The spring's response, in seconds. |
| `damping` | number 0.1…1, step 0.05 | 0.8 | The spring's damping fraction: 1 settles without overshoot. |
| `delay` | number 0…1, step 0.05 | 0 | Seconds before it starts. |
| `running` | bool | false | Loops the animation; off, it plays once per Replay. |

**The curve from args** (one helper per app, same result): `easeInOut`/`linear`/`easeIn`/`easeOut`
→ `UIAnimation.<curve>(duration)`; `spring` → `.spring(response:dampingFraction:)`; `keyframes` →
`UIAnimation.keyframes` through progress 0 → 1.12 (55 % of `duration`, easeOut) → 0.96 (25 %,
easeInOut) → 1 (20 %, easeInOut). Then `.delay(delay)` when `delay > 0`.

**Replay.** Each app's model gets a `replays: Int` counter. A canvas's **Replay** button (label
`Replay`) increments it and logs action `replayed`; the stories animate when it changes. The
`storybook.replay` command increments it the same way and returns `{"replays": n}`; on a story
outside the Animation group it fails with `not_replayable`. `storybook.inspect` adds `replays`.
`running` on: the animation repeats on its own (`.repeatForever(autoreverses:)` where the
component has `autoreverses`, else a fresh play as each one ends).

**Components**, in this order:

1. **Curves** — summary "A dot crossing a track with each timing curve, beside the curve plotted
   over time." Args: `curve`, `duration`, `response`, `damping`, `delay`, `repeat` (number 1…5,
   step 1, default 1, "How many plays."), `autoreverses` (bool, false, "Every other play runs
   backwards."), `running`. Stories, all `.padded`: `Ease in out` {curve: easeInOut} with play
   [click Replay, expectAction replayed]; `Spring` {curve: spring}; `Bouncy spring` {curve: spring,
   damping: 0.4}; `Keyframed` {curve: keyframes}; `Delay and repeat` {delay: 0.3, repeat: 3,
   autoreverses: true}. Canvas: the Replay button; a track 32 pt tall filling the width (`.fill`,
   radius md) with a 24 pt `.accent` dot moving from its leading end to its trailing end as the
   curve's progress goes 0 → 1 (overshoot drawn past the end); under it a chart titled `Curve`,
   160 pt tall: a `LineMark` of progress over time, 60 samples from 0 to the play's length (a
   spring sampled until it arrives, at most 2 s), and a `RuleMark` at the current time while it
   plays.
2. **Transitions** — summary "A card inserted and removed with each transition, the row below
   it moving." Args: `kind` (options `opacity`, `move`, `scale`, `slide`, `combined`,
   `asymmetric`, default `opacity`, "How the card comes and goes."), `edge` (options `leading`,
   `trailing`, `top`, `bottom`, default `leading`, "Where move comes from."), `scale` (number
   0.1…1, step 0.05, default 0.5, "What scale grows from."), `curve`, `duration`, `running`.
   Stories `.padded`: `Opacity` {kind: opacity} with play [click Hide, expectAction hidden, click
   Show, expectAction shown]; `Move` {kind: move}; `Scale` {kind: scale}; `Slide` {kind: slide};
   `Combined` {kind: combined}; `Asymmetric` {kind: asymmetric}. Canvas: a button `Hide` (reads
   `Show` while the card is gone; logs `hidden` / `shown`) and Replay (hides then shows); a card
   200 × 80 (`.card`, radius lg, `.border` hairline, text `Card`), and under it a text `Below the
   card` that slides when the card comes and goes. Kinds: opacity; move from `edge` by the card's
   size along it; scale from `scale`; slide = in from leading, out to trailing; combined =
   opacity with scale; asymmetric = in by move from `edge`, out by opacity.
3. **StateChanges** — summary "Values changed under an animation: a hover scope, explicit
   changes, a list whose rows slide, and restyled text." Args: `scene` (options `Scope`,
   `withAnimation`, `List`, `Restyle`, default `Scope`, "Which change to show."), `curve`,
   `duration`, `response`, `damping`, `running`. Stories `.padded`: `Scope` {scene: Scope} with
   play [hover "Hover me", expectAction hover]; `withAnimation` {scene: withAnimation} with play
   [click Grow, expectAction grew]; `List` {scene: List}; `Restyle` {scene: Restyle}. Scenes:
   Scope = a card with text `Hover me` whose padding (12 → 20) and fill (`.fill` →
   `.accent.withAlpha(0.18)`) animate on hover, logging `hover`; withAnimation = buttons `Grow`
   (a box 120 ↔ 200 pt wide; logs `grew` / `shrank`) and `Dim` (opacity 1 ↔ 0.4; `dimmed` /
   `undimmed`); List = buttons `Append row` and `Remove first` (logs `appended` / `removed`) over
   rows `Row 1`… that fade in and out while the rest slide, three to start; Restyle = button
   `Restyle` (logs `restyled`) flipping a text `Restyle me` between 13 pt `.label` and 22 pt
   `.accent`. `running` repeats the scene's change (no hover needed for Scope: it toggles).
4. **Keyframes** — summary "Value keyframes and loops: a shake, a pop, a pulse and animated
   glyphs." Args: `effect` (options `shake`, `pop`, `pulse`, `icons`, default `shake`, "Which
   keyframed effect."), `duration`, `running`. Stories `.padded`: `Shake` {effect: shake} with
   play [click Replay, expectAction replayed]; `Pop` {effect: pop}; `Pulse` {effect: pulse};
   `Icons` {effect: icons}. Effects, over `duration`: shake = x offset 0, −12, 10, −8, 6, −3, 0
   in equal steps on a card `Shake me`; pop = scale 1 → 1.25 → 0.92 → 1 (40/30/30 %) on a card
   `Pop me`; pulse = opacity 1 → 0.35 → 1 on a 48 pt `.accent` circle, repeating forever while
   `running`; icons = `chevronRight`, `plus` and `checkmark` `AnimatedGlyph`s flipping `active`
   on each Replay.
5. **AnimationStress** — summary "Many elements animating at once, with the frame rate they
   leave." Args: `count` (number 10…10000, step 10, default 100, "How many dots."), `curve`,
   `duration`, `running`. Stories `.fullscreen`: `100` {count: 100}; `1 000` {count: 1000};
   `5 000` {count: 5000}. Canvas: a grid of `count` 6 pt dots (`.chart(i % 8)`) that, while
   `running`, move back and forth across their cell with the curve, each offset in phase by its
   index; at rest they hold still. A stats card at the top trailing corner
   (`.glass(.popover)`): `Dots <count>`, `Frame <ms> ms` and `FPS <n>`, averaged over the last 30
   frames from the frame clock. No text is built per frame beyond those three numbers.

Goldens: each component's first story at rest, light and dark. At rest no story animates or asks
for frames: the window idles.
