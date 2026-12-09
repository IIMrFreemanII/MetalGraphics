import Foundation

/// Finds the nodes a question names, as graphify does: words of the question against the
/// words of each node's label, kind, id and a few attributes, weighted by how rare each word
/// is (IDF). A word matches exactly, as a prefix, or by trigram similarity (typos, plurals).
/// Built once per graph version.
public struct AppGraphSearch: Sendable {
  /// Attribute keys whose values are searchable words, besides labels.
  public static let searchableKeys: Set<String> = ["type", "shape", "kind", "title", "shading", "status", "tool", "mode", "projection"]

  static let stopWords: Set<String> = [
    "a", "an", "the", "of", "in", "on", "at", "to", "for", "and", "or", "is", "are", "what", "which", "where",
    "with", "by", "it", "its", "this", "that", "me", "show", "find", "all", "any", "how", "mg",
  ]

  public let version: Int
  /// Each node's words.
  let words: [[String]]
  /// In how many nodes each word occurs.
  let frequency: [String: Int]
  /// Trigrams of the words long enough to have useful ones.
  let trigrams: [String: Set<UInt32>]
  let lowercasedLabels: [String]

  public init(_ graph: AppGraph) {
    version = graph.version
    var words: [[String]] = []
    words.reserveCapacity(graph.nodes.count)
    var frequency: [String: Int] = [:]
    for node in graph.nodes {
      var set = Set(Self.tokenize(node.label))
      set.formUnion(Self.tokenize(node.kind))
      if let range = node.id.range(of: "://") { set.formUnion(Self.tokenize(String(node.id[range.upperBound...]))) }
      for attribute in node.attributes where Self.searchableKeys.contains(attribute.key) {
        set.formUnion(Self.tokenize(attribute.value))
      }
      set.subtract(Self.stopWords)
      let list = Array(set)
      for word in list { frequency[word, default: 0] += 1 }
      words.append(list)
    }
    var trigrams: [String: Set<UInt32>] = [:]
    for word in frequency.keys where word.utf8.count >= 4 { trigrams[word] = Self.trigrams(word) }
    self.words = words
    self.frequency = frequency
    self.trigrams = trigrams
    self.lowercasedLabels = graph.nodes.map { $0.label.lowercased() }
  }

  /// Lowercased words: split at anything not a letter or digit, and where a lowercase letter
  /// meets an uppercase one (`DockPanelHost` → dock, panel, host).
  public static func tokenize(_ text: String) -> [String] {
    var result: [String] = []
    var current = ""
    var previousLower = false
    for character in text {
      guard character.isLetter || character.isNumber else {
        if !current.isEmpty { result.append(current.lowercased()); current = "" }
        previousLower = false
        continue
      }
      if character.isUppercase && previousLower && !current.isEmpty {
        result.append(current.lowercased())
        current = ""
      }
      current.append(character)
      previousLower = character.isLowercase
    }
    if !current.isEmpty { result.append(current.lowercased()) }
    return result
  }

  static func trigrams(_ word: String) -> Set<UInt32> {
    let bytes = Array(("#" + word + "#").utf8)
    var set = Set<UInt32>()
    guard bytes.count >= 3 else { return set }
    for i in 0...(bytes.count - 3) {
      set.insert(UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]))
    }
    return set
  }

  private func idf(_ word: String, nodes: Int) -> Double {
    log(1 + Double(nodes) / Double(1 + (frequency[word] ?? 0)))
  }

  /// The words of a question worth searching for.
  public static func terms(_ query: String) -> [String] {
    var seen = Set<String>()
    return tokenize(query).filter { !stopWords.contains($0) && seen.insert($0).inserted }
  }

  /// The best matches for `query`, best first, each with its score: at most `limit`, each
  /// scoring at least 0.4 of the best. `mg://` ids in the query are matches of their own.
  public func seeds(_ query: String, in graph: AppGraph, kinds: Set<String> = [], limit: Int = 3) -> [(node: Int, score: Double)] {
    var exact: [Int] = []
    for piece in query.split(whereSeparator: { $0.isWhitespace || $0 == "," }) {
      let trimmed = piece.trimmingCharacters(in: CharacterSet(charactersIn: "()[]<>\"'`."))
      if trimmed.hasPrefix("mg://"), let i = graph.index(of: trimmed), !exact.contains(i) { exact.append(i) }
    }
    if !exact.isEmpty { return exact.prefix(max(limit, exact.count)).map { ($0, 100) } }

    let terms = Self.terms(query)
    guard !terms.isEmpty, !graph.nodes.isEmpty else { return [] }
    let count = graph.nodes.count
    // Each term's weight for each word it matches.
    var weights: [[String: Double]] = []
    for term in terms {
      var weight: [String: Double] = [:]
      let termTrigrams = term.utf8.count >= 4 ? Self.trigrams(term) : nil
      for word in frequency.keys {
        var score = 0.0
        if word == term { score = 1 }
        else if term.utf8.count >= 2 && word.hasPrefix(term) { score = 0.6 }
        else if let termTrigrams, let other = trigrams[word] {
          let shared = termTrigrams.intersection(other).count
          let jaccard = Double(shared) / Double(termTrigrams.count + other.count - shared)
          if jaccard >= 0.4 { score = 0.5 }
        }
        if score > 0 { weight[word] = score * idf(word, nodes: count) }
      }
      weights.append(weight)
    }
    let phrase = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    var scored: [(node: Int, score: Double)] = []
    for i in 0..<count {
      if !kinds.isEmpty && !kinds.contains(graph.nodes[i].kind) { continue }
      var score = 0.0
      for weight in weights {
        var best = 0.0
        for word in words[i] { if let w = weight[word], w > best { best = w } }
        score += best
      }
      guard score > 0 else { continue }
      if lowercasedLabels[i] == phrase { score += 2 }
      // A live item before a deleted one of the same name.
      if graph.nodes[i].isTombstone { score *= 0.8 }
      scored.append((i, score))
    }
    scored.sort { a, b in
      if a.score != b.score { return a.score > b.score }
      let da = graph.degree(a.node), db = graph.degree(b.node)
      if da != db { return da > db }
      return graph.nodes[a.node].id < graph.nodes[b.node].id
    }
    guard let best = scored.first?.score else { return [] }
    return Array(scored.prefix { $0.score >= best * 0.4 }.prefix(limit))
  }
}
