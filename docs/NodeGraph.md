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
- `NodeGraphViewport(offset:zoom:)`: a graph point `p` is drawn at `p * zoom + offset`, view
  points from the graph's top-left corner. Zoom stays in 0.2 to 2.5; `fitting(_:in:)` frames a
  rect with a 40-point margin, zooming in no further than 1.5.
- `NodeGraphGeometry`: the pure hit tests and measures the element uses (`node(at:)`,
  `socket(near:)`, `link(near:)`, `target(for:at:)`, `nodes(inRectFrom:to:)`, `bounds`, `snap`).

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
| Drag from an output, or back from an empty input | a dashed wire; dropped within 22 view points of a socket that accepts it (or on a card with exactly one such socket), `.connect`; on empty canvas, `.dropWire` |
| Drag a linked input | picks its wire up: `.reconnect` onto another input, `.disconnect` onto nothing |
| Double-click | `.activate` |
| Drag a group's title bar (or the title floating above it) | moves the group and its cards, snapped; a click selects it |
| Drag a group's bottom-right corner (18 view points) | resizes it, no smaller than 120 by 80 |
| A group's body | nothing: the pointer passes through, so panning and the marquee work over it |
| Delete, Esc, F, ⌘A, ⌘G (with focus: a press on the graph gives it) | delete the selected wire, group or cards; drop a dragged wire, else the wire or group selection, else the selection; frame the selection, the group or everything; select all; group the selection |

## Groups

`groups:` are drawn under the wires: a body of the group's hue at 10%, a 28-point title bar at 30%
with the title (semibold, max(10, 14 × zoom) view points, shrunk to fit), an edge at 55% (a 2-point
accent while selected) and a grip of three strokes in the bottom-right corner. When the bar would
be under 16 view points the title floats above the frame instead, in a capsule of the hue at 45%,
12 points. A group's title is shaped once and scaled. Dragging it draws the group and its cards
where the pointer has them, and reports one `.moveGroup` on release; a corner drag one
`.resizeGroup`. AIStudio's group menu (colour, delete with its cards) is the app's.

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
(`title resize`) on its corner. Each card in view is an item of type `GraphNode` (label: its title, value: its id, `selected`),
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
- **Hit tests** are linear in the nodes and links, on a press, a release and a hover move.
- **Nothing per frame** otherwise: no frame observer, no animation.

## Not yet

Still to come, in the order the migration needs them: reroutes, collapsed cards, the minimap, and the card's running, failed and preview states from the canvas's `NodeCard`. A card
zoomed out shows its title in the body only (AIStudio's also shows it in the header). A card's widgets are
drawn, not edited: an app edits values in an inspector.
