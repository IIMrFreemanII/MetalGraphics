---
name: ui-authoring
description: "How UI code is written in MetalGraphics: @Component, @State, lists, @Model, element classes, ElementCatalog, windows, immediate frames. Use before writing or changing any view, @Component, element class, window or immediate frame, or when a view doesn't update. Looks like SwiftUI but is not: body is never run and there is no diffing. Load design-system, performance and automation-first as the change needs."
---

# Writing UI code in MetalGraphics

The retained UI looks like SwiftUI and works differently. Read this before the first edit of
UI code, then load what the change touches. The macro catches most misuse at compile time; each
message ends with its code and a link (`[F4: docs/CompileTimeState.md#f4]`). This page is for
the choices it can't check.

## 1. Load with this

| Your change touches | Also load |
|---|---|
| Colours, sizes, type, a component's look | `design-system` |
| Anything per frame: setters, layout, drawing, lists, animation | `performance` |
| Something a user can do (a control, a command, a window) | `automation-first`, then the app-control skill |
| Checking it | `ui-tests`; `drive-app` for real input and windowing |

Shipping steps (story, goldens, smoke check, docs) are in CLAUDE.md and those skills.

## 2. Which kind of code

| You're writing | Write | Read |
|---|---|---|
| An app's screen, page or panel, with state | `@Component final class X: SingleChildElement` | `references/component.md` |
| State shared by components or windows | `@Model` class, `@Bindable let model: M` in each reader | `docs/CompileTimeState.md` ▸ Shared models |
| A list over a model's array | A `@State` mirror, subscribed by hand | `docs/CompileTimeState.md` ▸ A list over a model's array |
| A reusable library component | An element class + `TypeSpec` in `ElementCatalog.swift`, a story **and** its immediate counterpart and story (the parity tests fail without them; never drop the story to pass them) | `references/custom-element.md` |
| Custom drawing | A `UIRenderableElement` subclass | `docs/CustomElements.md` |
| Something that changes every frame | An immediate `AppScene`, or `ImmediateRegion` in a retained tree | §7 |
| A window | `RetainedScene` in the app's scenes (`Sources/Demo/AppScenes.swift`) | `docs/Threading.md` ▸ Hosting in AppKit |
| Navigation, sheets, docked panels, text, charts | The SwiftUI-named APIs | `docs/Navigation.md`, `docs/Modals.md`, `docs/Docking.md`, `docs/TextEditor.md`, `docs/Charts.md` |
| A tree built in code, outside any body | `UIElementBuilder` by hand | `docs/CustomElements.md` ▸ Hand-built trees |

`references/recipes.md` maps common tasks to the Demo page or story that does them.

## 3. The model

- **`body` is read by the macro, never run.** It emits straight-line code: one field per
  element, and per `@State` one `__update_<name>` that writes into exactly the elements reading it.
- **No diffing.** An `if` swaps its arm when its condition flips. A list keeps each row's element
  by `ID`. Whole-array assignment is correct, O(n); `appendX`/`insertX`/`removeX` touch one row.
- **Handlers** (`.onTap`, `Button { }`, row closures, presentation content) are armed on mount
  and cleared on unmount, so write plain `self` in them. They run at runtime, which is why a
  component of your own can be built there and not in the body.
- **A frame:** input and handlers → animations → layout if pending → draw if anything changed.
  An idle window draws nothing.
- **One thread per window.** A tree touches only its own window; state shared between windows
  lives in a `@Model` (it locks and posts to other windows). AppKit stays on the main thread.

Details: `docs/CompileTimeState.md` §3 and §8, `docs/Threading.md`.

## 4. SwiftUI habits that don't carry over

| SwiftUI | Here |
|---|---|
| `struct V: View` | `@Component final class V: SingleChildElement` with `@UIElementBuilder var body: [UIElement]` |
| Your own view in a body: `NoteList()` | F4. Build it in a list's row closure, a presentation's or navigation destination's content, or outside the body |
| A helper `func row() -> some View` | F1: inline it, or a component built as above |
| `ForEach(items)` | `VList(items: self.items) { item in … }` / `HList` / `LazyVStack(items:)` |
| `@State var n = 0` | `@State var n: Int = 0` (F5 offers the fix) |
| `@Observable` / `@ObservedObject` | `@Model` class + `@Bindable let` |
| `.onAppear` / `.onDisappear` | `override func onMount(_:)` / `onUnmount(_:)` |
| `Binding(get:set:)` in a body | `$state`, `$state.member`, `$model.property`, `.constant(v)` (F14). A real `Binding` is for hand-built trees |
| `if case …`, `switch` in a body | An expression over state (`if self.mode == .editing`) (F2) |
| `GeometryReader` | `.onGeometryChange(for: T.self) { … }` |
| `.contextMenu`, `.toolbar` in a body | Not in the catalog yet (F4): hand-built trees only |
| `Color.white`, `.font(.custom(…))` | A role (`.label`, `.accent`), `.system` type: the design-system skill |

## 5. What actually goes wrong

From the project's history (`docs/UIAuthoringSkillPlan.md` §2):

- **A component of your own in a body** (F4, the most frequent). One agent gave up on
  `@Component` after it. See §4's second row.
- **A list over `self.model.items`** (F10). Mirror the array (§2's third row).
- **A row whose item changed but whose `id` didn't keeps its old element.** Give such rows an id
  that changes with what they show, or have them read the model.
- **A binding without `$`** (F14): `isPresented: self.flag` → `isPresented: $flag`.
- **A hand-built control never given its value back.** A control reports an edit and waits for
  its setter (`setText`, `setIsOn`). Use its `Binding` initializer outside a body.
- **An action that removes what a presentation hangs from** leaves it open: set its
  `isPresented` state to false in the action first.
- **Shared state mutated from two windows' threads** (#109): use a `@Model`, or a lock.
- **A handler in a hand-built tree** keeps what it captures: `[weak self]`. Nothing clears it.

## 6. Also part of UI code

- **Hot reload** takes most edits live, but a new `@State`, a body change that adds an element or
  a reactive read (a new generated field), or a new override needs a relaunch:
  `docs/HotReload.md` ▸ What needs a relaunch.
- **Window state** that survives relaunch goes in the window's `UISceneStorage`
  (`Sources/MetalGraphicsCore/Storage/UIStorage.swift`); it locks, so a command may set it from
  the main thread.
- **Keys and focus:** `.focusable`, `.focused`, `.onKeyPress`; Escape and ⌘[ already go back in
  a navigation stack. `KeyboardDemo` shows them.
- **Environment:** `@Environment(\.dismiss)` and `\.isPresented` inside presented content.
- **Labels:** every control needs text, a prompt or `.help(_:)`, so automation can reach it.

## 7. Immediate mode

For UI that changes every frame (a HUD, a live readout): `ImmediateUI`, one closure run per
frame, as a scene (`AppScene(_:id:mode:frame:)`) or an `ImmediateRegion` inside a retained tree.
It never imports `MetalGraphicsLib`, and a steady frame allocates nothing. Read
`docs/ImmediateMode.md` and the performance skill §7b before writing any.

## 8. Before finishing

Say which kind of code you chose (§2) and why, and anything you added to `ElementCatalog.swift`.
