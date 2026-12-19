import AppKit
import CoreImage
import ImageIO
import Metal
import simd
import UniformTypeIdentifiers

/// One stroke of a mask: AIStudio's `MaskEditorView.Stroke`.
public struct MaskStroke: Hashable, Sendable {
  /// Where it went, 0 to 1 across and down the image, from its top-left corner.
  public var points: [SIMD2<Float>]
  /// Its width as a share of the image's width.
  public var width: Float
  /// Erases (back to black, kept) rather than paints (white, regenerated).
  public var erase: Bool

  public init(points: [SIMD2<Float>], width: Float, erase: Bool = false) {
    self.points = points
    self.width = width
    self.erase = erase
  }
}

/// Masks as pixels: what a `MaskPainter` shows and what an app saves. White is the area to
/// regenerate, black what stays.
public enum MaskRaster {
  /// The mask at `width` by `height` pixels, grayscale: `base` (an earlier mask) stretched over it,
  /// then `strokes` in order, white or, erasing, black. AIStudio's `MaskEditorView.save`.
  public static func render(strokes: [MaskStroke], base: CGImage? = nil, width: Int, height: Int) -> CGImage? {
    guard width > 0, height > 0, let context = self.context(width: width, height: height) else { return nil }
    if let base { context.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height)) }
    for stroke in strokes { self.draw(stroke, in: context, width: width, height: height) }
    return context.makeImage()
  }

  /// `image` as PNG data.
  public static func png(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
      return nil
    }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }

  /// A black 8-bit grayscale bitmap.
  static func context(width: Int, height: Int) -> CGContext? {
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
    )
    context?.setFillColor(gray: 0, alpha: 1)
    context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context?.setLineCap(.round)
    context?.setLineJoin(.round)
    return context
  }

  /// Draws `stroke` from point `first` on (the segment into it included), with round ends.
  static func draw(_ stroke: MaskStroke, in context: CGContext, width: Int, height: Int, from first: Int = 0) {
    guard first < stroke.points.count else { return }
    let w = CGFloat(width), h = CGFloat(height)
    func point(_ p: SIMD2<Float>) -> CGPoint { CGPoint(x: CGFloat(p.x) * w, y: (1 - CGFloat(p.y)) * h) }
    context.setStrokeColor(gray: stroke.erase ? 0 : 1, alpha: 1)
    context.setLineWidth(CGFloat(stroke.width) * w)
    let start = max(first - 1, 0)
    let a = point(stroke.points[start])
    context.move(to: a)
    if stroke.points.count == 1 || start == stroke.points.count - 1 {
      context.addLine(to: CGPoint(x: a.x + 0.1, y: a.y))
    } else {
      for p in stroke.points[(start + 1)...] { context.addLine(to: point(p)) }
    }
    context.strokePath()
  }
}

/// |A − B| per pixel, B stretched to A, brightened `gain` times so small differences show:
/// what an `ImageViewer` in `.difference` is given. AIStudio's `CompareView.difference`. Run it off
/// the window's thread for a large image.
public enum ImageDifference {
  public static func make(_ a: CGImage, _ b: CGImage, gain: Float = 4) -> CGImage? {
    let first = CIImage(cgImage: a)
    var second = CIImage(cgImage: b)
    if a.width != b.width || a.height != b.height {
      second = second.transformed(by: CGAffineTransform(
        scaleX: CGFloat(a.width) / CGFloat(b.width), y: CGFloat(a.height) / CGFloat(b.height)))
    }
    let g = CGFloat(gain)
    let difference = first.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: second])
      .applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: g, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: g, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
      ])
    return CIContext().createCGImage(difference, from: first.extent)
  }
}

/// The mask a `MaskPainter` shows: a grayscale bitmap at most 1,024 pixels on its long side, and
/// two alpha textures it is copied to in turn, so the one a frame is reading is not written.
final class MaskCanvas {
  static let maxPixels = 1024

  let width: Int
  let height: Int
  let context: CGContext
  private let textures: [MTLTexture]
  private var next = 0
  /// The latest copy, as what `Graphics2D.draw(image:)` draws.
  private(set) var texture: BitmapTexture?

  init?(imagePixels: SIMD2<Int>) {
    guard imagePixels.x > 0, imagePixels.y > 0 else { return nil }
    let k = min(1, Double(Self.maxPixels) / Double(max(imagePixels.x, imagePixels.y)))
    let width = max(1, Int((Double(imagePixels.x) * k).rounded()))
    let height = max(1, Int((Double(imagePixels.y) * k).rounded()))
    guard let context = MaskRaster.context(width: width, height: height) else { return nil }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .a8Unorm, width: width, height: height, mipmapped: false
    )
    descriptor.usage = .shaderRead
    descriptor.storageMode = .shared
    var textures: [MTLTexture] = []
    for _ in 0 ..< 2 {
      guard let texture = GPUDevice.main.makeTexture(descriptor: descriptor) else { return nil }
      textures.append(texture)
    }
    self.width = width
    self.height = height
    self.context = context
    self.textures = textures
  }

  func clear() {
    self.context.setFillColor(gray: 0, alpha: 1)
    self.context.fill(CGRect(x: 0, y: 0, width: self.width, height: self.height))
  }

  func draw(base: CGImage) {
    self.context.draw(base, in: CGRect(x: 0, y: 0, width: self.width, height: self.height))
  }

  func draw(_ stroke: MaskStroke, from first: Int = 0) {
    MaskRaster.draw(stroke, in: self.context, width: self.width, height: self.height, from: first)
  }

  /// Copies the bitmap to the texture not drawn last, and makes it the one drawn.
  func upload() {
    guard let data = self.context.data else { return }
    let texture = self.textures[self.next]
    self.next = (self.next + 1) % self.textures.count
    texture.replace(
      region: MTLRegionMake2D(0, 0, self.width, self.height), mipmapLevel: 0, withBytes: data,
      bytesPerRow: self.context.bytesPerRow
    )
    // A new identity each time, so the frame's damage sees a changed image.
    self.texture = BitmapTexture(
      texture: texture, pixelSize: SIMD2(self.width, self.height), pointSize: float2(Float(self.width), Float(self.height))
    )
  }

  /// The share of the mask painted (above half white).
  var coverage: Double {
    guard let data = self.context.data else { return 0 }
    let bytes = data.bindMemory(to: UInt8.self, capacity: self.context.bytesPerRow * self.height)
    var count = 0
    for y in 0 ..< self.height {
      let row = bytes + y * self.context.bytesPerRow
      for x in 0 ..< self.width where row[x] > 127 { count += 1 }
    }
    return Double(count) / Double(self.width * self.height)
  }
}

/// Paints an inpainting mask over an image: AIStudio's `MaskEditorView` canvas. The image fitted
/// with `padding` round it, the mask over it in the destructive hue at 50% (overlaps do not
/// darken: the mask is a bitmap), and a ring of the brush's size under the pointer. A drag paints
/// (or, `erasing`, erases) one stroke, `brush` wide as a share of the image's width; on release it
/// is reported to `onStroke`, one undo step, for the app to add to `strokes` and pass back.
///
///     MaskPainter("Mask", image: texture, strokes: self.strokes, brush: self.brush,
///                 erasing: self.erasing) { stroke in self.strokes.append(stroke) }
///
/// Undo and Clear are the app's (they change `strokes`); `MaskRaster.render` makes the mask to
/// save at the image's size. Guide: `docs/MediaViews.md`.
public final class MaskPainter: UIRenderableElement, Hittable, PointerHandling, AutomationLabelled, AutomationItemSource {
  public static let registry = ElementRegistry<MaskPainter>()

  public private(set) var label: String
  public private(set) var image: BitmapTexture?
  public private(set) var strokes: [MaskStroke]
  /// An earlier mask under the strokes (grayscale, white painted), stretched over the image.
  public private(set) var base: CGImage?
  /// The brush's width, a share of the image's width.
  public private(set) var brush: Float
  public private(set) var erasing: Bool
  public var padding: Float = 12

  public var onStroke: ((MaskStroke) -> Void)?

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

  private var canvas: MaskCanvas?
  /// The strokes in the canvas: `strokes`, and the one just reported until the app passes it back.
  private var drawn: [MaskStroke] = []
  private var pending: MaskStroke?
  private var live: MaskStroke?
  private var hover: float2?
  private var placeholder: TextLayout?

  public init(
    _ label: String = "Mask", image: BitmapTexture?, strokes: [MaskStroke] = [], base: CGImage? = nil,
    brush: Float = 0.06, erasing: Bool = false, onStroke: ((MaskStroke) -> Void)? = nil
  ) {
    self.label = label
    self.image = image
    self.strokes = strokes
    self.base = base
    self.brush = brush
    self.erasing = erasing
    self.onStroke = onStroke
    super.init()
    self.onPress = { [unowned self] down, input in
      if down { self.begin(at: input.mousePosition - self.hitPosition) } else { self.end() }
    }
    self.onDrag = { [unowned self] input in self.drag(to: input.mousePosition - self.hitPosition) }
    self.onContinuousHover = { [weak self] phase in
      guard let self else { return }
      if case .active(let point) = phase { self.hover = point } else { self.hover = nil }
      self.context?.invalidate(.render)
    }
    self.redraw()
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
    let resized = value?.pixelSize != self.image?.pixelSize
    self.image = value
    if resized { self.canvas = nil; self.redraw() }
    context.invalidate(.render)
  }

  /// Skips equal strokes; draws only the new ones when `value` adds to what is drawn, and the
  /// whole mask again otherwise (an undo, a clear).
  public func setStrokes(_ value: [MaskStroke], _ context: UIContext) {
    guard value != self.strokes else { return }
    self.strokes = value
    if let pending, value == self.drawn + [pending] {
      self.drawn = value
      self.pending = nil
    } else if self.pending == nil, self.live == nil, value.count > self.drawn.count,
              Array(value.prefix(self.drawn.count)) == self.drawn, let canvas = self.canvas {
      for stroke in value[self.drawn.count...] { canvas.draw(stroke) }
      canvas.upload()
      self.drawn = value
    } else {
      self.pending = nil
      self.redraw()
    }
    context.invalidate(.render)
  }

  public func setBase(_ value: CGImage?, _ context: UIContext) {
    guard value !== self.base else { return }
    self.base = value
    self.redraw()
    context.invalidate(.render)
  }

  public func setBrush(_ value: Float, _ context: UIContext) {
    guard value != self.brush else { return }
    self.brush = value
    if self.hover != nil { context.invalidate(.render) }
  }

  public func setErasing(_ value: Bool, _ context: UIContext) {
    guard value != self.erasing else { return }
    self.erasing = value
    if self.hover != nil { context.invalidate(.render) }
  }

  /// Draws the whole mask again: the base, `strokes`, the stroke being painted.
  private func redraw() {
    if self.canvas == nil, let image { self.canvas = MaskCanvas(imagePixels: image.pixelSize) }
    guard let canvas else { return }
    canvas.clear()
    if let base { canvas.draw(base: base) }
    for stroke in self.strokes { canvas.draw(stroke) }
    if let live { canvas.draw(live) }
    canvas.upload()
    self.drawn = self.strokes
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
    self.live = nil
    self.hover = nil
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

  /// Where the image is drawn, in view points from the element's top-left corner: fitted, centred.
  public var imageFrame: (origin: SIMD2<Float>, size: SIMD2<Float>) {
    guard let image else { return (self.hitSize * 0.5, .zero) }
    let pixels = simd_max(SIMD2(Float(image.pixelSize.x), Float(image.pixelSize.y)), SIMD2(repeating: 1))
    let room = simd_max(self.hitSize - self.padding * 2, .zero)
    let size = pixels * min(room.x / pixels.x, room.y / pixels.y)
    return ((self.hitSize - size) * 0.5, size)
  }

  /// View point to the image's 0-to-1 space.
  public func imagePoint(_ view: float2) -> SIMD2<Float> {
    let frame = self.imageFrame
    return (view - frame.origin) / simd_max(frame.size, SIMD2(repeating: 1))
  }

  /// The share of the mask painted, from the bitmap shown.
  public var coverage: Double { self.canvas?.coverage ?? 0 }

  // MARK: Painting

  func begin(at view: float2) {
    let p = self.imagePoint(view)
    guard self.canvas != nil, p.x >= 0, p.y >= 0, p.x <= 1, p.y <= 1 else { return }
    let stroke = MaskStroke(points: [p], width: self.brush, erase: self.erasing)
    self.live = stroke
    self.canvas?.draw(stroke)
    self.canvas?.upload()
    self.context?.invalidate(.render)
  }

  func drag(to view: float2) {
    guard var stroke = self.live, let canvas = self.canvas else { return }
    self.hover = view
    let p = self.imagePoint(view)
    // Half an image pixel apart at least.
    if let last = stroke.points.last, simd_distance(last * float2(Float(canvas.width), Float(canvas.height)),
                                                    p * float2(Float(canvas.width), Float(canvas.height))) < 0.5 { return }
    stroke.points.append(p)
    self.live = stroke
    canvas.draw(stroke, from: stroke.points.count - 1)
    canvas.upload()
    self.context?.invalidate(.render)
  }

  func end() {
    guard let stroke = self.live else { return }
    self.live = nil
    self.pending = stroke
    self.onStroke?(stroke)
  }

  /// Paints `stroke` as a drag would, and reports it: automation's path.
  public func paint(_ stroke: MaskStroke) {
    guard let canvas, !stroke.points.isEmpty else { return }
    if let pending { self.drawn.append(pending) }
    canvas.draw(stroke)
    canvas.upload()
    self.pending = stroke
    self.context?.invalidate(.render)
    self.onStroke?(stroke)
  }

  // MARK: Drawing

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0, self.hitSize.min() > 0 else { return }
    let s = effect.scale
    let opacity = effect.opacity
    let origin = effect.apply(to: self.hitPosition) - renderer.size * 0.5
    let outer = StackedShadow.clip(renderer, origin: origin, size: self.hitSize * s)
    defer { renderer.setClip(outer) }
    guard let image else {
      if self.placeholder == nil {
        self.placeholder = layoutText(
          runs: [TextRunInput(string: "No image", style: TextRunStyle(font: Theme.current.typography.subheadline))],
          paragraph: TextParagraph(lineLimit: 1), maxSize: float2(.greatestFiniteMagnitude, .greatestFiniteMagnitude),
          keepsFirstLine: true
        )
      }
      if let text = self.placeholder {
        renderer.draw(textLayout: text, at: origin + (self.hitSize * s - text.size * s) * 0.5,
                      color: renderer.resolve(.tertiaryLabel).withAlpha(opacity), scale: s)
      }
      return
    }
    let frame = self.imageFrame
    let at = origin + frame.origin * s
    let size = frame.size * s
    renderer.draw(image: image, at: at, size: size, tint: float4(1, 1, 1, opacity))
    if let mask = self.canvas?.texture {
      renderer.draw(image: mask, at: at, size: size, tint: float4.destructive.withAlpha(0.5 * opacity), template: true)
    }
    // The brush under the pointer: a ring of its width, the label colour over a background one.
    if let hover, frame.size.x > 0 {
      let d = self.brush * frame.size.x * s
      let c = origin + hover * s
      let radii = float4(repeating: d * 0.5)
      renderer.draw(roundedRect: c - d * 0.5, size: float2(repeating: d), radii: radii,
                    color: renderer.resolve(.contentBackground).withAlpha(opacity), strokeWidth: 3 * s)
      renderer.draw(roundedRect: c - d * 0.5, size: float2(repeating: d), radii: radii,
                    color: renderer.resolve(self.erasing ? .secondaryLabel : .label).withAlpha(opacity),
                    strokeWidth: 1.2 * s)
    }
  }

  // MARK: Automation

  /// The image as a `MaskCanvas` item (`label canvas`, value the strokes' count), in window points:
  /// `act` drags paint on it.
  public func automationItems() -> [AutomationItem] {
    guard self.mounted, self.image != nil else { return [] }
    let frame = self.imageFrame
    let a = self.hitPosition + frame.origin
    return [AutomationItem(
      key: "mask:\(self.label)", type: "MaskCanvas", label: "\(self.label) canvas",
      value: .number(Double(self.strokes.count)), bounds: float4(a.x, a.y, frame.size.x, frame.size.y), visible: true,
      enabled: true, selected: nil, focused: false, depth: 0, parent: nil, actions: ["drag"]
    )]
  }
}
