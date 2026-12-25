import Foundation
import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd

/// A setting of a step that a slider on the outside turns.
public struct SettingPlace: Codable, Hashable, Sendable {
  public var node, setting: String
  /// "x", "y" or "z" for one number of three; nil for the whole value.
  public var part: String?
  /// A number is set to so many times the slider and so much more: the wall inside follows the outside.
  public var times, plus: Double

  public init(_ node: String, _ setting: String, part: String? = nil, times: Double = 1, plus: Double = 0) {
    self.node = node
    self.setting = setting
    self.part = part
    self.times = times
    self.plus = plus
  }

  private enum Key: String, CodingKey { case node, setting, part, times, plus }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    node = try values.decode(String.self, forKey: .node)
    setting = try values.decode(String.self, forKey: .setting)
    part = try values.decodeIfPresent(String.self, forKey: .part)
    times = try values.decodeIfPresent(Double.self, forKey: .times) ?? 1
    plus = try values.decodeIfPresent(Double.self, forKey: .plus) ?? 0
  }
  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(node, forKey: .node)
    try values.encode(setting, forKey: .setting)
    try values.encodeIfPresent(part, forKey: .part)
    if times != 1 { try values.encode(times, forKey: .times) }
    if plus != 0 { try values.encode(plus, forKey: .plus) }
  }

  public func isAt(_ node: String, _ setting: String, _ part: String? = nil) -> Bool { self.node == node && self.setting == setting && self.part == part }
}

/// A setting of the steps with a name of its own, turned from the outside.
public struct OutsideSetting: Codable, Equatable, Sendable {
  public var name: String
  /// Where it goes. The value is what the first place has.
  public internal(set) var places: [SettingPlace]
  /// What it was when it was put outside.
  public internal(set) var standard: WiredValue
}

/// The file that steps came from.
public struct OperationsAsset: Codable, Equatable, Sendable {
  public let id: UUID
  public var name: String
  public init(id: UUID = UUID(), name: String) {
    self.id = id
    self.name = name
  }
}

extension ObjectOperations {
  private static let axes = ["x": 0, "y": 1, "z": 2]
  public static let mostOutside = 64

  private func value(at place: SettingPlace) throws -> WiredValue {
    let value = try graph.value(place.node, place.setting)
    guard let part = place.part else { return value }
    guard let k = Self.axes[part], case .vector(let vector) = value else { throw WiredError("\"\(place.setting)\" has no \"\(part)\".") }
    return .number(vector[k])
  }

  /// The value of a slider: what its first place has.
  public func value(outside name: String) throws -> WiredValue {
    let one = try found(name), place = one.places[0], value = try value(at: place)
    guard case .number(let number) = value else { return value }
    return .number(Self.even((number - place.plus) / place.times))
  }

  /// Without the last few bits, that turning and turning back leaves behind.
  private static func even(_ number: Double) -> Double {
    guard number != 0, number.isFinite else { return number }
    let scale = pow(10, 12 - ceil(log10(abs(number))))
    let round = (number * scale).rounded() / scale
    return round.isFinite ? round : number
  }

  private func found(_ name: String) throws -> OutsideSetting {
    guard let one = outside.first(where: { $0.name == name }) else { throw WiredError("There is no parameter \"\(name)\".") }
    return one
  }

  /// The slider that turns this setting, or a part of it.
  public func outside(at node: String, _ setting: String, _ part: String? = nil) -> OutsideSetting? {
    outside.first { $0.places.contains { $0.isAt(node, setting, part) } }
  }

  /// The setting that a slider turns: its range and unit, those of one number where the place is part of three.
  public func setting(of outside: OutsideSetting) throws -> WiredSetting {
    let place = outside.places[0]
    guard let node = graph.node(place.node) else { throw WiredError("There is no node \"\(place.node)\".") }
    let setting = try node.kind.definition.setting(place.setting)
    let kind: WiredSetting.Kind = switch setting.kind {
    case .vector(let range, let unit) where place.part != nil: .number(range, unit: unit)
    case .counts(let range) where place.part != nil: .whole(range)
    default: setting.kind
    }
    return WiredSetting(outside.name, outside.name, kind, outside.standard, setting.help)
  }

  /// Puts a setting outside under a name. With the name of one that is there it follows that one: where `times` is not said, by the same
  /// distance as now, so nothing changes until the slider does.
  public mutating func expose(_ node: String, _ setting: String, part: String? = nil, as name: String, times: Double? = nil, plus: Double? = nil) throws {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.utf8.count <= 40 else { throw WiredError("A parameter needs a name of up to 40 letters.") }
    if let old = outside(at: node, setting, part) { throw WiredError("This is \"\(old.name)\" outside already.") }
    var place = SettingPlace(node, setting, part: part)
    let here = try value(at: place), kind = try graph.node(node)?.kind.definition.setting(setting).kind
    if kind == .words { throw WiredError("What is picked by hand cannot be set from outside.") }
    guard outside.allSatisfy({ one in !one.places.contains { $0.node == node && $0.setting == setting && ($0.part == nil) != (part == nil) } }) else {
      throw WiredError("A part of this is outside already.")
    }
    if let times { guard times != 0, times.isFinite else { throw WiredError("Times cannot be 0.") } }
    guard let index = outside.firstIndex(where: { $0.name == name }) else {
      guard outside.count < Self.mostOutside else { throw WiredError("There are at most \(Self.mostOutside) parameters.") }
      place.times = times ?? 1
      place.plus = plus ?? 0
      var next = self
      next.outside.append(OutsideSetting(name: name, places: [place], standard: here))
      next.outside[next.outside.count - 1].standard = try next.value(outside: name)
      self = next
      return
    }
    let value = try value(outside: name)
    var next = self
    switch (value, here) {
    case (.number(let outer), .number(let inner)):
      place.times = times ?? 1
      place.plus = plus ?? (times == nil ? Self.even(inner - outer) : 0)
    case (.text, .text), (.flag, .flag), (.vector, .vector), (.numbers, .numbers):
      guard times == nil, plus == nil else { throw WiredError("Only a number can be so many times another.") }
    default: throw WiredError("\"\(name)\" is another sort of value.")
    }
    next.outside[index].places.append(place)
    try next.set(outside: name, value)
    self = next
  }

  /// Turns a slider: every place that follows it is set.
  public mutating func set(outside name: String, _ value: WiredValue) throws {
    var graph = graph
    for place in try found(name).places {
      var value = value
      if case .number(let number) = value {
        let made = number * place.times + place.plus
        value = .number(place.times == 1 && place.plus == 0 ? number : Self.even(made))
      }
      if let part = place.part {
        guard case .number(let number) = value, case .vector(var vector) = try graph.value(place.node, place.setting) else { throw WiredError("\"\(name)\" takes a number.") }
        vector[Self.axes[part] ?? 0] = number
        value = .vector(vector)
      }
      try graph.set(place.node, place.setting, value)
    }
    self.graph = graph
  }

  /// Sets a step's setting; when a slider turns it, the slider and all that follow it go along.
  public mutating func set(_ node: String, _ setting: String, _ value: WiredValue) throws {
    var next = self
    func turned(_ place: SettingPlace, _ number: Double) -> WiredValue { .number(Self.even((number - place.plus) / place.times)) }
    if let one = outside(at: node, setting), let place = one.places.first(where: { $0.isAt(node, setting) }) {
      // Says what is wrong in the words of the step, not of what follows it.
      try next.graph.set(node, setting, value)
      if case .number(let number) = value { try next.set(outside: one.name, turned(place, number)) } else { try next.set(outside: one.name, value) }
    } else {
      let before = try graph.value(node, setting)
      try next.graph.set(node, setting, value)
      if case .vector(let old) = before, case .vector(let new) = value {
        for (part, k) in Self.axes.sorted(by: { $0.key < $1.key }) where old[k] != new[k] {
          guard let one = outside(at: node, setting, part), let place = one.places.first(where: { $0.isAt(node, setting, part) }) else { continue }
          try next.set(outside: one.name, turned(place, new[k]))
        }
      }
    }
    self = next
  }

  /// Takes a slider away; the steps keep their values.
  public mutating func takeBack(_ name: String) throws {
    _ = try found(name)
    outside.removeAll { $0.name == name }
  }
  /// Takes one setting from the slider that turns it. The last one takes the slider with it.
  public mutating func takeBack(_ node: String, _ setting: String, part: String? = nil) throws {
    guard let index = outside.firstIndex(where: { $0.places.contains { $0.isAt(node, setting, part) } }) else { throw WiredError("This is not outside.") }
    // Another place is the first then: the slider stays where it is, whatever that one adds.
    outside[index].places.removeAll { $0.isAt(node, setting, part) }
    if outside[index].places.isEmpty { outside.remove(at: index) }
  }

  public mutating func rename(outside name: String, _ new: String) throws {
    let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try found(name)
    guard !new.isEmpty, new.utf8.count <= 40 else { throw WiredError("A parameter needs a name of up to 40 letters.") }
    guard new == name || !outside.contains(where: { $0.name == new }) else { throw WiredError("There is a parameter \"\(new)\" already.") }
    outside[outside.firstIndex { $0.name == name }!].name = new
  }

  /// Takes over the steps of another object that shares them, and keeps what its own sliders say.
  public mutating func take(stepsOf other: ObjectOperations) {
    var next = other
    next.start = start
    for one in outside {
      guard next.outside.contains(where: { $0.name == one.name }), let value = try? value(outside: one.name) else { continue }
      try? next.set(outside: one.name, value)
    }
    self = next
  }

  mutating func forgetLost() {
    let ids = Set(graph.nodes.map(\.id))
    guard outside.contains(where: { $0.places.contains { !ids.contains($0.node) } }) else { return }
    for i in outside.indices { outside[i].places.removeAll { !ids.contains($0.node) } }
    outside.removeAll(where: \.places.isEmpty)
  }

  func checkOutside() throws {
    guard outside.count <= Self.mostOutside, Set(outside.map(\.name)).count == outside.count else { throw WiredError("Two parameters have the same name.") }
    var all: Set<String> = []
    for one in outside {
      guard !one.places.isEmpty else { throw WiredError("\"\(one.name)\" sets nothing.") }
      for place in one.places {
        guard place.times != 0, place.times.isFinite, place.plus.isFinite else { throw WiredError("\"\(one.name)\" cannot be worked out.") }
        guard all.insert("\(place.node)\n\(place.setting)\n\(place.part ?? "")").inserted else { throw WiredError("Two parameters set the same.") }
        _ = try value(at: place)
      }
    }
  }
}
