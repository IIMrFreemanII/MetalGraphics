import Foundation
import simd

/// How something goes at a tick: where its centre of mass is, in metres, how the axes are turned that it turns evenly about, and how fast it goes and turns, in m/s and 1/s around the axes of the
/// world.
public struct BodyMotion: Equatable, Sendable {
  public var place: SIMD3<Double>, turn: simd_quatd, speed, spin: SIMD3<Double>
  public init(_ place: SIMD3<Double>, _ turn: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), speed: SIMD3<Double> = .zero, spin: SIMD3<Double> = .zero) {
    (self.place, self.turn, self.speed, self.spin) = (place, turn, speed, spin)
  }
  init(_ pose: RigidPose) {
    self.init(SIMD3(pose.position), simd_quatd(vector: SIMD4(pose.rotation.vector)), speed: SIMD3(pose.velocity), spin: SIMD3(pose.angular))
  }
}

/// What a tick among solid bodies did to something that has a solver of its own, beside letting it go on as it went.
public struct BodyBlow: Equatable, Sendable {
  /// N·s, and N·m·s about its centre of mass, around the axes of the world.
  public var impulse = SIMD3<Double>.zero, twist = SIMD3<Double>.zero
  /// How much farther it got than by these, spread evenly over the tick, in metres, and how much farther it turned, in radians around the axes of the world: what lies in it pushes it out by that.
  public var shift = SIMD3<Double>.zero, turn = SIMD3<Double>.zero
  public init(impulse: SIMD3<Double> = .zero, twist: SIMD3<Double> = .zero, shift: SIMD3<Double> = .zero, turn: SIMD3<Double> = .zero) {
    (self.impulse, self.twist, self.shift, self.turn) = (impulse, twist, shift, turn)
  }
  public static let none = BodyBlow()
}

/// Works out by itself how something goes that is among solid bodies, as a car does with its wheels and springs, tick by tick in step with them.
public protocol GuestSolver: AnyObject {
  /// How it goes at a tick that it has got to. That is 0 at first, and `go` takes it farther.
  func motion(at tick: Int) throws -> BodyMotion
  /// Goes on from a tick to the next, with what the bodies did to it on that way. When it has been there already it was told the same then, and there is nothing to do.
  func go(from tick: Int, with blow: BodyBlow) throws
  /// What it was told of the way from this tick on is no longer so.
  func forget(after tick: Int) throws
  /// Where it may touch bodies by itself on the way from a tick that it has got to to the next one. Nowhere, unless it says so.
  func reaches(at tick: Int) throws -> [BodyReach]
  /// What it pushes those with on that way that are near these places, none more than once. It is asked for each tick once, before `go` takes it there, and again when it had to forget that.
  func pushes(from tick: Int, near: [BodyNear]) throws -> [BodyShove]
}

/// Something among solid bodies that has a solver of its own (docs/Physics.md ▸ What has a solver of its own).
///
/// Before each tick it is where that solver has it, as fast as it says. Through the tick it is a body like others, of all that it weighs, but nothing pulls it down: that and all else that pushes
/// it from elsewhere is up to its own solver. What the others did to it by the end this is told, and it goes through the same tick with it. So a wall slows it down by what the wall takes to
/// break and no more, and one that holds stops it.
///
/// What it touches with something that is none of its `bodies`, as a car does with its wheels, its solver finds out itself: before each tick it is told what is near there, and says what it pushes
/// that with.
public struct BodyGuest {
  /// The bodies that it is made of, all with a mass and without joints and bonds. What each of them weighs by itself does not count.
  public var bodies: [Int]
  /// Those that it does not touch here, for its own solver has them: what a car drives on.
  public var passes: Set<Int>
  /// In kilograms, and in kg·m² around its own axes.
  public var mass: Double, inertia: SIMD3<Double>
  /// Where its centre of mass and these axes are when its bodies are where they are given.
  public var center: SIMD3<Double>, turn: simd_quatd
  public let solver: any GuestSolver
  public init(_ bodies: [Int], passes: Set<Int> = [], mass: Double, inertia: SIMD3<Double>, center: SIMD3<Double>, turn: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), solver: any GuestSolver) {
    (self.bodies, self.passes, self.mass, self.inertia, self.center, self.turn, self.solver) = (bodies, passes, mass, inertia, center, turn, solver)
  }

  /// How hard something is to turn around the axes that it turns evenly about, and how these are turned in the axes of `inertia`, in kg·m².
  public static func axes(of inertia: simd_double3x3) -> (inertia: SIMD3<Double>, turn: simd_quatd) {
    let (sizes, axes) = RigidInput.principal(inertia)
    return (sizes, simd_quatd(axes).normalized)
  }

  func isValid(among all: [RigidBody]) -> Bool {
    !bodies.isEmpty && Set(bodies).count == bodies.count && passes.allSatisfy(all.indices.contains) && passes.isDisjoint(with: bodies)
      && bodies.allSatisfy { all.indices.contains($0) && all[$0].settings.mass > 0 && all[$0].settings.joints.isEmpty && all[$0].settings.bond == nil }
      && (0.001...1e7).contains(mass) && inertia.min() > 1e-12 && inertia.max() < 1e12 && length(center) < 1e6 && abs(length(turn.vector) - 1) < 0.001
  }

  /// What its own solver pushes it with in a tick, spread evenly over that: how much faster it goes, in m/s, and N·m·s.
  struct Own {
    var speed = SIMD3<Double>.zero, turn = SIMD3<Double>.zero
    /// As the shaders have it.
    func push(_ body: Int, against gravity: R3) -> BodyPush {
      var push = BodyPush(body)
      (push.speed, push.turn) = (R4(R3(speed) - gravity * BodySolver.tick, 0), R4(R3(turn), 0))
      return push
    }
  }
  /// What its own solver pushed it with on the way from one tick to the next, beside what the bodies did to it. The next tick begins with the same, and has the bodies push against that: else what
  /// lies on a car would sink with it for a tick and be thrown up again, a hundred times a second. What is much more than a few times what it weighs comes from a hit, and does not last.
  func own(from: BodyMotion, to: BodyMotion, _ blow: BodyBlow) -> Own {
    var own = Own(speed: to.speed - from.speed - blow.impulse / mass, turn: held(to) - held(from) - blow.twist)
    let fast = length(own.speed), spins = length(from.turn.inverse.act(own.turn) / inertia)
    if fast > Self.much.speed { own.speed *= Self.much.speed / fast }
    if spins > Self.much.spin { own.turn *= Self.much.spin / spins }
    return own
  }
  private static let much = (speed: 0.25, spin: 0.25)

  /// How it goes on through a tick in which nothing touches it, by the same small steps as Shaders/Bodies.metal ▸ bodyPull and bodyDrift.
  func flight(_ from: BodyMotion, _ own: Own, steps: Int) -> BodyMotion {
    let h = Double(BodySolver.tick) / Double(steps), gives = 1 / inertia
    func turned(_ q: simd_quatd, _ by: SIMD3<Double>) -> simd_quatd { simd_quatd(vector: q.vector + 0.5 * (simd_quatd(ix: by.x, iy: by.y, iz: by.z, r: 0) * q).vector).normalized }
    func turning(_ q: simd_quatd, _ held: SIMD3<Double>) -> SIMD3<Double> { q.act(gives * q.inverse.act(held)) }
    var now = from
    for _ in 0..<steps {
      now.speed += own.speed / Double(steps)
      now.spin += turning(now.turn, own.turn / Double(steps))
      now.place += h * now.speed
      let fast = h * length(now.spin), most = gives.max()
      guard most - gives.min() >= 1e-4 * most, fast >= 1e-5, fast <= 0.5 else { now.turn = turned(now.turn, h * now.spin); continue }
      let held = held(now)
      now.turn = turned(now.turn, h * turning(turned(now.turn, 0.5 * h * now.spin), held))
      now.spin = turning(now.turn, held)
    }
    return now
  }
  /// How hard it is to stop from turning, in N·m·s.
  private func held(_ m: BodyMotion) -> SIMD3<Double> { m.turn.act(inertia * m.turn.inverse.act(m.spin)) }

  /// What the bodies did to it in a tick that began with one motion and ended with the other, both as they are in single precision. Nothing touched it when it is not more than that leaves over,
  /// up to a fifth of this limit: then its own solver goes on to the bit as if it were alone.
  func blow(from: BodyMotion, to: BodyMotion, _ own: Own, steps: Int) -> BodyBlow {
    let free = flight(from, own, steps: steps)
    let faster = to.speed - free.speed, twist = held(to) - held(free), spins = length(from.turn.inverse.act(twist) / inertia)
    guard length(faster) > Self.least + 1e-6 * length(from.speed) || spins > Self.least + 1e-5 * length(from.spin) else { return .none }
    let d = (to.turn * free.turn.inverse).vector, way = d.w < 0 ? -d : d, axis = SIMD3(way.x, way.y, way.z), size = length(axis)
    let turned = axis * (size > 1e-9 ? 2 * atan2(size, way.w) / size : 2), slower = to.spin - free.spin
    // Its own solver spreads the push over the tick. What only holds against its own pushes here moved it through all of each small step, by half of that more. A hit left it where it is.
    func half(_ faster: SIMD3<Double>, _ own: SIMD3<Double>) -> Double { 0.5 * Double(BodySolver.tick) * (1 + min(1, length(own) / max(length(faster), 1e-12)) / Double(steps)) }
    return BodyBlow(impulse: mass * faster, twist: twist, shift: to.place - free.place - half(faster, own.speed) * faster,
                    turn: turned - half(slower, from.turn.inverse.act(own.turn) / inertia) * slower)
  }
  /// The least change of its speed that counts, in m/s and 1/s.
  private static let least = 1e-5
}
