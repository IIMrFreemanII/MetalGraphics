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

  /// A chat with no model runs Opus 5.5; the model and effort commands set and clear them.
  static var modelAndEffort: SmokeCheck {
    Check("chat model and effort") { s in
      try await s.command("chat.model", ["model": ""])
      var chat = try await s.command("chat.effort", ["effort": "default"])
      try expect(chat["runsModel"] == "claude-opus-5-5" && chat["effort"] == .null, "defaults: \(chat.compact)")
      chat = try await s.command("chat.effort", ["effort": "high"])
      try expect(chat["effort"] == "high", "chat.effort: \(chat.compact)")
      chat = try await s.command("chat.model", ["model": "claude-sonnet-5-5"])
      try expect(chat["runsModel"] == "claude-sonnet-5-5", "chat.model: \(chat.compact)")
      try await s.command("chat.model", ["model": ""])
      try await s.command("chat.effort", ["effort": "default"])
    }
  }

  @SuiteBuilder static var storybook: [SmokeCheck] {
    modelAndEffort
    Check("agent tools listed") { s in
      let listed = try await tools(s)
      let wanted = ["story_select", "story_inspect", "story_set_args", "canvas_capture", "golden_compare", "interactions_run",
                    "design_reference", "theme_tokens", "golden_update", "app_relaunch", "graph_query", "ui_inspect", "ui_act", "build", "run_tests", "perf", "app_logs", "board_capture", "code_definition", "code_references", "record_play"]
      let missing = wanted.filter { listed[$0] == nil }
      try expect(missing.isEmpty, "agent.tools lacks \(missing.joined(separator: ", "))")
      try expect(listed["golden_update"] == "files", "golden_update is \(listed["golden_update"] ?? "missing")")
      try expect(listed["ask_user"] == nil, "ask_user only means something inside a turn")
      let inspected = try await s.command("chat.inspect")
      try expect(inspected["pendingQuestion"] == .null, "no question is pending: \(inspected["pendingQuestion"].compact)")
    }

    Check("chat verify of a missing turn") { s in
      try await s(command("chat.verify", ["turn": 999]).fails(with: "invalid_arguments"))
    }

    Check("chat fold of a missing turn") { s in
      try await s(command("chat.fold", ["turn": 999, "folded": true]).fails(with: "invalid_arguments"))
    }

    Check("chat usage and summarize") { s in
      let chat = try await s.command("chat.new")
      let object = chat.object ?? [:]
      try expect(object.keys.contains("context") && object.keys.contains("continues"), "chat.inspect lacks context or continues: \(chat.compact.prefix(300))")
      try await s(command("chat.summarize").fails(with: "invalid_arguments"))
    }

    Check("saved prompts") { s in
      let saved = try await s.command("chat.savePrompt", ["text": "Smoke prompt"])
      let names = (saved["prompts"].array ?? []).compactMap { $0["name"].string }
      try expect(names.contains("Smoke prompt"), "chat.savePrompt did not save it: \(saved.compact.prefix(300))")
      let listed = try await s.command("chat.prompts")
      try expect((listed["prompts"].array ?? []).contains { $0["name"].string == "Smoke prompt" }, "chat.prompts lacks it: \(listed.compact.prefix(300))")
      let deleted = try await s.command("chat.deletePrompt", ["name": "Smoke prompt"])
      try expect(!(deleted["prompts"].array ?? []).contains { $0["name"].string == "Smoke prompt" }, "chat.deletePrompt left it")
      try await s(command("chat.deletePrompt", ["name": "No such prompt"]).fails(with: "invalid_arguments"))
    }

    Check("chat export") { s in
      let path = NSTemporaryDirectory() + "smoke-chat-\(UUID().uuidString).md"
      defer { try? FileManager.default.removeItem(atPath: path) }
      let result = try await s.command("chat.export", ["path": .string(path)])
      let written = result["path"].string ?? ""
      try expect(!written.isEmpty && FileManager.default.fileExists(atPath: written), "chat.export wrote no file: \(result.compact.prefix(300))")
      try await s(command("chat.export", ["path": "relative.md"]).fails(with: "invalid_arguments"))
    }

    Check("chat steering of missing entries") { s in
      let chat = try await s.command("chat.new")
      let object = chat.object ?? [:]
      try expect(object.keys.contains("queued") && object.keys.contains("parent"), "chat.inspect lacks queued or parent: \(chat.compact.prefix(300))")
      try await s(command("chat.unqueue", ["index": 5]).fails(with: "invalid_arguments"))
      try await s(command("chat.branch", ["turn": 999]).fails(with: "invalid_arguments"))
    }

    Check("agent read tool") { s in
      try await s.command("storybook.select", ["story": "Button/Styles"])
      let text = try await call(s, "story_inspect")
      try expect(text.contains("Button/Styles"), "story_inspect does not name the story: \(text.prefix(200))")
      _ = try await call(s, "theme_tokens")
    }

    Check("agent ui tools") { s in
      try await s.command("storybook.resetLayout")
      func call(_ tool: String, _ arguments: AutomationValue) async throws -> AutomationValue {
        try await s.command("agent.call", ["tool": .string(tool), "arguments": arguments])
      }
      let found = try await call("ui_inspect", ["label": "Slider", "type": "ListRow"])
      try expect(found["isError"].bool != true && (found.compact.contains("ListRow")), "ui_inspect: \(found.compact.prefix(300))")
      // Ids are short ("e12") within the window the result names once, and ui_act takes them back.
      let text = found["content"].array?.first?["text"].string ?? ""
      let id = text.range(of: #""id":"e[0-9]+""#, options: .regularExpression).map { String(text[$0].dropFirst(6).dropLast()) }
      try expect(id != nil, "ui_inspect ids are not short: \(text.prefix(300))")
      let clicked = try await call("ui_act", ["action": "click", "element": .string(id ?? "")])
      try expect(clicked["isError"].bool != true && clicked.compact.contains("changes"), "ui_act: \(clicked.compact.prefix(300))")
    }

    Scenario("storybook graph") {
      Run.graph.query(query: "Button stories").expect { $0.text.contains("mg://story/Button/") }
      Run.chat.events().expect { $0.recent != nil }
    }

    Scenario("no chat panel in the app") {
      Run.storybook.resetLayout().expect { $0.panels.doesNotContain("chat") }
      Expect(.gone("Message"))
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
    modelAndEffort
    Check("agent tools listed") { s in
      let listed = try await tools(s)
      let missing = ["scene_inspect", "add_objects", "render_view", "graph_query", "shader_edit", "ui_inspect", "ui_act", "perf", "app_logs"].filter { listed[$0] == nil }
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
