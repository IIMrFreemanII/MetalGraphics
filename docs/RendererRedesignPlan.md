# Renderer redesign plan

Status: built (December 2026); departures are listed at the end. The design is the **RendererStudio** page (group Screens) on the
design canvas "MetalGraphics Frosted Glass" (https://claude.ai/artifact/MxLvtzovjjZmjCcsg5ntF7),
in light and dark. Build to match that page; any change to the design goes on the page first.

## Decisions

| Question | Decision |
| --- | --- |
| Direction | A studio centred on chat: the viewport between a slim left side and Chat |
| Scope | Title bar and toolbar, outliner, inspector controls, viewport overlays |
| Chat | Its own right column, always shown unless hidden |
| Left side | An icon rail that shows one panel at a time |
| Rail panels | Outliner, Inspector, Lights, Shader, Renders |
| Docking | Kept: same `DockSpace`, new default layout; Reset Panel Layout returns to it |
| Outliner | Filter, rename in place, context menu |
| Overlays | View gizmo, shading modes, stats and toggles |
| Toolbar | Scene name and state; tools and Add |
| Chat column adds | Chat list, empty-state prompts, selection bar |

These are not part of the redesign: groups and parenting, visibility and lock, lights in the
outliner, a camera and saved-views menu, Undo/Redo/Frame and panel toggles in the toolbar.

## Layout

```
┌─[●●●] Still Life  Edited ▾ ─────── [Select|Move|Rotate|Scale] [+ Add] ───────────────────┐  52
├──┬──────────────┬───────────────────────────────────────────┬────────────────────────────┤
│▣ │ Outliner   + │ ◐ Lit ▾                          ┌──────┐ │ Warm studio light ▾  Sonnet + │  44
│▤ │ [⌕ Filter  ] │                                  │ gizmo│ ├────────────────────────────┤
│ϟ │ C Cube       │                                  └──────┘ │ transcript                 │
│▯ │ S Sphere     │              viewport                     │  …                         │
│▨ │ P Ground     │                                           │                            │
│  │              │                                           ├────────────────────────────┤
│  │              │ GPU 4.1 ms · 3 objects   [Grid][Gizmos][…]│ Selection [O Cube] +Reference │
│  │              │                                           │ [composer]                 │
└──┴──────────────┴───────────────────────────────────────────┴────────────────────────────┘
 40       280                      flexible                               380
```

- The window becomes `chrome: .translucent`. The 52 pt title row (`TitleBarInsets`,
  `TitleBarPlacement`, drag regions on its empty parts) sits above the `DockArea`. The
  viewport's old bar (Move/Rotate/Scale, Open Chat, Frame Selection) goes away. The hint line
  at the bottom of the viewport goes too: its text moves into the gizmo's and the viewport's
  tooltips.
- **Default layout**: `row([rail group, view, chat], fractions)`. The rail group starts at
  40 + 280 pt and the chat at 380 pt; the view takes the rest. Window minimum 1100 × 680.
- Hiding the side panel (clicking the selected rail icon) shrinks its group to the 40 pt rail.
  Hiding Chat (View ▸ Hide Chat, ⌘⌥C) closes its panel, and showing it again docks it on the
  right. Both are saved in the dock layout and survive a relaunch.

## Title bar

- **Scene name** (headline) with `Edited` while `SceneDocument.isEdited` and a chevron. Clicking
  it opens a `Menu` with Rename…, Open… ⌘O, Open Recent ▸, Save ⌘S, Save As… ⇧⌘S and Revert to
  Saved. Rename renames the file on disk; an unsaved scene asks for a name the way Save As
  does. Open Recent is new: up to 10 URLs, saved in `UIStorage`.
- **Tools**: a segmented `Picker`: Select, Move, Rotate, Scale. Select is new: no gizmo is
  drawn, and clicking selects. Keys Q/W/E/R while the viewport has focus, except during flight,
  where Q and E mean down and up.
- **+ Add**: a `Menu` with Cube, Sphere and Plane, then Directional, Point and Spot Light. A new
  object lands 4 units in front of the active camera (on the ground for a plane) and is
  selected. A new light opens the Lights panel with that light selected. The Object menu
  keeps its items.

## Icon rail and its panels

The rail is a new **dock tab style**, `DockTabStyle.rail`: a group's tabs drawn as a 40 pt
column of icons (selected icon on `.selection` with `.accent`), with the shown panel beside it.
It keeps docking. Drag an icon out to float or tear off that panel; drop a panel on the rail to
add it. Clicking the selected icon collapses the group to the rail. It mirrors the canvas's
`IconRail` (`vertical`, tabs `{ id, glyph, title, count }`) and goes into the library, public,
with a story, a golden in light and dark, and a web version in `DesignSystemWeb` (for
`ParityTests`). It needs new `ThemeIcon` cases: `layers`, `inspector`, `sun` (Lights; the
canvas page uses `bolt` until it has one), `doc`, `photo`, plus `plus`, `ellipsis`, `chat`,
`sparkle` and `shading` for the panels and overlays.

### Outliner (`objects` panel, today's Scene list)

- Header: "Outliner", the object count, and + (the Add menu's shape items).
- `TextField(...).leadingIcon(.magnifier)` filter: matches names as you type, case- and
  diacritic-insensitive. "1 of 3 match "sph"" sits under the rows. Escape clears the filter.
- Rows are `ListRow` with the shape's `KindBadge` (C orange, S blue, P gray, as today), 26 pt.
  Click, Command-click and drag to Chat work as today.
- **Rename in place**: double-click or Return on the primary row opens a `TextField` in the
  row. Return or a click elsewhere commits it as one undo step; Escape cancels. An empty name
  keeps the old one, and a taken one gets `uniqueName`.
- **Context menu** (`.contextMenu`): Rename ↩, Duplicate ⌘D, Frame F, Reference in Chat (adds
  the chip to the composer and shows Chat), Delete ⌘⌫. It acts on the selection when the
  clicked row is in it, otherwise on the clicked row alone.
- The Duplicate and Delete buttons at the bottom go away (the menu, Edit and Object menus have
  them).

### Inspector

- Header: the object's badge, its name field and its shape.
- Sections are `DisclosureGroup`s that remember being folded (`UIStorage`): Transform,
  Material.
- **Transform**: Position, Rotation (degrees), Scale, each a label above three fields with
  X/Y/Z letters in red, green and blue. The letters scrub as the labels do today.
- **Material**: base colour as a `ColorWell` plus its hex; Roughness and Metallic as `Slider`
  with the value to two places (a click on the value edits it); Emission as a `ColorWell` plus
  a 0–100 strength slider. A slider drag is one undo step, like a gizmo drag.
- Lights leave the Inspector for their own panel. With nothing selected the panel says so and
  shows the scene's counts.

### Lights

- Header: "Lights", "n of 8", and + (Directional, Point, Spot).
- The **Ray-traced shadows** `Toggle` (today's).
- The lights as `ListRow`s with a yellow `KindBadge` (D, P, S) and the kind as the detail.
  Selecting one shows its editor below. The same context menu as the outliner, without Frame.
- **Editor**: Kind (menu `Picker`), Color (`ColorWell`), Intensity (slider 0–10 and its value),
  Position (point and spot), Direction (directional and spot), Range (slider), Outer angle
  (spot), Casts shadows (`Toggle`). Fields appear and disappear with the kind, as today.
- Light selection is its own state, separate from object selection, so that choosing a light
  doesn't clear the viewport's selection. The selected light goes in `SceneDocument.State`,
  where `mg://light/<id>` links and the chat's hover highlight can find it.

### Shader

Today's floating Shader panel moves onto the rail: `Scene.metal` read-only in a `TextEditor`
with `SwiftStyler`'s Metal mode, a "Compiled" or "n errors" status dot, and Revert (only while
the chat has edited it). Selecting lines shows "Selected [M Scene.metal:108-111]" and a button
that adds that chip to the composer. Clicking an `mg://shader/...` link opens this panel at
those lines.

### Renders

Today's Render panel becomes a two-column grid of every render in the chat: thumbnail, then
"Turn n · camera". Clicking one opens it large in the panel with the Before/After slider
(`AgentPreviewComparison`) and a back button. Thumbnails drag into the composer as `mg://render`
chips. Thumbnails are decoded once per render and kept as textures (`ImageManager`).

## Viewport overlays

Every overlay is `.glass(.popover)` over the render, inset 10 pt. While idle, none of them
draws anything per frame. During a camera drag or flight they fade to 30% and back (one 0.12 s
animation each way).

- **Shading** (top left): a button showing the mode, opening a `Menu` with Lit ⌥1, Unlit ⌥2,
  Normals ⌥3, Wireframe ⌥4 and Clay ⌥5. The mode belongs to the viewport and is saved in its
  panel storage. Renderer work:
  - `Scene.metal`'s `sceneFragment` reads a mode from `FrameUniforms.counts.z`. Unlit is
    albedo plus emission. Normals is `N * 0.5 + 0.5`. Clay is a 0.8 grey with roughness 0.6
    and metallic 0, lit as usual. Lit is today's path. One uniform, no new pipeline.
  - Wireframe draws the same pipeline with `setTriangleFillMode(.lines)` and no shadows, on
    the sky colour.
  - `SceneGPU.render(..., shading:)` takes the mode; `render_view` gains an optional `shading`
    argument, so Claude can render clay or normals.
- **View gizmo** (top right, 72 × 92 pt, a new element in Renderer): the three axes drawn from
  the camera's rotation, the positive ends as letters on `.hue(.red/.green/.blue)`, the
  negative ends as rings. Clicking an end turns the camera to look down that axis (a 0.3 s
  animation of yaw and pitch). Clicking the centre switches perspective and orthographic.
  "Persp"/"Ortho" sits under it. Its tooltip carries the navigation hints. `OrbitCamera` gains
  `projection: .perspective | .orthographic` (ortho height = distance × tan(fov/2) × 2, so the
  switch keeps the framing). Its pitch limit admits exactly ±90° for top and bottom, with a
  fixed up vector there. The transform gizmo's projection math takes the camera's matrix
  instead of assuming perspective.
- **Stats** (bottom left): GPU time (as today, updated when a new measurement arrives, not per
  frame), object and light counts.
- **Toggles** (bottom right): `ToggleChip`s for Grid, Gizmos, Shadows and Hover. Grid and Hover
  are new uniforms: today's grid term in `Scene.metal` gets a flag, and today's hover tint
  needs Hover on. Gizmos hides the transform gizmo. Shadows is the scene's shadows switch (an
  undoable scene edit, the same as the Lights panel's toggle). Grid, Gizmos and Hover belong
  to the viewport.

## Chat column

The `agent` panel docks on the right in a group whose bar is hidden (a new
`DockPanelKind(..., showsBar: false)` for a group holding only that kind; a second panel
dropped in brings the bar back). Its header is the bar: dragging the header moves the panel.

- **Header**: the chat's title, a chevron for the chat list, the model `Picker`, + New Chat.
- **Chat list**: unfolds under the header, with a search field, rows of title and last-change
  time (`ListRow` detail), the 4 newest first, and "Show all n". Right-click: Rename, Delete
  (with a confirmation dialog). `AgentChat` gains `customTitle: String?`, which a rename sets
  and the store saves; the title falls back to today's first-message title.
- **Empty state**: a sparkle, "Build the scene with Claude", one sentence on what it can do,
  four starter prompts (`FollowUpChips`; a click fills the composer and leaves sending to you),
  and a line on @ references and the modes. Starter prompts that name objects use the scene's
  real names.
- **Selection bar** above the composer: "Selection", the primary selection's chip (or "3
  objects"), and + Reference, which inserts the chips. Hidden when nothing is selected. The
  selection is still never attached on its own.
- **Unchanged**: the transcript, tool cards, renders, thinking, plan checklist, approvals,
  modes, Stop, Undo Turn and Rewind, @ mentions, drag and drop, and Pick.

## Library work

Everything goes in `MetalGraphicsLib`, public, with the web version's props, a story, light and
dark goldens, a line in `docs/DesignSystem.md` ▸ Components, and a `TypeSpec` in
`ElementCatalog.swift`:

1. `DockTabStyle.rail` and the rail's tab element (mirrors `IconRail`, vertical).
2. `DockPanelKind(..., showsBar:)` for a group with one panel of that kind.
3. The new `ThemeIcon` cases.
4. `ListRow` editing: a row that swaps its label for a `TextField` and reports commit or cancel
   (the outliner, the Lights panel and the chat list use it).
5. A title-row container for a translucent window: 52 pt, leading and trailing content, a
   centred middle, drag regions.

`DesignSystemWeb` gets the same five (and the canvas syncs them), so `ParityTests` stay green.

## Automation

- `scene.inspect` returns the viewports' shading, projection and overlay flags.
- New commands: `viewport.setShading`, `viewport.setProjection`, `viewport.setOverlays`,
  `view.snap` (an axis), `scene.rename` (an object), `outliner.filter`.
- `docs/Automation.md` and `.claude/skills/app-control/SKILL.md` list them. The skill still
  describes the old `agent.*` commands; it needs the `chat.*` ones too, and only you can edit
  that file.

## Tests

Headless (`HeadlessApp` / `UIHarness`), each with light and dark goldens where pixels matter:

- **Shell**: the default layout's frames (rail 40, side 280, chat 380). Clicking the selected
  rail icon collapses the side and clicking again restores it. Hide and show Chat. Reset Panel
  Layout. A rail panel dragged out floats and docks back.
- **Title bar**: the Edited mark follows `isEdited`. The tool picker and Q/W/E/R change the
  gizmo. Add ▸ Point Light opens Lights with the new light selected. Scene ▸ Rename renames the
  file in a temporary folder.
- **Outliner**: filtering narrows the rows. Double-click, type and Return renames as one undo
  step, and Escape cancels. Each context-menu item works on the clicked row, and on the
  selection.
- **Inspector and Lights**: a slider drag is one undo step. A `ColorWell` pick sets the base
  colour. Changing a light's kind shows the right fields. Selecting a light keeps the object
  selection.
- **Overlays**: each shading mode changes the rendered pixels (sampled like today's hover
  test). Clicking the gizmo's Y snaps to a top view, and the centre switches to ortho with the
  framing kept. The Grid toggle removes the grid term. GPU time shows. Nothing redraws while
  idle (`isIdle` after settling).
- **Chat column**: the empty state's prompt fills the composer. The chat list opens, searches,
  renames and deletes. The selection bar shows and hides with the selection, and + Reference
  inserts chips. Existing `ChatPanelTests` and `AgentChatControllerTests` keep passing.
- `DesignLintTests`, `ComponentGoldenTests`, `ParityTests`, the whole suite. A final check in
  the real app (`drive-app`), light and dark, next to the canvas page.

## Order of work

Each step ends green and goes in through the `feature-pr` skill.

1. Library: rail tab style, `showsBar`, icons, editable `ListRow`, title row (+ web versions,
   stories, goldens).
2. Window shell: translucent chrome, title row with scene name, tools and Add, the new
   default layout, Chat on the right, the viewport bar removed.
3. Outliner: filter, rename, context menu.
4. Inspector and the Lights panel (light selection in `SceneDocument`).
5. Shader and Renders on the rail.
6. Renderer: shading modes, grid and hover flags, orthographic camera and axis snaps.
7. Viewport overlays on top of step 6.
8. Chat column: chat list and rename, empty state, selection bar.
9. Automation commands, docs (`docs/Renderer.md`, `docs/Automation.md`), the final check in
   the real app.

## Per-frame cost

- Overlays are retained elements over the viewport: they draw when they change. The stats
  label changes only when a GPU measurement arrives, as the current one does.
- The shading mode, grid and hover flags are three integers in the existing frame uniforms. Lit
  costs what it costs today, and Unlit, Normals and Wireframe cost less. Clay costs the same.
- The gizmo redraws only when the camera moves, which already redraws the viewport.
- The rail and the chat column add no per-frame work. The chat list and renders grid are
  `ListRows`/grids built when opened.
- The app still goes idle with nothing changing.

## Open questions

- The Lights icon: the canvas page draws `bolt` because the canvas has no sun glyph yet; the
  plan uses a sun.
- ⌘⌥C for Hide Chat, and ⌥1–⌥5 for shading: check them against the menus' other keys.
- Wireframe uses the raster pipeline's line fill mode, so it shows triangle edges. A
  quad-edge look would need barycentrics in the shader instead.

## As built: departures

- Checked live with real input after landing: Q/W/E/R and ⌥1–⌥5 first worked only with the
  viewport focused, so they now work anywhere in the window outside text fields (`RendererKeys`
  around the studio), and the tool group is centred in the window by a `ZStack` rather than
  between the scene name and the edge, so the Edited mark no longer shifts it.

- `ListRow` editing and a title-row container stayed out of the library: the Outliner, Lights
  panel and chat list swap a `TextField` into the row, and `RendererTitleBar` lives in Renderer.
  No `DesignSystemWeb` versions of the rail yet.
- `Menu` has no submenus or custom faces: Open Recent is a header with indented items, and the
  scene-name, + Add and shading buttons open a `ContextMenuElement` from a custom face.
- `ColorWell` is not interactive: colours use `ColorPicker`. `Slider` has no drag begin/end,
  so a new undo step starts after 0.5 s without a change. Clicking a slider's value to type it
  is not built.
- `RetainedScene` has no minimum size: 1100 × 680 is only `RendererApp.minimumSize`.
- The lone viewport hides its tab bar (`showsBar: false`), like Chat; a second one docked beside
  it brings the bar back.
- Point and spot intensity sliders run 0–100 (directional 0–10), since the starter's point
  light is 20.
- The middle-button pan doesn't fade the overlays (no end signal from the viewport).
- `outliner.filter` automation is not built.
