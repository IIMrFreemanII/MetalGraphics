@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// Word-level highlighting in a diff: which words of a changed line pair are marked, and the
/// runs `DiffView` draws for them.
@MainActor
final class DiffWordTests: XCTestCase {
  private func slice(_ text: String, _ ranges: [Range<Int>]) -> [String] {
    let chars = Array(text)
    return ranges.map { String(chars[$0]) }
  }

  func testAOneWordChangeMarksThatWordOnBothLines() {
    let lines = DiffLine.lines(old: "let value = compute(alpha, beta)", new: "let value = compute(alpha, gamma)")
    let removed = try! XCTUnwrap(lines.first { $0.kind == .removed })
    let added = try! XCTUnwrap(lines.first { $0.kind == .added })
    XCTAssertEqual(slice(removed.text, removed.changes), ["beta"])
    XCTAssertEqual(slice(added.text, added.changes), ["gamma"])
  }

  func testRunsOfTwoPairInOrder() {
    let old = "alpha one\nbeta two\n"
    let new = "alpha 1\nbeta 2\n"
    let lines = DiffLine.lines(old: old, new: new)
    let removed = lines.filter { $0.kind == .removed }
    let added = lines.filter { $0.kind == .added }
    XCTAssertEqual(removed.count, 2)
    XCTAssertEqual(added.count, 2)
    XCTAssertEqual(slice(removed[0].text, removed[0].changes), ["one"])
    XCTAssertEqual(slice(added[0].text, added[0].changes), ["1"])
    XCTAssertEqual(slice(removed[1].text, removed[1].changes), ["two"])
    XCTAssertEqual(slice(added[1].text, added[1].changes), ["2"])
  }

  func testACompleteRewriteGetsNoChanges() {
    let lines = DiffLine.lines(old: "abc def ghi", new: "xyz uvw rst")
    XCTAssertTrue(lines.filter { $0.kind != .hunk }.allSatisfy { $0.changes.isEmpty })
  }

  func testALongLineGetsNoChanges() {
    let base = String(repeating: "word ", count: 100)
    let lines = DiffLine.lines(old: base + "old", new: base + "new")
    XCTAssertEqual(lines.filter { $0.kind == .removed || $0.kind == .added }.count, 2)
    XCTAssertTrue(lines.allSatisfy { $0.changes.isEmpty })
  }

  func testPureInsertionsGetNoChanges() {
    let lines = DiffLine.lines(old: "a\nb", new: "a\nnew line\nb")
    XCTAssertEqual(lines.filter { $0.kind == .added }.count, 1)
    XCTAssertTrue(lines.allSatisfy { $0.changes.isEmpty })
  }

  func testAChangedPairBuildsRowsWithSeveralRuns() {
    let lines = DiffLine.lines(old: "let x = 1\n", new: "let x = 2\n")
    let view = DiffView(title: "F.swift", lines: lines)
    let h = UIHarness(size: float2(500, 300)) { view }
    h.settle()
    let multi = h.all(Text.self).filter { $0.runs.count > 2 }
    XCTAssertEqual(multi.count, 2)
    let changedRuns = multi.flatMap(\.runs).filter { $0.style.weight == .semibold }
    XCTAssertEqual(changedRuns.map(\.string).sorted(), ["1", "2"])
    XCTAssertEqual(Set(changedRuns.compactMap(\.style.foreground)), [.success, .destructive])
    // A context-only or unpaired line keeps one text run after the gutter.
    let plain = DiffView(title: "G", lines: DiffLine.lines(old: "a", new: "a\nb"))
    let p = UIHarness(size: float2(500, 300)) { plain }
    p.settle()
    XCTAssertTrue(p.all(Text.self).allSatisfy { $0.runs.count <= 2 })
  }
}
