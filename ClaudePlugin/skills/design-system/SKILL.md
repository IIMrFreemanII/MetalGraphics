---
name: design-system
description: Frosted-glass design system checklist for apps built on MetalGraphics. Use before building or restyling any UI — a screen, panel, page, row, bar, popover or control — and when reviewing UI, so it uses the theme's roles, hues, type, radii and glass, reuses the library's components instead of copying them, matches the design canvas in light and dark, and is tested for it.
---

# The design system in an app on MetalGraphics

One theme draws everything: frosted glass, light and dark, following the system. The visual
reference is the design canvas **"MetalGraphics Frosted Glass"**
(https://claude.ai/artifact/MxLvtzovjjZmjCcsg5ntF7, a Design System artifact: each board is a file
`project/components/<Name>/preview.html`, read with `list_files`/`read_file`): an **Editor**, a
**Demo** and a **Components** board, each in light and dark. The tokens and how they reach the
screen are in `<MetalGraphics>/docs/DesignSystem.md`; read the section a rule points at when it
applies.

`<MetalGraphics>` is the library's checkout: `../MetalGraphics` beside your app when the app
depends on it by path, else `.build/checkouts/MetalGraphics`.

## 1. Before writing: find the board and the component

This skill is how UI looks. How its code is written is the `ui-authoring` skill: load both for
new UI.

- Find what you are building on the canvas (read it with the Artifact tool's `read` action) and
  note its sizes, states and colours. If it is not there, say so. An app's own screens may have
  a board of the app's own; ask the user.
- Reuse before writing. Most UI is one of these:

  | You need | Use |
  |---|---|
  | a row in a sidebar, tree, outline, list, results, completion | `ListRow`; `.prominent` for a menu-like list; `ListRow(label, subtitle:, detail:, status:)` for a problem or a two-line row |
  | a symbol kind's letter tile | `KindBadge("S", color: .hue(.badgeStruct))` |
  | a small glyph (chevron, folder, document, magnifier, cross, check) | `Image(icon:)` with a `ThemeIcon` |
  | a button | `Button` with `.buttonStyle(.bordered / .borderedProminent / .borderless / .plain)`, never a tappable `Rectangle` |
  | a text field with an icon | `TextField(...).leadingIcon(.magnifier)` |
  | settings, a form | `Form` / `Section`: the 600 pt column, outlined cards, 240 pt fields |
  | a sidebar and a detail | `NavigationSplitView`; a page's background with `.navigationBackground(_:)` |
  | tabs of panels or documents | a `DockArea` with `DockPanelKind(..., tabStyle: .panel / .document)`; `setEdited`, `setBadge`, `setIcon` |
  | a menu, a context menu | `Menu`, `MenuItem`, `MenuSeparator`; `.contextMenu { }`; `MenuPanel` in place |
  | a tooltip, a hover card | `.help(_:)`; `Tooltip(text, multiline:)` |
  | a sheet's, an alert's, a popover's card | `.sheet` with `SheetLayout`, `.alert`, `.confirmationDialog`, `.popover`; `Sheet`, `Alert`, `Popover` in place |
  | an on/off chip, a find bar, completion, a status line | `ToggleChip`, `FindBar`, `CompletionList`, `StatusBar` |
  | a sidebar's title or link, a bar's items | `SidebarTitle`, `SidebarLink`, `Sidebar(title:)`; `.toolbar(leading:trailing:)` on a stack's page |
  | window or dock chrome | `TrafficLights`, `TitleBar`, `FloatingPanel`, `DropMarkers`, `DockTabBar` |
  | a colour or a date panel | `ColorWell`, `ColorPickerPanel`, `CalendarView`, `TimePanel` |
  | a subtree in the other appearance | `.colorScheme(.dark)`, `.theme(_:)` |
  | any other floating surface | `.glass(.popover / .menu / .tooltip / .sheet / .floatingPanel, in:)` |
  | code or styled text | `TextEditor`; its look is `Theme.editor` |

- Every component has a story in the library's Storybook (`swift run Storybook` in
  `<MetalGraphics>`): look there first.
- **A shape the library lacks goes into the library, not into your app.** A copy in each app
  drifts from the canvas and from the other copies. Open `<MetalGraphics>` and add it there, with
  its web version's props, a story and an immediate counterpart: the library's own
  `design-system` skill (`<MetalGraphics>/.claude/skills/design-system/SKILL.md`) has the
  checklist. Something truly specific to your app (a viewport overlay, a game HUD) stays in the
  app, built from the library's tokens.

## 2. Tokens only

- **Colours are roles or palette hues.** `.label`, `.secondaryLabel`, `.tertiaryLabel`,
  `.separator`, `.border`, `.fill`, `.hover`, `.pressed`, `.selection`, `.accent`,
  `.accentForeground`, `.destructive`, `.warning`, `.success`, `.contentBackground`,
  `.groupedBackground`, `.card`, `.sidebarTint`, `.barTint`, `.shadow`… (the full list is
  `ThemeColor` in `<MetalGraphics>/Sources/MetalGraphicsCore/Theme/Theme.swift`).
  Colours told apart by hue alone — swatches, badges, file types, charts — are `.hue(.orange)`
  (`ThemeHue`). Never `float4(0.6, 0.6, 0.63, 1)`, `float4(hex:)` or `.white`/`.black` for UI:
  your app's design lint test fails on them (§6).
- A role carries its alpha: `.accent.withAlpha(0.18)`. Colour arithmetic (mixing, brightening)
  needs the plain colour: `renderer.resolve(color)` in drawing code.
- A colour that is not a token on purpose (a user-picked colour, a scene's material) keeps its
  literal with `// design: <reason>` on the same line.
- **Missing token?** It goes into the library's theme, in both `Theme.light` and `Theme.dark`,
  with a line in `<MetalGraphics>/docs/DesignSystem.md` ▸ Tokens. Never a literal in the app.
- **Type** from `theme.typography` (`body` 13, `callout` 12, `subheadline` 11, `headline` 13
  semibold, `mono` 12.5…), all JetBrains Mono: `.system` draws the bundled face, so never
  `.custom` a family for UI text. **Radii** from `theme.radii` (xs 3 badges, sm 5, md 6 rows,
  buttons, fields, lg 10 cards and popovers, xl 12 sheets), **spacing** from `theme.spacing`,
  **shadows** from `theme.shadows`, **motion** from `theme.motion` (hover 0.12 s ease-out).
  Build-time code reads `Theme.current`, and only for what is the same in light and dark;
  drawing code reads `renderer.theme`.

## 3. Sizes: the canvas's, as named constants

Reuse the library's numbers; a new one goes in a named constant, not a literal in a view:

- rows 24 (lists) and 26 (sidebar links), inset 8 (10 in a sidebar), radius 6
- hairlines 0.5 pt in `.separator`; control borders 0.5 pt in `.border`
- bars: 30 (panel tabs), 40 (document tabs, the dock's title-bar row), 52 (a bar sharing the
  title bar), 38 (a navigation bar below the top), 24 (status bar), 34–36 (toolbars, find bar)
- sidebar 232 wide; form column ≤ 600, fields 240
- `NavigationMetrics`, `FormMetrics`, `DockTabMetrics`, `TitleBarInsets`, `ListRow`'s init.

## 4. States

- Everything interactive has the Components board's states: rest, **hover** (`.hover`, or
  `.fillHover` on a bordered control), **pressed** (`.pressed` / `.fillPressed`), **selected**
  (`.selection` with the label medium weight; `.accent` fill with `.accentForeground` text in a
  prominent list), **disabled**, and a **focus ring** (`.focusRing`) on what takes keys.
- Hover and press only redraw: change a flag, invalidate `.render`, and skip the write when it
  is unchanged (performance skill §2). A weight change is a layout.
- Secondary text is `.secondaryLabel`, placeholder `.placeholder`, never a dimmed `.label`.

## 5. Light and dark, glass and the title bar

- Check both appearances. A role or hue is resolved when drawn, so an appearance switch
  rebuilds nothing; anything that keeps a resolved colour must be a `ThemeObserving` element.
- What text sits on is opaque (`.contentBackground`, `.groupedBackground`, `.card`); glass is for
  surfaces over content (§1 table) and chrome tints (`.sidebarTint`, `.barTint`).
- Translucent windows: `RetainedScene(..., chrome: .translucent)`. The tree runs under the title
  bar: anything that can sit at the window's top makes room for it and marks its empty parts
  draggable (`TitleBarInsets.current`, `TitleBarPlacement`, `TitleBarInsets.addDragRegion`;
  `<MetalGraphics>/docs/DesignSystem.md` ▸ Window chrome).

## 6. Verify

- Your app's tests hold its sources to the colour rule with `MetalGraphicsTesting`:
  `try DesignLint.assertThemeColours([.init("Sources/MyApp")])`. Keep that test green.
- A `UIHarness` or `HeadlessApp` test for the sizes and states that matter, and a golden in light
  and in dark (`h.context.setTheme(.dark)`): the `ui-tests` skill.
- For a visible change, a capture through MCP in light and dark (`app-control`), next to the
  board.

## 7. Before finishing

State in the summary:

- which board (and part of it) the change matches, or that it has none;
- the components and tokens it reused, and anything it added to the library;
- any deliberate departure from the canvas, and why.
