import simd

/// Something that bends as solid things meet it: what goes with one of its joints more than with any other is a limb, an arm or a foot, and keeps its form. The loops are here, where they are fast
/// in debug builds too.
public struct LimbWays: Sendable {
  public struct Limb: Equatable, Sendable {
    public let joint: Int
    /// The middle of the box around its points, and these as they are seen from there, at rest.
    public let middle: SIMD3<Float>
    public let points: [SIMD3<Float>]
  }
  public let limbs: [Limb]
  /// How many go with one mesh, as the people of a crowd do. Each has joints of its own, one after the other.
  public let walkers: Int
  /// One for each limb of each of them.
  public var count: Int { limbs.count * walkers }

  /// `goes` has for each point the joints that it goes with, and `shares` how much with each. A joint with fewer than four points, or with all of them in a plane, is no limb: it has no inside.
  public init(_ points: [SIMD3<Float>], goes: [SIMD4<UInt32>], shares: [SIMD4<Float>], walkers: Int = 1) {
    precondition(goes.count == points.count && shares.count == points.count && walkers > 0)
    self.walkers = walkers
    var own = [UInt32](repeating: 0, count: points.count), most: UInt32 = 0
    for i in points.indices {
      var best = 0
      for k in 1..<4 where shares[i][k] > shares[i][best] { best = k }
      own[i] = goes[i][best]
      most = max(most, own[i])
    }
    let joints = points.isEmpty ? 0 : Int(most) + 1
    var first = [Int](repeating: 0, count: joints + 1)
    for j in own { first[Int(j) + 1] += 1 }
    for j in 0..<joints { first[j + 1] += first[j] }
    var sorted = [SIMD3<Float>](repeating: .zero, count: points.count), next = first
    for i in points.indices {
      let j = Int(own[i])
      sorted[next[j]] = points[i]
      next[j] += 1
    }
    limbs = (0..<joints).compactMap { j in
      let all = sorted[first[j]..<first[j + 1]]
      guard all.count > 3, Self.isSolid(all) else { return nil }
      let low = all.reduce(all.first!) { simd_min($0, $1) }, high = all.reduce(all.first!) { simd_max($0, $1) }, middle = (low + high) / 2
      return Limb(joint: j, middle: middle, points: all.map { $0 - middle })
    }
  }
  /// Whether points lie neither along a line nor in a plane.
  private static func isSolid(_ all: ArraySlice<SIMD3<Float>>) -> Bool {
    let a = all.first!, b = all.max { distance_squared($0, a) < distance_squared($1, a) }!, along = b - a, long = length(along)
    guard long > 1e-6 else { return false }
    let c = all.max { length_squared(cross($0 - a, along)) < length_squared(cross($1 - a, along)) }!, n = cross(c - a, along), wide = length(n)
    guard wide > 1e-3 * long * long else { return false }
    return all.contains { abs(dot($0 - a, n)) > 1e-3 * long * wide }
  }

  /// Where the middles of all limbs are, and how these are turned, one that walks after the other. `matrices` has the joints of all that walk now, column by column, whose last numbers do not count;
  /// what they give is drawn with `scale`, turned by `turn` and put to `place`. The last number of a middle is 1, or 0 where there is no such limb now: its joint is missing or leaves nothing of it.
  public func places(_ matrices: UnsafeBufferPointer<simd_float4x4>, of now: Int = 1, from place: SIMD3<Float>, _ turn: simd_quatf, _ scale: SIMD3<Float>) -> (middles: [SIMD4<Float>], turns: [SIMD4<Float>]) {
    var middles = [SIMD4<Float>](), turns = middles
    middles.reserveCapacity(count)
    turns.reserveCapacity(count)
    let frame = simd_float3x3(turn) * simd_float3x3(diagonal: scale)
    each(matrices, now) { limb, m in
      guard let m, let turned = Self.parts(frame * Self.linear(m)).turn else {
        middles.append(SIMD4(place, 0))
        turns.append(SIMD4(0, 0, 0, 1))
        return
      }
      let to = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z) + Self.linear(m) * limb.middle
      middles.append(SIMD4(place + frame * to, 1))
      turns.append(simd_quatf(turned).normalized.vector)
    }
    return (middles, turns)
  }
  /// The forms of the limbs: their points seen from their middles, stretched as they are before they are turned, and which of these each limb has, in the same order. Stretches are rounded, so that
  /// limbs that are nearly alike share one, as those of a crowd do.
  public func forms(_ matrices: UnsafeBufferPointer<simd_float4x4>, of now: Int = 1, _ scale: SIMD3<Float>) -> (forms: [[SIMD3<Float>]], of: [Int]) {
    struct Form: Hashable { var joint: Int, x, y, z: SIMD3<Float> }
    let frame = simd_float3x3(diagonal: scale)
    var out = [[SIMD3<Float>]](), of = [Int](), known = [Form: Int]()
    of.reserveCapacity(count)
    func rounded(_ v: SIMD3<Float>) -> SIMD3<Float> { (v * 128).rounded(.toNearestOrEven) / 128 + 0 }
    each(matrices, now) { limb, m in
      let stretch = m.map { Self.parts(frame * Self.linear($0)).stretch } ?? frame
      let form = Form(joint: limb.joint, x: rounded(stretch.columns.0), y: rounded(stretch.columns.1), z: rounded(stretch.columns.2))
      if let same = known[form] { return of.append(same) }
      let all = simd_float3x3(form.x, form.y, form.z)
      known[form] = out.count
      of.append(out.count)
      out.append(limb.points.map { all * $0 })
    }
    return (out, of)
  }
  private func each(_ matrices: UnsafeBufferPointer<simd_float4x4>, _ now: Int, _ body: (Limb, simd_float4x4?) -> Void) {
    let joints = now > 0 ? matrices.count / now : 0
    for walker in 0..<walkers { for limb in limbs { body(limb, walker < now && limb.joint < joints ? matrices[walker * joints + limb.joint] : nil) } }
  }
  private static func linear(_ m: simd_float4x4) -> simd_float3x3 {
    simd_float3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z), SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z), SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
  }
  /// A matrix as a stretch and then a turn, which it always is: Newton's way to the nearest turn. A mirror is in the stretch. No turn when it leaves nothing.
  static func parts(_ m: simd_float3x3) -> (turn: simd_float3x3?, stretch: simd_float3x3) {
    let size = max(length(m.columns.0), length(m.columns.1), length(m.columns.2)), det = m.determinant
    guard size > 1e-6, abs(det) > 1e-6 * size * size * size else { return (nil, matrix_identity_float3x3) }
    var turn = (det < 0 ? -1 : 1) / size * m
    for _ in 0..<24 {
      let next = 0.5 * (turn + turn.inverse.transpose), change = next - turn
      turn = next
      if max(length_squared(change.columns.0), length_squared(change.columns.1), length_squared(change.columns.2)) < 1e-12 { break }
    }
    return (turn, turn.transpose * m)
  }
}
