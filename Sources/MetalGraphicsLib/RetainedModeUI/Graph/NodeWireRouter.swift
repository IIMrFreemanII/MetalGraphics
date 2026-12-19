import simd

/// How a `NodeGraph` draws its wires: AIStudio's three styles.
public enum NodeWireStyle: String, CaseIterable, Hashable, Sendable {
  /// Cubics leaving and arriving horizontally; a wire to a socket behind its source loops round.
  case curved
  /// Horizontal and vertical runs with rounded corners; a wire backwards detours round the cards.
  case rightAngle
  /// A short horizontal stub at each end and a straight run between.
  case straight

  public var title: String {
    switch self {
    case .curved: "Curved"
    case .rightAngle: "Right-angle"
    case .straight: "Straight"
    }
  }
}

/// A card's rect for routing round it: its top-left and bottom-right corners, graph points.
public struct NodeWireFrame: Hashable, Sendable {
  public var min: SIMD2<Float>
  public var max: SIMD2<Float>

  public init(min: SIMD2<Float>, max: SIMD2<Float>) {
    self.min = min
    self.max = max
  }

  public init(origin: SIMD2<Float>, size: SIMD2<Float>) {
    self.init(min: origin, max: origin + size)
  }
}

/// The shape of one wire, graph points: corners joined by straight runs (rounded by
/// `cornerRadius`), or a chain of cubics (start, then control, control, end). At most ten points,
/// kept inline, so routing a wire allocates nothing.
public struct NodeWireRoute: Equatable, Sendable {
  public enum Kind: Hashable, Sendable { case polyline, bezier }

  public static let capacity = 10

  public let kind: Kind
  public let cornerRadius: Float
  public private(set) var count = 0
  private var storage = InlineArray<10, SIMD2<Float>>(repeating: .zero)

  /// An empty route; `append` its points (no variadic list, which would allocate an array).
  init(_ kind: Kind, cornerRadius: Float = 0) {
    self.kind = kind
    self.cornerRadius = cornerRadius
  }

  mutating func append(_ p: SIMD2<Float>) {
    guard self.count < Self.capacity else { return }
    self.storage[self.count] = p
    self.count += 1
  }

  /// A route of `kind` through up to ten points.
  public init(_ kind: Kind, cornerRadius: Float = 0, points: [SIMD2<Float>]) {
    self.init(kind, cornerRadius: cornerRadius)
    for p in points { self.append(p) }
  }

  public subscript(_ i: Int) -> SIMD2<Float> { self.storage[i] }
  public var start: SIMD2<Float> { self.storage[0] }
  public var end: SIMD2<Float> { self.storage[max(self.count - 1, 0)] }
  /// Its points, for a test or an inspector; drawing uses `walk`.
  public var points: [SIMD2<Float>] { (0 ..< self.count).map { self.storage[$0] } }

  /// The box round its points, which holds the whole wire (a cubic stays inside its controls).
  public var bounds: (min: SIMD2<Float>, max: SIMD2<Float>) {
    var low = self.storage[0]
    var high = low
    for i in 1 ..< max(self.count, 1) {
      low = simd_min(low, self.storage[i])
      high = simd_max(high, self.storage[i])
    }
    return (low, high)
  }

  public static func == (a: NodeWireRoute, b: NodeWireRoute) -> Bool {
    guard a.kind == b.kind, a.cornerRadius == b.cornerRadius, a.count == b.count else { return false }
    for i in 0 ..< a.count where a.storage[i] != b.storage[i] { return false }
    return true
  }

  /// Calls `visit` with the points of the line it is drawn as, in order from the start: a straight
  /// run whole, a rounded corner in four, a cubic in `curveSteps`.
  public func walk(curveSteps: Int = 16, _ visit: (SIMD2<Float>) -> Void) {
    guard self.count > 0 else { return }
    visit(self.storage[0])
    switch self.kind {
    case .polyline:
      for i in 1 ..< self.count {
        let p = self.storage[i]
        guard i < self.count - 1, self.cornerRadius > 0 else { visit(p); continue }
        let previous = self.storage[i - 1]
        let next = self.storage[i + 1]
        let r = min(self.cornerRadius, simd_distance(previous, p) * 0.5, simd_distance(p, next) * 0.5)
        guard r > 0.5 else { visit(p); continue }
        // A quadratic through the corner, tangent to both runs: a quarter circle to the eye.
        let a = p + simd_normalize(previous - p) * r
        let b = p + simd_normalize(next - p) * r
        visit(a)
        for k in 1 ... 4 {
          let t = Float(k) / 4
          let u = 1 - t
          visit(a * (u * u) + p * (2 * u * t) + b * (t * t))
        }
      }
    case .bezier:
      var i = 1
      while i + 2 < self.count {
        let a = self.storage[i - 1], b = self.storage[i], c = self.storage[i + 1], d = self.storage[i + 2]
        for k in 1 ... max(curveSteps, 1) {
          visit(NodeCardDrawing.wirePoint(a, b, c, d, Float(k) / Float(max(curveSteps, 1))))
        }
        i += 3
      }
    }
  }

  /// How far `point` is from the wire as it is drawn.
  /// The point halfway along it: where a Reroute put on it with no point given goes.
  public var midpoint: SIMD2<Float> {
    var length: Float = 0
    var last: SIMD2<Float>?
    self.walk { p in
      if let a = last { length += simd_distance(a, p) }
      last = p
    }
    var travelled: Float = 0
    var result = self.count > 0 ? self.storage[0] : .zero
    var done = false
    last = nil
    self.walk { p in
      guard !done else { return }
      if let a = last {
        let step = simd_distance(a, p)
        if travelled + step >= length * 0.5, step > 0 {
          result = a + (p - a) * ((length * 0.5 - travelled) / step)
          done = true
        }
        travelled += step
      }
      last = p
    }
    return result
  }

  public func distance(to point: SIMD2<Float>) -> Float {
    var best = Float.greatestFiniteMagnitude
    var last: SIMD2<Float>?
    self.walk { p in
      if let a = last { best = min(best, NodeGraphGeometry.distance(from: point, toSegment: a, p)) }
      else { best = simd_distance(point, p) }
      last = p
    }
    return best
  }

  /// Draws it with graph point `g` at `g * scale + offset` (renderer coordinates), `width` wide
  /// (renderer units). `dash` (on, off; renderer units) draws it dashed.
  public func draw(
    scale: Float, offset: SIMD2<Float>, width: Float, color: float4, dash: SIMD2<Float>? = nil,
    in renderer: Graphics2D
  ) {
    guard color.w != 0, scale > 0, self.count > 1 else { return }
    var last: SIMD2<Float>?
    // Through the dash pattern: how far into the current on or off piece.
    var phase: Float = 0
    var on = true
    self.walk { g in
      let p = g * scale + offset
      defer { last = p }
      guard let a = last else { return }
      guard let dash else {
        renderer.draw(stroke: a, to: p, width: width, color: color)
        return
      }
      var from = a
      var remaining = simd_distance(a, p)
      guard remaining > 0 else { return }
      let direction = (p - a) / remaining
      while remaining > 0 {
        let piece = on ? dash.x : dash.y
        let take = min(piece - phase, remaining)
        let to = from + direction * take
        if on { renderer.draw(stroke: from, to: to, width: width, color: color) }
        phase += take
        remaining -= take
        from = to
        if phase >= piece {
          phase = 0
          on.toggle()
        }
      }
    }
  }
}

/// Routes wires from an output socket `a` (on the right edge of `sourceFrame`) to an input socket
/// `b` (on the left edge of `targetFrame`), graph points: AIStudio's `WireRouter`.
public enum NodeWireRouter {
  /// Every route leaves and enters its socket horizontally for this long.
  public static let stub: Float = 16
  public static let cornerRadius: Float = 8
  /// Between parallel vertical runs; `lane` is a small signed index (the input's row from the middle).
  public static let laneSpacing: Float = 6
  /// Kept between a detour and the cards it goes round.
  public static let clearance: Float = 24

  public static func route(
    from a: SIMD2<Float>, to b: SIMD2<Float>, style: NodeWireStyle, sourceFrame: NodeWireFrame? = nil,
    targetFrame: NodeWireFrame? = nil, lane: Int = 0
  ) -> NodeWireRoute {
    // A target to the right is a forward wire however close: the stubs and corners shrink to fit.
    // Only a target to the left needs a detour round the cards.
    let gap = b.x - a.x
    let forward = gap > 0.5
    let s = forward ? min(stub, gap / 3) : stub
    @inline(__always) func p(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2(x, y) }
    switch style {
    case .straight:
      var route = NodeWireRoute(.polyline)
      route.append(a); route.append(p(a.x + s, a.y)); route.append(p(b.x - s, b.y)); route.append(b)
      return route
    case .rightAngle:
      if forward {
        if abs(a.y - b.y) < 0.5 {
          var route = NodeWireRoute(.polyline)
          route.append(a); route.append(b)
          return route
        }
        let r = min(cornerRadius, gap / 4)
        let lo = a.x + s + r, hi = b.x - s - r
        let cx = lo < hi ? min(max((a.x + b.x) / 2 + Float(lane) * laneSpacing, lo), hi) : (a.x + b.x) / 2
        var route = NodeWireRoute(.polyline, cornerRadius: r)
        route.append(a); route.append(p(cx, a.y)); route.append(p(cx, b.y)); route.append(b)
        return route
      }
      let y = self.detourY(a: a, b: b, sourceFrame: sourceFrame, targetFrame: targetFrame, lane: lane)
      let x1 = a.x + stub + Float(max(lane, 0)) * laneSpacing
      let x2 = b.x - stub - Float(max(-lane, 0)) * laneSpacing
      var route = NodeWireRoute(.polyline, cornerRadius: cornerRadius)
      route.append(a); route.append(p(x1, a.y)); route.append(p(x1, y))
      route.append(p(x2, y)); route.append(p(x2, b.y)); route.append(b)
      return route
    case .curved:
      if forward || (sourceFrame == nil && targetFrame == nil) {
        let dx = max(abs(gap) * 0.5, min(50, max(abs(b.y - a.y) / 2, 8)))
        var route = NodeWireRoute(.bezier)
        route.append(a); route.append(p(a.x + dx, a.y)); route.append(p(b.x - dx, b.y)); route.append(b)
        return route
      }
      // A backward wire loops under (or between) the two cards instead of cutting through them.
      let y = self.detourY(a: a, b: b, sourceFrame: sourceFrame, targetFrame: targetFrame, lane: lane)
      let d = min(60, max(30, abs(y - a.y) / 2))
      let p1 = p(a.x + stub, y), p2 = p(b.x - stub, y)
      var route = NodeWireRoute(.bezier)
      route.append(a); route.append(p(a.x + stub + d, a.y)); route.append(p(a.x + stub + d, y)); route.append(p1)
      route.append(p(p1.x + (p2.x - p1.x) / 3, y)); route.append(p(p1.x + 2 * (p2.x - p1.x) / 3, y)); route.append(p2)
      route.append(p(b.x - stub - d, y)); route.append(p(b.x - stub - d, b.y)); route.append(b)
      return route
    }
  }

  /// A backward wire's horizontal run: in the gap between the two cards when there is one, else
  /// below both.
  static func detourY(
    a: SIMD2<Float>, b: SIMD2<Float>, sourceFrame: NodeWireFrame?, targetFrame: NodeWireFrame?, lane: Int
  ) -> Float {
    let s = sourceFrame ?? NodeWireFrame(min: a, max: a)
    let t = targetFrame ?? NodeWireFrame(min: b, max: b)
    let offset = Float(lane) * laneSpacing
    if t.min.y - s.max.y >= 2 * clearance { return (s.max.y + t.min.y) / 2 + offset }
    if s.min.y - t.max.y >= 2 * clearance { return (t.max.y + s.min.y) / 2 + offset }
    return max(s.max.y, t.max.y) + clearance + abs(offset)
  }
}
