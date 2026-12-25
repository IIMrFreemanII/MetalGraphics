import Foundation

/// What is wrong with an expression, and at which letter, the first being 1.
public struct ExpressionFault: LocalizedError, Equatable, Sendable {
  public let message: String
  public let letter: Int
  public var errorDescription: String? { "\(message) (letter \(letter))" }
}

/// What an expression says, before anyone knows which names a mesh has.
indirect enum ExpressionTree: Sendable {
  case number(Float)
  /// Names may have dots in them, as columns do; what they mean is settled with the mesh.
  case name(String, at: Int)
  case part(ExpressionTree, String, at: Int)
  case minus(ExpressionTree)
  case not(ExpressionTree)
  case pair(ExpressionStep.Pair, ExpressionTree, ExpressionTree, at: Int)
  case choose(ExpressionTree, ExpressionTree, ExpressionTree, at: Int)
  case call(String, [ExpressionTree], at: Int)
}

/// Reads the text of an expression: `position + normal * wave(position.x * 8) * 0.02`.
struct ExpressionReader {
  private enum Token: Equatable {
    case number(Float), name(String), sign(String), end
  }
  private static let mostDeep = 64
  private var tokens: [(token: Token, letter: Int)] = []
  private var at = 0, depth = 0

  static func read(_ text: String) throws -> ExpressionTree {
    var reader = try ExpressionReader(text)
    guard reader.token != .end else { throw ExpressionFault(message: "Write an expression, such as position.y * 2.", letter: 1) }
    let tree = try reader.choice()
    guard reader.token == .end else { throw reader.unexpected() }
    return tree
  }

  private init(_ text: String) throws {
    let letters = Array(text)
    var i = 0
    func isDigit(_ c: Character) -> Bool { c >= "0" && c <= "9" }
    func isLetter(_ c: Character) -> Bool { c == "_" || (c.isASCII && c.isLetter) }
    while i < letters.count {
      let c = letters[i], start = i
      if c.isWhitespace { i += 1; continue }
      if isDigit(c) || c == "." && i + 1 < letters.count && isDigit(letters[i + 1]) {
        while i < letters.count, isDigit(letters[i]) || letters[i] == "." { i += 1 }
        if i < letters.count, letters[i] == "e" || letters[i] == "E" {
          var j = i + 1
          if j < letters.count, letters[j] == "-" || letters[j] == "+" { j += 1 }
          if j < letters.count, isDigit(letters[j]) {
            while j < letters.count, isDigit(letters[j]) { j += 1 }
            i = j
          }
        }
        let word = String(letters[start..<i])
        guard let number = Float(word), number.isFinite else { throw ExpressionFault(message: "\"\(word)\" is no number.", letter: start + 1) }
        tokens.append((.number(number), start + 1))
      } else if isLetter(c) {
        // A dot goes on with the name when a letter follows it.
        while i < letters.count, isLetter(letters[i]) || isDigit(letters[i]) || letters[i] == "." && i + 1 < letters.count && isLetter(letters[i + 1]) { i += 1 }
        tokens.append((.name(String(letters[start..<i])), start + 1))
      } else {
        let two = i + 1 < letters.count ? String(letters[i...i + 1]) : ""
        if ["<=", ">=", "==", "!=", "&&", "||"].contains(two) {
          tokens.append((.sign(two), start + 1))
          i += 2
        } else if "+-*/%<>!?:(),.".contains(c) {
          tokens.append((.sign(String(c)), start + 1))
          i += 1
        } else {
          let hint = switch c { case "^": " Write pow(a, b)."; case "=": " Write == to compare."; case "×": " Write *."; default: "" }
          throw ExpressionFault(message: "\"\(c)\" means nothing here.\(hint)", letter: start + 1)
        }
      }
    }
    tokens.append((.end, letters.count + 1))
  }

  private var token: Token { tokens[at].token }
  private var letter: Int { tokens[at].letter }

  private func unexpected(_ wanted: String? = nil) -> ExpressionFault {
    let found = switch token { case .end: "The expression ends too early"; case .number(let n): "\"\(n.formatted(.number.grouping(.never)))\" is in the wrong place"
    case .name(let word), .sign(let word): "\"\(word)\" is in the wrong place" }
    return ExpressionFault(message: found + (wanted.map { "; here comes \($0)." } ?? "."), letter: letter)
  }

  private mutating func take(_ sign: String) -> Bool {
    guard token == .sign(sign) else { return false }
    at += 1
    return true
  }
  private mutating func need(_ sign: String) throws { if !take(sign) { throw unexpected("\"\(sign)\"") } }

  private mutating func choice() throws -> ExpressionTree {
    depth += 1
    defer { depth -= 1 }
    guard depth <= Self.mostDeep else { throw ExpressionFault(message: "Too many brackets in each other.", letter: letter) }
    let condition = try pairs(0), place = letter
    guard take("?") else { return condition }
    let yes = try choice()
    try need(":")
    return .choose(condition, yes, try choice(), at: place)
  }

  /// From the loosest to the tightest.
  private static let levels: [[String: ExpressionStep.Pair]] = [
    ["||": .or], ["&&": .and], ["==": .equal, "!=": .notEqual], ["<": .less, ">": .greater, "<=": .atMost, ">=": .atLeast],
    ["+": .add, "-": .subtract], ["*": .multiply, "/": .divide, "%": .remainder],
  ]

  private mutating func pairs(_ level: Int) throws -> ExpressionTree {
    guard level < Self.levels.count else { return try sign() }
    var left = try pairs(level + 1), count = 0
    while case .sign(let word) = token, let pair = Self.levels[level][word] {
      count += 1
      // Each one makes the tree deeper.
      guard count <= 256 else { throw ExpressionFault(message: "This is too long.", letter: letter) }
      let place = letter
      at += 1
      left = .pair(pair, left, try pairs(level + 1), at: place)
    }
    return left
  }

  private mutating func sign() throws -> ExpressionTree {
    if token == .sign("-") || token == .sign("!") || token == .sign("+") {
      depth += 1
      defer { depth -= 1 }
      guard depth <= Self.mostDeep else { throw ExpressionFault(message: "Too many signs in a row.", letter: letter) }
      if take("-") { return .minus(try sign()) }
      if take("+") { return try sign() }
      at += 1
      return .not(try sign())
    }
    var tree = try whole()
    while token == .sign(".") {
      let place = letter
      at += 1
      guard case .name(let word) = token else { throw unexpected("x, y or z") }
      at += 1
      tree = .part(tree, word, at: place)
    }
    return tree
  }

  private mutating func whole() throws -> ExpressionTree {
    let place = letter
    switch token {
    case .number(let number):
      at += 1
      return .number(number)
    case .name(let word):
      at += 1
      guard take("(") else { return .name(word, at: place) }
      var parts = [ExpressionTree]()
      if !take(")") {
        repeat { parts.append(try choice()) } while take(",")
        try need(")")
      }
      return .call(word, parts, at: place)
    case .sign("("):
      at += 1
      let tree = try choice()
      try need(")")
      return tree
    default: throw unexpected("a number, a name or \"(\"")
    }
  }
}
