import Foundation
import MetalGraphicsAutomationProtocol
import MetalGraphicsSmoke

/// The Profiler app: its empty state, a synthetic capture selected frame and zone by command, a
/// save and reopen, Live and Paused, and the bottom tabs.
public enum ProfilerSmoke {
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

    Check("save and open") { s in
      _ = try await s.command("profiler.synthetic")
      let path = FileManager.default.temporaryDirectory.appendingPathComponent("profiler-smoke-\(UUID().uuidString).mgtrace").path
      defer { try? FileManager.default.removeItem(atPath: path) }
      _ = try await s.command("profiler.save", ["path": .string(path)])
      _ = try await s.command("profiler.detach")
      let opened = try await s.command("profiler.open", ["path": .string(path)])
      try expect(opened["frameCount"].number == 240, "reopened frames: \(opened.compact)")
    }

    Check("follow toggle") { s in
      _ = try await s.command("profiler.synthetic")
      try await s.act("click", label: "Paused")
      try await s.eventually("follow off", equals: false) { try await s.command("profiler.inspect")["follow"].bool ?? true }
      try await s.act("click", label: "Live")
      try await s.eventually("follow on", equals: true) { try await s.command("profiler.inspect")["follow"].bool ?? false }
    }

    Check("tabs") { s in
      _ = try await s.command("profiler.synthetic")
      try await s.act("click", label: "Stats")
      try await s.eventually("the Stats tab", equals: "stats") { try await s.command("profiler.inspect")["tab"].string ?? "" }
    }
  }
}
