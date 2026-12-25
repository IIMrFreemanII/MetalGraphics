import Foundation
import simd

/// How a surface is to be laid in quads: how long their edges are, and what their rows follow.
/// Data like the rest of a recipe. The work is done once, by `Geometry.laid()`, where the recipe's result is read.
public struct QuadLayout: Codable, Equatable, Sendable {
  /// A line that rows run along: an outline, the rim of an opening, a crease. It need only lie near the surface.
  public struct Curve: Codable, Equatable, Sendable {
    public var points: [SIMD3<Float>]
    /// A closed curve starts again at its first point, which is not repeated.
    public var closed: Bool
    /// 1 for an edge that everything should follow, 0.4 for a crease that may give way to one.
    public var strength: Float
    /// The curve falls onto the surface this way, from outside, as a drawing seen along it would. Without it, every
    /// point goes to the nearest place.
    public var falling: SIMD3<Float>?
    public init(_ points: [SIMD3<Float>], closed: Bool = false, strength: Float = 1, falling: SIMD3<Float>? = nil) {
      self.points = points
      self.closed = closed
      self.strength = strength
      self.falling = falling
    }
  }
  /// A part whose rows run round an axis: a socket, a knob, a limb. The axis points out of the body: what faces the
  /// other way is left alone.
  public struct Rings: Codable, Equatable, Sendable {
    public var center, axis: SIMD3<Float>
    /// How far from the axis, and how far along it from the center, the part reaches.
    public var radius, along: ClosedRange<Float>
    public var strength: Float
    public init(
      center: SIMD3<Float>, axis: SIMD3<Float>, radius: ClosedRange<Float>, along: ClosedRange<Float>, strength: Float = 1
    ) {
      self.center = center
      self.axis = axis
      self.radius = radius
      self.along = along
      self.strength = strength
    }
  }
  public var edge: Float
  public var curves: [Curve]
  public var rings: [Rings]
  public init(edge: Float, along curves: [Curve] = [], around rings: [Rings] = []) {
    self.edge = edge
    self.curves = curves
    self.rings = rings
  }
}

extension Geometry {
  /// Asks for this surface in quads whose rows follow its form: a new mesh over the same shape. The surface has to be
  /// closed. Groups, channels and what is set on its points stay with the old mesh, so set them after.
  public func inQuads(edge: Float, along curves: [QuadLayout.Curve] = [], around rings: [QuadLayout.Rings] = []) -> Geometry {
    var next = self
    next.quads = QuadLayout(edge: edge, along: curves, around: rings)
    return next
  }
}
