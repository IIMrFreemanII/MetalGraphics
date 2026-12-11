import CoreText
import Foundation

// Contextual triggers (docs/HotSpotsRound2Plan.md, H8). A glyph that only contextual lookups
// (GSUB 5/6, GPOS 7/8) cover starts a match; it changes nothing unless a rule matches around it.
// `ContextRules` holds those rules, parsed once per font file, and answers one question for a
// run of nominal glyphs: does any rule match at any position? It never applies a substitution.
//
// Why the answer is exact. Take a run whose glyphs have no unconditional trigger (nothing a
// non-contextual lookup covers, nothing a contextual lookup with a flag this does not model
// covers, no mark, ligature or component). Lookups run one after another, each over the glyph
// stream the one before left. The first lookup that can change anything is a contextual one, and
// it changes the stream only where one of its rules matches. If no rule of any lookup matches the
// nominal glyphs, the first lookup leaves them as they are, so the second sees the nominal glyphs
// too, and so on: checking every lookup against the nominal glyphs is the same as checking each
// against what the lookups before it left. A lookup only nested in a rule (applied by a match,
// never by a feature) never runs when nothing matches. GPOS runs on GSUB's output, which is then
// the nominal glyphs. So no glyph and no position changes, and Core Text would draw the cmap's
// glyphs at their advances.

extension TableReader {
  /// Every glyph of the Coverage table at `offset`, with its coverage index.
  func coverageIndexed(at offset: Int, _ body: (Int, Int) -> Void) throws {
    let count = try self.u16(offset + 2)
    switch try self.u16(offset) {
    case 1:
      for i in 0..<count { body(try self.u16(offset + 4 + 2 * i), i) }
    case 2:
      for i in 0..<count {
        let start = try self.u16(offset + 4 + 6 * i)
        let end = try self.u16(offset + 6 + 6 * i)
        let first = try self.u16(offset + 8 + 6 * i)
        guard start <= end else { throw Malformed() }
        for glyph in start...end { body(glyph, first + glyph - start) }
      }
    default:
      throw Malformed()
    }
  }
}

/// The contextual rules of a face, flat: no dictionary and no allocation per label.
///
/// A rule is `[lookupFlag, backtrack count, input count after the first, lookahead count]`
/// followed by its matchers: backtrack (nearest glyph first), the rest of the input, lookahead.
/// A matcher below zero is the glyph `-(m + 1)`; otherwise it is a set of glyph ranges, negated
/// for class 0. A rule's first input glyph is not stored: the rule is listed under the glyphs it
/// starts at.
package final class ContextRules: @unchecked Sendable {
  private let rules: [Int32]
  private let ruleOffsets: [Int32]
  /// Pairs `(first, last)` of glyph ids, sorted, per set.
  private let ranges: [UInt16]
  /// Per set, the begin and end (exclusive) pair index in `ranges`.
  private let setBounds: [Int32]
  private let setNegated: [Bool]
  /// The glyphs that start a rule, sorted, and per glyph its rule ids (`glyphRuleStart` has one
  /// more entry than `glyphs`).
  private let glyphs: [UInt16]
  private let glyphRuleStart: [Int32]
  private let glyphRules: [Int32]
  /// GDEF's marks and ligatures, one bit per glyph, for IgnoreMarks and IgnoreLigatures.
  private let marks: [UInt64]
  private let ligatures: [UInt64]

  fileprivate init(
    rules: [Int32], ruleOffsets: [Int32], ranges: [UInt16], setBounds: [Int32], setNegated: [Bool],
    glyphs: [UInt16], glyphRuleStart: [Int32], glyphRules: [Int32], marks: [UInt64], ligatures: [UInt64]
  ) {
    self.rules = rules
    self.ruleOffsets = ruleOffsets
    self.ranges = ranges
    self.setBounds = setBounds
    self.setNegated = setNegated
    self.glyphs = glyphs
    self.glyphRuleStart = glyphRuleStart
    self.glyphRules = glyphRules
    self.marks = marks
    self.ligatures = ligatures
  }

  /// How many rules are kept.
  package var ruleCount: Int { self.ruleOffsets.count }

  /// Whether any rule of any lookup matches at any position of `run`, which holds nominal glyphs.
  package func matches(_ run: UnsafePointer<CGGlyph>, count: Int) -> Bool {
    for position in 0..<count {
      let glyph = run[position]
      // The glyphs that start a rule are few: a binary search.
      var low = 0
      var high = self.glyphs.count
      while low < high {
        let mid = (low + high) >> 1
        if self.glyphs[mid] < glyph { low = mid + 1 } else { high = mid }
      }
      guard low < self.glyphs.count, self.glyphs[low] == glyph else { continue }
      for k in Int(self.glyphRuleStart[low])..<Int(self.glyphRuleStart[low + 1])
      where self.ruleMatches(Int(self.ruleOffsets[Int(self.glyphRules[k])]), run, count, position) {
        return true
      }
    }
    return false
  }

  @inline(__always)
  private func isSkipped(_ glyph: CGGlyph, _ flags: Int32) -> Bool {
    // IgnoreLigatures 4, IgnoreMarks 8.
    if flags & 0xC == 0 { return false }
    let word = Int(glyph) >> 6
    let bit = UInt64(1) << UInt64(glyph & 63)
    return (flags & 8 != 0 && word < self.marks.count && self.marks[word] & bit != 0)
      || (flags & 4 != 0 && word < self.ligatures.count && self.ligatures[word] & bit != 0)
  }

  @inline(__always)
  private func accepts(_ matcher: Int32, _ glyph: CGGlyph) -> Bool {
    if matcher < 0 { return Int32(glyph) == -(matcher + 1) }
    let set = Int(matcher)
    var low = Int(self.setBounds[2 * set])
    var high = Int(self.setBounds[2 * set + 1])
    var found = false
    while low < high {
      let mid = (low + high) >> 1
      if glyph < self.ranges[2 * mid] {
        high = mid
      } else if glyph > self.ranges[2 * mid + 1] {
        low = mid + 1
      } else {
        found = true
        break
      }
    }
    return found != self.setNegated[set]
  }

  private func ruleMatches(_ at: Int, _ run: UnsafePointer<CGGlyph>, _ count: Int, _ position: Int) -> Bool {
    let flags = self.rules[at]
    let backtrack = Int(self.rules[at + 1])
    let input = Int(self.rules[at + 2])
    let lookahead = Int(self.rules[at + 3])
    let matchers = at + 4
    // Input: the glyph at `position` starts it; each next one is the next not skipped.
    var end = position
    for k in 0..<input {
      end += 1
      while end < count, self.isSkipped(run[end], flags) { end += 1 }
      guard end < count, self.accepts(self.rules[matchers + backtrack + k], run[end]) else { return false }
    }
    // Backtrack: leftwards from the glyph before `position`.
    var back = position
    for k in 0..<backtrack {
      back -= 1
      while back >= 0, self.isSkipped(run[back], flags) { back -= 1 }
      guard back >= 0, self.accepts(self.rules[matchers + k], run[back]) else { return false }
    }
    // Lookahead: after the last input glyph.
    var ahead = end
    for k in 0..<lookahead {
      ahead += 1
      while ahead < count, self.isSkipped(run[ahead], flags) { ahead += 1 }
      guard ahead < count, self.accepts(self.rules[matchers + backtrack + input + k], run[ahead]) else { return false }
    }
    return true
  }
}

/// Parses contextual subtables into rules, while `LayoutTable` collects triggers.
final class ContextRulesBuilder {
  struct Overflow: Error {}

  private struct Key: Hashable {
    var table: Int
    var offset: Int
    var value: Int
  }

  /// A ClassDef: each glyph's class, and the glyphs of each class as ranges.
  private struct Classes {
    var classOf: [UInt16: UInt16] = [:]
    var ranges: [UInt16: [(UInt16, UInt16)]] = [:]
    var classified: [(UInt16, UInt16)] = []
  }

  /// A subtable's rules before they are known to parse.
  private struct Stage {
    var rules: [Int32] = []
    var starts: [Int32] = []
    var assignments: [(glyph: UInt16, rule: Int32)] = []
  }

  private var rules: [Int32] = []
  private var ruleOffsets: [Int32] = []
  private var ranges: [UInt16] = []
  private var setBounds: [Int32] = []
  private var setNegated: [Bool] = []
  private var byGlyph: [UInt16: [Int32]] = [:]
  private var assignments = 0
  private var coverageSets: [Key: Int32] = [:]
  private var classSets: [Key: Int32] = [:]
  private var classDefs: [Key: Classes] = [:]

  /// A face with this much context is left to Core Text.
  private static let limit = 6_000_000

  /// Adds the rules of the contextual subtable at `offset` of table `table` (a distinguishing
  /// number per GSUB or GPOS). Throws when it does not parse or is too big; nothing is added then.
  func addSubtable(reader r: TableReader, table: Int, offset: Int, chained: Bool, flags: Int) throws {
    var stage = Stage()
    let flags = Int32(flags)
    let format = try r.u16(offset)
    switch (format, chained) {
    case (1, _):
      let coverage = try r.u16(offset + 2)
      let setsAt = offset + 4
      let sets = try r.u16(setsAt)
      var firstGlyphs: [Int: UInt16] = [:]
      try r.coverageIndexed(at: offset + coverage) { glyph, index in firstGlyphs[index] = UInt16(glyph) }
      for s in 0..<sets {
        let set = try r.u16(setsAt + 2 + 2 * s)
        guard set != 0, let glyph = firstGlyphs[s] else { continue }
        let rules = try r.u16(offset + set)
        for k in 0..<rules {
          let rule = offset + set + (try r.u16(offset + set + 2 + 2 * k))
          let id = try self.glyphRule(r, rule, chained, flags, &stage)
          stage.assignments.append((glyph, id))
        }
      }
    case (2, _):
      let coverage = try r.u16(offset + 2)
      let backtrackDef = chained ? try r.u16(offset + 4) : 0
      let inputDef = try r.u16(offset + (chained ? 6 : 4))
      let lookaheadDef = chained ? try r.u16(offset + 8) : 0
      let setsAt = offset + (chained ? 10 : 6)
      let sets = try r.u16(setsAt)
      let inputClasses = try self.classes(r, table, inputDef)
      var rulesOfClass: [Int: [Int32]] = [:]
      for s in 0..<sets {
        let set = try r.u16(setsAt + 2 + 2 * s)
        guard set != 0 else { continue }
        let count = try r.u16(offset + set)
        var ids: [Int32] = []
        for k in 0..<count {
          let rule = offset + set + (try r.u16(offset + set + 2 + 2 * k))
          ids.append(try self.classRule(r, rule, table, chained, flags, (backtrackDef, inputDef, lookaheadDef), &stage))
        }
        rulesOfClass[s] = ids
      }
      try r.coverage(at: offset + coverage) { glyph in
        let cls = Int(inputClasses.classOf[UInt16(glyph)] ?? 0)
        for id in rulesOfClass[cls] ?? [] { stage.assignments.append((UInt16(glyph), id)) }
      }
    case (3, false):
      let glyphCount = try r.u16(offset + 2)
      let records = try r.u16(offset + 4)
      guard glyphCount >= 1 else { throw TableReader.Malformed() }
      _ = records
      var input: [Int32] = []
      for k in 1..<glyphCount { input.append(try self.coverageSet(r, table, offset + (try r.u16(offset + 6 + 2 * k)))) }
      let id = self.append(&stage, flags, [], input, [])
      try r.coverage(at: offset + (try r.u16(offset + 6))) { glyph in stage.assignments.append((UInt16(glyph), id)) }
    case (3, true):
      let backtrackCount = try r.u16(offset + 2)
      let inputAt = offset + 4 + 2 * backtrackCount
      let inputCount = try r.u16(inputAt)
      guard inputCount >= 1 else { throw TableReader.Malformed() }
      let lookaheadAt = inputAt + 2 + 2 * inputCount
      let lookaheadCount = try r.u16(lookaheadAt)
      var backtrack: [Int32] = []
      var input: [Int32] = []
      var lookahead: [Int32] = []
      for k in 0..<backtrackCount { backtrack.append(try self.coverageSet(r, table, offset + (try r.u16(offset + 4 + 2 * k)))) }
      for k in 1..<inputCount { input.append(try self.coverageSet(r, table, offset + (try r.u16(inputAt + 2 + 2 * k)))) }
      for k in 0..<lookaheadCount { lookahead.append(try self.coverageSet(r, table, offset + (try r.u16(lookaheadAt + 2 + 2 * k)))) }
      let id = self.append(&stage, flags, backtrack, input, lookahead)
      try r.coverage(at: offset + (try r.u16(inputAt + 2))) { glyph in stage.assignments.append((UInt16(glyph), id)) }
    default:
      throw TableReader.Malformed()
    }
    try self.commit(stage)
  }

  /// A rule of a format 1 subtable, whose matchers are glyphs.
  private func glyphRule(_ r: TableReader, _ at: Int, _ chained: Bool, _ flags: Int32, _ stage: inout Stage) throws -> Int32 {
    func glyphs(_ from: Int, _ count: Int) throws -> [Int32] {
      var list: [Int32] = []
      list.reserveCapacity(count)
      for k in 0..<count { list.append(-Int32(try r.u16(from + 2 * k)) - 1) }
      return list
    }
    if !chained {
      let glyphCount = try r.u16(at)
      guard glyphCount >= 1 else { throw TableReader.Malformed() }
      return self.append(&stage, flags, [], try glyphs(at + 4, glyphCount - 1), [])
    }
    let backtrackCount = try r.u16(at)
    let inputCount = try r.u16(at + 2 + 2 * backtrackCount)
    guard inputCount >= 1 else { throw TableReader.Malformed() }
    let lookaheadAt = at + 4 + 2 * backtrackCount + 2 * (inputCount - 1)
    let lookaheadCount = try r.u16(lookaheadAt)
    return self.append(
      &stage, flags, try glyphs(at + 2, backtrackCount), try glyphs(at + 4 + 2 * backtrackCount, inputCount - 1),
      try glyphs(lookaheadAt + 2, lookaheadCount)
    )
  }

  /// A rule of a format 2 subtable, whose matchers are classes.
  private func classRule(
    _ r: TableReader, _ at: Int, _ table: Int, _ chained: Bool, _ flags: Int32, _ defs: (Int, Int, Int), _ stage: inout Stage
  ) throws -> Int32 {
    func classes(_ from: Int, _ count: Int, _ def: Int) throws -> [Int32] {
      var list: [Int32] = []
      list.reserveCapacity(count)
      for k in 0..<count { list.append(try self.classSet(r, table, def, try r.u16(from + 2 * k))) }
      return list
    }
    if !chained {
      let glyphCount = try r.u16(at)
      guard glyphCount >= 1 else { throw TableReader.Malformed() }
      return self.append(&stage, flags, [], try classes(at + 4, glyphCount - 1, defs.1), [])
    }
    let backtrackCount = try r.u16(at)
    let inputCount = try r.u16(at + 2 + 2 * backtrackCount)
    guard inputCount >= 1 else { throw TableReader.Malformed() }
    let lookaheadAt = at + 4 + 2 * backtrackCount + 2 * (inputCount - 1)
    let lookaheadCount = try r.u16(lookaheadAt)
    return self.append(
      &stage, flags, try classes(at + 2, backtrackCount, defs.0), try classes(at + 4 + 2 * backtrackCount, inputCount - 1, defs.1),
      try classes(lookaheadAt + 2, lookaheadCount, defs.2)
    )
  }

  private func append(_ stage: inout Stage, _ flags: Int32, _ backtrack: [Int32], _ input: [Int32], _ lookahead: [Int32]) -> Int32 {
    stage.starts.append(Int32(stage.rules.count))
    stage.rules.append(flags)
    stage.rules.append(Int32(backtrack.count))
    stage.rules.append(Int32(input.count))
    stage.rules.append(Int32(lookahead.count))
    stage.rules += backtrack
    stage.rules += input
    stage.rules += lookahead
    return Int32(stage.starts.count - 1)
  }

  private func commit(_ stage: Stage) throws {
    guard self.rules.count + stage.rules.count <= Self.limit, self.assignments + stage.assignments.count <= Self.limit
    else { throw Overflow() }
    let ruleBase = Int32(self.ruleOffsets.count)
    let offsetBase = Int32(self.rules.count)
    self.rules += stage.rules
    for start in stage.starts { self.ruleOffsets.append(start + offsetBase) }
    for (glyph, rule) in stage.assignments { self.byGlyph[glyph, default: []].append(rule + ruleBase) }
    self.assignments += stage.assignments.count
  }

  // MARK: Sets

  private func newSet(_ glyphRanges: [(UInt16, UInt16)], negated: Bool) throws -> Int32 {
    guard self.setNegated.count < Int(Int32.max) / 4 else { throw Overflow() }
    let begin = Int32(self.ranges.count / 2)
    for (first, last) in glyphRanges {
      self.ranges.append(first)
      self.ranges.append(last)
    }
    self.setBounds.append(begin)
    self.setBounds.append(Int32(self.ranges.count / 2))
    self.setNegated.append(negated)
    return Int32(self.setNegated.count - 1)
  }

  /// Sorted glyph ids as ranges of consecutive ones.
  private static func merged(_ glyphs: [UInt16]) -> [(UInt16, UInt16)] {
    var out: [(UInt16, UInt16)] = []
    for glyph in glyphs.sorted() {
      if let last = out.last, glyph <= last.1 &+ 1, glyph >= last.0 {
        out[out.count - 1].1 = max(last.1, glyph)
      } else {
        out.append((glyph, glyph))
      }
    }
    return out
  }

  private func coverageSet(_ r: TableReader, _ table: Int, _ offset: Int) throws -> Int32 {
    let key = Key(table: table, offset: offset, value: 0)
    if let found = self.coverageSets[key] { return found }
    var glyphs: [UInt16] = []
    try r.coverage(at: offset) { glyphs.append(UInt16($0)) }
    let set = try self.newSet(Self.merged(glyphs), negated: false)
    self.coverageSets[key] = set
    return set
  }

  private func classes(_ r: TableReader, _ table: Int, _ offset: Int) throws -> Classes {
    let key = Key(table: table, offset: offset, value: 0)
    if let found = self.classDefs[key] { return found }
    var classes = Classes()
    if offset != 0 {
      var glyphsOf: [UInt16: [UInt16]] = [:]
      var all: [UInt16] = []
      try r.classDef(at: offset) { glyph, value in
        guard value != 0 else { return }
        classes.classOf[UInt16(glyph)] = UInt16(value)
        glyphsOf[UInt16(value), default: []].append(UInt16(glyph))
        all.append(UInt16(glyph))
      }
      for (value, glyphs) in glyphsOf { classes.ranges[value] = Self.merged(glyphs) }
      classes.classified = Self.merged(all)
    }
    self.classDefs[key] = classes
    return classes
  }

  /// The set of glyphs the ClassDef at `def` (0: none) gives class `value`.
  private func classSet(_ r: TableReader, _ table: Int, _ def: Int, _ value: Int) throws -> Int32 {
    let key = Key(table: table, offset: def, value: value)
    if let found = self.classSets[key] { return found }
    let classes = try self.classes(r, table, def)
    // Class 0 is every glyph no range names.
    let set = value == 0
      ? try self.newSet(classes.classified, negated: true)
      : try self.newSet(classes.ranges[UInt16(truncatingIfNeeded: value)] ?? [], negated: false)
    self.classSets[key] = set
    return set
  }

  // MARK: Result

  /// The rules of the glyphs not in `unconditional`, or nil when there are none.
  func finish(unconditional: [UInt64], marks: [UInt64], ligatures: [UInt64]) -> ContextRules? {
    let glyphs = self.byGlyph.keys.sorted().filter { glyph in
      let word = Int(glyph) >> 6
      return word >= unconditional.count || unconditional[word] & (1 << UInt64(glyph & 63)) == 0
    }
    guard !glyphs.isEmpty else { return nil }
    var starts: [Int32] = [0]
    var list: [Int32] = []
    for glyph in glyphs {
      list += self.byGlyph[glyph] ?? []
      starts.append(Int32(list.count))
    }
    return ContextRules(
      rules: self.rules, ruleOffsets: self.ruleOffsets, ranges: self.ranges, setBounds: self.setBounds,
      setNegated: self.setNegated, glyphs: glyphs, glyphRuleStart: starts, glyphRules: list, marks: marks, ligatures: ligatures
    )
  }
}
