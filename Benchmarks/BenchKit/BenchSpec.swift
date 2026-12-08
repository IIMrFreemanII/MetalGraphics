import Foundation

/// The sizes, speeds and data every scenario uses, so the two apps draw the same thing. Both read
/// these instead of writing numbers of their own.
public enum BenchSpec {
  /// Every window's content size, in points.
  public static let windowWidth: Double = 960
  public static let windowHeight: Double = 680

  /// The driver's rate: one step per tick, 60 a second, as MetalGraphics' display link.
  public static let ticksPerSecond: Double = 60

  // MARK: Rows (s1, s2, s4, s5)

  public static let rowHeight: Double = 22
  public static let fontSize: Double = 13
  public static let swatchSize: Double = 12
  public static let rowSpacing: Double = 8
  /// Space around the content, every side.
  public static let padding: Double = 16

  // MARK: s2 / s8: redraw

  /// Static labels per stress row, each 100 pt wide.
  public static let labelsPerRow = 8
  public static let labelWidth: Double = 100
  /// The dot (12 pt circle) slides this far and back, once per `dotPeriod`.
  public static let dotTravel: Double = 300
  public static let dotPeriod: Double = 1
  /// The bar (8 pt high) grows from 0 to `barMaxWidth` and back, once per `barPeriod`.
  public static let barMaxWidth: Double = 300
  public static let barPeriod: Double = 1.5

  // MARK: s3: animations

  /// Squares this size, in a grid with `shapeSpacing` between them, filling the window's width.
  public static let shapeSize: Double = 16
  public static let shapeSpacing: Double = 6
  /// Each square moves this far down and back, and fades between two colours.
  public static let shapeTravel: Double = 8
  /// Square `i` takes `shapePeriod(i)` seconds one way, so they do not move in step.
  public static func shapePeriod(_ index: Int) -> Double { 0.8 + Double(index % 5) * 0.1 }

  // MARK: s4: scroll

  /// The driver scrolls this far a tick (1200 pt/s), down to the end, then back up.
  public static let scrollStep: Double = 20

  /// Where the driver's scroll is after `tick` steps through content `contentHeight` high in a
  /// viewport `viewportHeight` high: down at `scrollStep` a tick, then up, then down again.
  public static func scrollOffset(tick: Int, contentHeight: Double, viewportHeight: Double) -> Double {
    let range = max(contentHeight - viewportHeight, 0)
    guard range > 0 else { return 0 }
    let travelled = Double(tick) * scrollStep
    let phase = travelled.truncatingRemainder(dividingBy: 2 * range)
    return phase <= range ? phase : 2 * range - phase
  }

  // MARK: s7: resize

  /// The window's width swings between these, once each way per `resizePeriod`; its height stays.
  public static let resizeMinWidth: Double = 600
  public static let resizeMaxWidth: Double = 1200
  public static let resizePeriod: Double = 4

  /// The window's width after `tick` steps: a smooth swing between the two widths.
  public static func resizeWidth(tick: Int) -> Double {
    let t = Double(tick) / ticksPerSecond
    let phase = 0.5 - 0.5 * cos(2 * Double.pi * t / resizePeriod)
    return resizeMinWidth + (resizeMaxWidth - resizeMinWidth) * phase
  }

  // MARK: s9: glass

  public static let panelWidth: Double = 200
  public static let panelHeight: Double = 120
  public static let panelCornerRadius: Double = 16
  /// The stripes behind the panels: 24 pt bands, moving right at 60 pt/s.
  public static let stripeWidth: Double = 24
  public static let stripeSpeed: Double = 60

  // MARK: s10: rich rows

  /// A row's card: this high, `richSpacing` apart, its content inset `richInset` on each side.
  public static let richRowHeight: Double = 36
  public static let richSpacing: Double = 8
  public static let richInset: Double = 10
  public static let richCornerRadius: Double = 8
  /// The card's soft shadow.
  public static let richShadowRadius: Double = 4
  public static let richShadowY: Double = 2
  /// The chevron's box, in points.
  public static let richIconSize: Double = 12
  /// One row in `richFlipFraction` flips its icon every `richFlipPeriod` seconds.
  public static let richFlipFraction = 10
  public static let richFlipPeriod: Double = 1
  /// A row is removed and another inserted every `richEditPeriod` seconds, each moving and fading
  /// over `richTransition` seconds.
  public static let richEditPeriod: Double = 0.5
  public static let richTransition: Double = 0.25

  /// Whether the driver edits the rich list at `tick`.
  public static func richEdits(tick: Int) -> Bool { tick % Int(richEditPeriod * ticksPerSecond) == 0 }

  /// The flip second the driver is in at `tick` (0 before the first flip).
  public static func richSecond(tick: Int) -> Int { tick / Int(richFlipPeriod * ticksPerSecond) }

  /// Whether row `id`'s icon is active after `second` flips-seconds: the rows whose id has the
  /// remainder `second % richFlipFraction` flip at each second, so each row flips every ten.
  public static func richActive(id: Int, second: Int) -> Bool {
    let r = id % richFlipFraction
    let flips = r == 0 ? second / richFlipFraction : (second >= r ? (second - r) / richFlipFraction + 1 : 0)
    return flips % 2 == 1
  }
}

/// One row of the row scenarios.
public struct BenchRow: Identifiable, Hashable, Sendable {
  public let id: Int
  public let title: String
  public let detail: String
  /// The swatch's colour: see `BenchData.color`.
  public let hue: Double
}

/// A colour as red, green, blue in 0...1.
public struct BenchColor: Hashable, Sendable {
  public let red: Double
  public let green: Double
  public let blue: Double
}

/// A section of the resize scenario's form.
public struct BenchFormSection: Identifiable, Hashable, Sendable {
  public struct Field: Identifiable, Hashable, Sendable {
    public let id: Int
    public let label: String
    public let value: String
    /// A sentence long enough to wrap at the narrower widths.
    public let hint: String
  }

  public let id: Int
  public let title: String
  public let fields: [Field]
}

/// Deterministic data: the same seed gives both apps the same rows, words and edits.
public enum BenchData {
  private static let words = [
    "amber", "basil", "cedar", "delta", "ember", "fjord", "garnet", "harbor", "indigo", "juniper",
    "kelp", "lumen", "maple", "nectar", "onyx", "pepper", "quartz", "russet", "sable", "tundra",
    "umber", "velvet", "willow", "xenon", "yarrow", "zephyr",
  ]

  /// `count` rows, ids 0..<count.
  public static func rows(_ count: Int, seed: UInt64 = 42) -> [BenchRow] {
    var random = SeededRandom(seed: seed)
    return (0..<count).map { row(id: $0, random: &random) }
  }

  /// A row with `id`, its words drawn from `random`.
  public static func row(id: Int, random: inout SeededRandom) -> BenchRow {
    let detail = (0..<3).map { _ in words[random.next(below: words.count)] }.joined(separator: " ")
    return BenchRow(id: id, title: "Row \(id)", detail: detail, hue: Double(id % 360) / 360)
  }

  /// A fully saturated, fairly light colour for `hue` in 0...1.
  public static func color(hue: Double) -> BenchColor {
    let h = (hue - floor(hue)) * 6
    let x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
    let (r, g, b): (Double, Double, Double) =
      switch Int(h) {
      case 0: (1, x, 0)
      case 1: (x, 1, 0)
      case 2: (0, 1, x)
      case 3: (0, x, 1)
      case 4: (x, 0, 1)
      default: (1, 0, x)
      }
    // Mix towards grey so text stays readable next to it.
    return BenchColor(red: 0.25 + 0.6 * r, green: 0.25 + 0.6 * g, blue: 0.25 + 0.6 * b)
  }

  /// The text of static label `column` in stress row `row` (s2).
  public static func label(row: Int, column: Int) -> String { "R\(row) C\(column)" }

  /// The resize form: sections of 8 fields until about `elements` elements (a field is a label,
  /// a value and a hint: three; a section title one more).
  public static func form(elements: Int) -> [BenchFormSection] {
    var random = SeededRandom(seed: 7)
    var sections: [BenchFormSection] = []
    var count = 0
    var fieldID = 0
    while count < max(elements, 1) {
      var fields: [BenchFormSection.Field] = []
      for _ in 0..<8 {
        let words = (0..<12).map { _ in Self.words[random.next(below: Self.words.count)] }
        fields.append(.init(
          id: fieldID, label: "Field \(fieldID)", value: words[0].capitalized,
          hint: words.joined(separator: " ")
        ))
        fieldID += 1
      }
      sections.append(.init(id: sections.count, title: "Section \(sections.count + 1)", fields: fields))
      count += 1 + fields.count * 3
    }
    return sections
  }
}

/// SplitMix64: small, fast, and the same everywhere.
public struct SeededRandom: Sendable {
  private var state: UInt64

  public init(seed: UInt64) { self.state = seed }

  public mutating func next() -> UInt64 {
    self.state &+= 0x9E37_79B9_7F4A_7C15
    var z = self.state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  /// A number in 0..<bound; 0 when bound is 0.
  public mutating func next(below bound: Int) -> Int {
    guard bound > 0 else { return 0 }
    return Int(self.next() % UInt64(bound))
  }
}

/// The edits of the edits scenario (s5), one per tick, the same in both apps. Inserts and removes
/// alternate so the list keeps about its first size; every third edit moves a row.
public struct EditScript: Sendable {
  public enum Edit: Equatable, Sendable {
    case insert(BenchRow, at: Int)
    case remove(at: Int)
    case move(from: Int, to: Int)
  }

  private var random = SeededRandom(seed: 99)
  private var nextID: Int
  private var tick = 0

  /// Edits a list that starts as `BenchData.rows(initialCount)`.
  public init(initialCount: Int) { self.nextID = initialCount }

  /// The next edit for a list of `count` rows.
  public mutating func next(count: Int) -> Edit {
    defer { self.tick += 1 }
    switch self.tick % 3 {
    case 0:
      let row = BenchData.row(id: self.nextID, random: &self.random)
      self.nextID += 1
      return .insert(row, at: self.random.next(below: count + 1))
    case 1 where count > 0:
      return .remove(at: self.random.next(below: count))
    default:
      guard count > 1 else {
        let row = BenchData.row(id: self.nextID, random: &self.random)
        self.nextID += 1
        return .insert(row, at: 0)
      }
      return .move(from: self.random.next(below: count), to: self.random.next(below: count))
    }
  }
}

extension Array where Element == BenchRow {
  /// Applies `edit`, as both apps do to their own copy.
  public mutating func apply(_ edit: EditScript.Edit) {
    switch edit {
    case .insert(let row, let index): self.insert(row, at: Swift.min(index, self.count))
    case .remove(let index): if index < self.count { self.remove(at: index) }
    case .move(let from, let to):
      guard from < self.count, to < self.count, from != to else { return }
      let row = self.remove(at: from)
      self.insert(row, at: to)
    }
  }
}

/// The edits of the rich scenario (s10), one per `BenchSpec.richEditPeriod`, the same in every
/// app: one row removed and one inserted at seeded positions, so the list keeps its size.
public struct RichScript: Sendable {
  public struct Edit: Sendable {
    public let remove: Int
    public let row: BenchRow
    /// The insert's index, in the list after the removal.
    public let insert: Int
  }

  private var random = SeededRandom(seed: 1010)
  private var nextID: Int

  /// Edits a list that starts as `BenchData.rows(initialCount)`.
  public init(initialCount: Int) { self.nextID = initialCount }

  /// The next edit for a list of `count` rows.
  public mutating func next(count: Int) -> Edit {
    let remove = self.random.next(below: count)
    let row = BenchData.row(id: self.nextID, random: &self.random)
    self.nextID += 1
    return Edit(remove: remove, row: row, insert: self.random.next(below: count))
  }
}

extension Array where Element == BenchRow {
  /// Applies a rich edit to this copy of the list.
  public mutating func apply(_ edit: RichScript.Edit) {
    if edit.remove < self.count { self.remove(at: edit.remove) }
    self.insert(edit.row, at: Swift.min(edit.insert, self.count))
  }
}
