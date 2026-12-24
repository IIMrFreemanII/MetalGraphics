import Foundation
import Metal
import MetalGraphicsCore
import simd

/// How loud every frequency of a sound was in its last moments, for `SpectrumView`s: columns, one after another, of which the oldest go. Any thread may add to it.
public final class SpectrumStore: @unchecked Sendable {
  /// A frequency at which something should be heard while a column lasts, by the name of what gives it.
  public struct Mark: Equatable, Sendable {
    public var name: String, hertz: Double
    public init(_ name: String, hertz: Double) {
      self.name = name
      self.hertz = hertz
    }
  }
  /// Levels in a column, from the lowest frequency to the highest in equal steps for the ear, and how many columns are kept.
  public let rows, columns: Int
  /// How long all columns last, in seconds.
  public let seconds: Double
  /// Hz of the lowest and the highest row, and the levels in dB that are drawn as nothing and in full.
  public let hertz: ClosedRange<Double>, decibels: ClosedRange<Float>
  /// Told after every change.
  public let changes = ModelObservers()

  private let lock = NSLock()
  /// By column and row, 0 to 255. A column goes where the oldest was.
  private var levels: [UInt8], marks: [[Mark]]
  private var added = 0, first = 0

  public init(rows: Int, columns: Int, seconds: Double, hertz: ClosedRange<Double>, decibels: ClosedRange<Float> = 20...100) {
    (self.rows, self.columns, self.seconds, self.hertz, self.decibels) = (rows, columns, seconds, hertz, decibels)
    levels = [UInt8](repeating: 0, count: rows * columns)
    marks = [[Mark]](repeating: [], count: columns)
  }

  /// A column more: dB by row.
  public func append(_ column: [Float], marks: [Mark] = []) {
    precondition(column.count == rows, "SpectrumStore: \(column.count) levels for \(rows) rows")
    let low = decibels.lowerBound, scale = 255 / (decibels.upperBound - low)
    lock.withLock {
      let at = added % columns
      for r in 0..<rows { levels[at * rows + r] = UInt8(max(0, min(255, (column[r] - low) * scale))) }
      self.marks[at] = marks
      added += 1
    }
    changes.notify()
  }
  /// Forgets all columns.
  public func clear() {
    let any = lock.withLock {
      defer { first = added }
      return first < added
    }
    if any { changes.notify() }
  }

  /// How many columns there are to be seen.
  public var count: Int { lock.withLock { min(columns, added - first) } }
  /// The marks of the last column.
  public var last: [Mark] { lock.withLock { added > first ? marks[(added - 1) % columns] : [] } }
  /// The loudest frequency of the last column in Hz. Nil when it is silent.
  public var loudest: Double? {
    lock.withLock {
      guard added > first else { return nil }
      let column = levels[((added - 1) % columns * rows)..<(((added - 1) % columns + 1) * rows)]
      guard let top = column.max(), top > 0 else { return nil }
      return hertz.lowerBound * pow(hertz.upperBound / hertz.lowerBound, Double(column.firstIndex(of: top)! - column.startIndex) / Double(max(1, rows - 1)))
    }
  }

  /// The columns from a number on that are still there: `body` gets the number, the levels and the marks of each. Returns the numbers of the first that is to be
  /// seen and of the one that comes next.
  func read(from: Int, _ body: (Int, UnsafePointer<UInt8>, [Mark]) -> Void) -> Range<Int> {
    lock.withLock {
      let all = max(first, added - columns)..<added
      levels.withUnsafeBufferPointer { p in
        for n in max(all.lowerBound, min(from, added))..<added { body(n, p.baseAddress! + n % columns * rows, marks[n % columns]) }
      }
      return all
    }
  }
}

/// A picture of a sound's last moments: time from left to right, the newest at the right edge, frequencies from low to high as on a piano, the louder the stronger.
/// Lines follow the `marks` of the store, so that one sees whether what should be heard is there.
///
///     let store = SpectrumStore(rows: 160, columns: 400, seconds: 10, hertz: 25...16_000)
///     SpectrumView("Spectrum", store)
///
/// It is drawn when a column comes, and only then: one narrow strip of its texture is written, and two pictures and the lines are drawn, however many columns
/// there are. Guide: `docs/MediaViews.md`.
public final class SpectrumView: UIRenderableElement, AutomationLabelled {
  public private(set) var label: String
  public private(set) var store: SpectrumStore
  /// What stands there before anything was heard.
  public private(set) var placeholder: String

  public static let idealSize = float2(360, 160)
  /// Columns more than are to be seen: new ones are written where no picture on its way to the screen reads.
  private static let spare = 16
  /// The colours of the marks, by their order.
  private static let hues: [float4] = [.chart(1), .chart(2), .chart(3), .chart(4), .chart(5)]

  private var position = float2.zero, size = float2.zero
  private weak var context: UIContext?
  private var texture: MTLTexture?, picture: BitmapTexture?
  /// The columns that are to be seen, by number, and the marks of each.
  private var shown = 0..<0, marks = [[SpectrumStore.Mark]](), names = [String]()
  private var strip = [UInt8]()
  private var texts = [String: TextLayout]()

  public init(_ label: String = "Spectrum", _ store: SpectrumStore, placeholder: String = "Nothing was heard yet") {
    self.label = label
    self.store = store
    self.placeholder = placeholder
    super.init()
  }

  package var automationLabel: String? { label }

  // MARK: Setters

  public func setLabel(_ value: String, _ context: UIContext) { label = value }
  public func setPlaceholder(_ value: String, _ context: UIContext) {
    guard value != placeholder else { return }
    placeholder = value
    if shown.isEmpty { context.invalidate(.render) }
  }
  public func setStore(_ value: SpectrumStore, _ context: UIContext) {
    guard value !== store else { return }
    if self.context != nil { store.changes.remove(self) }
    store = value
    (texture, picture, shown) = (nil, nil, 0..<0)
    if self.context != nil { store.changes.add(self, token: 0) }
    take()
    context.invalidate(.render)
  }

  // MARK: Tree

  public override func mount(_ context: UIContext) {
    self.context = context
    context.registerRenderableView(self)
    store.changes.add(self, token: 0)
    take()
  }
  public override func unmount(_ context: UIContext) {
    store.changes.remove(self)
    context.unregisterRenderableView(self)
    self.context = nil
  }
  public override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    take()
    context.invalidate(.render)
  }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 { simd_max(.zero, proposal.replacingUnspecified(with: Self.idealSize)) }
  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    size = sizeThatFits(proposal)
    return size
  }
  public override func getSize() -> float2 { size }
  public override func calcPosition(_ position: float2) { self.position = position }
  public override var paintBounds: ClipRect? { ClipRect(position: position, size: size) }

  // MARK: Columns

  private var wide: Int { store.columns + Self.spare }

  /// Writes the columns that are new into the texture.
  private func take() {
    let rows = store.rows, wide = wide
    if texture == nil {
      let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .a8Unorm, width: wide, height: rows, mipmapped: false)
      d.usage = .shaderRead
      d.storageMode = .shared
      texture = GPUDevice.main.makeTexture(descriptor: d)
      marks = [[SpectrumStore.Mark]](repeating: [], count: wide)
      strip = [UInt8](repeating: 0, count: rows)
      shown = 0..<0
    }
    guard let texture else { return }
    let before = shown.upperBound
    shown = store.read(from: before) { n, levels, marks in
      // The lowest frequency lies at the bottom.
      for r in 0..<rows { strip[r] = levels[rows - 1 - r] }
      texture.replace(region: MTLRegionMake2D(n % wide, 0, 1, rows), mipmapLevel: 0, withBytes: strip, bytesPerRow: 1)
      self.marks[n % wide] = marks
      for m in marks where !names.contains(m.name) { names.append(m.name) }
    }
    if shown.isEmpty { names.removeAll() }
    // The frame sees by a new identity that the picture is another.
    picture = BitmapTexture(texture: texture, pixelSize: SIMD2(wide, rows), pointSize: float2(Float(wide), Float(rows)))
  }

  /// How far down from the top a frequency lies, as a part of the height.
  func height(_ hertz: Double) -> Float { Float(1 - log(max(1e-3, hertz) / store.hertz.lowerBound) / log(store.hertz.upperBound / store.hertz.lowerBound)) }

  // MARK: Drawing

  private func text(_ string: String) -> TextLayout {
    if let made = texts[string] { return made }
    let made = layoutText(
      runs: [TextRunInput(string: string, style: TextRunStyle(font: Theme.current.typography.footnote))], paragraph: TextParagraph(lineLimit: 1),
      maxSize: float2(.greatestFiniteMagnitude, .greatestFiniteMagnitude), keepsFirstLine: true)
    texts[string] = made
    return made
  }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0, size.min() > 0 else { return }
    let s = effect.scale, opacity = effect.opacity, whole = size * s, origin = effect.apply(to: position) - renderer.size * 0.5
    let outer = StackedShadow.clip(renderer, origin: origin, size: whole)
    defer { renderer.setClip(outer) }
    func color(_ role: float4, _ alpha: Float = 1) -> float4 {
      let c = renderer.resolve(role)
      return c.withAlpha(c.w * alpha * opacity)
    }
    renderer.draw(square: Square(position: origin + whole * 0.5, size: whole, color: color(.contentBackground)))
    guard !shown.isEmpty, let picture else {
      let t = text(placeholder)
      renderer.draw(textLayout: t, at: origin + (whole - t.size * s) * 0.5, color: color(.tertiaryLabel), scale: s)
      return
    }
    // The ring as it lies in the texture: up to its end, and from its beginning.
    let wide = wide, step = whole.x / Float(store.columns), left = origin.x + whole.x - Float(shown.count) * step
    func part(_ slots: Range<Int>, at x: Float) {
      guard !slots.isEmpty else { return }
      renderer.draw(
        image: picture, at: float2(x, origin.y), size: float2(Float(slots.count) * step, whole.y), uvMin: float2(Float(slots.lowerBound) / Float(wide), 0),
        uvMax: float2(Float(slots.upperBound) / Float(wide), 1), tint: color(.chart(0)), template: true)
    }
    let first = shown.lowerBound % wide, straight = min(shown.count, wide - first)
    part(first..<(first + straight), at: left)
    part(0..<(shown.count - straight), at: left + Float(straight) * step)
    // Frequencies that one knows.
    for (hertz, name) in [(100.0, "100"), (1000, "1k"), (10_000, "10k")] where store.hertz.contains(hertz) {
      let y = origin.y + height(hertz) * whole.y, t = text(name)
      renderer.draw(square: Square(position: float2(origin.x + whole.x * 0.5, y), size: float2(whole.x, 0.5 * s), color: color(.separator)))
      renderer.draw(textLayout: t, at: float2(origin.x + 4 * s, y - t.size.y * s - 1 * s), color: color(.secondaryLabel), scale: s)
    }
    // Every line in at most a hundred pieces, between the same columns while it goes to the left.
    let stride = max(1, store.columns / 100)
    var taken = [ClosedRange<Float>]()
    for (k, name) in names.enumerated() {
      let hue = color(Self.hues[k % Self.hues.count])
      func y(_ n: Int) -> Float? {
        guard let mark = marks[n % wide].first(where: { $0.name == name }), store.hertz.contains(mark.hertz) else { return nil }
        return origin.y + height(mark.hertz) * whole.y
      }
      func x(_ n: Int) -> Float { left + (Float(n - shown.lowerBound) + 0.5) * step }
      var n = shown.lowerBound, before: float2?
      while n < shown.upperBound {
        let here = y(n).map { float2(x(n), $0) }
        if let before, let here { renderer.draw(stroke: before, to: here, width: 1.25 * s, color: hue) }
        before = here
        guard n < shown.upperBound - 1 else { break }
        n = min(shown.upperBound - 1, (n / stride + 1) * stride)
      }
      // Its name stands where it ends, over the line, or under it when another one is in the way.
      guard let end = before else { continue }
      let t = text(name), high = t.size.y * s
      var top = end.y - high - 2 * s
      if taken.contains(where: { $0.overlaps(top...(top + high)) }) || top < origin.y { top = end.y + 2 * s }
      while let other = taken.first(where: { $0.overlaps(top...(top + high)) }) { top = other.upperBound + 1 }
      taken.append(top...(top + high))
      renderer.draw(textLayout: t, at: float2(origin.x + whole.x - t.size.x * s - 4 * s, top), color: hue, scale: s)
    }
  }
}
