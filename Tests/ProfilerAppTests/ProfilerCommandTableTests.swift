import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import ProfilerRuntime
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// Every `profiler.*` command, with arguments that work and arguments it must refuse (with the
/// error code `docs/Automation.md` names). A command registered without a row here fails
/// `testEveryCommandHasARow`, so none lands untested.
final class ProfilerCommandTableTests: ProfilerWindowTestCase {
  /// What a row sets up before it runs.
  enum Setup { case nothing, capture, captureAndBaseline, attached, recording, empty }

  struct Row {
    var setup: Setup = .capture
    /// Arguments that work; nil when the command is run for real elsewhere (named in `elsewhere`).
    var valid: (ProfilerCommandTableTests) throws -> AutomationValue? = { _ in .null }
    /// Arguments it refuses, each with the code it answers.
    var invalid: [(AutomationValue, String)] = []
    var invalidSetup: Setup? = nil
    var elsewhere: String? = nil
  }

  private var files: [URL] = []

  override func tearDown() {
    for file in files { try? FileManager.default.removeItem(at: file) }
    super.tearDown()
  }

  private func temporary(_ name: String) -> URL {
    let url = URL(fileURLWithPath: "/tmp/mgc-\(UUID().uuidString)-\(name)")
    files.append(url)
    return url
  }

  private func savedCapture() throws -> AutomationValue {
    let url = temporary("capture.mgtrace")
    try SyntheticCapture.make(frames: 40).save(to: url)
    return ["path": .string(url.path)]
  }

  private var rows: [String: Row] {
    [
      "profiler.inspect": Row(),
      "profiler.list": Row(setup: .nothing),
      "profiler.attach": Row(
        setup: .nothing, valid: { _ in ["app": "TableTest"] },
        invalid: [(["app": "Nope"], "not_found"), (["pid": 1], "not_found")]),
      "profiler.detach": Row(setup: .attached),
      "profiler.launch": Row(
        setup: .nothing, valid: { _ in nil },
        invalid: [(["app": "Nope"], "invalid_argument"), (["app": "Demo", "configuration": "fast"], "invalid_argument")],
        elsewhere: "ProfilerCommandsTests.testLaunchBuildsWithTheProfilingFlagThenAttachesAndRecords"),
      "profiler.record": Row(
        setup: .attached, valid: { _ in ["sampler": false, "allocations": false] },
        invalid: [(.null, "record_failed")], invalidSetup: .nothing),
      "profiler.stop": Row(setup: .recording, invalid: [(.null, "stop_failed")], invalidSetup: .nothing),
      "profiler.follow": Row(valid: { _ in ["on": false] }, invalid: [(.null, "invalid_argument"), (["on": "yes"], "invalid_argument")]),
      "profiler.statusDetails": Row(valid: { _ in ["open": true] }, invalid: [(["open": true], "no_frames")], invalidSetup: .empty),
      "profiler.open": Row(
        setup: .nothing, valid: { try $0.savedCapture() },
        invalid: [(.null, "invalid_argument"), (["path": "relative.mgtrace"], "invalid_argument"),
                  (["path": "/nonexistent/x.mgtrace"], "open_failed")]),
      "profiler.save": Row(
        valid: { ["path": .string($0.temporary("saved.mgtrace").path)] },
        invalid: [(.null, "invalid_argument"), (["path": "/nonexistent-folder/x.mgtrace"], "save_failed")]),
      "profiler.openBaseline": Row(
        valid: { try $0.savedCapture() }, invalid: [(.null, "invalid_argument"), (["path": "/nonexistent/x.mgtrace"], "open_failed")]),
      "profiler.synthetic": Row(
        setup: .nothing, valid: { _ in ["frames": 30, "seed": 2] },
        invalid: [(["frames": 0], "invalid_argument"), (["frames": 20001], "invalid_argument")]),
      "profiler.useAsBaseline": Row(invalid: [(.null, "baseline_failed")], invalidSetup: .empty),
      "profiler.selectFrames": Row(
        valid: { _ in ["from": 3, "to": 9] },
        invalid: [(["frame": 240], "invalid_argument"), (["from": 9, "to": 3], "invalid_argument"), (["from": -1], "invalid_argument")]),
      "profiler.selectZone": Row(
        valid: { _ in ["name": "layout", "frame": 120] }, invalid: [(.null, "invalid_argument"), (["name": "nope", "frame": 120], "not_found")]),
      "profiler.timeline": Row(
        valid: { _ in ["start": 1000, "end": 1010] }, invalid: [(["start": 10, "end": 5], "invalid_argument"), (["start": 1], "invalid_argument")]),
      "profiler.tab": Row(valid: { _ in ["tab": "stats"] }, invalid: [(["tab": "chat"], "invalid_argument")]),
      "profiler.moveTab": Row(
        valid: { _ in ["tab": "stats", "to": "flame", "zone": "right"] },
        invalid: [(["tab": "stats"], "invalid_argument"), (["tab": "stats", "to": "flame", "zone": "middle"], "invalid_argument")]),
      "profiler.panels": Row(
        valid: { _ in ["details": 0.5] }, invalid: [(.null, "invalid_argument"), (["details": 0.95], "invalid_argument")]),
      "profiler.resetLayout": Row(),
      "profiler.flameSource": Row(valid: { _ in ["source": "samples"] }, invalid: [(["source": "gpu"], "invalid_argument")]),
      "profiler.flameFocus": Row(
        valid: { _ in ["path": ["update", "layout"]] }, invalid: [(["path": "update"], "invalid_argument"), (["path": [1, 2]], "invalid_argument")]),
      "profiler.selectElement": Row(
        valid: { $0.firstElement() }, invalid: [(.null, "invalid_argument"), (["element": -1], "invalid_argument")]),
      "profiler.frames": Row(valid: { _ in ["from": 0, "to": 9] }, invalid: [(["from": 0, "to": 240], "invalid_argument")]),
      "profiler.zones": Row(valid: { _ in ["top": 3] }, invalid: [(["from": 300], "invalid_argument")]),
      "profiler.flame": Row(valid: { _ in ["source": "zones", "limit": 10] }, invalid: [(["source": "gpu"], "invalid_argument")]),
      "profiler.spikes": Row(valid: { _ in ["count": 3] }, invalid: [(["count": -1], "invalid_argument")]),
      "profiler.redraws": Row(valid: { $0.firstElement() }),
      "profiler.compare": Row(setup: .captureAndBaseline, invalid: [(.null, "no_baseline")], invalidSetup: .capture),
      "profiler.phases": Row(valid: { _ in ["from": 0, "to": 9] }, invalid: [(["from": 300], "invalid_argument"), (["baseline": true], "no_baseline")]),
      "profiler.statsView": Row(valid: { _ in ["view": "phases"] }, invalid: [(.null, "invalid_argument"), (["view": "flames"], "invalid_argument")]),
      "profiler.compareBy": Row(valid: { _ in ["by": "phases"] }, invalid: [(.null, "invalid_argument"), (["by": "names"], "invalid_argument")]),
    ]
  }

  private func firstElement() -> AutomationValue {
    let element = session.redrawModel().rows.first?.element ?? 0
    return ["element": .number(Double(element))]
  }

  private func prepare(_ setup: Setup) async throws {
    session.detach()
    ProfilerServer.stop()
    session.reset()
    ProfilerDock.space.resetLayout()
    app.settle()
    switch setup {
    case .nothing, .empty: break
    case .capture: try await run("profiler.synthetic")
    case .captureAndBaseline:
      try await run("profiler.synthetic")
      try await run("profiler.synthetic", ["baseline": true, "seed": 4])
    case .attached:
      try ProfilerServer.start(app: "TableTest", directory: discovery)
      try session.attach(try XCTUnwrap(session.targets().first))
    case .recording:
      try ProfilerServer.start(app: "TableTest", directory: discovery)
      try session.attach(try XCTUnwrap(session.targets().first))
      try session.record(sampler: false, allocations: false)
    }
  }

  func testEveryCommandHasARow() {
    let registered = Set(ProfilerApp.automationCommands.keys.filter { $0.hasPrefix("profiler.") })
    XCTAssertEqual(Set(rows.keys).subtracting(registered), [], "rows for commands that do not exist")
    XCTAssertEqual(registered.subtracting(rows.keys), [], "commands with no row: add one here")
  }

  func testEveryCommandWorksAndRefusesWhatItShould() async throws {
    for (name, row) in rows.sorted(by: { $0.key < $1.key }) {
      try await prepare(row.setup)
      if row.setup == .nothing, name == "profiler.attach" {
        try ProfilerServer.start(app: "TableTest", directory: discovery)
      }
      if let arguments = try row.valid(self) {
        do {
          let result = try await run(name, arguments)
          XCTAssertNotEqual(result, .null, "\(name) answers")
        } catch {
          XCTFail("\(name) \(arguments): \(error)")
        }
      } else {
        XCTAssertNotNil(row.elsewhere, "\(name) has no valid arguments and names no test that runs it")
      }
      for (arguments, code) in row.invalid {
        try await prepare(row.invalidSetup ?? row.setup)
        do {
          _ = try await run(name, arguments)
          XCTFail("\(name) accepted \(arguments)")
        } catch let error as AutomationError {
          XCTAssertEqual(error.code, code, "\(name) \(arguments): \(error.message)")
        } catch {
          XCTFail("\(name) \(arguments): \(error)")
        }
      }
    }
  }
}
