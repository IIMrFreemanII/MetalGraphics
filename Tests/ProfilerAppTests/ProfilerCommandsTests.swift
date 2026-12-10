import Foundation
import ProfilerModel
import ProfilerRuntime
import XCTest

@_spi(Testing) @testable import MetalGraphicsAutomation
@testable import MetalGraphicsLib
@testable import Profiler

/// The commands an agent drives a live recording with: list, attach, record, stop and detach
/// against a profiling server in this process; launch with a build runner that builds nothing;
/// a baseline from a file; and the shared chat commands with no turn running.
@MainActor
final class ProfilerCommandsTests: XCTestCase {
  private var app: HeadlessApp!
  private var directory: URL!

  override func setUpWithError() throws {
    ProfilerSession.shared.reset()
    // A short path: socket paths are limited to about a hundred bytes.
    directory = URL(fileURLWithPath: "/tmp/mgc-\(UInt32.random(in: 0..<UInt32.max))", isDirectory: true)
    try ProfilerServer.start(app: "CommandTest", directory: directory)
    ProfilerSession.shared.discoveryDirectory = directory
    app = HeadlessApp(scenes: [ProfilerApp.scene])
    app.launch()
    let headless = app!
    AutomationHost.settleForTesting = { _ = headless.settle(maxFrames: 60) }
    AutomationHost.serveInProcess(app, commands: ProfilerApp.automationCommands)
  }

  override func tearDown() {
    AutomationHost.stopServingInProcess()
    AutomationHost.settleForTesting = nil
    app.close()
    app = nil
    ProfilerSession.shared.reset()
    ProfilerServer.stop()
    try? FileManager.default.removeItem(at: directory)
    super.tearDown()
  }

  private func run(_ name: String, _ arguments: AutomationValue = [:]) async throws -> AutomationValue {
    try await XCTUnwrap(ProfilerApp.automationCommands[name], name)(arguments)
  }

  /// Runs the main run loop until `condition` holds, at most `seconds`.
  private func wait(_ seconds: Double, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return condition()
  }

  /// A few frames with an `update` zone each, emitted on a thread of their own.
  private func emitFrames(_ count: Int) {
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
      let recorder = ProfilerRecorder.shared
      recorder.registerCurrentThread(name: "Fake window", sampled: false)
      for _ in 0..<count {
        recorder.emit(.frameBegin, nameID: 0, value: 1)
        recorder.emit(.zoneBegin, "update")
        Thread.sleep(forTimeInterval: 0.002)
        recorder.emit(.zoneEnd, "update")
        recorder.emit(.frameEnd, nameID: 0, value: 1, flags: ProfilerFrameFlags.drawn.rawValue)
      }
      done.signal()
    }
    thread.start()
    done.wait()
  }

  func testListAttachRecordStopAndDetachThroughCommands() async throws {
    let list = try await run("profiler.list")
    XCTAssertEqual(list["targets"].array?.compactMap { $0["app"].string }, ["CommandTest"])
    XCTAssertEqual(list["targets"].array?.first?["pid"].number, Double(getpid()))

    let attached = try await run("profiler.attach", ["app": "CommandTest"])
    XCTAssertEqual(attached["status"].string, "attached")
    let recording = try await run("profiler.record", ["sampler": false, "allocations": false])
    XCTAssertEqual(recording["status"].string, "recording")
    // The server replies to start before it resets the rings: wait for the recording's hello.
    XCTAssertTrue(wait(3) { ProfilerSession.shared.withLock { !ProfilerSession.shared.capture.sessions.isEmpty } })
    emitFrames(4)
    XCTAssertTrue(wait(3) { ProfilerSession.shared.withLock { ProfilerSession.shared.capture.frames.count >= 4 } })

    let stopped = try await run("profiler.stop")
    XCTAssertEqual(stopped["status"].string, "attached")
    let zones = try await run("profiler.zones")
    XCTAssertEqual(zones["zones"].array?.first?["name"].string, "update")
    let detached = try await run("profiler.detach")
    XCTAssertEqual(detached["status"].string, "idle")
    XCTAssertGreaterThanOrEqual(detached["frameCount"].number ?? 0, 4, "the capture stays")
  }

  func testRecordAndStopWithoutATargetFail() async {
    do {
      _ = try await run("profiler.record")
      XCTFail("record needs a target")
    } catch {}
    do {
      _ = try await run("profiler.stop")
      XCTFail("stop needs a target")
    } catch {}
  }

  func testABaselineOpensFromAFile() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("baseline-\(UUID()).mgtrace")
    defer { try? FileManager.default.removeItem(at: url) }
    try SyntheticCapture.make(seed: 3).save(to: url)
    _ = try await run("profiler.synthetic")
    let opened = try await run("profiler.openBaseline", ["path": .string(url.path)])
    XCTAssertNotNil(opened["baseline"].string)
    let compare = try await run("profiler.compare")
    XCTAssertFalse((compare["rows"].array ?? []).isEmpty)
  }

  /// Launch builds with the profiling flag in its own scratch path, starts the binary and attaches
  /// to the socket it publishes. The runner builds nothing; the "launched" process is this one,
  /// whose in-process server published the socket.
  func testLaunchBuildsWithTheProfilingFlagThenAttachesAndRecords() async throws {
    final class Calls: @unchecked Sendable {
      var arguments: [String] = []
      var environment: [String: String] = [:]
      var started: URL?
    }
    let calls = Calls()
    let root = URL(fileURLWithPath: "/tmp/repo", isDirectory: true)
    ProfilerSession.shared.launcher = Launcher(
      run: { arguments, _, environment, line in
        calls.arguments = arguments
        calls.environment = environment
        line("[3/3] Linking Demo")
        return 0
      },
      start: { binary, _ in
        calls.started = binary
        return getpid()
      },
      root: { root })

    _ = try await run("profiler.launch", ["app": "Demo"])
    XCTAssertTrue(wait(10) { ProfilerSession.shared.status == .recording }, "\(ProfilerSession.shared.status)")
    // The flag goes through env, as a person would type it: `env MG_PROFILER=1 swift build …`.
    XCTAssertTrue(calls.arguments.contains("MG_PROFILER=1") || calls.environment["MG_PROFILER"] == "1", "\(calls.arguments)")
    XCTAssertTrue(calls.arguments.contains("--scratch-path"), "\(calls.arguments)")
    XCTAssertTrue(calls.arguments.contains { $0.hasSuffix(".build/profiler") }, "\(calls.arguments)")
    XCTAssertEqual(calls.arguments.suffix(2), ["--product", "Demo"])
    XCTAssertEqual(calls.started?.path, "/tmp/repo/.build/profiler/debug/Demo")
    _ = try await run("profiler.stop")
  }

  func testAFailedBuildReportsItsStatus() async throws {
    ProfilerSession.shared.launcher = Launcher(
      run: { _, _, _, line in
        line("error: no such product")
        return 1
      },
      start: { _, _ in XCTFail("nothing to start"); return 0 },
      root: { URL(fileURLWithPath: "/tmp/repo", isDirectory: true) })
    _ = try await run("profiler.launch", ["app": "Demo", "configuration": "release"])
    XCTAssertTrue(wait(5) {
      if case .failed = ProfilerSession.shared.status { return true }
      return false
    }, "\(ProfilerSession.shared.status)")
  }

  /// The shared chat commands with no turn running: each answers (a result, or an error saying
  /// there is nothing to act on) and leaves the session idle.
  func testTheChatCommandsAnswerWithNoTurnRunning() async {
    let names = ["chat.accept", "chat.answer", "chat.decide", "chat.inline", "chat.reject", "chat.rewind", "chat.runPlan", "chat.stop", "chat.undo"]
    for name in names {
      guard let command = ProfilerApp.automationCommands[name] else {
        XCTFail("\(name) is registered")
        continue
      }
      _ = try? await command([:])
    }
    XCTAssertFalse(ProfilerAgent.shared.session.isRunning)
  }

  /// A Profiler that MCP launched hands the app it launches none of its automation identity
  /// (headless mode, launch ID, agent tool socket), so the app opens its own window and serves
  /// no second session under the Profiler's ID; isolation and settings pass through.
  func testALaunchedAppGetsNoneOfTheProfilersAutomationIdentity() {
    let parent = [
      "METALGRAPHICS_AUTOMATION_MODE": "headless",
      "METALGRAPHICS_AUTOMATION_LAUNCH_ID": "L",
      "METALGRAPHICS_AUTOMATION_TEMP": "/tmp/x",
      "METALGRAPHICS_AUTOMATION_STATE": "/tmp/state",
      "METALGRAPHICS_AGENT_SOCKET": "/tmp/agent.sock",
      "METALGRAPHICS_AGENT_TOKEN": "t",
      "METALGRAPHICS_AGENT_APP": "Profiler",
      "METALGRAPHICS_AGENT_LINK": "0",
      "METALGRAPHICS_DEFAULTS_SUITE": "MetalGraphics.Automation.L",
      "METALGRAPHICS_CHAT_DIRECTORY": "/tmp/x/chats",
      "METALGRAPHICS_PROFILER_DIRECTORY": "/tmp/p",
      "PATH": "/usr/bin",
    ]
    let child = Launcher.childEnvironment(parent, adding: ["METALGRAPHICS_PROFILER": "1"])
    XCTAssertEqual(child, [
      "METALGRAPHICS_AGENT_LINK": "0",
      "METALGRAPHICS_DEFAULTS_SUITE": "MetalGraphics.Automation.L",
      "METALGRAPHICS_CHAT_DIRECTORY": "/tmp/x/chats",
      "METALGRAPHICS_PROFILER_DIRECTORY": "/tmp/p",
      "PATH": "/usr/bin",
      "METALGRAPHICS_PROFILER": "1",
    ])
  }
}
