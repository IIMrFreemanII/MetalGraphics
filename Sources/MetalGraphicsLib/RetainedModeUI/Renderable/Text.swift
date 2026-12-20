import Foundation

/// A stretch of a text in one style: a whole `Text`, or one operand of `Text + Text`.
public struct TextRun: Equatable, Sendable {
  public var string: String
  /// The run's own font, colour, decorations and spacing, over the text's.
  public var style: TextEnvironment

  public init(_ string: String, style: TextEnvironment = TextEnvironment()) {
    self.string = string
    self.style = style
  }
}

/// A paragraph of text, as SwiftUI's: wrapped at words to the width offered, in the font,
/// colour and paragraph style its own modifiers set, or else the containers around it.
///
/// `Text + Text` joins texts into one paragraph whose runs keep their own font, colour,
/// decorations and spacing.
public class Text : UIRenderableElement {
  public typealias TruncationMode = TextTruncationMode
  public typealias Case = TextCase

  /// How `Text(_:style:)` shows a date.
  public struct DateStyle: Sendable {
    let format: @Sendable (Date) -> String

    /// The long date, no time: "June 3, 2019".
    public static let date = DateStyle { $0.formatted(date: .long, time: .omitted) }
    /// The time, no date: "11:23 AM".
    public static let time = DateStyle { $0.formatted(date: .omitted, time: .shortened) }
  }

  public private(set) var runs: [TextRun] {
    didSet { self.styleDirty = true }
  }

  /// The whole text. Setting it replaces the runs with one.
  public var text: String {
    get { self.runs.count == 1 ? self.runs[0].string : self.runs.map(\.string).joined() }
    set {
      if self.runs.count == 1 {
        if self.runs[0].string != newValue { self.runs[0].string = newValue }
      } else {
        self.runs = [TextRun(newValue)]
      }
    }
  }

  /// This text's own modifiers.
  public internal(set) var style = TextEnvironment() {
    didSet { self.styleDirty = true }
  }

  /// What the containers around it in the same `@Component` body set: written by the macro,
  /// which sees them, so they need no `TextStyleElement`. Between what `TextStyleElement`s set
  /// and this text's own.
  public internal(set) var inheritedStyle = TextEnvironment() {
    didSet { self.styleDirty = true }
  }

  /// Turns a value `setText` is given into the text, for `Text(_:format:)` and
  /// `Text(_:style:)`.
  private var formatter: ((Any) -> String)? = nil

  /// What is drawn while color or size animate, nil when it is the model value itself.
  ///
  /// The resolved style is the model; these are the presentation. Text is shaped only at the
  /// model size — the one it animates to — and drawn scaled in between, so an animated size
  /// costs no shaping per frame. Its line breaks are the ones of the final size throughout.
  @exclusivity(unchecked) private var presentedColor: float4? = nil
  @exclusivity(unchecked) private var presentedFontSize: Float? = nil
  /// The colour `TextStyleElement`s gave it when last drawn: where an animation of its own
  /// colour starts from.
  @exclusivity(unchecked) private var lastForeground: float4? = nil

  @exclusivity(unchecked) public var position: SIMD2<Float> = .init()
  @exclusivity(unchecked) public var size: SIMD2<Float> = .init()
  // Picked by `calcSize` for the space layout offered, and drawn as is every frame.
  private var layout = TextLayout() {
    didSet {
      // `paintBounds` runs for every text, every frame: read these instead of copying a line.
      self.layoutFirstBaseline = self.layout.lines.first?.baseline ?? 0
      self.layoutSize = self.layout.size
      self.layoutVersion &+= 1
    }
  }
  /// Changes with every `layout`, so a drawn text knows its glyphs are still the last frame's.
  @exclusivity(unchecked) private var layoutVersion: UInt64 = 0
  /// Where this text's glyphs went last frame, for the renderer to copy them from.
  @exclusivity(unchecked) var drawStamp = TextDrawStamp()
  @exclusivity(unchecked) private var layoutFirstBaseline: Float = 0
  @exclusivity(unchecked) private var layoutSize: float2 = .zero
  // The last few layouts shaped, and the space each was shaped for, most recent last; emptied
  // when what is shaped changes. Shaping is the expensive part of layout. A stack measures a
  // text at its narrowest and widest before it settles on a width, and a relayout caused by
  // anything else — a sibling's animated size, say, or this text's own animated size — asks for
  // the same shapes again, so they are kept rather than reshaped.
  //
  // An entry with `breaks` holds them for every width from `lo` to `hi`: greedy line breaking is
  // monotonic, so two widths that break alike break every width between them alike.
  @exclusivity(unchecked) private var shaped: [(maxSize: float2, layout: TextLayout, breaks: [Int]?, lo: Float, hi: Float)] = []
  private static let shapedCapacity = 8
  /// The layout at its ideal size, unconstrained: what every proposal at least as large gives, so
  /// those are answered with it and never shaped. Nil until asked for, and when what is shaped
  /// changes.
  @exclusivity(unchecked) private var ideal: TextLayout? = nil
  /// The layout at no width, a stack's question for a text's minimum: kept apart from `shaped`
  /// as `ideal` is, since a live resize adds two new widths every frame and would evict it, and
  /// at no width every cluster is a line of its own, the most expensive layout to make.
  @exclusivity(unchecked) private var narrowest: (maxSize: float2, layout: TextLayout)? = nil
  /// Layouts cut short by a height, by width and how many lines they keep: every height that
  /// keeps as many lines gives the same layout.
  @exclusivity(unchecked) private var cut: [(width: Float, lines: Int, layout: TextLayout)] = []
  /// Layouts at no width cut short by a height, by that height (`narrowLayout`).
  @exclusivity(unchecked) private var narrowCut: [(height: Float, layout: TextLayout)] = []
  /// The runs as shaped once, typesetter included, kept so a new width only breaks lines.
  @exclusivity(unchecked) private var source: ShapingSource? = nil
  /// The runs need Core Text at every width: the fast path declined them for what they hold.
  @exclusivity(unchecked) private var fastDeclined = false
  /// The widest width the fast path found too narrow for the runs on one line; no narrower one
  /// is tried.
  @exclusivity(unchecked) private var fastTooWide: Float = -.infinity

  /// Set when the runs or a style layer change: `resolved` is out of date.
  @exclusivity(unchecked) private var styleDirty = true
  /// The `TextScope.current` `resolved` was made under, and its interned id
  /// (`TextScope.currentID`): a measure compares the ids, not the environments.
  @exclusivity(unchecked) private var resolvedScope = TextEnvironment()
  @exclusivity(unchecked) private var resolvedScopeID: UInt32 = .max
  @exclusivity(unchecked) private var resolved = ResolvedText()

  public init(_ text: String) {
    self.runs = [TextRun(text)]

    super.init()
    self.shaped.reserveCapacity(Self.shapedCapacity)
  }

  /// `text` as is. The same as `Text(_:)`, which does not localize.
  public convenience init(verbatim text: String) {
    self.init(text)
  }

  /// `value` formatted by `format`, e.g. `Text(price, format: .currency(code: "EUR"))`.
  public convenience init<F: FormatStyle>(_ value: F.FormatInput, format: F) where F.FormatOutput == String {
    self.init(format.format(value))
    self.formatter = { value in (value as? F.FormatInput).map { format.format($0) } ?? "\(value)" }
  }

  /// `date` shown in `style`.
  public convenience init(_ date: Date, style: DateStyle) {
    self.init(style.format(date))
    self.formatter = { value in (value as? Date).map { style.format($0) } ?? "\(value)" }
  }

  /// Runs as they are: what `Text + Text` makes, and the `@Component` macro for it.
  public init(runs: [TextRun]) {
    self.runs = runs.isEmpty ? [TextRun("")] : runs

    super.init()
    self.shaped.reserveCapacity(Self.shapedCapacity)
  }

  /// One paragraph of `lhs`'s runs, then `rhs`'s. Each keeps its own font, colour, decorations
  /// and spacing; paragraph modifiers on either (`lineLimit`, alignment…) are dropped, as in
  /// SwiftUI, where they do not return a `Text`.
  public static func + (lhs: Text, rhs: Text) -> Text {
    Text(runs: lhs.flattenedRuns + rhs.flattenedRuns)
  }

  /// The runs with this text's own run styling folded in beneath theirs.
  var flattenedRuns: [TextRun] {
    let own = self.style.runFields
    return self.runs.map { TextRun($0.string, style: own.overriding($0.style)) }
  }

  // MARK: - Content

  /// A new string for one run: what a reactive operand of `Text + Text` in a `@Component`
  /// updates.
  public struct RunText: Sendable {
    let index: Int
    let string: String

    public init(_ index: Int, _ string: String) {
      self.index = index
      self.string = string
    }
  }

  /// A new style for one run, as a reactive `Text + Text` operand's modifiers make it.
  public struct RunStyle: Sendable {
    let index: Int
    let style: TextEnvironment

    public init(_ index: Int, _ style: TextEnvironment) {
      self.index = index
      self.style = style
    }
  }

  public func setRunText(_ value: RunText, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard self.runs.indices.contains(value.index), self.runs[value.index].string != value.string else { return }
    self.runs[value.index].string = value.string
    context.invalidateLayout(of: self, animation: animation)
  }

  public func setRunStyle(_ value: RunStyle, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard self.runs.indices.contains(value.index), self.runs[value.index].style != value.style else { return }
    self.runs[value.index].style = value.style
    context.invalidateLayout(of: self, animation: animation)
  }

  /// Formats `value` the way this text was made to, or describes it: a value of another type
  /// than it was made with is described.
  public func setText<V>(_ value: V, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    self.setText(self.formatter.map { $0(value) } ?? "\(value)", context, animation: animation)
  }

  // MARK: - Style

  /// What the three style layers come to, and what that shapes. Rebuilt only when a layer or
  /// the runs change, so a measure costs one comparison of the scope.
  private struct ResolvedText {
    var inputs: [TextRunInput] = []
    var paragraph = TextParagraph()
    /// Per run: its own colour and its decorations' colours, nil for the text's colour.
    var paints: [(text: float4?, underline: float4?, strikethrough: float4?)] = []
    var hasPaints = false
    var font = TextEnvironment.defaultFont
    /// The colour the macro or this text's own modifiers set.
    var foreground: float4? = nil
  }

  /// `resolveStyle` under the current scope: one integer comparison when nothing changed.
  @discardableResult
  private func resolveStyleInScope() -> Bool {
    let state = ThreadState.current
    guard self.styleDirty || state.textScopeID != self.resolvedScopeID else { return false }
    return self.resolveStyle(state.textScope, id: state.textScopeID)
  }

  /// Brings `resolved` up to date with the style layers, and drops the shaped layouts if what
  /// is shaped changed. Returns whether it did.
  @discardableResult
  private func resolveStyle(_ scope: TextEnvironment, id: UInt32) -> Bool {
    guard self.styleDirty || id != self.resolvedScopeID else { return false }
    self.styleDirty = false
    self.resolvedScope = scope
    self.resolvedScopeID = id

    let environment = scope.withoutForeground.overriding(self.inheritedStyle).overriding(self.style)
    var resolved = ResolvedText()
    resolved.paragraph = environment.resolvedParagraph
    resolved.font = environment.resolvedFont
    resolved.foreground = environment.foreground
    let textCase = environment.textCase ?? nil
    resolved.inputs.reserveCapacity(self.runs.count)
    resolved.paints.reserveCapacity(self.runs.count)
    for run in self.runs {
      let runEnvironment = environment.overriding(run.style)
      let string = switch textCase {
      case .uppercase: run.string.uppercased()
      case .lowercase: run.string.lowercased()
      case nil: run.string
      }
      resolved.inputs.append(TextRunInput(string: string, style: runEnvironment.resolvedRunStyle))
      let paint = (
        text: run.style.foreground, underline: runEnvironment.underline?.color,
        strikethrough: runEnvironment.strikethrough?.color
      )
      resolved.paints.append(paint)
      resolved.hasPaints = resolved.hasPaints || paint.text != nil || paint.underline != nil || paint.strikethrough != nil
    }

    let reshapes = resolved.inputs != self.resolved.inputs || resolved.paragraph != self.resolved.paragraph
    if reshapes {
      self.shaped.removeAll(keepingCapacity: true)
      self.ideal = nil
      self.narrowest = nil
      self.cut.removeAll(keepingCapacity: true)
      self.narrowCut.removeAll(keepingCapacity: true)
      self.source = nil
      self.fastDeclined = false
      self.fastTooWide = -.infinity
    }
    self.resolved = resolved
    return reshapes
  }

  /// The font the text is drawn in, all its layers resolved: as of the last layout.
  public var font: TextFont { self.resolved.font }
  /// Some of the text did not fit and was cut at an ellipsis, as of the last layout.
  package var isTruncated: Bool { self.layout.isTruncated }
  /// The layout as of the last `calcSize`: for tests.
  package var currentLayout: TextLayout { self.layout }

  /// The colour the text's own modifiers or the macro set, or the theme's label colour. A
  /// `TextStyleElement`'s is only known when drawn.
  public var color: float4 { self.resolved.foreground ?? .label }

  private var targetColor: float4 { self.resolved.foreground ?? self.lastForeground ?? .label }
  /// The colour it is drawn in now: animating, its own, or the one around it when last drawn.
  var displayedColor: float4 { self.presentedColor ?? self.targetColor }
  private var displayedFontSize: Float { self.presentedFontSize ?? self.resolved.font.size }

  /// How much the drawn text is scaled from the layout it was shaped as.
  private var fontScale: Float {
    let size = self.resolved.font.size
    return size > 0 ? self.displayedFontSize / size : 1
  }

  /// Applies a change to this text's own style, animating color and size from what is drawn
  /// now. The one path `setFont` and `setForegroundColor` go through.
  func restyle(_ context: UIContext, _ animation: UIAnimation?, _ change: (Text) -> Void) {
    self.resolveStyle(self.resolvedScope, id: self.resolvedScopeID)
    let color = self.displayedColor
    let fontSize = self.displayedFontSize
    let face = self.resolved.font.withSize(0)
    change(self)
    let reshapes = self.resolveStyle(self.resolvedScope, id: self.resolvedScopeID)

    guard face == self.resolved.font.withSize(0) else {
      // One face's glyphs cannot morph into another's: snap, and let the layout change slide.
      context.animator.cancel(self, .color)
      context.animator.cancel(self, .fontSize)
      self.presentedColor = nil
      self.presentedFontSize = nil
      context.invalidateLayout(of: self, animation: animation)
      return
    }

    // Hold what is drawn until the animator moves it; a plain write replaces it at once.
    self.presentedColor = color
    context.animator.set(self, .color, from: color, to: self.targetColor, animation, context) { element, value, context in
      let text = unsafeDowncast(element, to: Text.self)
      let color = float4(packed: value)
      text.presentedColor = color == text.targetColor ? nil : color
      context.invalidate()
    }
    let size = self.resolved.font.size
    if fontSize != size || self.presentedFontSize != nil {
      self.presentedFontSize = fontSize
      context.animator.set(self, .fontSize, from: fontSize, to: size, animation, context) { element, value, context in
        let text = unsafeDowncast(element, to: Text.self)
        text.presentedFontSize = value.x == text.resolved.font.size ? nil : value.x
        context.invalidateLayout(of: element)
      }
    } else if reshapes {
      context.invalidateLayout(of: self, animation: animation)
    }
  }

  /// Applies a change to this text's own style that only layout shows: decorations, spacing,
  /// paragraph. Skipped when nothing changes.
  func restyleLayout<V: Equatable>(
    _ key: WritableKeyPath<TextEnvironment, V>, _ value: V, _ context: UIContext, _ animation: UIAnimation?
  ) {
    guard self.style[keyPath: key] != value else { return }
    self.style[keyPath: key] = value
    context.invalidateLayout(of: self, animation: animation)
  }

  // MARK: - Element

  public override func mount(_ context: UIContext) {
    context.registerRenderableView(self)
  }

  public override func unmount(_ context: UIContext) {
    context.unregisterRenderableView(self)
  }

  public override func debugHierarchy(_ offset: String) {
    print(offset + "\(self)".split(separator: ".").last! + "(text: \"\(text)\", position: \(position), size: \(size))")
  }

  public override func getSize() -> float2 {
    self.size
  }

  // Wraps at the width offered, and as one line when asked for its ideal size. Lines past the
  // height offered are dropped, but the first line always stays, as SwiftUI's does.
  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    self.resolveStyleInScope()
    return self.shape(for: proposal).size * self.fontScale
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.resolveStyleInScope()
    self.layout = self.shape(for: proposal)
    self.size = self.layout.size * self.fontScale

    return self.size
  }

  private func shape(for proposal: ProposedSize) -> TextLayout {
    let maxSize = proposal.replacingUnspecified(with: float2(repeating: .infinity))
    // Room for the ideal layout: lines break only past their width and drop only past the
    // height, and alignment is within the widest line, so every such proposal gives the same
    // layout. A stack asks a text for its share and then its final width; most texts fit both.
    let ideal = self.idealLayout()
    if maxSize.x >= ideal.size.x, maxSize.y >= ideal.size.y {
      return ideal
    }
    // At no width every cluster is a line of its own: shaped as asked, which stops at the
    // first line past the height, and kept apart by height.
    if maxSize.x == 0 {
      return self.narrowLayout(height: maxSize.y)
    }
    // Lines break by width alone; a height only drops the lines past it. So the layout at this
    // width with no height limit answers every height it fits in, and one it does not fit
    // depends only on how many of its lines do. A stack asks for many heights (none, zero, each
    // row's), which would otherwise each be shaped.
    let tall = maxSize.x >= ideal.size.x ? ideal : self.layout(width: maxSize.x)
    if tall.size.y <= maxSize.y + 1e-3 {
      return tall
    }
    // The first line always stays, so none fitting cuts as one does.
    let kept = max(self.linesFitting(tall, maxSize.y), 1)
    if let index = self.cut.firstIndex(where: { $0.width == maxSize.x && $0.lines == kept }) {
      return self.cut[index].layout
    }
    let layout = self.layoutText(maxSize)
    if self.cut.count == Self.shapedCapacity {
      self.cut.removeFirst()
    }
    self.cut.append((maxSize.x, kept, layout))
    return layout
  }

  /// The layout at `width` with no limit on its height: kept for the last few widths, and for
  /// no width (`narrowest`) apart.
  private func layout(width: Float) -> TextLayout {
    let maxSize = float2(width, .infinity)
    if let index = self.shaped.firstIndex(where: { $0.maxSize.x == width }) {
      let entry = self.shaped[index]
      if index != self.shaped.count - 1 {
        self.shaped.remove(at: index)
        self.shaped.append(entry)
      }
      return entry.layout
    }
    // A width inside the range a kept layout's breaks hold over takes its lines, aligned anew,
    // without asking Core Text; the entry is kept as of this width so asking again is exact.
    if let index = self.shaped.lastIndex(where: { $0.breaks != nil && $0.lo <= width && width <= $0.hi }) {
      return self.keep(index, at: width)
    }

    // Unlimited in height and lines nothing is cut, so the lines depend only on where they
    // break: a width that breaks where a kept one did takes its lines, aligned anew. A text the
    // fast path lays out needs no breaks, and no source.
    var breaks: [Int]? = nil
    var layout = self.fastLayout(maxSize)
    if layout == nil, self.resolved.paragraph.lineLimit == nil, let source = self.shapingSource() {
      ThreadState.current.textLineBreakCalls &+= 1
      let found = source.lineBreaks(maxWidth: Double(min(width, 1e7)))
      breaks = found
      if let index = self.shaped.lastIndex(where: { $0.breaks == found }) {
        let entry = self.shaped[index]
        self.shaped[index].lo = min(entry.lo, width)
        self.shaped[index].hi = max(entry.hi, width)
        return self.keep(index, at: width)
      }
    }
    let result = layout ?? self.shapedLayout(maxSize)
    if self.shaped.count == Self.shapedCapacity {
      self.shaped.removeFirst()
    }
    // The range starts as this width alone and grows as widths break alike. It is not reached
    // down to the widest line: a line's `width` is not exactly what Core Text measures to
    // decide a line fits (it is about 0.0002 pt more, see `TextResizeTests`).
    self.shaped.append((maxSize, result, breaks, width, width))
    return result
  }

  /// The kept layout at `index` as of `width`, aligned anew, moved to the most recent.
  private func keep(_ index: Int, at width: Float) -> TextLayout {
    var entry = self.shaped.remove(at: index)
    entry.layout.align(to: width, self.resolved.paragraph.alignment)
    entry.maxSize.x = width
    self.shaped.append(entry)
    return entry.layout
  }

  /// The layout at no width and `height` at most: the unlimited one (`narrowest`) when asked for
  /// or when already made and it fits; otherwise shaped as asked and kept by height.
  private func narrowLayout(height: Float) -> TextLayout {
    if let narrowest = self.narrowest, narrowest.layout.size.y <= height + 1e-3 {
      return narrowest.layout
    }
    if height == .infinity {
      let layout = self.layoutText(float2(0, .infinity))
      self.narrowest = (float2(0, .infinity), layout)
      return layout
    }
    if let entry = self.narrowCut.first(where: { $0.height == height }) {
      return entry.layout
    }
    let layout = self.layoutText(float2(0, height))
    if self.narrowCut.count == Self.shapedCapacity {
      self.narrowCut.removeFirst()
    }
    self.narrowCut.append((height, layout))
    return layout
  }

  /// How many of `layout`'s lines end within `height`, from its top. A line ends where the next
  /// one starts less the line spacing; the last at the layout's bottom.
  private func linesFitting(_ layout: TextLayout, _ height: Float) -> Int {
    let lines = layout.lines
    let spacing = self.resolved.paragraph.lineSpacing
    var count = 0
    for index in lines.indices {
      let bottom = index + 1 < lines.count ? lines[index + 1].top - spacing : layout.size.y
      guard bottom <= height + 1e-3 else { break }
      count += 1
    }
    return count
  }

  /// The layout with no limit on either side; shaped once until what is shaped changes.
  private func idealLayout() -> TextLayout {
    if let ideal = self.ideal { return ideal }
    let layout = self.layoutText(float2(repeating: .infinity))
    self.ideal = layout
    return layout
  }

  /// This text's shaping at full size: the thread's shared one for these runs, taken once after
  /// a change to them.
  private func shapingSource() -> ShapingSource? {
    if self.source == nil {
      self.source = ShapingSource.shared(runs: self.resolved.inputs, scale: 1)
    }
    return self.source
  }

  private func layoutText(_ maxSize: float2) -> TextLayout {
    self.fastLayout(maxSize) ?? self.shapedLayout(maxSize)
  }

  /// The layout at `maxSize` past Core Text, when the runs need no shaping and fit one line
  /// (`fastLayoutText`); nil otherwise, remembering why so the next width asks only if it may
  /// fit. Never makes a source.
  private func fastLayout(_ maxSize: float2) -> TextLayout? {
    guard !self.fastDeclined, maxSize.x > self.fastTooWide else { return nil }
    // Narrower than its one line: the fast path can only find it too wide. During a live resize
    // that grows, `fastTooWide` (one width) would let every new width try again. A width it
    // skips wrongly goes through Core Text, which lays it out the same.
    if let ideal = self.ideal, ideal.lines.count == 1, maxSize.x < ideal.size.x - 0.5 { return nil }
    switch fastLayoutText(runs: self.resolved.inputs, paragraph: self.resolved.paragraph, maxSize: maxSize, keepsFirstLine: true) {
    case .layout(let layout):
      ThreadState.current.textShapings &+= 1
      return layout
    case .ineligible:
      self.fastDeclined = true
    case .tooWide:
      self.fastTooWide = maxSize.x
    }
    return nil
  }

  /// The layout at `maxSize` shaped by Core Text, from this text's source.
  private func shapedLayout(_ maxSize: float2) -> TextLayout {
    ThreadState.current.textShapings &+= 1
    return MetalGraphicsLib.layoutText(
      runs: self.resolved.inputs, paragraph: self.resolved.paragraph, maxSize: maxSize, keepsFirstLine: true,
      source: self.shapingSource()
    )
  }

  public override func calcPosition(_ position: float2) {
    self.position = position
  }

  /// The index into `runs` of the character under `point`, in this text's local coordinates (from
  /// its top left), by the layout it was last given; nil when the point is not over a glyph.
  /// A gap between two glyphs of the same run (a space inside a link) counts as that run.
  /// One pass over one line's glyphs: for a pointer move, never per frame.
  public func runIndex(atLocal point: float2) -> Int? {
    let scale = self.fontScale
    guard scale > 0 else { return nil }
    let local = point / scale
    let lines = self.layout.lines
    guard local.x >= 0, local.y >= 0, local.y < self.layout.size.y, !lines.isEmpty else { return nil }
    var lineIndex = 0
    while lineIndex + 1 < lines.count, lines[lineIndex + 1].top <= local.y {
      lineIndex += 1
    }
    let line = lines[lineIndex]
    let x = local.x - line.x
    let glyphs = line.glyphs
    for index in glyphs.indices {
      let glyph = glyphs[index]
      let start = glyph.origin.x
      var end = start + glyph.metrics.boundsMax.x * glyph.emSize
      if index + 1 < glyphs.count, glyphs[index + 1].run == glyph.run, glyphs[index + 1].origin.x > start {
        end = glyphs[index + 1].origin.x
      }
      if x >= start, x < end { return Int(glyph.run) }
    }
    return nil
  }

  // MARK: - Selection

  /// The characters drawn selected, in UTF-16 offsets into `text`, behind the glyphs in the
  /// theme's `.selection` (`.selectionInactive` when its scope does not have the keys); nil for
  /// none. Set by the `TextSelectionScope` around it (`.textSelection(.enabled)`).
  public private(set) var selectedRange: Range<Int>?
  public private(set) var isSelectionActive = true

  /// Selects `range` (clamped to the text), or nothing. Redraws only.
  public func setSelectedRange(_ range: Range<Int>?, active: Bool = true, _ context: UIContext) {
    let length = self.text.utf16.count
    let clamped = range.map { max(0, min($0.lowerBound, length))..<max(0, min($0.upperBound, length)) }
    let value = clamped.flatMap { $0.isEmpty ? nil : $0 }
    guard value != self.selectedRange || active != self.isSelectionActive else { return }
    self.selectedRange = value
    self.isSelectionActive = active
    context.invalidate()
  }

  /// The character offset (UTF-16) nearest `point`, in this text's local coordinates (from its
  /// top left): where a click puts the caret. One walk over one line: for a pointer event.
  public func characterIndex(atLocal point: float2) -> Int {
    min(self.layout.characterIndex(atLocal: point), self.text.utf16.count)
  }

  /// The rectangles (x, y, width, height, local) the characters `range` cover, a line each.
  public func selectionRects(_ range: Range<Int>) -> [float4] {
    var rects: [float4] = []
    self.layout.forEachSelectionRect(range) { rects.append($0) }
    return rects
  }

  public override func guideValue(_ key: AlignmentKey, _ proposal: ProposedSize, _ size: float2) -> Float? {
    if let own = self.explicitGuide(key, size) { return own }
    switch key.kind {
    case .firstTextBaseline:
      self.resolveStyleInScope()
      return self.shape(for: proposal).lines.first.map { $0.baseline * self.fontScale }
    case .lastTextBaseline:
      self.resolveStyleInScope()
      return self.shape(for: proposal).lines.last.map { $0.baseline * self.fontScale }
    default: return nil
    }
  }

  public override var paintBounds: ClipRect? {
    // Drawn at the size it animates to, which may outgrow the laid-out one. Glyphs overhang
    // their line by part of an em (italics, accents, swashes); a line's ascent covers that.
    let scale = self.fontScale
    let overhang = self.layoutFirstBaseline * scale + 2
    let extent = pointwiseMax(self.size, self.layoutSize * scale)
    return ClipRect(min: self.position - overhang, max: self.position + extent + overhang)
  }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    self.lastForeground = renderer.currentTextForeground
    guard effect.opacity > 0 else { return }
    var color = self.displayedColor
    color.w *= effect.opacity
    // origin -> top left
    let origin = effect.apply(to: self.position) - renderer.halfSize
    let scale = effect.scale * self.fontScale
    if let range = self.selectedRange {
      let fill = (self.isSelectionActive ? float4.selection : float4.selectionInactive).withAlpha(effect.opacity)
      let zoom = effect.scale
      self.layout.forEachSelectionRect(range) { rect in
        renderer.draw(
          roundedRect: origin + float2(rect.x, rect.y) * zoom, size: float2(rect.z, rect.w) * zoom, radii: .zero, color: fill)
      }
    }
    guard self.resolved.hasPaints else {
      renderer.draw(
        textLayout: self.layout, at: origin, color: color, scale: scale, layoutVersion: self.layoutVersion, stamp: &self.drawStamp
      )
      return
    }

    let state = ThreadState.current
    state.paintScratch.removeAll(keepingCapacity: true)
    for paint in self.resolved.paints {
      var text = color
      if let own = paint.text {
        text = own
        text.w *= effect.opacity
      }
      var underline = text
      if let own = paint.underline {
        underline = own
        underline.w *= effect.opacity
      }
      var strikethrough = text
      if let own = paint.strikethrough {
        strikethrough = own
        strikethrough.w *= effect.opacity
      }
      state.paintScratch.append(TextRunPaint(text: text, underline: underline, strikethrough: strikethrough))
    }
    renderer.draw(
      textLayout: self.layout, at: origin, color: color, paints: state.paintScratch, scale: scale,
      layoutVersion: self.layoutVersion, stamp: &self.drawStamp
    )
  }

  // MARK: - Modifiers
  //
  // Unlike most modifiers they wrap nothing: each sets this text's own style and returns it.
  // The same modifiers on any other element wrap it in a `TextStyleElement`, whose style every
  // text inside inherits.

  /// The face and size to draw in; 16pt San Francisco when never set here or around it.
  public func font(_ font: TextFont?) -> Self { self.style = self.style.font(font); return self }
  public func fontWeight(_ weight: TextFont.Weight?) -> Self { self.style = self.style.fontWeight(weight); return self }
  public func fontDesign(_ design: TextFont.Design?) -> Self { self.style = self.style.fontDesign(design); return self }
  public func bold(_ isActive: Bool = true) -> Self { self.style = self.style.bold(isActive); return self }
  public func italic(_ isActive: Bool = true) -> Self { self.style = self.style.italic(isActive); return self }
  public func monospaced(_ isActive: Bool = true) -> Self { self.style = self.style.monospaced(isActive); return self }
  public func monospacedDigit() -> Self { self.style = self.style.monospacedDigit(); return self }
  /// The color to draw in; the theme's `.label` when never set here or around it. A role
  /// (`.secondaryLabel`) follows light and dark.
  public func foregroundColor(_ color: float4) -> Self { self.style = self.style.foregroundColor(color); return self }
  public func foregroundStyle(_ color: float4) -> Self { self.foregroundColor(color) }

  public func underline(_ isActive: Bool = true, color: float4? = nil) -> Self {
    self.style = self.style.underline(isActive, color: color)
    return self
  }

  public func strikethrough(_ isActive: Bool = true, color: float4? = nil) -> Self {
    self.style = self.style.strikethrough(isActive, color: color)
    return self
  }

  /// Space added after every character, in points; ligatures are kept.
  public func kerning(_ kerning: Float) -> Self { self.style = self.style.kerning(kerning); return self }
  /// Space added between characters, in points; unlike kerning, it breaks up ligatures.
  public func tracking(_ tracking: Float) -> Self { self.style = self.style.tracking(tracking); return self }
  /// Raises the text off its baseline by `offset` points, or lowers it for a negative one.
  public func baselineOffset(_ offset: Float) -> Self { self.style = self.style.baselineOffset(offset); return self }
  /// At most `limit` lines, the last ending in an ellipsis when text is left; nil for any.
  public func lineLimit(_ limit: Int?) -> Self { self.style = self.style.lineLimit(limit); return self }
  public func multilineTextAlignment(_ alignment: TextAlignment) -> Self {
    self.style = self.style.multilineTextAlignment(alignment)
    return self
  }
  public func truncationMode(_ mode: TruncationMode) -> Self { self.style = self.style.truncationMode(mode); return self }
  /// Space between lines, in points, on top of the font's own.
  public func lineSpacing(_ spacing: Float) -> Self { self.style = self.style.lineSpacing(spacing); return self }
  /// How far the fonts may shrink, as a fraction of their size, before text is truncated.
  public func minimumScaleFactor(_ factor: Float) -> Self { self.style = self.style.minimumScaleFactor(factor); return self }
  public func textCase(_ textCase: Case?) -> Self { self.style = self.style.textCase(textCase); return self }

  /// Sets several of this text's own modifiers at once: what the macro makes of a chain of them
  /// with constant arguments. Later ones win, as in the chain.
  public func applyStyle(_ style: TextEnvironment) -> Self {
    self.style = self.style.overriding(style)
    return self
  }

  /// Fills what this text inherits from `style`, the style of a container around it that the
  /// `@Component` macro can see. Called innermost container first, so nearer ones win.
  public func inheritStyle(_ style: TextEnvironment) -> Self {
    self.inheritedStyle = self.inheritedStyle.filling(style)
    return self
  }
}
