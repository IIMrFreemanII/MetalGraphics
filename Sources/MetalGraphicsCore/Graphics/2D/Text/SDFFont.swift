import AppKit
import CoreText
import MetalKit

// Glyph outlines are baked into the shared SDF atlas (see SDFBaker.swift) the first time they are
// laid out. Ported from SwiftImgui's `Font`, with the per-glyph textures replaced by atlas
// regions and the render pass by the `bakeSDF` kernel.

package struct GlyphMetrics {
  /// Em space bounds of the baked region, y up, relative to the glyph origin. The glyph outline
  /// plus padding.
  package var boundsMin = float2()
  package var boundsMax = float2()
  /// Atlas uv of the centers of the region's top left and bottom right texels.
  package var uvMin = float2()
  package var uvMax = float2()
  /// False for glyphs that only advance the pen, such as a space.
  package var hasOutline = false
}

/// A glyph of a concrete face: the run font CoreText picked, which may be a fallback, as
/// `FontManager.faceKey` names it.
package struct GlyphKey: Hashable {
  package var face: Int32
  package var glyph: CGGlyph
}

/// Fonts, faces and baked glyphs, shared by every window. Every window's thread lays out text, so
/// each cache is read and written under `lock`; each thread also keeps the glyphs it has seen in
/// its `ThreadState`, so a relayout takes the lock only for glyphs new to it.
public final class FontManager: @unchecked Sendable {
  public static let shared = FontManager()

  /// Resolution of the baked distance field.
  static package let texelsPerEm: Float = 64
  /// Largest region a glyph may take in the atlas, per axis. A real glyph at 64 texels per em
  /// is well under this; anything bigger means CoreText handed back a bogus outline.
  private static let maxRegionTexels = 512
  /// How far an oblique face leans: x moves this much per unit of y, as a synthesized italic.
  static package let obliqueShear: CGFloat = 0.2
  /// Faces kept resolved. Sizes vary without bound — `minimumScaleFactor` shapes at sizes of its
  /// own — so the memo is dropped whole when it grows past this.
  private static let maxFaces = 256

  private let lock = NSLock()
  private static let fontManagerLock = NSLock()
  private var fonts: [String: SDFFont] = [:]
  private var glyphs: [GlyphKey: GlyphMetrics] = [:]
  private var faces: [TextFont: ResolvedFace] = [:]
  /// Face keys by run font, looked up once per CoreText run. The font is held so its identifier
  /// stays its own.
  private var runFaces: [ObjectIdentifier: (font: CTFont, oblique: Int32, upright: Int32)] = [:]
  private var faceKeys: [String: Int32] = [:]
  /// What the fast path may not touch in each font file, by `fastShapingKey(_:)`: read once.
  private var fastTriggers: [String: FastShapingTriggers] = [:]

  private init() {}

  public func font(named name: String) -> SDFFont {
    self.lock.lock()
    defer { self.lock.unlock() }
    if let font = self.fonts[name] {
      return font
    }

    let font = SDFFont(name: name)
    self.fonts[name] = font
    return font
  }

  // MARK: - Faces

  /// Forgets every resolved face, for `TextFont.systemFamily`: text laid out after this
  /// resolves anew.
  package func removeResolvedFaces() {
    self.lock.withLock { self.faces.removeAll(keepingCapacity: true) }
    Self.facesGeneration &+= 1
  }

  /// Counts `removeResolvedFaces`: a thread's shaping cache drops what it holds when it moves.
  /// Read without the lock, one aligned word: a stale read is at worst one lookup late.
  nonisolated(unsafe) package static var facesGeneration = 0

  /// The CoreText font `font` draws with.
  package func face(for font: TextFont) -> ResolvedFace {
    if let face = self.lock.withLock({ self.faces[font] }) {
      return face
    }
    // Made outside the lock: two threads making the same face make equal ones.
    let face = Self.makeFace(font)
    return self.lock.withLock {
      if let existing = self.faces[font] {
        return existing
      }
      if self.faces.count >= Self.maxFaces {
        self.faces.removeAll(keepingCapacity: true)
      }
      self.faces[font] = face
      return face
    }
  }

  private static func makeFace(_ font: TextFont) -> ResolvedFace {
    let size = CGFloat(max(font.size, 0))
    var ctFont: CTFont
    var lineMetrics: LineMetrics?
    switch font.face {
    case .system(let design) where TextFont.systemFamily == .jetBrainsMono && design.isJetBrainsMono:
      // The design system's type, in the line box SF has in that design: code keeps SF Mono's.
      // SF when the bundle lacks it.
      let sf = Self.sanFrancisco(design, weight: font.weight, size: size)
      if let bundled = BundledFonts.jetBrainsMono(font.weight ?? .regular, size: size) {
        ctFont = bundled
        lineMetrics = LineMetrics(bundled, in: LineMetrics(sf))
      } else {
        ctFont = sf
      }
    case .system(let design):
      ctFont = Self.sanFrancisco(design, weight: font.weight, size: size)
    case .custom(let face):
      ctFont = CTFontCreateWithName(face.name as CFString, size, nil)
      if let weight = font.weight {
        let family = CTFontCopyFamilyName(ctFont) as String
        // `NSFontManager` picks a family's nearest weight by rules of its own, which CoreText's
        // matching does not reproduce. It is not documented as thread-safe, and faces are made
        // on every window's thread: this is its only use, one at a time.
        let weighted = Self.fontManagerLock.withLock {
          NSFontManager.shared.font(withFamily: family, traits: [], weight: weight.familyWeight, size: size)
        }
        if let weighted {
          ctFont = weighted as CTFont
        }
      }
    }

    var oblique = false
    if font.isItalic, !CTFontGetSymbolicTraits(ctFont).contains(.traitItalic) {
      if let italic = CTFontCreateCopyWithSymbolicTraits(ctFont, size, nil, .traitItalic, .traitItalic),
         CTFontGetSymbolicTraits(italic).contains(.traitItalic) {
        ctFont = italic
      } else {
        oblique = true
      }
    }

    if font.isMonospacedDigit {
      let feature: [CFString: Any] = [
        kCTFontFeatureTypeIdentifierKey: kNumberSpacingType,
        kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector,
      ]
      let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFeatureSettingsAttribute: [feature]] as CFDictionary)
      ctFont = CTFontCreateCopyWithAttributes(ctFont, size, nil, descriptor)
    }

    return ResolvedFace(font: ctFont, oblique: oblique, lineMetrics: lineMetrics)
  }

  /// San Francisco in `design`, as SwiftUI's `.system`, at an optical size pinned by
  /// `pinnedOpticalSize`.
  private static func sanFrancisco(_ design: TextFont.Design, weight: TextFont.Weight?, size: CGFloat) -> CTFont {
    let system = NSFont.systemFont(ofSize: size, weight: (weight ?? .regular).systemWeight)
    var made: NSFont? = system
    if let systemDesign = design.systemDesign, let descriptor = system.fontDescriptor.withDesign(systemDesign) {
      made = NSFont(descriptor: descriptor, size: size)
    }
    return Self.pinnedOpticalSize((made ?? system) as CTFont, size: size)
  }

  /// San Francisco's outlines change with size, along its optical size axis, under one PostScript
  /// name. Pinned to two instances — text below 20pt, display from there — so the atlas holds two
  /// of each glyph rather than one per size drawn.
  private static func pinnedOpticalSize(_ font: CTFont, size: CGFloat) -> CTFont {
    let opsz = NSNumber(value: 0x6F70_737A)
    guard var variation = CTFontCopyVariation(font) as? [NSNumber: NSNumber], variation[opsz] != nil else {
      return font
    }
    variation[opsz] = NSNumber(value: size < 20 ? 17 : 28)
    let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontVariationAttribute: variation] as CFDictionary)
    return CTFontCreateCopyWithAttributes(font, size, nil, descriptor)
  }

  /// Names the concrete face `font` draws: its PostScript name, which a variable font shares
  /// between instances, plus its variation, plus the slant. Glyphs are cached by it.
  package func faceKey(for font: CTFont, oblique: Bool) -> Int32 {
    self.lock.lock()
    defer { self.lock.unlock() }
    let id = ObjectIdentifier(font)
    if let entry = self.runFaces[id] {
      return oblique ? entry.oblique : entry.upright
    }
    if self.runFaces.count >= Self.maxFaces {
      self.runFaces.removeAll(keepingCapacity: true)
    }

    var name = CTFontCopyPostScriptName(font) as String
    if let variation = CTFontCopyVariation(font) as? [NSNumber: NSNumber] {
      for axis in variation.keys.sorted(by: { $0.intValue < $1.intValue }) {
        name += " \(axis)=\(variation[axis]!)"
      }
    }
    let upright = self.intern(name)
    let slanted = self.intern(name + " oblique")
    self.runFaces[id] = (font, slanted, upright)
    return oblique ? slanted : upright
  }

  private func intern(_ name: String) -> Int32 {
    if let key = self.faceKeys[name] {
      return key
    }
    let key = Int32(self.faceKeys.count)
    self.faceKeys[name] = key
    return key
  }

  // MARK: - Fast shaping

  /// The glyphs of `font` that need Core Text (see `FastShapingTriggers`), read from its tables
  /// the first time any size of its file, with its feature settings, is asked for. A thread
  /// keeps what it asked in its `FastShapingState`, so this lock is taken once per face.
  package func fastShapingTriggers(for font: CTFont) -> FastShapingTriggers {
    let key = Self.fastShapingKey(font)
    if let found = self.lock.withLock({ self.fastTriggers[key] }) {
      return found
    }
    // Read outside the lock: two threads reading the same font make equal sets.
    let triggers = FastShapingTriggers.make(font: font)
    return self.lock.withLock {
      if let existing = self.fastTriggers[key] {
        return existing
      }
      self.fastTriggers[key] = triggers
      return triggers
    }
  }

  /// A font file and the features its settings turn: the tables and the lookups that can fire
  /// are the same at every size and every point of a variation.
  private static func fastShapingKey(_ font: CTFont) -> String {
    var key = CTFontCopyPostScriptName(font) as String
    if let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL {
      key += "|" + url.path
    }
    if let settings = CTFontCopyFeatureSettings(font) {
      key += "|\(settings)"
    }
    return key
  }

  // MARK: - Glyphs

  /// Metrics of `glyph` in `font`, queueing its bake the first time it is seen. `font` can be at
  /// any size; the outline is scaled to em. `face` is `faceKey(for: font, oblique:)`.
  package func glyphMetrics(face: Int32, font: CTFont, glyph: CGGlyph, oblique: Bool) -> GlyphMetrics {
    self.glyphMetrics(face: face, font: font, glyph: glyph, oblique: oblique, thread: CoreThreadState.current)
  }

  /// As above, for a caller that read `CoreThreadState.current` once for many glyphs.
  @inline(__always)
  package func glyphMetrics(
    face: Int32, font: CTFont, glyph: CGGlyph, oblique: Bool, thread: CoreThreadState
  ) -> GlyphMetrics {
    if let metrics = thread.glyphTables.metrics(face: face, glyph: glyph) {
      return metrics
    }
    return self.resolveGlyph(face: face, font: font, glyph: glyph, oblique: oblique, thread: thread)
  }

  /// A miss of the thread's table: the shared cache, under the lock, then the thread's slot.
  private func resolveGlyph(
    face: Int32, font: CTFont, glyph: CGGlyph, oblique: Bool, thread: CoreThreadState
  ) -> GlyphMetrics {
    let key = GlyphKey(face: face, glyph: glyph)
    // Made under the lock, so two threads meeting a new glyph at once bake it once.
    let metrics = self.lock.withLock {
      if let metrics = self.glyphs[key] {
        return metrics
      }
      let metrics = self.makeGlyph(font: font, glyph: glyph, oblique: oblique)
      self.glyphs[key] = metrics
      return metrics
    }
    thread.glyphTables.store(metrics, face: face, glyph: glyph)
    return metrics
  }

  private func makeGlyph(font: CTFont, glyph: CGGlyph, oblique: Bool) -> GlyphMetrics {
    // the outline in em, whatever size the run font was made at, leaning when synthesized italic
    let scale = 1 / CTFontGetSize(font)
    var transform = CGAffineTransform(a: scale, b: 0, c: oblique ? scale * Self.obliqueShear : 0, d: scale, tx: 0, ty: 0)
    guard let outline = CTFontCreatePathForGlyph(font, glyph, &transform), !outline.isEmpty else {
      return GlyphMetrics()
    }
    // A variable font's contours overlap — San Francisco's B is a stem with two bowls laid over
    // it. The winding rule fills them right, but the distance is to the nearest edge, and edges
    // inside the ink would draw as hairlines: merged into one outline first.
    let path = outline.normalized(using: .winding)
    let (pathElements, subPaths) = Self.flatten(path)
    guard !subPaths.isEmpty else {
      return GlyphMetrics()
    }

    guard let region = SDFBaker.shared.bake(
      [SDFShapeGeometry(mode: .fillNonZero, pathElements: pathElements, subPaths: subPaths)],
      bounds: path.boundingBoxOfPath, texelsPerEm: Self.texelsPerEm,
      maxRegionTexels: Self.maxRegionTexels, label: "glyph \(glyph) of '\(CTFontCopyPostScriptName(font))'"
    ) else {
      return GlyphMetrics()
    }

    return GlyphMetrics(
      boundsMin: region.boundsMin, boundsMax: region.boundsMax,
      uvMin: region.uvMin, uvMax: region.uvMax, hasOutline: true
    )
  }

  /// Converts a glyph outline into the element list `bakeSDF` walks. Every subpath ends with a
  /// close element, and cubic curves are approximated by two quadratics.
  private static func flatten(_ path: CGPath) -> ([PathElement], [SubPath]) {
    var builder = SDFPathBuilder()

    path.applyWithBlock { pointer in
      let element = pointer.pointee
      let points = element.points
      func point(_ i: Int) -> float2 {
        float2(Float(points[i].x), Float(points[i].y))
      }

      switch element.type {
      case .moveToPoint:
        builder.move(to: point(0))
      case .addLineToPoint:
        builder.line(to: point(0))
      case .addQuadCurveToPoint:
        builder.quad(point(0), point(1))
      case .addCurveToPoint:
        builder.cubic(point(0), point(1), point(2))
      case .closeSubpath:
        builder.close()
      @unknown default:
        break
      }
    }

    return builder.finish()
  }
}

/// An installed face, by name. Draw with it through `TextFont.custom(_:size:)`.
public final class SDFFont: Hashable, Sendable {
  public let name: String

  fileprivate init(name: String) {
    self.name = name
  }

  public static func == (lhs: SDFFont, rhs: SDFFont) -> Bool {
    lhs === rhs
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(ObjectIdentifier(self))
  }
}

extension TextFont.Design {
  package var systemDesign: NSFontDescriptor.SystemDesign? {
    switch self {
    case .default: nil
    case .serif: .serif
    case .rounded: .rounded
    case .monospaced: .monospaced
    }
  }

  /// JetBrains Mono draws the default and monospaced designs; it has no rounded or serif one,
  /// which stay SF's.
  package var isJetBrainsMono: Bool {
    self == .default || self == .monospaced
  }
}
