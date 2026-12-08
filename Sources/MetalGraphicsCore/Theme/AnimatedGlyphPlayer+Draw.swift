import CoreText
import simd

// Drawing an animated glyph: each part is one `VectorGeometry` shared by the whole window,
// painted and placed per draw by its pose.

extension AnimatedGlyphPlayer {
  /// Draws the glyph where it is now, in its box at `topLeft` (window centered, in points, y
  /// down: the window's center is (0, 0)) and `extent` points across, which is the box scaled
  /// uniformly. Parts that move a little past the box (a nudge, an overshoot) have room, and
  /// are cut beyond it. `color` is the glyph's foreground, `tints` colours its tintable parts,
  /// `opacity` multiplies every part's.
  public mutating func draw(
    in g: Graphics2D, topLeft: float2, extent: float2, color: float4, tints: GlyphTints, opacity: Float
  ) {
    self.updatePoses()
    let p = self.style.hasMorph ? self.morph.value(at: self.now) : 0
    Self.draw(
      self.style, self.poses, g, topLeft: topLeft, extent: extent, color: color, tints: tints,
      opacity: opacity, morph: p, morphPaths: &self.morphPaths, ownsMorph: true
    )
  }

  /// A shape of a glyph, filled or stroked (`variant` 1 for a morph's active outline): the key of
  /// the window's shared shapes.
  struct ShapeKey: Hashable {
    var glyph: AnimatedGlyph
    var node: UInt16
    var fill: Bool
    var variant: UInt8
  }

  struct PoseKey: Hashable {
    var glyph: AnimatedGlyph
    var active: Bool?
  }

  /// The player's own path for a morphing part partway, re-baked as it moves.
  private static func morphPath(
    _ paths: inout [Int: VectorPath], _ node: Int, _ from: String, _ to: String, _ progress: Float
  ) -> VectorPath {
    let path = paths[node] ?? {
      let made = VectorPath(morphing: from, to: to)
      paths[node] = made
      return made
    }()
    if path.morphProgress != progress {
      path.morphProgress = progress
    }
    return path
  }

  fileprivate static func draw(
    _ style: AnimatedGlyphStyle, _ poses: [GlyphPose], _ g: Graphics2D,
    topLeft: float2, extent: float2, color: float4, tints: GlyphTints, opacity effectOpacity: Float,
    morph: Float, morphPaths: inout [Int: VectorPath], ownsMorph: Bool
  ) {
    let unitScale = extent.x / style.box.x
    // Parts move a little past the box (a nudge, an overshoot): room for them, cut beyond.
    let clipMin = topLeft - extent * 0.5
    let clipMax = topLeft + extent * 1.5
    let nodes = style.nodes
    // world maps and opacities, parents first, on the stack for the few parts a glyph has
    withUnsafeTemporaryAllocation(of: (simd_float2x2, SIMD2<Float>, Float).self, capacity: nodes.count) { world in
      for i in nodes.indices {
        let node = nodes[i], pose = poses[i]
        var linear = matrix_identity_float2x2, translation = SIMD2<Float>(0, 0)
        if let attr = node.attrTransform {
          linear = attr.linear; translation = attr.translation
        } else if !pose.transform.isIdentity {
          let origin = Self.origin(pose, node, box: style.box)
          if let m = Self.affine(pose.transform, origin: origin) { linear = m.linear; translation = m.translation }
        }
        var alpha = pose.opacity
        if node.parent >= 0 {
          let (pl, pt, po) = world[node.parent]
          translation = pl * translation + pt
          linear = pl * linear
          alpha *= po
        }
        world[i] = (linear, translation, alpha)
        guard !node.isGroup, alpha > 0, abs(linear.determinant) > 1e-6 else { continue }
        let placement = VectorPlacement(opacity: alpha, extra: (linear: linear, translation: translation))

        let fill = Self.resolve(node.fill, color, tints)
        if let fill {
          let shape = Self.shape(g, style, i, fill: true, morph: morph, morphPaths: &morphPaths, ownsMorph: ownsMorph)
          g.draw(
            shape, paint: VectorPaint(isStroke: false, color: fill), placement: placement,
            origin: topLeft, unitScale: unitScale, clipMin: clipMin, clipMax: clipMax, opacity: effectOpacity
          )
        }
        guard let stroke = Self.resolve(pose.stroke ?? node.stroke, color, tints), node.strokeWidth > 0
        else { continue }
        let shape = Self.shape(g, style, i, fill: false, morph: morph, morphPaths: &morphPaths, ownsMorph: ownsMorph)
        var paint = VectorPaint(isStroke: true, color: stroke, lineWidth: node.strokeWidth)
        // a dash pattern drawn as up to two trimmed pieces
        guard let dash = pose.dashArray, dash.x + dash.y > 0 else {
          g.draw(
            shape, paint: paint, placement: placement,
            origin: topLeft, unitScale: unitScale, clipMin: clipMin, clipMax: clipMax, opacity: effectOpacity
          )
          continue
        }
        let length = node.pathLength ?? 1
        let period = dash.x + dash.y
        var k = ((pose.dashOffset - dash.x) / period).rounded(.down)
        var drawn = 0
        while drawn < 3 {
          let a = k * period - pose.dashOffset
          if a >= length { break }
          let lo = max(a, 0), hi = min(a + dash.x, length)
          if hi > lo {
            paint.trim = float2(lo / length, hi / length)
            g.draw(
              shape, paint: paint, placement: placement,
              origin: topLeft, unitScale: unitScale, clipMin: clipMin, clipMax: clipMax, opacity: effectOpacity
            )
            drawn += 1
          }
          k += 1
        }
      }
    }
  }

  /// The part's transform origin, in its box units.
  private static func origin(_ pose: GlyphPose, _ node: GlyphNode, box: SIMD2<Float>) -> SIMD2<Float> {
    let (ref0, refSize) = pose.fillBox ? (node.bounds.min, node.bounds.max - node.bounds.min) : (SIMD2<Float>(0, 0), box)
    func resolve(_ l: GlyphLength, _ axis: Int) -> Float {
      switch l {
      case .px(let v): v
      case .percent(let p): refSize[axis] * p
      }
    }
    return ref0 + SIMD2(resolve(pose.origin.0, 0), resolve(pose.origin.1, 1))
  }

  private static func resolve(_ c: GlyphColor, _ base: float4, _ tints: GlyphTints) -> float4? {
    switch c {
    case .none: nil
    case .current: base
    case .hue(let h): .hue(h)
    case .role(let r): .role(r)
    case .literal(let v): v
    case .tint(let t, let fallback): tints[t] ?? Self.resolve(fallback, base, tints)
    }
  }

  private static func shape(
    _ g: Graphics2D, _ style: AnimatedGlyphStyle, _ i: Int, fill: Bool,
    morph: Float, morphPaths: inout [Int: VectorPath], ownsMorph: Bool
  ) -> VectorGeometry {
    let node = style.nodes[i]
    if let to = node.morph, case .path(let from) = node.shape {
      // partway, overshoot included: the player's own path; at either end, the shared one
      if morph != 0, morph != 1, ownsMorph {
        return .path(Self.morphPath(&morphPaths, i, from, to, morph))
      }
      let variant: UInt8 = morph >= 1 ? 1 : 0
      return Self.cached(g, ShapeKey(glyph: style.glyph, node: UInt16(i), fill: fill, variant: variant)) {
        .path(VectorPath(d: variant == 1 ? to : from))
      }
    }
    return Self.cached(g, ShapeKey(glyph: style.glyph, node: UInt16(i), fill: fill, variant: 0)) {
      switch node.shape {
      case .path(let d): .path(VectorPath(d: d))
      case .circle(let c, let r): .circle(center: c, radius: r)
      case .rect(let o, let s, let r): .roundedRect(origin: o, size: s, cornerRadius: r)
      case .text(let text): .path(Self.outline(text))
      case .group: .path(VectorPath(d: ""))
      }
    }
  }

  private static func cached(_ g: Graphics2D, _ key: ShapeKey, _ make: () -> VectorGeometry) -> VectorGeometry {
    if let made = g.animatedGlyphCache.shapes[key] { return made }
    let made = make()
    g.animatedGlyphCache.shapes[key] = made
    return made
  }

  /// A badge's text as its outline, in the bold system face the template's `-apple-system`
  /// draws (or Georgia): centred on its anchor, on its central baseline.
  static func outline(_ text: GlyphText) -> VectorPath {
    // made large and scaled down, so CoreText's hinting has no say
    let big: CGFloat = 100, k = CGFloat(text.size) / big
    let font: CTFont = text.serif
      ? CTFontCreateWithName("Georgia-Bold" as CFString, big, nil)
      : CTFontCreateUIFontForLanguage(.emphasizedSystem, big, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, big, nil)
    let attributed = CFAttributedStringCreate(nil, text.string as CFString, [kCTFontAttributeName: font] as CFDictionary)!
    let line = CTLineCreateWithAttributedString(attributed)
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
    let x0 = CGFloat(text.anchor.x) - width * k / 2
    // `dominant-baseline: central`: the middle of ascent and descent on the anchor
    let baseline = CGFloat(text.anchor.y) + (ascent - descent) / 2 * k
    return VectorPath { builder in
      for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(), &glyphs)
        CTRunGetPositions(run, CFRange(), &positions)
        for (g, p) in zip(glyphs, positions) {
          guard let outline = CTFontCreatePathForGlyph(font, g, nil) else { continue }
          func map(_ q: CGPoint) -> float2 {
            float2(Float(x0 + (p.x + q.x) * k), Float(baseline - (p.y + q.y) * k))
          }
          outline.applyWithBlock { element in
            let e = element.pointee, pts = e.points
            switch e.type {
            case .moveToPoint: builder.move(to: map(pts[0]))
            case .addLineToPoint: builder.addLine(to: map(pts[0]))
            case .addQuadCurveToPoint: builder.addQuadCurve(to: map(pts[1]), control: map(pts[0]))
            case .addCurveToPoint: builder.addCurve(to: map(pts[2]), control1: map(pts[0]), control2: map(pts[1]))
            case .closeSubpath: builder.closeSubpath()
            @unknown default: break
            }
          }
        }
      }
    }
  }

  /// The part's transform about its origin, as a map of box units; nil when it does not move.
  package static func affine(_ t: GlyphTransform, origin: float2) -> (linear: float2x2, translation: float2)? {
    guard !t.isIdentity else { return nil }
    let r = t.rotation * .pi / 180, c = cos(r), s = sin(r)
    let rotate = float2x2(columns: (float2(c, s), float2(-s, c)))
    let skew = float2x2(columns: (float2(1, 0), float2(tan(t.skewX * .pi / 180), 1)))
    let scale = float2x2(columns: (float2(t.sx, 0), float2(0, t.sy)))
    let linear = rotate * skew * scale
    return (linear, origin + float2(t.tx, t.ty) - linear * origin)
  }

  /// A glyph with no motion, at rest or in its end state: its poses are worked out once per
  /// window. `size` fits its box's longer side.
  fileprivate static func drawAtRest(
    _ glyph: AnimatedGlyph, active: Bool?, in g: Graphics2D, topLeft: float2, size: Float,
    color: float4, opacity: Float
  ) {
    let style = glyph.style
    let key = PoseKey(glyph: glyph, active: active)
    let poses = g.animatedGlyphCache.poses[key] ?? {
      let player = AnimatedGlyphPlayer(glyph, trigger: .none, active: active, now: 0, isLive: false)
      var poses: [GlyphPose] = []
      for i in style.nodes.indices {
        let s = player.computed[i]
        poses.append(GlyphPose(
          transform: GlyphTransform(packed: s.transform), opacity: s.opacity[0], dashOffset: s.dashOffset[0],
          dashArray: s.hasDashArray ? SIMD2(s.dashArray[0], s.dashArray[1]) : nil,
          stroke: s.stroke, origin: s.origin, fillBox: s.fillBox
        ))
      }
      g.animatedGlyphCache.poses[key] = poses
      return poses
    }()
    let box = glyph.box
    var noMorphPaths: [Int: VectorPath] = [:]
    Self.draw(
      style, poses, g, topLeft: topLeft, extent: box * (size / max(box.x, box.y)), color: color,
      tints: GlyphTints(), opacity: opacity, morph: active == true ? 1 : 0, morphPaths: &noMorphPaths,
      ownsMorph: false
    )
  }
}

extension Graphics2D {
  /// Draws a glyph with no motion, at rest or in its end state, where no player can hold it: a
  /// code editor's fold marks, drawn line by line. `topLeft` is window centered, in points, y
  /// down; `size` fits its box's longer side. Its pose is worked out once per window.
  public func draw(
    animatedGlyph glyph: AnimatedGlyph, active: Bool?, topLeft: float2, size: Float,
    color: float4, opacity: Float = 1
  ) {
    AnimatedGlyphPlayer.drawAtRest(
      glyph, active: active, in: self, topLeft: topLeft, size: size, color: color, opacity: opacity
    )
  }
}

// MARK: - Values

/// Where a part is: its transform about its origin, its opacity and its dash.
package struct GlyphPose {
  package var transform = GlyphTransform.identity
  package var opacity: Float = 1
  package var dashOffset: Float = 0
  package var dashArray: SIMD2<Float>? = nil
  package var stroke: GlyphColor? = nil
  package var origin: (GlyphLength, GlyphLength) = (.px(0), .px(0))
  package var fillBox = false

  package init(
    transform: GlyphTransform = .identity, opacity: Float = 1, dashOffset: Float = 0,
    dashArray: SIMD2<Float>? = nil, stroke: GlyphColor? = nil,
    origin: (GlyphLength, GlyphLength) = (.px(0), .px(0)), fillBox: Bool = false
  ) {
    self.transform = transform
    self.opacity = opacity
    self.dashOffset = dashOffset
    self.dashArray = dashArray
    self.stroke = stroke
    self.origin = origin
    self.fillBox = fillBox
  }
}

/// The colours a page gives an icon's tintable parts, by `GlyphTint`.
public struct GlyphTints: Equatable, Sendable {
  private var fill: float4? = nil, badge: float4? = nil, check: float4? = nil, swift: float4? = nil, fileType: float4? = nil

  public init() {}

  public subscript(_ tint: GlyphTint) -> float4? {
    get {
      switch tint {
      case .fill: self.fill
      case .badge: self.badge
      case .check: self.check
      case .swift: self.swift
      case .fileType: self.fileType
      }
    }
    set {
      switch tint {
      case .fill: self.fill = newValue
      case .badge: self.badge = newValue
      case .check: self.check = newValue
      case .swift: self.swift = newValue
      case .fileType: self.fileType = newValue
      }
    }
  }
}

/// The play/pause morph's spring (stiffness 380, damping 0.34), as the template steps it by
/// hand: retargeted from where it is, keeping its velocity.
package struct MorphSpring {
  package var from: Float = 0
  package var velocity: Float = 0
  package var target: Float = 0
  package var start: Double = 0
  package var speed: Float = 1
  package var settlesAt: Double = 0

  package static let stiffness: Float = 380
  package static let damping: Float = 0.34

  package init(
    from: Float = 0, velocity: Float = 0, target: Float = 0, start: Double = 0, speed: Float = 1, settlesAt: Double = 0
  ) {
    self.from = from; self.velocity = velocity; self.target = target
    self.start = start; self.speed = speed; self.settlesAt = settlesAt
  }

  package func state(at now: Double) -> (x: Float, v: Float) {
    guard now < self.settlesAt else { return (self.target, 0) }
    let t = Float(now - self.start) * self.speed
    return GlyphEasing.spring(t, from: self.from, velocity: self.velocity, to: self.target, stiffness: Self.stiffness, damping: Self.damping)
  }

  package func value(at now: Double) -> Float { self.state(at: now).x }

  package mutating func snap(_ target: Float) {
    self = MorphSpring(from: target, velocity: 0, target: target, start: 0, speed: 1, settlesAt: 0)
  }

  package mutating func retarget(_ target: Float, at now: Double, speed: Float) {
    let (x, v) = self.state(at: now)
    guard target != self.target || now < self.settlesAt else { return }
    self.from = x
    self.velocity = v
    self.target = target
    self.start = now
    self.speed = max(speed, 0.05)
    // settled as the template stops: within 0.001, slower than 0.01 a second
    var t: Float = 0
    while t < 3 {
      t += 1 / 240
      let s = GlyphEasing.spring(t, from: x, velocity: v, to: target, stiffness: Self.stiffness, damping: Self.damping)
      if abs(s.x - target) < 0.001 && abs(s.v) < 0.01 { break }
    }
    self.settlesAt = now + Double(t / self.speed)
  }
}

// MARK: - The window's cache

/// The animated glyphs' shapes, baked once per window and shared by every player in it (each
/// draw paints and places a shape, then draws it), and the rest poses of glyphs drawn without a
/// player (fold marks), per glyph and state.
final class AnimatedGlyphCache {
  var shapes: [AnimatedGlyphPlayer.ShapeKey: VectorGeometry] = [:]
  var poses: [AnimatedGlyphPlayer.PoseKey: [GlyphPose]] = [:]
}

extension Graphics2D {
  /// This window's `AnimatedGlyphCache`, in the core's per-window slot for a UI layer.
  var animatedGlyphCache: AnimatedGlyphCache {
    if let cache = self.uiCache { return unsafeDowncast(cache, to: AnimatedGlyphCache.self) }
    let cache = AnimatedGlyphCache()
    self.uiCache = cache
    return cache
  }
}
