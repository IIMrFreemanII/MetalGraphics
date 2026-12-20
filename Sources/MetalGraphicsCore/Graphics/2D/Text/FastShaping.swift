import CoreText
import Foundation

// A path past Core Text for a paragraph that needs no shaping: one line, one face per run, every
// character mapped by the face's cmap to a glyph no substitution or positioning lookup can touch.
// Such a paragraph's glyphs are its characters' and its positions its advances, so it is laid out
// from those directly: no attributed string, no typesetter, no `CTLine`. Anything else declines,
// and `layoutText` shapes it with Core Text as before (docs/HotSpotsPlan.md, H1.3).

/// The glyphs of a face that a lookup of its GSUB or GPOS may substitute or move, or that its GDEF
/// calls marks: a paragraph with none of them is set by Core Text as its cmap and advances say.
///
/// Per lookup, the primary coverage of every subtable (an Extension unwrapped; a contextual one's
/// first input), so a glyph outside the set never starts a match. Which lookups count is
/// `FastShaping.excludesOptInFeatures`. A face Core Text shapes with tables this does not read
/// (AAT `morx`/`mort`/`kerx`, a legacy `kern`), with feature settings it cannot map, or whose
/// tables do not parse, is ineligible: it always takes the slow path. Immutable once made, and
/// shared by every thread through `FontManager.fastShapingTriggers(for:)`.
package final class FastShapingTriggers: @unchecked Sendable {
  /// False when the face must always be shaped by Core Text.
  package let isEligible: Bool
  /// One bit per glyph id: every trigger, conditional or not.
  private let bits: [UInt64]
  /// The triggers that decide by themselves: a lookup that is not contextual covers them, or a
  /// contextual one whose flags the matcher does not model, or GDEF calls them marks,
  /// ligatures or components. A trigger outside this set is conditional: only contextual
  /// lookups cover it, and `contexts` says whether a rule matches around it.
  private let unconditional: [UInt64]
  /// The rules of the conditional triggers; nil when there are none.
  private let contexts: ContextRules?
  /// How many glyphs are in the set.
  package let count: Int
  /// How many of them are unconditional.
  package let unconditionalCount: Int

  private init(isEligible: Bool, bits: [UInt64], unconditional: [UInt64] = [], contexts: ContextRules? = nil) {
    self.isEligible = isEligible
    self.bits = bits
    self.unconditional = unconditional
    self.contexts = contexts
    self.count = bits.reduce(0) { $0 + $1.nonzeroBitCount }
    self.unconditionalCount = unconditional.reduce(0) { $0 + $1.nonzeroBitCount }
  }

  package static let ineligible = FastShapingTriggers(isEligible: false, bits: [])

  /// Whether `glyph` is a trigger no context can clear: a run holding it needs Core Text.
  @inline(__always)
  package func containsUnconditional(_ glyph: CGGlyph) -> Bool {
    let word = Int(glyph) >> 6
    return word < self.unconditional.count && self.unconditional[word] & (1 << UInt64(glyph & 63)) != 0
  }

  /// Whether a contextual rule matches at any position of `run`, nominal glyphs none of which is
  /// an unconditional trigger.
  @inline(__always)
  package func contextMatches(_ run: UnsafePointer<CGGlyph>, count: Int) -> Bool {
    self.contexts?.matches(run, count: count) ?? false
  }

  /// How many contextual rules are kept.
  package var contextRuleCount: Int { self.contexts?.ruleCount ?? 0 }

  /// Whether `glyph` may be substituted or moved.
  @inline(__always)
  package func contains(_ glyph: CGGlyph) -> Bool {
    let word = Int(glyph) >> 6
    return word < self.bits.count && self.bits[word] & (1 << UInt64(glyph & 63)) != 0
  }

  /// Reads `font`'s tables. `excludingOptInFeatures` as `FastShaping.excludesOptInFeatures`.
  package static func make(font: CTFont, excludingOptInFeatures: Bool = FastShaping.excludesOptInFeatures) -> FastShapingTriggers {
    // Core Text shapes with these instead of, or on top of, GSUB and GPOS.
    for tag in ["morx", "mort", "kerx", "kern"] where Self.table(font, tag) != nil {
      return .ineligible
    }
    guard let enabled = Self.featuresTurnedOn(font) else { return .ineligible }
    var found = Collected()
    do {
      let policy = FeaturePolicy(excludesOptIn: excludingOptInFeatures, turnedOn: enabled)
      if let gsub = Self.table(font, "GSUB") {
        try LayoutTable(bytes: gsub, isPositioning: false).collect(into: &found, policy, table: 0)
      }
      if let gpos = Self.table(font, "GPOS") {
        try LayoutTable(bytes: gpos, isPositioning: true).collect(into: &found, policy, table: 1)
      }
      if let gdef = Self.table(font, "GDEF") {
        try Self.collectMarks(gdef, into: &found)
      }
    } catch {
      return .ineligible
    }
    let contexts = found.contexts.finish(unconditional: found.unconditional, marks: found.marks, ligatures: found.ligatures)
    return FastShapingTriggers(isEligible: true, bits: found.bits, unconditional: found.unconditional, contexts: contexts)
  }

  private static func table(_ font: CTFont, _ tag: String) -> [UInt8]? {
    let code = tag.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    guard let data = CTFontCopyTable(font, CTFontTableTag(code), []) else { return nil }
    return [UInt8](data as Data)
  }

  /// The OpenType features the font's own settings turn on (a `monospacedDigit()` face's
  /// `tnum`); nil for a setting this cannot name, which makes the face ineligible. A setting that
  /// turns a feature off only removes substitutions, so it changes nothing here.
  private static func featuresTurnedOn(_ font: CTFont) -> Set<UInt32>? {
    guard let settings = CTFontCopyFeatureSettings(font) as? [[String: Any]] else { return [] }
    var tags: Set<UInt32> = []
    for setting in settings {
      if let tag = setting[kCTFontOpenTypeFeatureTag as String] as? String, tag.utf8.count == 4 {
        let value = (setting[kCTFontOpenTypeFeatureValue as String] as? NSNumber)?.intValue ?? 1
        if value != 0 { tags.insert(tag.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }) }
        continue
      }
      guard let type = (setting[kCTFontFeatureTypeIdentifierKey as String] as? NSNumber)?.intValue,
            let selector = (setting[kCTFontFeatureSelectorIdentifierKey as String] as? NSNumber)?.intValue
      else { return nil }
      switch (type, selector) {
      case (kNumberSpacingType, kMonospacedNumbersSelector): tags.insert(0x746E_756D)  // tnum
      case (kNumberSpacingType, kProportionalNumbersSelector): tags.insert(0x706E_756D)  // pnum
      default: return nil
      }
    }
    return tags
  }

  /// GDEF's marks (a shaper may zero their advance), ligatures and components: all decide by
  /// themselves. The marks and ligatures are also kept for the matcher's IgnoreMarks and
  /// IgnoreLigatures.
  private static func collectMarks(_ bytes: [UInt8], into found: inout Collected) throws {
    let reader = TableReader(bytes: bytes)
    guard try reader.u16(0) == 1 else { throw TableReader.Malformed() }
    let classDef = try reader.u16(4)
    guard classDef != 0 else { return }
    try reader.classDef(at: classDef) { glyph, value in
      guard value >= 2, value <= 4 else { return }
      let bit = UInt64(1) << UInt64(glyph & 63)
      found.bits[glyph >> 6] |= bit
      found.unconditional[glyph >> 6] |= bit
      if value == 3 { found.marks[glyph >> 6] |= bit }
      if value == 2 { found.ligatures[glyph >> 6] |= bit }
    }
  }
}

/// What reading a face's tables collects.
private struct Collected {
  var bits = [UInt64](repeating: 0, count: 65536 / 64)
  var unconditional = [UInt64](repeating: 0, count: 65536 / 64)
  var marks = [UInt64](repeating: 0, count: 65536 / 64)
  var ligatures = [UInt64](repeating: 0, count: 65536 / 64)
  let contexts = ContextRulesBuilder()

  mutating func add(_ glyph: Int, unconditional: Bool) {
    let bit = UInt64(1) << UInt64(glyph & 63)
    self.bits[glyph >> 6] |= bit
    if unconditional { self.unconditional[glyph >> 6] |= bit }
  }
}

/// Which features' lookups can fire.
private struct FeaturePolicy {
  var excludesOptIn: Bool
  /// Turned on by the face's own settings, even if opt-in.
  var turnedOn: Set<UInt32>

  /// Registered features a shaper applies only when asked to: stylistic sets and character
  /// variants, figure styles, fractions, small capitals, alternates and the like.
  static let optIn: Set<UInt32> = {
    var tags = [
      "aalt", "afrc", "c2pc", "c2sc", "case", "cpsp", "dlig", "dnom", "expt", "falt", "frac", "fwid",
      "halt", "hist", "hkna", "hlig", "hngl", "hojo", "hwid", "ital", "jalt", "jp04", "jp78", "jp83",
      "jp90", "lnum", "mgrk", "nalt", "nlck", "numr", "onum", "ordn", "ornm", "palt", "pcap", "pkna",
      "pnum", "pwid", "qwid", "ruby", "salt", "sinf", "smcp", "smpl", "subs", "sups", "swsh", "titl",
      "tnam", "tnum", "trad", "twid", "unic", "valt", "vert", "vhal", "vkna", "vkrn", "vpal", "vrt2",
      "vrtr", "zero",
    ]
    for n in 1...20 { tags.append(String(format: "ss%02d", n)) }
    for n in 1...99 { tags.append(String(format: "cv%02d", n)) }
    return Set(tags.map { $0.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } })
  }()

  func fires(_ tag: UInt32) -> Bool {
    !self.excludesOptIn || self.turnedOn.contains(tag) || !Self.optIn.contains(tag)
  }
}

/// Bounds-checked big-endian reads of a font table.
struct TableReader {
  struct Malformed: Error {}

  let bytes: [UInt8]

  func u16(_ offset: Int) throws -> Int {
    guard offset >= 0, offset + 2 <= self.bytes.count else { throw Malformed() }
    return Int(self.bytes[offset]) << 8 | Int(self.bytes[offset + 1])
  }

  func u32(_ offset: Int) throws -> Int {
    try self.u16(offset) << 16 | self.u16(offset + 2)
  }

  /// Every glyph of the Coverage table at `offset`.
  func coverage(at offset: Int, _ body: (Int) -> Void) throws {
    let count = try self.u16(offset + 2)
    switch try self.u16(offset) {
    case 1:
      for i in 0..<count { body(try self.u16(offset + 4 + 2 * i)) }
    case 2:
      for i in 0..<count {
        let start = try self.u16(offset + 4 + 6 * i)
        let end = try self.u16(offset + 6 + 6 * i)
        guard start <= end else { throw Malformed() }
        for glyph in start...end { body(glyph) }
      }
    default:
      throw Malformed()
    }
  }

  /// Every glyph a ClassDef table at `offset` gives a class, with it.
  func classDef(at offset: Int, _ body: (Int, Int) -> Void) throws {
    switch try self.u16(offset) {
    case 1:
      let start = try self.u16(offset + 2)
      let count = try self.u16(offset + 4)
      for i in 0..<count where start + i < 65536 { body(start + i, try self.u16(offset + 6 + 2 * i)) }
    case 2:
      let count = try self.u16(offset + 2)
      for i in 0..<count {
        let start = try self.u16(offset + 4 + 6 * i)
        let end = try self.u16(offset + 6 + 6 * i)
        let value = try self.u16(offset + 8 + 6 * i)
        guard start <= end else { throw Malformed() }
        for glyph in start...end { body(glyph, value) }
      }
    default:
      throw Malformed()
    }
  }
}

/// A GSUB or GPOS table: its features, lookups and their subtables.
private struct LayoutTable {
  let reader: TableReader
  let isPositioning: Bool

  init(bytes: [UInt8], isPositioning: Bool) {
    self.reader = TableReader(bytes: bytes)
    self.isPositioning = isPositioning
  }

  private var extensionType: Int { self.isPositioning ? 9 : 7 }
  private var contextType: Int { self.isPositioning ? 7 : 5 }
  private var chainType: Int { self.isPositioning ? 8 : 6 }

  /// Adds the primary coverage of every lookup that can fire: those of features `policy` lets
  /// fire (feature variations' substitutes included) and those referenced by no feature and no
  /// other lookup (kept, as nothing says they never run). A lookup only another one nests is
  /// applied by a match of the one that nests it, and adds nothing: a run no rule matches
  /// never reaches it (`ContextRules`). Contextual lookups' glyphs are conditional, with their
  /// rules parsed, unless the lookup's flags are ones the matcher does not model, or a
  /// subtable does not parse: then they are unconditional.
  fileprivate func collect(into found: inout Collected, _ policy: FeaturePolicy, table: Int) throws {
    let r = self.reader
    guard try r.u16(0) == 1 else { throw TableReader.Malformed() }
    let minor = try r.u16(2)
    let featureList = try r.u16(6)
    let lookupList = try r.u16(8)
    guard lookupList != 0 else { return }
    let lookupCount = try r.u16(lookupList)
    var referenced = [Bool](repeating: false, count: lookupCount)
    var fires = [Bool](repeating: false, count: lookupCount)

    func feature(at offset: Int, firing: Bool) throws {
      let count = try r.u16(offset + 2)
      for k in 0..<count {
        let index = try r.u16(offset + 4 + 2 * k)
        guard index < lookupCount else { throw TableReader.Malformed() }
        referenced[index] = true
        if firing { fires[index] = true }
      }
    }

    var tags: [UInt32] = []
    if featureList != 0 {
      let count = try r.u16(featureList)
      tags.reserveCapacity(count)
      for f in 0..<count {
        let tag = UInt32(try r.u32(featureList + 2 + 6 * f))
        tags.append(tag)
        try feature(at: featureList + (try r.u16(featureList + 6 + 6 * f)), firing: policy.fires(tag))
      }
    }
    let variations = minor >= 1 ? try r.u32(10) : 0
    if variations != 0 {
      let records = try r.u32(variations + 4)
      for v in 0..<records {
        let substitution = try r.u32(variations + 8 + 8 * v + 4)
        guard substitution != 0 else { continue }
        let table = variations + substitution
        let count = try r.u16(table + 4)
        for s in 0..<count {
          let index = try r.u16(table + 6 + 6 * s)
          guard index < tags.count else { throw TableReader.Malformed() }
          try feature(at: table + (try r.u32(table + 8 + 6 * s)), firing: policy.fires(tags[index]))
        }
      }
    }

    // Each lookup's subtables, Extensions unwrapped, and which lookups some rule nests.
    var subtables: [[(offset: Int, type: Int)]] = []
    var lookupFlags = [Int](repeating: 0, count: lookupCount)
    subtables.reserveCapacity(lookupCount)
    var isNested = [Bool](repeating: false, count: lookupCount)
    for index in 0..<lookupCount {
      let lookup = lookupList + (try r.u16(lookupList + 2 + 2 * index))
      let type = try r.u16(lookup)
      lookupFlags[index] = try r.u16(lookup + 2)
      let count = try r.u16(lookup + 4)
      var list: [(Int, Int)] = []
      for s in 0..<count {
        var offset = lookup + (try r.u16(lookup + 6 + 2 * s))
        var subtype = type
        if subtype == self.extensionType {
          guard try r.u16(offset) == 1 else { throw TableReader.Malformed() }
          subtype = try r.u16(offset + 2)
          offset += try r.u32(offset + 4)
          guard subtype != self.extensionType else { throw TableReader.Malformed() }
        }
        guard subtype >= 1, subtype <= 8 else { throw TableReader.Malformed() }
        list.append((offset, subtype))
        try self.nestedLookups(offset, subtype) { child in
          guard child < lookupCount else { throw TableReader.Malformed() }
          isNested[child] = true
        }
      }
      subtables.append(list)
    }

    // Roots: what features fire, and orphans. What they nest runs only when one of their rules
    // matches.
    for index in 0..<lookupCount where fires[index] || (!referenced[index] && !isNested[index]) {
      // IgnoreBaseGlyphs, UseMarkFilteringSet, MarkAttachmentType: skipping the matcher
      // does not model.
      let modelled = lookupFlags[index] & (0x0002 | 0x0010 | 0xFF00) == 0
      for (offset, type) in subtables[index] {
        let coverage = offset + (try self.primaryCoverage(offset, type))
        guard type == self.contextType || type == self.chainType else {
          try r.coverage(at: coverage) { found.add($0, unconditional: true) }
          continue
        }
        var parsed = modelled
        if parsed {
          do {
            try found.contexts.addSubtable(
              reader: r, table: table, offset: offset, chained: type == self.chainType, flags: lookupFlags[index]
            )
          } catch {
            parsed = false
          }
        }
        try r.coverage(at: coverage) { found.add($0, unconditional: !parsed) }
      }
    }
  }

  /// The offset, from the subtable, of the coverage whose glyphs start a match.
  private func primaryCoverage(_ offset: Int, _ type: Int) throws -> Int {
    let r = self.reader
    let format = try r.u16(offset)
    if format == 3, type == self.contextType {
      guard try r.u16(offset + 2) >= 1 else { throw TableReader.Malformed() }
      return try r.u16(offset + 6)
    }
    if format == 3, type == self.chainType {
      let backtrack = try r.u16(offset + 2)
      guard try r.u16(offset + 4 + 2 * backtrack) >= 1 else { throw TableReader.Malformed() }
      return try r.u16(offset + 6 + 2 * backtrack)
    }
    // Every other subtable, contextual formats 1 and 2 included, starts with its coverage; a
    // mark attachment's is its marks'.
    return try r.u16(offset + 2)
  }

  /// The lookups a contextual subtable applies.
  private func nestedLookups(_ offset: Int, _ type: Int, _ body: (Int) throws -> Void) throws {
    let r = self.reader
    let format = try r.u16(offset)
    if type == self.contextType {
      // A rule: glyph count, record count, input (count - 1), records.
      func rule(_ at: Int) throws {
        let glyphs = try r.u16(at)
        let records = try r.u16(at + 2)
        guard glyphs >= 1 else { throw TableReader.Malformed() }
        for k in 0..<records { try body(try r.u16(at + 4 + 2 * (glyphs - 1) + 4 * k + 2)) }
      }
      switch format {
      case 1, 2:
        let setsAt = format == 1 ? offset + 4 : offset + 6
        let sets = try r.u16(setsAt)
        for s in 0..<sets {
          let set = try r.u16(setsAt + 2 + 2 * s)
          guard set != 0 else { continue }
          let rules = try r.u16(offset + set)
          for k in 0..<rules { try rule(offset + set + (try r.u16(offset + set + 2 + 2 * k))) }
        }
      case 3:
        let glyphs = try r.u16(offset + 2)
        let records = try r.u16(offset + 4)
        for k in 0..<records { try body(try r.u16(offset + 6 + 2 * glyphs + 4 * k + 2)) }
      default:
        throw TableReader.Malformed()
      }
    } else if type == self.chainType {
      // A rule: backtrack, input (count - 1), lookahead, records.
      func rule(_ at: Int) throws {
        let backtrack = try r.u16(at)
        let input = try r.u16(at + 2 + 2 * backtrack)
        guard input >= 1 else { throw TableReader.Malformed() }
        let lookaheadAt = at + 4 + 2 * backtrack + 2 * (input - 1)
        let lookahead = try r.u16(lookaheadAt)
        let recordsAt = lookaheadAt + 2 + 2 * lookahead
        let records = try r.u16(recordsAt)
        for k in 0..<records { try body(try r.u16(recordsAt + 2 + 4 * k + 2)) }
      }
      switch format {
      case 1, 2:
        let setsAt = format == 1 ? offset + 4 : offset + 10
        let sets = try r.u16(setsAt)
        for s in 0..<sets {
          let set = try r.u16(setsAt + 2 + 2 * s)
          guard set != 0 else { continue }
          let rules = try r.u16(offset + set)
          for k in 0..<rules { try rule(offset + set + (try r.u16(offset + set + 2 + 2 * k))) }
        }
      case 3:
        let backtrack = try r.u16(offset + 2)
        let input = try r.u16(offset + 4 + 2 * backtrack)
        let lookaheadAt = offset + 6 + 2 * backtrack + 2 * input
        let lookahead = try r.u16(lookaheadAt)
        let recordsAt = lookaheadAt + 2 + 2 * lookahead
        let records = try r.u16(recordsAt)
        for k in 0..<records { try body(try r.u16(recordsAt + 2 + 4 * k + 2)) }
      default:
        throw TableReader.Malformed()
      }
    }
  }
}

// MARK: - Per thread

/// The fast path's switch and policy.
package enum FastShaping {
  /// Whether the lookups of opt-in features (`FeaturePolicy.optIn`: stylistic sets, character
  /// variants, fractions, figure styles…) are left out of the trigger set, as Core Text applies
  /// them only when a font's settings ask, which `FastShapingTriggers` reads. With them in,
  /// JetBrains Mono's digits and most of its lower case are triggers, and few labels qualify.
  package static let excludesOptInFeatures = true
}

/// One face as a thread's fast path reads it: what placing reads of it, and its printable ASCII
/// as glyphs and advances, so a plain label costs no Core Text call at all.
final class FastFace {
  let font: CTFont
  let oblique: Bool
  let faceKey: Int32
  let emSize: Float
  let lineMetrics: LineMetrics
  let triggers: FastShapingTriggers
  /// By character, 0x00 to 0x7F: the glyph and its advance, and whether it may take the path.
  private(set) var asciiGlyphs = ContiguousArray<CGGlyph>(repeating: 0, count: 128)
  private(set) var asciiAdvances = ContiguousArray<Double>(repeating: 0, count: 128)
  private var asciiPlain: (UInt64, UInt64) = (0, 0)
  /// ASCII characters whose glyph is a conditional trigger: fine when no rule matches.
  private var asciiConditional: (UInt64, UInt64) = (0, 0)

  init(_ face: ResolvedFace) {
    self.font = face.font
    self.oblique = face.oblique
    self.faceKey = FontManager.shared.faceKey(for: face.font, oblique: face.oblique)
    self.emSize = Float(CTFontGetSize(face.font))
    self.lineMetrics = face.metrics
    self.triggers = FontManager.shared.fastShapingTriggers(for: face.font)
    guard self.triggers.isEligible else { return }
    var characters = [UniChar](repeating: 0, count: 0x5F)
    for i in 0..<0x5F { characters[i] = UniChar(0x20 + i) }
    var glyphs = [CGGlyph](repeating: 0, count: 0x5F)
    var advances = [CGSize](repeating: .zero, count: 0x5F)
    CTFontGetGlyphsForCharacters(face.font, characters, &glyphs, 0x5F)
    CTFontGetAdvancesForGlyphs(face.font, .horizontal, glyphs, &advances, 0x5F)
    for i in 0..<0x5F {
      let character = 0x20 + i
      self.asciiGlyphs[character] = glyphs[i]
      self.asciiAdvances[character] = Double(advances[i].width)
      if glyphs[i] != 0, !self.triggers.contains(glyphs[i]) {
        if character < 64 { self.asciiPlain.0 |= 1 << UInt64(character) } else { self.asciiPlain.1 |= 1 << UInt64(character - 64) }
      } else if glyphs[i] != 0, !self.triggers.containsUnconditional(glyphs[i]) {
        if character < 64 { self.asciiConditional.0 |= 1 << UInt64(character) } else { self.asciiConditional.1 |= 1 << UInt64(character - 64) }
      }
    }
  }

  /// Whether ASCII `character` maps to a glyph of this face that no lookup touches.
  @inline(__always)
  func isPlainASCII(_ character: UInt16) -> Bool {
    character < 64
      ? self.asciiPlain.0 & (1 << UInt64(character)) != 0
      : character < 128 && self.asciiPlain.1 & (1 << UInt64(character - 64)) != 0
  }

  /// Whether ASCII `character` maps to a glyph only contextual lookups cover.
  @inline(__always)
  func isConditionalASCII(_ character: UInt16) -> Bool {
    character < 64
      ? self.asciiConditional.0 & (1 << UInt64(character)) != 0
      : character < 128 && self.asciiConditional.1 & (1 << UInt64(character - 64)) != 0
  }
}

/// A thread's fast-path state: its switch, its faces by font, and scratch for one paragraph's
/// characters, glyphs and advances, kept between paragraphs so a label allocates nothing.
package final class FastShapingState {
  // Per thread, read per label shaped: its fields skip the runtime exclusivity check.
  /// Off makes every paragraph take Core Text: the tests' and the benchmark's switch.
  @exclusivity(unchecked) package var isEnabled = true

  @exclusivity(unchecked) private var faces: [TextFont: FastFace] = [:]
  @exclusivity(unchecked) private var lastFont: TextFont? = nil
  @exclusivity(unchecked) private var lastFace: FastFace? = nil
  @exclusivity(unchecked) private var generation = FontManager.facesGeneration

  @exclusivity(unchecked) fileprivate var characters = Scratch<UInt16>()
  @exclusivity(unchecked) fileprivate var glyphs = Scratch<CGGlyph>()
  @exclusivity(unchecked) fileprivate var advances = Scratch<Double>()

  package init() {}

  deinit {
    self.characters.deallocate()
    self.glyphs.deallocate()
    self.advances.deallocate()
  }

  func face(for font: TextFont) -> FastFace {
    if self.generation != FontManager.facesGeneration {
      self.faces.removeAll(keepingCapacity: true)
      self.lastFont = nil
      self.lastFace = nil
      self.generation = FontManager.facesGeneration
    }
    if let lastFace = self.lastFace, self.lastFont == font { return lastFace }
    let face: FastFace
    if let found = self.faces[font] {
      face = found
    } else {
      if self.faces.count >= 256 { self.faces.removeAll(keepingCapacity: true) }
      face = FastFace(FontManager.shared.face(for: font))
      self.faces[font] = face
    }
    self.lastFont = font
    self.lastFace = face
    return face
  }
}

/// A growable buffer that keeps its memory.
fileprivate struct Scratch<Element> {
  private(set) var base = UnsafeMutablePointer<Element>.allocate(capacity: 64)
  private(set) var capacity = 64

  mutating func reserve(_ count: Int) {
    guard count > self.capacity else { return }
    let capacity = max(count, self.capacity * 2)
    self.base.deallocate()
    self.base = .allocate(capacity: capacity)
    self.capacity = capacity
  }

  func deallocate() { self.base.deallocate() }
}

// MARK: - Layout

/// What the fast path made of a paragraph.
package enum FastShapingResult {
  case layout(TextLayout)
  /// Its runs, fonts or characters need Core Text, at any width.
  case ineligible
  /// It would not fit on one line at this width; at a wider one it might.
  case tooWide
}

/// Whether a character other than ASCII may take the fast path: BMP Latin, Greek, Cyrillic,
/// punctuation and symbols that are not marks, controls, format or separator characters, nor
/// drawn from an emoji font. No right-to-left script lies in these ranges.
@inline(__always)
private func isPlainNonASCII(_ unit: UInt16) -> Bool {
  guard (0xA0..<0x530).contains(unit) || (0x1E00..<0x2C00).contains(unit) else { return false }
  // A fraction slash makes a shaper turn `frac` on around it.
  guard unit != 0x2044, let scalar = Unicode.Scalar(unit) else { return false }
  let properties = scalar.properties
  switch properties.generalCategory {
  case .nonspacingMark, .spacingMark, .enclosingMark, .control, .format, .surrogate, .privateUse, .unassigned,
       .lineSeparator, .paragraphSeparator:
    return false
  default:
    return !properties.isEmoji
  }
}

/// Lays `runs` out as `layoutText` would with Core Text, when they need no shaping and fit one
/// line of `maxSize`: the same glyphs, positions, line metrics, width and decorations as
/// `ParagraphShaper.place` gives, from the faces' cmaps and advances.
package func fastLayoutText(
  runs: [TextRunInput], paragraph: TextParagraph, maxSize: float2, keepsFirstLine: Bool
) -> FastShapingResult {
  let thread = CoreThreadState.current
  let state = thread.fastShaping
  guard state.isEnabled, let first = runs.first, first.style.font.size > 0, first.style.font.size.isFinite else {
    return .ineligible
  }

  // Characters, glyphs and advances of every run, end to end; faces resolved once per run.
  var length = 0
  for run in runs {
    // Kerning and tracking are Core Text attributes; a baseline offset is applied in `place`.
    guard run.style.kerning == 0, run.style.tracking == 0, run.style.font.size > 0, run.style.font.size.isFinite
    else { return .ineligible }
    length += run.string.utf16.count
  }
  guard length > 0 else { return .ineligible }
  state.characters.reserve(length)
  state.glyphs.reserve(length)
  state.advances.reserve(length)
  let characters = state.characters.base
  let glyphs = state.glyphs.base
  let advances = state.advances.base

  var count = 0
  var total: Double = 0
  for run in runs {
    let face = state.face(for: run.style.font)
    guard face.triggers.isEligible else { return .ineligible }
    let start = count
    var ascii = true
    for unit in run.string.utf16 {
      characters[count] = unit
      count += 1
      if unit >= 0x80 { ascii = false }
    }
    // Whether the run holds a glyph only contextual lookups cover: then a rule must not match.
    var conditional = false
    if ascii {
      for i in start..<count {
        let unit = characters[i]
        if !face.isPlainASCII(unit) {
          guard face.isConditionalASCII(unit) else { return .ineligible }
          conditional = true
        }
        glyphs[i] = face.asciiGlyphs[Int(unit)]
        let advance = face.asciiAdvances[Int(unit)]
        advances[i] = advance
        total += advance
      }
      if conditional {
        // A context may reach into a neighbouring run Core Text shapes with it.
        guard runs.count == 1, !face.triggers.contextMatches(glyphs + start, count: count - start) else {
          return .ineligible
        }
      }
      continue
    }
    for i in start..<count where !face.isPlainASCII(characters[i]) && !face.isConditionalASCII(characters[i]) {
      guard characters[i] >= 0x80, isPlainNonASCII(characters[i]) else { return .ineligible }
    }
    // A missing glyph comes back as 0: a fallback font's character.
    CTFontGetGlyphsForCharacters(face.font, characters + start, glyphs + start, count - start)
    for i in start..<count {
      if glyphs[i] == 0 || face.triggers.containsUnconditional(glyphs[i]) { return .ineligible }
      if face.triggers.contains(glyphs[i]) { conditional = true }
    }
    if conditional {
      guard runs.count == 1, !face.triggers.contextMatches(glyphs + start, count: count - start) else {
        return .ineligible
      }
    }
    withUnsafeTemporaryAllocation(of: CGSize.self, capacity: count - start) { sizes in
      CTFontGetAdvancesForGlyphs(face.font, .horizontal, glyphs + start, sizes.baseAddress!, count - start)
      for i in 0..<(count - start) {
        let advance = Double(sizes[i].width)
        advances[start + i] = advance
        total += advance
      }
    }
  }

  // Trailing spaces hang past the width, as Core Text's trailing whitespace; another kind of
  // space there is left to it.
  var trailing: Double = 0
  var end = count
  while end > 0, characters[end - 1] == 0x20 {
    end -= 1
    trailing += advances[end]
  }
  if end > 0, characters[end - 1] >= 0x80, Unicode.Scalar(characters[end - 1])?.properties.isWhitespace ?? true {
    return .ineligible
  }
  // One line: Core Text keeps a line whose width without trailing whitespace is within the
  // width, and a little past it.
  let maxWidth = Double(min(maxSize.x, 1e7))
  guard total - trailing <= maxWidth else { return .tooWide }

  // The line box, as `place` takes it: the first run's face at least, then each run's,
  // raised or lowered by its baseline offset.
  let base = state.face(for: first.style.font).lineMetrics
  var ascent = base.ascent
  var descent = base.descent
  var leading = base.leading
  for index in runs.indices where !runs[index].string.isEmpty {
    let metrics = state.face(for: runs[index].style.font).lineMetrics
    let offset = runs[index].style.baselineOffset
    ascent = max(ascent, metrics.ascent + offset)
    descent = max(descent, metrics.descent - offset)
    leading = max(leading, metrics.leading)
  }
  let bottom = ascent + descent + leading
  guard bottom <= maxSize.y + 1e-3 || keepsFirstLine else {
    // Not even the first line fits, and it need not stay: nothing is laid out.
    return .layout(TextLayout(fontScale: 1))
  }

  let width = Float(total - trailing)
  var line = TextLine(top: 0, baseline: ascent, width: width, start: 0, end: Int32(count))
  line.glyphs.reserveCapacity(count)
  var x: Double = 0
  var at = 0
  for (index, run) in runs.enumerated() {
    let runLength = run.string.utf16.count
    guard runLength > 0 else { continue }
    let style = run.style
    let face = state.face(for: style.font)
    let offset = style.baselineOffset
    let firstX = Float(x)
    var runWidth: Double = 0
    for i in at..<(at + runLength) {
      let metrics = FontManager.shared.glyphMetrics(
        face: face.faceKey, font: face.font, glyph: glyphs[i], oblique: face.oblique, thread: thread
      )
      if metrics.hasOutline {
        line.glyphs.append(PlacedGlyph(
          metrics: metrics, origin: float2(Float(x), 0 + offset), emSize: face.emSize, run: UInt16(truncatingIfNeeded: index),
          cluster: Int32(i), advance: Float(advances[i])
        ))
      }
      x += advances[i]
      runWidth += advances[i]
    }
    at += runLength

    if style.underline || style.strikethrough {
      let start = firstX
      let end = min(start + Float(runWidth), width)
      guard end > start else { continue }
      let font = face.font
      let thickness = max(Float(CTFontGetUnderlineThickness(font)), 0.5)
      if style.underline {
        let centre = line.baseline - (Float(CTFontGetUnderlinePosition(font)) + offset)
        ParagraphShaper.addDecoration(&line, start, end, centre, thickness, index, strike: false)
      }
      if style.strikethrough {
        let centre = line.baseline - (Float(CTFontGetXHeight(font)) * 0.5 + offset)
        ParagraphShaper.addDecoration(&line, start, end, centre, thickness, index, strike: true)
      }
    }
  }

  var layout = TextLayout(fontScale: 1, lines: [line])
  layout.size.y = bottom
  layout.align(to: maxSize.x, paragraph.alignment)
  return .layout(layout)
}
