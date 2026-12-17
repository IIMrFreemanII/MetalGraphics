import AppKit
@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
@testable import MetalGraphicsAutomation
import XCTest

/// A form whose controls change what the window shows, for `changes`, `wait` and `audit`.
private final class HostFixture: @unchecked Sendable {
  var name: TextField?
  var status: Text?

  func scene(id: String = "main") -> RetainedScene {
    RetainedScene("Host", id: id, defaultSize: CGSize(width: 360, height: 260)) { [self] _ in
      let field = TextField("Name", text: "", prompt: "Name")
      self.name = field
      field.onTextChange = { [weak field] text in
        if let field, let context = field.context { field.setText(text, context) }
      }
      let status = Text("Waiting")
      self.status = status
      return VStack(spacing: 12) {
        field
        Button("Start") { [weak status] in status?.text = "Started" }
        status
      }
    }
  }
}

/// Text cut short, a tiny control, two overlapping ones: everything `audit` reports.
private func untidyScene() -> RetainedScene {
  RetainedScene("Untidy", id: "untidy", defaultSize: CGSize(width: 360, height: 200)) { _ in
    VStack(spacing: 12) {
      Text("A sentence far too long for the narrow box it was given").lineLimit(1).frame(width: 80)
      Button("x") {}.buttonStyle(.plain).frame(width: 8, height: 8)
      // Two rows of one width: the second's button starts 50 pt in, over the first's.
      ZStack {
        HStack(spacing: 0) { Button("Left button") {}.buttonStyle(.plain); Spacer().frame(width: 100) }
        HStack(spacing: 0) { Spacer().frame(width: 50); Button("Right button") {}.buttonStyle(.plain); Spacer().frame(width: 42.4) }
      }
    }
  }
}

@MainActor final class AutomationHostTests: XCTestCase {
  override func tearDown() async throws {
    AutomationHost.stopServing()
    AutomationFrameStats.isRecording = ProcessInfo.processInfo.environment["METALGRAPHICS_AUTOMATION_MODE"] != nil
  }

  private func serve(_ scenes: [RetainedScene], commands: [String: AutomationHost.Command] = [:]) -> HeadlessApp {
    let app = HeadlessApp(scenes: scenes, pixelsPerPoint: 1)
    app.launch()
    app.settle(maxFrames: 120)
    AutomationHost.serve(HeadlessAutomation(app: app), commands: commands)
    return app
  }

  func testAnActionReportsWhatItChangedUnlessAskedNotTo() async throws {
    let fixture = HostFixture()
    let app = serve([fixture.scene()])
    defer { app.close() }

    let typed = await AutomationHost.handle(["op": "act", "action": "type", "label": "Name", "text": "Ada"])
    XCTAssertEqual(typed["error"], .null)
    let changed = try XCTUnwrap(typed["changes"]["changed"].array)
    XCTAssertTrue(changed.contains { $0["label"] == "Name" && $0["changed"]["value"]["to"] == "Ada" }, "\(typed["changes"])")
    XCTAssertEqual(typed["changes"]["focus"]["label"], "Name")

    let started = await AutomationHost.handle(["op": "act", "action": "click", "label": "Start"])
    let relabelled = try XCTUnwrap(started["changes"]["changed"].array)
    XCTAssertTrue(relabelled.contains { $0["changed"]["label"] == ["from": "Waiting", "to": "Started"] }, "\(started["changes"])")

    let quiet = await AutomationHost.handle(["op": "act", "action": "click", "label": "Start", "changes": false])
    XCTAssertEqual(quiet["changes"], .null)
    let nothing = await AutomationHost.handle(["op": "act", "action": "click", "label": "Start"])
    XCTAssertEqual(nothing["changes"], ["none": true])
  }

  func testAButtonsOwnTextIsNotReportedTwice() async throws {
    let fixture = HostFixture()
    let app = serve([fixture.scene()])
    defer { app.close() }
    let headless = HeadlessAutomation(app: app)
    let snapshot = headless.snapshots().windows[0].snapshot
    let labels = snapshot.order.compactMap { snapshot.items[$0]?.label }
    XCTAssertEqual(labels, ["Name", "Start", "Waiting"])
  }

  func testWaitPollsUntilAConditionHoldsAndOtherwiseSaysWhatItSaw() async throws {
    let calls = Counter()
    let fixture = HostFixture()
    let app = serve([fixture.scene()], commands: ["count": { _ in calls.value += 1; return ["n": .number(Double(calls.value))] }])
    defer { app.close() }

    let shown = await AutomationHost.handle(["op": "wait", "label": "Start", "timeout": 1])
    XCTAssertEqual(shown["satisfied"], true)
    XCTAssertEqual(shown["polls"], 1)

    let counted = await AutomationHost.handle(["op": "wait", "command": "count", "expected": ["n": 3], "timeout": 2])
    XCTAssertEqual(counted["satisfied"], true, "\(counted)")
    XCTAssertEqual(counted["polls"], 3)

    let missing = await AutomationHost.handle(["op": "wait", "label": "Nowhere", "timeout": 0.05])
    XCTAssertEqual(missing["error"]["code"], "wait_timeout")
    XCTAssertEqual(missing["error"]["details"]["observed"]["count"], 0)

    let started = await AutomationHost.handle(["op": "act", "action": "click", "label": "Start", "until": ["label": "Started", "timeout": 1]])
    XCTAssertEqual(started["until"]["satisfied"], true, "\(started)")
    let gone = await AutomationHost.handle(["op": "wait", "label": "Waiting", "absent": true, "timeout": 1])
    XCTAssertEqual(gone["satisfied"], true)
  }

  func testAuditReportsTruncatedTinyAndOverlappingControlsAndATidyWindowHasNone() async throws {
    let app = serve([untidyScene()])
    defer { app.close() }
    let audit = await AutomationHost.handle(["op": "audit"])
    let kinds = Set((audit["issues"].array ?? []).compactMap { $0["kind"].string })
    XCTAssertEqual(kinds, ["truncated", "small", "overlap"], "\(audit)")
    XCTAssertTrue((audit["issues"].array ?? []).contains { $0["kind"] == "overlap" && $0["label"] == "Left button" })

    let onlyText = await AutomationHost.handle(["op": "audit", "kinds": ["truncated"]])
    XCTAssertEqual(onlyText["total"], 1)

    app.close()
    let tidy = serve([HostFixture().scene()])
    defer { tidy.close() }
    let clean = await AutomationHost.handle(["op": "audit"])
    XCTAssertEqual(clean["total"], 0, "\(clean)")
  }

  func testPerfCountsFramesAndAnIdleAppDrawsNoneWhileLeftAlone() async throws {
    AutomationFrameStats.isRecording = true
    let fixture = HostFixture()
    let app = serve([fixture.scene()])
    defer { app.close() }

    _ = await AutomationHost.handle(["op": "act", "action": "click", "label": "Start"])
    let busy = await AutomationHost.handle(["op": "perf"])
    let window = try XCTUnwrap(busy["windows"].array?.first)
    XCTAssertGreaterThan(window["frames"].number ?? 0, 0)
    XCTAssertGreaterThan(window["drawn"].number ?? 0, 0)
    XCTAssertNotNil(busy["process"]["cpuPercent"].number)

    let idle = await AutomationHost.handle(["op": "perf", "duration": 1])
    XCTAssertEqual(idle["idle"], true)
    let quiet = try XCTUnwrap(idle["windows"].array?.first)
    XCTAssertEqual(quiet["drawn"], 0, "\(idle)")
    XCTAssertEqual(quiet["frames"], 60)
  }

  func testStateSavesWindowsAndTheAppsPartAndRestoresThem() async throws {
    let saved = Box()
    let commands: [String: AutomationHost.Command] = [
      "state.save": { arguments in ["folder": arguments["directory"], "selection": "Cube"] },
      "state.restore": { arguments in saved.value = arguments; return [:] },
    ]
    let app = serve([HostFixture().scene(), HostFixture().scene(id: "second")], commands: commands)
    defer { app.close() }
    app.open(id: "second")
    app.settle(maxFrames: 120)

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("state-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let result = await AutomationHost.handle(["op": "state", "action": "save", "path": .string(folder.path)])
    XCTAssertEqual(result["windows"], 2, "\(result)")
    XCTAssertEqual(result["app"], true)
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("state.json").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("defaults.plist").path))

    for window in app.windows where window.sceneID == "second" { window.close() }
    app.settle(maxFrames: 120)
    XCTAssertEqual(app.windows.filter(\.isOpen).count, 1)

    let restored = await AutomationHost.handle(["op": "state", "action": "restore", "path": .string(folder.path)])
    // A process with a preferences suite of its own (a launched session, or a shard of
    // Tools/test.py) restores it too.
    let parts: AutomationValue = AutomationPreferences.suiteName == nil ? ["windows", "app"] : ["preferences", "windows", "app"]
    XCTAssertEqual(restored["restored"], parts, "\(restored)")
    XCTAssertEqual(app.windows.filter(\.isOpen).map(\.sceneID).sorted(), ["main", "second"])
    XCTAssertEqual(saved.value?["selection"], "Cube")
    XCTAssertEqual(saved.value?["folder"], .string(folder.path))
  }
}

private final class Counter: @unchecked Sendable { var value = 0 }
private final class Box: @unchecked Sendable { var value: AutomationValue? }
