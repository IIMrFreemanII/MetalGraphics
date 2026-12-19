import AppKit
import simd

/// How an `ImageViewer` shows its images.
public enum ImageViewerMode: String, CaseIterable, Hashable, Sendable {
  /// The image alone.
  case single
  /// The image on the left of a divider, the compared one on the right; dragging moves the divider.
  case split
  /// Both, side by side, each fitted in its half.
  case sideBySide
  /// The `difference` image: |A − B|, which the app makes (`ImageDifference.make`).
  case difference
}

/// An `ImageViewer`'s zoom and pan, AIStudio's `ImageZoom`: `zoom` 1 is the image fitted to the
/// view; `offset` moves it from the view's middle, in view points. `fit` (points per image pixel
/// when fitted) is the viewer's, so the true scale is `zoom * fit`: 1 is actual size.
public struct ImageViewerZoom: Hashable, Sendable {
  public var zoom: Float
  public var offset: SIMD2<Float>

  public init(zoom: Float = 1, offset: SIMD2<Float> = .zero) {
    self.zoom = zoom
    self.offset = offset
  }

  public static let fitted = ImageViewerZoom()
  public var isFitted: Bool { self.zoom == 1 && self.offset == .zero }

  /// The true scale in percent for `fit`: 100 is actual size.
  public func percent(fit: Float) -> Int { Int((self.zoom * fit * 100).rounded()) }

  /// From a quarter of the fitted size to 16 times actual size (8 times the fitted size at least).
  public static func range(fit: Float) -> ClosedRange<Float> { 0.25 ... max(8, 16 / max(fit, 0.001)) }

  /// Zoomed to `zoom`, keeping the point under `anchor` (from the middle, view points) there. At
  /// the fitted size or smaller the image is centred again.
  public func zoomed(to zoom: Float, anchor: SIMD2<Float> = .zero, fit: Float) -> ImageViewerZoom {
    let range = Self.range(fit: fit)
    let z = min(max(zoom, range.lowerBound), range.upperBound)
    guard z > 1 else { return ImageViewerZoom(zoom: z, offset: .zero) }
    return ImageViewerZoom(zoom: z, offset: anchor - (anchor - self.offset) * (z / self.zoom))
  }

  /// A step in (`direction` > 0) or out: ×1.25 or ×0.8, landing on actual size when it passes it.
  public func stepped(_ direction: Int, anchor: SIMD2<Float> = .zero, fit: Float) -> ImageViewerZoom {
    var next = self.zoom * (direction > 0 ? 1.25 : 0.8)
    let actual = 1 / max(fit, 0.001)
    if (self.zoom - actual) * (next - actual) < 0 { next = actual }
    return self.zoomed(to: next, anchor: anchor, fit: fit)
  }

  /// Moved by `delta`, keeping at least `keep` points of the image (`fitted` at zoom 1) in `box`.
  public func panned(by delta: SIMD2<Float>, box: SIMD2<Float>, fitted: SIMD2<Float>, keep: Float = 60) -> ImageViewerZoom {
    let limit = simd_max((box + fitted * self.zoom) * 0.5 - keep, .zero)
    return ImageViewerZoom(zoom: self.zoom, offset: simd_clamp(self.offset + delta, -limit, limit))
  }
}

/// A zoomable, pannable image, and two compared: AIStudio's `ZoomableImage` and `CompareView` in
/// one element. Fitted in the view with `padding` round it (a small image blown up unless
/// `upscale` is false), under the popover shadow, sampled nearest past twice actual size.
///
///     ImageViewer("Result", image: texture, zoom: $zoom)
///     ImageViewer("Compare", image: a, compare: b, mode: .split, zoom: $zoom, split: $split)
///
/// Pointer: scroll or drag pans; ⌘-scroll or pinch zooms round the pointer; a double click goes
/// between fitted and twice actual size (actual size for a small image) at the pointer; in
/// `.split` a press or a drag on the image moves the divider; a click beside the image calls
/// `onBackgroundTap`. Keys with focus: F fits, `=` `-` step, `0` actual size. Controlled: the zoom
/// and the split are bindings it writes. Guide: `docs/MediaViews.md`.
public final class ImageViewer: UIRenderableElement, Hittable, CanvasInputTarget, AutomationLabelled,
  AutomationItemSource
{
  public static let registry = ElementRegistry<ImageViewer>()

  public private(set) var label: String
  public private(set) var image: BitmapTexture?
  /// B: what `.split` and `.sideBySide` compare the image with.
  public private(set) var compare: BitmapTexture?
  /// What `.difference` shows.
  public private(set) var difference: BitmapTexture?
  public private(set) var mode: ImageViewerMode
  public private(set) var zoom: ImageViewerZoom
  /// The divider, 0 (all B) to 1 (all A), across the image.
  public private(set) var split: Float
  public var padding: Float = 24
  /// Fitted, a small image is blown up to fill the view; false keeps it at actual size at most.
  public var upscale = true

  public var onZoomChange: ((ImageViewerZoom) -> Void)?
  public var onSplitChange: ((Float) -> Void)?
  public var onBackgroundTap: (() -> Void)?

  public static let idealSize = float2(480, 320)

  // Hittable
  public var onHover: ((Bool, Input) -> Void)? { nil }
  public var onTap: ((Input) -> Void)? { nil }
  public private(set) var onPress: ((Bool, Input) -> Void)?
  public private(set) var onDrag: ((Input) -> Void)?
  public var pointer: PointerHandlers?
  public var isHovered = false
  public var isPressed = false
  public private(set) var hitPosition = float2.zero
  public private(set) var hitSize = float2.zero
  public private(set) weak var context: UIContext?

  private enum Gesture { case none, pan(start: SIMD2<Float>), divider }
  private var gesture = Gesture.none
  private var pressView = float2.zero
  private var dragged = false
  private var words: [String: TextLayout] = [:]

  public init(
    _ label: String = "Image", image: BitmapTexture?, compare: BitmapTexture? = nil, difference: BitmapTexture? = nil,
    mode: ImageViewerMode = .single, zoom: ImageViewerZoom = .fitted, split: Float = 0.5
  ) {
    self.label = label
    self.image = image
    self.compare = compare
    self.difference = difference
    self.mode = mode
    self.zoom = zoom
    self.split = min(max(split, 0), 1)
    super.init()
    self.onPress = { [unowned self] down, input in self.press(down, input) }
    self.onDrag = { [unowned self] input in self.drag(to: input.mousePosition - self.hitPosition) }
  }

  /// A hand-built viewer over bindings. In a `@Component` body `$state` is lowered instead.
  public convenience init(
    _ label: String = "Image", image: BitmapTexture?, compare: BitmapTexture? = nil, difference: BitmapTexture? = nil,
    mode: ImageViewerMode = .single, zoom: Binding<ImageViewerZoom>, split: Binding<Float>? = nil
  ) {
    self.init(label, image: image, compare: compare, difference: difference, mode: mode, zoom: zoom.wrappedValue,
              split: split?.wrappedValue ?? 0.5)
    self.onZoomChange = { zoom.wrappedValue = $0 }
    if let split { self.onSplitChange = { split.wrappedValue = $0 } }
  }

  package var automationLabel: String? { self.label }

  // MARK: Setters

  public func setLabel(_ value: String, _ context: UIContext) {
    guard value != self.label else { return }
    self.label = value
    if self.mounted { Self.registry.register(self, label: value) }
  }

  public func setImage(_ value: BitmapTexture?, _ context: UIContext) {
    guard value?.contentID != self.image?.contentID else { return }
    self.image = value
    context.invalidate(.render)
  }

  public func setCompare(_ value: BitmapTexture?, _ context: UIContext) {
    guard value?.contentID != self.compare?.contentID else { return }
    self.compare = value
    context.invalidate(.render)
  }

  public func setDifference(_ value: BitmapTexture?, _ context: UIContext) {
    guard value?.contentID != self.difference?.contentID else { return }
    self.difference = value
    context.invalidate(.render)
  }

  public func setMode(_ value: ImageViewerMode, _ context: UIContext) {
    guard value != self.mode else { return }
    self.mode = value
    context.invalidate(.render)
  }

  public func setZoom(_ value: ImageViewerZoom, _ context: UIContext, animation: UIAnimation? = nil) {
    guard value != self.zoom else { return }
    self.zoom = value
    context.invalidate(.render)
  }

  public func setSplit(_ value: Float, _ context: UIContext, animation: UIAnimation? = nil) {
    let value = min(max(value, 0), 1)
    guard value != self.split else { return }
    self.split = value
    context.invalidate(.render)
  }

  // MARK: Tree

  public override func mount(_ context: UIContext) {
    self.context = context
    context.registerRenderableView(self)
    context.registerHittableView(self)
    Self.registry.register(self, label: self.label)
  }

  public override func unmount(_ context: UIContext) {
    Self.registry.unregister(self)
    context.unregisterHittableView(self)
    context.unregisterRenderableView(self)
    self.context = nil
    self.gesture = .none
  }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    simd_max(.zero, proposal.replacingUnspecified(with: Self.idealSize))
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.hitSize = self.sizeThatFits(proposal)
    return self.hitSize
  }

  public override func getSize() -> float2 { self.hitSize }
  public override func calcPosition(_ position: float2) { self.hitPosition = position }
  public override var paintBounds: ClipRect? { ClipRect(position: self.hitPosition, size: self.hitSize) }

  public func hitTest(_ point: float2) -> Bool {
    let local = point - self.hitPosition
    return local.x >= 0 && local.y >= 0 && local.x < self.hitSize.x && local.y < self.hitSize.y
  }

  // MARK: Geometry

  /// Points per image pixel with the image fitted; 1 without an image.
  public var fit: Float {
    guard let image else { return 1 }
    let pixels = simd_max(SIMD2(Float(image.pixelSize.x), Float(image.pixelSize.y)), SIMD2(repeating: 1))
    let room = simd_max(self.hitSize - self.padding * 2, SIMD2(repeating: 1))
    let fit = min(room.x / pixels.x, room.y / pixels.y)
    return self.upscale ? fit : min(fit, 1)
  }

  /// The image's size fitted, at zoom 1, in view points.
  public var fittedSize: SIMD2<Float> {
    guard let image else { return .zero }
    return SIMD2(Float(image.pixelSize.x), Float(image.pixelSize.y)) * self.fit
  }

  /// Where the image is drawn, in view points from the element's top-left corner.
  public var imageFrame: (origin: SIMD2<Float>, size: SIMD2<Float>) {
    let size = self.fittedSize * self.zoom.zoom
    return (self.hitSize * 0.5 + self.zoom.offset - size * 0.5, size)
  }

  @inline(__always) private func fromCentre(_ view: float2) -> SIMD2<Float> { view - self.hitSize * 0.5 }

  // MARK: Pointer

  private func press(_ down: Bool, _ input: Input) {
    let view = input.mousePosition - self.hitPosition
    if down {
      self.pressView = view
      self.dragged = false
      self.begin(at: view, clickCount: input.clickCount)
      return
    }
    self.end(at: view)
  }

  func begin(at view: float2, clickCount: Int = 1) {
    self.gesture = .none
    let frame = self.imageFrame
    let onImage = view.x >= frame.origin.x && view.y >= frame.origin.y && view.x <= frame.origin.x + frame.size.x
      && view.y <= frame.origin.y + frame.size.y
    if clickCount >= 2, self.image != nil {
      self.write(self.zoom.isFitted
        ? self.zoom.zoomed(to: max(2, 1 / self.fit), anchor: self.fromCentre(view), fit: self.fit) : .fitted)
      return
    }
    if self.mode == .split, onImage, self.compare != nil {
      self.gesture = .divider
      self.moveDivider(to: view)
      return
    }
    self.gesture = .pan(start: self.zoom.offset)
  }

  func drag(to view: float2) {
    if !self.dragged {
      guard simd_distance_squared(view, self.pressView) >= 9 else { return }
      self.dragged = true
    }
    switch self.gesture {
    case .none: break
    case .divider: self.moveDivider(to: view)
    case .pan(let start):
      var z = self.zoom
      z.offset = start
      self.write(z.panned(by: view - self.pressView, box: self.hitSize, fitted: self.fittedSize))
    }
  }

  func end(at view: float2) {
    let gesture = self.gesture
    self.gesture = .none
    guard case .pan = gesture, !self.dragged else { return }
    let frame = self.imageFrame
    let onImage = view.x >= frame.origin.x && view.y >= frame.origin.y && view.x <= frame.origin.x + frame.size.x
      && view.y <= frame.origin.y + frame.size.y
    if !onImage { self.onBackgroundTap?() }
  }

  private func moveDivider(to view: float2) {
    let frame = self.imageFrame
    guard frame.size.x > 0 else { return }
    self.setSplit((view.x - frame.origin.x) / frame.size.x)
  }

  package func handleScroll(_ input: Input) -> Bool {
    guard self.image != nil else { return false }
    let view = input.mousePosition - self.hitPosition
    if input.magnification != 0 || input.commandPressed {
      let factor = exp(input.scrollDelta.y * 0.01 + input.magnification)
      self.write(self.zoom.zoomed(to: self.zoom.zoom * factor, anchor: self.fromCentre(view), fit: self.fit))
      return true
    }
    guard input.scrollDelta != .zero else { return false }
    self.write(self.zoom.panned(by: input.scrollDelta, box: self.hitSize, fitted: self.fittedSize))
    return true
  }

  package func beginMiddleDrag(at point: float2) { self.pressView = point - self.hitPosition; self.gesture = .pan(start: self.zoom.offset) }
  package func moveMiddleDrag(to point: float2) {
    guard case .pan(let start) = self.gesture else { return }
    var z = self.zoom
    z.offset = start
    self.write(z.panned(by: point - self.hitPosition - self.pressView, box: self.hitSize, fitted: self.fittedSize))
  }

  package func handleCanvasKey(_ press: KeyPress, captured: Bool) -> Bool {
    guard press.phase == .down, !captured, press.modifiers.intersection([.command, .control, .option]).isEmpty,
          self.image != nil else { return false }
    switch press.characters {
    case "f", "F": self.fitToView()
    case "=", "+": self.step(1)
    case "-": self.step(-1)
    case "0": self.actualSize()
    default: return false
    }
    return true
  }

  // MARK: Actions (the pointer's and keys', and automation's)

  /// Writes the zoom and tells the binding.
  private func write(_ value: ImageViewerZoom) {
    guard value != self.zoom else { return }
    self.zoom = value
    self.context?.invalidate(.render)
    self.onZoomChange?(value)
  }

  /// Fits the image to the view: F.
  public func fitToView() { self.write(.fitted) }
  /// One step in or out round the middle: `=` and `-`.
  public func step(_ direction: Int) { self.write(self.zoom.stepped(direction, fit: self.fit)) }
  /// Actual size, an image pixel per point, round the middle: `0`.
  public func actualSize() { self.write(self.zoom.zoomed(to: 1 / self.fit, fit: self.fit)) }
  /// Zooms to `zoom` (1 fitted) round `anchor` (from the middle, view points).
  public func setZoomLevel(_ zoom: Float, anchor: SIMD2<Float> = .zero) {
    self.write(self.zoom.zoomed(to: zoom, anchor: anchor, fit: self.fit))
  }
  /// Pans by `delta` view points, as a drag does.
  public func pan(by delta: SIMD2<Float>) {
    self.write(self.zoom.panned(by: delta, box: self.hitSize, fitted: self.fittedSize))
  }
  /// Moves the divider to `value` (0 to 1), as a drag on the image does in `.split`.
  public func setSplit(_ value: Float) {
    let value = min(max(value, 0), 1)
    guard value != self.split else { return }
    self.split = value
    self.context?.invalidate(.render)
    self.onSplitChange?(value)
  }

  // MARK: Drawing

  private func word(_ text: String) -> TextLayout {
    if let layout = self.words[text] { return layout }
    var font = Theme.current.typography.subheadline
    font.weight = .medium
    let layout = layoutText(
      runs: [TextRunInput(string: text, style: TextRunStyle(font: font))], paragraph: TextParagraph(lineLimit: 1),
      maxSize: float2(.greatestFiniteMagnitude, .greatestFiniteMagnitude), keepsFirstLine: true
    )
    self.words[text] = layout
    return layout
  }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0, self.hitSize.min() > 0 else { return }
    let s = effect.scale
    let opacity = effect.opacity
    let origin = effect.apply(to: self.hitPosition) - renderer.size * 0.5
    let outer = StackedShadow.clip(renderer, origin: origin, size: self.hitSize * s)
    defer { renderer.setClip(outer) }

    guard let image = self.image else {
      self.centred(self.word("No image"), in: origin, size: self.hitSize * s, color: .tertiaryLabel, scale: s,
                   opacity: opacity, renderer)
      return
    }
    let frame = self.imageFrame
    let at = origin + frame.origin * s
    let size = frame.size * s
    let nearest = self.zoom.zoom * self.fit > 2

    switch self.mode {
    case .single:
      self.drawImage(image, at: at, size: size, nearest: nearest, scale: s, opacity: opacity, renderer)
    case .difference:
      if let difference = self.difference {
        self.drawImage(difference, at: at, size: size, nearest: nearest, scale: s, opacity: opacity, renderer)
      } else {
        self.centred(self.word("Working out the difference…"), in: origin, size: self.hitSize * s,
                     color: .secondaryLabel, scale: s, opacity: opacity, renderer)
      }
    case .sideBySide:
      // Each fitted in its half, 12 points between them, unzoomed.
      let half = float2((self.hitSize.x - self.padding * 2 - 12) * 0.5, self.hitSize.y - self.padding * 2)
      for (i, texture) in [image, self.compare ?? image].enumerated() {
        let pixels = simd_max(SIMD2(Float(texture.pixelSize.x), Float(texture.pixelSize.y)), SIMD2(repeating: 1))
        let k = max(min(half.x / pixels.x, half.y / pixels.y), 0)
        let fitted = pixels * (self.upscale ? k : min(k, 1))
        let box = float2(self.padding + Float(i) * (half.x + 12), self.padding)
        let p = origin + (box + (half - fitted) * 0.5) * s
        self.drawImage(texture, at: p, size: fitted * s, nearest: false, scale: s, opacity: opacity, renderer)
      }
    case .split:
      self.drawImage(image, at: at, size: size, nearest: nearest, scale: s, opacity: opacity, renderer)
      guard let compare = self.compare else { break }
      // B over the part right of the divider, stretched to A's frame as AIStudio's is.
      let x = at.x + size.x * self.split
      let clip = renderer.currentClipIndex
      let lo = float2(x, at.y) + renderer.size * 0.5
      let hi = at + size + renderer.size * 0.5
      if let b = renderer.currentClipBounds {
        let low = simd_max(lo, float2(b.x, b.y))
        renderer.setClip(min: low, max: simd_max(simd_min(hi, float2(b.z, b.w)), low))
      } else {
        renderer.setClip(min: lo, max: hi)
      }
      renderer.draw(image: compare, at: at, size: size, tint: float4(1, 1, 1, opacity), nearest: nearest)
      renderer.setClip(clip)
      self.drawDivider(x: x, top: at.y, height: size.y, scale: s, opacity: opacity, renderer)
      self.drawSideLabels(origin: origin, scale: s, opacity: opacity, renderer)
    }
  }

  private func drawImage(
    _ image: BitmapTexture, at: float2, size: float2, nearest: Bool, scale s: Float, opacity: Float,
    _ renderer: Graphics2D
  ) {
    guard size.x > 0, size.y > 0 else { return }
    StackedShadow.draw(renderer.theme.shadows.popover, at: at, size: size, radius: 0, scale: s, opacity: opacity,
                       in: renderer)
    renderer.draw(image: image, at: at, size: size, tint: float4(1, 1, 1, opacity), nearest: nearest)
  }

  /// The divider: a 2-point line in the knob colour down the image, a 28-point knob with ‹ › on it.
  private func drawDivider(x: Float, top: Float, height: Float, scale s: Float, opacity: Float, _ renderer: Graphics2D) {
    let knob = renderer.resolve(.controlKnob).withAlpha(opacity)
    renderer.draw(roundedRect: float2(x - 1 * s, top), size: float2(2 * s, height), radii: .zero, color: knob)
    let d = 28 * s
    let c = float2(x, top + height * 0.5)
    StackedShadow.draw(renderer.theme.shadows.control, at: c - d * 0.5, size: float2(repeating: d), radius: d * 0.5,
                       layers: 3, scale: s, opacity: opacity, in: renderer)
    renderer.draw(roundedRect: c - d * 0.5, size: float2(repeating: d), radii: float4(repeating: d * 0.5), color: knob)
    let arrow = renderer.resolve(.label).withAlpha(opacity)
    let w = 1.6 * s
    for side: Float in [-1, 1] {
      let tip = c + float2(side * 7, 0) * s
      renderer.draw(stroke: tip, to: tip + float2(-side * 3.5, -3.5) * s, width: w, color: arrow)
      renderer.draw(stroke: tip, to: tip + float2(-side * 3.5, 3.5) * s, width: w, color: arrow)
    }
  }

  /// "A" and "B" in tooltip glass capsules in the bottom corners.
  private func drawSideLabels(origin: float2, scale s: Float, opacity: Float, _ renderer: Graphics2D) {
    let material = renderer.theme[.tooltip]
    for (i, name) in ["A", "B"].enumerated() {
      let text = self.word(name)
      let pill = (text.size + float2(16, 8)) * s
      let x = i == 0 ? origin.x + 20 * s : origin.x + self.hitSize.x * s - 20 * s - pill.x
      let at = float2(x, origin.y + self.hitSize.y * s - 20 * s - pill.y)
      renderer.draw(
        glass: at, size: pill, radii: float4(repeating: pill.y * 0.5), material: material,
        sigma: max(material.blurRadius, 0) * ShadowState.sigmaPerRadius * s, opacity: opacity
      )
      renderer.draw(textLayout: text, at: at + float2(8, 4) * s, color: renderer.resolve(.label).withAlpha(opacity), scale: s)
    }
  }

  private func centred(
    _ text: TextLayout, in origin: float2, size: float2, color: float4, scale s: Float, opacity: Float,
    _ renderer: Graphics2D
  ) {
    renderer.draw(textLayout: text, at: origin + (size - text.size * s) * 0.5,
                  color: renderer.resolve(color).withAlpha(opacity), scale: s)
  }

  // MARK: Automation

  /// The image as an `ImageViewerImage` (value: the zoom in percent) and, in `.split`, the divider
  /// as an `ImageViewerDivider` (`label divider`, value the split), in window points.
  public func automationItems() -> [AutomationItem] {
    guard self.mounted, self.hitSize.min() > 0, self.image != nil else { return [] }
    let low = self.hitPosition, high = self.hitPosition + self.hitSize
    let frame = self.imageFrame
    let a = simd_max(self.hitPosition + frame.origin, low)
    let b = simd_min(self.hitPosition + frame.origin + frame.size, high)
    var items: [AutomationItem] = []
    let key = "image:\(self.label)"
    if b.x > a.x, b.y > a.y {
      items.append(AutomationItem(
        key: key, type: "ImageViewerImage", label: "\(self.label) image", value: .number(Double(self.zoom.percent(fit: self.fit))),
        bounds: float4(a.x, a.y, b.x - a.x, b.y - a.y), visible: true, enabled: true, selected: nil, focused: false,
        depth: 0, parent: nil, actions: ["click", "drag"]
      ))
    }
    if self.mode == .split, self.compare != nil {
      let x = self.hitPosition.x + frame.origin.x + frame.size.x * self.split
      let y = self.hitPosition.y + frame.origin.y + frame.size.y * 0.5
      if x >= low.x, x <= high.x, y >= low.y, y <= high.y {
        items.append(AutomationItem(
          key: "\(key).divider", type: "ImageViewerDivider", label: "\(self.label) divider",
          value: .number(Double(self.split)), bounds: float4(x - 14, y - 14, 28, 28), visible: true, enabled: true,
          selected: nil, focused: false, depth: 1, parent: key, actions: ["drag"]
        ))
      }
    }
    return items
  }
}
