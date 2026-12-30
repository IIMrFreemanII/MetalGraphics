import Foundation
import MetalGraphicsMachines
import MetalGraphicsPhysics
import simd

/// A vehicle among a scene's solid bodies (docs/Physics.md ▸ What has a solver of its own): it runs into them, breaks what gives way and is slowed down by it. Its machine goes in step with their
/// world, which leads it from tick to tick, and so has only got as far as that.
public final class VehicleGuest: GuestSolver {
  /// Its machine, as its pose shows it.
  public let run: MachineRun
  /// The solids of its frame where it is drawn, for the world that it goes into.
  public let bodies: [RigidBody]
  private let place: VehiclePlace, middle: SIMD3<Double>
  /// How its frame is drawn in the scene, and how its own axes are turned in that, around which it turns evenly.
  private let facing, axes: simd_quatd, size: Double
  private let whole: (mass: Double, center: SIMD3<Double>, inertia: SIMD3<Double>)
  private var seen = 0, other: Int?

  /// Nil for what does not go among them: only the first vehicle of a scene does, and only where its own solver cannot take them (`SceneSurroundings.goesAmong`).
  public init?(_ pose: AssemblyPose) {
    guard pose.surroundings.isAmongBodies, let run = pose.run, let all = run.whole, let place = pose.stood, let chassis = run.model.chassis else { return nil }
    (self.run, self.place) = (run, place)
    let own = BodyGuest.axes(of: all.inertia), scale = place.root.scale
    size = Double(cbrt(abs(scale.x * scale.y * scale.z)))
    (facing, axes, whole, middle) = (place.turned, own.turn, (all.mass, all.center, own.inertia * size * size), place.outside(all.center))
    bodies = chassis.solids.enumerated().compactMap { [facing] k, points in
      guard let first = points.first else { return nil }
      let (low, high) = points.reduce((first, first)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }, center = place.outside((low + high) / 2)
      let shape = RigidShape.convex(fitting: points.map { SIMD3<Float>(facing.inverse.act(place.outside($0) - center)) }, corners: 32)
      guard shape.isSolid else { return nil }
      return RigidBody(id: AssemblyDefinition.objectID(of: "@solid/\(k)", in: pose.rootID), shape: shape, position: SIMD3<Float>(center), rotation: simd_quatf(vector: SIMD4<Float>(facing.vector)),
                       settings: RigidSettings(mass: 1))
    }
    guard !bodies.isEmpty else { return nil }
    // Nobody has told it yet what happens in this world.
    run.forget(after: 0)
    _ = run.changed(since: &seen)
  }

  /// As that world takes it: with the numbers that its `bodies` have there, and those of the ground, which its wheels and what hangs under it touch by themselves.
  public func guest(_ numbers: [Int], passes: Set<Int>) -> BodyGuest {
    BodyGuest(numbers, passes: passes, mass: whole.mass, inertia: whole.inertia, center: middle, turn: facing * axes, solver: self)
  }
  /// The tick from which it goes another way than that world knows, as when it was steered by hand, or nil: then the world has to work out anew what comes after it (`BodyWorld.changed`).
  public func changed() -> Int? {
    look()
    defer { other = nil }
    return other
  }
  private func look() { if let tick = run.changed(since: &seen) { other = min(other ?? tick, tick) } }

  public func motion(at tick: Int) throws -> BodyMotion {
    guard let now = run.motion(at: tick) else { throw ComputeError.failed("The vehicle has not got to tick \(tick).") }
    return BodyMotion(place.outside(now.place), facing * now.turn * axes, speed: place.outside(way: now.speed), spin: facing.act(now.spin))
  }
  public func go(from tick: Int, with blow: BodyBlow) throws {
    guard blow != .none else { return run.go(from: tick, with: .none) }
    let back = facing.inverse
    run.go(from: tick, with: MachineBlow(impulse: place.inside(way: blow.impulse), twist: back.act(blow.twist) / (size * size), shift: place.inside(way: blow.shift), turn: back.act(blow.turn)))
  }
  public func forget(after tick: Int) throws {
    look()
    run.forget(after: tick)
    _ = run.changed(since: &seen)
  }
}

extension VehiclePlace {
  private var way: simd_quatd { rotation(root.rotation).double }
  /// How the frame is drawn in the scene.
  var turned: simd_quatd { (way * drawn.q.double).normalized }
  func outside(_ p: SIMD3<Double>) -> SIMD3<Double> { root.position.double + way.act(root.scale.double * (drawn.p.double + drawn.q.double.act(p))) }
  func outside(way p: SIMD3<Double>) -> SIMD3<Double> { way.act(root.scale.double * drawn.q.double.act(p)) }
  func inside(way p: SIMD3<Double>) -> SIMD3<Double> { drawn.q.double.inverse.act(way.inverse.act(p) / root.scale.double) }
}
