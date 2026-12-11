---
name: design-system
description: Frosted-glass design system checklist for MetalGraphics. Use before building or restyling any UI — a new element, control, panel, page, row, bar, popover or demo in MetalGraphicsLib, the Demo or the Editor — and when reviewing UI, so it uses the theme's roles, hues, type, radii and glass, reuses the existing components, matches the design canvas in light and dark, and is tested for it.
---

# The design system in MetalGraphics

The checklist every app on the library follows is in the Claude plugin: **read
`ClaudePlugin/skills/design-system/SKILL.md` first.** In this repository `<MetalGraphics>` is the
repository root. This page adds what holds for the library itself.

## The library's own UI

- The immediate-mode UI (`Sources/ImmediateUI`) follows the same rules: its widgets take colours
  as roles and sizes from the theme, match the same boards, have goldens light and dark, and a
  component added to the design system needs an immediate counterpart or a reason
  (`ImmediateParityTests`). Its Storybook group is *Immediate*.
- Where a reused component lives: `ListRow` in `Layout/ListRow.swift`, new glyphs as a
  `ThemeIcon` case, find bar and status line in `TextEditor/Chrome/`, window and dock chrome in
  `Docking/DockChrome.swift` (all under `Sources/MetalGraphicsLib/RetainedModeUI`).

## Adding a component (also when an app asks for one)

A shape the design system has and the library lacks goes into the library, never into one app:

- public, in `Sources/MetalGraphicsLib/RetainedModeUI/`, with the props of its web version
  (`DesignSystemWeb/meta.mjs`);
- a line in `docs/DesignSystem.md` ▸ Components;
- a `TypeSpec` in `ElementCatalog.swift`, so a `@Component` body can hold it;
- a story (`docs/Storybook.md`) and its immediate counterpart and story (`ParityTests` and
  `ImmediateStorybookTests.ParityTests` fail otherwise);
- for a new component, offer to draw it on the canvas's Components board first so the user can
  review it before it is built.

## Adding a token

A `ThemeColor` case or a `ThemePalette` hue in `Theme.swift`, with a value in **both**
`Theme.light` and `Theme.dark` (`Theme+Presets.swift`), and a line in `docs/DesignSystem.md` ▸
Tokens. Take the value from the canvas's token objects, and add it there too if it is new.

## Verify

- `swift test --filter DesignLintTests` passes (the full suite runs it too). It runs
  `DesignLint` (`Sources/MetalGraphicsTesting`) over the library's and apps' UI folders.
- A `UIHarness` test for the sizes and states that matter (see `TitleBarTests`,
  `DockTabStyleTests`), goldens light and dark: the `ui-tests` skill.
- For a visible change, a screenshot of the real app (`drive-app` skill) in light and dark, next
  to the board; and say whether the canvas should be updated to match (offer it; do not change
  it unasked).
