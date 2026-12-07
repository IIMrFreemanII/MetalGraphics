import Foundation

public enum AutomationValue: Codable, Sendable, Equatable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
  case object([String: AutomationValue]), array([AutomationValue]), string(String), number(Double), bool(Bool), null
  public init(stringLiteral value: String) { self = .string(value) }
  public init(integerLiteral value: Int) { self = .number(Double(value)) }
  public init(floatLiteral value: Double) { self = .number(value) }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(arrayLiteral elements: AutomationValue...) { self = .array(elements) }
  public init(dictionaryLiteral elements: (String, AutomationValue)...) { self = .object(Dictionary(uniqueKeysWithValues: elements)) }
  public init(nilLiteral: ()) { self = .null }
  public var object: [String: AutomationValue]? { if case .object(let v) = self { v } else { nil } }
  public var array: [AutomationValue]? { if case .array(let v) = self { v } else { nil } }
  public var string: String? { if case .string(let v) = self { v } else { nil } }
  public var number: Double? { if case .number(let v) = self { v } else { nil } }
  public var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
  public subscript(_ key: String) -> AutomationValue { object?[key] ?? .null }
  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let v = try? c.decode(Bool.self) { self = .bool(v) }
    else if let v = try? c.decode(Double.self) { self = .number(v) }
    else if let v = try? c.decode(String.self) { self = .string(v) }
    else if let v = try? c.decode([String: Self].self) { self = .object(v) }
    else { self = .array(try c.decode([Self].self)) }
  }
  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case .bool(let v): try c.encode(v)
    case .number(let v): try c.encode(v)
    case .string(let v): try c.encode(v)
    case .array(let v): try c.encode(v)
    case .object(let v): try c.encode(v)
    }
  }
}

public struct AutomationError: Error, LocalizedError, Sendable {
  public let code: String
  public let message: String
  public let details: AutomationValue
  public init(_ code: String, _ message: String, details: AutomationValue = .null) {
    self.code = code; self.message = message; self.details = details
  }
  public var errorDescription: String? { message }
  public var value: AutomationValue { ["code": .string(code), "message": .string(message), "details": details] }
}
