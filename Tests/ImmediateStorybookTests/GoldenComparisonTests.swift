import CoreGraphics
import Foundation
import ImageIO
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

  private struct Pixels {
    var width: Int
    var height: Int
    var bytes: [UInt8]

    init?(url: URL) {
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        return nil
      }
      self.width = image.width
      self.height = image.height
      self.bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
      let context = CGContext(
        data: &self.bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    /// The box of what is not the background, taken as the image's commonest colour (a sample of
    /// every seventh pixel), leaving out the outermost two pixels (the window's hairline): the
    /// margins of a crop trimmed away.
    func contentBox() -> (x: Int, y: Int, width: Int, height: Int) {
      var minX = self.width, minY = self.height, maxX = -1, maxY = -1
      self.bytes.withUnsafeBufferPointer { p in
        var counts: [UInt32: Int] = [:]
        for y in stride(from: 0, to: self.height, by: 7) {
          for x in stride(from: 0, to: self.width, by: 7) {
            let i = (y * self.width + x) * 4
            counts[UInt32(p[i]) << 24 | UInt32(p[i + 1]) << 16 | UInt32(p[i + 2]) << 8 | UInt32(p[i + 3]), default: 0] += 1
          }
        }
        let background = counts.max { $0.value < $1.value }?.key ?? 0
        let b0 = Int(background >> 24), b1 = Int((background >> 16) & 255), b2 = Int((background >> 8) & 255), b3 = Int(background & 255)
        let inset = min(2, self.width / 2, self.height / 2)
        for y in inset ..< (self.height - inset) {
          var i = (y * self.width + inset) * 4
          for x in inset ..< (self.width - inset) {
            if abs(Int(p[i]) - b0) > 8 || abs(Int(p[i + 1]) - b1) > 8 || abs(Int(p[i + 2]) - b2) > 8 || abs(Int(p[i + 3]) - b3) > 8 {
              if x < minX { minX = x }
              if x > maxX { maxX = x }
              if y < minY { minY = y }
              maxY = y
            }
            i += 4
          }
        }
      }
      guard maxX >= minX, maxY >= minY else { return (0, 0, self.width, self.height) }
      return (minX, minY, maxX - minX + 1, maxY - minY + 1)
    }
  }

  /// The share of the retained content box's pixels that differ from the immediate content, scaled
  /// (nearest pixel) to that box; nil, with a note, when the boxes are not alike in size.
  private static func compare(immediate: URL, retained: URL) -> (share: Double?, note: String) {
    guard let a = Pixels(url: immediate) else { return (nil, "no immediate golden") }
    guard let b = Pixels(url: retained) else { return (nil, "no retained golden") }
    let boxA = a.contentBox(), boxB = b.contentBox()
    let ratioW = Double(boxA.width) / Double(boxB.width), ratioH = Double(boxA.height) / Double(boxB.height)
    guard abs(ratioW - 1) <= sizeSlack, abs(ratioH - 1) <= sizeSlack else {
      return (nil, "size differs (\(boxA.width)x\(boxA.height) vs \(boxB.width)x\(boxB.height))")
    }
    var differing = 0
    a.bytes.withUnsafeBufferPointer { pa in
      b.bytes.withUnsafeBufferPointer { pb in
        for y in 0 ..< boxB.height {
          let sy = boxA.y + min(boxA.height - 1, y * boxA.height / boxB.height)
          for x in 0 ..< boxB.width {
            let sx = boxA.x + min(boxA.width - 1, x * boxA.width / boxB.width)
            let i = (sy * a.width + sx) * 4, j = ((boxB.y + y) * b.width + boxB.x + x) * 4
            if abs(Int(pa[i]) - Int(pb[j])) > tolerance || abs(Int(pa[i + 1]) - Int(pb[j + 1])) > tolerance
              || abs(Int(pa[i + 2]) - Int(pb[j + 2])) > tolerance
            { differing += 1 }
          }
        }
      }
    }
    return (Double(differing) / Double(boxB.width * boxB.height) * 100, "")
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
