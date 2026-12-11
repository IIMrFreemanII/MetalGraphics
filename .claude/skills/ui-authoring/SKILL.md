---
name: ui-authoring
description: "How UI code is written in MetalGraphics: @Component, @State, lists, @Model, element classes, ElementCatalog, windows, immediate frames. Use before writing or changing any view, @Component, element class, window or immediate frame, or when a view doesn't update. Looks like SwiftUI but is not: body is never run and there is no diffing. Load design-system, performance and automation-first as the change needs."
---

# Writing UI code in MetalGraphics

The skill itself is the one every app on the library gets, in the Claude plugin:
**read `ClaudePlugin/skills/ui-authoring/SKILL.md` first** (and its `references/`). In this
repository `<MetalGraphics>` is the repository root. This page adds what holds only here.

## In this repository

- **A reusable library component** is an element class + a `TypeSpec` in
  `Sources/ReactiveUIMacrosPlugin/ElementCatalog.swift`, a story **and** its immediate counterpart
  and story: the parity tests fail without them; never drop the story to pass them
  (`ClaudePlugin/skills/ui-authoring/references/custom-element.md`).
- **Windows** of the built-in apps are in their scenes (`Sources/Demo/AppScenes.swift`).
- **Hot reload** takes most edits live, but a new `@State`, a body change that adds an element or
  a reactive read, or a new override needs a relaunch: `docs/HotReload.md` ▸ What needs a
  relaunch.
- **Checking it:** `ui-tests`; `drive-app` for real input and windowing.
- Shipping steps (story, goldens, smoke check, docs) are in CLAUDE.md and those skills.
- The plugin's skill examples compile and run in `SkillExamplesTests`: an edit to a quoted example
  changes `Tests/MetalGraphicsLibTests/SkillExamples.swift` too.
