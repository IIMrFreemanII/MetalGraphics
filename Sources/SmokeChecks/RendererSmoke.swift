import Foundation
import MetalGraphicsAutomationProtocol
import MetalGraphicsSmoke

/// The Renderer's main workflows: the rail, shortcuts, the viewport, the scene, the workspace,
/// saved state and the app graph.
public enum RendererSmoke {
  static let wanted: Set<String> = [
    "scene.inspect", "scene.add", "scene.duplicate", "scene.renameObject", "scene.addLight",
    "viewport.setShading", "viewport.setProjection", "viewport.setOverlays", "view.snap",
    "camera.inspect", "camera.set", "chat.inspect", "chat.rename",
    "graph.query", "graph.explain", "graph.path", "graph.report", "graph.inspect",
  ]
  static let railMarkers: KeyValuePairs = [
    "Inspector": "Transform", "Lights": "Ray-traced shadows", "Shader": "Compiled", "Renders": "No renders yet", "Outliner": "Filter",
  ]

  public static let suite = SmokeSuite(
    "Renderer", width: 1360, height: 810, scenarios: SmokePaths.scenarios("Renderer"),
    stateCommands: ["scene.inspect", "workspace.inspect"]
  ) { _ in
    Check("commands are registered") { s in
      let missing = wanted.subtracting(try await s.commands())
      try expect(missing.isEmpty, "commands not registered: \(missing.sorted().joined(separator: ", "))")
    }

    Scenario("rail tiles switch and fold") {
      for (tile, marker) in railMarkers {
        Click(tile)
        Expect(.shown(marker))
      }
      Click("Outliner")
      Expect(.hidden("Filter"))
      Click("Outliner")
      Expect(.shown("Filter"))
    }

    Check("menu shortcuts run their items") { s in
      func count() async throws -> Int { try await s.command("scene.inspect")["objects"].array?.count ?? 0 }
      let before = try await count()
      // The request waits for the item, so the scene shows it at once.
      try await s(Press("⌘D").ran("Object › Duplicate Selection"))
      try expect(try await count() == before + 1, "⌘D had not duplicated when its request returned")
      try await s(Press("⌘Z").ran("Edit › Undo"))
      try expect(try await count() == before, "⌘Z had not undone when its request returned")
      try await s(Press("⌥⌘C"))
      try await s.eventually("⌥⌘C did not hide Chat", equals: false) { try await s.shows("Send") }
      try await s(Press("⌥⌘C"))
      try await s.eventually("⌥⌘C did not show Chat again", equals: true) { try await s.shows("Send") }
      let passed = try await s.act("key", ["key": "d", "modifiers": ["command"], "menu": false])
      try expect(passed["menu"] == .null, "menu: false still ran the menu")
      try expect(try await count() == before, "⌘D with menu: false changed the scene")
    }

    Check("⌥ shading keys from the Outliner") { s in
      // Focus in the Outliner, not the viewport; a text field would take ⌥4 as a character.
      func shading() async throws -> String? {
        try await s.command("scene.inspect")["viewportOptions"].object?.values.first?["shading"].string
      }
      let first = try await s.command("scene.inspect")["objects"].array?.first?["name"].string ?? ""
      try await s.act("click", label: first, ["type": "ListRow"])
      try await s(Press("⌥4"))
      try await s.eventually("⌥4 did not switch to wireframe", equals: "wireframe") { try await shading() }
      try await s(Press("⌥1"))
      try await s.eventually("⌥1 did not switch back to lit", equals: "lit") { try await shading() }
    }

    Scenario("tool segments report selected") {
      Click("Rotate", type: "HittableView").expectChange(label: "Rotate", "selected", from: false, to: true)
      Click("Move", type: "HittableView")
      Expect(.element("Move", type: "HittableView", ["selected": true]))
    }

    Scenario("light editor controls are named") {
      Click("Lights")
      Defer { Click("Outliner") }
      Click("Sun", type: "ListRow")
      for label in ["Intensity", "Light color", "Direction X"] { Expect(.shown(label)) }
      Custom("the light editor audits clean") { s in
        let issues = try await s.call("audit", ["window": s.window.map(AutomationValue.string) ?? .null, "kinds": ["unlabeled", "small"]])
        try expect(issues["total"] == 0, "the light editor audits with \(issues["counts"].compact)")
      }
    }

    Scenario("viewport commands") {
      let camera = Ref("camera")
      Run.camera.inspect().saved(as: camera)
      Defer {
        // A live run leaves the user's viewport as it found it.
        Run.viewport.setProjection(projection: camera.projection)
        Run.viewport.setShading(shading: "lit")
        Run.viewport.setOverlays(grid: true)
        Run.camera.set(target: camera.target, distance: camera.distance, yaw: camera.yaw, pitch: camera.pitch)
      }
      Run.view.snap(axis: "+y").expect { $0.pitch ≈ .pi / 2 }
      Run.viewport.setProjection(projection: "orthographic").expect { $0.projection == "orthographic" }
      Run.viewport.setShading(shading: "clay").expect { $0.shading == "clay" }
      Run.viewport.setOverlays(grid: false).expect { $0.grid == false }
    }

    Scenario("renaming shows in the Outliner") {
      let scene = Ref("scene")
      Run.scene.inspect().saved(as: scene)
      Run.scene.renameObject(id: scene["objects.0.id"], name: "Smoke Hero")
      Expect(.shown("Smoke Hero"))
      Run.scene.undo()
    }

    Scenario("actions report changes; until and wait") {
      Click("Lights").expectAdded("Ray-traced shadows")
      Click("Outliner")
      Run.scene.add(shape: "sphere", name: "Smoke Ball").until(.labelContains("Smoke Ball").timeout(2))
      Run.scene.undo()
      Wait(.gone("Smoke Ball"), timeout: 2)
    }

    Scenario("workspace commands") {
      let workspace = Ref("workspace"), opened = Ref("opened"), reset = Ref("reset")
      Run.workspace.showPanel(panel: "Lights").saved(as: workspace).expect { $0.railPanel == "Lights" }
      Expect(.shown("Ray-traced shadows"))
      Run.workspace.toggleChat().expect { $0.chat != workspace.chat }
      Run.workspace.setChat(visible: workspace.chat).expect { $0.chat == workspace.chat }
      Run.workspace.newViewport().saved(as: opened).expect { $0.viewportID != nil }
      Run.workspace.resetLayout().saved(as: reset).expect { $0.viewports.doesNotContain(opened.viewportID) }
      Run.workspace.inspect().expect { $0.chat == reset.chat }
      Run.workspace.showPanel(panel: "Outliner")
    }

    Check("scene.new refuses edits; state.save and restore") { s in
      try await s.command("scene.add", ["shape": "cube", "name": "Smoke Unsaved"])
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("smoke-state-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let saved = try await s.command("state.save", ["directory": .string(folder.path)])
      try await s(Run.scene.new().fails(with: "unsaved_changes"))
      try await s(Run.scene.new(discard: true).expect { $0.objects == [] })
      try await s.command("state.restore", saved)
      let extra = (try await s.command("scene.inspect")["objects"].array ?? []).filter { $0["name"] == "Smoke Unsaved" }
      try expect(!extra.isEmpty, "state.restore did not bring the scene back")
      try await s.command("scene.delete", ["id": extra[0]["id"]])
    }

    Check("app graph: query, explain, path, report") { s in
      let found = try await s.command("graph.query", ["query": "Viewport", "budget": 1200])["text"].string ?? ""
      try expect(found.contains("mg://panel/") && found.contains("mg://viewport/"), "graph.query Viewport: \(found.prefix(300))")
      let objects = try await s.command("scene.inspect")["objects"].array ?? []
      let uri = "mg://object/" + (objects.first?["id"].string ?? "")
      let explained = try await s.command("graph.explain", ["id": .string(uri)])["text"].string ?? ""
      try expect(explained.contains("--has_material-->"), "graph.explain: \(explained.prefix(300))")
      let viewport = try await s.command("graph.query", ["query": "viewport", "kinds": ["viewport"]])["nodes"].array?.first?["id"] ?? .null
      let path = try await s.command("graph.path", ["from": .string(uri), "to": viewport])["text"].string ?? ""
      try expect(path.contains("--renders--"), "graph.path object → viewport: \(path.prefix(300))")
      let report = try await s.command("graph.report")["text"].string ?? ""
      try expect(report.contains("object \(objects.count)"), "graph.report counts: \(report.prefix(300))")
      let button = try await s.command("graph.query", ["query": "Send", "kinds": ["element"], "depth": 1])["nodes"].array ?? []
      try expect(!button.isEmpty, "graph.query found no Send control")
      let id = String((button[0]["id"].string ?? "").dropFirst("mg://element/".count))
      let inspected = try await s.call("inspect", ["element": .string(id), "window": s.window.map(AutomationValue.string) ?? .null])
      try expect(!(inspected["elements"].array ?? []).isEmpty, "a graph element id is not an inspect id: \(id)")
    }

    Scenario("capture") { Capture("studio") }

    AgentSmoke.renderer

    Scenario("scene and panels survive a relaunch", .needs(.process)) {
      let scene = Ref("scene")
      Run.scene.inspect().saved(as: scene)
      Run.scene.renameObject(id: scene["objects.0.id"], name: "Smoke Survivor")
      Click("Lights")
      Relaunch()
      Run.scene.inspect().expect { $0.objects[0].name == "Smoke Survivor" }
      Expect(.shown("Ray-traced shadows"))
    }
  }
}
