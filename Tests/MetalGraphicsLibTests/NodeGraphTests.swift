import AppKit
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import MetalGraphicsTesting
import ReactiveUI
import simd
import XCTest

/// A graph editor as an app writes one: the document, selection and viewport in its state, edits
/// applied to the document.
@Component
final class GraphEditorFixture: SingleChildElement {
  @State var document: NodeGraphDocument = NodeGraphDocument(nodes: NodeGraphTests.nodes)
  @State var selection: NodeGraphSelection = .empty
  @State var viewport: NodeGraphViewport = NodeGraphViewport(offset: SIMD2(20, 20), zoom: 1)
  @State var style: NodeWireStyle = .curved

  @UIElementBuilder var body: [UIElement] {
    NodeGraph("Editor", nodes: self.document.nodes, links: self.document.links,
              selection: $selection, viewport: $viewport, wireStyle: self.style) { edit in self.document.apply(edit) }
      .frame(width: 800, height: 400)
  }
}

/// `NodeGraph`'s geometry, its document, and its pointer and keys through `UIHarness`: what each
/// gesture reports to `onEdit` and the bindings. The graph never changes its nodes itself.
///
/// The graph: `a` at (0, 0) with an IMAGE output; `b` at (400, 0) with IMAGE and MASK inputs;
/// `c` at (400, 200) with an IMAGE input. Drawn at offset (20, 20), zoom 1, so a view point is
/// the graph point plus 20: `a`'s output is at view (270, 60), `b`'s inputs at (420, 60) and
/// (420, 84), `c`'s at (420, 260).
@MainActor
final class NodeGraphTests: XCTestCase {
  nonisolated static let image = NodeSocket("image", hue: .blue, type: "IMAGE")
  nonisolated static let mask = NodeSocket("mask", hue: .green, type: "MASK")
  nonisolated static let nodes = [
    NodeGraphNode("a", at: SIMD2(0, 0), NodeCardContent(title: "Load", outputs: [image])),
    NodeGraphNode("b", at: SIMD2(400, 0), NodeCardContent(title: "Blend", inputs: [image, mask])),
    NodeGraphNode("c", at: SIMD2(400, 200), NodeCardContent(title: "Save", inputs: [image])),
  ]
  static let index = ["a": 0, "b": 1, "c": 2]
  static let ab = NodeGraphLink(from: "a", 0, to: "b", 0)

  private var edits: [NodeGraphEdit] = []
  private var selections: [NodeGraphSelection] = []
  private var viewports: [NodeGraphViewport] = []

  private func harness(
    nodes: [NodeGraphNode] = NodeGraphTests.nodes, links: [NodeGraphLink] = [], groups: [NodeGraphGroup] = [],
    selection: NodeGraphSelection = .empty, minimap: Bool = false
  ) -> (UIHarness, NodeGraph) {
    let graph = NodeGraph(
      "Test graph", nodes: nodes, links: links, groups: groups, selection: selection,
      viewport: NodeGraphViewport(offset: SIMD2(20, 20), zoom: 1), minimap: minimap
    )
    graph.onEdit = { [unowned self] in self.edits.append($0) }
    graph.onSelectionChange = { [unowned self] in self.selections.append($0) }
    graph.onViewportChange = { [unowned self] in self.viewports.append($0) }
    let harness = UIHarness(size: SIMD2(800, 400)) { graph.frame(width: 800, height: 400) }
    return (harness, graph)
  }

  // MARK: Geometry

  func testTheViewportMapsBothWaysAndZoomsRoundItsAnchor() {
    let v = NodeGraphViewport(offset: SIMD2(20, 30), zoom: 2)
    XCTAssertEqual(v.toView(SIMD2(10, 10)), SIMD2(40, 50))
    XCTAssertEqual(v.toGraph(SIMD2(40, 50)), SIMD2(10, 10))
    let anchor = SIMD2<Float>(300, 200)
    let zoomed = v.zoomed(to: 0.5, around: anchor)
    XCTAssertEqual(zoomed.zoom, 0.5)
    XCTAssertEqual(zoomed.toGraph(anchor), v.toGraph(anchor), "the point under the anchor stays")
    XCTAssertEqual(v.zoomed(to: 100, around: anchor).zoom, NodeGraphViewport.zoomRange.upperBound)
    XCTAssertEqual(NodeGraphViewport(zoom: 0.01).zoom, NodeGraphViewport.zoomRange.lowerBound)
  }

  func testFittingCentresTheBoundsWithoutZoomingInPastTheLimit() {
    let fit = NodeGraphViewport.fitting((SIMD2(0, 0), SIMD2(1000, 500)), in: SIMD2(540, 290))
    XCTAssertEqual(fit.zoom, 0.42, accuracy: 0.001, "the height decides: (290 - 80) / 500")
    XCTAssertEqual(fit.toView(SIMD2(500, 250)), SIMD2(270, 145), "the middle in the middle")
    XCTAssertEqual(NodeGraphViewport.fitting((SIMD2(0, 0), SIMD2(10, 10)), in: SIMD2(800, 600)).zoom, 1.5)
  }

  func testSocketsAndWiresAreFoundNearThePoint() {
    XCTAssertEqual(NodeGraphGeometry.socket(near: SIMD2(253, 41), in: Self.nodes, radius: 11), .output("a", 0))
    XCTAssertEqual(NodeGraphGeometry.socket(near: SIMD2(399, 63), in: Self.nodes, radius: 11), .input("b", 1))
    XCTAssertNil(NodeGraphGeometry.socket(near: SIMD2(300, 40), in: Self.nodes, radius: 11))
    XCTAssertEqual(NodeGraphGeometry.node(at: SIMD2(500, 230), in: Self.nodes), 2)
    // The wire a→b runs level at y 40.
    let near = NodeGraphGeometry.link(near: SIMD2(325, 43), links: [Self.ab], nodes: Self.nodes, index: Self.index, tolerance: 6)
    XCTAssertEqual(near, Self.ab)
    XCTAssertNil(NodeGraphGeometry.link(near: SIMD2(325, 60), links: [Self.ab], nodes: Self.nodes, index: Self.index, tolerance: 6))
    XCTAssertEqual(NodeGraphGeometry.nodes(inRectFrom: SIMD2(380, 180), to: SIMD2(700, 400), in: Self.nodes), ["c"])
    XCTAssertEqual(NodeGraphGeometry.snap(SIMD2(37, -9), to: 20), SIMD2(40, -0))
  }

  func testAWireJoinsOnlyASocketOfItsType() {
    let target = { (point: SIMD2<Float>) in
      NodeGraphGeometry.target(for: .output("a", 0), at: point, nodes: Self.nodes, index: Self.index, snap: 22)
    }
    XCTAssertEqual(target(SIMD2(402, 42)), .input("b", 0), "the image input, snapped to")
    XCTAssertEqual(target(SIMD2(401, 64)), .input("b", 0), "not the mask: the one image input of the card under it")
    XCTAssertEqual(target(SIMD2(380, 240)), .input("c", 0))
    XCTAssertNil(target(SIMD2(300, 300)), "nothing near")
    XCTAssertEqual(
      NodeGraphGeometry.target(for: .input("c", 0), at: SIMD2(255, 40), nodes: Self.nodes, index: Self.index, snap: 22),
      .output("a", 0), "back from an input to an output"
    )
  }

  func testTheDocumentAppliesEditsAndRefusesCyclesAndMismatches() {
    var doc = NodeGraphDocument(nodes: Self.nodes, links: [Self.ab])
    XCTAssertFalse(doc.apply(.connect(NodeGraphLink(from: "a", 0, to: "b", 1))), "IMAGE into MASK")
    XCTAssertTrue(doc.apply(.connect(NodeGraphLink(from: "a", 0, to: "c", 0))))
    XCTAssertEqual(doc.links.count, 2)
    XCTAssertTrue(doc.apply(.reconnect(NodeGraphLink(from: "a", 0, to: "c", 0), to: NodeGraphLink(from: "a", 0, to: "b", 0))))
    XCTAssertEqual(doc.links, [Self.ab], "the reconnected wire replaces the one at its new input")

    var loop = NodeGraphDocument(nodes: [
      NodeGraphNode("x", at: .zero, NodeCardContent(title: "X", inputs: [Self.image], outputs: [Self.image])),
      NodeGraphNode("y", at: .zero, NodeCardContent(title: "Y", inputs: [Self.image], outputs: [Self.image])),
    ], links: [NodeGraphLink(from: "x", 0, to: "y", 0)])
    XCTAssertFalse(loop.apply(.connect(NodeGraphLink(from: "y", 0, to: "x", 0))), "a cycle")

    XCTAssertTrue(doc.apply(.move(NodeGraphMove(positions: ["c": SIMD2(10, 10)], start: [:]))))
    XCTAssertEqual(doc.nodes[2].position, SIMD2(10, 10))
    XCTAssertTrue(doc.apply(.delete(["a"])))
    XCTAssertEqual(doc.nodes.map(\.id), ["b", "c"])
    XCTAssertTrue(doc.links.isEmpty, "a node's links go with it")
  }

  // MARK: Pointer

  func testDraggingTheCanvasPans() {
    let (h, graph) = self.harness()
    h.drag(from: SIMD2(100, 300), to: SIMD2(150, 330))
    XCTAssertEqual(graph.viewport.offset, SIMD2(70, 50))
    XCTAssertEqual(self.viewports.last?.offset, SIMD2(70, 50), "written to the binding")
    XCTAssertTrue(self.edits.isEmpty)
  }

  func testClickingSelectsAndShiftClickingToggles() {
    let (h, graph) = self.harness()
    h.click(at: SIMD2(120, 30))
    XCTAssertEqual(graph.selection.nodes, ["a"])
    h.input.shiftPressed = true
    h.click(at: SIMD2(520, 240))
    h.input.shiftPressed = false
    XCTAssertEqual(graph.selection.nodes, ["a", "c"])
    h.click(at: SIMD2(120, 30))
    XCTAssertEqual(graph.selection.nodes, ["a"], "a click on one of several leaves it alone")
    h.click(at: SIMD2(300, 350))
    XCTAssertEqual(graph.selection, .empty, "a click on the canvas clears it")
  }

  func testDraggingACardMovesTheSelectionSnappedToTheGrid() {
    let (h, graph) = self.harness(selection: NodeGraphSelection(nodes: ["a", "c"]))
    h.mouseDown(at: SIMD2(120, 30))
    h.mouseDrag(to: SIMD2(140, 35))
    let renders = h.renders
    h.mouseDrag(to: SIMD2(157, 41))
    XCTAssertTrue(self.edits.isEmpty, "the graph draws the cards where the drag has them; the app hears once")
    XCTAssertEqual(h.renders, renders + 1)
    XCTAssertEqual(graph.automationItems().first { $0.label == "Load" }?.bounds.x, 20, "the model is unchanged")
    h.mouseUp(at: SIMD2(157, 41))
    XCTAssertEqual(self.edits.count, 1)
    guard case .move(let last)? = self.edits.last else { return XCTFail("\(self.edits)") }
    XCTAssertEqual(last.positions, ["a": SIMD2(40, 20), "c": SIMD2(440, 220)], "37, 11 snapped to 40, 20")
    XCTAssertEqual(last.start, ["a": SIMD2(0, 0), "c": SIMD2(400, 200)])

    // ⌘ at the press toggles the card out of the selection; held once dragging, it frees it.
    self.edits = []
    h.mouseDown(at: SIMD2(120, 30))
    h.input.commandPressed = true
    h.mouseDrag(to: SIMD2(140, 35))
    h.mouseUp(at: SIMD2(157, 41))
    h.input.commandPressed = false
    guard case .move(let free)? = self.edits.last else { return XCTFail("\(self.edits)") }
    XCTAssertEqual(free.positions["a"], SIMD2(37, 11), "⌘ lets it go free")
  }

  func testDraggingFromAnOutputToAnInputConnects() {
    let (h, _) = self.harness()
    h.drag(from: SIMD2(270, 60), to: SIMD2(415, 70))
    XCTAssertEqual(self.edits, [.connect(Self.ab)])
  }

  func testDroppingANewWireOnTheCanvasAsksForANodeThere() {
    let (h, _) = self.harness()
    h.drag(from: SIMD2(270, 60), to: SIMD2(300, 330))
    XCTAssertEqual(self.edits, [.dropWire(.output("a", 0), at: SIMD2(280, 310))])
  }

  func testOverACardAWireTakesTheFirstFreeSocketOfThoseThatFit() {
    // Two sources above each other, and a card with three inputs for them at view (420, 60), (420, 84) and (420, 108).
    let nodes = [
      NodeGraphNode("a", at: SIMD2(0, 0), NodeCardContent(title: "Load", outputs: [Self.image])),
      NodeGraphNode("b", at: SIMD2(0, 200), NodeCardContent(title: "Load", outputs: [Self.image])),
      NodeGraphNode("c", at: SIMD2(400, 0), NodeCardContent(title: "Mix", inputs: [Self.image, Self.image, Self.image])),
    ]
    let output = SIMD2<Float>(270, 260), card = SIMD2<Float>(560, 80)
    func link(_ from: String, _ input: Int) -> NodeGraphLink { NodeGraphLink(from: from, 0, to: "c", input) }
    func dropped(_ from: SIMD2<Float>, on spot: SIMD2<Float>, _ links: [NodeGraphLink]) -> [NodeGraphEdit] {
      self.edits = []
      self.harness(nodes: nodes, links: links).0.drag(from: from, to: spot)
      return self.edits
    }
    XCTAssertEqual(dropped(output, on: card, []), [.connect(link("b", 0))])
    XCTAssertEqual(dropped(output, on: card, [link("a", 0)]), [.connect(link("b", 1))], "the first is taken")
    XCTAssertEqual(dropped(output, on: card, (0..<3).map { link("a", $0) }), [], "none is free")
    // A wire that is lifted off and let go over its own card goes back to where it was, though another socket is free there.
    let both = [link("a", 0), link("b", 1)]
    XCTAssertEqual(dropped(SIMD2(420, 84), on: card, both), [])
    XCTAssertEqual(dropped(SIMD2(420, 84), on: SIMD2(420, 108), both), [.reconnect(link("b", 1), to: link("b", 2))])
    XCTAssertEqual(dropped(SIMD2(420, 84), on: SIMD2(300, 330), both), [.disconnect(link("b", 1))])
  }

  func testALinkedInputLetsItsWireBePickedUp() {
    let (h, _) = self.harness(links: [Self.ab])
    h.drag(from: SIMD2(420, 60), to: SIMD2(418, 262))
    XCTAssertEqual(self.edits, [.reconnect(Self.ab, to: NodeGraphLink(from: "a", 0, to: "c", 0))])
    self.edits = []
    h.drag(from: SIMD2(420, 60), to: SIMD2(300, 330))
    XCTAssertEqual(self.edits, [.disconnect(Self.ab)], "dropped on nothing")
    self.edits = []
    h.click(at: SIMD2(420, 60))
    XCTAssertTrue(self.edits.isEmpty, "a click on a linked input changes nothing")
  }

  func testClickingAWireSelectsItAndDeleteRemovesIt() {
    let (h, graph) = self.harness(links: [Self.ab], selection: NodeGraphSelection(nodes: ["c"]))
    h.click(at: SIMD2(345, 62))
    XCTAssertEqual(graph.selection, NodeGraphSelection(link: Self.ab))
    h.press(.delete)
    XCTAssertEqual(self.edits, [.disconnect(Self.ab)])
    XCTAssertEqual(graph.selection, .empty)
  }

  func testShiftDraggingTheCanvasSelectsWhatTheMarqueeMeets() {
    let (h, graph) = self.harness()
    h.input.shiftPressed = true
    h.drag(from: SIMD2(380, 380), to: SIMD2(700, 250))
    h.input.shiftPressed = false
    XCTAssertEqual(graph.selection.nodes, ["c"])
    XCTAssertEqual(graph.viewport.offset, SIMD2(20, 20), "not a pan")
  }

  func testScrollPansAndCommandScrollZoomsRoundThePointer() {
    let (h, graph) = self.harness()
    h.scroll(by: SIMD2(0, 10), at: SIMD2(400, 200))
    XCTAssertEqual(graph.viewport.offset, SIMD2(20, 30))
    let before = graph.viewport.toGraph(SIMD2(400, 200))
    h.input.commandPressed = true
    h.scroll(by: SIMD2(0, 50), at: SIMD2(400, 200))
    h.input.commandPressed = false
    XCTAssertEqual(graph.viewport.zoom, exp(0.5), accuracy: 0.001)
    let after = graph.viewport.toGraph(SIMD2(400, 200))
    XCTAssertEqual(after.x, before.x, accuracy: 0.01)
    XCTAssertEqual(after.y, before.y, accuracy: 0.01)
  }

  func testKeysDeleteCancelFrameAndSelectAll() {
    let (h, graph) = self.harness()
    h.click(at: SIMD2(120, 30))
    h.press("a", modifiers: .command)
    XCTAssertEqual(graph.selection.nodes, ["a", "b", "c"])
    h.press(.escape)
    XCTAssertEqual(graph.selection, .empty)
    h.press("f")
    let bounds = NodeGraphGeometry.bounds(of: Self.nodes)!
    XCTAssertEqual(graph.viewport, NodeGraphViewport.fitting(bounds, in: SIMD2(800, 400)))
    h.click(at: graph.viewport.toView(SIMD2(500, 230)))
    h.press(.delete)
    XCTAssertEqual(self.edits, [.delete(["c"])])
  }

  func testAGraphSaysHowMuchRoomFramingLeavesAndHowFarItZoomsIn() {
    let (h, graph) = self.harness()
    graph.frameMargin = 10
    graph.frameMaxZoom = 1
    h.click(at: SIMD2(120, 330))
    h.press("f")
    let bounds = NodeGraphGeometry.bounds(of: Self.nodes)!
    XCTAssertEqual(graph.viewport, NodeGraphViewport.fitting(bounds, in: SIMD2(800, 400), margin: 10, maxZoom: 1))
    graph.frame(["c"])
    XCTAssertEqual(graph.viewport.zoom, 1, "one card is not blown up")
  }

  func testADoubleClickActivatesTheNodeOrTheCanvas() {
    let (h, _) = self.harness()
    h.doubleClick(at: SIMD2(520, 240))
    XCTAssertEqual(self.edits.last, .activate(node: "c", at: SIMD2(500, 220)))
    h.doubleClick(at: SIMD2(120, 330))
    XCTAssertEqual(self.edits.last, .activate(node: nil, at: SIMD2(100, 310)))
  }

  // MARK: Automation

  func testEachCardAndSocketInViewIsAnAutomationItem() {
    let (h, graph) = self.harness(selection: NodeGraphSelection(nodes: ["b"]))
    var items = graph.automationItems()
    XCTAssertEqual(items.filter { $0.type == "GraphNode" }.map(\.label), ["Load", "Blend", "Save"])
    XCTAssertEqual(items.first { $0.label == "Blend" }?.selected, true)
    XCTAssertEqual(
      items.filter { $0.type == "GraphSocket" }.map(\.label), ["Load.image", "Blend.image", "Blend.mask", "Save.image"]
    )
    let socket = try! XCTUnwrap(items.first { $0.label == "Blend.mask" })
    XCTAssertEqual(socket.center.x, 420, accuracy: 0.01)
    XCTAssertEqual(socket.center.y, 84, accuracy: 0.01)
    // Panned up 200 points: `a` is off the top, it and its socket go.
    h.drag(from: SIMD2(300, 350), to: SIMD2(300, 150))
    items = graph.automationItems()
    XCTAssertFalse(items.contains { $0.label == "Load" || $0.label == "Load.image" })
    XCTAssertTrue(items.contains { $0.label == "Save" })
    XCTAssertEqual(NodeGraphRegistry.shared.labels.last, "Test graph")
  }

  func testInAComponentEditsComeBackThroughItsState() {
    let editor = GraphEditorFixture()
    let h = UIHarness(size: SIMD2(800, 400)) { editor }
    h.drag(from: SIMD2(270, 60), to: SIMD2(415, 70))
    XCTAssertEqual(editor.document.links, [Self.ab], "the wire, applied by the component")
    let graph = h.all(NodeGraph.self).first!
    XCTAssertEqual(graph.links, [Self.ab], "and passed back to the graph")
    h.drag(from: SIMD2(120, 30), to: SIMD2(160, 30))
    XCTAssertEqual(editor.selection.nodes, ["a"], "the selection binding")
    XCTAssertEqual(graph.nodes[0].position, SIMD2(40, 0), "the move, applied and passed back")
    h.drag(from: SIMD2(300, 350), to: SIMD2(310, 340))
    XCTAssertEqual(editor.viewport.offset, SIMD2(30, 10), "the viewport binding")
    editor.style = .rightAngle
    h.step()
    XCTAssertEqual(graph.wireStyle, .rightAngle, "the style, set from state")
  }

  // MARK: Wire styles and detail

  func testAWireIsHitAlongTheRouteOfItsStyle() {
    let ac = NodeGraphLink(from: "a", 0, to: "c", 0)
    // a's output at graph (250, 40), c's input at (400, 240): right-angle, the vertical run is at
    // x 325; the curve passes y 70 near x 294.
    let point = SIMD2<Float>(325, 70)
    XCTAssertNil(NodeGraphGeometry.link(near: point, links: [ac], nodes: Self.nodes, index: Self.index, tolerance: 6))
    XCTAssertEqual(
      NodeGraphGeometry.link(near: point, links: [ac], nodes: Self.nodes, index: Self.index, tolerance: 6, style: .rightAngle),
      ac
    )
    let (h, graph) = self.harness(links: [ac])
    graph.setWireStyle(.rightAngle, h.context)
    h.click(at: point + 20)
    XCTAssertEqual(graph.selection.link, ac)
  }

  func testZoomedOutACardIsABandOfItsHueAndItsTitle() {
    let card = [NodeGraphNode("x", at: .zero, NodeCardContent(title: "Upscale", hue: .blue, inputs: [Self.image]))]
    func header(zoom: Float, summaryZoom: Float = 0.6) -> SIMD4<UInt8> {
      let graph = NodeGraph("Detail", nodes: card, viewport: NodeGraphViewport(offset: SIMD2(20, 20), zoom: zoom))
      graph.summaryZoom = summaryZoom
      let h = UIHarness(size: SIMD2(400, 200)) { graph.frame(width: 400, height: 200) }
      // The header's middle, right of where the tile and title are drawn in full.
      return h.pixel(at: SIMD2(20, 20) + SIMD2(200, 14) * zoom)
    }
    func spread(_ p: SIMD4<UInt8>) -> Int { Int(max(p.x, p.y, p.z)) - Int(min(p.x, p.y, p.z)) }
    XCTAssertGreaterThan(spread(header(zoom: 0.4)), 80, "the hue at 50%")
    XCTAssertLessThan(spread(header(zoom: 1)), 40, "the hue at 8%")
    XCTAssertLessThan(spread(header(zoom: 0.4, summaryZoom: 0)), 40, "full detail when told to keep it")
  }

  // MARK: Groups

  /// A group round `c`: (376, 146) to (674, 284), its bar to y 174, drawn at view (396, 166) on.
  static let group: NodeGraphGroup = {
    let frame = NodeGraphGeometry.groupFrame(around: ["c"], in: NodeGraphTests.nodes)!
    return NodeGraphGroup("g", title: "Out", at: frame.position, size: frame.size, hue: .green)
  }()

  func testAGroupFrameIsTheCardsBoxPaddedWithRoomForItsBar() {
    XCTAssertEqual(Self.group.position, SIMD2(376, 146))
    XCTAssertEqual(Self.group.size, SIMD2(298, 138))
    XCTAssertEqual(NodeGraphGeometry.members(of: Self.group, in: Self.nodes), ["c"])
    XCTAssertEqual(NodeGraphGeometry.groupHandle(at: SIMD2(430, 155), in: [Self.group], zoom: 1)?.part, .title)
    XCTAssertEqual(NodeGraphGeometry.groupHandle(at: SIMD2(670, 280), in: [Self.group], zoom: 1)?.part, .corner)
    XCTAssertNil(NodeGraphGeometry.groupHandle(at: SIMD2(380, 190), in: [Self.group], zoom: 1), "the body is nothing")
    XCTAssertNil(NodeGraphGeometry.groupHandle(at: SIMD2(430, 140), in: [Self.group], zoom: 1))
    XCTAssertEqual(
      NodeGraphGeometry.groupHandle(at: SIMD2(430, 140), in: [Self.group], zoom: 0.4)?.part, .title,
      "zoomed out, the title floats above the frame"
    )
  }

  func testDraggingAGroupsTitleMovesItWithItsCardsOnRelease() {
    let (h, graph) = self.harness(groups: [Self.group])
    h.mouseDown(at: SIMD2(450, 175))
    XCTAssertEqual(graph.selection, NodeGraphSelection(group: "g"))
    h.mouseDrag(to: SIMD2(470, 185))
    h.mouseDrag(to: SIMD2(487, 196))
    XCTAssertTrue(self.edits.isEmpty, "drawn there by the graph until the release")
    h.mouseUp(at: SIMD2(487, 196))
    XCTAssertEqual(self.edits, [.moveGroup(NodeGraphGroupMove(
      group: "g", position: SIMD2(420, 160), start: SIMD2(376, 146),
      nodes: NodeGraphMove(positions: ["c": SIMD2(444, 214)], start: ["c": SIMD2(400, 200)])
    ))], "37, 21 moves the group's corner to 413, 167, snapped to 420, 160")
  }

  func testDraggingAGroupsCornerResizesItNoSmallerThanTheMinimum() {
    let (h, _) = self.harness(groups: [Self.group])
    h.drag(from: SIMD2(690, 300), to: SIMD2(500, 250))
    XCTAssertEqual(self.edits, [.resizeGroup("g", size: SIMD2(120, 88), from: SIMD2(298, 138))])
  }

  func testAGroupsBodyLetsThePointerThroughToTheCanvas() {
    let (h, graph) = self.harness(groups: [Self.group])
    h.drag(from: SIMD2(400, 210), to: SIMD2(430, 220))
    XCTAssertEqual(graph.viewport.offset, SIMD2(50, 30), "a pan")
    XCTAssertNil(graph.selection.group)
  }

  func testDeleteRemovesTheSelectedGroupAloneAndCommandGGroupsTheSelection() {
    let (h, graph) = self.harness(groups: [Self.group])
    h.click(at: SIMD2(450, 175))
    XCTAssertEqual(graph.selection.group, "g")
    h.press(.delete)
    XCTAssertEqual(self.edits, [.deleteGroup("g")])
    self.edits = []
    h.click(at: SIMD2(120, 30))
    h.press("g", modifiers: .command)
    XCTAssertEqual(self.edits, [.group(["a"])])
  }

  func testTheDocumentAppliesGroupEdits() {
    var doc = NodeGraphDocument(nodes: Self.nodes, groups: [Self.group])
    XCTAssertTrue(doc.apply(.group(["a", "b"])))
    XCTAssertEqual(doc.groups.last?.id, "group2")
    XCTAssertEqual(doc.groups.last?.hue, .green, "the second of the six hues")
    XCTAssertTrue(doc.apply(.moveGroup(NodeGraphGroupMove(
      group: "g", position: SIMD2(420, 160), start: SIMD2(376, 146),
      nodes: NodeGraphMove(positions: ["c": SIMD2(444, 214)], start: ["c": SIMD2(400, 200)])
    ))))
    XCTAssertEqual(doc.groups[0].position, SIMD2(420, 160))
    XCTAssertEqual(doc.nodes[2].position, SIMD2(444, 214))
    XCTAssertTrue(doc.apply(.resizeGroup("g", size: SIMD2(10, 10), from: .zero)))
    XCTAssertEqual(doc.groups[0].size, NodeGraphGroup.minimumSize)
    XCTAssertTrue(doc.apply(.deleteGroup("g")))
    XCTAssertEqual(doc.groups.map(\.id), ["group2"])
    XCTAssertEqual(doc.nodes.count, 3, "its cards stay")
  }

  func testAGroupIsFoundByItsTitleAndItsCorner() {
    let (_, graph) = self.harness(groups: [Self.group])
    let items = graph.automationItems()
    let title = try! XCTUnwrap(items.first { $0.type == "GraphGroup" })
    XCTAssertEqual(title.label, "Out")
    XCTAssertEqual(title.center.y, 180, accuracy: 0.01, "the middle of its bar, which a click selects")
    XCTAssertTrue(items.contains { $0.type == "GraphGroupResize" && $0.label == "Out resize" })
  }

  func testAnEqualNodeListDrawsNothingNew() {
    let (h, graph) = self.harness()
    let renders = h.renders
    graph.setNodes(Self.nodes, h.context)
    h.step()
    XCTAssertEqual(h.renders, renders)
    var moved = Self.nodes
    moved[0].position = SIMD2(10, 0)
    graph.setNodes(moved, h.context)
    h.step()
    XCTAssertEqual(h.renders, renders + 1)
  }

  // MARK: Collapsed cards

  /// The nodes with `ids` collapsed.
  static func collapsed(_ ids: Set<String>) -> [NodeGraphNode] {
    nodes.map { n in var n = n; n.content.isCollapsed = ids.contains(n.id); return n }
  }

  func testACollapsedCardIsItsHeaderWithItsSocketsAtItsEnds() {
    var content = Self.nodes[1].content
    content.isCollapsed = true
    XCTAssertEqual(NodeCardMetrics.size(of: content), SIMD2(180, 28))
    XCTAssertEqual(NodeCardMetrics.inputSocket(0, of: content), SIMD2(0, 14))
    XCTAssertEqual(NodeCardMetrics.inputSocket(1, of: content), SIMD2(0, 14), "every input at the one dot")
    XCTAssertNil(
      NodeGraphGeometry.socket(near: SIMD2(400, 14), in: Self.collapsed(["b"]), radius: 11),
      "its dot is no socket to drag from"
    )
    XCTAssertEqual(
      NodeGraphGeometry.target(for: .output("a", 0), at: SIMD2(450, 14), nodes: Self.collapsed(["b"]), index: Self.index, snap: 22),
      .input("b", 0), "dropped on it, a wire takes its one input that fits"
    )
  }

  func testClickingAChevronAsksToCollapseOrExpandThatCard() {
    let (h, graph) = self.harness()
    h.click(at: SIMD2(30, 34))
    XCTAssertEqual(self.edits, [.collapse(["a"], true)])
    XCTAssertEqual(graph.selection, .empty, "the chevron does not select")
    graph.setNodes(Self.collapsed(["a"]), h.context)
    h.click(at: SIMD2(30, 34))
    XCTAssertEqual(self.edits.last, .collapse(["a"], false))
  }

  func testOptionCCollapsesTheSelectionOrExpandsItWhenAllAreCollapsed() {
    let (h, graph) = self.harness()
    h.click(at: SIMD2(300, 350))
    graph.select(nodes: ["a", "b"])
    h.press("c", characters: "ç", modifiers: .option)
    XCTAssertEqual(self.edits, [.collapse(["a", "b"], true)])
    graph.setNodes(Self.collapsed(["a", "b"]), h.context)
    h.press("c", characters: "ç", modifiers: .option)
    XCTAssertEqual(self.edits.last, .collapse(["a", "b"], false))
  }

  func testTheDocumentCollapsesCardsButNotReroutes() {
    var doc = NodeGraphDocument(nodes: Self.nodes, links: [Self.ab])
    XCTAssertTrue(doc.apply(.collapse(["a", "b"], true)))
    XCTAssertEqual(doc.nodes.filter(\.content.isCollapsed).map(\.id), ["a", "b"])
    XCTAssertFalse(doc.apply(.collapse(["a"], true)), "already collapsed")
    let id = doc.insertReroute(into: NodeGraphLink(from: "a", 0, to: "b", 0), at: SIMD2(320, 40))!
    XCTAssertFalse(doc.apply(.collapse([id], true)))
  }

  func testACollapsedCardsChevronIsAnAutomationItem() {
    let (_, graph) = self.harness(nodes: Self.collapsed(["c"]))
    let items = graph.automationItems()
    XCTAssertTrue(items.contains { $0.type == "GraphNodeToggle" && $0.label == "Collapse Load" })
    XCTAssertTrue(items.contains { $0.type == "GraphNodeToggle" && $0.label == "Expand Save" })
    XCTAssertFalse(items.contains { $0.label == "Save.image" }, "a collapsed card offers no socket alone")
  }

  // MARK: Reroutes

  func testTheDocumentSplitsALinkWithARerouteOfItsType() {
    var doc = NodeGraphDocument(nodes: Self.nodes, links: [Self.ab])
    XCTAssertTrue(doc.apply(.insertReroute(Self.ab, at: SIMD2(322, 40))))
    let reroute = try! XCTUnwrap(doc.nodes.first { $0.id == "reroute1" })
    XCTAssertEqual(reroute.content.kind, .reroute)
    XCTAssertEqual(reroute.content.title, "Reroute 1")
    XCTAssertEqual(reroute.content.hue, .blue, "the output's hue")
    XCTAssertEqual(reroute.position, SIMD2(300, 29), "centred on the point")
    XCTAssertEqual(reroute.size, NodeCardMetrics.rerouteSize)
    XCTAssertEqual(reroute.inputPoint(0), SIMD2(300, 40))
    XCTAssertEqual(reroute.outputPoint(0), SIMD2(344, 40))
    XCTAssertEqual(Set(doc.links), [
      NodeGraphLink(from: "a", 0, to: "reroute1", 0), NodeGraphLink(from: "reroute1", 0, to: "b", 0),
    ])
    XCTAssertFalse(doc.apply(.connect(NodeGraphLink(from: "reroute1", 0, to: "b", 1))), "it carries IMAGE, not MASK")
    XCTAssertFalse(doc.apply(.insertReroute(Self.ab, at: .zero)), "the link is gone")
    XCTAssertEqual(doc.insertReroute(into: NodeGraphLink(from: "reroute1", 0, to: "b", 0), at: SIMD2(370, 40)), "reroute2")
  }

  func testOptionClickingAWireAsksForARerouteThere() {
    let (_, graph) = self.harness(links: [Self.ab])
    graph.begin(at: SIMD2(345, 60), reroute: true)
    graph.end(at: SIMD2(345, 60))
    XCTAssertEqual(self.edits, [.insertReroute(Self.ab, at: SIMD2(325, 40))])
    XCTAssertTrue(graph.insertReroute(into: Self.ab))
    guard case .insertReroute(_, let middle)? = self.edits.last else { return XCTFail("no reroute asked for") }
    XCTAssertEqual(middle.x, 325, accuracy: 0.5, "with no point, the middle of its route")
    XCTAssertFalse(graph.insertReroute(into: NodeGraphLink(from: "a", 0, to: "c", 0)), "no such link")
  }

  func testAReroutesEndsAreSocketsAndItsMiddleMovesIt() {
    var doc = NodeGraphDocument(nodes: Self.nodes, links: [Self.ab])
    doc.insertReroute(into: Self.ab, at: SIMD2(322, 40))
    let (h, _) = self.harness(nodes: doc.nodes, links: doc.links)
    // The pill spans view (320, 49) to (364, 71).
    h.drag(from: SIMD2(342, 60), to: SIMD2(362, 100))
    guard case .move(let move)? = self.edits.last else { return XCTFail("the middle did not move it") }
    XCTAssertEqual(Array(move.positions.keys), ["reroute1"])
    h.drag(from: SIMD2(364, 60), to: SIMD2(420, 260))
    XCTAssertEqual(self.edits.last, .connect(NodeGraphLink(from: "reroute1", 0, to: "c", 0)), "its right end wires on")
  }

  // MARK: Run states and previews

  func testABadgeSaysWhatTheStateIs() {
    func badge(_ state: NodeCardState?, _ status: String? = nil) -> String? {
      NodeCardLayout.badge(NodeCardContent(title: "K", status: status, state: state))
    }
    XCTAssertEqual(badge(.queued), "queued")
    XCTAssertEqual(badge(.running(step: 3, total: 20)), "3/20")
    XCTAssertEqual(badge(.running(step: 0, total: 0), "loading"), "loading")
    XCTAssertEqual(badge(.cached), "cached")
    XCTAssertEqual(badge(.done(seconds: 1.25), "2 images"), "1.3s · 2 images")
    XCTAssertNil(badge(.failed("Out of memory")), "the warning sign alone")
    XCTAssertEqual(badge(nil, "12 / 20"), "12 / 20")
  }

  func testARunningCardIsRingedInTheWarningHueAndAFailedOneInTheDestructive() {
    func ring(_ state: NodeCardState?) -> SIMD4<UInt8> {
      let card = [NodeGraphNode("x", at: .zero, NodeCardContent(title: "Upscale", inputs: [Self.image], state: state))]
      let graph = NodeGraph("States", nodes: card, viewport: NodeGraphViewport(offset: SIMD2(20, 20), zoom: 2))
      let h = UIHarness(size: SIMD2(600, 300)) { graph.frame(width: 600, height: 300) }
      // The bottom edge, halfway along: inside the 2-point ring (4 at zoom 2).
      return h.pixel(at: SIMD2(20 + 250, 20 + 60 * 2 - 1.5))
    }
    func spread(_ p: SIMD4<UInt8>) -> Int { Int(max(p.x, p.y, p.z)) - Int(min(p.x, p.y, p.z)) }
    let idle = ring(nil), running = ring(.running(step: 1, total: 4)), failed = ring(.failed("x"))
    XCTAssertLessThan(spread(idle), 40, "a grey hairline")
    XCTAssertGreaterThan(spread(running), 80)
    XCTAssertGreaterThan(running.y, running.z, "warm: more green than blue")
    XCTAssertGreaterThan(spread(failed), 80)
    XCTAssertGreaterThan(failed.x, failed.y, "red")
  }

  func testAPreviewInsideGrowsTheCardAndOneBelowHangsUnderIt() throws {
    var content = NodeCardContent(title: "Save", inputs: [Self.image])
    let plain = NodeCardMetrics.size(of: content)
    content.preview = NodeCardPreview(nil, height: 120)
    XCTAssertEqual(NodeCardMetrics.size(of: content).y, plain.y + 124)
    XCTAssertEqual(NodeCardMetrics.overhang(of: content), 0)
    let image = NSImage(size: NSSize(width: 40, height: 20), flipped: false) { rect in
      NSColor.red.setFill()
      rect.fill()
      return true
    }
    let texture = try XCTUnwrap(ImageManager.shared.texture(for: image))
    content.preview = NodeCardPreview(texture, height: 90, placement: .below)
    XCTAssertEqual(NodeCardMetrics.size(of: content), plain, "below, it is not part of the card")
    XCTAssertEqual(NodeCardMetrics.overhang(of: content), 98)
    XCTAssertEqual(NodeCardPreview(texture, height: 90, placement: .below), content.preview)
    XCTAssertNotEqual(NodeCardPreview(nil, height: 90, placement: .below), content.preview)

    // Drawn: red under the card, from 8 points below it.
    let graph = NodeGraph("Preview", nodes: [NodeGraphNode("s", at: .zero, content)],
                          viewport: NodeGraphViewport(offset: SIMD2(20, 20), zoom: 1))
    let h = UIHarness(size: SIMD2(400, 300)) { graph.frame(width: 400, height: 300) }
    let below = h.pixel(at: SIMD2(20 + 125, 20 + plain.y + 8 + 45))
    XCTAssertGreaterThan(Int(below.x), Int(below.z) + 100, "the image")
  }

  // MARK: Minimap

  func testTheMinimapMapsTheGraphAndTheViewIntoItsCorner() throws {
    let viewport = NodeGraphViewport(offset: SIMD2(20, 20), zoom: 1)
    let map = try XCTUnwrap(NodeGraphMinimap(
      content: NodeGraphGeometry.bounds(of: Self.nodes), viewport: viewport, viewSize: SIMD2(800, 400)
    ))
    XCTAssertEqual(map.origin, SIMD2(588, 258), "12 from the bottom-right corner")
    let p = SIMD2<Float>(123, 45)
    XCTAssertEqual(map.toGraph(map.toView(p)).x, p.x, accuracy: 0.01)
    XCTAssertEqual(map.toGraph(map.toView(p)).y, p.y, accuracy: 0.01)
    for corner in [viewport.toGraph(.zero), viewport.toGraph(SIMD2(800, 400))] {
      XCTAssertTrue(map.contains(map.toView(corner)), "what is in view is on the map")
    }
    XCTAssertNil(NodeGraphMinimap(content: nil, viewport: viewport, viewSize: SIMD2(200, 120)), "no room")
  }

  func testClickingOrDraggingTheMinimapMovesTheViewThere() throws {
    let (h, graph) = self.harness(minimap: true)
    let map = try XCTUnwrap(graph.minimap())
    let point = SIMD2<Float>(688, 323)
    h.mouseDown(at: point)
    let target = map.toGraph(point)
    XCTAssertEqual(graph.viewport.toGraph(SIMD2(400, 200)).x, target.x, accuracy: 0.01, "centred there")
    XCTAssertEqual(graph.viewport.toGraph(SIMD2(400, 200)).y, target.y, accuracy: 0.01)
    h.mouseDrag(to: point + SIMD2(30, 0))
    h.mouseUp(at: point + SIMD2(30, 0))
    XCTAssertEqual(graph.viewport.toGraph(SIMD2(400, 200)).x, map.toGraph(point + SIMD2(30, 0)).x, accuracy: 0.01,
                   "following the drag over the map as it was at the press")
    XCTAssertTrue(self.edits.isEmpty)
    XCTAssertEqual(graph.selection, .empty)
    XCTAssertTrue(graph.automationItems().contains { $0.type == "GraphMinimap" && $0.label == "Minimap" })
    graph.setShowsMinimap(false, h.context)
    XCTAssertFalse(graph.automationItems().contains { $0.type == "GraphMinimap" })
  }

  func testARoutesMidpointIsHalfwayAlongIt() {
    let route = NodeWireRouter.route(from: SIMD2(0, 0), to: SIMD2(100, 0), style: .straight)
    XCTAssertEqual(route.midpoint.x, 50, accuracy: 0.01)
    XCTAssertEqual(route.midpoint.y, 0, accuracy: 0.01)
  }
}
