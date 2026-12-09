import Foundation
import MetalGraphicsAutomationProtocol
import MetalGraphicsSmoke

/// The Demo's pages, windows, its immediate-mode window and region, and the Frame Stats page.
public enum DemoSmoke {
  public static let suite = SmokeSuite("Demo", width: 1360, height: 810, scenarios: SmokePaths.scenarios("Demo"), stateCommands: ["demo.inspect"]) { _ in
    Scenario("sidebar pages open by label") {
      // The Animation page keeps animating: its click does not settle.
      for page in ["Layout", "Text", "Animation"] { Click(page).allowsUnsettled() }
    }

    Check("⇧⌘K opens a window") { s in
      try await s(Press("⇧⌘K").ran("File › Open Shared State Window"))
      try await s.eventually("⇧⌘K opened no Shared State window", equals: true) {
        try await s.windows().contains { $0["scene"] == "shared" }
      }
    }

    Scenario("immediate region in a retained page") {
      Run.demo.selectPage(page: "Immediate")
      Wait(.shown("Frame time"))
      Click("Pause or Resume Graph").allowsUnsettled()  // the live graph draws every frame
      Wait(.shown("paused"))
      Click("Pause or Resume Graph").allowsUnsettled()
    }

    Scenario("frame stats page") {
      Run.demo.selectPage(page: "Frame Stats")
      Wait(Run.chart.list()) { $0.charts.contains("Frame time") }
      Run.framestats.pause(paused: true).expect { $0.paused == true }
      Run.framestats.pause(paused: false).expect { $0.paused == false }
      Wait(Run.framestats.inspect()) { $0.attached == true }
      Run.chart.inspect(chart: "Frames").expect { $0.series == ["Drawn", "Not drawn"] }
    }

    Scenario("capture") { Capture("main") }

    Check("page and window commands") { s in
      try await s(Run.demo.selectPage(page: "Text").expect { $0.selectedPage == "text" })
      let windows = try await s.command("demo.inspect")["windows"].array?.count ?? 0
      try await s.command("demo.openWindow", ["scene": "main"])
      try await s.eventually("demo.openWindow opened no Demos window", equals: true) {
        (try await s.command("demo.inspect")["windows"].array?.count ?? 0) > windows
      }
    }

    Scenario("immediate window by label") {
      // Opened by command, its controls found and pressed by label in its own window.
      Run.demo.openWindow(scene: "immediate")
      Wait(.shown("Increment")).window("immediate")
      Click("Reset").window("immediate")
      Wait(Run.demo.immediateState()) { $0.clicks == 0 }
      Click("Increment").window("immediate")
      Wait(Run.demo.immediateState()) { $0.clicks == 1 }
      Click("Reset").window("immediate")
      Wait(Run.demo.immediateState()) { $0.clicks == 0 }
      // Its text field takes typing, its toggle a click.
      TypeText(into: "Name", "Ada").window("immediate")
      Wait(Run.demo.immediateState()) { $0.name == "Ada" }
      immediateToggle
      // A menu and a sheet: overlays found and pressed by label.
      Click("Actions").window("immediate")
      Click("About").window("immediate")
      Wait(Run.demo.immediateState()) { $0.about == true }
      Click("Close").window("immediate")
      Wait(Run.demo.immediateState()) { $0.about == false }
      // The pickers: a menu, a colour well and a date, each read back from the item's value.
      Expect(.element("Level", type: "Button", ["value": "Normal"])).window("immediate")
      Click("Level", type: "Button").window("immediate")
      Click("Hard").window("immediate")
      Wait(.element("Level", type: "Button", ["value": "Hard"])).window("immediate")
      Custom("a swatch picks an opaque colour") { s in
        let before = try await s.value(of: "Tint", type: "Button", window: "immediate").string ?? ""
        try expect(before.range(of: #"^#[0-9a-f]{8}$"#, options: .regularExpression) != nil, "the Tint well's value is \(before)")
        try await s.act("click", label: "Tint", window: "immediate", ["type": "Button"])
        try await s.act("click", label: "Swatch 12", window: "immediate")
        try await s.eventually("picking a swatch changed no colour", equals: true) {
          let now = try await s.value(of: "Tint", type: "Button", window: "immediate").string
          return now != nil && now != before
        }
        let after = try await s.value(of: "Tint", type: "Button", window: "immediate").string ?? ""
        try expect(after.range(of: #"^#[0-9a-f]{6}ff$"#, options: .regularExpression) != nil, "a swatch is opaque: \(after)")
        try await s.act("click", label: "Immediate mode", window: "immediate")  // a press outside closes the popover
      }
      Custom("a day picked in the calendar") { s in
        let initial = try await s.value(of: "Due", window: "immediate").string ?? ""
        try expect(initial.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d$"#, options: .regularExpression) != nil, "the Due value is \(initial)")
        let day = initial.dropFirst(8).prefix(2) == "17" ? "18" : "17"
        try await s.act("click", label: "Due date", window: "immediate")
        try await s.act("click", label: day, window: "immediate")
        try await s.eventually("picking a day in the calendar", equals: day) {
          String((try await s.value(of: "Due", window: "immediate").string ?? "").dropFirst(8).prefix(2))
        }
        let after = try await s.value(of: "Due", window: "immediate").string ?? ""
        try expect(after.dropFirst(11) == initial.dropFirst(11), "picking a day changed the time of day")
      }
    }

    Scenario("immediate presentation in its own window") {
      // Opened by its button, driven in its own window, closed by Escape there, which the
      // presenter's binding follows.
      Run.demo.openWindow(scene: "immediate")
      Wait(.shown("Inspector Window")).window("immediate")
      Click("Reset").window("immediate")
      Click("Inspector Window").window("immediate")
      Wait(Run.demo.immediateState()) { $0.inspector == true }
      Wait(.shown("Add One")).window("presentation")
      Click("Add One").window("presentation")
      Wait(Run.demo.immediateState()) { $0.clicks == 1 }
      Press("escape").window("presentation")
      Wait(Run.demo.immediateState()) { $0.inspector == false }
      Custom("the inspector's window closed") { s in
        try await s.eventually("the inspector's window did not close", equals: false) {
          try await s.windows().contains { $0["scene"] == "presentation" }
        }
      }
    }
  }

  static var immediateToggle: Steps {
    let state = Ref("before")
    return Steps {
      Run.demo.immediateState().saved(as: state)
      Click("Notifications").window("immediate")
      Wait(Run.demo.immediateState()) { $0.notifications != state.notifications }
    }
  }
}
