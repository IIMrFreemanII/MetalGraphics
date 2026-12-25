import Foundation
// This file is also compiled by itself, for recipes written as text. They have no copies with turns of their own.
#if canImport(MetalGraphicsGeometry)
import MetalGraphicsGeometry
#endif
import simd

/// Data produced by a Swift generator. It contains no executable closures.
/// This file also compiles standalone with the live editor's Swift source.
public struct Dimension: Codable, Equatable, Sendable, ExpressibleByFloatLiteral,
  ExpressibleByIntegerLiteral
{
  public let value: Double
  public let name: String?
  public let minimum: Double
  public let maximum: Double

  public init(_ value: Double) {
    self.value = value
    name = nil
    minimum = value
    maximum = value
  }
  public init(floatLiteral value: Double) { self.init(value) }
  public init(integerLiteral value: Int) { self.init(Double(value)) }

  public init(_ name: String, _ value: Double, in range: ClosedRange<Double>) {
    self.name = name
    self.value = value
    minimum = range.lowerBound
    maximum = range.upperBound
  }
}

public enum Profile: Codable, Equatable, Sendable {
  case rectangle(width: Dimension, depth: Dimension, corner: Dimension = 0)
  case circle(radius: Dimension)
}

public enum BooleanOperation: String, Codable, Sendable {
  case union, subtract, intersect
}

/// Extrude a convex profile along Y, centered at the given position.
/// Bevel trims both rims. The boolean combines this solid with the result so far.
/// `rounded` is how many segments draw a quarter turn: corners and circles are then shaded as the
/// curves they stand for, and the bevel is a rounded edge instead of a slanted cut. Without it,
/// a quarter turn has 8 flat faces.
/// `fillet` is the radius that rounds the edge between this solid and the ones before it: it fills
/// the corner around an added solid, and rounds off the rim of a cut. It needs `rounded` on this
/// solid and those before it. Solids it joins should overlap, and other cuts should stay clear of it.
/// A cut's rim may run over edges sharper than the fillet, each side rounded as if it went on past the
/// edge. A wall or a plate thinner than the fillet gets lower where the rounding reaches its far side.
/// Solids may have a bevel and square corners: their rounded edges then meet in creases.
public struct Extrude: Codable, Equatable, Sendable {
  public let profile: Profile
  public let height, bevel: Dimension
  public let center: SIMD3<Double>
  public let operation: BooleanOperation
  public let rounded: Int?
  public let fillet: Dimension?

  public init(
    _ profile: Profile, height: Dimension, bevel: Dimension = 0, rounded: Int? = nil,
    fillet: Dimension? = nil, at center: SIMD3<Double> = .zero, operation: BooleanOperation = .union
  ) {
    self.profile = profile
    self.height = height
    self.bevel = bevel
    self.center = center
    self.operation = operation
    self.rounded = rounded
    self.fillet = fillet
  }
}

@resultBuilder public enum GeometryBuilder {
  public static func buildExpression(_ solid: Extrude) -> [Extrude] { [solid] }
  public static func buildBlock(_ parts: [Extrude]...) -> [Extrude] { parts.flatMap { $0 } }
  public static func buildArray(_ parts: [[Extrude]]) -> [Extrude] { parts.flatMap { $0 } }
  public static func buildOptional(_ part: [Extrude]?) -> [Extrude] { part ?? [] }
  public static func buildEither(first part: [Extrude]) -> [Extrude] { part }
  public static func buildEither(second part: [Extrude]) -> [Extrude] { part }
}

public struct Geometry: Codable, Equatable, Sendable {
  public var recipe: ModelRecipe?
  public var deformation: Deformation?
  public var modelData: SurfaceData?
  /// How the surface is still to be laid in quads (`inQuads`); nil once `laid()` has.
  public var quads: QuadLayout?
  public let steps: [Extrude]
  public let surface: PolygonSurface?
  public let copies: PointCloud?
  public init(copyTo: PointCloud? = nil, @GeometryBuilder _ build: () -> [Extrude]) {
    steps = build()
    surface = nil
    copies = copyTo
  }
  public init(surface: PolygonSurface, copyTo: PointCloud? = nil) {
    self.surface = surface
    copies = copyTo
    steps = []
  }

}

public enum GeometryInputError: String, LocalizedError {
  case points = "Expected 1–4,000,000 finite points or a positive grid."
  case topology = "Check polygon indices, winding and non-manifold edges."
  case curve = "Expected a finite, nonzero polyline and at least two samples."
  case unlaid = "This geometry's quads are not laid yet: call laid() on it first."
  public var errorDescription: String? { rawValue }
}

/// Copy to Points uses translations in the prototype's local space. A grid stays compact when saved.
public enum PointCloud: Codable, Equatable, Sendable {
  case grid(columns: Int, rows: Int, spacing: Float)
  case points([SIMD3<Float>])
  #if canImport(MetalGraphicsGeometry)
  /// Each with a turn and a size of its own.
  case placed(CopyPlaces)
  #endif

  public var count: Int {
    switch self {
    case .points(let points): return points.count
    #if canImport(MetalGraphicsGeometry)
    case .placed(let places): return places.count
    #endif
    case .grid(let columns, let rows, _):
      guard columns > 0, rows > 0, columns <= 4_000_000 / rows else { return 0 }
      return columns * rows
    }
  }
  public func validate() throws {
    guard (1...4_000_000).contains(count) else { throw GeometryInputError.points }
    switch self {
    case .grid(_, _, let spacing):
      guard spacing > 0, spacing <= 10000 else { throw GeometryInputError.points }
    case .points(let points):
      guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else {
        throw GeometryInputError.points
      }
    #if canImport(MetalGraphicsGeometry)
    case .placed(let places):
      guard places.isFinite else { throw GeometryInputError.points }
    #endif
    }
  }
  public subscript(index: Int) -> SIMD3<Float> {
    switch self {
    case .points(let points): return points[index]
    #if canImport(MetalGraphicsGeometry)
    case .placed(let places): return places.positions[index]
    #endif
    case .grid(let columns, let rows, let spacing):
      let x = Float(index % columns) - Float(columns - 1) * 0.5
      let z = Float(index / columns) - Float(rows - 1) * 0.5
      return [x * spacing, 0, z * spacing]
    }
  }
  /// Where a copy stands: its turn and size too, when it has its own.
  public func matrix(_ index: Int) -> simd_float4x4 {
    #if canImport(MetalGraphicsGeometry)
    if case .placed(let places) = self { return places.matrix(index) }
    #endif
    var matrix = matrix_identity_float4x4
    matrix.columns.3 = SIMD4(self[index], 1)
    return matrix
  }
  public func mapPoints(_ body: (Int, SIMD3<Float>) throws -> SIMD3<Float>) throws -> Self {
    try validate()
    let result = PointCloud.points(try (0..<count).map { try body($0, self[$0]) })
    try result.validate()
    return result
  }

  /// Arc-length resampling includes both endpoints.
  public static func polyline(_ knots: [SIMD3<Float>], samples: Int) throws -> Self {
    guard (2...4_000_000).contains(samples), knots.count >= 2 else {
      throw GeometryInputError.curve
    }
    var lengths: [Float] = [0]
    for (a, b) in zip(knots, knots.dropFirst()) { lengths.append(lengths.last! + distance(a, b)) }
    guard let total = lengths.last, total > 0, total.isFinite else {
      throw GeometryInputError.curve
    }
    var j = 1
    return .points(
      (0..<samples).map { i in
        let d = Float(i) / Float(samples - 1) * total
        while j < knots.count - 1 && lengths[j] <= d { j += 1 }
        let span = lengths[j] - lengths[j - 1]
        if span == 0 { return knots[j] }
        return knots[j - 1] + (knots[j] - knots[j - 1]) * ((d - lengths[j - 1]) / span)
      })
  }
}

public struct PolygonSurface: Codable, Equatable, Sendable {
  public var points: [SIMD3<Float>]
  public var primitives: [[Int]]
  public init(points: [SIMD3<Float>], primitives: [[Int]]) {
    self.points = points
    self.primitives = primitives
  }
  public mutating func editPoints(_ body: (Int, inout SIMD3<Float>) throws -> Void) rethrows {
    for i in points.indices { try body(i, &points[i]) }
  }
  public mutating func editPrimitives(_ body: (Int, inout [Int]) throws -> Void) rethrows {
    for i in primitives.indices { try body(i, &primitives[i]) }
  }
  public struct HalfEdge: Sendable {
    public let origin, next, primitive: Int
    public fileprivate(set) var twin: Int?
  }
  public func halfEdges() throws -> [HalfEdge] {
    try PointCloud.points(points).validate()
    guard !primitives.isEmpty else { throw GeometryInputError.topology }
    var edges = [HalfEdge]()
    var directed = [SIMD2<Int>: Int]()
    for (f, face) in primitives.enumerated() {
      guard (3...2048).contains(face.count), Set(face).count == face.count,
        face.allSatisfy(points.indices.contains)
      else { throw GeometryInputError.topology }
      let start = edges.count
      for (i, a) in face.enumerated() {
        let j = (i + 1) % face.count
        let b = face[j]
        guard directed[[a, b]] == nil else { throw GeometryInputError.topology }
        let twin = directed[[b, a]]
        if let twin { edges[twin].twin = edges.count }
        directed[[a, b]] = edges.count
        edges.append(HalfEdge(origin: a, next: start + j, primitive: f, twin: twin))
      }
    }
    return edges
  }
}
