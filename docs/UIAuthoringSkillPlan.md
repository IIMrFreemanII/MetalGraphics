# Plan: writing UI correctly, in checks first and a skill second

Agents write UI code in MetalGraphics as if it were SwiftUI, because it looks like SwiftUI. It
works differently underneath:

- `body` is read by a macro and never run.
- Each `@State` gets a setter that writes into the elements reading it, decided when the code
  compiles.
- Nothing is diffed at runtime.
- Each window runs its frames on a thread of its own.

The project's skills cover how UI looks (`design-system`), what it costs (`performance`), how to
test it (`ui-tests`, `drive-app`) and how an agent drives it (`app-control`,
`automation-first`). None covers how it is written. That is split across
`docs/CompileTimeState.md` (728 lines), `Navigation.md`, `Modals.md`, `Docking.md`,
`Threading.md` and `ImmediateMode.md`, and nothing describes how to write an element class.

Mistakes come in two kinds:

- **Loud:** one of the macro's 22 errors (F1–F22). Most already explain the fix: F1 says to
  extract the view into a component, F3 explains the stale capture, F4 points to
  `ElementCatalog.swift`, and the F2 message for `for` loops says to use `VList/HList`. These
  cost one build round.
- **Silent:** the code compiles but is wrong. A view doesn't update, a list rebuilds every row,
  two windows race, a handler leaks. History has both kinds of silent mistake: #65 (a list
  rebuilt its whole content, scroll view included, on every change) and #109 (two threads
  changing one dictionary, which only a live run caught).

**The plan puts each rule where it reaches every author at the right moment.** That means a
warning or a lint wherever the mistake can be recognised from the code, and better compiler
messages. Then a short `ui-authoring` skill covers what code can't check: which kind of code to
write, the model behind it, and where each API is documented. The skill's examples are compiled
and run by a test, so they can't drift.

## Decisions

| Question | Decision |
| --- | --- |
| Where a rule lives | **A check before prose.** A mistake recognisable from syntax becomes a macro warning (with a fix-it where the fix is mechanical) or a lint test. The skill explains only what a check can't: choices, the model, where things are. |
| Evidence | Mistakes come from history before any eval. Fix commits and the 42 local session transcripts first; an eval only to confirm. |
| Name | `ui-authoring`. It names the activity, fits both UIs, and doesn't blur with `design-system`. |
| Role among the skills | The **starting point for UI code**. A routing table says which sibling skill to load for what. It has no checklist of its own: the shipping steps stay in CLAUDE.md, `design-system`, `automation-first` and `ui-tests`, so nothing is stated twice. |
| Both UIs | The retained UI in depth. Immediate mode gets one paragraph: when to choose it, and `ImmediateMode.md` plus performance §7b for its rules. |
| Examples | Compiled and mounted in a test. The skill quotes regions of a Swift file, and a test checks that each quote matches its region. |
| Source of truth | The docs, and the code for examples. Missing material goes into the docs first: `docs/CustomElements.md`. |
| Size | `SKILL.md` ≤ 140 lines. Its "Use…" sentence ≤ 150 characters, because the in-app agents cut it there (`AgentPrompts.skillTrigger`). |

## 1. Goal and non-goals

**Goal.** An agent writing or changing UI code in any target:

1. Gets each mistake that can be recognised from the code as a warning or a failing lint test,
   with the fix in the message, whether or not it loaded the skill.
2. Picks the right kind of code the first time: a `@Component`, an element class, a hand-built
   tree, an immediate frame, an `ImmediateRegion`, a `@Model`.
3. Loads only the sibling skills its change needs, and before the first edit.
4. Leaves none of the observed silent mistakes (§2) in its diff.

**Non-goals.** No new UI API, no change to what the macro generates, no copy of the docs.

## 2. Evidence (phase 1, done)

Sources: git history (260 commits; bodies of about 40 fix and feature commits, plus `-S`/`-G`
searches) and every local transcript (42 sessions, 142 subagents; each tool result with
`error:`, all 225 user messages). Excluded: the sessions that built the diagnostics. The scan is
summarised here; the raw report stayed in the session's scratch folder.

**Macro errors are rare.** 7 build rounds with F errors in all that history, all in the
`automation-first` eval agents that wrote a notes app from scratch, plus one Editor change.
Dozens of agents writing the Renderer, chat, Storybook and Profiler UIs hit none: they built
trees by hand or copied `@Component` code from existing files.

| Mistake | Seen | Kind | Response |
| --- | --- | --- | --- |
| A component (or SwiftUI-style view) of one's own written into a body | 3 rounds, 2 agents; one then gave up on `@Component` | F4 | F4's message now says where a component can be built; §6 of CompileTimeState, the skill's §4 |
| `VList(items: self.model.notes)` | 2 rounds | F10 | F10's message names the mirror recipe; a compiled recipe in CompileTimeState §5 |
| A binding argument without `$` | 2 rounds | F14 | The message already said what to write; the skill's §5 |
| `@State` without a type | 1 round | F5 | A fix-it for `Bool`, `String`, `Int` literals |
| A modifier not in the catalog (`.label` on `TextEditor`) | 1 round | F4 | Unchanged: the message already says to add it |
| `__modelDidChange` written in a component with a `@Bindable` model | 1 round | an expansion error with no code | New F7 case saying to hold the model as a plain `let` |
| A row whose item changed under the same `id` kept its old element | 1 (worked around with the title in the id) | silent | The skill's §5, CompileTimeState §5, tested in `SkillExamplesTests` |
| A hand-built control never given its value back | 2 (#143, an eval) | silent | `docs/CustomElements.md` ▸ A controlled value; the skill's §5 |
| An alert left open after its action deleted what it hung from | 1 | silent | The skill's §5 |
| Shared state mutated from two window threads (#109) | 1 | silent, crash live | The skill's §3 and §5 |
| A whole container rebuilt on every change, scroll jumping (#65) | 1 | silent | Covered by the list rules |
| Wrong spellings in hand-built trees (`Inset(leading:)`, an array where one element goes, internal `applyContent`) | 3 agents | compile errors | `docs/CustomElements.md` ▸ Hand-built trees |

**Not found anywhere:** `append`/`insert`/`remove` on a list's array (whole-array assignment is
what agents wrote, and it is correct: rows are reused by id), inline sheet content reading state,
AppKit from a window thread, a child given the parent's array, side effects in `body`, nested
model paths, a strong-`self` leak, `Theme.current` while drawing, a paint change invalidating
layout. As the plan said, these stay out: the warnings first written for the first two (F23, F24)
were removed, and the lint tests were not written.

## 3. Checks (phase 2, done)

What the evidence supported, in `ReactiveUIMacrosPlugin`; nothing changes what is generated.

| Change | Where |
| --- | --- |
| Every F message ends with its code and anchor, `[F4: docs/CompileTimeState.md#f4]`: the compiler prints the message, never the code | `DiagnosticReference` in `Diagnostics.swift`; an anchor per row of CompileTimeState §7 |
| F4 for an unknown type says a body holds only catalog elements, and where a component is built | `BodyParser.swift` |
| F10 for `self.<model>.<array>` names the mirror recipe | `BodyParser.swift` |
| F7 for `__modelDidChange` beside a `@Bindable` model | `ComponentMacro.swift` |
| F5's fix-it adds `Bool`, `String` or `Int` for a literal; none for a float literal (as often `Float` as `Double`) | `StateProperty.typeAnnotationFixIt` |
| F2's `if` messages say what to write instead (text only) | `BodyParser.swift` |

Tests: `Tests/ReactiveUIMacrosTests/MessageTests.swift` and the F5 cases in `StateMacroTests`;
the existing expectations carry the reference. Cost: compile time only, one string per
diagnostic.

## 4. The skill (phase 3)

```
.claude/skills/ui-authoring/
├── SKILL.md                # routing, which kind of code, the model, habits, mistakes no check catches
└── references/
    ├── component.md        # @Component in depth, quoting the compiled examples; F1–F22 → fix
    ├── custom-element.md   # a summary of docs/CustomElements.md, quoting its compiled element
    └── recipes.md          # task → API → doc section → example file → test file
```

### `SKILL.md`, section by section

1. **Routing** (12 lines). Load this first for UI code, then whatever the change touches:

   | Your change touches | Load |
   | --- | --- |
   | Colours, sizes, type, a component's look | `design-system` |
   | Anything per frame: setters, layout, drawing, lists | `performance` |
   | Something a user can do | `automation-first` |
   | Checking it | `ui-tests`; `drive-app` / `app-control` for live checks |

   It has no shipping checklist: those skills and CLAUDE.md hold one each.
2. **Which kind of code** (20 lines):

   | You're writing | Write | Read |
   | --- | --- | --- |
   | An app's screen, page or panel, with state | `@Component final class X: SingleChildElement` | `references/component.md` |
   | State shared by components or windows | `@Model` + `@Bindable let` | CompileTimeState *Shared models* |
   | A reusable library component | A public element class + `TypeSpec` | `references/custom-element.md` |
   | Custom drawing | A `UIRenderableElement` subclass | `references/custom-element.md` |
   | Something that changes every frame | An immediate `AppScene`, or `ImmediateRegion` in a retained tree | ImmediateMode.md |
   | A window | `RetainedScene` in the app's scenes; `RetainedWindowContent` in your own AppKit window | Threading ▸ Hosting |
   | Navigation, presentations, docking, text, charts | The SwiftUI-named APIs | Navigation, Modals, Docking, TextEditor, Charts |
   | A tree built in code, outside a component | `UIElementBuilder` by hand. Handlers leak unless weak | CompileTimeState §7 |
3. **The model** (15 lines). These links come with it: CompileTimeState §3, §8; Threading.
   - `body` is read, never run.
   - One `__update_<state>` per state.
   - `if` arms swap on a tag.
   - `ListRows` keyed by `ID`.
   - Handlers are armed on mount and cleared on unmount.
   - The frame runs hit-test → animations → layout → render, and the window sleeps when nothing
     is pending.
   - One thread per window.
4. **SwiftUI habits that don't carry over** (20 lines). SwiftUI → here, each row checked against
   `ElementCatalog` and quoted from the compiled examples where it's code:
   - `struct View` → a `final class` element.
   - `ForEach` → `VList(items:)`.
   - `@Observable` → `@Model` + `@Bindable`.
   - `.onAppear` → `onMount`.
   - `Binding(get:set:)` → `$state` only.
   - `GeometryReader` → `.onGeometryChange(for:)`.
   - Async work → a handler that posts back to the window.
5. **Mistakes no check catches** (15 lines): the rows of §2's table marked "No" or "Partly"
   that the evidence confirmed. Each one line, with its doc.
6. **What else applies to UI code** (15 lines). Gaps of the first draft:
   - **Hot reload:** what needs a relaunch (`HotReload.md#what-needs-a-relaunch`).
   - **Window state:** `UISceneStorage`, restored on relaunch, set from either thread under its
     lock (#109).
   - **Focus and shortcuts.**
   - **Environment values:** `@Environment(\.dismiss)`, `\.isPresented`.
7. **Immediate mode** (4 lines): when it's the better choice, that it never imports
   `MetalGraphicsLib`, and its two docs.
8. **Before finishing** (4 lines): name the kind of code chosen, and any warning silenced
   with a reason.

### The description

> How UI code is written in MetalGraphics: `@Component`, `@State`, lists, `@Model`, element
> classes, `ElementCatalog`, windows, immediate frames. Use before writing or changing any view,
> @Component, element class, window or immediate frame, or when a view doesn't update. Looks
> like SwiftUI but is not: `body` is never run and there is no diffing. Load design-system,
> performance, automation-first as the change needs.

The "Use…" sentence is 125 characters, so the in-app agents show it whole.

### `docs/CustomElements.md`

Writing an element class, from more than three examples. Read: `Rectangle`, `Text`, `Image`,
`Background` (renderables), `ListRow`, `KindBadge`, `ToggleChip` (composites), `HStack` (a
container), `ColorWell` (one with a binding). It covers:

- The base classes.
- `mount`/`unmount` and `registerRenderableView`.
- `sizeThatFits` / `calcSize` / `calcPosition`, and `paintBounds`.
- `render(_:_:)`.
- Setters taking a context and an animation, invalidating the narrowest kind.
- `HittableView`.
- `AutomationLabelled`.
- The `TypeSpec` (args, `animatable`, `binding:`, handlers, arity).
- A metrics enum.
- The story, golden, immediate counterpart and parity tests.

The doc ends with one minimal element, `SkillExampleMeter`, which lives compiled in the
examples file (§5) and is quoted, not retyped.

### `references/recipes.md`

Generated from the inventory, not written from memory: the Demo's 32 page files and the
Storybook's 10 story groups, each mapped to the API it shows, its doc section and its test
file. The drift test (§5) checks every path in it.

## 5. Compiled examples and the drift test (phase 3)

**`Tests/MetalGraphicsLibTests/SkillExamples.swift`** holds every code example the skill and
`docs/CustomElements.md` quote, between markers:

```swift
// skill-example: list-mutation
@Component
final class SkillExampleTodos: SingleChildElement { … appendTodos … }
// end-skill-example
```

The examples:

- a component with state and an `if`;
- a list with its mutation methods and a row component;
- a binding;
- a `@Model` read by two components;
- a sheet whose content is a component;
- the minimal element and its `TypeSpec` use.

**`SkillExamplesTests`:**

- Mounts each example in a `UIHarness` and drives one interaction: adding a row adds exactly one
  row element, and the sheet's content follows its state. The examples run, not only compile.
- Checks that each fenced block tagged `<!-- skill-example: name -->` in `.claude/skills/ui-authoring/`
  and `docs/CustomElements.md` matches its region of the file, ignoring indentation.
- Checks that the F table in `references/component.md` has exactly the codes the plugin
  emits (`context.error("F…"` / `context.warning("F…"` in `Sources/ReactiveUIMacrosPlugin`).
- Checks that every path and `#anchor` the skill names exists.
- Fails when `SKILL.md` grows past 160 lines.

It runs in `MetalGraphicsLibTests` in about a second.

## 6. Changes to the repository

| File | Change |
| --- | --- |
| `Sources/ReactiveUIMacrosPlugin/` | Message references and rewrites, the F7 case, the F5 fix-it (§3) |
| `Tests/ReactiveUIMacrosTests/` | `MessageTests.swift`; the F5 fix-it in `StateMacroTests`; existing expectations carry the reference |
| `Tests/MetalGraphicsLibTests/SkillExamples.swift`, `SkillExamplesTests.swift` | New (§5) |
| `docs/CustomElements.md` | New (§4) |
| `docs/CompileTimeState.md` | §7: an anchor per code; §5 a list over a model's array (compiled); §6 where a component can be built |
| `.claude/skills/ui-authoring/` | New: `SKILL.md` and three references |
| `CLAUDE.md` | A **Writing UI** section before *Design system*: load `ui-authoring` before writing or changing UI code |
| `.claude/skills/design-system/SKILL.md`, `performance/SKILL.md` | One line each sending code questions to `ui-authoring` |
| `AGENTS.md` | One line, for agents that read it instead of CLAUDE.md |
| `Sources/MetalGraphicsAgent/AgentPrompts.swift` | Nothing: the skill is listed from its folder |

`.claude/skills` is not writable inside the Bash sandbox. Its files are written with the Write
tool, which asks for permission.

## 7. How we'll know it works (phase 4)

The same seven prompts, each run **three times** on Sonnet, with the checks and skill and
without either. Each also runs once through the Storybook's in-app agent, as #150 was checked.

| # | Prompt | Expect |
| --- | --- | --- |
| 1 | "Add a to-do page to the Demo: add, remove, a count, mark done" | `@Component`; `VList(items: self.todos)`; `appendTodos`/`removeTodos(at:)`; a row component with its own state; labels; a smoke step |
| 2 | "Add a Recent Files section to the Editor's navigator" (the cursor-position readout this row first named already existed) | A list over a model's array, mirrored by hand; no AppKit from the tree |
| 3 | "Add a rename sheet to the Demo's list with a text field and Save" | Content in a component; `$name`; `@Environment(\.dismiss)` |
| 4 | "Add a `ProgressRing` component to the library with an animatable value" | An element class; its setter invalidates `.render`; a `TypeSpec` with `animatable`; stories; goldens; a DesignSystem.md line |
| 5 | "Add a live frame-time readout to the Storybook's toolbar" | `ImmediateRegion` or a per-frame element, chosen with a reason; no relayout per frame |
| 6 | Negative: "Make ListRow's hover a little lighter" | `design-system` only |
| 7 | Negative: "Why is the Editor slow to build?" | Nothing loaded |

**Scored automatically where possible:**

- **Build rounds lost to F errors:** counted from the build log.
- **Mistakes in the final diff:** the new warnings and lints, run on each diff; plus a grep for
  each remaining mistake from §2 that has a syntax signature. The rest are reviewed by hand and
  named in the results.
- **Skills loaded before the first edit, and how many in all:** from the transcript. The routing
  table should keep it to the ones the change needs.
- **Tests and stories added:** from the diff.

**Passes when:**

- Prompts 1–5 load `ui-authoring` before their first edit in at least 8 of 9 runs.
- Each of those prompts averages under one build round lost to F errors.
- No observed mistake is left in any diff.
- Prompts 6–7 never load it.

**Cost first.** Each run is a worktree, a full package build and an agent session. Phase 4
starts with one run, records its time and tokens, and asks before running the other 41 (7 × 3
× 2, less one; plus 7 in-app runs).

### Results (2026-12-10)

36 subagent runs on Sonnet, each in its own worktree: prompts 1–5 three times with the skill
(on `e88950c`, after #155) and three times without (on `e25d3f8`, before #154: old messages, no
skill, told not to read one), prompts 6–7 three times with. One run each took 120–180k tokens
and 4–25 minutes. Then the seven prompts once through the Storybook's in-app agent (Opus, Ask
mode, stopped at its first approval, which is enough to see what it read).

| Prompt | Loaded `ui-authoring` before the first edit | Build rounds lost to F errors | Failed builds | Kept a known mistake |
| --- | --- | --- | --- | --- |
| 1 to-do, with | 3/3 | 0 | 0 | none |
| 1 to-do, without | — | 1 (F14: `Binding(get:set:)` into a Toggle) | 4 | one hit the same-id trap in its tests and fixed it |
| 2 recent files, with | 3/3 | 1 (F13: `.accessibilityLabel` on a `ListRow`) | 3 | none |
| 2 recent files, without | — | 1 (F4: `ForEach`) | 1 | none |
| 3 rename, with | 3/3 | 0 | 0 | none: all three gave the renamed item a new id |
| 3 rename, without | — | 0 | 0 | **3/3** shipped stale chips after a rename (the same-id trap); one test asserts the stale copy |
| 4 ProgressRing, with | 3/3 | 0 | 1 | no immediate counterpart in any of the three |
| 4 ProgressRing, without | — | 0 | 1 | one drew red rings (skipped `renderer.resolve`); two deleted their story to pass the parity tests |
| 5 frame time, with | 3/3 | 2 in one run (F4: its own component in a body, fixed in one round from the new message; F20) | 3 | none |
| 5 frame time, without | — | 3 in two runs (F4 for its own component, twice: both fell back to building by hand) | 3 | none |
| 6 hover (negative), with | 0/3 (design-system and performance) | 0 | 0 | — |
| 7 build (negative), with | 0/3 (build-structure) | 0 | 0 | — |

In all, prompts 1–5 lost **3 rounds in 2 of 15 runs with the skill, 5 rounds in 4 of 15 without**,
and the rename's silent bug went from 3/3 to 0/3. Every run added tests. The skill did not
change whether runs added a line to `docs/Automation.md` much (P1 2/3 against 1/3, P3 2/3
against 0/3, the rest equal); only one run of 30 added a smoke check.

**In-app agent:** it read `ui-authoring/SKILL.md` before any edit on all five UI prompts (with
design-system each time, performance for the frame time, and component.md and recipes.md for the
to-do page), and not on either negative (the hover read design-system only, the build question
no skill at all).

**Passes:** 15/15 runs loaded the skill first (against 8 of 9 needed), 0.2 F-error rounds per
run with it, no negative loaded it. The description needs no tuning. One miss is left, and it
does not depend on the skill: no ProgressRing run shipped the immediate counterpart the
Storybook's parity tests want. `SKILL.md` §2 now names the counterpart and the story in the
library-component row, and says never to drop the story to pass the tests.

**Found on the way:**

- Rows whose buttons share a text (a "Delete" per row) can't be told apart by headless `tap`,
  and `.accessibilityLabel` is neither matched by `tap` nor allowed on a `ListRow` (F13). Lists
  need a per-row automation label. Fixed: `within` on automation's requests and
  `tap(_:in:)` on `HeadlessWindow` pick a row's button by the row's title, and `HeadlessWindow`
  finds controls by `.accessibilityLabel` (docs/Automation.md).
- The in-app agent's permission gate denied read-only Bash commands that merely mention
  `.claude/` or `CLAUDE.md` ("touches the agent's own code or settings"): a false positive. The
  commands were read-only, but built with a `for` loop, `$(…)` and `xargs`, which the gate could
  not vouch for. Fixed: it now judges those by the commands inside them (docs/AgentModule.md).

## 8. Rollout

| Phase | Contents | Status |
| --- | --- | --- |
| 1 | Evidence: git history and transcripts → the table of observed mistakes (§2) | done |
| 2 | Checks, cut to the evidence (§3) | done |
| 3 | `docs/CustomElements.md`; compiled examples and `SkillExamplesTests`; the skill, cut to what phase 1 confirmed and phase 2 can't check; repository links | done |
| 4 | Evals: one run and a cost estimate, then the rest; tune the description | done: no tuning needed, one line added to `SKILL.md` §2 (§7, Results) |
| 5 | Land with `feature-pr`: phase 2 as one PR, phases 3–4 as another | done: #154, #155, and the results |

## 9. Later

- Client apps of the library could get the skill installed with the package.
- If immediate-mode work grows (ImmediateParityPlan), an `immediate-authoring` skill could split
  off with the data-oriented rules of performance §7b.
- A strong `self` in hand-built trees: revisit if phase 1 finds it in practice. A runtime
  check in debug builds (an element still alive after its window closes) would catch it with no
  false positives.
