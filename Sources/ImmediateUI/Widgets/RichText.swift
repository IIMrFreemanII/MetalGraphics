import Foundation
import MetalGraphicsCore
import simd

/// One stretch of a rich text in one style: a byte range of its `RichTextRuns`, the type role it
/// is set in (with a weight and italic on top of it), its decorations and its colours.
///
/// What shapes the text (range, role, weight, italic, whether it is underlined or struck) is laid
/// out once and cached; the colours only change what is drawn, so a hover can recolour an
/// underline without shaping anything: lay a link out underlined, and give the underline a clear
/// colour until the pointer is over it.
public struct RichRun: BitwiseCopyable, Sendable {
  /// The run's bytes in `RichTextRuns.text`.
  public var start: Int32
  public var length: Int32
  public var role: TextRole
  /// 0 for the role's own weight, else 1 + the weight's index in `TextFont.Weight.allCases`.
  public var weight: UInt8
  public var isItalic: Bool
  /// A decoration is laid out under (through) the run; its colour is `underlineColor`
  /// (`strikethroughColor`), so a clear one hides it.
  public var isUnderlined: Bool
  public var isStruck: Bool
  public var color: float4
  public var underlineColor: float4
  public var strikethroughColor: float4
}

/// The runs of a rich text, owned by whoever draws it with `ImmediateContext.richText`: the bytes
/// of every run one after another in one buffer, and a flat array of `RichRun` values. Build it
/// when the content changes (`removeAll()`, then `append` a run at a time), not per frame; a frame
/// that draws it again costs a hash compare, a text cache probe and a draw.
///
/// `layoutHash` covers what shapes the text and `paintHash` the colours, so changing only a
/// colour (`setPaint`) redraws the window without laying anything out again.
public final class RichTextRuns: @unchecked Sendable {
  private var bytes: UnsafeMutablePointer<UInt8>
  private var byteCount = 0
  private var byteCapacity: Int
  private var base: UnsafeMutablePointer<RichRun>
  private var capacity: Int
  public private(set) var count = 0
  private var layoutDirty = true
  private var paintDirty = true
  private var layoutValue: UInt64 = 0
  private var paintValue: UInt64 = 0

  public init() {
    self.byteCapacity = 256
    self.bytes = .allocate(capacity: 256)
    self.capacity = 8
    self.base = .allocate(capacity: 8)
  }

  deinit {
    self.bytes.deallocate()
    self.base.deallocate()
  }

  /// Forgets every run, keeping the memory.
  public func removeAll() {
    self.byteCount = 0
    self.count = 0
    self.layoutDirty = true
    self.paintDirty = true
  }

  /// Adds a run of `text`, returning its index. An empty `text` adds nothing and returns -1.
  /// `weight` nil is the role's own. Underline and strikethrough colours default to `color`.
  @discardableResult
  public func append(
    _ text: String, role: TextRole = .body, weight: TextFont.Weight? = nil, italic: Bool = false, underline: Bool = false,
    strikethrough: Bool = false, color: float4 = .label, underlineColor: float4? = nil, strikethroughColor: float4? = nil
  ) -> Int {
    var text = text
    return text.withUTF8 { buffer -> Int in
      guard buffer.count > 0 else { return -1 }
      if self.byteCount + buffer.count > self.byteCapacity {
        let capacity = max(self.byteCapacity * 2, self.byteCount + buffer.count)
        let grown = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        grown.update(from: self.bytes, count: self.byteCount)
        self.bytes.deallocate()
        self.bytes = grown
        self.byteCapacity = capacity
      }
      (self.bytes + self.byteCount).update(from: buffer.baseAddress!, count: buffer.count)
      if self.count == self.capacity {
        let grown = UnsafeMutablePointer<RichRun>.allocate(capacity: self.capacity * 2)
        grown.update(from: self.base, count: self.count)
        self.base.deallocate()
        self.base = grown
        self.capacity *= 2
      }
      let weightCode: UInt8 = weight.flatMap { w in TextFont.Weight.allCases.firstIndex(of: w).map { UInt8($0) + 1 } } ?? 0
      (self.base + self.count).initialize(to: RichRun(
        start: Int32(self.byteCount), length: Int32(buffer.count), role: role, weight: weightCode, isItalic: italic,
        isUnderlined: underline, isStruck: strikethrough, color: color, underlineColor: underlineColor ?? color,
        strikethroughColor: strikethroughColor ?? color))
      self.byteCount += buffer.count
      self.count += 1
      self.layoutDirty = true
      self.paintDirty = true
      return self.count - 1
    }
  }

  /// Run `run` as it was added.
  public subscript(run: Int) -> RichRun { self.base[run] }

  /// Recolours a run: what is drawn changes, what is shaped does not.
  public func setPaint(_ run: Int, color: float4? = nil, underlineColor: float4? = nil, strikethroughColor: float4? = nil) {
    var r = self.base[run]
    if let color { r.color = color }
    if let underlineColor { r.underlineColor = underlineColor }
    if let strikethroughColor { r.strikethroughColor = strikethroughColor }
    guard r.color != self.base[run].color || r.underlineColor != self.base[run].underlineColor
      || r.strikethroughColor != self.base[run].strikethroughColor
    else { return }
    self.base[run] = r
    self.paintDirty = true
  }

  /// All the runs' text, one after another, valid while the runs are not changed. What
  /// automation reads as the text's label.
  public var text: ImText {
    ImText(pointer: UnsafePointer(self.bytes), offset: 0, length: Int32(self.byteCount))
  }

  /// The text of one run, pointing into the runs' own bytes: valid while they are not changed.
  /// Lets a document keep its strings (a marker, a tooltip) in the same stable buffer.
  public func text(ofRun run: Int) -> ImText {
    ImText(pointer: UnsafePointer(self.bytes) + Int(self.base[run].start), offset: 0, length: self.base[run].length)
  }

  /// A hash of the bytes and what shapes them.
  public var layoutHash: UInt64 {
    if self.layoutDirty {
      var h = IDHash.hash(UnsafeRawBufferPointer(start: self.bytes, count: self.byteCount), seed: 0x52)
      for i in 0..<self.count {
        let r = self.base[i]
        let bits = UInt64(UInt32(bitPattern: r.length)) | UInt64(r.role.raw) << 32 | UInt64(r.weight) << 40
          | (r.isItalic ? 1 << 48 : 0) | (r.isUnderlined ? 1 << 49 : 0) | (r.isStruck ? 1 << 50 : 0)
        h = IDHash.mix(h ^ bits, IDHash.p1)
      }
      self.layoutValue = h == 0 ? 1 : h
      self.layoutDirty = false
    }
    return self.layoutValue
  }

  /// A hash of the colours.
  public var paintHash: UInt64 {
    if self.paintDirty {
      var h: UInt64 = 0x53
      @inline(__always) func add(_ v: float4) {
        h = IDHash.mix(h ^ (UInt64(v.x.bitPattern) | UInt64(v.y.bitPattern) << 32), IDHash.p1)
        h = IDHash.mix(h ^ (UInt64(v.z.bitPattern) | UInt64(v.w.bitPattern) << 32), IDHash.p2)
      }
      for i in 0..<self.count {
        add(self.base[i].color)
        add(self.base[i].underlineColor)
        add(self.base[i].strikethroughColor)
      }
      self.paintValue = h
      self.paintDirty = false
    }
    return self.paintValue
  }

  var runPointer: UnsafePointer<RichRun> { UnsafePointer(self.base) }
  var bytePointer: UnsafePointer<UInt8> { UnsafePointer(self.bytes) }
}

extension ImmediateContext {
  /// Text of several styled runs, wrapped together as one paragraph: bold, italic, code, a link's
  /// colour, underlines and strikethrough inside a line, from the `RichRun`s the caller built
  /// once. Plain `text` is one style; this is for what mixes them (markdown, a message with a
  /// mention, a diff line). Wraps to the width it is given unless `lineLimit` is 1. `id` names the
  /// node (as a widget's label does) and must differ between rich texts in a frame; automation
  /// finds the node by the runs' whole text.
  ///
  /// Each run's colour is its own, so a frame that changes none of them draws what it drew. The
  /// layout is cached by the runs' `layoutHash` and the width: a steady frame shapes nothing and
  /// allocates nothing. `richTextSegments` says where a run was drawn last frame, for hit nodes.
  ///
  ///     let runs = RichTextRuns()                       // once
  ///     runs.append("Moved ", color: .label)
  ///     runs.append("Cube", weight: .bold, color: .label)
  ///     ui.richText(runs, id: "message")                // every frame
  public func richText(_ runs: RichTextRuns, id: ImText, lineLimit: Int = 0, _ style: Style = .none) {
    guard runs.count > 0 else { return }
    let nodeId = self.id(id)
    let paintStart = Int32(self.nodes.richPaints.count)
    for i in 0..<runs.count {
      let r = runs[i]
      self.nodes.richPaints.append(RichPaint(text: r.color, underline: r.underlineColor, strikethrough: r.strikethroughColor))
    }
    let rich = self.nodes.richs.append(RichPayload(
      runs: runs.runPointer, bytes: runs.bytePointer, count: Int32(runs.count), paintStart: paintStart, paintHash: runs.paintHash, id: nodeId))
    let payload = self.nodes.texts.append(TextPayload(
      text: runs.text, hash: runs.layoutHash, role: .body, color: .label, lineLimit: Int32(lineLimit), rich: rich))
    self.append(.text, style, id: nodeId, align: float2(0, 0.5), payload: payload)
  }

  /// Calls `body` with the rectangle (x, y, width, height) that run `run` of the rich text `id`
  /// covered last frame on each line it is on, from the text's top left; nothing before the text
  /// has been laid out. For hit nodes over a link: a link that wraps has a rectangle per line.
  public func richTextSegments(_ id: ImText, run: Int, _ body: (float4) -> Void) {
    let slot = self.richSlots.find(self.id(id))
    guard slot >= 0, Int(slot) < self.textCache.layouts.count else { return }
    self.textCache.layouts[Int(slot)].forEachSegment(ofRun: run, body)
  }

  /// The run of the rich text `id` at `point` (from its top left) as of last frame, nil over no glyph.
  public func richTextRun(_ id: ImText, atLocal point: float2) -> Int? {
    let slot = self.richSlots.find(self.id(id))
    guard slot >= 0, Int(slot) < self.textCache.layouts.count else { return nil }
    return self.textCache.layouts[Int(slot)].runIndex(atLocal: point)
  }

  // MARK: Layout

  /// Folds the theme fonts of the runs' roles into one key: a theme change shapes again.
  func richFontKey(_ rich: Int32) -> UInt64 {
    let p = self.nodes.richs[rich]
    var h: UInt64 = 0x54
    for i in 0..<Int(p.count) { h = IDHash.mix(h ^ self.fonts.key(p.runs[i].role), IDHash.p1) }
    return h
  }

  /// Remembers where the node was shaped, for `richTextSegments`.
  func noteRichLayout(_ index: Int32, _ slot: Int32) {
    let id = self.nodes.richs[self.nodes.texts[index].rich].id
    guard id != 0, self.richSlots.find(id) != slot else { return }
    self.richSlots.insert(id, slot)
    // Hit nodes over its links are placed from this layout: one more frame to put them there.
    self.wantsFrame = true
  }

  /// Shapes a rich text at `width`: a text cache miss.
  func shapeRich(_ text: TextPayload, width: Float) -> TextLayout {
    let p = self.nodes.richs[text.rich]
    self.richInputs.removeAll(keepingCapacity: true)
    for i in 0..<Int(p.count) {
      let run = p.runs[i]
      var font = self.fonts.font(run.role)
      if run.weight > 0 { font.weight = TextFont.Weight.allCases[Int(run.weight) - 1] }
      if run.isItalic { font.isItalic = true }
      let string = String(decoding: UnsafeBufferPointer(start: p.bytes + Int(run.start), count: Int(run.length)), as: UTF8.self)
      self.richInputs.append(TextRunInput(
        string: string, style: TextRunStyle(font: font, underline: run.isUnderlined, strikethrough: run.isStruck)))
    }
    return layoutText(
      runs: self.richInputs,
      paragraph: TextParagraph(lineLimit: text.lineLimit > 0 ? Int(text.lineLimit) : nil),
      maxSize: width.isFinite ? float2(width, .greatestFiniteMagnitude) : nil,
      keepsFirstLine: true
    )
  }
}
