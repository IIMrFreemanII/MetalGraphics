import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// `build` and `run_tests`: the parsers on recorded `swift build` and `swift test` output, the
/// test selection, and the tools through a fake process runner (no `swift` runs here).
@MainActor
final class AgentDevToolsTests: XCTestCase {
  private let root = URL(fileURLWithPath: "/Users/me/MetalGraphics", isDirectory: true)

  nonisolated static let failedBuild = """
    [1/4] Compiling MetalGraphicsLib ChoiceCard.swift
    /Users/me/MetalGraphics/Sources/MetalGraphicsLib/RetainedModeUI/Chat/ChoiceCard.swift:42:15: \u{1B}[1;31merror: \u{1B}[1;39mcannot find 'rowz' in scope\u{1B}[0;0m
       |               `- error: cannot find 'rowz' in scope
    /Users/me/MetalGraphics/Sources/MetalGraphicsLib/RetainedModeUI/Chat/ChoiceCard.swift:42:15: error: cannot find 'rowz' in scope
    /Users/me/MetalGraphics/Sources/Storybook/Stories/ChatStories.swift:7:3: warning: variable 'x' was never used
    error: fatalError
    """

  nonisolated static let failedTests = """
    Test Suite 'Selected tests' started at 2026-12-10 01:26:24.777.
    Test Case '-[MetalGraphicsAgentTests.AgentSessionTests testOne]' started.
    /Users/me/MetalGraphics/Tests/MetalGraphicsAgentTests/AgentSessionTests.swift:325: error: -[MetalGraphicsAgentTests.AgentSessionTests testOne] : XCTAssertEqual failed: ("1") is not equal to ("2")
    Test Case '-[MetalGraphicsAgentTests.AgentSessionTests testOne]' failed (0.010 seconds).
    Test Suite 'AgentSessionTests' failed at 2026-12-10 01:26:24.777.
    \t Executed 13 tests, with 1 failure (0 unexpected) in 0.627 (0.629) seconds
    Test Suite 'MetalGraphicsAgentTests.xctest' failed at 2026-12-10 01:26:24.777.
    \t Executed 27 tests, with 1 failure (0 unexpected) in 0.657 (0.660) seconds
    Test Suite 'Selected tests' failed at 2026-12-10 01:26:24.777.
    \t Executed 27 tests, with 1 failure (0 unexpected) in 0.657 (0.660) seconds
    Test Suite 'RendererTests.xctest' passed at 2026-12-10 01:26:34.111.
    \t Executed 140 tests, with 3 tests skipped and 0 failures (0 unexpected) in 9.184 (9.195) seconds
    Test Suite 'Selected tests' passed at 2026-12-10 01:26:34.111.
    \t Executed 140 tests, with 3 tests skipped and 0 failures (0 unexpected) in 9.184 (9.195) seconds
    􀢄  Test sample() recorded an issue at Sample.swift:12:5: Expectation failed: 1 == 2
    􀢄  Test run with 4 tests in 1 suite failed after 0.002 seconds with 1 issue.
    """

  func testBuildDiagnosticsAreParsedOnceEachWithColoursStripped() {
    let report = AgentBuildReport.parse(Self.failedBuild, root: root, status: 1, seconds: 12.34)
    XCTAssertFalse(report.succeeded)
    XCTAssertEqual(report.diagnostics.map(\.severity), ["error", "warning"])
    let error = report.diagnostics[0]
    XCTAssertEqual(error.file, "Sources/MetalGraphicsLib/RetainedModeUI/Chat/ChoiceCard.swift")
    XCTAssertEqual(error.line, 42)
    XCTAssertEqual(error.column, 15)
    XCTAssertEqual(error.message, "cannot find 'rowz' in scope")
    XCTAssertEqual(error.uri, "mg://source/Sources/MetalGraphicsLib/RetainedModeUI/Chat/ChoiceCard.swift#L42")
    XCTAssertEqual(report.value["errors"], 1)
    XCTAssertNotEqual(report.value["tail"], .null, "a failed build carries its last lines")
    XCTAssertEqual(report.summary("Storybook"), "Storybook: 1 error")
    XCTAssertTrue(AgentBuildReport.parse("Build complete!", root: root, status: 0, seconds: 1).succeeded)
  }

  func testTestOutputGivesCountsAndFailuresFromXCTestAndSwiftTesting() {
    let report = AgentTestReport.parse(Self.failedTests, root: root, status: 1, seconds: 10)
    XCTAssertEqual(report.executed, 27 + 140 + 4, "each bundle's total once, plus swift-testing's run")
    XCTAssertEqual(report.skipped, 3)
    XCTAssertEqual(report.failed, 2)
    XCTAssertEqual(report.failures.count, 2)
    let first = report.failures[0]
    XCTAssertEqual(first.test, "MetalGraphicsAgentTests.AgentSessionTests/testOne")
    XCTAssertEqual(first.file, "Tests/MetalGraphicsAgentTests/AgentSessionTests.swift")
    XCTAssertEqual(first.line, 325)
    XCTAssertTrue(first.message.contains("XCTAssertEqual failed"))
    XCTAssertEqual(report.failures[1].test, "sample()")
    XCTAssertEqual(report.failures[1].line, 12)
    XCTAssertFalse(report.passed)
    XCTAssertEqual(report.summary, "2 of 171 failed")
  }

  func testATestRunThatDoesNotCompileSaysSo() {
    let report = AgentTestReport.parse(Self.failedBuild, root: root, status: 1, seconds: 3)
    XCTAssertTrue(report.buildFailed)
    XCTAssertEqual(report.value["buildFailed"], true)
    XCTAssertEqual(report.summary, "build failed: 1 error")
  }

  func testSelectionMapsEditedFilesToAnchoredFilters() {
    let selection = AgentTestSelection(rules: [
      .init("Sources/MetalGraphicsLib/", ["^MetalGraphicsLibTests\\.", "^StorybookTests\\."]),
      .init("Sources/Storybook/", ["^StorybookTests\\."]),
    ])
    XCTAssertEqual(selection.filters(for: ["Sources/MetalGraphicsLib/A.swift", "Sources/Storybook/B.swift", "README.md"]),
                   ["^MetalGraphicsLibTests\\.", "^StorybookTests\\."])
    XCTAssertEqual(selection.filters(for: ["Tests/EditorCoreTests/X.swift"]), ["^EditorCoreTests\\."], "a test file runs its target")
    XCTAssertEqual(selection.filters(for: ["docs/Storybook.md"]), [])
  }

  func testAFullRunAsksAndAFilteredOneDoesNot() throws {
    let tests = try XCTUnwrap(AgentDevTools.definitions(defaultProduct: "Storybook").first { $0.name == "run_tests" })
    XCTAssertTrue(tests.asks([:]))
    XCTAssertTrue(tests.asks(["filter": ""]))
    XCTAssertFalse(tests.asks(["filter": "^StorybookTests\\."]))
    XCTAssertFalse(tests.asks(["affected": true]))
    let build = try XCTUnwrap(AgentDevTools.definitions(defaultProduct: "Storybook").first { $0.name == "build" })
    XCTAssertFalse(build.asks([:]))
    XCTAssertEqual(build.effect, .process)
  }

  // MARK: Through a fake runner

  private final class Calls: @unchecked Sendable {
    var arguments: [[String]] = []
  }

  private func turn() -> AgentTurnInfo {
    AgentTurnInfo(chatID: UUID(), turnID: UUID(), turnNumber: 1, mode: .auto, isInline: false)
  }

  func testRunTestsAffectedRunsTheSelectedSuites() async throws {
    let calls = Calls()
    let runner = AgentProcessRunner { arguments, _, _ in
      calls.arguments.append(arguments)
      return .init(output: Self.failedTests, status: 1, seconds: 2)
    }
    let selection = AgentTestSelection(rules: [.init("Sources/Storybook/", ["^StorybookTests\\."])])
    let outcome = try await XCTUnwrapAsync(await AgentDevTools.call(
      "run_tests", ["affected": true], root: root, defaultProduct: "Storybook", selection: selection,
      edited: ["Sources/Storybook/A.swift", "Tests/StorybookTests/B.swift"], turn: turn(), run: runner))
    XCTAssertEqual(calls.arguments, [["swift", "test", "--filter", "^StorybookTests\\."]])
    XCTAssertTrue(outcome.isError)
    XCTAssertEqual(outcome.summary, "2 of 171 failed")

    let none = try await XCTUnwrapAsync(await AgentDevTools.call(
      "run_tests", ["affected": true], root: root, defaultProduct: "Storybook", selection: selection, edited: [], turn: turn(), run: runner))
    XCTAssertTrue(none.recordText.contains("edited no files"))
    XCTAssertEqual(calls.arguments.count, 1, "nothing ran")
  }

  func testBuildRefusesAProductThatIsNotAName() async throws {
    let runner = AgentProcessRunner { _, _, _ in .init(output: "", status: 0, seconds: 0) }
    let outcome = try await XCTUnwrapAsync(await AgentDevTools.call(
      "build", ["product": "Storybook; rm -rf ~"], root: root, defaultProduct: "Storybook", selection: .init(rules: []),
      edited: [], turn: turn(), run: runner))
    XCTAssertTrue(outcome.isError)
    let ok = try await XCTUnwrapAsync(await AgentDevTools.call(
      "build", [:], root: root, defaultProduct: "Storybook", selection: .init(rules: []), edited: [], turn: turn(), run: runner))
    XCTAssertFalse(ok.isError)
    XCTAssertEqual(ok.summary, "Storybook: built")
  }

  func testStopEndsALongRun() async throws {
    let turn = turn()
    let runner = AgentProcessRunner.swift
    turn.isStopping = true
    let outcome = try await XCTUnwrapAsync(await AgentDevTools.call(
      "run_tests", ["filter": "Nothing"], root: FileManager.default.temporaryDirectory, defaultProduct: "X", selection: .init(rules: []),
      edited: [], turn: turn, run: AgentProcessRunner { _, folder, stopped in
        // `sleep 30` stands in for a long test run; the stop flag ends it within a poll.
        await runner.run(["sleep", "30"], folder, stopped)
      }))
    XCTAssertEqual(outcome.summary, "stopped")
  }

  private func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    try XCTUnwrap(value, file: file, line: line)
  }
}
