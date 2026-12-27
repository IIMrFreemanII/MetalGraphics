import Foundation
import simd

/// What a vehicle finds around it besides what its model has: more ground, things that lie about, and a way to drive.
/// All places are in the vehicle's own frame, as it is drawn.
public struct MachineWorld: Equatable, Sendable {
  /// Added to the chassis's own ground.
  public var ground: [MachineGround]
  public var loose: [MachineLoose]
  /// What goes off among the loose things. The vehicle itself does not feel it.
  public var bursts: [MachineBurst]
  public var path: MachinePath?
  /// How high the level ground is, where that is not what the chassis says.
  public var level: Double?
  /// Whether `ground` is all there is once every wheel begins over it. Beyond its edges a vehicle then falls, until 20 m under the
  /// level ground. What the chassis itself raises from the ground is only there while its control is not 0.
  public var ends: Bool
  public init(ground: [MachineGround] = [], loose: [MachineLoose] = [], bursts: [MachineBurst] = [], path: MachinePath? = nil, level: Double? = nil, ends: Bool = false) {
    self.ground = ground
    self.loose = loose
    self.bursts = bursts
    self.path = path
    self.level = level
    self.ends = ends
  }
  public var isEmpty: Bool { ground.isEmpty && loose.isEmpty && path == nil && level == nil }
  /// Says what a vehicle cannot have around it, without one: `up` points away from the ground.
  public func validate(up: SIMD3<Double> = SIMD3(0, 1, 0)) throws {
    for g in ground {
      do { _ = try MeshTree(corners: g.corners, indices: g.indices) } catch { throw MachineError("The ground \(g.name): \(error.localizedDescription)") }
    }
    for l in loose { _ = try LooseSolver.thing(l) }
    if let path { _ = try DriveCourse(path, up: up, side: 5, stop: 5) }
  }
}

/// A way over the ground for a `MachineDriver`: the places it goes through, smooth between them.
public struct MachinePath: Equatable, Sendable {
  public var points: [SIMD3<Double>]
  /// Whether it goes on from the last to the first.
  public var closed: Bool
  public init(_ points: [SIMD3<Double>], closed: Bool = false) {
    self.points = points
    self.closed = closed
  }
}

/// Something that lies about, falls, slides and rolls: the vehicle pushes it, and it pushes back.
public struct MachineLoose: Equatable, Sendable {
  public enum Shape: Equatable, Sendable {
    /// The smallest shape without dents around these points.
    case hull([SIMD3<Double>])
    case ball(center: SIMD3<Double>, radius: Double)
  }
  /// A knock at a time, in N·s, at a place seen from its centre of mass.
  public struct Push: Equatable, Sendable {
    public var time: Double
    public var impulse, lever: SIMD3<Double>
    public init(time: Double, impulse: SIMD3<Double>, lever: SIMD3<Double> = .zero) {
      self.time = time
      self.impulse = impulse
      self.lever = lever
    }
  }
  public var name: String
  public var shape: Shape
  public var place: SIMD3<Double>
  public var turn: simd_quatd
  public var mass: Double
  /// Friction, and how much of its speed it keeps when it bounces. A tyre holds on it as on the road from 0.6 on.
  public var grip, bounce: Double
  /// At the start, in m/s and rad/s.
  public var speed, spin: SIMD3<Double>
  public var pushes: [Push]
  public init(
    _ name: String, _ shape: Shape, at place: SIMD3<Double> = .zero, turn: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), mass: Double,
    grip: Double = 0.6, bounce: Double = 0, speed: SIMD3<Double> = .zero, spin: SIMD3<Double> = .zero, pushes: [Push] = []
  ) {
    self.name = name
    self.shape = shape
    self.place = place
    self.turn = turn
    self.mass = mass
    self.grip = grip
    self.bounce = bounce
    self.speed = speed
    self.spin = spin
    self.pushes = pushes
  }
}
