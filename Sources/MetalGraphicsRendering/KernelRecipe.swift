import Foundation

public enum KernelBackend: String, Codable, CaseIterable, Sendable { case auto, cpu, metal }
public enum PointDomain {}
public enum CornerDomain {}
public enum EdgeDomain {}
public enum PrimitiveDomain {}
public enum InstanceDomain {}
public enum GeometryDomain {}

public struct AttributeKey<Domain, Value: Sendable>: Sendable {
  public let name: String
  public let fallback: Value?
  public init(_ name: String, default fallback: Value? = nil) {
    self.name = name
    self.fallback = fallback
  }
}
extension AttributeKey where Domain == PointDomain, Value == Float {
  public static var activation: Self { Self("point.activation") }
}
extension AttributeKey where Domain == PointDomain, Value == SIMD3<Float> {
  public static var restPosition: Self { Self("point.restPosition") }
  public static var restNormal: Self { Self("point.restNormal") }
  public static var position: Self { Self("point.position") }
}
extension AttributeKey where Domain == CornerDomain, Value == SIMD2<Float> {
  public static var uv: Self { Self("corner.uv") }
}
public struct KernelControls: Sendable {
  public var amount, time: Float
  public init(amount: Float, time: Float = 0) {
    self.amount = amount
    self.time = time
  }
}
public struct KernelPoint: Sendable {
  public let restPosition, restNormal: SIMD3<Float>
  public let activation: Float
  public var position: SIMD3<Float>
  public init(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ mask: Float) {
    restPosition = p
    position = p
    restNormal = n
    activation = mask
  }
  public subscript(_ key: MaskInput) -> Float { activation }
}
public enum MaskInput { case activation }
public enum PointOp: Codable, Equatable, Sendable {
  case restPosition, restNormal, activation, amount, time
  case constant(Float)
  case add, subtract, multiply, sine, cosine, greater, choose
  case attribute(String)
}
public struct Field<T> {
  fileprivate let ops: [PointOp]
  public static func + (l: Self, r: Self) -> Self { Self(ops: l.ops + r.ops + [.add]) }
  public static func - (l: Self, r: Self) -> Self { Self(ops: l.ops + r.ops + [.subtract]) }
  public static func * (l: Self, r: Field<Float>) -> Self { Self(ops: l.ops + r.ops + [.multiply]) }
  public static func * (l: Self, r: Float) -> Self { Self(ops: l.ops + [.constant(r), .multiply]) }
}
public func wave(_ value: Float) -> Float { sin(value) }
public func wave(_ value: Field<Float>) -> Field<Float> { Field(ops: value.ops + [.sine]) }
public func cosine(_ value: Float) -> Float { cos(value) }
public func cosine(_ value: Field<Float>) -> Field<Float> { Field(ops: value.ops + [.cosine]) }
public func choose<T>(_ condition: Bool, _ yes: T, _ no: T) -> T { condition ? yes : no }
public func choose<T>(_ condition: Field<Bool>, _ yes: Field<T>, _ no: Field<T>) -> Field<T> {
  Field(ops: condition.ops + yes.ops + no.ops + [.choose])
}
extension Field where T == Float {
  public static func > (lhs: Self, rhs: Self) -> Field<Bool> {
    Field<Bool>(ops: lhs.ops + rhs.ops + [.greater])
  }
  public static func > (lhs: Self, rhs: Float) -> Field<Bool> {
    Field<Bool>(ops: lhs.ops + [.constant(rhs), .greater])
  }
  public static func + (lhs: Self, rhs: Float) -> Self {
    Self(ops: lhs.ops + [.constant(rhs), .add])
  }
  public static func - (lhs: Self, rhs: Float) -> Self {
    Self(ops: lhs.ops + [.constant(rhs), .subtract])
  }
}
public struct PointFields {
  public func attribute(_ key: AttributeKey<PointDomain, Float>) -> Field<Float> {
    if key.name == AttributeKey<PointDomain, Float>.activation.name { return activation }
    return Field(ops: [.attribute(key.name)])
  }
  public let restPosition = Field<SIMD3<Float>>(ops: [.restPosition])
  public let restNormal = Field<SIMD3<Float>>(ops: [.restNormal])
  public let activation = Field<Float>(ops: [.activation])
  public var position = Field<SIMD3<Float>>(ops: [.restPosition])
  public subscript(_ key: MaskInput) -> Field<Float> { activation }
}
public struct ControlFields {
  public let amount = Field<Float>(ops: [.amount])
  public let time = Field<Float>(ops: [.time])
}
public struct PointProgram: Codable, Equatable, Sendable {
  public let version: Int
  public let ops: [PointOp]
  /// Compose before dispatch. Reading position uses the previous stage's expression.
  /// Reading restPosition explicitly starts over from the original input.
  public func then(_ build: (inout PointFields, ControlFields) -> Void) -> Self {
    let previous = ops
    return Self { p, u in
      p.position = Field(ops: previous)
      build(&p, u)
    }
  }
  public init(_ build: (inout PointFields, ControlFields) -> Void) {
    version = 1
    var point = PointFields()
    build(&point, ControlFields())
    ops = point.position.ops
  }
}
public struct Deformation: Codable, Equatable, Sendable {
  public var backend: KernelBackend
  public let amount: Dimension
  public let mask: [Float]?
  public let program: PointProgram
}
extension Geometry {
  public func deform(
    amount: Dimension, mask: [Float]? = nil, backend: KernelBackend = .auto, program: PointProgram
  ) -> Geometry {
    var result = self
    result.deformation = Deformation(backend: backend, amount: amount, mask: mask, program: program)
    return result
  }
  public func deform(
    amount: Dimension, mask: [Float]? = nil, backend: KernelBackend = .auto,
    _ build: (inout PointFields, ControlFields) -> Void
  ) -> Geometry {
    deform(amount: amount, mask: mask, backend: backend, program: PointProgram(build))
  }
}

/// Connected section rings with independent radii on X and Z. Cap with outward winding.
extension PolygonSurface {
  public static func loft(_ rings: [SIMD3<Float>], sides: Int = 32) throws -> Self {
    guard (3...512).contains(sides), rings.count >= 2, rings.count <= 250000 / sides else {
      throw GeometryInputError.topology
    }
    var points = [SIMD3<Float>]()
    var triangles = [[Int]]()
    for (i, ring) in rings.enumerated() {
      guard ring.x > 0, ring.z > 0, ring.y.isFinite, i == 0 || ring.y > rings[i - 1].y else {
        throw GeometryInputError.topology
      }
      for j in 0..<sides {
        let angle = 2 * Float.pi * Float(j) / Float(sides)
        points.append([cos(angle) * ring.x, ring.y, sin(angle) * ring.z])
        if i > 0 {
          let a = (i - 1) * sides + j
          let b = (i - 1) * sides + (j + 1) % sides
          triangles.append([a, a + sides, b])
          triangles.append([b, a + sides, b + sides])
        }
      }
    }
    let top = points.count - sides
    for j in 1..<(sides - 1) {
      triangles.append([0, j, j + 1])
      triangles.append([top, top + j + 1, top + j])
    }
    return Self(points: points, primitives: triangles)
  }
  public static func fluted(
    amount: Dimension, backend: KernelBackend = .auto, program: PointProgram
  ) throws -> Geometry {
    var rings = [SIMD3<Float>]()
    var mask = [Float]()
    for i in 0...128 {
      let t = Float(i) / 128
      let r: Float = 0.65 + 0.25 * sin(2 * Float.pi * t) + 0.08 * cos(3 * Float.pi * t)
      rings.append([r, 2.5 * t - 1.25, r])
      for j in 0..<160 {
        let s = cos(24 * Float.pi * Float(j) / 160 + 9 * t)
        mask.append(sin(Float.pi * t) * (0.5 + 0.5 * s))
      }
    }
    return Geometry(surface: try loft(rings, sides: 160)).deform(
      amount: amount, mask: mask, backend: backend, program: program)
  }
}
