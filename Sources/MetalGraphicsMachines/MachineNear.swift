import Foundation
import simd

/// The form of something that a vehicle's wheels may roll over and push with their sides, around its own middle. One is enough for all that have it.
public final class MachineForm: Sendable {
  let tree: MeshTree
  /// The normal on the other side of each edge of its triangles.
  let across: [(V3, V3, V3)]
  /// The smallest shape without dents around it. A ball has none, and neither has something flat, which can only stand.
  let hull: HullShape?
  /// How far it reaches from `center`, about which it turns as something loose, and which its triangles are seen from.
  let radius: Double, center: V3
  /// The box around it: its middle seen from `center`, and how far it reaches to each side.
  let middle, half: V3
  let isBall: Bool

  private init(_ hull: HullShape?, _ corners: [V3], _ indices: [UInt32], center: V3, radius: Double? = nil) throws {
    tree = try MeshTree(corners: corners, indices: indices)
    across = LooseSolver.neighbours(tree)
    (self.hull, self.center, isBall) = (hull, center, radius != nil)
    self.radius = radius ?? hull?.radius ?? corners.reduce(0) { max($0, simd_length($1)) }
    (middle, half) = ((tree.lower + tree.upper) / 2, (tree.upper - tree.lower) / 2)
  }
  /// Something without dents, with these corners.
  public convenience init(around points: [SIMD3<Double>]) throws {
    let hull = try HullShape(points, name: "Something near the wheels")
    try self.init(hull, hull.points, hull.triangles, center: hull.center)
  }
  public convenience init(ball radius: Double) throws {
    guard radius > 0, radius.isFinite else { throw MachineError("A ball needs a radius.") }
    let mesh = HullShape.ball(radius)
    try self.init(nil, mesh.corners, mesh.indices, center: .zero, radius: radius)
  }
  /// Something hollow, or anything that stands, by its triangles: three corners each, against the clock seen from outside. Where it is loose and meets anything but a tyre it has no dents.
  public convenience init(corners: [SIMD3<Double>], indices: [UInt32], isLoose: Bool = true) throws {
    let hull = isLoose ? try? HullShape(corners, name: "Something near the wheels") : nil, center = hull?.center ?? .zero
    try self.init(hull, corners.map { $0 - center }, indices, center: center)
  }
}

/// Something near a vehicle's wheels at a tick, as whoever leads the vehicle has it then (`MachineRun.press`): in the space that this is drawn in, and in the seconds of the time line.
public struct MachineNear: Equatable, Sendable {
  public var form: MachineForm
  public var place: SIMD3<Float>, turn: simd_quatf, speed, spin: SIMD3<Float>
  /// How much answers when it is pushed, in kg, and how hard that is to turn around the axes of its form. Without a mass it stands, or goes its way whatever pushes it.
  public var mass: Float, inertia: SIMD3<Float>
  /// Its friction. A tyre holds on it as on the road from 0.6 on.
  public var grip: Float
  public init(_ form: MachineForm, at place: SIMD3<Float>, turn: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), speed: SIMD3<Float> = .zero, spin: SIMD3<Float> = .zero, mass: Float, inertia: SIMD3<Float>,
              grip: Float = 0.6) {
    (self.form, self.place, self.turn, self.speed, self.spin, self.mass, self.inertia, self.grip) = (form, place, turn, speed, spin, mass, inertia, grip)
  }
  public static func == (a: Self, b: Self) -> Bool {
    a.form === b.form && a.place == b.place && a.turn == b.turn && a.speed == b.speed && a.spin == b.spin && a.mass == b.mass && a.inertia == b.inertia && a.grip == b.grip
  }
  /// Whether a push moves it.
  var isLoose: Bool { mass > 0 && inertia.min() > 0 && (form.isBall || form.hull != nil) }
}

/// What one of the things near its wheels gets on the way from a tick to the next, in N·s, and in N·m·s about its place: from the vehicle, and from the ground and the others near it.
public struct MachinePush: Equatable, Sendable {
  public internal(set) var push = SIMD3<Double>.zero, twist = SIMD3<Double>.zero, held = SIMD3<Double>.zero, bound = SIMD3<Double>.zero
  static func * (a: Self, scale: Double) -> Self { Self(push: a.push * scale, twist: a.twist * scale, held: a.held * scale, bound: a.bound * scale) }
}

/// Where one of a vehicle's wheels may touch something on the way from a tick to the next: within a disc around its middle, across its axle and `half` to both sides.
public struct MachineReach: Equatable, Sendable {
  public var place, axle: SIMD3<Double>, radius, half: Double
}
