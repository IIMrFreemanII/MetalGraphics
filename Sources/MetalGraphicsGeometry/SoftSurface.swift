import simd

/// The surface of a thing whose points go their own ways: these points, the triangles between them, and what is drawn of it, each vertex of which goes with one of them.
public struct SoftSurface: Sendable {
  public private(set) var points: [SIMD3<Float>], triangles: [SIMD3<UInt32>]
  public private(set) var drawn: DrawnMesh
  /// The point of each vertex that is drawn.
  public let of: [Int32]

  /// As operations give it.
  public init(_ mesh: PolyMesh) {
    (drawn, of) = mesh.drawnFrom()
    points = mesh.positions
    triangles = Self.between(drawn.indices, of)
  }
  /// As it was drawn: vertices at the very same place are one point.
  public init(_ drawn: DrawnMesh) {
    var seen = [SIMD3<Float>: Int32](minimumCapacity: drawn.positions.count), points = [SIMD3<Float>]()
    self.drawn = drawn
    of = drawn.positions.map { p in
      if let old = seen[p] { return old }
      seen[p] = Int32(points.count)
      points.append(p)
      return Int32(points.count - 1)
    }
    self.points = points
    triangles = Self.between(drawn.indices, of)
  }

  /// Those that have three points.
  private static func between(_ indices: [UInt32], _ of: [Int32]) -> [SIMD3<UInt32>] {
    var triangles = [SIMD3<UInt32>]()
    triangles.reserveCapacity(indices.count / 3)
    for t in 0..<indices.count / 3 {
      let a = of[Int(indices[3 * t])], b = of[Int(indices[3 * t + 1])], c = of[Int(indices[3 * t + 2])]
      if a != b, b != c, c != a { triangles.append([UInt32(a), UInt32(b), UInt32(c)]) }
    }
    return triangles
  }

  /// Makes it so many times as large along its axes, which none of these numbers turns round.
  public mutating func stretch(_ by: SIMD3<Float>) {
    for i in points.indices { points[i] *= by }
    for i in drawn.positions.indices {
      drawn.positions[i] *= by
      drawn.normals[i] = normalize(drawn.normals[i] / by)
    }
  }
  /// How large all its triangles are together.
  public var area: Float { triangles.reduce(0) { $0 + length(cross(points[Int($1.y)] - points[Int($1.x)], points[Int($1.z)] - points[Int($1.x)])) / 2 } }
  /// The numbers of all points that a triangle has.
  public var used: [Int] {
    var isUsed = [Bool](repeating: false, count: points.count)
    for t in triangles { for i in [t.x, t.y, t.z] { isUsed[Int(i)] = true } }
    return isUsed.indices.filter { isUsed[$0] }
  }
}
