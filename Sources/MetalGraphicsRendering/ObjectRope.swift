import Foundation
import MetalGraphicsGeometry
import MetalGraphicsNodes
import MetalGraphicsPhysics
import simd

/// An object that is a curve with a surface along it, shown while it is a rope (`RigidSettings.rope`). Its mesh is made once more, with points wherever two links meet, and bends with them. It stays one
/// object with one mesh.
public struct ObjectRope: Sendable {
  /// Where links meet, in the object's own space, with both ends. A closed one goes on from the last of them to the first.
  public let joints: [SIMD3<Float>], isClosed: Bool
  /// From its middle to its surface, in metres.
  public let radius: Float
  private let mesh: SceneMesh
  private let weights: [SkinWeight], paintID = UUID(), scale: SIMD3<Float>
  private var ways = PieceWays()

  /// Throws with a sentence for what is no rope. Takes some time: not in a frame. `objects` are those of the scene, for a step that uses another one.
  public init(_ object: SceneObject, among objects: [SceneObject] = [], _ cook: GeometryCook = .shared) throws {
    guard let operations = object.operations, let sweep = object.sweep else {
      throw GeometryFault("\(object.name) has no curve with a surface along it, so it is no rope.")
    }
    let size = object.transform.scale, stretch = simd_abs(size), isEven = stretch.x == stretch.y && stretch.y == stretch.z
    let line = try RopeCurve(object.result(cook, among: objects, at: sweep.line).mesh, stretch: stretch)
    // The same steps from the curve on.
    var graph = operations.graph
    try graph.start(from: .object)
    for row in graph.rows.dropFirst().prefix(while: { $0.id != sweep.step.id }) { try graph.take(row.id) }
    func made(_ links: Int, comesApart: Bool = false) throws -> (curve: RopeCurve, rope: RopeMesh) {
      let laid = line.laid(for: links)
      var key = Hasher()
      key.combine(laid.mesh.positions)
      return (laid, try RopeMesh(object.result(of: graph, from: laid.mesh, key: "rope \(key.finalize())", cook, among: objects).mesh, along: laid, links: links, stretch: stretch, comesApart: comesApart))
    }
    // How thick it is by its settings; along a profile of its own as it comes out.
    radius = try object.ropeRadius ?? made(8).rope.radius
    guard radius > 0 else { throw GeometryFault("\(object.name) has no thickness.") }
    let rope = object.physics?.rope, count = BodyRope.count(length: line.length, radius: radius, asked: rope?.links)
    let (laid, bent) = try made(count, comesApart: rope?.snapsAt != nil), drawn = bent.mesh
    var shown = object
    shown.mesh = try SceneMesh(positions: drawn.positions, normals: drawn.normals, uv: drawn.uv, indices: drawn.indices, inner: drawn.inner)
    shown.transform.scale = stretch
    guard let mesh = isEven ? shown.mesh : shown.scaledMesh() else { throw GeometryFault("\(object.name) is flat: one of its scales is 0.") }
    (self.mesh, isClosed, scale) = (mesh, laid.isClosed, isEven ? size : simd_sign(size))
    // Every ring of the mesh goes with a station of its own; what is between two goes with both, without a kink where it meets the next.
    let each = BodyRope.stations
    weights = zip(bent.links, bent.parts).map { link, part in
      let s = part * Float(each - 1), k = min(Int(s), each - 2), t = s - Float(k)
      return SkinWeight(each * Int(link) + k, each * Int(link) + k + 1, t * t * (3 - 2 * t))
    }
    joints = laid.joints
    for place in BodyRope.stations(through: isEven ? laid.joints : laid.joints.map { $0 * stretch }, isClosed: isClosed) { ways.add(middle: place, turn: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) }
  }

  /// It as solid bodies, where the object is now: that may have been moved, turned and told to be another rope since this was made, as long as its size, its links and whether it can tear are the same.
  public func links(of object: SceneObject) -> BodyRope {
    let place = object.transform.position, turn = object.transform.turn, size = object.transform.scale
    return BodyRope(through: joints.map { place + turn.act(size * $0) }, isClosed: isClosed, radius: radius, settings: object.physics ?? RigidSettings(mass: 1))
  }

  /// The object as it lies now. `rope` are its `links`, `middles` and `turns` are where they are, and `parted` says which of the joints hold no longer.
  public func show(on object: inout SceneObject, _ rope: BodyRope, _ middles: [SIMD4<Float>], _ turns: [SIMD4<Float>], parted: Set<Int> = []) {
    let now = rope.frames(middles, turns, object.transform.turn, parted: parted)
    object.shape = .mesh
    object.mesh = mesh
    object.transform.scale = scale
    let matrices = ways.joints(now.places, now.turns, from: object.transform.position, object.transform.turn, scale)
    object.deformation = VertexMotion(weights: weights, matrices: matrices.withUnsafeBytes { Array($0.bindMemory(to: SkinMatrix.self)) }, paintID: paintID)
  }
}

extension SceneObject {
  /// The step that lays a surface along its curve, and the row that gives the curve. Nil when there is none.
  public var sweep: (step: GeometryNode, line: String)? {
    guard let rows = operations?.graph.rows.filter({ !$0.isOff }), let i = rows.lastIndex(where: { $0.kind == .sweep }), i > 0 else { return nil }
    return (rows[i], rows[i - 1].id)
  }
  /// How far the surface along its curve is from that, in metres, by the settings of the step that makes it. Nil without one, and for a profile that is another object.
  public var ropeRadius: Float? {
    guard let step = sweep?.step else { return nil }
    func number(_ name: String) -> Float { if case .number(let x) = step.value(name) { Float(x) } else { 0 } }
    let size = simd_abs(transform.scale).sum() / 3 * (1 + number("end")) / 2
    return switch step.value("profile") {
    case .text("round"): number("radius") * size
    case .text("box"): (number("width") + number("height")) / 4 * size
    default: nil
    }
  }

  /// The places that the curve it starts with goes through, in its own space. Nil when it does not start with a curve.
  public var curvePoints: [SIMD3<Float>]? {
    guard let source = operations?.graph.rows.first, source.kind == .curve, case .numbers(let x) = source.value("points") else { return nil }
    return stride(from: 0, to: x.count - 2, by: 3).map { SIMD3(Float(x[$0]), Float(x[$0 + 1]), Float(x[$0 + 2])) }
  }

  /// Where in its own space the ends of its rope have to be by what they are tied to, first and last. Nil for an end that is not tied to anything that is there.
  private func tiedEnds(_ objects: [SceneObject]) -> [SIMD3<Float>?] {
    guard let rope = physics?.rope, abs(transform.matrix.determinant) > 1e-30 else { return [nil, nil] }
    return [rope.first, rope.last].map { end in
      guard let end, let at = end.at, let other = objects.first(where: { $0.id == end.target }) else { return nil }
      let p = transform.matrix.inverse * (other.transform.matrix * SIMD4(at, 1))
      return SIMD3(p.x, p.y, p.z)
    }
  }
  /// Says where the ends of its rope are tied to, seen from it: another word means that it has to be laid again.
  func ropeWord(_ objects: [SceneObject]) -> String? {
    let ends = tiedEnds(objects)
    guard ends.contains(where: { $0 != nil }) else { return nil }
    return "rope from \(ends[0].map { "\($0)" } ?? "here") to \(ends[1].map { "\($0)" } ?? "here"), \(physics?.rope?.length ?? 0) m, \(transform.scale)"
  }
  /// How long the curve is with other places that it goes through, in metres.
  private func curveLength(_ points: [SIMD3<Float>], _ objects: [SceneObject]) -> Float? {
    guard let source = operations?.graph.rows.first, let line = sweep?.line else { return nil }
    var other = self
    other.changeOperations { try? $0.graph.set(source.id, "points", .numbers(points.flatMap { [Double($0.x), Double($0.y), Double($0.z)] })) }
    return try? RopeCurve(other.result(GeometryCook(), among: objects, at: line).mesh, stretch: simd_abs(transform.scale)).length
  }
  /// Has the curve that it starts with end where its rope is tied to. One with a length hangs from end to end in the line that its weight gives it. One with a loose end goes along with the other as it
  /// lies, and lies straight out from that when it is to be longer or shorter. Of one that somebody drew, and that is held at both ends, only these move.
  /// Returns whether anything changed: `workOut` calls it, and shows what comes of it.
  @discardableResult public mutating func layRope(among objects: [SceneObject]) -> Bool {
    guard let rope = physics?.rope, let old = curvePoints, old.count > 1, let source = operations?.graph.rows.first, source.value("closed") != .flag(true) else { return false }
    let ends = tiedEnds(objects), last = old.count - 1, isLoose = rope.first == nil || rope.last == nil
    // By which end a loose one goes.
    let byLast = rope.first == nil && rope.last != nil
    var new = old
    if isLoose {
      let shift = byLast ? (ends[1] ?? old[last]) - old[last] : (ends[0] ?? old[0]) - old[0]
      new = old.map { $0 + shift }
    } else {
      (new[0], new[last]) = (ends[0] ?? old[0], ends[1] ?? old[last])
    }
    if let length = rope.length {
      let matrix = transform.matrix, back = matrix.inverse, a = new[0], b = new[last]
      func moved(_ m: simd_float4x4, _ p: SIMD3<Float>) -> SIMD3<Float> { let q = m * SIMD4(p, 1); return SIMD3(q.x, q.y, q.z) }
      let from = moved(matrix, a), to = moved(matrix, b), far = simd_distance(from, to)
      if !isLoose {
        // What is drawn through these places is a little longer or shorter than what hangs there, which one that is nearly straight would show.
        var asked = length
        for _ in 0..<5 {
          new = RopeLine.hanging(from: from, to: to, length: asked, wide: 5 * (ropeRadius ?? 0)).map { moved(back, $0) }
          (new[0], new[new.count - 1]) = (a, b)
          guard length > far, let drawn = curveLength(new, objects), drawn > far, abs(drawn - length) > 2e-5 * length else { break }
          asked = far + (asked - far) * (length - far) / (drawn - far)
        }
      } else if abs((curveLength(new, objects) ?? 0) - length) > 1e-3 * length {
        let way = byLast ? from - to : to - from, whole = (far > 1e-6 ? way / far : [0, -1, 0]) * length
        new = byLast ? [moved(back, to + whole), b] : [a, moved(back, from + whole)]
      }
    }
    let near = 1e-5 * max(1, new.map { simd_abs($0).max() }.max()!)
    guard new.count != old.count || zip(new, old).contains(where: { simd_distance($0, $1) > near }) else { return false }
    changeOperations { try? $0.graph.set(source.id, "points", .numbers(new.flatMap { [Double($0.x), Double($0.y), Double($0.z)] })) }
    return true
  }
}
