import Foundation
@testable import MetalGraphicsAgent
import MetalGraphicsAutomationProtocol
import XCTest

/// The log ring behind `app_logs`: lines joined across writes, the ring's wrap-around, and the
/// tool's `since`, `errors`, `search` and `lines`. The capture itself never starts in tests.
final class AgentLogCaptureTests: XCTestCase {
  func testWritesAreSplitIntoLinesAndAPartialOneWaits() {
    let capture = AgentLogCapture(capacity: 10)
    capture.append("first li")
    capture.append("ne\nsecond\nthi")
    XCTAssertEqual(capture.lines(since: nil).map(\.text), ["first line", "second"])
    capture.append("oops", stream: "stderr")
    capture.append("rd\n", stream: "stdout")
    XCTAssertEqual(capture.lines(since: nil).map(\.text), ["first line", "second", "third"], "each stream keeps its own partial line")
    capture.append("!\n", stream: "stderr")
    XCTAssertEqual(capture.lines(since: nil).last?.text, "oops!")
  }

  func testTheRingKeepsTheNewestLines() {
    let capture = AgentLogCapture(capacity: 5)
    for i in 1...12 { capture.append("line \(i)\n") }
    XCTAssertEqual(capture.lines(since: nil).map(\.text), ["line 8", "line 9", "line 10", "line 11", "line 12"])
    XCTAssertEqual(capture.lines(since: nil, limit: 2).map(\.text), ["line 11", "line 12"])
  }

  func testErrorsSinceAndSearchFilter() {
    let capture = AgentLogCapture()
    let old = Date(timeIntervalSinceNow: -60)
    capture.append("loaded 12 stories\n", date: old)
    capture.append("Fatal error: index out of range\n", date: old)
    let start = Date(timeIntervalSinceNow: -1)
    capture.append("reloaded Button.swift\n")
    capture.append("warning: shader took 40 ms\n", stream: "stderr")
    XCTAssertEqual(capture.lines(since: start).map(\.text), ["reloaded Button.swift", "warning: shader took 40 ms"])
    XCTAssertEqual(capture.lines(since: nil, errors: true).map(\.text), ["Fatal error: index out of range", "warning: shader took 40 ms"])
    XCTAssertEqual(capture.lines(since: nil, search: "BUTTON").map(\.text), ["reloaded Button.swift"])
  }

  func testTheToolReadsSinceTheTurnOrItsLastCall() throws {
    let capture = AgentLogCapture()
    let chat = UUID()
    capture.append("before the turn\n", date: Date(timeIntervalSinceNow: -30))
    let turnStart = Date(timeIntervalSinceNow: -10)
    capture.append("during the turn\n", date: Date(timeIntervalSinceNow: -5))
    let first = try XCTUnwrap(capture.call("app_logs", [:], chatID: chat, turnStart: turnStart))
    XCTAssertTrue(first.recordText.contains("during the turn"))
    XCTAssertFalse(first.recordText.contains("before the turn"))
    XCTAssertEqual(first.summary, "1 line")
    let all = try XCTUnwrap(capture.call("app_logs", ["since": "all"], chatID: chat, turnStart: turnStart))
    XCTAssertTrue(all.recordText.contains("before the turn"))
    let since = try XCTUnwrap(capture.call("app_logs", ["since": "last_call"], chatID: chat, turnStart: turnStart))
    XCTAssertEqual(since.summary, "0 lines", "nothing was printed since the last call")
    capture.append("error: after\n", stream: "stderr")
    let errors = try XCTUnwrap(capture.call("app_logs", ["since": "last_call", "errors": true], chatID: chat, turnStart: turnStart))
    XCTAssertTrue(errors.recordText.contains("! error: after"), errors.recordText)
    XCTAssertNil(capture.call("ui_inspect", [:], chatID: chat, turnStart: turnStart))
    XCTAssertEqual(AgentLogCapture.definition.effect, .readOnly)
  }
}
