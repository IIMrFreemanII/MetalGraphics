import simd

/// An axis-aligned rect, window top left origin, y down, in points.
public struct ClipRect: Equatable, Sendable {
  public var min: float2
  public var max: float2

  public init(min: float2, max: float2) {
    self.min = min
    self.max = max
  }

  public init(position: float2, size: float2) {
    self.min = position
    self.max = position + size
  }

  public func contains(_ point: float2) -> Bool {
    point.x >= self.min.x && point.y >= self.min.y && point.x < self.max.x && point.y < self.max.y
  }

  /// Empty — `min` past `max` — when the two do not overlap.
  public func intersection(_ other: ClipRect) -> ClipRect {
    ClipRect(min: simd_max(self.min, other.min), max: simd_min(self.max, other.max))
  }

  public var isEmpty: Bool { self.max.x <= self.min.x || self.max.y <= self.min.y }
}
