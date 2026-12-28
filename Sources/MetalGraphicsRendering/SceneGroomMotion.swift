import Foundation
import MetalGraphicsHair
import simd

/// The hair of a scene as it moves along the timeline: `HairMotion`, on objects as a pose has them.
///
/// The skin keeps the form that it has at rest, and its heaviest bones carry it: near a bent joint it differs a little from what is drawn. One at a time; it waits for the GPU.
public final class GroomMotion {
  public let motion: HairMotion
  public let order: GroomRoom.Order
  /// What the hair stays out of beside its skin, by the numbers of the objects that `GroomRoom.motion` was given.
  public let beside: [UUID]
  /// Which joints carry the skin. Empty for one that does not bend.
  private let bones: [Int]
  private let hasBody: Bool
  /// So many objects beside the skin can stop hair, and so many bones of the skin do.
  public static let mostBeside = 8, mostBones = 8

  init(_ motion: HairMotion, _ order: GroomRoom.Order, bones: [Int], hasBody: Bool, beside: [UUID]) {
    (self.motion, self.order, self.bones, self.hasBody, self.beside) = (motion, order, bones, hasBody, beside)
  }

  /// Where `points` of the skin are, in the space of the object.
  private func skin(_ points: [UInt32], of object: SceneObject) -> [SIMD3<Float>] {
    let mesh = object.mesh.flatMap { $0.positions.count == order.form.positions.count ? $0 : nil } ?? order.form
    if let bent = object.deformation, bent.walkers == 1, bent.count == mesh.positions.count { return points.map { bent.vertex(Int($0), of: mesh).position } }
    return points.map { mesh.positions[Int($0)] }
  }
  /// Everything where a pose has it. `others` are the posed objects of `beside`, in that order: nil for one that is gone.
  public func pose(_ object: SceneObject, beside others: [SceneObject?]) -> HairPose {
    let place = object.transform.matrix, joints = object.deformation?.joints ?? []
    let own = !hasBody ? [] : bones.isEmpty ? [place] : bones.map { joints.indices.contains($0) ? place * Self.plain(joints[$0]) : place }
    // One that is gone stays out of the way.
    let away = simd_float4x4([1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 1e4, 0, 1])
    return HairPose(skin: skin(motion.hair.led, of: object), place: place, obstacles: own + others.map { $0?.transform.matrix ?? away })
  }
  /// All hair at the tick that `motion` is at, on the object as it is then. One that stands or moves as a whole takes it along. `band` is one of `Groomed.bands`, for that
  /// instead of the hair.
  public func strands(_ object: SceneObject, beside others: [SceneObject?], of band: Groomed.Band? = nil) throws -> HairStrands {
    let bends = object.deformation != nil || object.mesh.map { $0.id != order.form.id } ?? false
    return try motion.strands(pose(object, beside: others), skin: bends ? skin(motion.hair.watched, of: object) : [], of: band)
  }

  /// How it does at the tick that `motion` is at: `strands` of the same moment.
  public func measure(_ strands: HairStrands, _ object: SceneObject, beside others: [SceneObject?]) throws -> HairMeasure {
    try motion.measure(strands, pose(object, beside: others))
  }

  /// A joint's matrix without what it says of inflation.
  private static func plain(_ m: simd_float4x4) -> simd_float4x4 {
    simd_float4x4(SIMD4(m.columns.0.x, m.columns.0.y, m.columns.0.z, 0), SIMD4(m.columns.1.x, m.columns.1.y, m.columns.1.z, 0),
                  SIMD4(m.columns.2.x, m.columns.2.y, m.columns.2.z, 0), SIMD4(m.columns.3.x, m.columns.3.y, m.columns.3.z, 1))
  }
}

extension GroomRoom {
  /// What moves `hair` along a timeline. `object` is where a pose has it when that begins, `others` are what stops the hair beside it: at most `GroomMotion.mostBeside`.
  /// Nil when nothing in its graph moves it.
  public func motion(_ hair: Groomed, _ order: Order, on object: SceneObject, beside others: [SceneObject] = []) throws -> GroomMotion? {
    guard hair.moves else { return nil }
    let form = try skin(order.form), low = hair.strands.low, high = hair.strands.high, reach = simd_reduce_max(high - low) + hair.lengths.z
    let corners = order.form.positions.reduce((SIMD3<Float>(repeating: .infinity), SIMD3<Float>(repeating: -.infinity))) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
    // As far as the hair can get, and no further than the skin goes.
    let body = form.solid.body(around: simd_max(low - reach, corners.0 - 0.02), simd_min(high + reach, corners.1 + 0.02))
    var obstacles = [HairObstacle](), bones = [Int]()
    if let body {
      if let bent = object.deformation, bent.walkers == 1, bent.count == order.form.positions.count {
        let shares = Self.shares(bent, order.form, corners)
        bones = shares.map(\.bone)
        obstacles = shares.map { HairObstacle(body, share: $0.share) }
      } else { obstacles = [HairObstacle(body)] }
    }
    let own = obstacles.count
    var beside = [UUID]()
    for other in others.prefix(GroomMotion.mostBeside) {
      guard let mesh = Order.surface(of: other) else { continue }
      let low = mesh.positions.reduce(SIMD3<Float>(repeating: .infinity)) { simd_min($0, $1) }, high = mesh.positions.reduce(SIMD3<Float>(repeating: -.infinity)) { simd_max($0, $1) }
      guard let body = try skin(mesh).solid.body(around: low - 0.02, high + 0.02) else { continue }
      obstacles.append(HairObstacle(body))
      beside.append(other.id)
    }
    guard let motion = HairMotion(hair, by: maker, place: object.transform.matrix, obstacles: obstacles, bones: own) else { return nil }
    return GroomMotion(motion, order, bones: bones, hasBody: own > 0, beside: beside)
  }

  /// How much of the skin's surroundings goes with each of its heaviest joints, on a coarse grid.
  private static func shares(_ bent: VertexMotion, _ form: SceneMesh, _ box: (low: SIMD3<Float>, high: SIMD3<Float>)) -> [(bone: Int, share: HairObstacle.Share)] {
    let (joints, factors, _) = bent.skin
    var weight = [Float](repeating: 0, count: bent.joints.count)
    for i in joints.indices { for k in 0..<4 where factors[i][k] > 0 { weight[Int(joints[i][k])] += factors[i][k] } }
    let bones = weight.indices.filter { weight[$0] > 0 }.sorted { weight[$0] > weight[$1] }.prefix(GroomMotion.mostBones), known = Dictionary(uniqueKeysWithValues: bones.enumerated().map { ($1, $0) })
    let n = 32, cell = simd_reduce_max(box.high - box.low) * 1.1 / Float(n - 1), origin = 0.5 * (box.low + box.high) - 0.5 * cell * Float(n - 1), count = bones.count
    // The mean of the points in each cell, and from there on outwards what the cells beside it have.
    var values = [Float](repeating: 0, count: n * n * n * count), sums = [Float](repeating: 0, count: n * n * n)
    for (i, p) in form.positions.enumerated() {
      let c = SIMD3<Int>(((p - origin) / cell).rounded(.toNearestOrEven)), at = c.x + n * (c.y + n * c.z)
      for k in 0..<4 where factors[i][k] > 0 {
        guard let bone = known[Int(joints[i][k])] else { continue }
        values[at * count + bone] += factors[i][k]
        sums[at] += factors[i][k]
      }
    }
    for at in sums.indices where sums[at] > 0 { for b in 0..<count { values[at * count + b] /= sums[at] } }
    var filled = sums.map { $0 > 0 }
    func spread(all: Bool) {
      let (old, was) = (values, filled)
      for z in 0..<n { for y in 0..<n { for x in 0..<n {
        let at = x + n * (y + n * z)
        guard all || !was[at] else { continue }
        var sum = [Float](repeating: 0, count: count), parts: Float = 0
        for (beside, inside) in [(at - 1, x > 0), (at + 1, x < n - 1), (at - n, y > 0), (at + n, y < n - 1), (at - n * n, z > 0), (at + n * n, z < n - 1), (at, true)] where inside && was[beside] {
          for b in 0..<count { sum[b] += old[beside * count + b] }
          parts += 1
        }
        guard parts > 0 else { continue }
        for b in 0..<count { values[at * count + b] = sum[b] / parts }
        filled[at] = true
      } } }
    }
    while filled.contains(false) { spread(all: false) }
    for _ in 0..<2 { spread(all: true) }
    return bones.enumerated().map { b, bone in
      (bone, HairObstacle.Share(origin: origin, cell: cell, count: [n, n, n], values: sums.indices.map { values[$0 * count + b] }))
    }
  }
}
