import Foundation
import simd

/// A portable, inert declaration of a rig. The order of statements is independent
/// of the order in which joints and sockets are evaluated.
public struct Assembly: Codable, Equatable, Sendable {
  public let name: String
  public let nodes: [AssemblyNode]
  /// The order to list the parts' outermost groups in, "Head" before "Left arm". Others follow, in the
  /// order of their first part.
  public let groups: [String]?
  public init(_ name: String, groups: [String]? = nil, @AssemblyBuilder _ build: () -> [AssemblyNode]) {
    self.name = name
    self.groups = groups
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
  case material(PartMaterial)
  case machine(Machine)
}
@resultBuilder public enum AssemblyBuilder {
  public static func buildExpression(_ value: RigControl) -> [AssemblyNode] { [.control(value)] }
  public static func buildExpression(_ value: Joint) -> [AssemblyNode] { [.joint(value)] }
  public static func buildExpression(_ value: Socket) -> [AssemblyNode] { [.socket(value)] }
  public static func buildExpression(_ value: Prototype) -> [AssemblyNode] { [.prototype(value)] }
  public static func buildExpression(_ value: Part) -> [AssemblyNode] { [.part(value)] }
  public static func buildExpression(_ value: RigOperator) -> [AssemblyNode] { [.operation(value)] }
  public static func buildExpression(_ value: PartMaterial) -> [AssemblyNode] { [.material(value)] }
  public static func buildExpression(_ value: Machine) -> [AssemblyNode] { [.machine(value)] }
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
  /// The control's motion over the timeline, in time order. Nil holds `value`.
  public let keys: [RigKey]?
  /// What else keeps it from its lowest values. Nil leaves only `min`.
  public let lowest: LinkedLimit?
  /// It is on, at 1, or off, at 0, and shown as a switch.
  public let switches: Bool?
  /// It is a button that stays on this long, in seconds of the machine's own time, and then goes off by itself.
  public let press: Float?
  /// It counts, such as gears: only whole numbers mean something.
  public let whole: Bool?
  public init(_ id: String, on: Bool) {
    self.id = id
    value = on ? 1 : 0
    min = 0
    max = 1
    keys = nil
    lowest = nil
    switches = true
    press = nil
    whole = nil
  }
  /// A button, such as one that a foot steps on: `RigControl("Shift Up", press: 0.12)`.
  public init(_ id: String, press seconds: Float) {
    self.id = id
    value = 0
    min = 0
    max = 1
    keys = nil
    lowest = nil
    switches = true
    press = seconds
    whole = nil
  }
  public init(
    _ id: String, _ value: Float, in bounds: ClosedRange<Float>, keys: [RigKey]? = nil,
    lowest: LinkedLimit? = nil, whole: Bool = false
  ) {
    self.id = id
    self.value = value
    min = bounds.lowerBound
    max = bounds.upperBound
    self.keys = keys
    self.lowest = lowest
    switches = nil
    press = nil
    self.whole = whole ? true : nil
  }
}
/// The least value a control has while another one has a value: an arm that swings further in the
/// higher it is raised. Straight between the points, level before the first and after the last. The
/// control keeps the value it was given; its joints stop at the limit.
public struct LinkedLimit: Codable, Equatable, Sendable {
  public let control: String
  /// The other control's value, and the least value there, by the former.
  public let points: [SIMD2<Float>]
  public init(_ control: String, _ points: [SIMD2<Float>]) {
    self.control = control
    self.points = points
  }
  public func value(_ other: Float) -> Float { line(other).value }
  /// The limit, and how much it moves with the other control there.
  func line(_ other: Float) -> (value: Float, slope: Float) {
    guard let first = points.first, let last = points.last else { return (-.infinity, 0) }
    if other <= first.x { return (first.y, 0) }
    if other >= last.x { return (last.y, 0) }
    let i = points.firstIndex { $0.x > other }!
    let (a, b) = (points[i - 1], points[i])
    let slope = (b.y - a.y) / (b.x - a.x)
    return (a.y + slope * (other - a.x), slope)
  }
}
/// A control's value at a time in seconds.
public struct RigKey: Codable, Equatable, Sendable {
  public let time, value: Float
  public init(_ time: Float, _ value: Float) {
    self.time = time
    self.value = value
  }
}
/// Linear mapping, optional periodic modulation and optional steady motion. Degrees on a hinge,
/// metres on a slide.
public struct Drive: Codable, Equatable, Sendable {
  public let control: String
  public let gain, offset, amplitude, cycles, phase: Float
  /// Added every second. A hinge whose limits span a full turn then turns without stopping at them.
  public let rate: Float?
  public init(
    _ control: String, gain: Float = 1, offset: Float = 0, amplitude: Float = 0, cycles: Float = 0,
    phase: Float = 0, rate: Float? = nil
  ) {
    self.control = control
    self.gain = gain
    self.offset = offset
    self.amplitude = amplitude
    self.cycles = cycles
    self.phase = phase
    self.rate = rate
  }
  /// What the drive asks of its joint, before the joint's limits.
  public func value(_ control: Float, at seconds: Float) -> Float {
    let wave = control * gain + offset + amplitude * sin(2 * Float.pi * (cycles * seconds + phase))
    return rate.map { wave + $0 * seconds } ?? wave
  }
}
/// The line in a mesh's own space that a shape's points turn about.
public struct ShapeTurn: Codable, Equatable, Sendable {
  public let center, axis: SIMD3<Float>
  public init(_ center: SIMD3<Float>, axis: SIMD3<Float>) {
    self.center = center
    self.axis = axis
  }
}
/// One half of a mesh, on the side that `way` points to from the plane through its origin. Across `blend` metres to
/// either side of the plane it passes into the other half, and the two halves always come to a whole.
public struct ShapeSide: Codable, Equatable, Sendable {
  public let way: SIMD3<Float>
  public let blend: Float
  public init(_ way: SIMD3<Float>, blend: Float = 0) {
    self.way = way
    self.blend = blend
  }
  public func share(_ p: SIMD3<Float>) -> Float {
    let d = simd_dot(p, simd_normalize(way))
    guard blend > 0 else { return d > 0 ? 1 : d < 0 ? 0 : 0.5 }
    let t = min(1, max(0, 0.5 + 0.5 * d / blend))
    return t * t * (3 - 2 * t)
  }
}
/// A joint turns about its axis in degrees, or slides along it in metres.
public struct Joint: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case hinge, slide }
  public let id: String
  /// Nil is a hinge.
  public let kind: Kind?
  public let parent: String?
  public let position, rotation, axis: SIMD3<Float>
  public let lower, upper: Float
  public let drive: Drive?
  public init(
    _ id: String, parent: String? = nil, at position: SIMD3<Float> = .zero,
    rotation: SIMD3<Float> = .zero,
    axis: SIMD3<Float> = [1, 0, 0], limits: ClosedRange<Float> = -180...180, drive: Drive? = nil,
    kind: Kind? = nil
  ) {
    self.id = id
    self.kind = kind
    self.parent = parent
    self.position = position
    self.rotation = rotation
    self.axis = axis
    self.lower = limits.lowerBound
    self.upper = limits.upperBound
    self.drive = drive
  }
  public var slides: Bool { kind == .slide }
  /// The drive's value within the joint's limits.
  public func limited(_ value: Float) -> Float {
    if !slides, drive?.rate != nil, upper - lower >= 360 { return value }
    return Swift.min(upper, Swift.max(lower, value))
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
  /// Glass: how much light passes through, 0...1, and its index of refraction.
  public let transmission, ior: Float?
  /// The `PartMaterial` this part is made of. It replaces the colour and finish above.
  public let material: String?
  /// Where in the object it belongs, from the outside in, as "Left arm/Forearm": what a list of the
  /// object's parts is sorted by. It changes nothing in the scene.
  public let group: String?
  /// The control that shows it, above a half, or hides it. A part that is only there `when` a control is on is
  /// another view of the others, as a housing cut open is: it has no mass.
  public let when, unless: String?
  public init(
    _ id: String, _ shape: Shape, on parent: String, name: String? = nil,
    at position: SIMD3<Float> = .zero,
    rotation: SIMD3<Float> = .zero, size: SIMD3<Float> = .one,
    color: SIMD3<Float> = [0.72, 0.75, 0.78], roughness: Float? = nil, metallic: Float? = nil,
    emission: SIMD3<Float>? = nil, strength: Float? = nil, transmission: Float? = nil,
    ior: Float? = nil, material: String? = nil, group: String? = nil, when: String? = nil, unless: String? = nil
  ) {
    self.id = id
    self.name = name ?? id
    self.group = group
    self.when = when
    self.unless = unless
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
    self.transmission = transmission
    self.ior = ior
    self.material = material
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
  /// Turn a joint, after the pose, so that `axis` (in the joint's own space) points at another
  /// joint or socket. Parts of this joint named in `stretch` lengthen and shorten along the axis
  /// with the distance, as a spring between the two does. A skin named there, whose chain starts at
  /// this joint, is turned and stretched until the end of its chain lies on the target.
  case aim(joint: String, at: String, axis: SIMD3<Float>, stretch: [String] = [])
  /// Moves the points of one part as far as controls say. `shape` names data of its surface's points
  /// (`SurfaceModel.set`): vectors, how far each point goes at 1, or, with `about`, numbers, how much of a turn of so many
  /// degrees each one takes. The amount is the sum of the drives in `by`, times every drive in `times`, kept `within` its
  /// limits. A part's shapes work in the recipe's order, each from where the ones before it left the points.
  case shape(
    _ shape: String, of: String, by: [Drive], times: [Drive] = [], within: ClosedRange<Float>? = nil,
    about: ShapeTurn? = nil, side: ShapeSide? = nil)
  /// Sets a number of a part's material as far as controls say: a wrinkle that comes with a frown, a blush, a lamp that warms
  /// up. `name` is that of a `driven` node of the material's graph; a material without one stays as it is. The amount is the
  /// sum of the drives in `by`, times every drive in `times`, kept `within` its limits.
  case look(_ name: String, of: String, by: [Drive], times: [Drive] = [], within: ClosedRange<Float>? = nil)
  /// A cloth grid or a group of independent guide strands with interpolated ribbons.
  case drape(
    id: String, on: String, offset: SIMD3<Float>, width: Float, length: Float,
    columns: Int, rows: Int, wind: String, color: SIMD3<Float>, groom: Bool = false)
}
