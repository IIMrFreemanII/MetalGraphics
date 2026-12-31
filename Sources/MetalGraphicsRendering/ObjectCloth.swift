import Foundation
import MetalGraphicsGeometry
import MetalGraphicsPhysics
import simd

/// An object that is a surface, shown while it is cloth (`RigidSettings.cloth`). Its mesh bends at every point, is rounded off between them, and has a thickness wherever it is a sheet. It stays one
/// object with one mesh.
public struct ObjectCloth: Sendable {
  /// What has more triangles than this is drawn with them alone, and not with four for each: they are small enough.
  private static let fine = 30_000
  /// How fine and how even its triangles are, in metres.
  public let grain: SurfaceGrain
  /// How many metres one of the object's own units shows on the whole: the length that a step of its operations takes for so many metres is by so much smaller.
  public let size: Float
  /// Its own points, and which of them any triangle has. In the object's own space; of one that is not as large along each of its axes in metres.
  private let surface: SoftSurface, used: [Int]
  /// What its operations gave, for the groups of its points.
  private let shape: PolyMesh?
  private let mesh: SceneMesh, weights: [SkinWeight], paintID = UUID(), scale: SIMD3<Float>
  private let ways: SurfaceWays, rim: SurfaceRim

  /// Whether an object's points are those that its operations give, which alone know of groups, and not just those of its mesh.
  public static func isMade(_ object: SceneObject) -> Bool {
    guard let operations = object.operations, !operations.isEmpty else { return false }
    return !operations.isIdle || !groups(of: object).isEmpty
  }

  /// Throws with a sentence for what is no cloth. Takes some time: not in a frame. `objects` are those of the scene, for a step that uses another one.
  public init(_ object: SceneObject, among objects: [SceneObject] = [], _ cook: GeometryCook = .shared) throws {
    guard object.mesh?.copies == nil else { throw GeometryFault("\(object.name) is many copies, so it is no cloth.") }
    var own: SoftSurface, more: SceneMesh?, shape: PolyMesh?
    if Self.isMade(object) {
      let made = try object.result(cook, among: objects).mesh
      guard !made.isCurve else { throw GeometryFault("\(object.name) is a curve, and cloth needs a surface.") }
      (own, shape) = (SoftSurface(made), made)
    } else if let mesh = object.mesh {
      own = SoftSurface(DrawnMesh(positions: mesh.positions, normals: mesh.normals, uv: mesh.uv, indices: mesh.indices, inner: mesh.inner))
      more = mesh.uv2.isEmpty && mesh.colors.isEmpty ? nil : mesh
    } else { own = SoftSurface(try object.startGeometry()) }
    guard !own.triangles.isEmpty else { throw GeometryFault("\(object.name) has no surface, so it is no cloth.") }
    let size = object.transform.scale, stretch = simd_abs(size), isEven = stretch.x == stretch.y && stretch.y == stretch.z
    guard stretch.min() > 1e-9 else { throw GeometryFault("\(object.name) is flat: one of its scales is 0.") }
    let area = own.area
    if !isEven { own.stretch(stretch) }
    (self.shape, scale, surface, used) = (shape, isEven ? size : simd_sign(size), own, own.used)
    let fabric = object.physics?.cloth?.fabric ?? .cotton, thickness = isEven ? fabric.thickness / stretch.x : fabric.thickness
    let finer = own.triangles.count > Self.fine ? nil : FinerSurface(own)
    let shown = SheetMesh(finer?.drawn ?? own.drawn, points: finer?.of ?? own.of, thickness: thickness), drawn = shown.mesh
    /// What each vertex has of something that each of the object's own has.
    func each<T>(_ values: [T], _ middle: (T, T) -> T) -> [T] {
      guard !values.isEmpty, let finer else { return values.isEmpty ? [] : shown.from.map { values[Int($0)] } }
      return shown.from.map { let (a, b) = (finer.between[Int($0)].x, finer.between[Int($0)].y); return a == b ? values[Int(a)] : middle(values[Int(a)], values[Int(b)]) }
    }
    mesh = try SceneMesh(positions: drawn.positions, normals: drawn.normals, uv: drawn.uv, indices: drawn.indices, inner: drawn.inner,
                         uv2: each(more?.uv2 ?? []) { ($0 + $1) / 2 }, colors: each(more?.colors ?? []) { ($0 + $1) / 2 })
    weights = shown.points.map { p in finer.map { SkinWeight($0.joints[Int(p)], $0.shares[Int(p)], $0.bulges[Int(p)]) } ?? SkinWeight(Int(p), Int(p), 0) }
    ways = SurfaceWays(own.points, own.triangles)
    rim = SurfaceRim(own.points, own.triangles)
    let large = abs(scale.x)
    grain = SurfaceGrain(own.points.map { $0 * large }, own.triangles)
    self.size = isEven ? large : area > 0 ? (own.area / area).squareRoot() : stretch.max()
  }

  /// Where its points are in the world, where the object is now: that may have been moved and turned since this was made, as long as its size and how thick it is are the same.
  public func places(of object: SceneObject) -> [SIMD3<Float>] {
    let place = object.transform.position, turn = object.transform.turn
    return surface.points.map { place + turn.act(scale * $0) }
  }

  /// The groups that an object's operations have, also those that no step takes.
  private static func groups(of object: SceneObject) -> [GeometryNode] { object.operations?.graph.nodes.filter { $0.kind == .group } ?? [] }
  /// Those of them that its pins name, wherever their cards lie: with others its cloth is held elsewhere.
  public static func groups(holding object: SceneObject) -> [GeometryNode] {
    guard let pins = object.physics?.cloth?.pins, pins.contains(where: { !$0.isNear }) else { return [] }
    let names = Set(pins.map(\.name))
    return groups(of: object).filter { names.contains($0.id) || $0.name.map(names.contains) == true }.map { node in
      var node = node
      node.position = .zero
      return node
    }
  }
  /// What a group of its operations picks, by its name or its id, or one that its mesh brings along.
  private func group(_ name: String, _ object: SceneObject) throws -> PolyPick? {
    if let node = Self.groups(of: object).first(where: { $0.name == name || $0.id == name }) { return try shape?.picked(by: node) }
    return shape?.groups[name]
  }

  /// The points that a pin names, by their numbers, where the object is now. Which places are no farther from what holds them than so many metres `near` says; none may be. Throws with a sentence when
  /// there are none by a name.
  public func points(of pin: RigidCloth.Pin, on object: SceneObject, near: (_ places: [SIMD3<Float>], _ within: Float) throws -> [Int]) throws -> [Int] {
    let name = pin.name
    if let shape, let group = try group(name, object) {
      let members = group.to(.point, in: shape, PolyTopology(shape)).members, points = used.filter { members[$0] }
      guard !points.isEmpty else { throw GeometryFault("The group “\(name)” of \(object.name) has no points.") }
      return points
    }
    let x = places(of: object)
    if pin.isNear {
      let isUsed = Set(used)
      return try near(x, pin.within ?? RigidCloth.Pin.near).filter(isUsed.contains)
    }
    guard !name.isEmpty, name != "rim", name != "corners" else {
      let found = name == "rim" ? rim.points : rim.corners
      guard !found.isEmpty else { throw GeometryFault(rim.points.isEmpty ? "\(object.name) is closed all around, so it has no rim to hold it at." : "\(object.name) has no corners: its rim is round.") }
      return found
    }
    var words = name.split(separator: " ")
    let isCorners = words.count == 2 && words[1] == "corners"
    if isCorners { words.removeLast() }
    guard words.count == 1, let side = RigidCloth.Pin.sides.first(where: { $0.name == words[0] }) else {
      let groups = Set(shape?.groups.keys.map { $0 } ?? []).union(Self.groups(of: object).map { $0.name ?? $0.id }).sorted()
      throw GeometryFault("\(object.name) has no group “\(name)”. It is held at a side (\(RigidCloth.Pin.sides.map(\.name).joined(separator: ", "))), at its corners, at those of a side as in “top corners”, "
                          + "at its rim, near to something, or at a group of its points\(groups.isEmpty ? ", of which it has none" : ": \(groups.joined(separator: ", "))").")
    }
    let far = used.map { dot(x[$0], side.way) }, high = far.max()!, low = far.min()!
    if isCorners {
      // Those that are nearer to this side than to the one across from it.
      let found = rim.corners.filter { dot(x[$0], side.way) >= (low + high) / 2 }
      guard !found.isEmpty else { throw GeometryFault("\(object.name) has no corners at its \(side.name).") }
      return found
    }
    let found = zip(used, far).filter { $1 > high - 0.25 * grain.side }.map(\.0)
    guard found.count * 2 <= used.count else {
      throw GeometryFault("All of \(object.name) is at its \(side.name): it lies across that way. Hold it at another side, at its corners, its rim or a group of its points.")
    }
    return found
  }

  /// It among solid bodies, where the object is now, held by these.
  public func body(of object: SceneObject, pins: [ClothPin] = []) -> BodyCloth {
    let physics = object.physics ?? RigidSettings(mass: 1), cloth = physics.cloth ?? RigidCloth(), x = places(of: object)
    var speeds: [SIMD3<Float>]?
    if physics.velocity != .zero || physics.angular != .zero {
      let middle = used.reduce(.zero) { $0 + x[$1] } / Float(used.count)
      speeds = x.map { physics.velocity + cross(physics.angular, $0 - middle) }
    }
    return BodyCloth(id: object.id, points: x, triangles: surface.triangles, threads: object.transform.turn.act([1, 0, 0]), speeds: speeds, settings: cloth.fabric, pins: pins,
                     settles: Int((cloth.settles * 120).rounded()), group: physics.group, mask: physics.mask)
  }

  /// How its mesh bends while its points are at these places, and lie on what `lying` says (`BodyWorld.lying`).
  public func motion(of object: SceneObject, _ points: [SIMD3<Float>], lying: [SIMD4<Float>] = []) -> VertexMotion {
    let matrices = ways.joints(points, lying: lying, from: object.transform.position, object.transform.turn, scale)
    return VertexMotion(weights: weights, matrices: matrices.withUnsafeBytes { Array($0.bindMemory(to: SkinMatrix.self)) }, paintID: paintID)
  }
  /// The object as it is while it bends like that.
  public func show(on object: inout SceneObject, _ motion: VertexMotion) {
    object.shape = .mesh
    object.mesh = mesh
    object.transform.scale = scale
    object.deformation = motion
  }
  /// The object as it is while its points are at these places.
  public func show(on object: inout SceneObject, _ points: [SIMD3<Float>]) { show(on: &object, motion(of: object, points)) }
}
