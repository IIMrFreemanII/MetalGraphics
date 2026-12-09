import Foundation
import MetalGraphicsAutomationProtocol
import Synchronization

// MARK: - Refs: a step's result, used by later steps

private let refCounter = Mutex(0)

/// A name for a step's result (`.saved(as:)`), read by later steps: `ball.id` is the `id` field
/// of the saved result, written into the arguments as `"$r1.id"` and resolved when the step runs.
@dynamicMemberLookup
public struct Ref: Sendable, Hashable {
  public let name: String
  /// `Ref()` names itself (`r1`, `r2`…); a name matters only in a JSON scenario.
  public init() { name = "r" + String(refCounter.withLock { $0 += 1; return $0 }) }
  public init(_ name: String) { self.name = name }
  /// The whole saved result.
  public var value: AutomationValue { .string("$" + name) }
  public subscript(dynamicMember member: String) -> AutomationValue { .string("$\(name).\(member)") }
  /// A dotted path into the result: `scene["objects.0.id"]`.
  public subscript(_ path: String) -> AutomationValue { .string("$\(name).\(path)") }
}

extension AutomationValue {
  /// The value at a dotted path (`objects.0.name`), `.null` when it is not there.
  public func at(_ path: String) -> AutomationValue {
    guard !path.isEmpty else { return self }
    var current = self
    for part in path.split(separator: ".") {
      if let index = Int(part), let array = current.array { current = index >= 0 && index < array.count ? array[index] : .null }
      else if part == "count", let array = current.array { current = .number(Double(array.count)) }
      else { current = current[String(part)] }
    }
    return current
  }

  /// `"$r1.id"` strings replaced by what they point at in `refs`, everywhere in the value.
  /// `"$$text"` is the literal `"$text"`.
  public func resolving(_ refs: [String: AutomationValue]) throws -> AutomationValue {
    switch self {
    case .string(let text) where text.hasPrefix("$$"): return .string(String(text.dropFirst()))
    case .string(let text) where text.hasPrefix("$") && text.count > 1:
      let body = text.dropFirst()
      let name = body.prefix { $0 != "." }
      guard let saved = refs[String(name)] else {
        throw SmokeFailure("no saved result named $\(name): save it with .saved(as:) in an earlier step")
      }
      return saved.at(body.count > name.count ? String(body.dropFirst(name.count + 1)) : "")
    case .array(let items): return .array(try items.map { try $0.resolving(refs) })
    case .object(let fields): return .object(try fields.mapValues { try $0.resolving(refs) })
    default: return self
    }
  }

  /// The names of the refs the value reads (`$r1.id` → `r1`).
  var refNames: Set<String> {
    switch self {
    case .string(let text) where text.hasPrefix("$") && !text.hasPrefix("$$") && text.count > 1:
      return [String(text.dropFirst().prefix { $0 != "." })]
    case .array(let items): return items.reduce(into: []) { $0.formUnion($1.refNames) }
    case .object(let fields): return fields.values.reduce(into: []) { $0.formUnion($1.refNames) }
    default: return []
    }
  }

  /// Compact one-line JSON, for messages and logs.
  public var compact: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "\(self)"
  }
}

// MARK: - Expectations on a result

/// A placeholder for a step's result inside `.expect { … }`: `$0.shading == "clay"` builds an
/// expectation, not a `Bool`, so the step stays a value. Deliberately not `Equatable`.
@dynamicMemberLookup
public struct Field: Sendable {
  public let path: String
  public init(_ path: String = "") { self.path = path }
  public subscript(dynamicMember member: String) -> Field { Field(path.isEmpty ? member : path + "." + member) }
  public subscript(index: Int) -> Field { Field(path.isEmpty ? String(index) : path + "." + String(index)) }

  public static func == (field: Field, value: AutomationValue) -> Expectation { Expectation(path: field.path, test: .equals(value)) }
  public static func != (field: Field, value: AutomationValue) -> Expectation { Expectation(path: field.path, test: .notEquals(value)) }
  public static func ≈ (field: Field, value: Double) -> Expectation { Expectation(path: field.path, test: .approximately(value, tolerance: 1e-3)) }
  public func contains(_ value: AutomationValue) -> Expectation { Expectation(path: path, test: .contains(value)) }
  public func doesNotContain(_ value: AutomationValue) -> Expectation { Expectation(path: path, test: .excludes(value)) }
  public func approximately(_ value: Double, tolerance: Double) -> Expectation { Expectation(path: path, test: .approximately(value, tolerance: tolerance)) }
  public func isGreaterThan(_ value: Double) -> Expectation { Expectation(path: path, test: .greaterThan(value)) }
}

infix operator ≈: ComparisonPrecedence

/// One check of a result field, by dotted path.
public struct Expectation: Sendable, Equatable {
  public enum Test: Sendable, Equatable {
    case equals(AutomationValue), notEquals(AutomationValue), contains(AutomationValue), excludes(AutomationValue)
    case approximately(Double, tolerance: Double), greaterThan(Double)
  }
  public var path: String
  public var test: Test

  public init(path: String, test: Test) { self.path = path; self.test = test }

  /// nil when it holds, else what was wrong.
  public func failure(in result: AutomationValue) -> String? {
    let actual = result.at(path)
    let field = path.isEmpty ? "the result" : path
    switch test {
    case .equals(let wanted):
      return actual == wanted ? nil : "\(field) is \(actual.compact), expected \(wanted.compact)"
    case .notEquals(let unwanted):
      return actual != unwanted ? nil : "\(field) is \(actual.compact)"
    case .contains(let item):
      if let array = actual.array, array.contains(item) { return nil }
      if let text = actual.string, let part = item.string, text.contains(part) { return nil }
      return "\(field) (\(actual.compact)) does not contain \(item.compact)"
    case .excludes(let item):
      if let array = actual.array, array.contains(item) { return "\(field) contains \(item.compact)" }
      if let text = actual.string, let part = item.string, text.contains(part) { return "\(field) contains \(item.compact)" }
      return nil
    case .approximately(let wanted, let tolerance):
      guard let number = actual.number else { return "\(field) is \(actual.compact), expected about \(wanted)" }
      return abs(number - wanted) <= tolerance ? nil : "\(field) is \(number), expected \(wanted) ± \(tolerance)"
    case .greaterThan(let bound):
      guard let number = actual.number else { return "\(field) is \(actual.compact), expected > \(bound)" }
      return number > bound ? nil : "\(field) is \(number), expected > \(bound)"
    }
  }

  /// The expectation with `$ref` values replaced by the saved results.
  func resolving(_ refs: [String: AutomationValue]) throws -> Expectation {
    var copy = self
    switch test {
    case .equals(let v): copy.test = .equals(try v.resolving(refs))
    case .notEquals(let v): copy.test = .notEquals(try v.resolving(refs))
    case .contains(let v): copy.test = .contains(try v.resolving(refs))
    case .excludes(let v): copy.test = .excludes(try v.resolving(refs))
    default: break
    }
    return copy
  }

  var json: AutomationValue {
    var object: [String: AutomationValue] = ["path": .string(path)]
    switch test {
    case .equals(let v): object["equals"] = v
    case .notEquals(let v): object["notEquals"] = v
    case .contains(let v): object["contains"] = v
    case .excludes(let v): object["excludes"] = v
    case .approximately(let v, let t): object["approximately"] = .number(v); object["tolerance"] = .number(t)
    case .greaterThan(let v): object["greaterThan"] = .number(v)
    }
    return .object(object)
  }

  init(json: AutomationValue) throws {
    path = json["path"].string ?? ""
    if json.object?["equals"] != nil { test = .equals(json["equals"]) }
    else if json.object?["notEquals"] != nil { test = .notEquals(json["notEquals"]) }
    else if json.object?["contains"] != nil { test = .contains(json["contains"]) }
    else if json.object?["excludes"] != nil { test = .excludes(json["excludes"]) }
    else if let v = json["approximately"].number { test = .approximately(v, tolerance: json["tolerance"].number ?? 1e-3) }
    else if let v = json["greaterThan"].number { test = .greaterThan(v) }
    else { throw SmokeFailure("an expectation needs equals, notEquals, contains, approximately or greaterThan: \(json.compact)") }
  }
}

@resultBuilder
public enum ExpectationBuilder {
  public static func buildExpression(_ expectation: Expectation) -> [Expectation] { [expectation] }
  public static func buildBlock(_ parts: [Expectation]...) -> [Expectation] { parts.flatMap { $0 } }
  public static func buildOptional(_ part: [Expectation]?) -> [Expectation] { part ?? [] }
  public static func buildEither(first: [Expectation]) -> [Expectation] { first }
  public static func buildEither(second: [Expectation]) -> [Expectation] { second }
  public static func buildArray(_ parts: [[Expectation]]) -> [Expectation] { parts.flatMap { $0 } }
}

// MARK: - Conditions: what `Wait`, `Expect` and `.until` look for

/// Something on screen, the app at rest, or a command's result.
public struct Condition: Sendable, Equatable {
  public enum Kind: String, Sendable { case shown, gone, labelContains, idle, command }
  public var kind: Kind
  public var label: String?
  public var type: String?
  /// Fields the element must have (`["selected": true]`).
  public var fields: AutomationValue = .null
  public var command: String?
  public var arguments: AutomationValue = [:]
  public var expectations: [Expectation] = []
  public var timeout: Double?

  /// A visible element with this label (and type).
  public static func shown(_ label: String, type: String? = nil) -> Condition { Condition(kind: .shown, label: label, type: type) }
  /// No visible element with this label (and type).
  public static func gone(_ label: String, type: String? = nil) -> Condition { Condition(kind: .gone, label: label, type: type) }
  public static func hidden(_ label: String, type: String? = nil) -> Condition { gone(label, type: type) }
  /// A visible element whose label contains this text.
  public static func labelContains(_ text: String) -> Condition { Condition(kind: .labelContains, label: text) }
  /// A visible element with these fields: `.element("Move", type: "HittableView", ["selected": true])`.
  public static func element(_ label: String, type: String? = nil, _ fields: AutomationValue) -> Condition {
    Condition(kind: .shown, label: label, type: type, fields: fields)
  }
  /// Nothing left to draw or animate.
  public static var idle: Condition { Condition(kind: .idle) }

  public func timeout(_ seconds: Double) -> Condition { var copy = self; copy.timeout = seconds; return copy }

  /// What the automation host's `wait` and `until` take.
  var hostQuery: AutomationValue {
    var query: [String: AutomationValue] = [:]
    switch kind {
    case .shown, .gone:
      query["label"] = label.map(AutomationValue.string) ?? .null
      if let type { query["type"] = .string(type) }
      if kind == .gone { query["absent"] = true }
      if fields != .null { query["expected"] = fields }
    case .labelContains: query["labelContains"] = label.map(AutomationValue.string) ?? .null
    case .idle: query["idle"] = true
    case .command:
      query["command"] = command.map(AutomationValue.string) ?? .null
      query["arguments"] = arguments
    }
    if let timeout { query["timeout"] = .number(timeout) }
    return .object(query)
  }

  var describe: String {
    switch kind {
    case .shown: fields == .null ? "“\(label ?? "")” shown" : "“\(label ?? "")” with \(fields.compact)"
    case .gone: "“\(label ?? "")” gone"
    case .labelContains: "a label containing “\(label ?? "")”"
    case .idle: "idle"
    case .command: "\(command ?? "") \(expectations.map { $0.json.compact }.joined(separator: ", "))"
    }
  }

  var json: AutomationValue {
    var object: [String: AutomationValue] = [:]
    switch kind {
    case .shown where fields != .null:
      object["element"] = .string(label ?? ""); object["fields"] = fields
    case .shown: object["shown"] = .string(label ?? "")
    case .gone: object["gone"] = .string(label ?? "")
    case .labelContains: object["labelContains"] = .string(label ?? "")
    case .idle: object["idle"] = true
    case .command:
      object["run"] = .string(command ?? "")
      if arguments != [:] { object["arguments"] = arguments }
      if !expectations.isEmpty { object["expect"] = .array(expectations.map(\.json)) }
    }
    if let type { object["type"] = .string(type) }
    if let timeout { object["timeout"] = .number(timeout) }
    return .object(object)
  }

  init(kind: Kind, label: String? = nil, type: String? = nil, fields: AutomationValue = .null) {
    self.kind = kind; self.label = label; self.type = type; self.fields = fields
  }

  init(json: AutomationValue) throws {
    if let label = json["shown"].string { self.init(kind: .shown, label: label) }
    else if let label = json["element"].string { self.init(kind: .shown, label: label, fields: json["fields"]) }
    else if let label = json["gone"].string ?? json["hidden"].string { self.init(kind: .gone, label: label) }
    else if let text = json["labelContains"].string { self.init(kind: .labelContains, label: text) }
    else if json["idle"].bool == true { self.init(kind: .idle) }
    else if let command = json["run"].string {
      self.init(kind: .command)
      self.command = command
      self.arguments = json["arguments"] == .null ? [:] : json["arguments"]
      self.expectations = try (json["expect"].array ?? []).map(Expectation.init(json:))
    } else { throw SmokeFailure("a condition needs shown, element, gone, labelContains, idle or run: \(json.compact)") }
    type = json["type"].string
    timeout = json["timeout"].number
  }
}

// MARK: - Keys

/// `"⌘⇧K"`, `"⌥4"`, `"⌘Z"`, `"escape"`: modifiers as the menu bar writes them, then the key.
struct KeyChord: Sendable, Equatable {
  var key: String
  var modifiers: [String]

  init(_ text: String) {
    var modifiers: [String] = []
    var rest = Substring(text)
    let glyphs: [Character: String] = ["⌘": "command", "⇧": "shift", "⌥": "option", "⌃": "control"]
    while let first = rest.first, let name = glyphs[first] { modifiers.append(name); rest = rest.dropFirst() }
    let names: [String: String] = ["⎋": "escape", "↩": "return", "⇥": "tab", "⌫": "delete", "←": "left", "→": "right", "↑": "up", "↓": "down", "␣": "space"]
    let key = String(rest)
    self.key = names[key] ?? (key.count == 1 ? key.lowercased() : key.lowercased())
    self.modifiers = modifiers
  }

  var text: String {
    let glyphs = ["command": "⌘", "shift": "⇧", "option": "⌥", "control": "⌃"]
    return modifiers.compactMap { glyphs[$0] }.joined() + (key.count == 1 ? key.uppercased() : key)
  }
}

/// A menu path as the menu bar shows it: `"Edit › Undo"` (or `>`).
func menuPath(_ text: String) -> [String] {
  text.split(whereSeparator: { $0 == "›" || $0 == ">" }).map { $0.trimmingCharacters(in: .whitespaces) }
}

// MARK: - Failure

/// A check that did not hold. `message` is what the report prints.
public struct SmokeFailure: Error, CustomStringConvertible, Sendable {
  public var message: String
  public init(_ message: String) { self.message = message }
  public var description: String { message }
}

/// Fails with `message` unless `condition` holds.
public func expect(_ condition: Bool, _ message: @autoclosure () -> String) throws {
  if !condition { throw SmokeFailure(message()) }
}
