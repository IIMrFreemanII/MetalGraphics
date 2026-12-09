import CoreGraphics
import Foundation
import ImageIO
import MetalGraphicsAutomation
@testable import ImmediateStorybook
@testable import ImmediateUI
import XCTest

/// How far each component's first-story golden is from the retained Storybook's golden of the
/// same component, light and dark. A report, never a failure: the two UIs are written apart and
/// differ by a few pixels of text and edge rounding. `WRITE_COMPARISON=1 swift test --filter
/// GoldenComparisonTests` rewrites `docs/ImmediateStorybookComparison.md`; without it the test
/// computes the table and prints one summary line.
final class GoldenComparisonTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  private static let retainedDirectory = root.appendingPathComponent("Tests/StorybookTests/__Snapshots__/ComponentGoldenTests")
  private static let immediateDirectory = root.appendingPathComponent("Tests/ImmediateStorybookTests/__Snapshots__")

  /// Channel delta past which a pixel counts as different.
  static let tolerance = 32
  /// How far the two content boxes' sides may be from each other, as a share, to be compared.
  static let sizeSlack = 0.25

  // MARK: Pixels

  /// The share of the retained content box's pixels that differ from the immediate content, scaled
  /// (nearest pixel) to that box; nil, with a note, when the boxes are not alike in size. The
  /// comparison is the shared `ImageComparison` (the MCP server's and any in-app tool's).
  private static func compare(immediate: URL, retained: URL) -> (share: Double?, note: String) {
    let options = ImageComparison.Options(tolerance: Double(tolerance), mode: .content(sizeSlack: sizeSlack))
    do {
      let result = try ImageComparison.compare(actual: immediate, reference: retained, options: options)
      return (result.share, result.note)
    } catch ImageComparison.Failure.undecodable(let name) {
      return (nil, name == immediate.path ? "no immediate golden" : "no retained golden")
    } catch {
      return (nil, "\(error)")
    }
  }

  // MARK: Goldens

  /// The immediate golden of a component's first story: every group test names them their own way
  /// (`ButtonLight`, `Alert-light`), in a directory per test class.
  private static func immediateGolden(_ component: String, dark: Bool) -> URL? {
    let look = dark ? "Dark" : "Light"
    let names = ["\(component)\(look).png", "\(component)-\(look.lowercased()).png"]
    let directories = (try? FileManager.default.contentsOfDirectory(at: immediateDirectory, includingPropertiesForKeys: nil)) ?? []
    for directory in directories.sorted(by: { $0.path < $1.path }) {
      for name in names {
        let url = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) { return url }
      }
    }
    return nil
  }

  private static func retainedGolden(group: String, component: String, dark: Bool) -> URL {
    retainedDirectory.appendingPathComponent("\(group)-\(component)-\(dark ? "dark" : "light").png")
  }

  private static func string(_ text: ImText) -> String {
    guard let pointer = text.pointer else { return "" }
    return String(decoding: UnsafeBufferPointer(start: pointer, count: Int(text.length)), as: UTF8.self)
  }

  private struct Row {
    var component: String
    var group: String
    var light: Double?
    var dark: Double?
    var note: String

    var worst: Double { max(self.light ?? -1, self.dark ?? -1) }
  }

  func testWriteTheComparisonReport() throws {
    XCTAssertTrue(FileManager.default.fileExists(atPath: Self.retainedDirectory.path), "the retained goldens: \(Self.retainedDirectory.path)")
    let catalog = Catalog.shared
    var rows: [Row] = []
    for (i, record) in catalog.components.enumerated() {
      let name = catalog.componentNames[i], group = Self.string(record.group.title)
      var row = Row(component: name, group: group, light: nil, dark: nil, note: "")
      var notes: [String] = []
      for dark in [false, true] {
        guard let immediate = Self.immediateGolden(name, dark: dark) else {
          notes.append("no immediate \(dark ? "dark" : "light") golden")
          continue
        }
        let retained = Self.retainedGolden(group: group, component: name, dark: dark)
        guard FileManager.default.fileExists(atPath: retained.path) else {
          notes.append("no retained \(dark ? "dark" : "light") golden")
          continue
        }
        let result = Self.compare(immediate: immediate, retained: retained)
        if dark { row.dark = result.share } else { row.light = result.share }
        if !result.note.isEmpty { notes.append("\(dark ? "dark" : "light"): \(result.note)") }
      }
      row.note = notes.joined(separator: "; ")
      rows.append(row)
    }
    XCTAssertEqual(rows.count, catalog.components.count)
    rows.sort { ($0.worst, $1.component) > ($1.worst, $0.component) }

    let compared = rows.filter { $0.light != nil || $0.dark != nil }
    let shares = compared.flatMap { [$0.light, $0.dark].compactMap { $0 } }
    let mean = shares.isEmpty ? 0 : shares.reduce(0, +) / Double(shares.count)
    print(String(
      format: "GoldenComparisonTests: %d of %d components compared (%d images), mean %.1f%% of pixels differ, %d without a comparable size",
      compared.count, rows.count, shares.count, mean, rows.filter { $0.note.contains("size differs") }.count))

    guard ProcessInfo.processInfo.environment["WRITE_COMPARISON"] == "1" else { return }
    func cell(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "-" }
    var text = """
      # Immediate Storybook against the retained one

      How far each component's golden in the immediate Storybook is from the retained Storybook's
      golden for the same component (its first story), light and dark. Generated by
      `GoldenComparisonTests` (`WRITE_COMPARISON=1 swift test --filter GoldenComparisonTests`); it is
      a report, never a test failure.

      **Method.** Each golden is read as sRGB. The margin around the content is trimmed (the
      content box is every pixel that differs from the image's commonest colour by more than 8
      in a channel, bar the outer two pixels), the immediate content box is scaled (nearest pixel) to the retained one's size
      when both sides are within 25 % of it, and the table gives the share of pixels, over the
      retained box, whose largest channel delta is over 32. Boxes further apart in size are not
      compared (`size differs`). The immediate goldens are the canvas, the retained ones the story
      with a margin for its shadow, so a shadow or a canvas colour that differs moves a box;
      small shares are text and edge antialiasing, large ones a real difference or a different
      layout. Sorted worst first.

      | Component | Group | light % | dark % | note |
      |---|---|---|---|---|

      """
    for row in rows {
      text += "| \(row.component) | \(row.group) | \(cell(row.light)) | \(cell(row.dark)) | \(row.note) |\n"
    }
    text += String(
      format: "\n%d of %d components compared in at least one look; the mean over %d compared images is %.1f %%.\n",
      compared.count, rows.count, shares.count, mean)
    try text.write(to: Self.root.appendingPathComponent("docs/ImmediateStorybookComparison.md"), atomically: true, encoding: .utf8)
  }
}
