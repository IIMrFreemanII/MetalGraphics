import simd

/// The minimap's measures: a small overview in a `NodeGraph`'s bottom-right corner of every card
/// and group and of the part in view, which a click or drag moves the view to (AIStudio's
/// `MinimapView`). Pure values, worked out from the graph each time they are needed.
public struct NodeGraphMinimap: Hashable, Sendable {
  /// Its size and its distance from the graph's edges, in view points.
  public static let size = SIMD2<Float>(200, 130)
  public static let margin: Float = 12
  /// Room left round everything it shows, in graph points.
  public static let padding: Float = 40

  /// Its top-left corner in the graph's view.
  public var origin: SIMD2<Float>
  /// Graph point `p` is at `p * scale + shift` from `origin`.
  public var scale: Float
  public var shift: SIMD2<Float>

  /// The minimap of a view of `viewSize` showing `viewport`, over graph rect `content` (nil when
  /// the graph is empty). Nil when the view is too small to hold it.
  public init?(content: (min: SIMD2<Float>, max: SIMD2<Float>)?, viewport: NodeGraphViewport, viewSize: SIMD2<Float>) {
    let size = Self.size
    guard viewSize.x >= size.x + Self.margin * 2, viewSize.y >= size.y + Self.margin * 2 else { return nil }
    let low = viewport.toGraph(.zero)
    let high = viewport.toGraph(viewSize)
    var worldLow = simd_min(low, content?.min ?? low) - Self.padding
    var worldHigh = simd_max(high, content?.max ?? high) + Self.padding
    worldHigh = simd_max(worldHigh, worldLow + 1)
    let extent = worldHigh - worldLow
    let scale = min(size.x / extent.x, size.y / extent.y)
    worldLow -= (size / scale - extent) * 0.5
    self.origin = viewSize - size - Self.margin
    self.scale = scale
    self.shift = -worldLow * scale
  }

  /// Whether view point `point` is on it.
  public func contains(_ point: SIMD2<Float>) -> Bool {
    let local = point - self.origin
    return local.x >= 0 && local.y >= 0 && local.x <= Self.size.x && local.y <= Self.size.y
  }

  /// Graph point to view point on the minimap.
  @inline(__always) public func toView(_ point: SIMD2<Float>) -> SIMD2<Float> { self.origin + point * self.scale + self.shift }
  /// View point on the minimap to graph point.
  @inline(__always) public func toGraph(_ point: SIMD2<Float>) -> SIMD2<Float> { (point - self.origin - self.shift) / self.scale }
}

extension NodeGraphViewport {
  /// The viewport at this zoom that shows graph point `point` at the middle of a view of `size`.
  public func centred(on point: SIMD2<Float>, in size: SIMD2<Float>) -> NodeGraphViewport {
    NodeGraphViewport(offset: size * 0.5 - point * self.zoom, zoom: self.zoom)
  }
}
