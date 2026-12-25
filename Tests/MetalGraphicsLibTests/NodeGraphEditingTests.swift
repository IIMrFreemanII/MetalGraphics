import AppKit
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import MetalGraphicsTesting
import simd
import XCTest

/// What a `NodeGraph` opens over itself: card widgets edited in place (a toggle, a field, a menu
/// of values), a note's words, the menu a right click opens, hidden wires and the hovered wire's
/// label, and cards held where a drag left them until the app's new nodes arrive.
///
/// Drawn at offset (20, 20), zoom 1: a view point is the graph point plus 20. Card `k` at (0, 0)
/// has an output and four widgets under it: Steps (a field), Sampler (a menu), Tiled (a toggle)
/// and Prompt (a three-line preview). The header is 28, the socket row 24, so the widgets' rows
/// start at graph y 52: Steps 52–76, Sampler 76–100, Tiled 100–124, Prompt 124–196.
@MainActor
final class NodeGraphEditingTests: XCTestCase {
  nonisolated static let image = NodeSocket("image", hue: .blue, type: "IMAGE")
  nonisolated static let model = NodeSocket("model", hue: .purple, type: "MODEL")
  nonisolated static let card = NodeCardContent(
    title: "Sampler", inputs: [image], outputs: [image],
    widgets: [
      NodeWidget("Steps", "20", key: "steps", control: .field),
      NodeWidget("Sampler", "euler", key: "sampler", control: .menu(["euler", "dpm++"])),
      NodeWidget("Tiled", "false", key: "tiled", control: .toggle(false)),
      NodeWidget("Prompt", "a lighthouse at dusk", key: "prompt", lines: 3),
    ]
  )
  nonisolated static let nodes = [
    NodeGraphNode("k", at: SIMD2(0, 0), card),
    NodeGraphNode("n", at: SIMD2(400, 200), .note(text: "Remember the seed")),
    NodeGraphNode("m", at: SIMD2(400, 0), NodeCardContent(title: "Model", outputs: [model])),
    NodeGraphNode("u", at: SIMD2(700, 0), NodeCardContent(title: "Use", inputs: [model])),
  ]
  static let mu = NodeGraphLink(from: "m", 0, to: "u", 0)

  private var edits: [NodeGraphEdit] = []
  private var menuTargets: [NodeGraphMenuTarget] = []

  private func harness(
    links: [NodeGraphLink] = [], hidden: Set<String> = [], selection: NodeGraphSelection = .empty
  ) -> (UIHarness, NodeGraph) {
    let graph = NodeGraph(
      "Editing", nodes: Self.nodes, links: links, selection: selection,
      viewport: NodeGraphViewport(offset: SIMD2(20, 20), zoom: 1), hiddenWireTypes: hidden
    )
    graph.onEdit = { [unowned self] in self.edits.append($0) }
    graph.onSelectionChange = { [unowned graph] in _ = graph; _ = $0 }
    graph.menu = { [unowned self] target, _ in
      self.menuTargets.append(target)
      return [MenuItem("Rename") {}, MenuSeparator(), MenuItem("Delete", role: .destructive) {}]
    }
    let harness = UIHarness(size: SIMD2(1100, 500)) { graph.frame(width: 1100, height: 500) }
    harness.settle()
    return (harness, graph)
  }

  // MARK: Sizes

  func testWidgetsAndNotesKeepAIStudiosSizes() {
    // Header 28, one socket row, Steps, Sampler, Tiled one row each, Prompt three: 28 + 24 + 3 × 24 + 72 + 8.
    XCTAssertEqual(NodeCardMetrics.size(of: Self.card), SIMD2(250, 204))
    XCTAssertEqual(NodeCardMetrics.widgetRow(3, of: Self.card)?.top, 124)
    XCTAssertEqual(NodeCardMetrics.widgetRow(3, of: Self.card)?.height, 72)
    XCTAssertEqual(NodeCardMetrics.size(of: .note(text: "x")), SIMD2(250, 150))
    XCTAssertFalse(NodeCardContent.note(text: "x").collapses)
    XCTAssertFalse(Self.card.widgets[3].isEditable, "a preview is edited elsewhere")
  }

  // MARK: Widgets

  func testAClickOnAToggleFlipsItOnTheRelease() {
    let (h, graph) = self.harness()
    h.click(at: SIMD2(60, 132))
    XCTAssertEqual(self.edits, [.setValue(node: "k", key: "tiled", value: "true")])
    XCTAssertEqual(graph.selection.nodes, ["k"], "the card is selected too")
    self.edits = []
    h.drag(from: SIMD2(60, 132), to: SIMD2(200, 300))
    XCTAssertTrue(self.edits.isEmpty, "a press that becomes a drag edits nothing")
  }

  func testAFieldOpensOverTheValueAndReturnKeepsWhatWasTyped() throws {
    let (h, graph) = self.harness()
    h.click(at: SIMD2(245, 84))
    h.settle()
    let field = try XCTUnwrap(h.overlayAll(TextField.self).first, "a field over Steps' value")
    XCTAssertEqual(field.text, "20")
    XCTAssertNotNil(graph.editor)
    h.press("a", modifiers: .command)
    h.type("30")
    h.press(.return)
    h.settle()
    XCTAssertEqual(self.edits, [.setValue(node: "k", key: "steps", value: "30")])
    XCTAssertNil(graph.editor)
    XCTAssertTrue(h.overlayAll(TextField.self).isEmpty)
  }

  func testEscapeGivesTheEditUpAndAClickOutsideKeepsIt() throws {
    let (h, graph) = self.harness()
    XCTAssertTrue(graph.beginEditing(node: "k", key: "steps"))
    h.settle()
    h.type("5")
    h.press(.escape)
    h.settle()
    XCTAssertTrue(self.edits.isEmpty)
    XCTAssertNil(graph.editor)

    XCTAssertTrue(graph.beginEditing(node: "k", key: "steps"))
    h.settle()
    h.press("a", modifiers: .command)
    h.type("8")
    h.click(at: SIMD2(800, 450))
    h.settle()
    XCTAssertEqual(self.edits, [.setValue(node: "k", key: "steps", value: "8")])
  }

  func testAMenuWidgetOffersItsValuesAndAPickSetsIt() throws {
    let (h, _) = self.harness()
    h.click(at: SIMD2(245, 108))
    h.settle()
    let item = try XCTUnwrap(h.overlayAll(Text.self).first { $0.text == "dpm++" })
    h.click(at: item.position + SIMD2(4, 4))
    h.settle()
    XCTAssertEqual(self.edits, [.setValue(node: "k", key: "sampler", value: "dpm++")])
  }

  func testNothingEditsZoomedOutOrOnAPreview() {
    let (h, graph) = self.harness()
    XCTAssertFalse(graph.beginEditing(node: "k", key: "prompt"), "a preview is not a field")
    graph.setViewport(NodeGraphViewport(offset: SIMD2(20, 20), zoom: 0.4))
    h.settle()
    XCTAssertFalse(graph.beginEditing(node: "k", key: "steps"))
    h.click(at: SIMD2(20, 20) + SIMD2(60, 112) * 0.4)
    XCTAssertTrue(self.edits.isEmpty, "zoomed out a toggle's row is the card's body")
  }

  func testTheDocumentSetsWidgetValuesAndNotes() {
    var doc = NodeGraphDocument(nodes: Self.nodes)
    XCTAssertTrue(doc.apply(.setValue(node: "k", key: "tiled", value: "true")))
    XCTAssertEqual(doc.nodes[0].content.widgets[2].control, .toggle(true))
    XCTAssertFalse(doc.apply(.setValue(node: "k", key: "tiled", value: "true")), "unchanged")
    XCTAssertTrue(doc.apply(.setValue(node: "n", key: NodeGraphEdit.noteKey, value: "Seed 42")))
    XCTAssertEqual(doc.nodes[1].content.text, "Seed 42")
    XCTAssertFalse(doc.apply(.setValue(node: "k", key: "missing", value: "1")))
  }

  // MARK: Notes

  func testADoubleClickOnANoteEditsItsWordsInPlace() throws {
    let (h, graph) = self.harness()
    h.doubleClick(at: SIMD2(520, 300))
    h.settle()
    XCTAssertNotNil(graph.editor, "not .activate: the note's words open")
    XCTAssertFalse(self.edits.contains { if case .activate = $0 { true } else { false } })
    XCTAssertFalse(h.overlayAll(TextEditor.self).isEmpty)
    h.type("!")
    h.click(at: SIMD2(1000, 450))
    h.settle()
    guard case .setValue(let node, let key, let value)? = self.edits.last else { return XCTFail("\(self.edits)") }
    XCTAssertEqual(node, "n")
    XCTAssertEqual(key, NodeGraphEdit.noteKey)
    XCTAssertTrue(value.contains("!"), value)
    // The note's header still activates, as a card's does.
    self.edits = []
    h.doubleClick(at: SIMD2(520, 230))
    XCTAssertEqual(self.edits, [.activate(node: "n", at: SIMD2(500, 210))])
  }

  // MARK: The menu

  func testARightClickOpensTheMenuForWhatIsUnderIt() throws {
    let (h, graph) = self.harness(links: [Self.mu])
    h.rightClick(at: SIMD2(520, 30))
    h.settle()
    XCTAssertEqual(self.menuTargets.last, .node("m"))
    XCTAssertEqual(graph.selection.nodes, ["m"], "a card not selected is selected first")
    XCTAssertNotNil(h.overlayAll(Text.self).first { $0.text == "Rename" })
    h.press(.escape)
    h.settle()
    h.rightClick(at: SIMD2(700, 62))
    h.settle()
    XCTAssertEqual(self.menuTargets.last, .link(Self.mu))
    XCTAssertEqual(graph.selection, NodeGraphSelection(link: Self.mu))
    h.press(.escape)
    h.settle()
    h.rightClick(at: SIMD2(300, 450))
    h.settle()
    XCTAssertEqual(self.menuTargets.last, .canvas)
    let delete = try XCTUnwrap(h.overlayAll(Text.self).first { $0.text == "Delete" })
    h.click(at: delete.position + SIMD2(4, 4))
    h.settle()
    XCTAssertNil(h.overlayAll(Text.self).first { $0.text == "Rename" }, "choosing closes it")
  }

  func testAMenuWithASearchTakesWhatIsTyped() {
    let (h, graph) = self.harness()
    var chosen: [String] = []
    graph.menu = { _, _ in [MenuSearch(), MenuItem("Blur") { chosen.append("Blur") }, Submenu("More") { [MenuItem("Sharpen") { chosen.append("Sharpen") }] }] }
    h.rightClick(at: SIMD2(300, 450))
    h.settle()
    h.type("shar")
    h.press(.return)
    h.settle()
    XCTAssertEqual(chosen, ["Sharpen"])
  }

  // MARK: Wires

  func testAHiddenWireIsDrawnAndHitOnlyWhileItsCardsAreSelected() {
    let (h, graph) = self.harness(links: [Self.mu], hidden: ["MODEL"])
    h.click(at: SIMD2(700, 62))
    XCTAssertNil(graph.selection.link, "hidden: nothing to click")
    XCTAssertTrue(graph.isHidden(Self.mu))
    graph.select(nodes: ["u"])
    XCTAssertFalse(graph.isHidden(Self.mu), "shown while a card it joins is selected")
    h.click(at: SIMD2(700, 62))
    XCTAssertEqual(graph.selection.link, Self.mu)
  }

  func testTheHoveredWireIsLabelledWithItsTypeAndEnds() throws {
    let (h, graph) = self.harness(links: [Self.mu])
    h.move(to: SIMD2(700, 62))
    let label = try XCTUnwrap(graph.hoverLabelLayout(Self.mu))
    XCTAssertNotNil(label.type, "MODEL, in its hue")
    XCTAssertEqual(label.hue, .purple)
    XCTAssertGreaterThan(label.text.size.x, 0)
    XCTAssertNotNil(graph.hoverLabel)
  }

  // MARK: Looks

  func testEditableWidgetsAndANoteLookAsRecorded() {
    let (h, graph) = self.harness(links: [Self.mu])
    graph.select(nodes: ["k"])
    h.move(to: SIMD2(700, 62))
    h.settle()
    assertSnapshot(h.snapshot(), named: "node-graph-editing-light", testCase: self)
    h.context.setTheme(.dark)
    h.settle()
    assertSnapshot(h.snapshot(), named: "node-graph-editing-dark", testCase: self)
    h.context.setTheme(.light)
  }

  // MARK: Drags

  func testCardsStayWhereADragLeftThemUntilTheNewNodesArrive() {
    let (h, graph) = self.harness()
    h.drag(from: SIMD2(520, 30), to: SIMD2(560, 70))
    guard case .move(let move)? = self.edits.last else { return XCTFail("\(self.edits)") }
    XCTAssertEqual(graph.heldNodesForTesting, move.positions, "drawn there, not back where the model has them")
    var nodes = Self.nodes
    nodes[2].position = move.positions["m"]!
    graph.setNodes(nodes, h.context)
    XCTAssertNil(graph.heldNodesForTesting)
  }
}
