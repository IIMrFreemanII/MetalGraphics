import CoreText
import Foundation

public struct TextStyle: Sendable {
  public var color: float4
  public var fontSize: Float
  /// nil is the system font.
  public var font: SDFFont?

  public init(color: float4 = .black, fontSize: Float = 16, font: SDFFont? = nil) {
    self.color = color
    self.fontSize = fontSize
    self.font = font
  }

  package var textFont: TextFont { TextFont(font: self.font, size: self.fontSize) }
}

/// How the lines of a text line up with one another, as SwiftUI's `multilineTextAlignment`.
public enum TextAlignment: Hashable, Sendable {
  case leading, center, trailing

  package var factor: Float {
    switch self {
    case .leading: 0
    case .center: 0.5
    case .trailing: 1
    }
  }
}

/// Where a text that does not fit loses characters to an ellipsis.
public enum TextTruncationMode: Hashable, Sendable {
  case head, tail, middle
}

/// One glyph quad, laid out in the same memory as `Glyph` in Shaders.metal.
struct Glyph {
  /// Top left corner, y down.
  package var position = float2()
  package var size = float2()
  /// Region of the SDF atlas.
  package var uvMin = float2()
  package var uvMax = float2()
  package var color = float4(0, 0, 0, 1)
  package var depth = Float()
  /// Scales an em distance from the atlas to points.
  package var fontSize = Float()
  /// A shadow's blur, as a standard deviation in points; 0 for a glyph drawn sharp.
  package var blur = Float()

  package var bounds: BoundingBox2D {
    // A blurred glyph reaches past its quad; `compute2D` extends its distance field there.
    BoundingBox2D(center: self.position + self.size * 0.5, size: self.size + 2 * self.blur * ShadowState.reach)
  }
}

package struct PlacedGlyph {
  package var metrics: GlyphMetrics
  /// Glyph origin relative to the start of its line's baseline, in points, y up.
  package var origin: float2
  /// The point size of the font it was shaped in: what its em metrics scale by.
  package var emSize: Float
  /// Index of the run it belongs to, for its colour.
  package var run: UInt16
  /// Where in the text, in UTF-16 units, the characters it draws start: what a selection maps a
  /// point to and a range back to positions with.
  package var cluster: Int32 = 0
  /// How far it moves the pen, in points: where the next character starts when nothing is
  /// between them.
  package var advance: Float = 0
}

/// An underline or a strikethrough under part of one line.
package struct TextDecorationSegment {
  /// Top left, relative to the line's leading edge and the top of the text, y down.
  package var origin: float2
  package var size: float2
  package var run: UInt16
  package var isStrikethrough: Bool
}

package struct TextLine {
  package init(
    top: Float, baseline: Float, x: Float = 0, width: Float = 0, glyphs: [PlacedGlyph] = [],
    decorations: [TextDecorationSegment] = [], start: Int32 = 0, end: Int32 = 0
  ) {
    self.start = start
    self.end = end
    self.top = top
    self.baseline = baseline
    self.x = x
    self.width = width
    self.glyphs = glyphs
    self.decorations = decorations
  }

  /// Distance from the top of the text to the top of this line, in points.
  package var top: Float
  /// Distance from the top of the text to this line's baseline, in points.
  package var baseline: Float
  /// How far the line is indented to align it, from the text's leading edge.
  package var x: Float = 0
  /// Without trailing whitespace.
  package var width: Float = 0
  package var glyphs: [PlacedGlyph] = []
  package var decorations: [TextDecorationSegment] = []
  /// The UTF-16 range of the text the line holds, its line break included.
  package var start: Int32 = 0
  package var end: Int32 = 0
}

/// Text shaped and broken into lines, ready to draw. Positions are relative to the top left
/// corner of the text, so a layout can be drawn anywhere without redoing it.
public struct TextLayout {
  package init(fontScale: Float = 1, lines: [TextLine] = []) {
    self.fontScale = fontScale
    self.lines = lines
  }

  public package(set) var size = float2()
  /// Some of the text did not fit and was cut, at an ellipsis.
  public internal(set) var isTruncated = false
  /// What the fonts were shrunk by to fit, by `minimumScaleFactor`; 1 when they were not.
  public internal(set) var fontScale: Float = 1
  package var lines: [TextLine] = []
}

/// A stretch of text in one style, shaped as part of a paragraph.
package struct TextRunInput: Equatable {
  package init(string: String, style: TextRunStyle) {
    self.string = string
    self.style = style
  }

  package var string: String
  package var style: TextRunStyle
}

/// What shapes a run. Colours are not part of it: they change what is drawn, never the layout.
package struct TextRunStyle: Equatable {
  package init(font: TextFont, kerning: Float = 0, tracking: Float = 0, baselineOffset: Float = 0, underline: Bool = false, strikethrough: Bool = false) {
    self.font = font
    self.underline = underline
    self.strikethrough = strikethrough
    self.kerning = kerning
    self.tracking = tracking
    self.baselineOffset = baselineOffset
  }

  package var font: TextFont
  package var kerning: Float = 0
  package var tracking: Float = 0
  package var baselineOffset: Float = 0
  package var underline = false
  package var strikethrough = false
}

/// How a paragraph breaks into lines and lines up.
package struct TextParagraph: Equatable {
  package init(lineLimit: Int? = nil, alignment: TextAlignment = .leading, truncation: TextTruncationMode = .tail, lineSpacing: Float = 0, minimumScaleFactor: Float = 1) {
    self.lineLimit = lineLimit
    self.alignment = alignment
    self.truncation = truncation
    self.lineSpacing = lineSpacing
    self.minimumScaleFactor = minimumScaleFactor
  }

  /// nil for as many as fit.
  package var lineLimit: Int? = nil
  package var alignment: TextAlignment = .leading
  package var truncation: TextTruncationMode = .tail
  package var lineSpacing: Float = 0
  package var minimumScaleFactor: Float = 1
}

/// Shapes `text` with CoreText (kerning, ligatures, combining marks, font fallback) and wraps it
/// at words to fit `maxSize.x`. Lines that would not fit in `maxSize.y` are dropped — all but the
/// first when `keepsFirstLine` is set.
public func layoutText(
  _ text: String, style: TextStyle = TextStyle(), maxSize: float2? = nil, keepsFirstLine: Bool = false
) -> TextLayout {
  layoutText(
    runs: [TextRunInput(string: text, style: TextRunStyle(font: style.textFont))], paragraph: TextParagraph(),
    maxSize: maxSize, keepsFirstLine: keepsFirstLine
  )
}

/// Shapes `runs` as one paragraph and breaks it into lines that fit `maxSize`.
///
/// Lines stop at `paragraph.lineLimit`, or at the last that fits the height; if text is left, the
/// last line kept ends in an ellipsis (or starts with, or has one in the middle, by
/// `paragraph.truncation`). Then, if `minimumScaleFactor` allows it, the fonts shrink until it
/// all fits, or as far as allowed.
package func layoutText(
  runs: [TextRunInput], paragraph: TextParagraph, maxSize: float2?, keepsFirstLine: Bool,
  source: ShapingSource? = nil
) -> TextLayout {
  let maxSize = maxSize ?? float2(repeating: .greatestFiniteMagnitude)
  // A caller with a source of its own (a retained `Text`) asked the fast path already.
  if source == nil, case .layout(let layout) = fastLayoutText(
    runs: runs, paragraph: paragraph, maxSize: maxSize, keepsFirstLine: keepsFirstLine
  ) {
    return layout
  }
  let layout = shapeParagraph(runs, paragraph, maxSize, keepsFirstLine, scale: 1, source: source)
  let minimum = min(max(paragraph.minimumScaleFactor, 0.01), 1)
  guard layout.isTruncated, minimum < 1 else { return layout }

  // At most seven more shapings, and only for text that does not fit: the smallest allowed
  // first, then a bisection between it and full size.
  var fitting = shapeParagraph(runs, paragraph, maxSize, keepsFirstLine, scale: minimum)
  guard !fitting.isTruncated else { return fitting }
  var low = minimum
  var high: Float = 1
  for _ in 0..<6 {
    let scale = (low + high) * 0.5
    let attempt = shapeParagraph(runs, paragraph, maxSize, keepsFirstLine, scale: scale)
    if attempt.isTruncated {
      high = scale
    } else {
      low = scale
      fitting = attempt
    }
  }
  return fitting
}

public func measureText(_ text: String, style: TextStyle = TextStyle(), maxSize: float2? = nil) -> float2 {
  layoutText(text, style: style, maxSize: maxSize).size
}

/// Where a caret goes in `text` set on one line: before each character, then after the last —
/// `text.count + 1` offsets from the leading edge, in points. One CoreText line, so it costs one
/// shaping however many offsets are read. Unlike `measureText`, trailing spaces count.
public func caretOffsets(_ text: String, font: TextFont) -> [Float] {
  var offsets: [Float] = [0]
  guard !text.isEmpty, font.size > 0, font.size.isFinite else { return offsets }
  offsets.reserveCapacity(text.count + 1)
  let ctFont = FontManager.shared.face(for: font).font
  let string = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): ctFont])
  let line = CTLineCreateWithAttributedString(string)
  var utf16 = 0
  for character in text {
    utf16 += character.utf16.count
    offsets.append(Float(CTLineGetOffsetForStringIndex(line, utf16, nil)))
  }
  return offsets
}

/// Where a caret at UTF-16 `offset` goes in `text` set on one line, in points from the leading
/// edge: one shaping, no array. Trailing spaces count, as in `caretOffsets`.
public func caretOffset(_ text: String, utf16 offset: Int, font: TextFont) -> Float {
  guard offset > 0, !text.isEmpty, font.size > 0, font.size.isFinite else { return 0 }
  let ctFont = FontManager.shared.face(for: font).font
  let string = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): ctFont])
  let line = CTLineCreateWithAttributedString(string)
  return Float(CTLineGetOffsetForStringIndex(line, min(offset, string.length), nil))
}

public func caretOffsets(_ text: String, style: TextStyle = TextStyle()) -> [Float] {
  caretOffsets(text, font: style.textFont)
}

// MARK: - Shaping

/// Which run a stretch of the attributed string came from, as an `NSNumber`.
let runAttribute = NSAttributedString.Key("MetalGraphics.run")
/// `runAttribute` as the key a run's attribute dictionary is read with.
nonisolated(unsafe) private let runAttributeKey = "MetalGraphics.run" as CFString

/// A run's attribute for `key`, read straight from its CFDictionary: no bridging to Swift, which
/// placing a line did for every run, several times.
@inline(__always)
private func runAttributeValue(_ run: CTRun, _ key: CFString) -> UnsafeRawPointer? {
  CFDictionaryGetValue(CTRunGetAttributes(run), Unmanaged.passUnretained(key).toOpaque())
}

/// The font a run was set in: its own, or the fallback for characters it has no glyph for.
@inline(__always)
private func runFontOf(_ run: CTRun) -> CTFont {
  unsafeBitCast(runAttributeValue(run, kCTFontAttributeName)!, to: CTFont.self)
}

/// Font sizes land on quarter points when shrunk, so a bisection reuses faces between texts.
private func scaledSize(_ size: Float, _ scale: Float) -> Float {
  scale == 1 ? size : (size * scale * 4).rounded(.down) / 4
}

/// What shaping a paragraph's runs at one scale builds before it breaks lines: the faces, the
/// attributed string and its typesetter, the expensive part (`CTTypesetterCreateWithAttributedString`
/// was 40 % of a resize frame). A `Text` keeps one while its runs stay the same, so a new width
/// only breaks lines again.
final package class ShapingSource {
  package let runs: [TextRunInput]
  package let scale: Float
  package let faces: [ResolvedFace]
  package let string: NSAttributedString
  package let typesetter: CTTypesetter
  /// Where each run starts in `string`, in UTF-16 units, when neighbouring runs that shape
  /// alike were set as one stretch (`merged`): what a glyph's run is found by, from its
  /// cluster. Empty when every run is a stretch of its own.
  package let runStarts: [Int32]
  /// What `ParagraphShaper.truncatedLine` makes before it cuts to a width: the rest of the
  /// paragraph from a line's start as one line, and the ellipsis. Width-independent, so a new
  /// width only truncates again.
  package var cutLines: [Int: (line: CTLine, token: CTLine)] = [:]

  package init?(runs: [TextRunInput], scale: Float) {
    guard let first = runs.first, first.style.font.size > 0, first.style.font.size.isFinite else { return nil }
    var faces: [ResolvedFace] = []
    faces.reserveCapacity(runs.count)
    // Neighbouring runs that shape alike (the same font, kerning, tracking and baseline, and no
    // decoration, which is drawn per run) are one stretch of the string, tagged with the first
    // one's index: a typesetter's cost grows with its attribute runs, and highlighted code is
    // a run per token (a 22-line Swift block, 417 runs, took 4.5 ms to set, 0.7 ms as one).
    // Each glyph still gets its own run, by its cluster (`runStarts`).
    let string = NSMutableAttributedString()
    var starts: [Int32] = []
    starts.reserveCapacity(runs.count)
    var merged = false
    var stretch = -1
    var stretchStart = 0
    var length = 0
    func close(_ end: Int) {
      guard stretch >= 0, end > stretchStart else { return }
      let run = runs[stretch]
      var attributes: [NSAttributedString.Key: Any] = [
        .init(kCTFontAttributeName as String): faces[stretch].font,
        runAttribute: NSNumber(value: stretch),
      ]
      if run.style.kerning != 0 {
        attributes[.init(kCTKernAttributeName as String)] = NSNumber(value: run.style.kerning * scale)
      }
      if run.style.tracking != 0 {
        attributes[.init(kCTTrackingAttributeName as String)] = NSNumber(value: run.style.tracking * scale)
      }
      string.setAttributes(attributes, range: NSRange(location: stretchStart, length: end - stretchStart))
    }
    string.beginEditing()
    for (index, run) in runs.enumerated() {
      let face = FontManager.shared.face(for: run.style.font.withSize(scaledSize(run.style.font.size, scale)))
      faces.append(face)
      starts.append(Int32(length))
      guard !run.string.isEmpty else { continue }
      let units = run.string.utf16.count
      if stretch >= 0, Self.shapesAlike(runs[stretch].style, run.style) {
        merged = true
      } else {
        close(length)
        stretch = index
        stretchStart = length
      }
      string.mutableString.append(run.string)
      length += units
    }
    close(length)
    string.endEditing()
    self.runs = runs
    self.scale = scale
    self.faces = faces
    self.string = string
    self.runStarts = merged ? starts : []
    self.typesetter = CTTypesetterCreateWithAttributedString(string)
    CoreThreadState.current.shapingSourcesMade &+= 1
  }

  /// Whether two neighbouring runs can be set as one stretch: what shaping reads of them is the
  /// same, and neither is decorated (an underline or a strikethrough is measured per run).
  @inline(__always)
  static func shapesAlike(_ a: TextRunStyle, _ b: TextRunStyle) -> Bool {
    a == b && !a.underline && !a.strikethrough
  }

  /// Whether this was built from `runs` at `scale`.
  package func matches(_ runs: [TextRunInput], scale: Float) -> Bool {
    self.scale == scale && self.runs == runs
  }

  /// This thread's source for `runs` at `scale`: the one a text on this thread made before, or
  /// a new one kept for the next (see `ShapingCache`). Nil for runs that cannot be shaped.
  package static func shared(runs: [TextRunInput], scale: Float) -> ShapingSource? {
    CoreThreadState.current.shapingCache.source(runs: runs, scale: scale)
  }

  /// Where each line ends, as an index into `string`, for lines broken at `maxWidth` (a point
  /// width, as `ParagraphShaper.maxWidth` is): the breaks `shapeParagraph` makes, with no line
  /// made or placed.
  package func lineBreaks(maxWidth: Double) -> [Int] {
    let length = self.string.length
    var breaks: [Int] = []
    var start = 0
    while start < length {
      var count = CTTypesetterSuggestLineBreak(self.typesetter, start, maxWidth)
      if count <= 0 {
        count = max(CTTypesetterSuggestClusterBreak(self.typesetter, start, maxWidth), 1)
      }
      start += count
      breaks.append(start)
    }
    return breaks
  }
}

extension TextRunInput {
  /// Everything `ShapingSource.init(runs:scale:)` and the shaper read of a run.
  fileprivate func hash(into hasher: inout Hasher) {
    hasher.combine(self.string)
    hasher.combine(self.style.font)
    hasher.combine(self.style.kerning)
    hasher.combine(self.style.tracking)
    hasher.combine(self.style.baselineOffset)
    hasher.combine(self.style.underline)
    hasher.combine(self.style.strikethrough)
  }
}

/// A thread's shaped sources, by the runs and scale they were built from: texts that show the
/// same string in the same style share one attributed string and typesetter instead of each
/// building their own, and the immediate UI, which passes none, finds the one it made for a
/// last width. Least recently used goes first, by a use counter (the core has no frame clock).
///
/// Sharing is safe because a source is read-only apart from `ShapingSource.cutLines`, whose
/// entries depend only on the source's own string and attributes (a line's start and the
/// truncation type key them; the width is applied after, to a copy), and because a cache and its
/// sources never leave their thread.
package struct ShapingCache {
  package static let defaultCapacity = 512

  private struct Entry {
    var runs: [TextRunInput]
    var scale: Float
    var source: ShapingSource
    var used: UInt64
  }

  package let capacity: Int
  /// By a hash of the key; an entry whose runs differ from the asker's (a collision) is replaced.
  private var entries: [Int: Entry] = [:]
  private var counter: UInt64 = 0
  /// The faces `FontManager` had resolved when the entries were made.
  private var generation = FontManager.facesGeneration

  package init(capacity: Int = ShapingCache.defaultCapacity) {
    self.capacity = max(capacity, 1)
  }

  package var count: Int { self.entries.count }

  package mutating func source(runs: [TextRunInput], scale: Float) -> ShapingSource? {
    if self.generation != FontManager.facesGeneration {
      // `TextFont.systemFamily` changed: what was shaped holds the old faces.
      self.entries.removeAll(keepingCapacity: true)
      self.generation = FontManager.facesGeneration
    }
    var hasher = Hasher()
    hasher.combine(runs.count)
    for run in runs { run.hash(into: &hasher) }
    hasher.combine(scale)
    let key = hasher.finalize()

    self.counter &+= 1
    if var entry = self.entries[key], entry.scale == scale, entry.runs == runs {
      entry.used = self.counter
      self.entries[key] = entry
      return entry.source
    }
    guard let source = ShapingSource(runs: runs, scale: scale) else { return nil }
    if self.entries[key] == nil, self.entries.count >= self.capacity,
       let oldest = self.entries.min(by: { $0.value.used < $1.value.used })?.key {
      self.entries.removeValue(forKey: oldest)
    }
    self.entries[key] = Entry(runs: runs, scale: scale, source: source, used: self.counter)
    return source
  }
}

private func shapeParagraph(
  _ runs: [TextRunInput], _ paragraph: TextParagraph, _ maxSize: float2, _ keepsFirstLine: Bool, scale: Float,
  source: ShapingSource? = nil
) -> TextLayout {
  var layout = TextLayout(fontScale: scale)
  let reused = source.flatMap { $0.scale == scale ? $0 : nil }
  guard let source = reused ?? ShapingSource.shared(runs: runs, scale: scale) else {
    return layout
  }
  let faces = source.faces
  let string = source.string

  var shaper = ParagraphShaper(
    runs: runs, faces: faces, string: string, typesetter: source.typesetter, maxSize: maxSize, scale: scale
  )
  shaper.source = source
  shaper.runStarts = source.runStarts
  let lineSpacing = paragraph.lineSpacing
  let lineLimit = paragraph.lineLimit.map { max($0, 1) }
  // a line whose bottom lands a hair past the limit through float error still fits
  let fits = { (bottom: Float) in bottom <= maxSize.y + 1e-3 }

  let length = string.length
  var start = 0
  var lastStart = 0
  var bottom: Float = 0
  while start < length {
    var count = CTTypesetterSuggestLineBreak(shaper.typesetter, start, shaper.maxWidth)
    if count <= 0 {
      // not even one cluster fits, so it overflows on a line of its own
      count = max(CTTypesetterSuggestClusterBreak(shaper.typesetter, start, shaper.maxWidth), 1)
    }
    let top = layout.lines.isEmpty ? 0 : bottom + lineSpacing
    var placed = shaper.place(CTTypesetterCreateLine(shaper.typesetter, CFRange(location: start, length: count)), top: top)
    if !fits(placed.bottom), !(keepsFirstLine && layout.lines.isEmpty) {
      // The text from `start` on is dropped: the line before takes the ellipsis.
      if let last = layout.lines.indices.last {
        let truncated = shaper.place(shaper.truncatedLine(from: lastStart, paragraph.truncation), top: layout.lines[last].top)
        layout.lines[last] = truncated.line
        bottom = truncated.bottom
        layout.isTruncated = true
      }
      break
    }
    if let lineLimit, layout.lines.count + 1 >= lineLimit, start + count < length {
      placed = shaper.place(shaper.truncatedLine(from: start, paragraph.truncation), top: top)
      layout.lines.append(placed.line)
      bottom = placed.bottom
      layout.isTruncated = true
      break
    }
    layout.lines.append(placed.line)
    bottom = placed.bottom
    lastStart = start
    start += count
  }

  // An empty text, or one ending in a newline, still has a line to put the caret on.
  let text = string.string
  if !layout.isTruncated, text.isEmpty || text.last!.isNewline, lineLimit.map({ layout.lines.count < $0 }) ?? true {
    let top = layout.lines.isEmpty ? 0 : bottom + lineSpacing
    if fits(top + shaper.baseHeight) || (keepsFirstLine && layout.lines.isEmpty) {
      bottom = top + shaper.baseHeight
    }
  }

  layout.size.y = bottom
  layout.align(to: maxSize.x, paragraph.alignment)
  return layout
}

extension TextLayout {
  /// Sets the width of the layout, the widest line within `maxWidth`, and lines the lines up in
  /// it by `alignment`: all of what a new width changes in lines that break the same way.
  package mutating func align(to maxWidth: Float, _ alignment: TextAlignment) {
    var width: Float = 0
    for line in self.lines {
      width = max(width, min(line.width, maxWidth))
    }
    self.size.x = width
    let factor = alignment.factor
    if factor > 0 {
      for index in self.lines.indices {
        self.lines[index].x = max(width - self.lines[index].width, 0) * factor
      }
    } else {
      for index in self.lines.indices where self.lines[index].x != 0 {
        self.lines[index].x = 0
      }
    }
  }
}

/// A paragraph's placing state, a class so `place` can fill it while the shaper stays a value.
fileprivate final class PlacementContext {
  let thread = CoreThreadState.current
  private var keys: [(font: CTFont, oblique: Bool, key: Int32)] = []

  /// `FontManager.faceKey(for:oblique:)`, asked of the manager once per distinct font. A
  /// paragraph has a handful, so a linear search.
  func faceKey(for font: CTFont, oblique: Bool) -> Int32 {
    for entry in self.keys where entry.oblique == oblique && entry.font === font {
      return entry.key
    }
    let key = FontManager.shared.faceKey(for: font, oblique: oblique)
    self.keys.append((font, oblique, key))
    return key
  }
}

/// The state of shaping one paragraph: its string, typesetter and faces. Also what an editor's
/// `shapeLine` places its lines with.
struct ParagraphShaper {
  /// Where cut lines are kept between shapings of the same runs, when there is one.
  package var source: ShapingSource? = nil
  /// Where each run starts in `string`, when stretches hold several (`ShapingSource.runStarts`):
  /// a glyph's run is then found by its cluster. Empty: a stretch is one run.
  package var runStarts: [Int32] = []
  package let runs: [TextRunInput]
  package let faces: [ResolvedFace]
  package let string: NSAttributedString
  package let typesetter: CTTypesetter
  package let maxWidth: Double
  package let scale: Float
  /// The first run's font: the least a line is tall, and the height of an empty one.
  package let baseAscent: Float
  package let baseDescent: Float
  package let baseLeading: Float

  package var baseHeight: Float { self.baseAscent + self.baseDescent + self.baseLeading }

  /// What placing this paragraph's lines reads again and again: the thread's glyph tables, once,
  /// and the face key of each font the runs use, once, not a lock per run.
  fileprivate let context = PlacementContext()

  /// `base` is the face no line is shorter than, the first run's when nil.
  package init(
    runs: [TextRunInput], faces: [ResolvedFace], string: NSAttributedString, typesetter: CTTypesetter? = nil,
    maxSize: float2, scale: Float, base: ResolvedFace? = nil
  ) {
    self.runs = runs
    self.faces = faces
    self.string = string
    self.typesetter = typesetter ?? CTTypesetterCreateWithAttributedString(string)
    self.maxWidth = Double(min(maxSize.x, 1e7))
    self.scale = scale
    let base = (base ?? faces[0]).metrics
    self.baseAscent = base.ascent
    self.baseDescent = base.descent
    self.baseLeading = base.leading
  }

  /// The text from `start` to the end of its paragraph, cut to fit one line, with an ellipsis
  /// where it was cut — or at its end, if more paragraphs follow.
  package func truncatedLine(from start: Int, _ mode: TextTruncationMode) -> CTLine {
    let type: CTLineTruncationType = switch mode {
    case .head: .start
    case .middle: .middle
    case .tail: .end
    }
    if let cached = self.source?.cutLines[start * 4 + Int(type.rawValue)] {
      return CTLineCreateTruncatedLine(cached.line, self.maxWidth, type, cached.token) ?? cached.line
    }
    let text = self.string.string as NSString
    let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
    var end = NSMaxRange(paragraph)
    let more = end < text.length
    while end > start, let scalar = Unicode.Scalar(text.character(at: end - 1)),
          CharacterSet.newlines.contains(scalar) {
      end -= 1
    }
    let attributes = self.string.attributes(at: max(min(end, text.length) - 1, 0), effectiveRange: nil)
    let token = NSAttributedString(string: "\u{2026}", attributes: attributes)

    let cut = NSMutableAttributedString(attributedString: self.string.attributedSubstring(from: NSRange(location: start, length: end - start)))
    if more, mode == .tail {
      cut.append(token)
    }
    let line = CTLineCreateWithAttributedString(cut)
    let tokenLine = CTLineCreateWithAttributedString(token)
    self.source?.cutLines[start * 4 + Int(type.rawValue)] = (line, tokenLine)
    return CTLineCreateTruncatedLine(line, self.maxWidth, type, tokenLine) ?? line
  }

  private func runIndex(_ run: CTRun) -> Int {
    var index = 0
    guard let value = runAttributeValue(run, runAttributeKey),
          CFNumberGetValue(unsafeBitCast(value, to: CFNumber.self), .longType, &index)
    else { return self.runs.count - 1 }
    return index
  }

  /// Lays `line` out with its top at `top`: its glyphs, decorations and width.
  package func place(_ line: CTLine, top: Float) -> (line: TextLine, bottom: Float) {
    // Read as a CFArray: bridging it to `[CTRun]` copies it, on every line of every new width.
    let glyphRuns = CTLineGetGlyphRuns(line)
    let runCount = CFArrayGetCount(glyphRuns)
    @inline(__always) func run(_ i: Int) -> CTRun {
      unsafeBitCast(CFArrayGetValueAtIndex(glyphRuns, i), to: CTRun.self)
    }

    return withUnsafeTemporaryAllocation(of: Int.self, capacity: max(runCount, 1)) { indices in
      // Tall as its tallest run, raised or lowered by its baseline offset, and never less than
      // the first font, so a line of one font measures as that font.
      var ascent = self.baseAscent
      var descent = self.baseDescent
      var leading = self.baseLeading
      for r in 0..<runCount {
        let run = run(r)
        let index = self.runIndex(run)
        indices[r] = index
        let offset = self.runs[index].style.baselineOffset * self.scale
        let metrics: LineMetrics
        let face = self.faces[index]
        let runFont = runFontOf(run)
        if let own = face.lineMetrics, CFEqual(runFont, face.font) {
          // Its face's line box. A fallback font in the run keeps its own.
          metrics = own
        } else {
          var runAscent: CGFloat = 0
          var runDescent: CGFloat = 0
          var runLeading: CGFloat = 0
          CTRunGetTypographicBounds(run, CFRange(), &runAscent, &runDescent, &runLeading)
          metrics = LineMetrics(ascent: Float(runAscent), descent: Float(runDescent), leading: Float(runLeading))
        }
        ascent = max(ascent, metrics.ascent + offset)
        descent = max(descent, metrics.descent - offset)
        leading = max(leading, metrics.leading)
      }

      let width = Float(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
      var textLine = TextLine(top: top, baseline: top + ascent, width: width)
      let range = CTLineGetStringRange(line)
      textLine.start = Int32(range.location)
      textLine.end = Int32(range.location + range.length)
      // an upper bound: a glyph without an outline (a space) is left out
      textLine.glyphs.reserveCapacity(CTLineGetGlyphCount(line))
      let thread = self.context.thread
      for r in 0..<runCount {
        let run = run(r)
        let index = indices[r]
        let style = self.runs[index].style
        let oblique = self.faces[index].oblique
        let offset = style.baselineOffset * self.scale
        // a fallback font when the run's font has no glyph for its characters
        let runFont = runFontOf(run)
        let face = self.context.faceKey(for: runFont, oblique: oblique)
        let emSize = Float(CTFontGetSize(runFont))
        let glyphCount = CTRunGetGlyphCount(run)
        // An attachment's placeholder: its space is kept, and its element drawn there instead.
        let isAttachment = runAttributeValue(run, kCTRunDelegateAttributeName) != nil
        // On the stack: a line's runs are placed on every new width of a live resize.
        var firstX: Float = 0
        withUnsafeTemporaryAllocation(of: CGGlyph.self, capacity: max(glyphCount, 1)) { glyphs in
          withUnsafeTemporaryAllocation(of: CGPoint.self, capacity: max(glyphCount, 1)) { positions in
          withUnsafeTemporaryAllocation(of: CFIndex.self, capacity: max(glyphCount, 1)) { clusters in
          withUnsafeTemporaryAllocation(of: CGSize.self, capacity: max(glyphCount, 1)) { advances in
            guard glyphCount > 0, let glyphBase = glyphs.baseAddress, let positionBase = positions.baseAddress,
                  let clusterBase = clusters.baseAddress, let advanceBase = advances.baseAddress else { return }
            CTRunGetGlyphs(run, CFRange(), glyphBase)
            CTRunGetPositions(run, CFRange(), positionBase)
            CTRunGetStringIndices(run, CFRange(), clusterBase)
            CTRunGetAdvances(run, CFRange(), advanceBase)
            firstX = Float(positionBase[0].x)
            guard !isAttachment else { return }
            let starts = self.runStarts
            var glyphRun = index
            for i in 0..<glyphCount {
              let metrics = FontManager.shared.glyphMetrics(
                face: face, font: runFont, glyph: glyphBase[i], oblique: oblique, thread: thread
              )
              if metrics.hasOutline {
                // In a stretch of several runs, the run its cluster falls in: on from the last
                // glyph's, as clusters rise along a line (from the stretch's first otherwise).
                if !starts.isEmpty {
                  let cluster = Int32(truncatingIfNeeded: clusterBase[i])
                  glyphRun = Self.run(containing: cluster, from: starts[glyphRun] <= cluster ? glyphRun : index, starts)
                }
                textLine.glyphs.append(PlacedGlyph(
                  metrics: metrics, origin: float2(Float(positionBase[i].x), Float(positionBase[i].y) + offset),
                  emSize: emSize, run: UInt16(truncatingIfNeeded: glyphRun), cluster: Int32(truncatingIfNeeded: clusterBase[i]),
                  advance: Float(advanceBase[i].width)
                ))
              }
            }
          }
          }
          }
        }

        if (style.underline || style.strikethrough), glyphCount > 0 {
          let start = firstX
          let end = min(start + Float(CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil)), width)
          guard end > start else { continue }
          // Measured in the run's own font, not a fallback, so a decoration runs straight across.
          let font = self.faces[index].font
          let thickness = max(Float(CTFontGetUnderlineThickness(font)), 0.5)
          if style.underline {
            let centre = textLine.baseline - (Float(CTFontGetUnderlinePosition(font)) + offset)
            Self.addDecoration(&textLine, start, end, centre, thickness, index, strike: false)
          }
          if style.strikethrough {
            let centre = textLine.baseline - (Float(CTFontGetXHeight(font)) * 0.5 + offset)
            Self.addDecoration(&textLine, start, end, centre, thickness, index, strike: true)
          }
        }
      }
      return (textLine, top + ascent + descent + leading)
    }
  }

  /// The run whose text holds UTF-16 offset `target`, at or after run `first` (whose start is
  /// at or before it): the last whose start is at or before it. A walk, as the next glyph is
  /// mostly in the same run or the next; past eight runs, a binary search.
  @inline(__always)
  static func run(containing target: Int32, from first: Int, _ starts: [Int32]) -> Int {
    var run = first
    var steps = 0
    while run + 1 < starts.count, starts[run + 1] <= target {
      run += 1
      steps += 1
      if steps == 8 {
        var low = run, high = starts.count - 1
        while low < high {
          let middle = (low + high + 1) / 2
          if starts[middle] <= target { low = middle } else { high = middle - 1 }
        }
        return low
      }
    }
    return run
  }

  /// Adds a segment, or extends the one before when it continues it: a run split by a fallback
  /// font is still one line.
  static func addDecoration(
    _ line: inout TextLine, _ start: Float, _ end: Float, _ centre: Float, _ thickness: Float, _ run: Int, strike: Bool
  ) {
    let run = UInt16(truncatingIfNeeded: run)
    if let last = line.decorations.indices.last(where: { line.decorations[$0].isStrikethrough == strike }),
       line.decorations[last].run == run,
       abs(line.decorations[last].origin.x + line.decorations[last].size.x - start) < 0.5 {
      line.decorations[last].size.x = end - line.decorations[last].origin.x
      return
    }
    line.decorations.append(TextDecorationSegment(
      origin: float2(start, centre - thickness * 0.5), size: float2(end - start, thickness),
      run: run, isStrikethrough: strike
    ))
  }
}
