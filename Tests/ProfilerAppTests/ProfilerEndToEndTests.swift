import Foundation
import MetalGraphicsAutomation
import ProfilerModel
import XCTest

@testable import MetalGraphicsLib
@testable import Profiler

/// The Profiler against a real profiling build: `profiler.launch` builds Demo with `MG_PROFILER=1`
/// in `.build/profiler` (minutes the first time), starts it in a window of its own and records;
/// the recording holds its element tree and stack samples named by `atos`; the app killed and
/// started again is found and recorded into the same capture; Stop, save and open keep it all.
/// Slow and it opens a window, so it runs only when asked:
///
///     PROFILER_SLOW_TESTS=1 swift test --filter ProfilerEndToEndTests
final class ProfilerEndToEndTests: ProfilerWindowTestCase {
  /// The processes started, killed at the end.
  private final class Started: @unchecked Sendable {
    private let lock = NSLock()
    private var pids: [Int32] = []
    func add(_ pid: Int32) { lock.withLock { pids.append(pid) } }
    var all: [Int32] { lock.withLock { pids } }
  }
  private let started = Started()
  private var suite = "mg-profiler-e2e-\(UUID().uuidString)"
  private var files: [URL] = []

  override func setUpWithError() throws {
    guard ProcessInfo.processInfo.environment["PROFILER_SLOW_TESTS"] == "1" else {
      throw XCTSkip("Builds and runs a real profiling Demo: PROFILER_SLOW_TESTS=1 swift test --filter ProfilerEndToEndTests")
    }
  }

  override func setUp() {
    super.setUp()
    guard ProcessInfo.processInfo.environment["PROFILER_SLOW_TESTS"] == "1" else { return }
    // The launched app publishes in the test's folder and keeps its preferences in a suite of its
    // own, so it neither meets a build the user runs nor touches their settings.
    let isolation = ["METALGRAPHICS_PROFILER_DIRECTORY": discovery.path, "METALGRAPHICS_DEFAULTS_SUITE": suite]
    let started = self.started
    session.launcher = Launcher(
      run: Launcher.runProcess,
      start: { binary, environment in
        let pid = try Launcher.startProcess(binary, environment.merging(isolation) { $1 })
        started.add(pid)
        return pid
      },
      root: Launcher.repositoryRoot)
  }

  override func tearDown() {
    for pid in started.all { kill(pid, SIGTERM) }
    session.launcher = Launcher()
    UserDefaults.standard.removePersistentDomain(forName: suite)
    for file in files { try? FileManager.default.removeItem(at: file) }
    super.tearDown()
  }

  private func capture<T>(_ read: (Capture) -> T) -> T { session.withLock { read(session.capture) } }

  private var sampleCount: Int { capture { $0.threads.reduce(0) { $0 + $1.samples.count } } }

  func testARealProfilingBuildFromLaunchToReopen() async throws {
    try await run("profiler.launch", ["app": "Demo", "configuration": "debug", "sampler": true])
    XCTAssertTrue(waitFor(900) {
      if case .failed = self.session.status { return true }
      return self.session.status == .recording
    }, "\(session.status)")
    guard session.status == .recording else { return XCTFail("launch: \(session.status)") }
    let firstPID = try XCTUnwrap(session.target?.pid)

    // A recording's first chunks: the session, the window's element tree, samples of its threads.
    XCTAssertTrue(waitFor(10) { self.capture { !$0.sessions.isEmpty && !$0.trees.isEmpty } }, "a session and a tree")
    XCTAssertEqual(capture { $0.app }, "Demo")
    XCTAssertTrue(waitFor(10) { self.sampleCount > 200 }, "samples arrive: \(sampleCount)")
    let tree = try XCTUnwrap(capture { $0.trees.first })
    XCTAssertGreaterThan(tree.nodes.count, 10, "the Demo window's tree")

    // The samples are named through the running process (in the background), not left as hex.
    session.prefetchSymbols()
    XCTAssertTrue(waitFor(30) { !self.session.symbolsPending }, "symbolication finishes")
    let addresses = capture { Array(Set($0.threads.flatMap { $0.samples.addresses.prefix(2000) }).prefix(300)) }
    let named = addresses.map { session.displaySymbols.symbol($0) }.filter { !$0.hasPrefix("0x") }
    XCTAssertGreaterThan(named.count, addresses.count / 2, "named frames: \(named.prefix(8))")
    XCTAssertTrue(named.contains { $0.contains("thread_start") || $0.contains("mach_msg") || $0.contains("start") }, "\(Set(named).prefix(12))")

    // Frames, if the window drew while recording: their zones are the window passes.
    if capture({ $0.frames.count }) > 0 {
      let zones = Set(capture { $0.zoneStats(nil) }.map(\.name))
      XCTAssertTrue(zones.isSuperset(of: ["update", "render"]), "\(zones.sorted())")
    }

    // Killed and started again (a relaunch): found under its new pid, into the same capture.
    let binary = try XCTUnwrap(Launcher.repositoryRoot()?.appendingPathComponent(".build/profiler/debug/Demo"))
    kill(firstPID, SIGTERM)
    XCTAssertTrue(waitFor(10) { self.session.status == .reconnecting }, "\(session.status)")
    let second = try session.launcher.start(binary, ["METALGRAPHICS_PROFILER": "1"])
    XCTAssertTrue(waitFor(60) { self.session.status == .recording && self.session.target?.pid == second }, "\(session.status)")
    XCTAssertTrue(waitFor(10) { self.capture { $0.sessions.count } == 2 }, "a second session")

    // Stop, save and open: the same capture.
    try await run("profiler.stop")
    let url = URL(fileURLWithPath: "/tmp/mge2e-\(UUID().uuidString).mgtrace")
    files.append(url)
    try await run("profiler.save", ["path": .string(url.path)])
    let (frames, sessions) = capture { ($0.frames.count, $0.sessions.count) }
    let samples = sampleCount
    try await run("profiler.open", ["path": .string(url.path)])
    XCTAssertEqual(capture { $0.frames.count }, frames)
    XCTAssertEqual(capture { $0.sessions.count }, sessions)
    XCTAssertEqual(sampleCount, samples)
  }
}
