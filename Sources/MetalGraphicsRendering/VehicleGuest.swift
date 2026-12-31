import Foundation
import MetalGraphicsGeometry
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
  /// The level ground that it has wherever nothing is marked as that, for whatever else falls there.
  public let level: RigidBody
  private let place: VehiclePlace, middle: SIMD3<Double>
  /// How its frame is drawn in the scene, and how its own axes are turned in that, around which it turns evenly.
  private let facing, axes: simd_quatd, size: Double
  private let whole: (mass: Double, center: SIMD3<Double>, inertia: SIMD3<Double>)
  private var seen = 0, other: Int?
  /// The shapes of all bodies in that world, and of those that came near its wheels as its machine takes them, by their number and, of those that are drawn alike, once.
  private var shapes = [RigidShape](), forms = [Int: MachineForm?](), boxes = [SIMD3<Float>: MachineForm](), exact = [ExactShape: MachineForm]()

  /// Nil for what does not go among them: only the first vehicle of a scene does, and only where its own solver cannot take them (`SceneSurroundings.goesAmong`).
  public init?(_ pose: AssemblyPose) {
    guard pose.surroundings.isAmongBodies, let run = pose.run, let all = run.whole, let flat = run.level, let place = pose.stood, let chassis = run.model.chassis else { return nil }
    (self.run, self.place) = (run, place)
    let own = BodyGuest.axes(of: all.inertia), scale = place.root.scale
    size = Double(cbrt(abs(scale.x * scale.y * scale.z)))
    (facing, axes, whole, middle) = (place.turned, own.turn, (all.mass, all.center, own.inertia * size * size), place.outside(all.center))
    let definition = pose.instance.definition, hidden = pose.hiddenParts
    // What bumps into it meets its solids, which leave out the wheels and much of the bodywork. Cloth would show all that: it lies on the hull around everything there is to see.
    bodies = chassis.solids.enumerated().compactMap { [facing] k, points in
      guard let first = points.first else { return nil }
      let (low, high) = points.reduce((first, first)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }, center = place.outside((low + high) / 2)
      let shape = RigidShape.convex(fitting: points.map { SIMD3<Float>(facing.inverse.act(place.outside($0) - center)) }, corners: 32)
      guard shape.isSolid else { return nil }
      return RigidBody(id: AssemblyDefinition.objectID(of: "@solid/\(k)", in: pose.rootID), shape: shape, position: SIMD3<Float>(center), rotation: simd_quatf(vector: SIMD4<Float>(facing.vector)),
                       settings: RigidSettings(mass: 1), cover: k > 0 ? nil : BodyCover {
        HullMesh(definition.machineCorners(but: hidden).map { SIMD3<Float>(facing.inverse.act(place.outside(SIMD3<Double>($0)) - center)) }).map { ($0.corners, $0.indices) }
      })
    }
    guard !bodies.isEmpty else { return nil }
    level = RigidBody(id: AssemblyDefinition.objectID(of: "@level", in: pose.rootID), shape: .plane, position: SIMD3<Float>(place.outside(flat.up * flat.height)),
                      rotation: simd_quatf(from: [0, 1, 0], to: SIMD3<Float>(facing.act(flat.up))), settings: RigidSettings(mass: 0))
    // Nobody has told it yet what happens in this world.
    run.forget(after: 0)
    _ = run.changed(since: &seen)
  }

  /// As that world takes it: with the numbers that its `bodies` have there `among` all of them, and those of the ground, which its machine has too.
  public func guest(_ numbers: [Int], passes: Set<Int>, among all: [RigidBody]) -> BodyGuest {
    shapes = all.map(\.shape)
    return BodyGuest(numbers, passes: passes, mass: whole.mass, inertia: whole.inertia, center: middle, turn: facing * axes, solver: self)
  }
  /// Puts it among the bodies of a world, some of which are the `ground` that its machine drives on by itself, together with the level ground that it has wherever nothing is marked as that: all that
  /// falls there lies on it too.
  public func join(_ all: inout [RigidBody], on ground: Set<Int>) -> BodyGuest {
    var floor = level, passes = ground
    let up = level.rotation.act([0, 1, 0])
    /// Whether a body lies in the level with all of it, as a plane or a sheet does.
    func isFlat(_ b: RigidBody) -> Bool {
      let way = simd_abs(b.rotation.inverse.act(up)), at = abs(dot(b.position - level.position, up))
      return switch b.shape {
      case .plane: way.y > 0.99999 && at < 0.001
      case .box(let half): at + dot(way, half) < 0.001
      case .exact(let shape): at + dot(way, shape.half) < 0.001
      default: false
      }
    }
    // What lay on both would be held twice. A plane goes on for ever and takes the place of the level. Under a sheet that is a little lower.
    let flat = ground.filter { isFlat(all[$0]) }
    if !flat.contains(where: { all[$0].shape == .plane }) {
      if !flat.isEmpty { floor.position -= 0.003 * up }
      passes.insert(all.count)
      all.append(floor)
    }
    let first = all.count
    all += bodies
    return guest(Array(first..<all.count), passes: passes, among: all)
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
  public func reaches(at tick: Int) throws -> [BodyReach] {
    run.reaches(at: tick).map { BodyReach(place.outside($0.place), axle: facing.act($0.axle), radius: $0.radius * size, half: $0.half * size) }
  }
  /// Its tyres roll over what is near them, and their sides push it.
  public func pushes(from tick: Int, near: [BodyNear]) throws -> [BodyShove] {
    let back = facing.inverse
    var bodies = [BodyNear](), things = [MachineNear]()
    for b in near {
      guard let form = form(b.body) else { continue }
      let m = b.motion, q = back * m.turn
      bodies.append(b)
      things.append(MachineNear(
        form, at: SIMD3<Float>(place.inside(m.place)), turn: simd_quatf(vector: SIMD4<Float>(q.vector)), speed: SIMD3<Float>(place.inside(way: m.speed)), spin: SIMD3<Float>(back.act(m.spin)),
        mass: Float(b.mass), inertia: SIMD3<Float>(b.inertia / (size * size)), grip: Float(b.friction)))
    }
    return zip(bodies, run.press(from: tick, on: things)).compactMap { b, got in
      guard got.push != .zero || got.twist != .zero else { return nil }
      let push = place.outside(way: got.push), held = place.outside(way: got.held), twist = size * size * facing.act(got.twist), bound = size * size * facing.act(got.bound)
      let much = length(push), against = much > 0 ? -dot(held, push) / much : 0
      // What is squeezed between a wheel and what it lies on would go into that, the deeper the lighter it is. When a push is more than it bears it also gets some of what held against that: with
      // all of it, it goes as it did in the machine's own tick.
      let part = b.mass > 0 && against > 0 ? max(0, min(1, (much - Self.bears * b.mass) / against)) : 0
      // The harder it is squeezed, the more evenly it is pressed onto that: what the twist adds at its edge counts too.
      var evens = part > 0 ? 1.0 : 0
      if b.mass > 0, against > 0, part == 0 {
        let edge = length(b.motion.turn.inverse.act(twist) / b.inertia) * (1.5 * b.inertia.sum() / b.mass).squareRoot()
        evens = max(0, 1 - (Self.bears - min(much, against) / b.mass) / max(1e-9, edge))
      }
      return BodyShove(b.body, impulse: push + part * held, twist: twist + evens * bound)
    }
  }
  /// How much faster a push may make something go in a tick that is squeezed, in m/s: at four small steps that presses it 2 mm into what it lies on.
  private static let bears = 9.5
  private func form(_ i: Int) -> MachineForm? {
    if let known = forms[i] { return known }
    func corners(_ p: [SIMD3<Float>]) -> [SIMD3<Double>] { p.map { SIMD3<Double>($0) / size } }
    let made: MachineForm?
    switch shapes[i] {
    case .sphere(let r): made = try? MachineForm(ball: Double(r) / size)
    case .box(let half):
      made = boxes[half] ?? (try? MachineForm(around: corners((0..<8).map { half * SIMD3($0 & 1 == 0 ? -1 : 1, $0 & 2 == 0 ? -1 : 1, $0 & 4 == 0 ? -1 : 1) })))
      boxes[half] = made
    case .capsule(let r, let long):
      made = try? MachineForm(around: corners((0..<48).map { k in
        let around = Float(k % 8) * .pi / 4, up = Float(k / 8 % 3) * .pi / 6, side: Float = k < 24 ? 1 : -1
        return SIMD3(r * cos(up) * cos(around), side * (long + r * sin(up)), r * cos(up) * sin(around))
      } + [SIMD3(0, long + r, 0), SIMD3(0, -long - r, 0)]))
    case .plane: made = try? MachineForm(corners: corners([[-500, 0, -500], [500, 0, -500], [500, 0, 500], [-500, 0, 500]]), indices: [0, 2, 1, 0, 3, 2], isLoose: false)
    case .convex(let points): made = try? MachineForm(around: corners(points))
    case .exact(let shape):
      let (points, indices) = exact[shape] == nil ? shape.triangles : ([], [])
      made = exact[shape] ?? (try? MachineForm(corners: corners(points), indices: indices, isLoose: shape.isLoose))
      exact[shape] = made
    }
    forms[i] = .some(made)
    return made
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
  func inside(_ p: SIMD3<Double>) -> SIMD3<Double> { drawn.q.double.inverse.act(way.inverse.act(p - root.position.double) / root.scale.double - drawn.p.double) }
}
