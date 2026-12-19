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
| Delete, Esc, F, ⌘A (with focus: a press on the graph gives it) | delete the selected wire or cards; drop a dragged wire, else the wire selection, else the selection; frame the selection or everything; select all |

Wires that touch the selection are 1.35 times as wide and drawn over the rest, which dim towards
the canvas; the hovered wire is 1.6 times as wide; the selected one has an accent halo. A wire is
2 view points wide (at least 1.25) and leaves and arrives horizontally (`NodeCardDrawing.drawWire`).

## Automation

Each card in view is an item of type `GraphNode` (label: its title, value: its id, `selected`),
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
  the story's 7 cards at zoom 0.7, 1.6 ms; 200 cards and 199 wires all in view at zoom 0.2,
  3.8 ms; the same at zoom 1 (a few in view), 1.0 ms. The dot grid is much of it.
- **Hit tests** are linear in the nodes and links, on a press, a release and a hover move.
- **Nothing per frame** otherwise: no frame observer, no animation.

## Not yet

This is the canvas AIStudio's editor needs first. Still to come, in the order the migration needs
them: AIStudio's other wire styles (right-angle and straight, its `WireRouter`), groups, reroutes,
collapsed cards, a level of detail when zoomed out (the title alone below 0.6), the minimap, and
the card's running, failed and preview states from the canvas's `NodeCard`. A card's widgets are
drawn, not edited: an app edits values in an inspector.
