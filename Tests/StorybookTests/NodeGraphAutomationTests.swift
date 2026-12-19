import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Storybook
import XCTest

/// The `graph.*` commands over the Storybook's NodeGraph story: each goes through the graph's own
/// paths, so its edit reaches the story's `onEdit` (logged as an `edit` action) as a drag would.
final class NodeGraphAutomationTests: StorybookTestCase {
  private func run(_ name: String, _ arguments: AutomationValue = .null) async throws -> AutomationValue {
    let command = try XCTUnwrap(StorybookAutomation.commands[name], name)
    let result = try await command(arguments)
    XCTAssertNotNil(self.app.settle())
    return result
  }

  private func links(_ r: AutomationValue) -> [String] {
    (r["links"].array ?? []).map { "\($0["from"].string ?? "")\(Int($0["output"].number ?? -1))>\($0["to"].string ?? "")\(Int($0["input"].number ?? -1))" }
  }

  func testGraphCommandsInspectSelectAndEditTheWorkflow() async throws {
    _ = try await run("storybook.select", ["story": "NodeGraph/Workflow"])
    let list = try await run("graph.list")
    XCTAssertTrue((list["graphs"].array ?? []).contains("Workflow"))

    var r = try await run("graph.inspect", ["graph": "Workflow"])
    XCTAssertEqual(r["nodes"].array?.count, 8)
    XCTAssertEqual(r["links"].array?.count, 10)
    XCTAssertEqual(r["selection"]["nodes"], ["sampler"])
    XCTAssertEqual(r["viewport"]["zoom"].number ?? 0, 0.7, accuracy: 0.001)
    XCTAssertEqual(r["wireStyle"], "curved")
    XCTAssertEqual(r["detail"], "full")

    r = try await run("graph.select", ["nodes": ["decode", "save"]])
    XCTAssertEqual(r["selection"]["nodes"], ["decode", "save"])
    XCTAssertEqual(self.model.args["selected"], .text("decode, save"), "written back through the binding")

    r = try await run("graph.viewport", ["zoom": 1.2])
    XCTAssertEqual(r["viewport"]["zoom"].number ?? 0, 1.2, accuracy: 0.001)
    XCTAssertEqual(self.model.args["zoom"], .number(1.2))
    r = try await run("graph.viewport", ["zoom": 0.4])
    XCTAssertEqual(r["detail"], "title", "zoomed out, each card is its title")
    r = try await run("graph.viewport", ["fit": true])
    XCTAssertLessThan(r["viewport"]["zoom"].number ?? 9, 1.2, "the whole workflow fits")

    // An edit is applied by the story's document and comes back as the graph's nodes and links.
    r = try await run("graph.disconnect", ["to": "save", "input": 0])
    XCTAssertFalse(links(r).contains("decode0>save0"))
    XCTAssertTrue(self.model.actions.contains { $0.name == "edit" && $0.value.hasPrefix("disconnect") })
    r = try await run("graph.connect", ["from": "decode", "output": 0, "to": "save", "input": 0])
    XCTAssertTrue(links(r).contains("decode0>save0"))

    r = try await run("graph.move", ["nodes": ["save": [1200, 100]]])
    let save = r["nodes"].array?.first { $0["id"] == "save" }
    XCTAssertEqual(save?["position"], [1200, 100])

    r = try await run("graph.delete", ["nodes": ["save"]])
    XCTAssertEqual(r["nodes"].array?.count, 7)
    XCTAssertFalse(links(r).contains { $0.hasSuffix(">save0") }, "its links went with it")
  }

  func testGraphCommandErrors() async throws {
    _ = try await run("storybook.select", ["story": "NodeGraph/Nothing selected"])
    func expect(_ code: String, _ name: String, _ arguments: AutomationValue) async {
      do {
        _ = try await run(name, arguments)
        XCTFail("expected \(code) from \(name)")
      } catch let error as AutomationError {
        XCTAssertEqual(error.code, code, name)
      } catch {
        XCTFail("\(error)")
      }
    }
    await expect("graph_not_found", "graph.inspect", ["graph": "No such graph"])
    await expect("node_not_found", "graph.select", ["nodes": ["nope"]])
    await expect("socket_not_found", "graph.connect", ["from": "ckpt", "output": 0, "to": "save", "input": 0])
    await expect("nothing_selected", "graph.delete", .null)
    await expect("invalid_argument", "graph.move", .null)
  }

  func testTheGraphsCardsAndSocketsAreFoundByLabel() async throws {
    _ = try await run("storybook.select", ["story": "NodeGraph/Workflow"])
    let graph = try XCTUnwrap(self.window.all(NodeGraph.self).first { $0.mounted })
    let items = graph.automationItems()
    XCTAssertTrue(items.contains { $0.type == "GraphNode" && $0.label == "KSampler" && $0.selected == true })
    XCTAssertTrue(items.contains { $0.type == "GraphSocket" && $0.label == "KSampler.positive" })
  }
}
