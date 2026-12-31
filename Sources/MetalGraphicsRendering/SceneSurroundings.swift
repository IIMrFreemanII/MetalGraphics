import Foundation
import MetalGraphicsMachines
import MetalGraphicsPhysics
import simd

/// A way over the ground that a vehicle's driver follows: the places it goes through, in the scene, and smooth between them.
public struct DrivePath: Codable, Equatable, Sendable {
  public static let most = 256
  public var points: [SIMD3<Float>]
  /// Whether it goes on from the last to the first.
  public var closed: Bool
  public init(_ points: [SIMD3<Float>], closed: Bool = false) {
    self.points = points
    self.closed = closed
  }
  public func validate() throws {
    guard points.count <= Self.most else { throw StudioError.invalid("A path has at most \(Self.most) points.") }
    guard points.allSatisfy({ $0.isFiniteVector && simd_abs($0).max() <= 10000 }) else { throw StudioError.invalid("A point of the path is not finite, or too far away.") }
  }
  /// The way as it is driven, as a line of pieces about `step` long.
  public func line(step: Float = 0.25) -> [SIMD3<Float>] {
    MachinePath(points.map(\.double), closed: closed).line(Double(step)).map { SIMD3<Float>($0) }
  }
}

/// What a vehicle in a scene finds around it: what is marked as ground, what lies loose and what throws that, and its driver's path. A change of
/// anything else in the scene, as of a colour, leaves it equal.
public struct SceneSurroundings: Equatable, Sendable {
  struct Thing: Equatable, Sendable {
    let id: UUID
    let name: String
    let shape: SceneShape
    let mesh: SceneMesh?
    let transform: SceneTransform
    let physics: RigidSettings
    static func == (a: Self, b: Self) -> Bool {
      a.id == b.id && a.name == b.name && a.shape == b.shape && a.mesh?.id == b.mesh?.id && a.transform == b.transform && a.physics == b.physics
    }
  }
  var ground = [Thing](), loose = [Thing]()
  /// What goes off among the loose things. Without any there is none.
  var bursts = [MachineBurst]()
  var path: DrivePath?
  /// Whether the vehicle goes among the scene's solid bodies (`VehicleGuest`), for some of them its own solver cannot take, as what is held together or hangs on joints. Then none of the loose
  /// things is its own.
  public private(set) var isAmongBodies = false
  public init() {}
  public var isEmpty: Bool { ground.isEmpty && loose.isEmpty && path == nil && !isAmongBodies }
  /// What it stands on, and what it moves.
  public var groundIDs: Set<UUID> { Set(ground.map(\.id)) }
  public var looseIDs: Set<UUID> { Set(loose.map(\.id)) }

  /// The vehicle whose surroundings the loose things of a scene are: the first one. All vehicles stand on the ground.
  public static func host(_ objects: [SceneObject]) -> UUID? { objects.first { $0.assembly?.definition.isVehicle == true }?.id }
  /// The loose things that a scene's first vehicle has, and the rigid bodies no longer: shapes of their own with a mass, which
  /// hang on no joint and are not held together with others. What a scene with a workcell has loose stays with its hand. It has none of them where it goes among the solid bodies itself: `bodies`
  /// is how the scene has these.
  public static func loose(in objects: [SceneObject], _ bodies: BodySettings? = nil) -> Set<UUID> {
    guard host(objects) != nil, !objects.contains(where: { $0.rig?.kind == .workcell }), !goesAmong(bodies, objects) else { return [] }
    let held = held(objects)
    return Set(objects.lazy.filter { $0.physics?.mass != 0 && takes($0, held) }.map(\.id))
  }
  /// Whether the first vehicle of a scene goes among its solid bodies: when these are worked out as they are drawn, one of them is more than its own solver takes, and it has something solid to run
  /// into them with.
  public static func goesAmong(_ bodies: BodySettings?, _ objects: [SceneObject]) -> Bool {
    guard bodies?.asShown == true, let host = objects.first(where: { $0.assembly?.definition.isVehicle == true }), !objects.contains(where: { $0.rig?.kind == .workcell }),
          host.assembly?.definition.machine?.model.chassis?.solids.contains(where: isSolid) == true else { return false }
    let held = held(objects), copied = Set(objects.lazy.flatMap { $0.copies.lazy.map(\.of) })
    return objects.contains { $0.id != host.id && $0.physics != nil && (!takes($0, held) || copied.contains($0.id)) }
  }
  /// Whether points can be the corners of a body: they do not all lie in a plane.
  private static func isSolid(_ p: [SIMD3<Double>]) -> Bool {
    guard p.count > 3 else { return false }
    func far(_ how: (SIMD3<Double>) -> Double) -> SIMD3<Double> { p.max { how($0) < how($1) }! }
    let a = far { simd_distance_squared($0, p[0]) }, b = far { simd_distance_squared($0, a) }, long = simd_distance(a, b)
    guard long > 1e-3 else { return false }
    let c = far { simd_length_squared(simd_cross($0 - a, b - a)) }, n = simd_cross(b - a, c - a)
    guard simd_length(n) > 1e-3 * long * long else { return false }
    return p.contains { abs(simd_dot($0 - a, simd_normalize(n))) > 1e-3 * long }
  }
  /// What joints, ropes and cloth hang on.
  private static func held(_ objects: [SceneObject]) -> Set<UUID> {
    objects.reduce(into: []) { all, o in
      guard let physics = o.physics else { return }
      for joint in physics.joints { all.insert(joint.target) }
      for end in [physics.rope?.first, physics.rope?.last] { if let target = end?.target { all.insert(target) } }
      for pin in physics.cloth?.pins ?? [] { if let target = pin.target { all.insert(target) } }
    }
  }
  private static func takes(_ o: SceneObject, _ held: Set<UUID>) -> Bool {
    guard let p = o.physics, p.joints.isEmpty, p.bond == nil, p.rope == nil, p.cloth == nil, !o.movesByItself, o.mesh?.copies == nil else { return false }
    // Its solver takes simple forms only, and each thing whole.
    return p.mass == 0 || p.pieces != true && p.proxy != .exact && !held.contains(o.id)
  }
  /// Where a ray in the scene first meets the ground: what is marked as it, or the level at that height. For a path drawn on it.
  public func ground(from eye: SIMD3<Float>, along way: SIMD3<Float>, level: Float) -> SIMD3<Float>? {
    var best = Float.infinity
    let fall = level - eye.y
    if abs(way.y) > 1e-6, fall / way.y > 0 { best = fall / way.y }
    for t in ground {
      let (points, faces) = VehiclePlace.faces(t), back = t.transform.matrix.inverse
      let e4 = back * SIMD4(eye, 1), w4 = back * SIMD4(way, 0), e = SIMD3(e4.x, e4.y, e4.z), w = SIMD3(w4.x, w4.y, w4.z)
      for i in stride(from: 0, to: faces.count, by: 3) {
        let a = points[Int(faces[i])], one = points[Int(faces[i + 1])] - a, two = points[Int(faces[i + 2])] - a
        let p = cross(w, two), det = dot(one, p)
        guard abs(det) > 1e-12 else { continue }
        let s = e - a, u = dot(s, p) / det, q = cross(s, one), v = dot(w, q) / det
        guard u >= 0, v >= 0, u + v <= 1 else { continue }
        let far = dot(two, q) / det
        if far > 0, far < best { best = far }
      }
    }
    return best.isFinite ? eye + way * best : nil
  }
  /// Says what a vehicle cannot have around it.
  public func validate() throws { try VehiclePlace(root: .init(), drawn: Frame(.zero, degrees: .zero)).world(self)?.validate() }

  /// What `vehicle` finds. Things that hang on joints are the rigid bodies' own, and all are where it goes among those.
  public init(of vehicle: SceneObject, in objects: [SceneObject], _ bodies: BodySettings? = nil) {
    guard vehicle.assembly?.definition.isVehicle == true else { return }
    path = vehicle.path.flatMap { $0.points.count > 1 ? $0 : nil }
    let isHost = Self.host(objects) == vehicle.id, held = Self.held(objects), mine = isHost ? Self.loose(in: objects, bodies) : []
    isAmongBodies = isHost && Self.goesAmong(bodies, objects)
    for o in objects {
      guard let p = o.physics, p.mass == 0 ? Self.takes(o, held) : mine.contains(o.id) else { continue }
      let thing = Thing(id: o.id, name: o.name, shape: o.shape, mesh: o.mesh, transform: o.transform, physics: p)
      if p.mass == 0 { ground.append(thing) } else { loose.append(thing) }
    }
    if !loose.isEmpty { bursts = ScenePush.all(in: objects).map(\.burst) }
  }
}

extension SceneObject {
  /// Whether it goes its own way along the timeline: by a track, by its joints, as a figure or a machine does. With physics it pushes what is loose, and nothing pushes it back.
  public var movesByItself: Bool { clip != nil || rig != nil || assembly != nil || generator?.animated == true || generator?.study != nil }
}

extension AssemblyDefinition {
  /// Whether it drives: its machine has a chassis on wheels.
  public var isVehicle: Bool { machine?.model.chassis != nil }
  /// How many solid parts the frame of a vehicle has, with which it runs into things.
  public var solidCount: Int { machine?.model.chassis?.solids.count ?? 0 }
  /// Whether it has tyres that wear, and so smoke where they slide.
  public var hasSmokingTyres: Bool { machine?.model.chassis?.corners.contains { $0.tyre.heat != nil } == true }
  /// Whether it has an engine with an exhaust, in which mixture may burn.
  public var hasExhaust: Bool { machine?.model.voice.engine != nil }
}

/// From the scene to the space that a vehicle's frame is drawn in, and back.
struct VehiclePlace {
  let root: SceneTransform
  let drawn: Frame
  private var turn: simd_quatf { rotation(root.rotation) }
  func inside(_ p: V3) -> SIMD3<Double> { drawn.q.inverse.act(turn.inverse.act(p - root.position) / root.scale - drawn.p).double }
  func inside(way p: V3) -> SIMD3<Double> { drawn.q.inverse.act(turn.inverse.act(p) / root.scale).double }
  func inside(_ q: simd_quatf) -> simd_quatd { ((turn * drawn.q).inverse * q).double }
  func outside(_ p: MachinePlacement) -> (position: V3, turn: simd_quatf) {
    let q = simd_quatf(ix: Float(p.turn.imag.x), iy: Float(p.turn.imag.y), iz: Float(p.turn.imag.z), r: Float(p.turn.real))
    return (root.position + turn.act(root.scale * (drawn.p + drawn.q.act(SIMD3<Float>(p.position)))), simd_normalize(turn * drawn.q * q))
  }

  /// The surroundings as its machine takes them.
  func world(_ s: SceneSurroundings) throws -> MachineWorld? {
    guard !s.isEmpty else { return nil }
    var out = MachineWorld(), lowest = min(0, root.position.y)
    for t in s.ground {
      let shape = Self.faces(t), matrix = t.transform.matrix, flipped = t.transform.scale.x * t.transform.scale.y * t.transform.scale.z < 0
      let points = shape.points.map { p -> V3 in
        let q = matrix * SIMD4(p, 1)
        return V3(q.x, q.y, q.z)
      }
      for p in points { lowest = min(lowest, p.y) }
      var faces = shape.faces
      if flipped { for i in stride(from: 0, to: faces.count, by: 3) { faces.swapAt(i + 1, i + 2) } }
      let corners = points.map { inside($0) }
      out.ground.append(MachineGround(t.name, corners: corners, indices: faces, grip: min(1.2, Double(t.physics.friction) / 0.6)))
    }
    // Under what is marked as ground lies the level one, as deep as that goes, unless the vehicle begins on what is marked.
    if !s.ground.isEmpty {
      let up = drawn.q.inverse.act(V3(0, 1, 0)).double
      out.level = simd_dot(inside(V3(root.position.x, lowest, root.position.z)), up)
      out.ends = true
    }
    for t in s.loose {
      let size = t.transform.scale / root.scale, p = t.physics, shape: MachineLoose.Shape
      let even = abs(size.max() - size.min()) < 1e-4 * abs(size.max())
      func bounds(_ mesh: SceneMesh?) -> (V3, V3) {
        guard let mesh, let first = mesh.positions.first else { return (V3(repeating: -0.5), V3(repeating: 0.5)) }
        return mesh.positions.reduce((first, first)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
      }
      let round = p.proxy == .sphere || (t.shape == .sphere && [.automatic, .sphere].contains(p.proxy))
      if round, even {
        let (low, high) = bounds(t.mesh)
        shape = .ball(center: ((low + high) / 2 * size).double, radius: Double((high - low).max() / 2 * abs(size.x)))
      } else if p.proxy == .box || t.shape == .cube {
        let (low, high) = bounds(t.mesh)
        let middle = (low + high) / 2, whole = high - low
        shape = .hull(MachineBuild.box.points.map { ((middle + $0 * whole) * size).double })
      } else { shape = .hull(Self.faces(t).points.map { ($0 * size).double }) }
      out.loose.append(
        MachineLoose(
          t.name, shape, at: inside(t.transform.position), turn: inside(rotation(t.transform.rotation)), mass: Double(p.mass), grip: Double(p.friction),
          bounce: Double(p.restitution), speed: inside(way: p.velocity), spin: drawn.q.inverse.act(turn.inverse.act(p.angular)).double,
          pushes: p.impulses.map {
            .init(time: Double($0.tick) / 120, impulse: inside(way: $0.impulse), lever: inside(way: $0.lever))
          }))
    }
    let mean = Double(cbrt(abs(root.scale.x * root.scale.y * root.scale.z)))
    out.bursts = s.bursts.map { .init(time: $0.time, place: inside(SIMD3<Float>($0.place)), speed: $0.speed / mean, reach: $0.reach / mean) }
    if let path = s.path { out.path = MachinePath(path.points.map { inside($0) }, closed: path.closed) }
    return out
  }

  /// A thing's triangles in its own space.
  static func faces(_ t: SceneSurroundings.Thing) -> (points: [V3], faces: [UInt32]) {
    switch t.shape {
    case .mesh: return (t.mesh?.positions ?? [], t.mesh?.indices ?? [])
    case .cube: return MachineBuild.box
    case .plane: return ([V3(-0.5, 0, -0.5), V3(0.5, 0, -0.5), V3(0.5, 0, 0.5), V3(-0.5, 0, 0.5)], [0, 2, 1, 0, 3, 2])
    case .sphere:
      let rows = 16, round = 32
      var points = [V3(0, 0.5, 0)], faces = [UInt32]()
      for i in 1..<rows {
        let a = Float(i) * .pi / Float(rows)
        points += (0..<round).map { k in
          let b = Float(k) * 2 * .pi / Float(round)
          return 0.5 * V3(sin(a) * cos(b), cos(a), sin(a) * sin(b))
        }
      }
      points.append(V3(0, -0.5, 0))
      let last = UInt32(points.count - 1)
      func at(_ row: Int, _ k: Int) -> UInt32 { UInt32(1 + (row - 1) * round + k % round) }
      for k in 0..<round {
        faces += [0, at(1, k + 1), at(1, k)] + [last, at(rows - 1, k), at(rows - 1, k + 1)]
        for i in 1..<(rows - 1) { faces += [at(i, k), at(i, k + 1), at(i + 1, k + 1), at(i, k), at(i + 1, k + 1), at(i + 1, k)] }
      }
      return (points, faces)
    }
  }
}
