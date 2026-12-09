import Foundation
import MetalGraphicsAutomationProtocol
import MetalGraphicsSmoke

/// The chat agent's automation in the apps that adopt it (`MetalGraphicsAgent`): its tools, a
/// read-only tool call, inline actions, the graph and the chat panel.
enum AgentSmoke {
  /// `agent.tools` as name → effect.
  static func tools(_ s: SmokeSession) async throws -> [String: String] {
    var listed: [String: String] = [:]
    for tool in try await s.command("agent.tools")["tools"].array ?? [] {
      if let name = tool["name"].string { listed[name] = tool["effect"].string ?? "" }
    }
    return listed
  }

  /// A read-only tool's text, failing on a tool error.
  static func call(_ s: SmokeSession, _ tool: String) async throws -> String {
    let result = try await s.command("agent.call", ["tool": .string(tool)])
    try expect(result["isError"].bool != true, "\(tool): \(result.compact.prefix(300))")
    return (result["content"].array ?? []).compactMap { $0["text"].string }.joined(separator: " ")
  }

  static func actionTitles(_ s: SmokeSession, uri: String) async throws -> [String] {
    (try await s.command("agent.actions", ["uris": [.string(uri)]])["actions"].array ?? []).compactMap { $0["title"].string }
  }

  @SuiteBuilder static var storybook: [SmokeCheck] {
    Check("agent tools listed") { s in
      let listed = try await tools(s)
      let wanted = ["story_select", "story_inspect", "story_set_args", "canvas_capture", "golden_compare", "interactions_run",
                    "design_reference", "theme_tokens", "golden_update", "app_relaunch", "graph_query"]
      let missing = wanted.filter { listed[$0] == nil }
      try expect(missing.isEmpty, "agent.tools lacks \(missing.joined(separator: ", "))")
      try expect(listed["golden_update"] == "files", "golden_update is \(listed["golden_update"] ?? "missing")")
    }

    Check("agent read tool") { s in
      try await s.command("storybook.select", ["story": "Button/Styles"])
      let text = try await call(s, "story_inspect")
      try expect(text.contains("Button/Styles"), "story_inspect does not name the story: \(text.prefix(200))")
      _ = try await call(s, "theme_tokens")
    }

    Scenario("storybook graph") {
      Run.graph.query(query: "Button stories").expect { $0.text.contains("mg://story/Button/") }
      Run.chat.events().expect { $0.recent != nil }
    }

    Scenario("chat panel by menu and label") {
      Run.storybook.resetLayout().expect { $0.panels.doesNotContain("chat") }
      Menu("Story › Panels › Claude")
      Wait(Run.storybook.inspect()) { $0.panels.contains("chat") }
      Expect(.shown("Message"))
      Run.storybook.resetLayout()
      Run.storybook.showChat().expect { $0.panels.contains("chat") }
    }

    Check("inline actions and outline") { s in
      try await s.command("storybook.select", ["story": "Button/Styles"])
      let uri = "mg://canvas/Button/Styles/root"
      let titles = try await actionTitles(s, uri: uri)
      try expect(titles.contains("Why is this misaligned?") && titles.contains("Edit in place"), "canvas actions: \(titles)")
      try await s(Run.storybook.highlight(uri: .string(uri)).expect { $0.highlight == .string(uri) })
      try await s(Run.storybook.highlight(uri: "").expect { $0.highlight == nil })
    }
  }

  @SuiteBuilder static var renderer: [SmokeCheck] {
    Check("agent tools listed") { s in
      let listed = try await tools(s)
      let missing = ["scene_inspect", "add_objects", "render_view", "graph_query", "shader_edit"].filter { listed[$0] == nil }
      try expect(missing.isEmpty, "agent.tools lacks \(missing.joined(separator: ", "))")
      try expect(listed["add_objects"] == "document", "add_objects is \(listed["add_objects"] ?? "missing")")
      try expect(listed["update_plan"] == nil, "a chat's own tools are not offered to automation")
    }

    Check("agent read tool") { s in
      let text = try await call(s, "scene_inspect")
      try expect(text.contains("objects"), "scene_inspect: \(text.prefix(200))")
    }

    Check("agent actions") { s in
      let titles = try await actionTitles(s, uri: "mg://object/00000000-0000-0000-0000-000000000001")
      try expect(titles == ["Explain this", "Improve the look", "Light this"], "object actions: \(titles)")
      try await s(Run.chat.events().expect { $0.recent != nil })
    }
  }
}
