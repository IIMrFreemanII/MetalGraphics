import Foundation
import simd

/// A portable, inert declaration of a rig. The order of statements is independent
/// of the order in which joints and sockets are evaluated.
public struct Assembly: Codable, Equatable, Sendable {
  public let name: String
  public let nodes: [AssemblyNode]
  public init(_ name: String, @AssemblyBuilder _ build: () -> [AssemblyNode]) {
    self.name = name
    nodes = build()
  }
}
public enum AssemblyNode: Codable, Equatable, Sendable {
  case control(RigControl)
  case joint(Joint)
  case socket(Socket)
  case prototype(Prototype)
  case part(Part)
  case operation(RigOperator)
}
@resultBuilder public enum AssemblyBuilder {
  public static func buildExpression(_ value: RigControl) -> [AssemblyNode] { [.control(value)] }
  public static func buildExpression(_ value: Joint) -> [AssemblyNode] { [.joint(value)] }
  public static func buildExpression(_ value: Socket) -> [AssemblyNode] { [.socket(value)] }
  public static func buildExpression(_ value: Prototype) -> [AssemblyNode] { [.prototype(value)] }
  public static func buildExpression(_ value: Part) -> [AssemblyNode] { [.part(value)] }
  public static func buildExpression(_ value: RigOperator) -> [AssemblyNode] { [.operation(value)] }
  public static func buildExpression(_ values: [AssemblyNode]) -> [AssemblyNode] { values }
  public static func buildBlock(_ nodes: [AssemblyNode]...) -> [AssemblyNode] {
    nodes.flatMap { $0 }
  }
  public static func buildArray(_ nodes: [[AssemblyNode]]) -> [AssemblyNode] {
    nodes.flatMap { $0 }
  }
  public static func buildOptional(_ nodes: [AssemblyNode]?) -> [AssemblyNode] { nodes ?? [] }
  public static func buildEither(first nodes: [AssemblyNode]) -> [AssemblyNode] { nodes }
  public static func buildEither(second nodes: [AssemblyNode]) -> [AssemblyNode] { nodes }
}
public struct RigControl: Codable, Equatable, Sendable {
  public let id: String
  public let value, min, max: Float
  public init(_ id: String, _ value: Float, in bounds: ClosedRange<Float>) {
    self.id = id
    self.value = value
    min = bounds.lowerBound
    max = bounds.upperBound
  }
}
/// Linear mapping and optional periodic modulation. Angles are in degrees.
public struct Drive: Codable, Equatable, Sendable {
  public let control: String
  public let gain, offset, amplitude, cycles, phase: Float
  public init(
    _ control: String, gain: Float = 1, offset: Float = 0, amplitude: Float = 0, cycles: Float = 0,
    phase: Float = 0
  ) {
    self.control = control
    self.gain = gain
    self.offset = offset
    self.amplitude = amplitude
    self.cycles = cycles
    self.phase = phase
  }
}
public struct Joint: Codable, Equatable, Sendable {
  public let id: String
  public let parent: String?
  public let position, rotation, axis: SIMD3<Float>
  public let lower, upper: Float
  public let drive: Drive?
  public init(
    _ id: String, parent: String? = nil, at position: SIMD3<Float> = .zero,
    rotation: SIMD3<Float> = .zero,
    axis: SIMD3<Float> = [1, 0, 0], limits: ClosedRange<Float> = -180...180, drive: Drive? = nil
  ) {
    self.id = id
    self.parent = parent
    self.position = position
    self.rotation = rotation
    self.axis = axis
    self.lower = limits.lowerBound
    self.upper = limits.upperBound
    self.drive = drive
  }
}
public struct Socket: Codable, Equatable, Sendable {
  public let id: String
  public let parent: String
  public let position, rotation: SIMD3<Float>
  public init(
    _ id: String, on parent: String, at position: SIMD3<Float> = .zero,
    rotation: SIMD3<Float> = .zero
  ) {
    self.id = id
    self.parent = parent
    self.position = position
    self.rotation = rotation
  }
}
public struct Prototype: Codable, Equatable, Sendable {
  public let id: String
  public let geometry: Geometry
  public init(_ id: String, _ geometry: Geometry) {
    self.id = id
    self.geometry = geometry
  }
}
public struct Part: Codable, Equatable, Sendable {
  public enum Shape: Codable, Equatable, Sendable {
    case box, sphere
    case mesh(String)
  }
  public let id, name, parent: String
  public let shape: Shape
  public let position, rotation, size, color: SIMD3<Float>
  /// Display sRGB colors. Omitted fields keep the original satin part finish
  /// and allow assemblies authored before per-part materials to decode.
  public let roughness, metallic: Float?
  public let emission: SIMD3<Float>?
  public let strength: Float?
  public init(
    _ id: String, _ shape: Shape, on parent: String, name: String? = nil,
    at position: SIMD3<Float> = .zero,
    rotation: SIMD3<Float> = .zero, size: SIMD3<Float> = .one,
    color: SIMD3<Float> = [0.72, 0.75, 0.78], roughness: Float? = nil, metallic: Float? = nil,
    emission: SIMD3<Float>? = nil, strength: Float? = nil
  ) {
    self.id = id
    self.name = name ?? id
    self.shape = shape
    self.parent = parent
    self.position = position
    self.rotation = rotation
    self.size = size
    self.color = color
    self.roughness = roughness
    self.metallic = metallic
    self.emission = emission
    self.strength = strength
  }
}

/// Distances are in assembly space. IK targets and forces can be animated or
/// edited by referencing the same named controls as joint drives.
public enum RigOperator: Codable, Equatable, Sendable {
  case reach(
    from: String, to: String, target: SIMD3<Float>, x: String? = nil, y: String? = nil,
    z: String? = nil, blend: String)
  case muscle(
    joint: String, flex: String, extend: String, load: String, origin: SIMD3<Float>,
    insertion: SIMD3<Float>, force: Float)
  /// Local collision radius on this joint. A connected pair also defines a tapered limb.
  case anatomy(
    joint: String, bone: Float, muscle: Float, fascia: Float, fat: Float, skin: Float,
    sliding: Float = 0.7)
  case collider(joint: String, radius: Float)
  case balance(hips: String, feet: [String], push: String, mass: Float)
  /// Bind a mesh in assembly rest space to a chain. Radius is the blend distance near the joint.
  case skin(part: String, joints: [String], radius: Float)
  /// A cloth grid or a group of independent guide strands with interpolated ribbons.
  case drape(
    id: String, on: String, offset: SIMD3<Float>, width: Float, length: Float,
    columns: Int, rows: Int, wind: String, color: SIMD3<Float>, groom: Bool = false)
}
