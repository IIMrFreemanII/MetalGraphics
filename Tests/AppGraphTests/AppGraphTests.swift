import AppGraph
import Foundation
import XCTest

/// A provider that writes what a closure says, counting its reads.
@MainActor private final class FakeProvider: AppGraphProvider {
  let key: String
  var revision = 0
  var build: (inout AppGraphBuilder) -> Void
  init(_ key: String, _ build: @escaping (inout AppGraphBuilder) -> Void) { self.key = key; self.build = build }
  func stamp() async -> AppGraphStamp? { AppGraphStamp(revision) }
  func contribute(into builder: inout AppGraphBuilder) async { build(&builder) }
}

/// A small scene: two objects with materials, a light, a viewport rendering the scene in a panel.
private func sceneGraph(version: Int = 1, color: String = "#FF0000", extra: Bool = false) -> AppGraph {
  var b = AppGraphBuilder()
  b.node("mg://scene", kind: "scene", label: "Untitled", group: "scene")
  b.node("mg://object/A", kind: "object", label: "Red Sphere", group: "scene", attributes: [("shape", "sphere"), ("color", color)])
  b.node("mg://material/A", kind: "material", label: "Red Sphere material", group: "scene", attributes: [("roughness", "0.5")])
  b.node("mg://object/B", kind: "object", label: "Floor", group: "scene", attributes: [("shape", "plane")])
  b.node("mg://light/L", kind: "light", label: "Key Light", group: "lights", attributes: [("kind", "directional")])
  b.node("mg://viewport/V", kind: "viewport", label: "Viewport", group: "panel:V", attributes: [("gpuMs", "3.1")], volatile: ["gpuMs"])
  b.node("mg://panel/V", kind: "panel", label: "Viewport", group: "panel:V")
  b.node("mg://panel/O", kind: "panel", label: "Outliner", group: "panel:O")
  if extra { b.node("mg://object/C", kind: "object", label: "Cube 2", group: "scene", attributes: [("shape", "cube")]) }
  b.edge("mg://scene", "mg://object/A", "contains")
  b.edge("mg://scene", "mg://object/B", "contains")
  b.edge("mg://scene", "mg://light/L", "contains")
  b.edge("mg://object/A", "mg://material/A", "has_material")
  b.edge("mg://viewport/V", "mg://scene", "renders")
  b.edge("mg://viewport/V", "mg://panel/V", "in")
  b.edge("mg://object/A", "mg://missing", "dangles")
  b.summary("scene \"Untitled\" · 2 objects")
  return AppGraphBuilder.merge([b], version: version)
}

final class AppGraphBuilderTests: XCTestCase {
  func testRewritingANodeReplacesItAndDanglingEdgesAreDropped() {
    var b = AppGraphBuilder()
    b.node("mg://a", kind: "x", label: "First", group: "g")
    b.node("mg://a", kind: "x", label: "Second", group: "g")
    b.node("mg://b", kind: "x", label: "B", group: "g")
    b.edge("mg://a", "mg://b", "links")
    b.edge("mg://a", "mg://b", "links")
    b.edge("mg://a", "mg://nowhere", "links")
    let graph = AppGraphBuilder.merge([b], version: 1)
    XCTAssertEqual(graph.nodes.map(\.label), ["Second", "B"])
    XCTAssertEqual(graph.edges.count, 1)
    XCTAssertEqual(graph.degree(graph.index(of: "mg://a")!), 1)
  }

  func testTombstoneLosesToALiveNodeAcrossFragments() {
    var live = AppGraphBuilder()
    live.node("mg://object/A", kind: "object", label: "Cube", group: "scene")
    var history = AppGraphBuilder()
    history.tombstone("mg://object/A", kind: "object", label: "Cube")
    history.tombstone("mg://object/Z", kind: "object", label: "Gone")
    history.node("mg://turn/1", kind: "turn", label: "delete things", group: "turn:1")
    history.edge("mg://turn/1", "mg://object/Z", "deleted")
    let graph = AppGraphBuilder.merge([live, history], version: 1)
    XCTAssertFalse(graph.node("mg://object/A")!.isTombstone)
    XCTAssertTrue(graph.node("mg://object/Z")!.isTombstone)
    XCTAssertEqual(graph.edges.count, 1)
  }

  func testFingerprintIgnoresVolatileAttributes() {
    let a = AppGraphNode(id: "x", kind: "k", label: "L", group: "g", attributes: [.init("value", "1"), .init("size", "2")], volatileKeys: ["value"])
    let b = AppGraphNode(id: "x", kind: "k", label: "L", group: "g", attributes: [.init("value", "9"), .init("size", "2")], volatileKeys: ["value"])
    let c = AppGraphNode(id: "x", kind: "k", label: "L", group: "g", attributes: [.init("value", "1"), .init("size", "3")], volatileKeys: ["value"])
    XCTAssertEqual(a.fingerprint, b.fingerprint)
    XCTAssertNotEqual(a.fingerprint, c.fingerprint)
  }

  func testTextClipsAndQuotes() {
    XCTAssertEqual(AppGraphText.clip("a\n  b\tc", 80), "a b c")
    XCTAssertEqual(AppGraphText.clip(String(repeating: "x", count: 100), 10).count, 10)
    XCTAssertEqual(AppGraphText.quote("say \"hi\""), "\"say \\\"hi\\\"\"")
  }
}

final class AppGraphSearchTests: XCTestCase {
  func testTokenizeSplitsCamelCaseAndPunctuation() {
    XCTAssertEqual(AppGraphSearch.tokenize("DockPanelHost"), ["dock", "panel", "host"])
    XCTAssertEqual(AppGraphSearch.tokenize("Red-Sphere_2"), ["red", "sphere", "2"])
    XCTAssertEqual(AppGraphSearch.tokenize("0E1C4A2B-11"), ["0e1c4a2b", "11"])
  }

  func testExactBeatsPrefixBeatsTrigram() {
    let graph = sceneGraph()
    let search = AppGraphSearch(graph)
    XCTAssertEqual(graph.nodes[search.seeds("red sphere", in: graph)[0].node].id, "mg://object/A")
    XCTAssertEqual(graph.nodes[search.seeds("outl", in: graph)[0].node].id, "mg://panel/O")
    // A typo still finds it, by trigrams.
    XCTAssertEqual(graph.nodes[search.seeds("outlinr", in: graph)[0].node].id, "mg://panel/O")
    XCTAssertTrue(search.seeds("zebra", in: graph).isEmpty)
  }

  func testIdsAndKindsSelectSeeds() {
    let graph = sceneGraph()
    let search = AppGraphSearch(graph)
    XCTAssertEqual(search.seeds("look at mg://light/L please", in: graph).map { graph.nodes[$0.node].id }, ["mg://light/L"])
    let viewports = search.seeds("viewport", in: graph, kinds: ["panel"])
    XCTAssertEqual(viewports.map { graph.nodes[$0.node].id }, ["mg://panel/V"])
  }
}

final class AppGraphQueryTests: XCTestCase {
  func testQueryWalksFromSeedsAndWritesEachEdgeOnce() {
    let graph = sceneGraph()
    let result = graph.query("red sphere", search: AppGraphSearch(graph))
    XCTAssertTrue(result.text.hasPrefix("graph v1"))
    XCTAssertEqual(graph.nodes[result.nodes[0]].id, "mg://object/A")
    XCTAssertTrue(result.text.contains("NODE mg://object/A \"Red Sphere\" object [shape=sphere color=#FF0000] hop0"))
    XCTAssertTrue(result.text.contains("EDGE mg://object/A --has_material--> mg://material/A"))
    XCTAssertEqual(result.text.components(separatedBy: "--has_material-->").count, 2)
    // Two links out reaches the viewport, through the scene.
    XCTAssertTrue(result.text.contains("mg://viewport/V"))
    XCTAssertFalse(graph.query("red sphere", search: AppGraphSearch(graph), depth: 1).text.contains("mg://viewport/V"))
  }

  func testQueryWithNoMatchSuggestsKinds() {
    let graph = sceneGraph()
    let result = graph.query("zebra", search: AppGraphSearch(graph))
    XCTAssertTrue(result.nodes.isEmpty)
    XCTAssertTrue(result.text.contains("no match"))
    XCTAssertTrue(result.text.contains("object"))
  }

  func testHubsAreNotWalkedThrough() {
    var b = AppGraphBuilder()
    b.node("mg://window/w", kind: "window", label: "Main", group: "w")
    b.node("mg://element/target", kind: "element", label: "Needle", group: "w")
    b.edge("mg://element/target", "mg://window/w", "in")
    for i in 0..<60 {
      b.node("mg://element/\(i)", kind: "element", label: "Item \(i)", group: "w")
      b.edge("mg://element/\(i)", "mg://window/w", "in")
    }
    let graph = AppGraphBuilder.merge([b], version: 1)
    let result = graph.query("needle", search: AppGraphSearch(graph), depth: 3)
    XCTAssertEqual(result.nodes.count, 2, result.text)
    XCTAssertTrue(result.text.contains("hop1 hub"))
    // Asked for directly, a hub is a seed and is walked.
    XCTAssertEqual(graph.query("main", search: AppGraphSearch(graph), depth: 1, budget: 6000).nodes.count, 62)
  }

  func testBudgetTruncates() {
    var b = AppGraphBuilder()
    b.node("mg://root", kind: "root", label: "Root", group: "g")
    for i in 0..<200 {
      b.node("mg://leaf/\(i)", kind: "leaf", label: "Leaf number \(i) with a long label", group: "g")
      b.edge("mg://root", "mg://leaf/\(i)", "has")
    }
    let graph = AppGraphBuilder.merge([b], version: 1)
    let result = graph.query("root", search: AppGraphSearch(graph), budget: 300)
    XCTAssertTrue(result.text.contains("TRUNCATED: showed"))
    XCTAssertLessThan(result.text.count, 300 * 3 + 200)
    XCTAssertLessThan(result.nodes.count, 201)
  }

  func testExplainListsLinksByRelation() {
    let graph = sceneGraph()
    let text = graph.explain("mg://object/A", search: AppGraphSearch(graph)).text
    XCTAssertTrue(text.hasPrefix("NODE mg://object/A \"Red Sphere\" object"))
    XCTAssertTrue(text.contains("<--contains-- mg://scene \"Untitled\" scene"))
    XCTAssertTrue(text.contains("--has_material--> mg://material/A"))
    // By label too.
    XCTAssertTrue(graph.explain("key light", search: AppGraphSearch(graph)).text.hasPrefix("NODE mg://light/L"))
    XCTAssertTrue(graph.explain("zebra", search: AppGraphSearch(graph)).text.hasPrefix("No node"))
  }

  func testPathFollowsLinksEitherWay() {
    let graph = sceneGraph()
    let result = graph.path(from: "mg://material/A", to: "mg://panel/V", search: AppGraphSearch(graph))
    XCTAssertEqual(result.nodes.map { graph.nodes[$0].id }, ["mg://material/A", "mg://object/A", "mg://scene", "mg://viewport/V", "mg://panel/V"])
    XCTAssertTrue(result.text.contains("mg://material/A \"Red Sphere material\" <--has_material-- mg://object/A"))
    XCTAssertTrue(result.text.contains("4 links"))
    let none = graph.path(from: "mg://panel/O", to: "mg://scene", search: AppGraphSearch(graph))
    XCTAssertTrue(none.text.hasPrefix("No path"))
  }

  func testReportHasKindsHubsGroupsAndBridges() {
    let graph = sceneGraph()
    let report = graph.report(diff: nil)
    XCTAssertTrue(report.contains("kinds: object 2"))
    XCTAssertTrue(report.contains("hubs:\n  mg://scene \"Untitled\" scene degree=4"))
    XCTAssertTrue(report.contains("scene \"Untitled\" · 2 objects"))
    XCTAssertTrue(report.contains("  scene (4):"))
    // The scene links the lights and the viewport's panel group.
    XCTAssertTrue(report.contains("bridges:\n  mg://scene \"Untitled\" links lights, panel:V"), report)
    XCTAssertEqual(graph.bridges().map { graph.nodes[$0.node].id }, ["mg://scene"])
  }

  func testOutputIsDeterministic() {
    let a = sceneGraph(), b = sceneGraph()
    XCTAssertEqual(a.query("sphere viewport", search: AppGraphSearch(a)).text, b.query("sphere viewport", search: AppGraphSearch(b)).text)
    XCTAssertEqual(a.report(diff: nil), b.report(diff: nil))
  }
}

final class AppGraphDiffTests: XCTestCase {
  func testDiffNamesAddedRemovedAndChangedKeysButNotVolatile() {
    let old = sceneGraph()
    var b = AppGraphBuilder()
    b.node("mg://object/A", kind: "object", label: "Red Sphere", group: "scene", attributes: [("shape", "sphere"), ("color", "#00FF00")])
    b.node("mg://object/C", kind: "object", label: "Cube 2", group: "scene")
    b.node("mg://viewport/V", kind: "viewport", label: "Viewport", group: "panel:V", attributes: [("gpuMs", "9.9")], volatile: ["gpuMs"])
    let new = AppGraphBuilder.merge([b], version: 2)
    let diff = AppGraphDiff(from: old, to: new)
    XCTAssertEqual(diff.added.map(\.id), ["mg://object/C"])
    XCTAssertEqual(diff.changed.map(\.id), ["mg://object/A"])
    XCTAssertEqual(diff.changed[0].keys, ["color"])
    XCTAssertTrue(diff.removed.map(\.id).contains("mg://light/L"))
    let line = diff.describe()
    XCTAssertTrue(line.contains("+Cube 2 (object)"))
    XCTAssertTrue(line.contains("~Red Sphere (color)"))
    XCTAssertTrue(line.contains("−Key Light (light)"))
  }

  func testElementsAreCountedOnly() {
    var a = AppGraphBuilder(), b = AppGraphBuilder()
    a.node("mg://element/w:e1", kind: "element", label: "OK", group: "w")
    b.node("mg://element/w:e2", kind: "element", label: "OK", group: "w")
    let diff = AppGraphDiff(from: AppGraphBuilder.merge([a], version: 1), to: AppGraphBuilder.merge([b], version: 2))
    XCTAssertEqual(diff.describe(), "elements: +1 −1 ~0")
    XCTAssertEqual(AppGraphDiff(from: .empty, to: .empty).describe(), "nothing changed")
  }
}

@MainActor final class AppGraphSessionTests: XCTestCase {
  func testUnchangedStampReusesTheContributionAndVersion() async {
    let provider = FakeProvider("scene") { b in b.node("mg://a", kind: "x", label: "A", group: "g") }
    let session = AppGraphSession(providers: [provider])
    let first = await session.current()
    let second = await session.current()
    XCTAssertEqual(first.version, 1)
    XCTAssertEqual(second.version, 1)
    XCTAssertEqual(session.contributions["scene"], 1)
    provider.revision += 1
    _ = await session.current()
    XCTAssertEqual(session.contributions["scene"], 2)
    // Read again, but nothing changed: the same version.
    XCTAssertEqual(session.graph.version, 1)
    provider.build = { b in b.node("mg://a", kind: "x", label: "A2", group: "g") }
    provider.revision += 1
    let third = await session.current()
    XCTAssertEqual(third.version, 2)
    XCTAssertEqual(third.node("mg://a")?.label, "A2")
  }

  func testBaselinesDiffAndSummary() async {
    let provider = FakeProvider("scene") { b in
      b.node("mg://a", kind: "object", label: "A", group: "scene")
      b.summary("scene: 1 object")
    }
    let session = AppGraphSession(providers: [provider])
    await session.record("chat:end")
    provider.build = { b in
      b.node("mg://a", kind: "object", label: "A", group: "scene")
      b.node("mg://b", kind: "object", label: "B", group: "scene")
      b.summary("scene: 2 objects")
    }
    provider.revision += 1
    let diff = await session.diff(since: "chat:end")
    XCTAssertEqual(diff?.added.map(\.id), ["mg://b"])
    let summary = await session.summary(since: "chat:end")
    XCTAssertTrue(summary.hasPrefix("scene: 2 objects\nsince your last turn: +B (object)"), summary)
    let none = await session.summary(since: "missing")
    XCTAssertFalse(none.contains("since"))
  }

  func testConcurrentCallersShareOneBuild() async {
    let provider = FakeProvider("scene") { b in b.node("mg://a", kind: "x", label: "A", group: "g") }
    let session = AppGraphSession(providers: [provider])
    async let a = session.current()
    async let b = session.current()
    let (x, y) = await (a, b)
    XCTAssertEqual(x.version, y.version)
    XCTAssertEqual(session.contributions["scene"], 1)
  }

  func testFiveThousandNodesBuildAndQueryQuickly() async {
    var b = AppGraphBuilder()
    for i in 0..<5_000 {
      b.node("mg://element/w:e\(i)", kind: "element", label: "Control \(i) button", group: "panel:\(i % 20)")
      if i > 0 { b.edge("mg://element/w:e\(i)", "mg://element/w:e\(i / 2)", "in") }
    }
    let start = Date()
    let graph = AppGraphBuilder.merge([b], version: 1)
    let search = AppGraphSearch(graph)
    let result = graph.query("control 4321", search: search)
    let elapsed = Date().timeIntervalSince(start)
    XCTAssertFalse(result.nodes.isEmpty)
    // Debug builds are several times slower than release; this only guards against blowups.
    XCTAssertLessThan(elapsed, 2.0)
  }
}
