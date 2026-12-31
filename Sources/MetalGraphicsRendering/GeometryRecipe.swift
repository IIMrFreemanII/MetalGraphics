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
  /// What is still done to a shape, step by step (`operations`): then the rest of the geometry is empty.
  public internal(set) var operated: OperatedGeometry?
  public let steps: [Extrude]
  public let surface: PolygonSurface?
  public internal(set) var copies: PointCloud?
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

/// The operations that a recipe can call. The words are those of `OperationKind` and of the app's lists; its definition says what each has to set.
/// Not here: **Scatter** and **Copy**, which stand objects of a scene on a surface.
public enum MeshOperation: String, Codable, Sendable, CaseIterable {
  case cube, sphere, cylinder, torus, grid, curve
  case subdivide, smooth, normals, flip
  case extrude, inset, bridge, loopCut, slide, fill, weld, dissolve, delete
  case bevel
  case transform, twist, bend, taper, lattice, noise
  case mirror, array
  case union, subtract, intersect, blend, merge, clip
  case sweep, revolve, loft
  case reduce, remesh, shell, quads, triangles
  case fracture
  case unwrap, project
  case expression, measure, transfer
}

/// The value of a setting: a number, several, a word, true or false. Numbers may be sliders of the whole geometry.
public enum MeshValue: Codable, Equatable, Sendable, ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral,
  ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral
{
  case number(Dimension), list([Dimension]), text(String), flag(Bool)
  public init(floatLiteral value: Double) { self = .number(Dimension(value)) }
  public init(integerLiteral value: Int) { self = .number(Dimension(Double(value))) }
  public init(stringLiteral value: String) { self = .text(value) }
  public init(booleanLiteral value: Bool) { self = .flag(value) }
  public init(arrayLiteral numbers: Dimension...) { self = .list(numbers) }

  public static func number(_ value: Double) -> Self { .number(Dimension(value)) }
  /// A number that is turned from outside. Unlike a size it may go below 0. The same name again is the same slider.
  public static func slider(_ name: String, _ value: Double, in range: ClosedRange<Double>) -> Self { .number(Dimension(name, value, in: range)) }
  public static func vector(_ v: SIMD3<Float>) -> Self { .list([v.x, v.y, v.z].map { Dimension(Double($0)) }) }
  /// The points of a curve, one after the other.
  public static func places(_ points: [SIMD3<Float>]) -> Self { .list(points.flatMap { [$0.x, $0.y, $0.z].map { Dimension(Double($0)) } }) }
}

/// What a step works on, instead of on everything.
public enum MeshPick: Codable, Equatable, Sendable, ExpressibleByDictionaryLiteral {
  /// The settings of a **Group**: `["rule": "facing", "direction": [0, 1, 0]]`.
  case rule([String: MeshValue])
  /// What a step before this one has made: new faces, the edges of a cut, the inside of what is broken. The last that makes any.
  case made
  public init(dictionaryLiteral rule: (String, MeshValue)...) { self = .rule(Dictionary(rule) { $1 }) }
}

/// One operation of a recipe, with what differs from its defaults.
public struct MeshStep: Codable, Equatable, Sendable {
  public let operation: MeshOperation
  public let settings: [String: MeshValue]
  public let only: MeshPick?
  /// A line that gives each point 0 to 1: how much of the step it takes, such as `smoothstep(0, 1, position.y)`.
  public let mask: String?
  /// The other shape of a step that needs one: none or one.
  public let with: [Geometry]

  public init(
    _ operation: MeshOperation, _ settings: [String: MeshValue] = [:], with other: Geometry? = nil, only: MeshPick? = nil, mask: String? = nil
  ) {
    self.operation = operation
    self.settings = settings
    self.only = only
    self.mask = mask
    with = other.map { [$0] } ?? []
  }
}

@resultBuilder public enum MeshStepBuilder {
  public static func buildExpression(_ step: MeshStep) -> [MeshStep] { [step] }
  public static func buildBlock(_ parts: [MeshStep]...) -> [MeshStep] { parts.flatMap { $0 } }
  public static func buildArray(_ parts: [[MeshStep]]) -> [MeshStep] { parts.flatMap { $0 } }
  public static func buildOptional(_ part: [MeshStep]?) -> [MeshStep] { part ?? [] }
  public static func buildEither(first part: [MeshStep]) -> [MeshStep] { part }
  public static func buildEither(second part: [MeshStep]) -> [MeshStep] { part }
}

/// A shape and what is done to it. Data like the rest of a recipe: whoever reads the recipe does the work.
public struct OperatedGeometry: Codable, Equatable, Sendable {
  /// What the steps start from; none when the first of them makes a shape itself.
  public internal(set) var base: [Geometry]
  public internal(set) var steps: [MeshStep]
}

extension Geometry {
  /// One of the simple shapes to start from: a cube, sphere, cylinder, torus or grid, or a curve for `sweep`, `revolve` and `loft`.
  public init(_ shape: MeshOperation, _ settings: [String: MeshValue] = [:]) {
    self.init(surface: PolygonSurface(points: [], primitives: []))
    operated = OperatedGeometry(base: [], steps: [MeshStep(shape, settings)])
  }

  /// Does one operation after another to this geometry: the same as a list of operations in the app, but a part of the recipe. Sliders of the
  /// geometry and of its steps go on working.
  public func operations(@MeshStepBuilder _ build: () throws -> [MeshStep]) rethrows -> Geometry {
    let steps = try build()
    var next = self
    if operated != nil, quads == nil, deformation == nil {
      next.operated!.steps += steps
      return next
    }
    next.copies = nil
    var whole = Geometry(surface: PolygonSurface(points: [], primitives: []), copyTo: copies)
    whole.operated = OperatedGeometry(base: [next], steps: steps)
    return whole
  }
}

public enum GeometryInputError: String, LocalizedError {
  case points = "Expected 1–4,000,000 finite points or a positive grid."
  case topology = "Check polygon indices, winding and non-manifold edges."
  case curve = "Expected a finite, nonzero polyline and at least two samples."
  case unlaid = "This geometry still has quads to lay or operations to do: call laid() on it first."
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
