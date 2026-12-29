import Foundation
import simd

/// What is wrong with a graph, in words for the person who made it.
public struct WiredError: LocalizedError, Equatable, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}

/// The kinds of node a graph may hold, one enum for each sort of graph. Its raw values are what files and commands say.
public protocol WiredKind: RawRepresentable, CaseIterable, Hashable, Sendable where RawValue == String {
  /// What a wire can carry.
  associatedtype Cargo: RawRepresentable, Hashable, Sendable where Cargo.RawValue == String
  /// How the kinds are sorted in a menu.
  associatedtype Group: Hashable, Sendable
  /// The graph as a sentence begins with it: "A geometry graph".
  static var whole: String { get }
  static var mostNodes: Int { get }
  /// Kinds that a graph has exactly one of.
  static var single: Set<Self> { get }
  /// Kinds of which a graph has exactly one node, of one of them.
  static var oneOf: Set<Self> { get }
  /// Whether a node can have a name of its own and be left out. Where not, a file that says so is not listened to.
  static var canSwitchOff: Bool { get }
  var definition: WiredDefinition<Self> { get }
}

extension WiredKind {
  public static var canSwitchOff: Bool { true }
  public static var oneOf: Set<Self> { [] }
}

/// A place on a node where a wire starts or ends.
public struct WiredSocket<Cargo: RawRepresentable & Hashable & Sendable>: Equatable, Sendable where Cargo.RawValue == String {
  public let name, label: String
  public let cargo: Cargo
  /// Takes several wires.
  public let many: Bool
  public init(_ name: String, _ label: String, _ cargo: Cargo, many: Bool = false) {
    self.name = name
    self.label = label
    self.cargo = cargo
    self.many = many
  }
}

/// The value of a setting. Written to JSON as itself: a number, three numbers, a word, true or false, a list.
public enum WiredValue: Codable, Hashable, Sendable {
  case number(Double), vector(SIMD3<Double>), text(String), flag(Bool), numbers([Double]), words([String])

  public init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if let flag = try? value.decode(Bool.self) {
      self = .flag(flag)
    } else if let number = try? value.decode(Double.self) {
      self = .number(number)
    } else if let text = try? value.decode(String.self) {
      self = .text(text)
    } else if let words = try? value.decode([String].self) {
      self = .words(words)
    } else if let numbers = try? value.decode([Double].self) {
      self = numbers.count == 3 ? .vector(SIMD3(numbers[0], numbers[1], numbers[2])) : .numbers(numbers)
    } else {
      throw WiredError("A setting is a number, a word, true or false, or a list of numbers or words.")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .number(let number): try value.encode(number)
    case .vector(let vector): try value.encode([vector.x, vector.y, vector.z])
    case .text(let text): try value.encode(text)
    case .flag(let flag): try value.encode(flag)
    case .numbers(let numbers): try value.encode(numbers)
    case .words(let words): try value.encode(words)
    }
  }
}

/// Something of a node that a person can turn.
public struct WiredSetting: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// The unit is "" when it has none.
    case number(ClosedRange<Double>, unit: String)
    case whole(ClosedRange<Int>)
    /// The range of each of the three numbers.
    case vector(ClosedRange<Double>, unit: String)
    /// Three whole numbers.
    case counts(ClosedRange<Int>)
    /// Raw words, first letter small.
    case choice([String])
    case flag
    /// A name, "" for none.
    case text
    /// The whole path of a file on this computer, "" for none.
    case file
    /// A line that is worked out, not a name: longer, and shown as code.
    case formula
    /// So many numbers, never three.
    case numbers(Int, ClosedRange<Double>, unit: String)
    /// So many places, at least two: x, y and z of one after the other.
    case places(ClosedRange<Int>, ClosedRange<Double>, unit: String)
    /// Any number of words.
    case words
    /// Three numbers 0...1.
    case color
    /// The id of an object of the scene, "" for none.
    case object
  }
  public let name, label: String
  public let kind: Kind
  public let standard: WiredValue
  /// One sentence for the person who turns it.
  public let help: String
  /// Whether it is one of the few to show where there is no room for all.
  public let isMain: Bool
  /// The unit of its numbers, "" when they have none.
  public var unit: String {
    switch kind {
    case .number(_, let unit), .vector(_, let unit), .numbers(_, _, let unit), .places(_, _, let unit): unit
    case .whole, .counts, .choice, .flag, .text, .file, .formula, .words, .color, .object: ""
    }
  }

  public init(_ name: String, _ label: String, _ kind: Kind, _ standard: WiredValue, main: Bool = false, _ help: String) {
    self.name = name
    self.label = label
    self.kind = kind
    self.standard = standard
    self.help = help
    isMain = main
  }

  /// Throws unless the value is of this setting's kind and in its range.
  public func check(_ value: WiredValue) throws {
    let fits: Bool
    let takes: String
    switch kind {
    case .number(let range, let unit):
      if case .number(let number) = value { fits = range.contains(number) } else { fits = false }
      takes = Self.words(range, unit)
    case .whole(let range):
      if case .number(let number) = value { fits = Self.isWhole(number, in: range) } else { fits = false }
      takes = "a whole number, " + Self.words(range)
    case .vector(let range, let unit):
      if case .vector(let vector) = value { fits = (0..<3).allSatisfy { range.contains(vector[$0]) } } else { fits = false }
      takes = "three numbers, " + Self.words(range, unit)
    case .counts(let range):
      if case .vector(let vector) = value { fits = (0..<3).allSatisfy { Self.isWhole(vector[$0], in: range) } } else { fits = false }
      takes = "three whole numbers, " + Self.words(range)
    case .choice(let words):
      if case .text(let word) = value { fits = words.contains(word) } else { fits = false }
      let quoted = words.map { "\"\($0)\"" }
      takes = quoted.dropLast().joined(separator: ", ") + " or " + (quoted.last ?? "")
    case .flag:
      if case .flag = value { fits = true } else { fits = false }
      takes = "true or false"
    case .text:
      if case .text(let text) = value { fits = text.utf8.count <= 80 } else { fits = false }
      takes = "a name of up to 80 letters"
    case .file:
      if case .text(let text) = value { fits = text.isEmpty || text.hasPrefix("/") && text.utf8.count <= 1000 } else { fits = false }
      takes = "the whole path of a file, or \"\""
    case .formula:
      if case .text(let text) = value { fits = text.utf8.count <= 2000 } else { fits = false }
      takes = "a text of up to 2000 letters"
    case .numbers(let count, let range, let unit):
      if case .numbers(let numbers) = value { fits = numbers.count == count && numbers.allSatisfy(range.contains) } else { fits = false }
      takes = "\(count) numbers, " + Self.words(range, unit)
    case .places(let count, let range, let unit):
      if case .numbers(let numbers) = value { fits = numbers.count % 3 == 0 && count.contains(numbers.count / 3) && numbers.allSatisfy(range.contains) } else { fits = false }
      takes = "x, y and z of \(count.lowerBound) to \(count.upperBound) points, " + Self.words(range, unit)
    case .words:
      // An empty list reads as either.
      if case .words = value { fits = true } else { fits = false }
      takes = "a list of words"
    case .color:
      if case .vector(let vector) = value { fits = (0..<3).allSatisfy { (0.0...1.0).contains(vector[$0]) } } else { fits = false }
      takes = "three numbers, 0 to 1"
    case .object:
      if case .text = value { fits = true } else { fits = false }
      takes = "the id of an object, or \"\""
    }
    guard fits else { throw WiredError("\"\(label)\" takes \(takes).") }
  }

  private static func isWhole(_ number: Double, in range: ClosedRange<Int>) -> Bool { Int(exactly: number).map(range.contains) == true }
  private static func words(_ range: ClosedRange<Int>) -> String { words(Double(range.lowerBound)...Double(range.upperBound), "") }
  private static func words(_ range: ClosedRange<Double>, _ unit: String) -> String {
    let text = String(format: "%g to %g", range.lowerBound, range.upperBound).replacingOccurrences(of: "-", with: "−")
    return unit.isEmpty ? text : "\(text) \(unit)"
  }
}

/// What a kind of node is: its name, its sockets and its settings.
public struct WiredDefinition<Kind: WiredKind>: Sendable {
  public let title: String
  public let group: Kind.Group
  public let inputs, outputs: [WiredSocket<Kind.Cargo>]
  public let settings: [WiredSetting]
  public init(_ title: String, _ group: Kind.Group, inputs: [WiredSocket<Kind.Cargo>] = [], outputs: [WiredSocket<Kind.Cargo>] = [],
              settings: [WiredSetting] = []) {
    self.title = title
    self.group = group
    self.inputs = inputs
    self.outputs = outputs
    self.settings = settings
  }

  public func setting(_ name: String) throws -> WiredSetting {
    guard let setting = settings.first(where: { $0.name == name }) else { throw WiredError("\"\(title)\" has no setting \"\(name)\".") }
    return setting
  }
}
