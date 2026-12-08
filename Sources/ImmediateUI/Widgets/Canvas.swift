import MetalGraphicsCore
import simd

/// A path made once and drawn by handle: `ui.path(d:)` or `ui.makePath { … }`. Drawing it with a
/// new transform, colour or trim never bakes it again.
public struct PathHandle: Hashable, Sendable, BitwiseCopyable {
  @usableFromInline let raw: Int32
  @inlinable init(raw: Int32) { self.raw = raw }
}

/// One shape of a canvas, as recorded: plain values, drawn through `Graphics2D.draw(_:paint:placement:)`.
@usableFromInline
struct CanvasRow: BitwiseCopyable {
  @usableFromInline enum Kind: UInt8, BitwiseCopyable { case circle, ellipse, rect, path, line }
  @usableFromInline var kind: Kind
  @usableFromInline var isStroke = false
  @usableFromInline var path: Int32 = -1
  /// circle: center, radius; ellipse: center, radii; rect: origin, size; line: from, to.
  @usableFromInline var a = float4.zero
  /// rect: corner radius.
  @usableFromInline var b: Float = 0
  @usableFromInline var color: float4 = .label
  @usableFromInline var lineWidth: Float = 1
  @usableFromInline var trim = float2(0, 1)
  @usableFromInline var rotation: Float = 0
  @usableFromInline var scale: Float = 1
  /// NaN for the shape's center.
  @usableFromInline var rotationAnchor = float2(.nan, .nan)
  @usableFromInline var scaleAnchor = float2(.nan, .nan)
  @usableFromInline var offset = float2.zero
  @usableFromInline var opacity: Float = 1

  @inlinable init(kind: Kind) { self.kind = kind }
}

/// A canvas node's payload: its rows, its units, how it fits.
@usableFromInline
struct CanvasPayload: BitwiseCopyable {
  @usableFromInline var first: Int32
  @usableFromInline var count: Int32
  @usableFromInline var units: float2
  @usableFromInline var mode: ImageMode
}

/// Where a canvas shape was drawn last frame: the window → shape map `Graphics2D` returned.
struct CanvasHit: BitwiseCopyable {
  var linear = matrix_identity_float2x2
  var translation = float2.zero
  var clipMin = float2(1, 1)
  var clipMax = float2(0, 0)
}

/// What a canvas records shapes into: `ui.canvas("gauge", width: 24, height: 24) { c in … }`.
public struct Canvas {
  @usableFromInline unowned(unsafe) let ui: ImmediateContext
  @usableFromInline let payload: Int32
  /// This canvas's rows last frame, for hit-testing: the first row's index then, and how many.
  @usableFromInline let lastFirst: Int32
  @usableFromInline let lastCount: Int32
  @usableFromInline let hovering: Bool
  @usableFromInline let clicking: Bool

  @inlinable init(ui: ImmediateContext, payload: Int32, lastFirst: Int32, lastCount: Int32, hovering: Bool, clicking: Bool) {
    self.ui = ui
    self.payload = payload
    self.lastFirst = lastFirst
    self.lastCount = lastCount
    self.hovering = hovering
    self.clicking = clicking
  }

  @inlinable
  func add(_ row: CanvasRow) -> CanvasShape {
    let index = self.ui.nodes.canvasRows.append(row)
    let local = index - self.ui.nodes.canvases[self.payload].first
    self.ui.nodes.canvases[self.payload].count += 1
    return CanvasShape(canvas: self, row: index, local: local)
  }

  /// A circle, filled in `.label` until `.fill` or `.stroke` says otherwise.
  @inlinable @discardableResult
  public func circle(center: float2, radius: Float) -> CanvasShape {
    var r = CanvasRow(kind: .circle)
    r.a = float4(center.x, center.y, radius, 0)
    return self.add(r)
  }

  @inlinable @discardableResult
  public func ellipse(center: float2, radii: float2) -> CanvasShape {
    var r = CanvasRow(kind: .ellipse)
    r.a = float4(center.x, center.y, radii.x, radii.y)
    return self.add(r)
  }

  @inlinable @discardableResult
  public func rect(origin: float2, size: float2, cornerRadius: Float = 0) -> CanvasShape {
    var r = CanvasRow(kind: .rect)
    r.a = float4(origin.x, origin.y, size.x, size.y)
    r.b = cornerRadius
    return self.add(r)
  }

  /// A path made with `ui.path(d:)` or `ui.makePath`.
  @inlinable @discardableResult
  public func path(_ handle: PathHandle) -> CanvasShape {
    var r = CanvasRow(kind: .path)
    r.path = handle.raw
    return self.add(r)
  }

  /// A straight stroke: free to change every frame (a graph's segments).
  @inlinable @discardableResult
  public func line(from: float2, to: float2, width: Float = 1, color: float4 = .label) -> CanvasShape {
    var r = CanvasRow(kind: .line)
    r.a = float4(from.x, from.y, to.x, to.y)
    r.isStroke = true
    r.lineWidth = width
    r.color = color
    return self.add(r)
  }
}

/// A recorded canvas shape: chain its paint and placement, ask whether the pointer is on it.
public struct CanvasShape {
  @usableFromInline let canvas: Canvas
  @usableFromInline let row: Int32
  /// Its index within the canvas, which last frame's hit map is kept by.
  @usableFromInline let local: Int32

  @inlinable init(canvas: Canvas, row: Int32, local: Int32) {
    self.canvas = canvas
    self.row = row
    self.local = local
  }

  @inlinable var ui: ImmediateContext { self.canvas.ui }

  @inlinable @discardableResult
  public func fill(_ color: float4) -> CanvasShape {
    self.ui.nodes.canvasRows[self.row].isStroke = false
    self.ui.nodes.canvasRows[self.row].color = color
    return self
  }

  @inlinable @discardableResult
  public func stroke(_ color: float4, lineWidth: Float = 1) -> CanvasShape {
    self.ui.nodes.canvasRows[self.row].isStroke = true
    self.ui.nodes.canvasRows[self.row].color = color
    self.ui.nodes.canvasRows[self.row].lineWidth = lineWidth
    return self
  }

  /// The part of a stroke drawn, as fractions of its length.
  @inlinable @discardableResult
  public func trim(from: Float = 0, to: Float = 1) -> CanvasShape {
    self.ui.nodes.canvasRows[self.row].trim = float2(from, to)
    return self
  }

  /// Turns it `degrees` clockwise about `anchor` (its center when nil), in canvas units.
  @inlinable @discardableResult
  public func rotation(degrees: Float, anchor: float2? = nil) -> CanvasShape {
    self.ui.nodes.canvasRows[self.row].rotation = degrees
    self.ui.nodes.canvasRows[self.row].rotationAnchor = anchor ?? float2(.nan, .nan)
    return self
  }

  @inlinable @discardableResult
  public func scale(_ scale: Float, anchor: float2? = nil) -> CanvasShape {
    self.ui.nodes.canvasRows[self.row].scale = scale
    self.ui.nodes.canvasRows[self.row].scaleAnchor = anchor ?? float2(.nan, .nan)
    return self
  }

  @inlinable @discardableResult
  public func offset(x: Float = 0, y: Float = 0) -> CanvasShape {
    self.ui.nodes.canvasRows[self.row].offset = float2(x, y)
    return self
  }

  @inlinable @discardableResult
  public func opacity(_ opacity: Float) -> CanvasShape {
    self.ui.nodes.canvasRows[self.row].opacity = opacity
    return self
  }

  /// Whether the pointer is exactly on it (its fill, or its trimmed stroke), by where it was drawn
  /// last frame. Every shape under the pointer answers true: the one drawn last is on top.
  public var hovered: Bool {
    guard self.canvas.hovering, self.local < self.canvas.lastCount else { return false }
    let ui = self.ui
    let hitIndex = Int(self.canvas.lastFirst + self.local)
    guard hitIndex < ui.canvasHits.count else { return false }
    let hit = ui.canvasHits[hitIndex]
    let p = ui.input.mousePosition
    guard p.x >= hit.clipMin.x, p.y >= hit.clipMin.y, p.x <= hit.clipMax.x, p.y <= hit.clipMax.y else { return false }
    let local = hit.linear * p + hit.translation
    let row = ui.nodes.canvasRows[self.row]
    guard let geometry = ui.geometry(of: row) else { return false }
    if row.kind == .line {
      // Within half the width of the segment.
      let a = float2(row.a.x, row.a.y), b = float2(row.a.z, row.a.w)
      let ab = b - a
      let t = simd_clamp(simd_dot(local - a, ab) / max(simd_length_squared(ab), 1e-6), 0, 1)
      return simd_distance(local, a + ab * t) <= max(row.lineWidth * 0.5, 2)
    }
    return vectorHitTest(geometry, paint: VectorPaint(isStroke: row.isStroke, color: row.color, lineWidth: row.lineWidth, trim: row.trim), point: local)
  }

  /// Hovered, and the canvas was clicked this frame.
  public var clicked: Bool { self.canvas.clicking && self.hovered }
}

extension ImmediateContext {
  /// Vector shapes in a coordinate space of their own, `width` by `height` units, y down, as the
  /// retained `VectorCanvas`: at that many points, or fitted to the space it is given keeping its
  /// proportions (`mode: .fit`); what its shapes draw outside it is cut off. Circles, ellipses,
  /// rounded rectangles and lines are analytic, so changing them every frame is free; a path is
  /// made once (`path(d:)`) and never baked again for a new transform, colour or trim.
  ///
  ///     ui.canvas("gauge", width: 24, height: 24, .frame(width: 48, height: 48)) { c in
  ///       c.circle(center: float2(12, 12), radius: 10).stroke(.separator, lineWidth: 2)
  ///       c.circle(center: float2(12, 12), radius: 10).stroke(.accent, lineWidth: 2).trim(to: progress).rotation(degrees: -90)
  ///     }
  public func canvas(
    _ label: ImText, width: Float, height: Float, mode: ImageMode = .natural, _ style: Style = .none,
    content: (Canvas) -> Void
  ) {
    let id = self.id(label)
    let state = self.interact(id)
    let slot = self.canvasRanges.slot(for: id, frame: self.frame)
    let last = self.canvasRanges.values[slot]
    let first = Int32(self.nodes.canvasRows.count)
    let payload = self.nodes.canvases.append(CanvasPayload(first: first, count: 0, units: float2(width, height), mode: mode))
    var s = style
    let natural = float2(width, height)
    switch mode {
    case .natural:
      if s.spec.x.mode == .fit { s.spec.x.mode = .fixed; s.spec.x.value = natural.x + s.spec.padding.y + s.spec.padding.w }
      if s.spec.y.mode == .fit { s.spec.y.mode = .fixed; s.spec.y.value = natural.y + s.spec.padding.x + s.spec.padding.z }
    case .stretch, .fill:
      s = Self.flexible(s)
    case .fit:
      if s.spec.x.mode == .fit, s.spec.x.max == .infinity { s.spec.x.mode = .grow }
    }
    s.flags.insert(.clips)
    let meta = self.nodes.metas.append(NodeMeta(label: style.help.isEmpty ? label : style.help, role: .image))
    self.append(.canvas, s, id: id, flags: .interactive, payload: payload, interact: state.slot, meta: meta)
    content(Canvas(
      ui: self, payload: payload, lastFirst: last.x, lastCount: last.y,
      hovering: state.hovered, clicking: state.clicked
    ))
    self.canvasRanges.values[slot] = SIMD2<Int32>(first, self.nodes.canvases[payload].count)
  }

  /// A path from SVG path data, made once per string.
  public func path(d: String) -> PathHandle {
    if let raw = self.pathNames[d] { return PathHandle(raw: raw) }
    // One for fills and one for strokes: a path holds one bake, of one or the other.
    self.paths.append(VectorPath(d: d))
    self.strokePaths.append(VectorPath(d: d))
    let raw = Int32(self.paths.count - 1)
    self.pathNames[d] = raw
    return PathHandle(raw: raw)
  }

  /// A path built with `PathBuilder`. Each call makes a new one: call once and keep the handle.
  public func makePath(_ build: (inout PathBuilder) -> Void) -> PathHandle {
    self.paths.append(VectorPath(build))
    self.strokePaths.append(VectorPath(build))
    return PathHandle(raw: Int32(self.paths.count - 1))
  }

  @usableFromInline
  func geometry(of row: CanvasRow) -> VectorGeometry? {
    switch row.kind {
    case .circle: return .circle(center: float2(row.a.x, row.a.y), radius: row.a.z)
    case .ellipse: return .ellipse(center: float2(row.a.x, row.a.y), radii: float2(row.a.z, row.a.w))
    case .rect: return .roundedRect(origin: float2(row.a.x, row.a.y), size: float2(row.a.z, row.a.w), cornerRadius: row.b)
    case .path:
      guard row.path >= 0, Int(row.path) < self.paths.count else { return nil }
      return .path(row.isStroke ? self.strokePaths[Int(row.path)] : self.paths[Int(row.path)])
    case .line: return .circle(center: .zero, radius: 0)
    }
  }

  /// Draws canvas node `i`: its rows in order, each above the last, and keeps where each went.
  @inline(__always)
  func drawCanvas(_ i: Int, _ nodes: Nodes, _ graphics: Graphics2D, position: float2, size: float2, scale: Float, dim: Float) {
    let p = nodes.canvases[nodes.payload[i]]
    let s = nodes.spec[i]
    let contentOrigin = position + float2(s.padding.y, s.padding.x) * scale
    let contentSize = size - float2(s.padding.y + s.padding.w, s.padding.x + s.padding.z) * scale
    guard contentSize.x > 0, contentSize.y > 0, p.units.x > 0, p.units.y > 0 else { return }
    let unitScale = p.mode == .fill ? max(contentSize.x / p.units.x, contentSize.y / p.units.y)
      : p.mode == .stretch ? min(contentSize.x / p.units.x, contentSize.y / p.units.y)
      : min(contentSize.x / p.units.x, contentSize.y / p.units.y)
    let origin = contentOrigin + (contentSize - p.units * unitScale) * 0.5
    let clipMax = contentOrigin + contentSize
    let ghost = nodes.canvasRows.base != self.nodes.canvasRows.base
    let needed = Int(p.first + p.count)
    if !ghost, self.canvasHits.count < needed {
      self.canvasHits.append(repeating: CanvasHit(), count: needed - self.canvasHits.count)
    }
    let half = graphics.size * 0.5
    for r in Int(p.first)..<needed {
      let row = nodes.canvasRows[r]
      var color = row.color
      color.w *= dim
      if row.kind == .line {
        // A segment: turned and scaled about its middle, then moved.
        let a = float2(row.a.x, row.a.y), b = float2(row.a.z, row.a.w)
        let c = (a + b) * 0.5
        let turn = float2x2(rotation: row.rotation * .pi / 180)
        let a2 = turn * ((a - c) * row.scale) + c + row.offset
        let b2 = turn * ((b - c) * row.scale) + c + row.offset
        var ink = graphics.resolve(color)
        ink.w *= row.opacity
        graphics.draw(stroke: origin + a2 * unitScale, to: origin + b2 * unitScale, width: row.lineWidth * row.scale * unitScale, color: ink)
        if !ghost {
          // Units from window points (top left): undo the canvas map; shapes test the segment.
          let k = 1 / unitScale
          self.canvasHits[r] = CanvasHit(
            linear: float2x2(diagonal: float2(k, k)), translation: -(origin + half) * k,
            clipMin: contentOrigin + half, clipMax: clipMax + half
          )
        }
        continue
      }
      guard let geometry = self.geometry(of: row) else { continue }
      let paint = VectorPaint(isStroke: row.isStroke, color: color, lineWidth: row.lineWidth, trim: row.trim)
      let placement = VectorPlacement(
        rotation: row.rotation, scale: row.scale,
        rotationAnchor: row.rotationAnchor.x.isNaN ? nil : row.rotationAnchor,
        scaleAnchor: row.scaleAnchor.x.isNaN ? nil : row.scaleAnchor,
        offset: row.offset, opacity: row.opacity
      )
      let hit = graphics.draw(geometry, paint: paint, placement: placement, origin: origin, unitScale: unitScale,
                              clipMin: contentOrigin, clipMax: clipMax)
      if !ghost {
        if let hit {
          self.canvasHits[r] = CanvasHit(linear: hit.linear, translation: hit.translation, clipMin: hit.clipMin, clipMax: hit.clipMax)
        } else {
          self.canvasHits[r] = CanvasHit()
        }
      }
    }
  }
}
