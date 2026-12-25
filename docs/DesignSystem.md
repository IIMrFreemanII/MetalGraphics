# Design system: frosted glass

One theme for MetalGraphicsLib, the Demo and the Editor, in light and dark, following the
system appearance. Window chrome lets the desktop through, blurred by macOS; popovers, menus,
sheets, tooltips and floating dock panels are the library's own glass over the app; what text
sits on is opaque. The visual reference is the design canvas "MetalGraphics Frosted Glass".

Code: `Sources/MetalGraphicsLib/RetainedModeUI/Theme/` (`Theme.swift`, `Theme+Presets.swift`,
`ThemeStore.swift`, `AppearanceObserver.swift`).

## Elevation

Bottom to top:

| Level | What | How it is drawn |
|---|---|---|
| Desktop | behind a translucent window | the system's `NSVisualEffectView` (`.sidebar`), one per window |
| Chrome | sidebars, bars, tab bars, dock gaps | `.sidebarTint`, `.barTint`, `.gapTint`: translucent tints over the system blur |
| Content | code, console, forms, pages | opaque: `.contentBackground`, `.groupedBackground`, `.card` |
| Popover, menu | completion, pickers, `.popover` | `.glass(.popover)` / `.menu`: in-app blur, tint gradient, rim, `shadow` |
| Sheet, alert | modals, quick open | `.glass(.sheet)` over `.scrim` |
| Tooltip | hover info | `.glass(.tooltip)`, nearly opaque |

## Tokens

A `Theme` (`Theme.light`, `Theme.dark`) holds:

- `colors`: one colour per `ThemeColor` role. Labels are alpha-based (`label` is black or white
  at 85%) so they read on glass.
  - Text: `label`, `secondaryLabel`, `tertiaryLabel`, `placeholder`.
  - Tints: `accent` (#007AFF / #0A84FF), `accentForeground`, `destructive`, `warning`, `success`, `info`.
  - Lines: `separator`, `border`, `focusRing`.
  - Controls: `fill`, `fillHover`, `fillPressed`, `controlBackground`, `controlButton`,
    `segmentSelected`, `controlKnob`.
  - Interaction: `hover`, `pressed`, `selection` (every selected row), `selectionInactive`, `selectedTab`.
  - Surfaces: `contentBackground`, `groupedBackground`, `card`, `windowBackground`.
  - Chrome: `sidebarTint`, `barTint`, `barOverContent`, `gapTint`.
  - Overlays: `scrim`, `scrollIndicator`, `shadow`.
- `palette`: hues for badges and swatches.
- `chart`: a chart's colours (`ThemeChartColors`): eight series colours in order, `.chart(0)` …
  `.chart(7)` (then they wrap), built from the hues and kept apart for common colour vision
  deficiencies, and two ramps, `.chartRamp(.sequential, t)` (heatmaps, density) and
  `.chartRamp(.diverging, t)` (deltas), each in light and dark. Resolved when drawn, like roles;
  exported as `--mg-chart-1…8`, `--mg-chart-seq-1…7`, `--mg-chart-div-1…9`.
- `materials`: a `GlassMaterial` per `ThemeMaterial` (`popover`, `menu`, `tooltip`, `sheet`,
  `floatingPanel`, `dropMarker`, `bar`).
- `typography`: JetBrains Mono throughout, with its ligatures, as the design canvas and the web
  mirror draw it. largeTitle 26, title 22, title2 17, title3 15, headline 13 semibold, body 13,
  callout 12, subheadline 11, footnote 10, mono 12.5. The same in light and dark, so switching
  appearance never lays anything out.
- **Type.** `.system` fonts and the text styles draw in JetBrains Mono, which the library
  bundles (`Resources/Fonts`, SIL OFL 1.1) in four weights: regular, medium, semibold and bold;
  lighter weights draw regular and heavier bold. It keeps SF's line box, its glyphs centred in
  it as the web's `line-height` places them, so rows, buttons and fields keep their heights;
  only the widths of text change. `.rounded` and `.serif` stay SF's, and
  `TextFont.systemFamily = .sanFrancisco`, set before the first window, makes `.system` SF.
  The trees never register the faces; an app whose own AppKit views (a terminal, a text view)
  should draw JetBrains Mono calls `TextFont.registerBundledFonts()` once at launch, and
  `NSFont(name: "JetBrainsMono-Regular", size:)` then finds it.
- `spacing` (2 to 32), `radii` (xs 3 badges, sm 5 rows, md 6 buttons and fields, lg 10 cards
  and popovers, xl 12 sheets), `shadows`, `motion` (`hover`, `interaction`, `dock`, `navigation`,
  `presentation`, and `flash` 0.9 s ease-out: a row pointed out from elsewhere fading).
- `editor`: the `EditorTheme` a `TextEditor` shows unless it was given one.

## Using it

**Roles as colours.** A role is a `float4` (`float4.role(.secondaryLabel)`, or by name:
`.secondaryLabel`), so anything that takes a colour takes one, reactive setters included:

```swift
Text("Build succeeded").foregroundStyle(.secondaryLabel)
row.background(self.selected ? .selection : .clear, in: .rect(cornerRadius: 5))
Rectangle(.separator).frame(height: 0.5)
```

A role is resolved when drawn (`Graphics2D.resolve`), so it follows the appearance with nothing
rebuilt. It carries its own alpha (`.accent.withAlpha(0.18)`); an opacity scales it as any alpha.
Colour arithmetic needs a plain colour: `renderer.resolve(color)` in drawing code,
`Theme.current.resolve(color)` elsewhere. Between two roles a colour animates through what they
are in the current theme, then lands on the role.

**Palette hues as colours.** `.hue(.teal)`, `.hue(.badgeStruct)`, `.hue(.folder)`: a
`ThemePalette` entry, resolved when drawn like a role, for colours told apart by hue alone.
`.cyan`, `.coral` and `.gold` are a figure's left side, its right side and what both share.

**Glass by role.** `.glass(.popover, in: .rect(cornerRadius: 10))` draws the theme's material.

**Drawing code** reads `renderer.theme`. **Building code** (an `init`) reads `Theme.current`,
this thread's window's theme; only use it for what does not differ between light and dark
(type, radii, spacing).

**More than colours.** An element that keeps more of the theme conforms to `ThemeObserving` and
registers with `UIContext.addThemeObserver` on mount (see `TextEditor`).

**Custom themes.** `ThemeStore.shared.setThemes(light: Theme.light.with { $0.colors[.accent] = ... }, dark: ...)`.
`ThemeStore.shared.appearanceOverride = .dark` forces an appearance.

**In components.** `@Bindable let themes: ThemeStore = .shared` reads the theme reactively.

**A subtree in another appearance.** `.colorScheme(.dark)` draws an element and everything in it
with the store's dark theme whatever its window shows; `.theme(_:)` with a theme of its own
(`ThemeScopeElement`). The render loop carries the nearest scope per drawn element and swaps the
renderer's theme where one starts or ends, so nothing is rebuilt; popovers shown from inside a
scope, shadows, text editors and role animations take its theme too. A window without scopes pays
nothing per frame. What is read from `Theme.current` while building (type, metrics) stays the
window's, so a scope's theme should share its typography, as light and dark do; a presentation in
a window of its own does not inherit a scope. The Storybook's side by side is two scopes.

## Components

The shapes the design canvas draws, in the library. Each has a story in the Storybook
(`swift run Storybook`, `docs/Storybook.md`), with the same props as its web version:

- **`ListRow`**: every row of a sidebar, tree, outline, problems list, quick open or completion
  list. A fixed height (24 by default), inset 8 from the sides, a rounded `.hover` highlight
  and a `.selection` one with the label medium weight; `selectionStyle: .prominent` fills with
  the accent instead (completion, quick open). Hover is tracked by the row and only redraws.
  Set `onActivate` when an action needs the pointer's `Input` modifiers (for example,
  Command-click multi-selection); it replaces the ordinary `action` callback when supplied.
- **`PaneHeader(title, detail:, trailing:)`**: the row on top of a panel: a headline title and a
  count or detail in the secondary caption, a spacer, an optional trailing control, 36 pt high
  with 10 pt insets (`PaneHeaderMetrics`) and a 0.5 pt `.separator` under it. `setTitle` and
  `setDetail` skip an unchanged value.
- **`EditableListRow(label, badge:, badgeColor:, detail:, selected:)`**: a 26 pt `ListRow` with a
  `KindBadge` that `beginEditing()` swaps for a `TextField` holding the label, all selected: Return
  or focus leaving calls `onRename`, Escape cancels. `wrapRow { $0.draggable(…).contextMenu(…) }`
  wraps the normal row before it mounts; `onActivate` is the row's. In a tree, `arrowColumn: true`
  gives it a `TreeRow`'s arrow before the badge (`expanded:`, `setExpanded`, `onToggle`).
- **`TreeRow(label, detail:, depth:, expanded:, selected:, visibility:)`**: a row of a tree over a
  `ListRow`: 14 pt further in for each level, a 12 pt arrow column (empty when `expanded` is nil), the
  label, a count, and an eye that shows while the row is hovered. A `.hidden` row keeps a struck eye
  and a `.tertiaryLabel` label, a `.partial` one an open eye. It reports `onActivate`, `onToggle` and
  `onEye`; its arrow and eye are "Open …" and "Hide …" to automation. Put the rows in a `LazyVStack`.
- **`DockPanelKind(..., tabStyle: .rail)`**: a dock group as an icon rail, a 40 pt column of 28 pt
  tiles (selected on `.selection` with an `.accent` icon) beside the shown panel; clicking the shown
  tile collapses it to the column (`DockRail` story, `docs/Docking.md`). Its icons: `ThemeIcon`
  `layers`, `inspector`, `sun`, `photo`, `plus`, `ellipsis`, `sparkle`, `shading`, `refresh`.
- **`WrapStack(alignment:spacing:lineSpacing:)`** (and `ui.wrapStack`): chips, tags and
  suggestions left to right, wrapping onto the next line when the width runs out. Each child at
  its ideal size, no wider than a line; the stack as wide as its widest line. `alignment.horizontal`
  places the lines, `alignment.vertical` each child within its line. A chip row's gaps are 6 pt.
- **`KindBadge("S", color: .hue(.badgeStruct))`**: a symbol's kind, 16 pt, white letter.
- **`Chart { LineMark(…); BarMark(…) }`** (and `ui.chart`): the marks grammar of `docs/Charts.md`:
  plot padding 8, grid lines 1 pt in `.separator`, tick labels in footnote type in
  `.tertiaryLabel`, data lines 1.5 pt, bars rounded 3 at the end they grow to, sectors 1.5 pt apart,
  a donut's hole 0.6 of its radius, the tooltip on `.glass(.tooltip)` rounded 6, legend swatches
  8 pt (`ChartMetrics`, `ChartLegendMetrics`). With `Sparkline`, `StatTile` (a card rounded 10,
  ▲ in `.success`, ▼ in `.destructive`) and `Gauge` (accent, or success, warning, destructive past
  its thresholds). Board: *Charts* (`DesignSystemWeb/boards/ChartsBoard.html`).
- **`FrameStrip(phases:phaseCount:kinds:hues:)`** (and `ui.frameStrip`): a bar per frame stacked by
  phase hue, 5 pt wide 7 apart right of a 40 pt gutter, dashed 120 Hz and 60 Hz budget rules in
  `.tertiaryLabel`, a `.destructive` dot over a frame past 60 Hz, idle frames at 35 %, wakes as a
  dashed outline, the others dimmed to 55 % while one is hovered, a 1.5 pt `.accent` outline on
  the selected one, `.accent` at 12 % behind a range. One engine, `FrameStripEngine`, in `MetalGraphicsCore/Profiling`.
- **`TimelineTrack(zones:)`** (and `ui.timelineTrack`): one thread's zones on a time axis, boxes
  18 pt tall in rows 2 pt apart, rounded `radii.xs`, the zone's hue at 30 % (46 % hovered), a
  1.5 pt `.accent` outline when selected, the name in footnote type in a box wider than 34 pt and
  its duration in `.secondaryLabel` past 110 pt (`TimelineTrackEngine`).
- **`FlameGraph(nodes:)`** (and `ui.flameGraph`): an icicle of aggregated zones, drawn and
  labelled as the track's boxes are (`FlameGraphEngine`).
- **`Image(icon: .folder)`**: the design's glyphs (`ThemeIcon`: chevrons, folder, document,
  magnifier, cross, up-down arrows, check, `compare` and `save`, the transport glyphs `play`, `pause`,
  `stepForward`, `stepBack`, `rewind` and `record`, `nodes`, `timeline`, `study`, `orbit`, `braces`, `zoomIn`,
  `zoomOut`, `minus`, and a rig's `mirror`, `reset`, `key`, `keyFilled`, `expand`, `loop`, `playBack`, `figure`,
  `columns`, `speaker` and `speakerOff`, and a list of steps' `grip`, `eye`, `clock`, `warning`, `pickFaces`, `pickEdges` and
  `pickPoints`, and a modelling bar's `extrude`, `inset`, `loopCut`, `bridge`, `fill` and `bevel` among them), SVGs baked once into the atlas and tinted like text.
- **`AnimatedIcon(.folder)`**: the 63 animated glyphs (`AnimatedGlyph`) of the Claude Design
  template "Animated icons": its 56 (chevrons, folder, document, trash, bell, lock, eye,
  play/pause, sort, splits, sidebars, the Swift and file-type documents, language badges…) and
  seven in its manner (calendar, clock, color, slider, toggle, code, dock). Each is its own box,
  the static `ThemeIcon`'s size at `.scale(1)` (`.iconSize(n)` fits the longer side to n). Its
  host (the nearest `HittableView`: a `ListRow`, a `Button`, any `.onHover`) plays it as the
  template's host does: a one-shot as the pointer enters, a pose held while it stays, a squash
  while pressed (a host that takes no press itself, a row tapped on mouse down, still tells its
  icons the button is down: `HittableView.isPointerDown`). `active: Bool?` holds a state (nil for none: the checkmark drawn, sort
  unsorted); `loop` repeats a motion; `mount` plays an entrance, `replay` again. Each glyph is
  its markup and CSS as the template writes them (`AnimatedGlyph+Template.swift`), read by
  `AnimatedGlyphStyle` and evaluated as a browser would: matching rules, transitions (the
  template's spring, `spring(210, .38)`, settling in 1.338 s), keyframe animations over them;
  the same source is exported to `DesignSystemWeb/generated/animated-icons.json`. Shapes are
  baked once per window and shared; a part moves by its vector item's transform. It draws only
  while something moves; loops and the spinner step on timed wakes at 30 Hz. Caps and joins are
  round, as every vector stroke here is; the web draws the template's butt caps and miters. The
  components draw their glyphs with it: `DisclosureGroup`'s chevron (`.chevronRight` turned),
  `Picker`'s arrows and checks (and `Menu`'s items'), `Stepper`'s keys (`.stepperMinus`,
  `.stepperPlus`, active at the end of the range), `TextField.leadingIcon`, `SidebarLink`'s icon,
  `FindBar`'s and `CalendarView`'s ‹ ›, a menu button's ⌄, a dock tab's document and close cross,
  and the code editor's fold marks (`AnimatedIcon.draw`, without motion). A `ThemeIcon` maps to
  the glyph of the same name.
- **Buttons** fill `.fillHover`/`.hover` while hovered and `.fillPressed` while pressed;
  prominent ones lighten and darken their tint.
- **Forms** are a column at most 600 wide, centred, of outlined cards; section headers are 12 pt
  semibold, footers 11 pt; a labelled text field in a row is 240 wide at its trailing edge.
  `.navigationBackground(.groupedBackground)` draws a page on the grouped background edge to edge.
- **A text field** can show an icon before its text: `.leadingIcon(.magnifier)`.
- **A menu picker** ends in an accent tile with up-down arrows.
- **Dock tabs** come in two styles, `.panel` and `.document` (`docs/Docking.md`, Tabs).
- **The code editor** of the theme is JetBrains Mono 12.5 on 20 pt lines with a 52 pt gutter
  (`EditorTheme.lineHeight`, `.minGutterWidth`).
- **`ListRow(label, subtitle:, detail:, status:)`**: a row with its label, a second line in the
  secondary colour, a detail at the trailing edge and a severity square (`ListRowStatus`); the
  Problems list's 38 pt rows. `KindBadge.color(forLetter:)` gives a kind's hue.
- **Editor chrome** (`TextEditor/Chrome/`): `FindBar` (query, count, ‹ ›, `ToggleChip` Aa / Word /
  .*, replace, Done; controlled like a text field), `CompletionList` (`CompletionItem` rows on
  menu glass with the selected one's detail), `StatusBar` (24 pt: position, problem, file). The
  Editor's file tab is built from them.
- **Surfaces** (`Presentation/`): `Tooltip` (one line, or `multiline` a 420 pt hover card) and
  `.help(_:edge:)`, which shows one after a 0.6 s rest, below the element or, with `.trailing`, on its right (a dock rail's tiles); `Menu`, `MenuItem`, `MenuSeparator`,
  `MenuSectionHeader` (a footnote heading over a group, in line with the item labels; not an item,
  skipped by the arrow keys), `Submenu(title) { items }` (an item with a chevron: a rest of
  `MenuMetrics.submenuDelay`, a click or → opens a second panel at its right, or its left at the
  window's edge; choosing in it closes the whole menu, Escape and ← close the panel alone),
  `MenuSearch` (a field first in a menu: it finds the items of the menu and its submenus as you type, and has the keyboard while the
  menu is open, the arrows and Return still the menu's),
  `MenuPanel` and `.contextMenu { }` (a right click); `Popover`, `Sheet`, `SheetLayout`, `Alert`
  (`AlertLayout`) and `ConfirmationDialog` shown in place, on the cards the presentations use
  (`CardChrome`); `Scrim`.
- **Pickers**: `ColorWell`, `ColorPickerPanel`, `CalendarView` and `TimePanel`, what a
  `ColorPicker` and a `DatePicker` open; `Picker.menuIndicator(.hidden)` for a pill.
  `ColorWell(color, supportsOpacity:, label:, onColorChange:)` is a control on its own when it has
  `onColorChange`: 44 × 24, a bezel that darkens on hover and press (`.fillHover`, `.fillPressed`),
  a `.focusRing` while focused, and a click or Space or Return opens a `ColorPickerPanel` in a
  popover; each pick calls `onColorChange` and updates the face, `onEditingChanged` brackets the
  panel's being open (one undo step), and `label` names it for automation and its tooltip.
- **`Slider.onEditingChanged`**: `true` when a press on the track or knob begins an edit (before
  the first value it reports) and `false` when the press ends, once per gesture, also for a click
  that moves nothing; nothing from a disabled slider. `Slider(…, tint: .hue(.cyan))` fills the track
  in the colour of what the value belongs to, instead of the accent.
- **`TimelineRuler(position:, last:, step:, major:, marks:)`**: a timeline's ruler, 34 pt high: a tall
  `.secondaryLabel` tick every `major`, four short ones between two while there is room, a diamond
  for each `TimelineMark` (a key, in a colour of its own if it has one) and an `.accent` playhead that
  a click or a drag moves (`onSeek`, whole steps; `onEditingChanged` around a press). Only a change
  of position, length or marks redraws.
- **`NodeCard(NodeCardContent)`** (and `NodeCardDrawing`): a node of a graph editor, as the design
  canvas's `NodeCard`: 250 wide, a 28 pt header on the category hue at 8% with a hue tile holding
  the title's first letter, the title (headline) and an optional status (footnote), a 24 pt row
  per input/output pair with 11 pt dots centred on the card's edges (filled in the socket's hue
  when linked, a 2 pt ring when not; outputs always filled) and subheadline names, 24 pt widget
  rows with the value in a `.fill` well (40 to 150 wide), 8 pt below, radius `lg`, `.card` fill,
  a 0.5 pt `.border` or, selected, a 2 pt `.accent` ring under the float shadow. `NodeCardMetrics`
  gives the size and socket centres; `NodeCardDrawing.draw` and `drawWire` draw into any
  `Graphics2D`, so a canvas that pans and zooms many cards in one view reuses them (keep a
  `NodeCardLayout` per card: it holds the shaped text). Departures: the title is 13 pt (the
  theme's `headline`, the web's 12.5), the shadow is stacked translucent copies, and the web's
  running spinner is a ring that fills with the steps and does not spin (so a running graph stays
  idle between steps). Run states (`NodeCardState`): running rings the card 2 pt in `.warning`,
  failed in `.destructive` with a warning sign; cached shows a check; the badge text is
  `.secondaryLabel` footnote. A preview (`NodeCardPreview`) is a `.fill` well, radius `md`, the
  image fitted in it (or "No result yet" in `.tertiaryLabel`), or hangs 8 pt under the card with
  the popover shadow. Collapsed: the header alone, 180 wide, all corners `lg`, one dot at each
  end. A Reroute: a 44 by 22 `.card` capsule edged in its hue (`.accent` selected), 10 pt dots.
- **`NodeGraph(label, nodes:links:selection:viewport:onEdit:)`**: those cards on a canvas, as the
  design canvas's *Screens ▸ Workflow graph* board: `.contentBackground` under a dot every 20
  points in `.tertiaryLabel` at 55% (1.6 pt across), wires in the output socket's hue, 2 view
  points wide (at least 1.25), wider over the selection and when hovered, the rest dimmed towards
  the canvas while something is selected; a selected wire has a `.accent` halo; a dragged wire is
  dashed; the marquee is `.accent` at 12% with a 1 pt `.accent` edge. Departures: the board's
  result strip and preview area belong to the app. `wireStyle`: curved, right-angle (corners
  rounded 8) or straight. Below zoom 0.6 a card is its header band (the hue at 50%), its dots and
  its title in the hue, 13 points on screen (`NodeCardDetail.title`). Groups: a body of the hue
  at 10%, a 28-point bar at 30% with the semibold title, a 1-point edge at 55% (2-point accent
  selected), a corner grip; zoomed out the title floats above in a capsule at 45%. The minimap
  (`minimap: true`): 200 by 130 on the `.floatingPanel` glass with the popover shadow and a
  hairline `.border`, groups at 18% and cards at 70% of their hues, the part in view in
  `.selection` with a 1 pt `.accent` edge (AIStudio's). `docs/NodeGraph.md`.
- **Media** (`docs/MediaViews.md`):
  - **`SpectrumView`**: columns in `.chart(0)` on `.contentBackground`, the louder the less see-through; the
    frequencies as `.secondaryLabel` captions at the left, marks as lines from `.chart(1)` on with their names at the end.
  - **`ImageViewer`**: the image fitted with 24 points round it under the popover shadow. The
    split's divider is 2 points of `.controlKnob` with a 28-point `.controlKnob` knob (control
    shadow) and ‹ › in `.label`. "A" and "B" sit in tooltip-glass capsules, 20 points in from the
    bottom corners. Placeholders are `.tertiaryLabel` and `.secondaryLabel` subheadline.
  - **`MaskPainter`**: the mask in `.destructive` at 50% over the image. The brush ring is a 1.2-point
    `.label` stroke (`.secondaryLabel` erasing) over a 3-point `.contentBackground` one.
  - **`MediaPlayer`**: waveform bars at 70% of their slot, rounded, played in `.accent` and the rest
    in `.tertiaryLabel`. The play button is an `.accent` circle (44, or 28 compact) with the theme's
    play and pause icons in `.accentForeground`. The time is `.secondaryLabel` (title3, or footnote
    compact) and the name `.tertiaryLabel` subheadline. The compact row is on `.controlBackground`
    at radius `md`.
  - Departures from AIStudio: the divider and knob were white, and are the knob role here; a
    video's controls are AVKit's.
- **Window toolbar**: `WindowToolbar { row }` (`ui.windowToolbar { … }`), the design canvas's Window with
  `bar: "unified"`: an app's own toolbar in a translucent window's title bar row, 52 tall at the top with its content
  past the traffic lights (which the window centres in it) and its empty parts dragging the window; a plain title
  drags too, a control doesn't. 38 tall anywhere else. On the bar tint, a hairline under it.
- **Navigation**: `Sidebar(title:)`, `SidebarTitle`, `SidebarLink`, `NavigationBar` in place, and
  `.toolbar(leading:trailing:)` for a page's items in its stack's bar, in the title bar's row
  when the bar is at the window's top. Nothing in the bar is drawn over anything else: with too
  little room (`StackNavigationBar.minimumTitleWidth`, 48) the title is not drawn, and trailing
  items that would reach the leading ones are neither drawn nor hit, the innermost first.
- **Chat** (`Chat/`), for an agent's transcript: `ChatMessage(role:title:detail:isStreaming:) { content } actions: { … }`
  (a user bubble, an assistant turn on the page, a centred system note; `setDimmed` for a rewound turn; the app's
  action buttons, copy, retry, edit, branch, at the title row's end, faded in over the theme's hover motion while the
  message is hovered and always in the tree for automation, `setActions`, `setActionsVisibility(.always)`; while
  `isStreaming`, a `TypingIndicator` after the content: three 5 pt dots 4 apart in `.secondaryLabel`, pulsing in turn
  between 30 % and full over 1.2 s, stepped at 30 Hz on wakes, `TypingDots`),
  `MarkdownText` (streamed text keeps the blocks that did not change; links are
  runs: `linkStyle`, `onLinkTap`, `onLinkHover`, `refreshLinks`, found with `Text.runIndex(atLocal:)`; code blocks
  on `.fill` rounded `radii.sm` under a 26 pt bar with the language in `.secondaryLabel` subheadline, the app's
  `codeActions` and a borderless Copy whose `copyCheck` glyph says Copied for 1.5 s, the code in `monoSmall` coloured
  by the theme's `EditorTheme` through `codeStyler`; pipe tables as a `Grid` at its ideal width in a 0.5 pt
  `.separator` outline rounded `radii.sm`, the header semibold on `.fill`, hairlines between rows, cells padded 8 × 4;
  `---` a `Divider` with 4 pt above and below; task boxes 12 pt, `.border` outline or `.accent` with a check;
  images through a `TextAttachmentProvider`; three list levels inset 16 each, each list's marker column 16 pt or
  as wide as its widest marker at that level ("10." in a list that reaches ten), its text 6 pt past it, a list of
  another kind right after (bullets after numbers) a list of its own; `MarkdownBlockMetrics`),
  `ThinkingBlock` (the reasoning, folded under "Thinking…" or a summary), `ToolCallCard`
  (status glyph, name, summary, duration, chips and an image under it, arguments and result when
  opened; only `.running` animates), `PlanChecklist` ("2 of 5" and a row per step), `DiffView`
  (`DiffLine.lines(old:new:)`, line numbers, green and red washes, the words that differ in a changed line pair in
  `.destructive` / `.success` semibold (`DiffLine.changes`; lines up to 400 characters sharing 30 % or more), "Show N more lines"),
  `ApprovalCard` (Allow, Allow for This Turn, Deny; `setResolved`), `ChoiceCard` (an agent's question: 2–4
  `ChoiceOption` rows, one or several picked, an optional Other field, Submit; `setResolved` with "Answered: …" or
  "Cancelled"), `ChatComposer` (the app's editor
  at a height of 20...160, attachments, notice, accessories, Send or Stop and Send, a drop-target
  border), `ReferenceChip` (an 18 pt inline chip, `ReferenceChip.size(...)` is the size it lays out
  at; renamed and deleted states) and `MentionPopup` (the @-list on popover glass, grouped, 300 pt
  wide up to 260 tall). Sizes are in each one's `…Metrics`.
- **`ChatTranscript`** (`Chat/ChatTranscript.swift`, and `ui.chatTranscript`): rows 16 pt apart (`spacing.lg`),
  16 pt above the first and below the last, over a `LazyVStack`; while not following the bottom, a "Jump to
  latest" capsule on `.glass(.popover)` with the popover shadow, a 9 pt chevron, 12 × 6 padding, 12 pt above the
  bottom edge. Within 24 pt of the bottom counts as at it (`ChatTranscriptMetrics`).
- **Selectable text** (`Interaction/TextSelection.swift`): `.textSelection(.enabled)` on any element makes
  every `Text` in it one run of selectable text (drag, double click a word, triple click a text, ⌘A, ⌘C); each
  `Text` draws its part behind the glyphs in `.selection`, `.selectionInactive` once the scope lost the keys,
  and the pointer is an I-beam over it. Retained only: an immediate counterpart waits until an immediate app
  needs it.
- **Window and docking chrome** (`Docking/DockChrome.swift`): `TrafficLights`, `TitleBar`,
  `FloatingPanel`, `DropMarkers`, `DropPreview`, `DockTab`, `DockTabBar`, `DockGap`, drawn by the
  pieces a `DockArea` uses.
- **Native views** (`Renderable/NativeView.swift`): `NativeView(host)`, an AppKit view laid out in
  the tree, cut to its clip, hidden when not drawn; it has no look of its own (the content
  background under it until the view arrives). `docs/NativeViews.md`.
- **Lists**: `InsertionLine` (a reorder's 2 pt capsule), `ScrollIndicator`.
- **Debug**: `.layoutOutline()` frames everything laid out; `ElementInspector.snapshot(of:)` lists
  a tree's elements with their frames.

## Building new UI

Start from the canvas board it belongs on and the components above; `.claude/skills/design-system/SKILL.md`
is the checklist. Reuse a library component before writing one; a shape the design system has
and the library lacks goes into the library, with a story in the Storybook. Colours are roles or
palette hues, never written out: `DesignLintTests` reads `Sources/MetalGraphicsLib/RetainedModeUI`,
`Sources/Editor`, `Sources/Storybook` and `Sources/Demo` and fails on an RGB
or hex literal, or on `.white`/`.black`/`.red`… passed as a colour in the library or the Editor.
The token files (`Theme/`, `EditorTheme.swift`) are exempt, and a deliberate exception keeps its
literal with `// design: <reason>` on the same line (the traffic lights in `DockViews.swift`, a
`ColorPicker`'s starting value). A missing token is added to `Theme.light` and `Theme.dark`
both, and to Tokens above.

## Switching appearance

The main thread observes `NSApp.effectiveAppearance` (`AppearanceObserver`, started with the
first window) and writes it to `ThemeStore.shared`. Each window hears of it once, on its own
thread (`ThemeSubscriber`, subscribed before its tree is built), and calls
`UIContext.setTheme`. That invalidates `.render` only, tells the `ThemeObserving` elements, and
the next frame shades every pixel once. Then the window goes idle again.

Headless: `HeadlessApp` starts in light whatever the machine's appearance is;
`app.setAppearance(.dark)` switches it. `UIHarness` tests call `h.context.setTheme(.dark)`.

## Window chrome

`RetainedScene(..., chrome: .translucent)` (both apps use it): a transparent title bar
(`fullSizeContentView`, hidden title), a non-opaque `CAMetalLayer`, one `NSVisualEffectView`
filling the window under the content, and `Graphics2D.background = .clear`. Detached dock
windows are translucent too; a popover in a window of its own is the system's `.popover`
material, rounded.

`.transparent` is for an overlay over the desktop, in a borderless panel the app makes
(`RetainedWindowContent(sceneID:chrome: .transparent)`, the panel `isOpaque = false` with a clear
background): a non-opaque layer and a clear background as translucent's, but no blur and no
title bar handling, so only what the tree draws shows. A headless window draws it opaque.

**Content under the title bar.** The tree fills the window, title bar included, as the canvas
draws it: a sidebar runs to the top with the traffic lights on it, and the top bar shares the
title bar's row.

- `RetainedLayerView` measures `TitleBarInsets(top:leading:)` (the title bar's height, and past
  the traffic lights) on the main thread when the window is set up, resized, or enters or leaves
  full screen (zero then), and posts it like the size. `UIContext.setTitleBar` lays out again.
- Layout reads `TitleBarInsets.current`. `NavigationSidebar` starts its content 52 down; a
  `NavigationBar` at the window's top is 52 tall and keeps clear of the traffic lights; a dock
  area's top groups take the row (`docs/Docking.md`, Tabs). An element sizes from where it was
  last placed and lays out once more if that changed (`TitleBarPlacement`).
- **Dragging the window.** Those views report the row's empty parts with
  `TitleBarInsets.addDragRegion` during layout. After a layout that changes them they reach the
  main thread (`WindowHandle.titleBarDragRegions`), and `RetainedLayerView.mouseDown` drags the
  window from there (`performDrag`), or zooms it on a double click; the tree never hears of that
  press. Everything else in the row takes clicks as usual.
- **Traffic lights in a taller bar.** The drag regions also say how tall the bar in the title
  bar's row is (`WindowHandle.titleBarRowHeight`: the bottom of the lowest region starting at the
  window's top, a 52 pt header or a dock's 40 pt row). Where it is taller than the system's title
  bar, the window's view centres the traffic lights in it, as the canvas does, growing the title
  bar's container to the bar so the buttons stay whole and clickable, and claims presses in the
  whole bar for the tree. It runs again after each resize and on leaving full screen; in full
  screen AppKit's place stands. Headless windows have no traffic lights.
- A headless translucent window has `TitleBarInsets.standard` (32, 78); `HeadlessWindow` counts
  presses on the drag regions (`titleBarPresses`).

- A dock panel kind says what its content sits on: `DockPanelKind(..., background: .sidebarTint)`
  for a navigator or an outline; the default is the opaque `.contentBackground`.
- A headless window draws opaque, on `.windowBackground`, so snapshots do not depend on the desktop.
- Limits: AppKit vibrancy (text blended with the blur) is not reproduced; labels use alpha
  instead. In-app glass cannot see the desktop: where its backdrop is transparent it shows the
  material's `fallback`.

## Glass

`GlassMaterial`: `blurRadius`, `tint` and `tintBottom` (a vertical gradient), `saturation`,
`noise`, `rim` (a light inner edge, strongest at the top, `rimBottom` of it at the bottom),
`rimWidth`, `fallback`. Cost and caching: `docs/CompileTimeState.md`, Glass.

## Testing

Goldens are recorded in light. When a token changes, re-record with
`RECORD_SNAPSHOTS=1 swift test --filter <Class>` and look at every diff. `ThemeTests`,
`TranslucencyTests` and `GlassDamageTests` cover the theme, the transparent output, the rim and
fallback, and the backdrop cache; `AppearanceE2ETests` the switch across the app's windows;
`TitleBarTests` the title bar's row, `ListRow` and the form's column; `DockTabStyleTests` the
two tab styles, the close button on hover and a tab's decorations; `ThemeScopeTests` a subtree in
another appearance; `DesignComponentsTests`, `MenuAndSurfaceTests` and `DockChromeTests` the
components shown in place; `DesignLintTests` that no colour is written out. The Storybook's
`ComponentGoldenTests` keep a golden of every component, light and dark, and `ParityTests` check
that every web component has a Swift story. `AnimatedIconTests` cover the animated glyphs: every one at rest
and held active, the spring against the template's samples, hover, press, the three states,
draw-on and off, entrances, loops and the spinner on wakes, the eye following the pointer and
the play/pause morph.

## On the web (claude.ai/design)

`DesignSystemWeb/` is this system for Claude Design, synced to the "MetalGraphics Frosted Glass" design-system
project with `/design-sync`.

- **Tokens:** `DesignTokenExportTests` writes the theme to `DesignSystemWeb/generated/`: `tokens.json` (Design
  Tokens format), `tokens.css` (`--mg-color-<role>`, light and dark) and `icons.json`. It fails when those files
  are stale; re-record them with `RECORD_TOKENS=1 swift test --filter DesignTokenExportTests`.
- **Editor tokens:** the export also carries the code editor's `EditorTheme` as `--mg-editor-*` (surfaces, caret,
  selection, gutter, matches, diagnostics) and `--mg-syntax-*` (one per `TextToken`).
- **Components:** 53 React versions that mirror the Swift ones metric for metric. They include `MG.Button`,
  `MG.ListRow`, `MG.Form`, `MG.DockTabBar`, `MG.Popover`, the pickers (`MG.ColorPicker`, `MG.DatePicker`), window
  chrome (`MG.Window`, `MG.TrafficLights`), docking (`MG.FloatingPanel`, `MG.DropMarkers`) and the Editor's pieces
  (`MG.CodeEditor`, `MG.FindBar`, `MG.CompletionList`, `MG.StatusBar`). After changing a component here, change its
  web version too.
- **Type:** both draw JetBrains Mono, with its ligatures; the app keeps SF's line heights, as the
  web's `line-height` does.

See `DesignSystemWeb/README.md`.
