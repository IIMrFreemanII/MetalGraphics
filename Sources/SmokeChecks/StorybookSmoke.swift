import Foundation
import MetalGraphicsAutomationProtocol
import MetalGraphicsSmoke

/// The Storybook's checks, shared by both Storybooks: they register the same `storybook.*`
/// commands, labels and menu.
public enum StorybookSmoke {
  public static let suite = SmokeSuite(
    "Storybook", width: 1360, height: 810, scenarios: SmokePaths.scenarios("Storybook"), stateCommands: ["storybook.inspect"],
    isolation: .fresh  // the action log, replay count and open sidebar groups are session-only
  ) { _ in
    checks
    AgentSmoke.storybook
  }

  static let everyPanel: AutomationValue = ["canvas", "controls", "actions", "source", "inspector", "interactions"]

  @SuiteBuilder static var checks: [SmokeCheck] {
    Scenario("stories open by label") {
      // Each opened and closed again, so the next stays in view below the groups above it.
      for story in ["Button", "Toggle", "TextField"] {
        Click(story)
        Click(story)
      }
    }

    Check("Next Story shortcut") { s in
      let items = (try await s.native("menus")["items"].array ?? []).filter { $0["path"] == ["Story", "Next Story"] }
      guard let item = items.first, let key = item["key"].string, !key.isEmpty else { throw SmokeFailure("no Story > Next Story shortcut") }
      let result = try await s.act("key", ["key": .string(key), "modifiers": item["modifiers"]])
      try expect(result["menu"] == ["Story", "Next Story"], "its shortcut ran \(result["menu"].compact)")
    }

    Scenario("capture") { Capture("story") }

    Check("story commands") { s in
      let stories = try await s.command("storybook.inspect")["stories"].array ?? []
      let target = stories[stories.count / 2]
      try await s(command("storybook.select", ["story": target]).expect { $0.story.id == target })
      try await s(Run.storybook.setMode(mode: "docs").expect { $0.mode == "docs" })
      try await s(Run.storybook.setMode(mode: "canvas"))
      try await s(Run.storybook.setAppearance(appearance: "both").expect { $0.appearance == "both" })
      try await s(Run.storybook.zoom(to: "in").expect { $0.zoom.isGreaterThan(1) })
      try await s(Run.storybook.zoom(to: "actual").expect { $0.zoom == 1 })
      let first = try await s.command("storybook.next")["story"]["id"]
      try await s(Run.storybook.previous().expect { $0.story.id != first })
    }

    Scenario("chat transcript jumps to latest") {
      // Its button, by label, in either Storybook: shown while scrolled up, gone once pinned.
      Run.storybook.setAppearance(appearance: "light")
      Run.storybook.select(story: "ChatTranscript/Scrolled up")
      Click("Jump to latest").allowsUnsettled()
    }

    Scenario("charts") {
      // A chart by its title and its legend by series name, then the chart commands.
      Run.storybook.setAppearance(appearance: "light")  // one copy of the story, not two
      Run.storybook.select(story: "LineChart/Interactive")
      Hover("Line chart").allowsUnsettled()  // the crosshair eases in
      Wait(Run.chart.inspect(chart: "Line chart")) { $0.hover != nil }
      Run.chart.hover(chart: "Line chart", series: 0, point: 10).expect {
        $0.hover != nil
        $0.tooltip != nil
      }
      Click("Series B")
      Wait(Run.chart.inspect(chart: "Line chart")) { $0.hidden == ["Series B"] }
      Run.chart.toggleSeries(chart: "Line chart", name: "Series B").expect { $0.hidden == [] }
      Run.chart.setZoom(chart: "Line chart", from: 100, to: 200).expect {
        $0.zoomed != nil
        $0.zoomed != false
      }
      Run.chart.resetZoom(chart: "Line chart")
    }

    Check("animation replay") { s in
      // An Animation story replays by command and by its Replay button, then settles to idle.
      try await s.command("storybook.setAppearance", ["appearance": "light"])
      try await s.command("storybook.select", ["story": "Curves/Spring"])
      let before = try await s.command("storybook.inspect")["replays"].number ?? 0
      try expect(try await s.command("storybook.replay")["replays"].number == before + 1, "storybook.replay counts")
      try await s.act("click", label: "Replay")
      try await s.eventually("the Replay button", equals: before + 2) { try await s.command("storybook.inspect")["replays"].number ?? 0 }
      try await s.eventually("the spring settles to idle", timeout: 4, equals: true) { try await s.perf(duration: 0.3)["idle"].bool == true }
      try await s.command("storybook.select", ["story": "Colors/Roles"])
      try await s(Run.storybook.replay().fails(with: "not_replayable"))
    }

    Scenario("panels close and come back") {
      // The Canvas has no close control; a closed panel comes back from Story > Panels and by command.
      Run.storybook.inspect().expect { $0.panels == everyPanel }
      Expect(.gone("Close Canvas"))
      Click("Close Controls")
      Wait(Run.storybook.inspect()) { $0.panels.doesNotContain("controls") }
      Menu("Story › Panels › Controls")
      Wait(Run.storybook.inspect()) { $0.panels.contains("controls") }
      Click("Close Source")
      Wait(Run.storybook.inspect()) { $0.panels.doesNotContain("source") }
      Run.storybook.showPanel(panel: "source").expect { $0.panels.contains("source") }
      Click("Close Actions")
      Wait(Run.storybook.inspect()) { $0.panels.doesNotContain("actions") }
      Run.storybook.resetLayout().expect { $0.panels == everyPanel }
    }
  }
}

/// The immediate-mode Storybook: the Storybook's checks, plus its play functions.
public enum ImmediateStorybookSmoke {
  public static let suite = SmokeSuite(
    "ImmediateStorybook", width: 1360, height: 810, scenarios: SmokePaths.scenarios("ImmediateStorybook"), stateCommands: ["storybook.inspect"],
    isolation: .fresh
  ) { _ in
    StorybookSmoke.checks
    Scenario("play function passes") {
      Run.storybook.select(story: "Toggle/On")
      Run.storybook.play().expect {
        $0.passed == true
        $0.results == ["pass", "pass", "pass"]
      }
    }
  }
}
