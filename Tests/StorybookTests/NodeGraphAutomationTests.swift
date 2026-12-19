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
    XCTAssertEqual(r["nodes"].array?.count, 9)
    XCTAssertEqual(r["links"].array?.count, 11)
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
    XCTAssertEqual(r["nodes"].array?.count, 8)
    XCTAssertFalse(links(r).contains { $0.hasSuffix(">save0") }, "its links went with it")
  }

  func testGroupCommandsMoveResizeMakeAndDeleteGroups() async throws {
    _ = try await run("storybook.select", ["story": "NodeGraph/Workflow"])
    var r = try await run("graph.inspect")
    let output = try XCTUnwrap(r["groups"].array?.first)
    XCTAssertEqual(output["title"], "Output")
    XCTAssertEqual(output["members"], ["decode", "save", "upscale"])

    r = try await run("graph.select", ["group": "output"])
    XCTAssertEqual(r["selection"]["group"], "output")
    let start = output["position"].array?.compactMap(\.number) ?? []
    r = try await run("graph.moveGroup", ["group": "output", "to": .array([.number(start[0] + 40), .number(start[1] + 20)])])
    let decode = r["nodes"].array?.first { $0["id"] == "decode" }
    XCTAssertEqual(decode?["position"], [900, 60], "its cards moved with it")
    r = try await run("graph.resizeGroup", ["group": "output", "size": [600, 400]])
    XCTAssertEqual(r["groups"].array?.first?["size"], [600, 400])

    r = try await run("graph.group", ["nodes": ["positive", "negative"]])
    XCTAssertEqual(r["groups"].array?.count, 2)
    XCTAssertEqual(r["groups"].array?.last?["members"], ["positive", "negative"])

    _ = try await run("graph.select", ["group": "output"])
    r = try await run("graph.delete")
    XCTAssertEqual(r["groups"].array?.count, 1)
    XCTAssertEqual(r["nodes"].array?.count, 9, "a group's cards stay")
  }

  func testCollapseRerouteRunStatesAndTheMinimap() async throws {
    _ = try await run("storybook.select", ["story": "NodeGraph/Workflow"])
    var r = try await run("graph.inspect")
    func node(_ id: String) -> AutomationValue { r["nodes"].array?.first { $0["id"].string == id } ?? .null }
    XCTAssertEqual(node("negative")["collapsed"], true)
    XCTAssertEqual(node("sampler")["state"], ["kind": "running", "step": 12, "total": 20])
    XCTAssertEqual(node("upscale")["state"]["kind"], "failed")
    XCTAssertEqual(node("save")["preview"]["placement"], "inside")
    XCTAssertEqual(node("save")["preview"]["image"], true)
    XCTAssertEqual(node("reroute1")["kind"], "reroute")
    XCTAssertEqual(r["minimap"]["shown"], true)

    r = try await run("graph.collapse", ["nodes": ["negative"]])
    XCTAssertEqual(node("negative")["collapsed"], false, "toggled open")
    r = try await run("graph.collapse", ["nodes": ["negative", "positive", "reroute1"], "collapsed": true])
    XCTAssertEqual(node("negative")["collapsed"], true)
    XCTAssertEqual(node("positive")["collapsed"], true)
    XCTAssertEqual(node("reroute1")["collapsed"], false, "a Reroute does not collapse")
    XCTAssertTrue(self.model.actions.contains { $0.name == "edit" && $0.value.hasPrefix("collapse") })

    r = try await run("graph.reroute", ["to": "save", "input": 0, "at": [1100, 300]])
    XCTAssertEqual(r["nodes"].array?.count, 10)
    XCTAssertTrue(links(r).contains("decode0>reroute20"))
    XCTAssertTrue(links(r).contains("reroute20>save0"))
    XCTAssertEqual(node("reroute2")["position"], [1078, 289])

    r = try await run("graph.viewport", ["center": [500, 200], "zoom": 1])
    let size = try XCTUnwrap(r["size"].array?.compactMap(\.number))
    XCTAssertEqual(r["viewport"]["zoom"], 1)
    XCTAssertEqual(r["viewport"]["offset"], [.number(size[0] / 2 - 500), .number(size[1] / 2 - 200)])

    _ = try await run("storybook.select", ["story": "NodeGraph/No minimap"])
    r = try await run("graph.inspect")
    XCTAssertEqual(r["minimap"]["shown"], false)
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
    await expect("group_not_found", "graph.moveGroup", ["group": "nope", "to": [0, 0]])
    await expect("socket_not_found", "graph.connect", ["from": "ckpt", "output": 0, "to": "save", "input": 0])
    await expect("nothing_selected", "graph.delete", .null)
    await expect("invalid_argument", "graph.move", .null)
    await expect("invalid_argument", "graph.reroute", .null)
    await expect("socket_not_found", "graph.reroute", ["to": "save", "input": 3])
    await expect("nothing_selected", "graph.collapse", .null)
  }

  func testTheGraphsCardsAndSocketsAreFoundByLabel() async throws {
    _ = try await run("storybook.select", ["story": "NodeGraph/Workflow"])
    let graph = try XCTUnwrap(self.window.all(NodeGraph.self).first { $0.mounted })
    let items = graph.automationItems()
    XCTAssertTrue(items.contains { $0.type == "GraphNode" && $0.label == "KSampler" && $0.selected == true })
    XCTAssertTrue(items.contains { $0.type == "GraphSocket" && $0.label == "KSampler.positive" })
  }
}
