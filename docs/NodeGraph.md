# Node graphs

`NodeGraph` is a node graph editor's canvas in one retained element: node cards
(`NodeCardDrawing`, the design canvas's `NodeCard`) and the wires between them over a dot grid,
panned, zoomed, selected, dragged and wired with the pointer and keys. It matches the design
canvas's *Screens ▸ Workflow graph* board. It was built for AIStudio's workflow editor
(`../AIStudio/docs/metalgraphics-migration-plan.md`, phase 2).

```swift
@Component
final class WorkflowEditor: SingleChildElement {
  @State var document: NodeGraphDocument = NodeGraphDocument(nodes: nodes, links: links)
  @State var selection: NodeGraphSelection = .empty
  @State var viewport: NodeGraphViewport = NodeGraphViewport()

  @UIElementBuilder var body: [UIElement] {
    NodeGraph("Workflow", nodes: self.document.nodes, links: self.document.links,
              selection: $selection, viewport: $viewport) { edit in self.document.apply(edit) }
  }
}
```

(`GraphEditorFixture` in `Tests/MetalGraphicsLibTests/NodeGraphTests.swift` is this, tested.) A
hand-built tree passes `Binding`s, or values and sets `onSelectionChange` and `onViewportChange`.

## It is controlled

The graph never changes its nodes or links. Every change the user makes is a `NodeGraphEdit`
passed to `onEdit`; the app applies it to its own model, one undo step each, and passes the new
`nodes` and `links` back. It may refuse one (a wire that would close a cycle) by doing nothing.
The selection and the viewport are bindings the graph writes as the user changes them.

| Edit | When | The app |
| --- | --- | --- |
| `.move(NodeGraphMove)` | cards dragged, on release (while the pointer moves the graph draws them there itself) | sets `positions`: one undo step, back to `start` |
| `.connect(link)` | a wire dropped on a socket that accepts it | adds it, replacing what arrived at that input |
| `.reconnect(old, to: new)` | a linked input's wire picked up and dropped on another input | one step: removes `old`, adds `new` |
| `.disconnect(link)` | a picked-up wire dropped on nothing, or a selected wire deleted | removes it |
| `.delete(ids)` | Delete with cards selected | removes them and their links |
| `.dropWire(port, at:)` | a new wire dropped on empty canvas, graph point | offers the nodes that could take it there (AIStudio's node search) |
| `.activate(node:at:)` | a double click on a card, or on the canvas (`node` nil) | opens it, or the node search |
| `.group(ids)` | ⌘G with cards selected | adds a group round them (`NodeGraphGeometry.groupFrame(around:)`) |
| `.moveGroup(NodeGraphGroupMove)` | a group dragged by its title, on release | sets the group's position and its cards' (`nodes`): one step |
| `.resizeGroup(id, size:from:)` | a group's corner dragged, on release | sets its size |
| `.deleteGroup(id)` | Delete with a group selected | removes the group; its cards stay |
| `.collapse(ids, collapsed)` | a card's chevron clicked, or ⌥C with cards selected | sets their `isCollapsed` (Reroutes do not collapse) |
| `.insertReroute(link, at:)` | ⌥-click on a wire, graph point | splits the link with a Reroute centred there (`NodeGraphDocument.insertReroute(into:at:)`) |
| `.setValue(node:key:value:)` | a widget edited on its card (a toggle clicked, a field's Return or a click outside it, a menu item picked), or a note's words (`key` `NodeGraphEdit.noteKey`) | sets the value, as text: one step |

`NodeGraphDocument` (nodes and links as plain values) applies edits the plain way, refusing a
wire that joins sockets of different types or closes a cycle: what the story, the tests or a small
app keep. AIStudio applies edits to its own `Graph` instead.

## The model

- `NodeGraphNode(id, at: position, content)`: a card's id (unique in its graph), its top-left
  corner in graph points, and its `NodeCardContent`. The graph draws the selected ring from its
  selection and an input's filled dot from its links, whatever the content says.
- `NodeSocket(name, hue:, type:)`: a socket's `type` decides what a wire may join (`accepts`):
  equal types, or either nil or `"*"`. The hue is the dot's and its wires' colour.
- `NodeGraphLink(from: node, output, to: node, input)`: an input takes one link at most, so a
  link is named by its input (`id`).
- `NodeGraphGroup(id, title:, at:, size:, hue:)`: a labelled rect behind the cards, AIStudio's
  `GraphGroup`. A card is in it when the card's top-left corner is inside it
  (`NodeGraphGeometry.members(of:in:)`), so it is computed, not stored: moving a card out of the
  rect takes it out. It is at least 120 by 80.
- `NodeCardContent` also carries `kind` (`.card`, `.reroute` or `.note`), `isCollapsed`, `state` (a
  `NodeCardState`) and `preview` (a `NodeCardPreview`): see below. Sizes and socket points follow
  from them (`NodeCardMetrics.size(of:)`, `inputSocket`, `outputSocket`, `overhang`).
- `NodeGraphViewport(offset:zoom:)`: a graph point `p` is drawn at `p * zoom + offset`, view
  points from the graph's top-left corner. Zoom stays in 0.2 to 2.5; `fitting(_:in:)` frames a
  rect with a 40-point margin, zooming in no further than 1.5. A graph in a small panel sets its own
  `frameMargin` and `frameMaxZoom`, which `frame(_:)` and F go by.
- `NodeGraphGeometry`: the pure hit tests and measures the element uses (`node(at:)`,
  `socket(near:)`, `link(near:)`, `target(for:at:)`, `nodes(inRectFrom:to:)`, `bounds`, `snap`).

## Editing on the canvas

A card's widgets edit in place when their `NodeWidget` says how (`control`, a
`NodeWidgetControl`); each edit is one `.setValue` naming the widget's `key` (its label unless
given), for the app to apply and pass back:

- `.toggle(on)`: a checkbox before the label; a click on the row flips it (`"true"`/`"false"`).
- `.field`: a click on the value's well lays a text field over it, with the keyboard in it and the
  value selected. Return or a click outside keeps what was typed, Escape gives it up; a scroll
  outside it keeps it too.
- `.menu(values)`: a click on the well opens a menu of the values at it, the current one checked.
- `.none`: shown only.

A widget of several `lines` shows its value alone, wrapped, in a well across the card: a multiline
string's preview, edited elsewhere (AIStudio's inspector). All happen on the release, so a press
that becomes a drag edits nothing, and none below `summaryZoom`. A note
(`NodeCardContent.note(_:text:hue:)`, 250 by 150) is a card washed in its hue with its title and
words; a double click on its body opens an editor over it (`.setValue` with
`NodeGraphEdit.noteKey`); its header activates as a card's does. `beginEditing(node:key:)` and
`setValue(node:key:value:)` do the same from code.

`menu:` builds the items of the menu a right click opens (`MenuItem`, `MenuSeparator`,
`Submenu`, as `.contextMenu` takes) from what is under the pointer, a `NodeGraphMenuTarget`
(`.node`, `.link`, `.group` or `.canvas`) and the graph point. A card that was not selected is
selected first, a wire or a group is selected. `openMenu(for:at:)` opens it from code. While a
menu or an editor is open it takes the keys: Escape closes it. A menu that starts with
`MenuSearch()` finds its items by what is typed.

`hiddenWireTypes:` hides the wires leaving outputs of those types (AIStudio's Model Wires off):
they are drawn, and hit, only while a card they join (or the wire) is selected; their inputs still
show linked. The hovered wire has a label by the pointer on the floating panel's glass: its type in
its hue, then `From.output → To.input`.

A drop is the app's: wrap the graph in `.dropDestination(for:)`; its point, from the graph's
top-left corner, is a graph point through `viewport.toGraph`. A `.draggable` string from another
MetalGraphics view arrives as `ExternalItem.text`.

`grid:` (20 by default; AIStudio's is 24) is the dots' spacing and what a dragged card snaps to; `snaps:` turns the
snapping off (⌘ held while dragging lets a card go free either way).

## Pointer and keys

| Input | Does |
| --- | --- |
| Drag the canvas, scroll, middle-drag | pans |
| ⌘-scroll, pinch, `=` `-` `0` | zooms round the pointer (keys: round the middle) |
| Click a card; ⇧- or ⌘-click | selects it; toggles it |
| Click a wire (within 6 view points) | selects it |
| Click the canvas | clears the selection |
| ⇧-drag the canvas | marquee: selects what it meets |
| Drag a card | moves the selection, snapped to the 20-point grid (`grid`, `snapsToGrid`); ⌘ held while dragging lets it go free |
| Drag from an output, or back from an empty input | a dashed wire; dropped within 22 view points of a socket that accepts it, or on a card that has one (of several inputs the first without a wire), `.connect`; on empty canvas, `.dropWire` |
| Drag a linked input | picks its wire up: `.reconnect` onto another input, `.disconnect` onto nothing; over its own card it goes back to where it was |
| Double-click | `.activate` |
| Drag a group's title bar (or the title floating above it) | moves the group and its cards, snapped; a click selects it |
| Drag a group's bottom-right corner (18 view points) | resizes it, no smaller than 120 by 80 |
| A group's body | nothing: the pointer passes through, so panning and the marquee work over it |
| Click a card's chevron (its header's leading 21 points, at full detail) | `.collapse` of that card, the other way |
| ⌥-click a wire | `.insertReroute` there |
| Click or drag the minimap | moves the view to centre on that point, over the map as it was at the press |
| ⌥C | `.collapse` of the selected cards, or of their expanding when all are collapsed |
| Click a toggle, a field's or a menu's well | edits the widget (Editing on the canvas) |
| Double-click a note's body | edits its words |
| Right-click | the `menu` for what is under the pointer |
| Delete, Esc, F, ⌘A, ⌘G (with focus: a press on the graph gives it) | delete the selected wire, group or cards; drop a dragged wire, else the wire or group selection, else the selection; frame the selection, the group or everything; select all; group the selection |

## Groups

`groups:` are drawn under the wires: a body of the group's hue at 10%, a 28-point title bar at 30%
with the title (semibold, max(10, 14 × zoom) view points, shrunk to fit), an edge at 55% (a 2-point
accent while selected) and a grip of three strokes in the bottom-right corner. When the bar would
be under 16 view points the title floats above the frame instead, in a capsule of the hue at 45%,
12 points. A group's title is shaped once and scaled. Dragging it draws the group and its cards
where the pointer has them, and reports one `.moveGroup` on release; a corner drag one
`.resizeGroup`. AIStudio's group menu (colour, delete with its cards) is the app's.

## Reroutes and collapsed cards

A Reroute is a node of kind `.reroute` (`NodeCardContent.reroute(_:hue:type:)`): a 44 by 22 pill
with its input on the left end and its output on the right, edged in its hue (the accent while
selected), a dot 9 points in from each end. Drag its middle to move it, its left end to pick up
the incoming wire, its right end to wire on; it is a node like any other to the hit tests, the
routes and the edits. `NodeGraphDocument` puts one in on `.insertReroute`: `reroute1`,
"Reroute 1"…, in the hue and type of the output the link leaves, so wires through it are checked
as a wire straight from that output would be. AIStudio's Reroute resolves its type the same way.

A collapsed card (`isCollapsed`) is its header alone, 180 wide, the chevron pointing right, and
in place of its rows one dot at each end of the header: the first input's (filled when any input
is linked) and the first output's. Every wire into it meets at the left dot, every wire out at
the right one. The header shows how many links it has, in and out, unless it is running. Its dots
are no sockets to drag from (a wire from it starts from the card when expanded), but a wire
dropped on it joins an input that fits, as on any card.

## Run states and previews

`state` is AIStudio's `NodeRunState`, set by the app as a run goes:

| State | Ring | Badge (header, trailing) |
| --- | --- | --- |
| `.queued` | as usual | "queued", or the status |
| `.running(step:total:)` | 2 points, the warning hue | a ring filling clockwise with the steps (a quarter while `total` is 0), `step/total` or the status |
| `.cached` | as usual | a check, "cached" |
| `.done(seconds:)` | as usual | "1.2s", then " · status" |
| `.failed(message)` | 2 points, the destructive hue | a warning sign; the message is the app's to show |

The ring does not spin: a running graph draws when a step comes in, and is idle between. A
card's badge is shaped with its text, so a new step reshapes that card alone.

`preview` is an image on the card (`NodeCardPreview(texture, height:, placement:)`, the texture
from `ImageManager.shared`): `.inside`, a Save or Preview node's result in a well under the rows
(the card grows by its height and 4; without an image the well says "No result yet"), shown at
every zoom; or `.below`, a sampler's live step image hanging 8 points under the card with the
popover shadow, outside its size so the card does not jump, and outside its hit tests. Both fit
the image in their space, keeping its proportions.

## The minimap

`minimap: true` (an argument; `setShowsMinimap`) shows AIStudio's overview in the bottom-right
corner, 200 by 130, 12 in from the edges, on the floating panel's glass: each group in its hue at
18%, each card at 70% (selected ones whole, with an accent edge), and the part in view in the
selection colour with an accent edge, all fitted with 40 graph points round them. A click or a
drag on it centres the view on that point (`NodeGraphMinimap.toGraph`, then
`NodeGraphViewport.centred(on:in:)`), against the map as it was at the press, so the map does not
move under the pointer. It is hidden while the graph is too small to hold it.

## Wires and zooming out

`wireStyle` (an argument, a setting the app keeps) is AIStudio's three: `.curved` (cubics leaving
and arriving horizontally), `.rightAngle` (horizontal and vertical runs, corners rounded 8) and
`.straight` (16-point stubs and a straight run). `NodeWireRouter` routes them as AIStudio's
`WireRouter` does: a wire to a socket left of its output detours round the two cards (between
them when they are 48 points apart, else 24 below both); a right-angle wire's vertical run moves
off the middle by its input's row (6 points a lane), so wires into one card do not overlap; close
cards shrink the stubs and corners. Drawing and hit tests share the route (`NodeGraphGeometry.route`,
`NodeWireRoute.distance`), which keeps its points inline: routing allocates nothing. Only the two
cards a wire joins are routed round; a third card in the way is drawn over it.

Below `summaryZoom` (0.6, AIStudio's) a card is drawn as `NodeCardDetail.title`: its header a band
of the category hue at 50%, its dots without names, and its title alone in the hue, 13 points on
screen (at most 56 of the card's own), smaller when it would not fit. The title is shaped once
and scaled, so zooming reshapes nothing. Set `summaryZoom` to 0 to keep full detail.

Wires that touch the selection are 1.35 times as wide and drawn over the rest, which dim towards
the canvas; the hovered wire is 1.6 times as wide; the selected one has an accent halo. A wire is
2 view points wide (at least 1.25) and leaves and arrives horizontally (`NodeCardDrawing.drawWire`).

## Automation

Each group in view is an item of type `GraphGroup` (label: its title, bounds: its title bar or the
title floating above it, what a click selects and a drag moves) with a `GraphGroupResize` item
(`title resize`) on its corner. At full detail a card's chevron is a `GraphNodeToggle` item
(`Collapse title` or `Expand title`, value `expanded` or `collapsed`); a collapsed card offers no
`GraphSocket` items. The minimap is a `GraphMinimap` item labelled `Minimap`. Each card in view is an item of type `GraphNode` (label: its title, value: its id, `selected`),
and each of its sockets one of type `GraphSocket` (label `title.socket`, value `input` or
`output`), so `act` clicks and drags them by label and `wait` finds them. The element itself is
a `NodeGraph` labelled by its label, its `value` the counts (`nodes`, `links`, `selected`,
`zoom`). An app serves the `graph.*` commands by merging `NodeGraphAutomation.commands` into its
own (the Storybook does); they run on the graph's thread through the paths its input takes, so an
edit reaches `onEdit` as the user's would. Table: `docs/Automation.md` ▸ Node graphs.

## Costs

- **Setting nodes**: an equal list costs one comparison and draws nothing. Otherwise the id index
  is rebuilt, and a card's text is shaped again only when its text changed (a move, a selection or
  a link reshapes nothing: the card's `NodeCardLayout` holds the text alone).
- **A drag** of cards draws them where the pointer has them, without telling the app: one
  `.move` on release, so the app's state is written once per drag, not per pointer move.
- **A frame that draws** (a pan, a zoom, a drag, a hover over a wire): the dot grid (a dot per
  `grid` points, the spacing doubled while under 12 view points: at most about 6,000 dots in a
  1,000 by 600 view), then each wire whose box is in view (16 strokes), then each card in view.
  Nothing is drawn for what is out of view; nothing is allocated but the renderer's buffers.
- **Measured** (release, a 1,000 by 600 view at 2×, a drawn frame while panning, GPU included):
  the story's 7 cards at zoom 0.7, 1.1 to 1.4 ms; 200 cards and 199 wires all in view at zoom 0.2
  (titles alone), 1.9 ms straight, 2.1 right-angle, 2.4 curved; 200 at zoom 1 (a few in view),
  about 1 ms. The dot grid is much of it.
- **The minimap**, when shown: a rect per group and card and its panel's glass, on each frame
  that draws; its bounds are a pass over the nodes and groups. Off, it costs nothing.
- **Run states and previews**: a state change reshapes that card's text once; a preview is one
  image quad, from a texture the app loaded once.
- **Hit tests** are linear in the nodes and links, on a press, a release and a hover move.
- **Editing**: a widget's well is found on a press by a pass over its card's widgets; a field or
  a menu is a popover, made when it opens. Hidden wires cost a type lookup per wire on each drawn
  frame, and a filtered copy of the links on a hover move while any type is hidden. The hovered
  wire's label is shaped once per wire and drawn on each frame that draws while it is hovered; a
  hover move over a wire redraws it there.
- **Nothing per frame** otherwise: no frame observer, no animation.

## Not yet

A card zoomed out shows its title in the body only (AIStudio's also shows it in the header).
AIStudio's subgraphs and video, audio and 3D results (posters of their own) are the app's to draw
as cards or previews. The running ring does not spin.
