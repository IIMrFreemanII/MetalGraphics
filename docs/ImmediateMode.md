# Immediate mode (`ImmediateUI`)

A second way to build UI on the same renderer. The app's UI code is one closure, run every frame
the window is woken, that describes what is on screen now; there is no element tree to keep in
sync. Use it for UI that changes every frame anyway (a HUD, a live inspector, a profiler graph);
use the retained UI (`MetalGraphicsLib`) for documents and forms that sit still. The plan, the
design decisions and the benchmark comparison: [ImmediateModePlan.md](ImmediateModePlan.md). What
is still to port from the retained UI, and how: [ImmediateParityPlan.md](ImmediateParityPlan.md).

`ImmediateUI` depends on `MetalGraphicsCore` only (`Graphics2D`, `Theme`, `Input`, the window
host) and never imports the retained UI.

## A window

```swift
import ImmediateUI

static let hud = AppScene("HUD", id: "hud", mode: .continuous) { ui in
  ui.vstack(.padding(16).spacing(8)) {
    ui.text("Frame \(ui.frame)", role: .headline)
    if ui.button("Reset") { stats.reset() }
  }
}
```

Put it in the scenes `RetainedApplication.run(scenes:)` takes, beside retained ones, or in a
`HeadlessApp` for tests. `MetalWindowContent(sceneID:content:)` hosts one in an AppKit window of
your own.

**Modes.** `.onDemand` (the default) runs a frame on input, on `ui.requestFrame()`, on a post to
the window (`WindowHandle.post`), while something animates and on resize or theme change;
otherwise the window sleeps, as a retained one does. `.continuous` runs every display refresh,
for content driven by outside state that changes every frame.

**Translucent chrome.** With `chrome: .translucent` the content runs under the title bar, as in a
retained window. After each frame the window learns the title bar's empty parts (its row less
every interactive item and overlay that crosses it, none under a modal overlay), and a press there
drags the window, or a double click zooms it; a control in the row keeps its press. Lay content
in the row clear of the traffic lights (`TitleBarInsets.standard.leading`).

## A region in a retained tree

`ImmediateRegion` (target `ImmediateBridge`) puts an immediate frame inside a retained tree, for
the one part of a screen that changes every frame:

```swift
import ImmediateBridge

VStack(alignment: .leading) {
  Text("Profiler")
  ImmediateRegion(mode: .continuous) { ui in
    ui.text("Frame \(stats.frame): \(stats.ms, precision: 2) ms")
  }
  .frame(height: 120)
}
```

It fills what it is offered, like a flexible frame. Its frame runs after the retained update
(`UIContext.addFrameObserver`), only when it needs one — the pointer active over it, keys it
holds, something in it animating, every frame in `.continuous` mode — and draws in the retained
render, at its position, inside the clip around it. The pointer reaches it through the retained
hit grid (a retained popover over it takes the pointer first); keys reach it after a press inside
it, until a press elsewhere. Its items join the window's in MCP. An idle region costs nothing. The
Demo's *Immediate* page is one.

## Widgets

| | |
|---|---|
| Containers | `vstack`, `hstack`, `zstack`, `box`, `wrapStack(spacing:lineSpacing:alignment:)` (children left to right, wrapping onto the next line as the retained `WrapStack` does; its lines are broken in the height scan, once widths are final, and again when placing), `scroll(_ id:axis:)` (the wheel and trackpad move it by the same points the retained `ScrollView` does; the innermost one under the pointer takes them, and what it cannot use, past its end or along the other axis, goes on to the ones around it; an overlay under the pointer, or a modal one anywhere, keeps the wheel from what is under it; when the wheel or `setScrollOffset` moves it, its scroll bar shows along its edge, holds for 0.8 s drawing nothing, then fades out over 0.3 s, as the retained `ScrollViewIndicator` does) |
| Lists | `list(_ id:count:rowHeight:spacing:padding:) { i in }` (records only the rows in view), `grid(count:columns:spacing:) { i in }` |
| Animation | `repeating(period:autoreverses:curve:phase:)` (0 → 1 → 0 forever), `animated(_ id:to:duration:curve:)` (eases to a new target), `animated(_ id:to:animation:)` (the same through any `UIAnimation`: spring, keyframe curve, delay, repeats; retargeting restarts from the current value at rest), `play(_ id:trigger:animation:) -> Play` (`progress`, `elapsed`, `isPlaying` of one 0 → 1 play, restarted when `trigger` changes; rests at 0 the first frame, at 1 after), `keyframes(_ id:trigger:_ UIKeyframes) -> KeyframeValues` (opacity, offset, scale tracks played on a trigger change, held at their last values; keep the `UIKeyframes` in a `static let`). All sample `UIAnimation` through the retained UI's own samplers, so values are equal |
| Primitives | `text(_:role:color:lineLimit:)`, `rect(_ color:)`, `circle(_ color:)`, `divider(thickness:_ style:)` (1 pt by default; across a vstack, down an hstack), `spacer(minLength:)` |
| Images | `icon(_ ThemeIcon, size:color:)`, `image(_ handle, mode:tint:)` / `image(_ name, bundle:…)` over `loadImage(named:bundle:)`, `loadImage(svg:)`, `loadImage(nsImage:)` (loaded once; `ImageMode`: `.natural`, `.stretch`, `.fit`, `.fill`), `animatedIcon(_ AnimatedGlyph, active:loop:mount:speed:tints:size:color:trigger:)` (`speed` scales its clock, `tints` colours its tintable parts; plays on its host control's hover and press, holds `active`, asks for frames only while it moves; `trigger: .click` makes a click on the host flip `active`, kept by the icon's id, reported as the icon's automation value (labelled by its `.help`), and `active` is only its starting state, as the retained `AnimatedIcon(trigger: .click, active:)`) |
| Effects | `Style.shadow(color:radius:x:y:)` (every shape under it casts its own), `Style.scale(_:anchor:)` (visual only), `transition(_ id:_:duration:curve:) { }` (`.opacity`, `.scale(_:)`, `.offset(x:y:)`, `.move(_ edge)`, `.slide`, `.asymmetric`, `.combined(with:)`): inserted subtrees animate in; a removed one is drawn as a ghost where it was, taking no space and never hit, until its removal ends; `slidingStack(_ id:animation:_ style:) { }` (a `vstack` whose direct children, matched by id across frames, are drawn sliding from where they were drawn to their new place; draw only, hits use the new place; a new child does not slide; children need explicit ids: `ui.id(key) { … }`, one child per scope, or a widget's own) |
| Controls | `button(_:style:role:_:) -> Bool`, `button(_:style:role:_:content:) -> Bool` (draws `content`, found by its label): `style` is the retained `.buttonStyle`, `ImmediateContext.ButtonStyle` `.bordered` (default), `.borderedProminent` (accent fill), `.borderless` (accent label, hover highlight), `.plain`; `role` `.destructive` tints the label (the fill when prominent), `.cancel` looks as bordered. `textField(_:text:prompt:icon:_:)` (a `ThemeIcon` before the text, secondary label colour), `secureField(_:text:prompt:_:)` (bullets; copy and cut do nothing; automation's value is the bullets) |
| List rows | `listRow(_:subtitle:detail:status:selected:prominent:height:indent:_:leading:) -> Interaction` (24 tall, 38 with a subtitle; `status` a square, `.error`, `.warning`, `.note`; `prominent` selection is the accent fill; `leading` is an icon or badge before the label), `kindBadge(_:color:_:)` (a 16 pt tile with a letter, coloured by `KindBadgeColor` unless `color` is given), `scrollIndicator(length:vertical:_:)` (the 5 pt scroll bar on its own) |
| Gestures | `pressable(_:_:content:) -> Interaction`: any content as a pressable, with `clicked`, `doubleClicked`, `clickCount`, `secondaryClicked`, `dragging`, `dragTranslation`, `dragEnded` |
| Keys | `keyScope(_:_:content:)` (keys only while focus is inside), `shortcut(_:) -> Bool`, `Shortcut(_:_:)`, `menuItem(_:checked:shortcut: Shortcut:)` |
| Geometry | `lastRect(_:) -> float4?`, `geometry(_:_:content:)` (content gets last frame's size), `measured(_:_:content:)` and `measuredPlaceholder(_:height:_:)` (a stack that remembers its rect), `scrollViewport(_:) -> float4?`, `firstThatFits(_:count:_:option:)` |
| Toggles | `toggle(_:isOn:style:)` (`.switch` or `.checkbox`), `toggleChip(_:isOn:)`: click or Space flips, true on the change |
| Values | `slider(_:value:in:step:)` (press jumps, drag follows, ← → step), `stepper(_:value:in:step:showsValue:)` (− and + keys, ↑ ↓; `showsValue: false` leaves the value text out for a label that carries it, "Lives: 3"), `segmented(_:selection:count:title:)` (← → move), `progress(_:)` (0...1, or nil for indeterminate) |
| Pickers | `picker(_:selection:count:style:indicator:_:title:)` (`.menu`: a pop-up button with a menu, `indicator: false` for a plain pill without the arrows, an empty label draws no leading text, check on the selection, ↑ ↓ move, Return picks, Escape closes; `.segmented`; `.inline`: rows under the label; `Style` nested as `ImmediateContext.PickerStyle`) |
| Colour | `colorWell(_:color:supportsOpacity:showsLabel:)` (a swatch over a checkerboard that opens the panel in a popover; `showsLabel` draws the label before it), `colorPickerPanel(_ id:color:supportsOpacity:)` (swatch grid and Hue, Saturation, Brightness, Opacity sliders; keeps its `HSBColor` by id so a grey keeps its hue; writes `color` only on a change), `colorPicker(_:color:supportsOpacity:)` (label + well) |
| Date and time | `datePicker(_:date:in:components:style:today:)` (`today` is the day its calendars mark, nil the real one; `.compact`: a date pill and a time pill opening popovers; `.graphical`: the calendar inline), `calendar(_ id:date:in:today:)` (title, ‹ ›, weekdays, 6 × 7 days; out-of-range and other-month days faded and not pickable), `timePanel(_ id:date:)` (hour and minute steppers); a day keeps the time, the time keeps the day, results are clamped to the range. The math is the core's `CalendarMonth` and `HSBColor` |
| Disclosure | `disclosure(_:) { }` (content recorded only while expanded; returns whether it is), `disclosure(_:isExpanded:_:content:)` (the caller owns the state; returns true on the frame it toggled) |
| Form | `labeled(_:) { }`, `form { }`, `section(_:footer:) { }`, `formRow(_:) { }`: the retained `Form`, `Section` and `LabeledContent` look |
| Overlays | `popover(_:isPresented:placement:onDismiss:)`, `menu(_:) { menuItem(_:checked:shortcut:) … menuDivider() }`, `contextMenu(_:)` (on the widget before it; a widget that takes the pointer already, a button or row, keeps its own click, the menu opens on a right click), `sheet(_:isPresented:onDismiss:)`, `alert(_:message:isPresented:onDismiss:actions:)`, `findBar(query:matches:current:)`, tooltips from `.help` after a 0.6 s rest |
| Surface cards | The overlays' looks drawn in place (no overlay, not modal, not anchored), as the retained `Popover`, `Sheet`, `Alert`, `ConfirmationDialog`, `Tooltip` and `MenuPanel`, for a specimen or a surface of an app's own: `popoverCard(_:content:)`, `sheetCard(title:width:_:content:actions:)`, `alertCard(_:message:layout:actionCount:_:actions:)` (`AlertLayout`: `.automatic` is a row for up to 2 actions, a stack for more), `confirmationDialogCard(_:message:titleVisible:_:actions:)`, `tooltipCard(_:multiline:_:)` (multiline wraps at 420), `menuPanel(width:_:content:)` (hosts `menuItem` and `menuDivider`). The overlays are these cards on an overlay root, so there is one look; the card's shadow is its own glass shape's. Cards only lay out: the caller records and styles the buttons |
| Menu item roles | `menuItem(_:checked:shortcut:role:_:)`: `role: .destructive` draws the title in the destructive colour; `.disabled()` dims it, shows no hover highlight and never returns true |
| Find bar (full) | `findBar(query:replacement:matchCount:current:caseSensitive:wholeWord:regex:showReplace:_:) -> FindBarAction?` (`.next`, `.previous`, `.replace`, `.replaceAll`, `.done`): the query field (Return next, ⇧Return previous), "n of m" or "No results", ‹ › (labelled "Previous", "Next"), the Aa / Word / .* chips, Done; with `showReplace` the replacement field (Return replaces) and Replace / All, in the same row after a hairline when the style fixes a width of at least `findBarInlineWidth` (900, as the retained bar), else in a second row. Escape is Done. The old `findBar(query:matches:current:)` stays |
| Rich text | `richText(_ runs: RichTextRuns, id:lineLimit:_:)`: runs of their own style (`RichRun`: text role, weight, italic, underline, strikethrough, a colour each for text, underline and strike) wrapped as one paragraph. The caller builds the `RichTextRuns` once (a stable byte buffer and flat runs; `layoutHash` covers what shapes it, `paintHash` the colours); layout goes through the text cache by hash and width, so recolouring a run (`setPaint`) redraws without shaping. `richTextSegments(_ id:run:)` and `richTextRun(_ id:atLocal:)` give a run's rectangles and hit test it from last frame's layout |
| Markdown and diffs | `MarkdownDocument(_ text:linkLook:codeStyler:)` (owned by the caller; `setText` re-parses only on a change and keeps unchanged blocks; `MarkdownLinkLook(hue:isStruck:help:)` and the code styler are asked at parse time; a code block's colours are set again with `setPaint` only when the theme's appearance changes) and `markdownText(_:_:codeActions:image:) -> MarkdownLinkEvent?` (`.tapped(i)`, `.hovered(i?)`, `.copiedCode(i)`; headings, three list levels, task lists, quotes, highlighted code with a bar of the language, what `codeActions` records and Copy, pipe tables whose columns are as wide as their widest cell in the monospaced body face, each list's marker column as wide as its widest marker (worked out at parse time), rules, images recorded by `image(alt, source)` (the alt text when it records nothing), bold, italic, strikethrough, `code`, links; a link is an automation item by its text with the look's `help` as tooltip, underlined under the pointer). `DiffDocument(_ lines:)` / `DiffDocument(old:new:context:)` and `diffView(_ id:title:document:maxVisibleLines:_:actions:)` (line numbers, marker, red and green wash, "Show N more lines" kept by id). The parsers (`MarkdownBlock`, `MarkdownInline`, `DiffLine`) are the core's, shared with the retained `MarkdownText` and `DiffView` |
| Chat transcript | `chatTranscript(_ id:count:spacing:_:row:)`: rows in a scroll view, only those within 300 pt of the view recorded (the others are `measuredPlaceholder`s of their last height, 80 before first recorded); follows the bottom while the user is at it, kept at the end of the content as laid out that frame (`ScrollState.pinsEnd`), a "Jump to latest" button when not; `chatTranscriptScroll(_:toRow:)` holds a row at the top until the wheel moves it; `chatTranscriptScrollToBottom`, `chatTranscriptIsPinned`. A frame walks every row once (a `lastRect` lookup each); the rows above the view are stand-ins, so nothing above moves the row in view |
| Chat | `chatMessage(role:title:detail:dimmed:streaming:alwaysShowsActions:_:content:actions:)` (`ChatMessageRole` `.user` on a bubble, `.assistant`, `.system` centred; `dimmed` half fades all of it; `actions` records the app's buttons at the title row's end, faded in while the pointer is anywhere over the message and recorded at rest for automation, an empty row taking no room; `streaming` adds `typingIndicator(_:color:)`, three dots stepped at 30 Hz by `wake(at:)`, so a frame is asked for only per step), `thinkingBlock(_:streaming:summary:expanded:_:) -> Bool`, `toolCallCard(name:summary:status:duration:expanded:arguments:result:hasFooter:hasMedia:_:footer:media:) -> Bool` (the header flips `expanded`; `ImmediateContext.ToolCallStatus`), `planChecklist(title:count:_:step:)` (`step(i)` gives the text and `PlanStepState`), `approvalCard(title:detail:resolved:_:) -> ApprovalAnswer?` (`resolved` shows the answer in place of the buttons), `chatComposer(_:editorHeight:running:canSend:targeted:notice:hasAttachments:_:editor:attachments:accessories:) -> ChatComposerAction?` (`.send`, `.stop`), `referenceChip(letter:hue:label:state:removable:_:) -> ReferenceChipEvent?` (`.tapped`, `.removed`; `.renamed(previous:)`, `.deleted(note:)`), `mentionPopup(count:selected:_:item:) -> Int?` (`MentionEntry` rows under group headers; hover writes `selected`, a click returns the index). The retained Chat components; no array is made per frame (rows come from a closure) |
| Editor chrome | `completionList(count:selected:footer:_:row:) -> Int?` (`CompletionRow(badge:label:detail:)` per row on menu glass, the selected on the accent, the clicked index back), `statusBar(position:problem:file:_:)` (the caret's place, a problem in red, the file) |
| Docking | `dockArea(_ id:layout:host:_ style:tabStyle:panel:panelInfo:) -> Bool`: a host of the core's `DockLayout` as tab groups and splits (the retained `DockArea`'s model): click a tab to show it, × closes, drag a divider to resize (60 pt least), drag a tab over a group and onto one of its five drop markers (the retained `DropMarkers`: middle joins, a side splits) with a tint of where it lands; a host's floating trees are drawn as floating-glass cards over the docked content (drag the title bar or grip to move: an offset while dragging, one layout write on release, kept in the area), a float's tabs re-dock like docked ones, and a tab dropped on no marker inside the area becomes a float; true on the frame the layout changed. Tabs, markers, the drop tint and float cards are the standalone chrome below (one look); a tab shows its panel's unsaved dot and count from the layout's `DockPanelInfo`, or from `panelInfo` (an `ImmediateContext.DockTabInfo` per panel id, called while recording), and its icon in `tabStyle: .document`; a `DockTabInfo.style` makes a group show the tabs of the panel it shows (document tabs for an editor's files, panel tabs for a navigator), else the area's `tabStyle`. Panels dragged out get windows (`dockWindows`). The area asks for no room of its own (its groups are sized from what it was offered, one frame behind a resize), so in a split view's detail under a toolbar, or any `.fill()` slot, it takes what is left and never holds its parent open. No rail groups or float resizing yet |
| Dock chrome | Standalone, each as the retained component of its name: `dockTab(_:selected:style:closable:) -> DockTabAction?` and `dockTabBar(_:count:selection:style:onSidebar:tab:)` (`.select(i)` on a click, `.close(i)` on the ×; panel style 30/22 or document 40/28 with a hairline; icon in document style, unsaved dot, count capsule), `dropMarkers(hovered:)` (the five markers, 96 pt square) and `dropPreview()` (the accent tint), `floatingPanel(title:grip:content:)` (floating glass, shadow, grip dots), `dockRail(_:count:selection:collapsed:item:) -> Int?` (a 40 pt icon column, a letter for a tile with no icon, a count capsule; the clicked index). Tab info is `ImmediateContext.DockTabInfo(title, icon:iconColor:isEdited:badge:style:closable:)` (`closable: false`: no × and `dockArea` never closes the panel; `dockWindows` takes `panelInfo` too). Zone type: the core's `DockZone` |
| Window chrome | `trafficLights(inactive:showsGlyphs:) -> TrafficLight?` (12 pt dots 20 apart, glyphs while any is hovered, grey when inactive; "Close window", "Minimize window", "Zoom window") and `titleBar(_:inactive:)` (28 tall, lights and a centred title), the retained `TrafficLights` and `TitleBar` |
| Windows | `presentInWindow(_:kind:isPresented:style:title:onDismiss:content:)`: a popover (pointing from the widget before it, free to leave the window), sheet, alert or cover in a window of its own, on this window's thread, its `content` (an autoclosure, evaluated when it opens) running that window's frames; modal kinds block this window; its close button, a click outside and Escape call `onDismiss`. `DockStore` and `dockWindows(_:home:panel:)`: a tab dragged out of a `dockArea` becomes a detached host shown in a floating, non-modal window of its own (`PresentationWindowStyle.floating.resizable().nonModal()`: the parent keeps its input, and a click on it does not dismiss the panel); closing it docks the panels back. A frame of the presenter that ran (a click, a key, a command's wake, a timer, not one that only moved the pointer and drew nothing new) invalidates its open presentation windows, so state both show is current in both on the same wake; an idle window runs no frame |
| Table | `table(_ id:rows:columns:selection:sort:header:width:cell:) -> Bool` (header click sorts, again reverses; row click and ↑ ↓ select; header dividers resize; only rows in view recorded; `TableSort` is the app's to apply) |
| Outline | `outline(_ id:count:depth:hasChildren:isExpanded:selection:onToggle:row:) -> Bool` (the caller passes its visible rows flat; indicator click or ← → calls `onToggle`; ↑ ↓ select; virtualised) |
| Navigation | `sidebar { }`, `sidebarSection(_:)`, `sidebarLink(_:icon:selected:) -> Bool` (`icon` a `ThemeIcon` before the title), `navigationBar(_:leading:trailing:)`, `navigationStack(_ id:depth:title:onBack:) { level in }` (the app owns the path; only the top page is recorded; Back, Escape and ⌘[ report `onBack` after the page; pushes and pops slide; covered pages keep their widgets' state), `splitView(_ id:sidebarWidth:sidebar:detail:)` |
| Vector canvas | `canvas(_ id:width:height:mode:) { c in c.circle(…).fill(…); c.path(handle).stroke(…).trim(to:).rotation(degrees:) }`: circles, ellipses, rounded rects and lines are analytic; paths come from `path(d:)` / `makePath { }` and never re-bake; a shape's `hovered` / `clicked` hit its exact outline as drawn last frame |
| Drag and drop | `draggable(_ id:payload:) { }` (an `Int` payload; a capsule follows the pointer), `dropTarget(_ id:) { isTargeted in } -> Int?` (the payload on release over it) |
| Code editor | `textEditor(_:editor:)` over an `ImmediateTextEditor` (the core's `EditorState`, an optional `SwiftStyler`): visible rows only, gutter, selection, caret, the editor commands, input methods; `softWrap` wraps at the width (a `VisualLineMap` of rows per line, Fenwick prefix sums in the core; arrows, Home/End, clicks follow visual rows); `foldRanges` (logical line ranges, set by the app) give gutter chevrons labelled "Fold N", `toggleFold(atLine:)`, `fold`/`unfold`, ⌥⌘← / ⌥⌘→; a collapsed range's lines take 0 rows in the same map, show "…", and an edit inside unfolds it |
| Theme scope | `colorScheme(_ appearance:_:content:)`, `theme(_ theme:_:content:)`: the content (a `vstack` with the style) drawn in the store's theme for `appearance`, or in `theme`, whatever the window's is: a light and a dark specimen side by side. Colours, glass, icons, spacing and radii follow the scope; text is laid out in the window's typography, so the scope's theme must have the same fonts (debug builds assert it). A scope's theme is looked up again every frame, so it follows `ThemeStore.setThemes`; scopes nest, and the same theme object shares a slot (at most 8 themes in a frame, the window's included) |
| Captured subtrees | `capture(_ id:_:content:)` (a `vstack` whose node range is kept for the next frame), then by `id`: `outline(captured:)` (the `debugOutline` strokes over that capture only), `snapshot(captured:into: &NodeSnapshot)` (last frame's nodes of it as flat columns: kind, depth, rect, role, label bytes; `label(_:)` makes a `String`, for tests and automation), `nodeCenter(captured:label:) -> float2?` (the middle of the first visible node labelled so, nil if none), `capturedRect(_:) -> float4?` (the bounds of the capture's content, its group's visible children, which may be narrower than the stretched group; window points). Last frame's labels stay readable while recording (the text arena is kept one frame beside the node columns) |
| Hit testing | `Style.hitTesting(_ enabled:)`: with `false` the node and everything in it are drawn but never hovered, pressed, clicked or focused; still listed by `automationNodes()` |
| Read-only editor | `ImmediateTextEditor.isEditable` (default `true`): when `false`, typing, input-method text, paste, cut, delete, indent, comment toggling, undo and redo do nothing; selection, caret movement, copy, select all, scrolling, find and folding still work, and no caret blinks |
| Editor display options | `ImmediateTextEditor.matchesBrackets` (default `true`): the bracket beside the caret and its partner (looked for 20,000 units each way, strings and comments not skipped) on the theme's bracket-match colour, found again only when the caret or text moves; `searchQuery` and `searchCaseSensitive`: every match in the rows in view on the theme's search-match colour, found into a reused column only when the query or document changes (`refreshSearch()`, `searchMatchCount`) |
| Identity | `id(_ key:) { }`, `id(index:) { }` |
| State | `scrollOffset(_:)`, `setScrollOffset(_:_:)`, `requestFrame()` |

Every widget takes a `Style`, a plain value built with chained calls: `.frame(width:height:)`,
`.frame(minWidth:maxWidth:…)` (a max of `.infinity` fills), `.fill()`, `.padding(…)`,
`.spacing(_:)`, `.alignment(_:)`, `.offset(x:y:)`, `.background(_:)`, `.border(_:width:)`,
`.cornerRadius(_:)`, `.capsule()`, `.glass(_ role:)`, `.opacity(_:)`, `.shadow(color:radius:x:y:)`,
`.scale(_:anchor:)`, `.clipped()`, `.help(_:)` (the automation label), `.disabled()`.

```swift
ui.hstack(.frame(height: 22).spacing(8)) {
  ui.rect(.accent, .frame(width: 12, height: 12).cornerRadius(3))
  ui.text(row.title, .frame(width: 120, alignment: .leading))
  ui.text(row.detail, color: .secondaryLabel)
}
```

Colours are the theme's roles (`.label`, `.secondaryLabel`, `.accent`, `.separator`,
`.controlBackground`…) and text is set in the theme's type roles (`.body`, `.headline`, `.mono`…)
or a font registered once with `ui.font(_:)`. `DesignLintTests` holds `ImmediateUI` to the same
no-literal-colour rule as the retained library.

### Text without allocating

`ui.text` takes an `ImText`. A literal points at the binary's bytes; an interpolation writes its
pieces straight into the frame's byte arena: `"Frame \(n)"`, `"\(value, precision: 2)"`. A
`String` argument is copied in once (`ImText(string)`). Laid-out text is cached across frames by
(bytes, font, wrap width), so an unchanged label costs a hash and a probe.

### Identity

A widget's id is its label hashed under the ids of the `id { }` blocks around it. Two widgets
with the same label in one frame share state: wrap rows in `ui.id(row.id) { … }` or
`ui.id(index: i) { … }`. Debug builds list such collisions in `ui.duplicates`.

### Memoised subtrees

`ui.memo(id, key: k) { … }` records its content under the id scope of `id` (as `ui.id(id) { … }`),
and runs it only when `k` changed since last frame. With the same key, the nodes it recorded last
frame are copied into this frame's columns instead: one copy per column and per side column
(paints, texts, metas, images, effects), the indices moved, the texts' interpolated bytes moved
into this frame's arena. Layout keeps the copy's sizes when its root is offered the room it had
last frame, and moves its rects with the root; offered other room, the range is measured again
and laid out as any other. A static row of a long list costs a copy, not a recording and a layout.

```swift
for row in rows {
  ui.memo(row.id, key: MemoKey(row.id).with(row.title).with(row.done).value) {
    rowView(row)
  }
}
```

`ui.memo(index: i, key:)` takes a loop index, as `ui.id(index:)`. `MemoKey` hashes values without
allocating (`.with(_:)` for integers, floats, `Bool`, `float4`, `TextRole`, any `Hashable`).

**The key is the caller's.** It must hash everything the content reads: the row's data, and
anything else that can change what it records: a selection, a flag on a model, `ui.size`, the
time, a value from outside. What it leaves out shows stale until the key changes. The content runs
anyway, whatever the key, when:

- the hovered, pressed or focused widget is in the range, or the pointer is over it (last frame's
  rects), and the frame after that stops being so;
- any key went down or text was typed this frame (a shortcut may be taken inside);
- the window's theme, the scoped theme around the memo, or its theme slot changed;
- its content asked for another frame or a wake when last run (an animation, `repeating`, a
  click's result, a caret);
- it was not recorded or copied last frame (scrolled out of a lazy list, say).

So interaction state needs no key: hover, press and focus run the row; a row whose look depends on
anything else (selection held in a model, a theme value it computes from) puts it in the key.

**What is never copied.** A memo whose content keeps state a copy cannot carry runs every frame,
as plain content: anything that asks a pool other than the interaction one for a slot (toggles,
text fields, scroll views, animations, pickers, geometry, charts, canvases, animated icons,
transitions, navigation), an overlay, a rich text, a capture, a theme scope, a sliding stack, a
presentation, a `firstThatFits`, or focusable widgets inside a `keyScope`. Buttons, `pressable`,
text, shapes, images and stacks copy. A memo inside another memo's content, a direct child of a
`slidingStack`, and one recorded during a closed menu's walk are plain content too: the outer
range holds the inner one, so the outer key must cover what the inner content reads (a copy of
the outer one never runs the inner closure to see its key).

**What a copy keeps.** Widget state in pools (an interaction slot) is marked as used, so it lives
as if recorded. Its focusable ids go into the Tab order where it stands. `hashFrame` and the cull
pass see the copied nodes as any others, so what is presented is unchanged.

**Cost.** A copy is a pool lookup, about 25 short `memcpy`s and one pass over its nodes moving
indices: on rows of four nodes about 47 ns a node against 61–70 to record them, and layout about
6 ns a node against 21–24 (it skips the range: a compare per node in the measuring scans, a move
of its rects on the last). The per-copy cost is fixed, so rows of more nodes copy for less per
node. A frame with no memo runs the plain layout loops. The copy reads last frame's columns, which the context
keeps anyway (twice the column memory, as for transitions). A steady frame of memos allocates
nothing (`ImmediateBudgetTests.testMemoisedRowsAllocateNothing`); `ImmediatePassBenchTests`
times `rows-1k-memo` and `rows-10k-memo` beside their plain twins.

### Interaction

A widget is hit where it was drawn last frame (what is on screen), with this frame's pointer, so
`button` returns true on the frame the click arrives. What the click changes shows next frame,
which the window runs at once.

### Gestures

`Interaction` (what `pressable` returns, and what the built-in widgets read) carries more than a
click. `clickCount` is `Input.clickCount` on the frame of the click (0 on others), so
`doubleClicked` is `clicked && clickCount == 2`. `secondaryClicked` is a right press and release
on the widget. A press that moves `Interaction.dragThreshold` (3 points) with the button held is a
drag: `dragging` is true on every frame of it, `dragTranslation` is the pointer minus the press
point, `dragEnded` is the frame the button comes up, and, as in the retained UI, that press is
not also `clicked` (so a button pressed and dragged away is no click either). The press point
and drag flag live in the widget's interaction-pool slot. `pressable` records an hstack with no
chrome of its own (the style gives size, paint and effects), a `Button` automation item by its
label (or `.help`), and animated icons in it play on its hover and press as in a button.

### Scoped keys and shortcuts

`takeKey` outside a `keyScope` is window-wide, as before. Inside one it sees a press only when
the focused widget was recorded inside that scope last frame, or, with nothing focused, when no
focusable widget was (the retained `.onKeyPress` rule). The scope is a plain zstack, nests 8 deep,
and its state is two small columns of ids that swap each frame, so it costs a compare per key.
Focus moves lag the scope by a frame. `Shortcut(key, modifiers)` is what `menuItem(_:shortcut:)`
draws (⌃⌥⇧⌘ then the key, written into the frame arena) and `shortcut(_:)` takes. `menu` runs its
content also while closed, in a pass where `menuItem` records nothing and only returns whether
its shortcut was pressed: a menu's shortcuts work with it closed. Keep a menu's content to items
and dividers, since anything else would record nodes in that pass. An item without a `Shortcut`
returns false while its menu is closed.

### Geometry and `firstThatFits`

`lastRect(label)` is where an interactive widget or a `geometry` container was laid out last
frame, nil before that (or for a zero-sized one). `geometry(label) { size in … }` takes all the
room offered (as the retained `GeometryReader`) and hands its content last frame's size, zero on
the first frame; when the size it is laid out at differs from what it handed out it asks for one
more frame, so a resize settles one frame later and the frame hash stops it there.

`measured(label) { … }` is a plain `vstack` that also remembers its rect for `lastRect`, with no
growing and no extra frame. With `scrollViewport(id)` (where a scroll view showed its content
last frame, in the same window points) it is how a long page leaves out what is out of view:
record a block only while its last rect is near the viewport, and `measuredPlaceholder(label,
height:)` (same label, the block's last height) otherwise, so the page keeps its length and the
block comes back one frame after it scrolls near. Call `scrollViewport` in the id scope the scroll
view was named in. The Docs page of the immediate Storybook does this per story.

`firstThatFits(axes, count:) { i in … }` records every candidate every frame, each in a node of
its own under a `fits` node, so all keep their state (as the retained `ViewThatFits` keeps them
mounted); cost: every candidate is built each frame. In the width pass (and the height pass,
for the axes asked) the first candidate whose measured size fits the room the group got wins, or
the last when none does; the others get a `hidden` flag and zero size and are skipped by the later
passes, drawing, hit-testing, hashing and automation. A group asked for both axes keeps every
candidate that fits the width, then picks among them by height, which differs from the retained
choice only when no candidate fits both. List candidates largest first.

## Layout

Four linear scans over the frame's nodes (see `ImmediateModePlan.md`, *Data-oriented design*):
widths measured children first, widths handed down, heights measured (text wraps at its final
width), heights handed down and children placed. The rules are the retained layout's for what the
two share (stacks, spacing, padding, fixed and flexible frames, spacers, shapes that fill);
`ImmediateLayoutParityTests` hold them equal.

One difference: a retained stack's alignment (`VStack(alignment:)`) and its frame's are two
things; an immediate node has one `alignment`, used for where its children sit in spare room on
both axes. `VStack(alignment: .center) { … }.frame(maxWidth: .infinity, alignment: .topLeading)`
is `ui.vstack(.fill().alignment(.top)) { … }`.

`.alignment(.firstTextBaseline)` (or `.lastTextBaseline`) on an `hstack` lines its children up on the
first (last) line of text each has, as `HStack(alignment: .firstTextBaseline)`; a child that is not a
text, a container included, lines up by its bottom. The stack is as tall as what is above the
baseline plus what is below it. It is one flag on the node and two reads of the text cache's
baseline column: no allocation.

A node with `.clipped()` and a `.cornerRadius(_:)` or `.capsule()` clips its subtree to the rounded
shape (the retained `ClipElement(shape:)`): the renderer's rounded clip entry, anti-aliased, chained
to the rounded clip around it. Hit testing stays rectangular.

## Automation and tests

- **MCP**: an immediate window serves its labelled items (`AutomationItemSource`); `inspect`,
  `act` by label, `assert`, `capture`, `audit` and `changes` work on it as on a retained one
  (`docs/Automation.md`, *Immediate-mode windows*). The Demo's `immediate` scene is one.
- **Immediate Storybook**: `swift run ImmediateStorybook`, the whole gallery written in immediate mode, with its parity test, golden comparison report and whole-app allocation budget (`docs/ImmediateStorybook.md`).
- **Headless**: `ImmediateHarness` (`Tests/ImmediateUITests/Support`) runs a frame closure with
  synthetic input, a fake clock and offscreen Metal; `HeadlessApp` runs immediate scenes.
- **Goldens**: `ImmediateSnapshotTests`, light and dark; `ImmediateStorybookSupportTests` (theme scopes side by side and nested, a capture's outline, plus captures, snapshots, hit testing and the read-only editor).
- **Budgets** (release builds): `ImmediateBudgetTests` (a steady frame allocates nothing, no
  column grows, the text cache answers every label; the same for a frame of memoised rows) and
  `ImmediatePassBenchTests` (nanoseconds per node per pass, `rows-*-memo` beside the plain rows):

  ```bash
  swift test -c release -Xswiftc -enable-testing --filter "ImmediateBudgetTests|ImmediatePassBenchTests"
  ```
- **Memo**: `ImmediateMemoTests` hold a memoised list to the picture, frame hash, clicks, hover,
  focus and Tab order of the plain one, across key changes, a theme switch, a width change, a
  lazy list's scrolling and 200 frames of copying.

## Cost

Per frame woken: record + layout + hash, then, if the hash changed, draw. Measured per node in a
release build (`ImmediatePassBenchTests`): record about 50 ns, layout 13–21 ns, hash 9 ns; draw is
`Graphics2D`'s frame, about 190 ns per node on a 10 000-node screen. An unchanged frame draws
nothing, and an idle `.onDemand` window runs no frames at all.

What the effects add: a node with no effect pays one index per frame. A shadowed or scaled node
pushes one entry on the draw scan's effect stack. A transition costs nothing once settled; while it
plays, a few multiply-adds per drawn node. A removal copies the removed subtree once (its nodes,
paints, texts, images) into the ghost columns, which keep their size across removals, so a warm
removal allocates nothing. Node columns are kept one frame for that copy: twice the column memory,
no extra work. An animated icon at rest draws from its settled pose; a moving one steps its player
(parts × properties) each frame until it settles.

The animation APIs cost one pool slot lookup and one sampler call per call per frame while they run,
none once settled (they stop asking for frames), and allocate nothing. `slidingStack` adds, after
layout, one linear scan of each stack's direct children (a pool lookup per child; stacks and their
animations go in reused buffers); a sliding child gets one appended effect payload for the frames
it moves, and a settled stack only does the scan.

A window under a title bar scans its nodes once more after layout for the bar's empty parts: a
flag test per node, a few compares per item in the bar's row, no allocation; only a frame that
changes them builds a new list and hands it to the window. With no title bar it is a compare.

A theme scope costs one node (its container) and one `Int8` per node in the frame (`themeIndex`);
the draw scan compares it with the theme last set and swaps `graphics.theme` only where it changes,
so a frame with no scope pays one compare per node. The frame hash adds the index and the scoped
themes' identities. A capture costs one node and one 16-byte table entry per frame; `outline`,
`snapshot` and `nodeCenter` are linear in the capture's nodes, and allocate nothing once the
`NodeSnapshot` has grown to the size it needs. `hitTesting(false)` is one flag, inherited as nodes
are recorded. Keeping last frame's text bytes doubles the (small) text arena.

## Layout outline

`ui.debugOutline = true` (or `METALGRAPHICS_LAYOUT_OUTLINE=1` in the environment, which sets its
initial value) strokes every node's rect after the frame is drawn: 1 point wide, 2 for an
interactive node, tinted by node kind with the theme's hues (vstack blue, hstack teal, zstack
indigo, text green, shape pink, scroll orange, list purple, icon mint, divider yellow, spacer
brown). It draws over everything, unclipped, and turning it on or off redraws the window. It is
the retained `LayoutOutline`'s counterpart; a `demo.immediateOutline` command and per-node labels
are not built yet.
