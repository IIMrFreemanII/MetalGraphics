import Foundation
import MetalGraphicsAutomationProtocol
import MetalGraphicsSmoke

/// The Profiler app: its empty state, a synthetic capture selected frame and zone by command, a
/// save and reopen, the header and its details, and the bottom tabs.
public enum ProfilerSmoke {
  /// The bounds of the widget labelled `label` (not a text of the same name): x, y, width, height.
  static func bounds(of label: String, in s: SmokeSession) async throws -> (x: Double, y: Double, w: Double, h: Double) {
    let found = try await s.elements(label: label).first { $0["type"].string != "Text" && $0["bounds"] != .null }
    guard let b = found?["bounds"], let x = b["x"].number, let y = b["y"].number, let w = b["width"].number, let h = b["height"].number else {
      throw SmokeFailure("no widget labelled \(label)")
    }
    return (x, y, w, h)
  }

  public static let suite = SmokeSuite(
    "Profiler", width: 1240, height: 840, stateCommands: ["profiler.inspect"],
    isolation: .fresh  // the session is the app's: every check starts from an empty one
  ) { _ in
    Check("empty state") { s in
      try await s(Wait(.shown("Open Capture…")))
      let state = try await s.command("profiler.inspect")
      try expect(state["frameCount"].number == 0, "frames: \(state.compact)")
      let buttons = try await s.elements(label: "Open Capture…")
      try expect(!buttons.isEmpty, "the Open Capture… button is shown")
    }

    Check("synthetic capture") { s in
      let loaded = try await s.command("profiler.synthetic")
      try expect(loaded["frameCount"].number == 240, "synthetic frames: \(loaded.compact)")
      let selected = try await s.command("profiler.selectFrames", ["frame": 120])
      try expect(selected["selectedFrame"].number == 120, "selected frame: \(selected.compact)")
      let zones = try await s.command("profiler.zones")["zones"].array ?? []
      try expect(zones.contains { $0["name"].string == "layout" }, "zones: \(zones.count) without layout")
      let zone = try await s.command("profiler.selectZone", ["name": "layout"])
      try expect(zone["selectedZone"]["name"].string == "layout", "selected zone: \(zone.compact)")
      let shown = try await s.elements(label: "layout")
      try expect(!shown.isEmpty, "the inspector shows layout")
    }

    Check("frame strip by pointer") { s in
      _ = try await s.command("profiler.synthetic")
      _ = try await s.command("profiler.selectFrames", ["frame": 0])
      let strip = try await bounds(of: "Frames", in: s)
      // The bars start 40 points in, 7 apart: the fourth bar.
      _ = try await s.act("click", ["point": [.number(strip.x + 40 + 3 * 7 + 3), .number(strip.y + strip.h - 6)]])
      try await s.eventually("the fourth frame is picked", equals: 3) { Int(try await s.command("profiler.inspect")["selectedFrame"].number ?? -1) }
    }

    Check("target menu by label") { s in
      _ = try await s.command("profiler.synthetic")
      try await s.act("click", label: "Target")
      try await s.eventually("the Target menu", equals: true) { try await s.shows("Open Baseline…") }
      try await s.act("key", ["key": "escape"])
    }

    Check("timeline zone by pointer") { s in
      _ = try await s.command("profiler.synthetic")
      _ = try await s.command("profiler.selectFrames", ["frame": 120])
      let track = try await bounds(of: "Window Editor", in: s)
      // The frame is fitted with 10 % to spare each side; its first zone, update, starts there.
      _ = try await s.act("click", ["point": [.number(track.x + track.w * 0.15), .number(track.y + 9)]])
      try await s.eventually("update is selected", equals: "update") {
        try await s.command("profiler.inspect")["selectedZone"]["name"].string ?? ""
      }
      try await s.eventually("the inspector shows its duration", equals: true) { try await s.shows("Duration") }
    }

    Check("CPU by phase") { s in
      _ = try await s.command("profiler.synthetic")
      let phases = try await s.command("profiler.phases")
      try expect((phases["running"].number ?? 0) > 0, "running samples: \(phases.compact)")
      _ = try await s.command("profiler.tab", ["tab": "stats"])
      try await s.act("click", label: "Phases")
      try await s.eventually("the Phases view", equals: "phases") { try await s.command("profiler.inspect")["statsView"].string ?? "" }
      try await s.eventually("its table", equals: true) { try await s.shows("ms / frame") }
    }

    Check("save and open") { s in
      _ = try await s.command("profiler.synthetic")
      let path = FileManager.default.temporaryDirectory.appendingPathComponent("profiler-smoke-\(UUID().uuidString).mgtrace").path
      defer { try? FileManager.default.removeItem(atPath: path) }
      _ = try await s.command("profiler.save", ["path": .string(path)])
      _ = try await s.command("profiler.detach")
      let opened = try await s.command("profiler.open", ["path": .string(path)])
      try expect(opened["frameCount"].number == 240, "reopened frames: \(opened.compact)")
    }

    Check("panel sizes") { s in
      let resized = try await s.command("profiler.panels", ["details": 0.55, "inspector": 0.3])
      try expect(abs((resized["panels"]["details"].number ?? 0) - 0.55) < 0.001, "details: \(resized.compact)")
      try expect(abs((resized["panels"]["inspector"].number ?? 0) - 0.3) < 0.001, "inspector: \(resized.compact)")
      let reset = try await s.command("profiler.resetLayout")
      try expect(abs((reset["panels"]["details"].number ?? 0) - 0.4) < 0.001, "reset: \(reset.compact)")
    }

    Check("move tabs") { s in
      let beside = try await s.command("profiler.moveTab", ["tab": "stats", "to": "flame", "zone": "right"])
      try expect(beside["tabGroups"].array?.count == 2, "stats beside the flame graph: \(beside.compact)")
      try expect(beside["tab"].string == "stats", "the moved tab is in front: \(beside.compact)")
      let window = try await s.command("profiler.moveTab", ["tab": "compare", "window": true])
      try expect(window["tabGroups"].array?.contains { $0["host"].string != "main" } == true, "compare in a window: \(window.compact)")
      let reset = try await s.command("profiler.resetLayout")
      try expect(reset["tabGroups"].array?.count == 1, "one group again: \(reset.compact)")
    }

    Check("header") { s in
      let empty = try await s.command("profiler.inspect")
      try expect(empty["header"]["live"] == .null, "no numbers without frames: \(empty.compact)")
      _ = try await s.command("profiler.synthetic")
      let loaded = try await s.command("profiler.inspect")
      try expect(loaded["header"]["summaryOf"].string == "capture", "a capture's summary: \(loaded.compact)")
      try expect(loaded["header"]["followEnabled"].bool == false, "Follow waits for a recording: \(loaded.compact)")
      try await s.act("click", label: "Status")
      try await s.eventually("details open", equals: true) { try await s.command("profiler.statusDetails")["open"].bool ?? false }
      try await s.eventually("the details list the frame times", equals: true) { try await s.shows("Frame time · whole capture") }
      _ = try await s.command("profiler.statusDetails", ["open": false])
      _ = try await s.command("profiler.follow", ["on": false])
      try await s.eventually("follow off", equals: false) { try await s.command("profiler.inspect")["follow"].bool ?? true }
      _ = try await s.command("profiler.follow", ["on": true])
    }

    Check("tabs") { s in
      _ = try await s.command("profiler.synthetic")
      try await s.act("click", label: "Stats")
      try await s.eventually("the Stats tab", equals: "stats") { try await s.command("profiler.inspect")["tab"].string ?? "" }
    }

    Check("dock tabs") { s in
      _ = try await s.command("profiler.synthetic")
      try await s.act("click", label: "Stats")
      try await s.eventually("Stats lists layout", equals: true) { try await s.shows("layout") }
      try await s.act("click", label: "Redraws")
      try await s.eventually("the Redraws tab", equals: "redraws") { try await s.command("profiler.inspect")["tab"].string ?? "" }
      try await s.eventually("Redraws lists Toolbar", equals: true) { try await s.shows("Toolbar") }
      try await s.act("click", label: "Compare")
      try await s.eventually("Compare offers a baseline", equals: true) { try await s.shows("Open Baseline…") }
      try await s.act("click", label: "Flame graph")
      try await s.eventually("the flame graph", equals: true) { try await s.shows("Source") }
    }

    Check("compare") { s in
      _ = try await s.command("profiler.synthetic")
      _ = try await s.command("profiler.synthetic", ["baseline": true, "seed": 2])
      let compare = try await s.command("profiler.compare")
      try expect((compare["rows"].array ?? []).count > 0, "compare rows: \(compare.compact)")
      try expect(compare["a"].string == "Synthetic baseline", "A is the baseline: \(compare.compact)")
    }

    Check("agent tools") { s in
      _ = try await s.command("profiler.synthetic")
      let tools = try await s.command("agent.tools")["tools"].array ?? []
      try expect(tools.contains { $0["name"].string == "profile_summary" }, "tools: \(tools.count) without profile_summary")
      let called = try await s.command("agent.call", ["tool": "profile_summary", "arguments": [:]])
      let text = (called["content"].array ?? []).compactMap { $0["text"].string }.joined()
      try expect(text.contains("\"frames\":240") || text.contains("\"frames\" : 240"), "summary: \(text.prefix(200))")
    }
  }
}
