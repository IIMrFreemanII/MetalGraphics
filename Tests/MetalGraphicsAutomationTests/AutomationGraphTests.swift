import AppGraph
import AppKit
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import MetalGraphicsAutomation
import XCTest

/// A dock of two panels, one with a button and a field, in a headless app.
private func makeSpace() -> DockSpace {
  let kinds = [
    DockPanelKind("tools", title: "Tools") { _ in
      VStack(spacing: 8) {
        Button("Bake lighting") {}
        TextField("Name", text: "", prompt: "Object name")
      }.padding(8)
    },
    DockPanelKind("notes", title: "Notes") { _ in Text("Nothing yet").padding(8) },
  ]
  return DockSpace(name: "graph-test", kinds: kinds, persists: false) {
    var layout = DockLayout()
    layout.addPanel(kind: "tools", title: "Tools", id: "tools")
    layout.addPanel(kind: "notes", title: "Notes", id: "notes")
    layout.hosts = [DockHost(id: "main", root: .row([.group(["tools"]), .group(["notes"])]))]
    return layout
  }
}

/// The generic providers: windows with their elements and frame stats, and the dock, read from
/// a headless app the way a live one is read.
@MainActor final class AutomationGraphTests: XCTestCase {
  override func tearDown() async throws {
    AutomationHost.stopServing()
    AutomationFrameStats.isRecording = ProcessInfo.processInfo.environment["METALGRAPHICS_AUTOMATION_MODE"] != nil
  }

  private func serve() -> (HeadlessApp, AppGraphSession) {
    AutomationFrameStats.isRecording = true
    let space = makeSpace()
    let scene = RetainedScene("Workspace", id: "workspace", defaultSize: CGSize(width: 520, height: 320)) { _ in
      DockArea(space, host: "main")
    }
    let app = HeadlessApp(scenes: [scene], pixelsPerPoint: 1)
    app.manageDocking(space)
    app.launch()
    app.settle(maxFrames: 120)
    let session = AppGraphSession(providers: [WindowsGraphProvider(), DockGraphProvider(spaces: [space])])
    AutomationHost.serve(HeadlessAutomation(app: app), commands: AppGraphCommands.commands({ session }))
    return (app, session)
  }

  func testWindowsPanelsAndElementsAreLinked() async throws {
    let (app, session) = serve()
    let window = try XCTUnwrap(app.windows.first)
    let graph = await session.current()
    let windowID = "mg://window/" + window.scene.id.uuidString
    XCTAssertEqual(graph.node(windowID)?.kind, "window")
    XCTAssertEqual(graph.node("mg://panel/tools")?.label, "Tools")
    XCTAssertEqual(graph.node("mg://panel/tools")?.attribute("type"), "tools")
    let search = AppGraphSearch(graph)
    let bake = try XCTUnwrap(search.seeds("bake lighting", in: graph, kinds: ["element"]).first).node
    XCTAssertEqual(graph.nodes[bake].attribute("actions"), "click")
    // The button is in the Tools panel, which is in the dock host shown in the window.
    let path = graph.path(from: graph.nodes[bake].id, to: windowID, search: search)
    XCTAssertTrue(path.text.contains("--in--> mg://panel/tools"), path.text)
    XCTAssertTrue(graph.explain("mg://dockhost/main", search: search).text.contains("--shown_in--> " + windowID))
    let field = try XCTUnwrap(search.seeds("object name", in: graph, kinds: ["element"]).first).node
    XCTAssertEqual(graph.nodes[field].attribute("actions"), "click,type")
    XCTAssertTrue(graph.summaryLines.contains { $0.hasPrefix("panels shown: Tools, Notes") }, "\(graph.summaryLines)")

    // The same element ids as inspect, so a graph result can be acted on.
    let inspected = await AutomationHost.handle(["op": "inspect", "label": "Bake lighting"])
    let ids = (inspected["elements"].array ?? []).compactMap { $0["id"].string }
    XCTAssertTrue(ids.contains(String(graph.nodes[bake].id.dropFirst("mg://element/".count))), "\(ids) vs \(graph.nodes[bake].id)")
  }

  func testAnIdleWindowIsNotWalkedAgainAndPerfStillGetsItsFrames() async throws {
    let (app, session) = serve()
    _ = await session.current()
    let first = await session.current()
    // Volatile frame counts change the content, but the elements are the ones read before.
    XCTAssertEqual(first.kindCounts().first { $0.kind == "element" }?.count, session.graph.kindCounts().first { $0.kind == "element" }?.count)
    app.windows.first?.click(at: float2(60, 30))
    app.settle(maxFrames: 30)
    let perf = await AutomationHost.handle(["op": "perf"])
    let frames = perf["windows"].array?.first?["frames"].number ?? 0
    XCTAssertGreaterThan(frames, 0, "Graph reads take their own copy of the frame counts, not perf's: \(perf)")
    let graph = await session.current()
    let stats = try XCTUnwrap(graph.nodes.first { $0.kind == "perf" })
    XCTAssertNotNil(stats.attribute("frames"), "\(stats.attributes)")
    XCTAssertTrue(stats.volatileKeys.contains("frames"))
  }

  func testCommandsAnswerThroughTheHost() async throws {
    _ = serve()
    let query = await AutomationHost.handle(["op": "command", "name": "graph.query", "arguments": ["query": "bake", "depth": 1]])
    XCTAssertTrue(query["text"].string?.contains("\"Bake lighting\" element") == true, "\(query)")
    let inspect = await AutomationHost.handle(["op": "command", "name": "graph.inspect"])
    XCTAssertEqual(inspect["providers"], ["windows", "dock"])
    XCTAssertGreaterThan(inspect["kinds"]["element"].number ?? 0, 1)
    let missing = await AutomationHost.handle(["op": "command", "name": "graph.explain", "arguments": ["id": "zebra"]])
    XCTAssertTrue(missing["text"].string?.hasPrefix("No node") == true)
  }
}
