import Foundation
import simd

/// Where something that has a solver of its own may touch bodies by itself on the way from a tick to the next, as a car does with a wheel: within a disc around `place` across `axle`, which
/// reaches `half` to both sides. In metres.
public struct BodyReach: Equatable, Sendable {
  public var place, axle: SIMD3<Double>, radius, half: Double
  public init(_ place: SIMD3<Double>, axle: SIMD3<Double>, radius: Double, half: Double) { (self.place, self.axle, self.radius, self.half) = (place, axle, radius, half) }
}

/// A body near such a place, as it goes at the start of that tick.
public struct BodyNear: Equatable, Sendable {
  /// Its number, and how it goes, with its own axes.
  public var body: Int, motion: BodyMotion
  /// What answers when it is pushed, in kilograms, and in kg·m² around its own axes: itself, or all that it is held together with. 0 for what stands, for what goes its way whatever pushes it, and
  /// for what is only there because something nearer lies on it.
  public var mass: Double, inertia: SIMD3<Double>
  public var friction: Double
}

/// What something that has a solver of its own pushes a body with in a tick, spread evenly over that: N·s, and N·m·s about the body's centre of mass.
public struct BodyShove: Equatable, Sendable {
  public var body: Int, impulse, twist: SIMD3<Double>
  public init(_ body: Int, impulse: SIMD3<Double>, twist: SIMD3<Double> = .zero) { (self.body, self.impulse, self.twist) = (body, impulse, twist) }
}

extension GuestSolver {
  public func reaches(at tick: Int) throws -> [BodyReach] { [] }
  public func pushes(from tick: Int, near: [BodyNear]) throws -> [BodyShove] { [] }
}

/// Finds bodies near some places, as they are at one tick, on the processor: there are few such places.
struct BodySearch {
  let input: BodyInput
  /// Four rows for each body, as the shaders have them (Shaders/Bodies.h).
  let rows: UnsafePointer<R4>
  let wholes: BodyWholes?
  /// Against gravity.
  let up: SIMD3<Double>
  /// So many near each place, the nearest ones, and so many in all that those lie on.
  static let most = 32, under = 96
  /// What lies closer to something than this lies on it.
  private static let close: Float = 0.005

  private typealias Box = (middle: R3, axes: float3x3, half: R3)
  private func xyz(_ v: R4) -> R3 { R3(v.x, v.y, v.z) }
  private func box(_ i: Int) -> Box {
    let size = xyz(input.dims[i]), kind = input.tags[i].x
    return (xyz(rows[i]), float3x3(simd_quatf(vector: rows[input.count + i])), kind == 1 ? R3(repeating: size.x) : kind == 2 ? R3(size.x, size.x + size.y, size.x) : size)
  }
  /// How far two are apart along the ways in which one of them has a side, or from middle to middle: at least that far. Below 0 when they may touch.
  private func apart(_ a: Box, _ b: Box) -> Float {
    let away = b.middle - a.middle, far = length(away)
    var most = -Float.infinity
    func look(_ n: R3) {
      let one = a.half.x * abs(dot(n, a.axes[0])) + a.half.y * abs(dot(n, a.axes[1])) + a.half.z * abs(dot(n, a.axes[2]))
      let two = b.half.x * abs(dot(n, b.axes[0])) + b.half.y * abs(dot(n, b.axes[1])) + b.half.z * abs(dot(n, b.axes[2]))
      most = max(most, abs(dot(n, away)) - one - two)
    }
    for k in 0..<3 { look(a.axes[k]); look(b.axes[k]) }
    if far > 1e-6 { look(away / far) }
    return most
  }
  private func apart(_ disc: (place: R3, axle: R3, radius: Float, half: Float), _ b: Box) -> Float {
    let away = b.middle - disc.place, far = length(away)
    var most = -Float.infinity
    func look(_ n: R3) {
      let along = dot(n, disc.axle), one = disc.radius * max(0, 1 - along * along).squareRoot() + disc.half * abs(along)
      let two = b.half.x * abs(dot(n, b.axes[0])) + b.half.y * abs(dot(n, b.axes[1])) + b.half.z * abs(dot(n, b.axes[2]))
      most = max(most, abs(dot(n, away)) - one - two)
    }
    for k in 0..<3 { look(b.axes[k]) }
    look(disc.axle)
    if far > 1e-6 { look(away / far) }
    // From its middle straight to the box: that is what tells most where the box is small.
    let own = b.axes.transpose * -away, side = own - simd_clamp(own, -b.half, b.half), off = length(side)
    if off > 1e-6 { look(b.axes * (side / off)) }
    return most
  }

  /// What is near these, in the order of the numbers, and after it all what that lies on or touches. None of `out`.
  func near(_ reaches: [BodyReach], but out: Set<Int>) -> [BodyNear] {
    let n = input.count, first = input.first
    var found = Set<Int>()
    for r in reaches {
      let disc = (place: R3(r.place), axle: R3(normalize(r.axle)), radius: Float(r.radius), half: Float(r.half)), all = length(R3(disc.radius, disc.half, 0))
      var here = [(body: Int, gap: Float)]()
      for i in 0..<first {
        let away = xyz(rows[i]) - disc.place, reach = input.dims[n + i].w + all
        guard length_squared(away) <= reach * reach, input.tags[i].x != 0 else { continue }
        let gap = apart(disc, box(i))
        if gap <= 0, !out.contains(i) { here.append((i, gap)) }
      }
      for i in input.lists[..<input.planes].map(Int.init) where !out.contains(i) {
        let normal = simd_quatf(vector: rows[n + i]).act(R3(0, 1, 0)), along = dot(normal, disc.axle)
        let gap = dot(normal, disc.place - xyz(rows[i])) - disc.radius * max(0, 1 - along * along).squareRoot() - disc.half * abs(along)
        if gap <= 0 { here.append((i, gap)) }
      }
      if here.count > Self.most { here.sort { ($0.gap, $0.body) < ($1.gap, $1.body) } }
      found.formUnion(here.prefix(Self.most).map(\.body))
    }
    guard !found.isEmpty else { return [] }
    let near = found.sorted().map { i in
      let (mass, inertia) = answers(i)
      return told(i, mass, inertia)
    }
    // Only what gives way asks for something that holds it.
    let loose = near.filter { $0.mass > 0 }.map { (box: box($0.body), reach: input.dims[n + $0.body].w) }
    guard !loose.isEmpty else { return near }
    var low = R3(repeating: .infinity), high = -low
    for l in loose { (low, high) = (simd_min(low, l.box.middle - l.reach), simd_max(high, l.box.middle + l.reach)) }
    var under = [(body: Int, gap: Float)]()
    for i in 0..<first {
      let x = xyz(rows[i]), reach = input.dims[n + i].w + Self.close
      guard all(x + reach .>= low), all(x - reach .<= high), input.tags[i].x != 0, !found.contains(i), !out.contains(i) else { continue }
      var gap = Float.infinity, mine: Box?
      for l in loose where length_squared(l.box.middle - x) <= (l.reach + reach) * (l.reach + reach) {
        if mine == nil { mine = box(i) }
        gap = min(gap, apart(l.box, mine!))
      }
      if gap <= Self.close { under.append((i, gap)) }
    }
    for i in input.lists[..<input.planes].map(Int.init) where !found.contains(i) && !out.contains(i) {
      let normal = simd_quatf(vector: rows[n + i]).act(R3(0, 1, 0)), plane = dot(normal, xyz(rows[i]))
      if loose.contains(where: { dot(normal, $0.box.middle) - plane < $0.reach + Self.close }) { under.append((i, -Float.infinity)) }
    }
    if under.count > Self.under { under.sort { ($0.gap, $0.body) < ($1.gap, $1.body) } }
    return near + under.prefix(Self.under).map(\.body).sorted().map { told($0, 0, .zero) }
  }
  private func told(_ i: Int, _ mass: Double, _ inertia: SIMD3<Double>) -> BodyNear {
    let n = input.count, q = simd_normalize(simd_quatd(vector: SIMD4(rows[n + i])))
    return BodyNear(body: i, motion: BodyMotion(SIMD3(xyz(rows[i])), q, speed: SIMD3(xyz(rows[2 * n + i])), spin: SIMD3(xyz(rows[3 * n + i]))), mass: mass, inertia: inertia, friction: Double(rows[2 * n + i].w))
  }
  /// What moves when a body is pushed at its middle, up or down, and turned.
  private func answers(_ i: Int) -> (mass: Double, inertia: SIMD3<Double>) {
    let n = input.count, own = 1 / SIMD3<Double>(xyz(input.dims[n + i]))
    guard rows[i].w < 0 else { return rows[i].w > 0 ? (1 / Double(rows[i].w), own) : (0, .zero) }
    let knot = Int(input.dims[4 * n + i].w) - 1, owner: Int, inertia: SIMD3<Double>
    if knot >= 0, let wholes {
      owner = Int(wholes.owners[knot])
      guard owner >= input.first, let whole = wholes.wholes[owner - wholes.input.base] else { return (0, .zero) }
      inertia = SIMD3(whole.inertia)
    } else {
      owner = Int(input.dims[2 * n + i].w)
      inertia = 1 / SIMD3(xyz(input.dims[n + owner]))
    }
    guard rows[owner].w > 0 else { return (0, .zero) }
    let turn = simd_quatd(vector: SIMD4(rows[n + owner])).normalized, arm = cross(SIMD3<Double>(xyz(rows[i])) - SIMD3<Double>(xyz(rows[owner])), up), around = turn.inverse.act(arm)
    let mine = simd_double3x3(turn.inverse * simd_quatd(vector: SIMD4(rows[n + i])).normalized)
    func hard(_ k: Int) -> Double { let u = mine[k]; return dot(inertia, u * u) }
    return (1 / (Double(rows[owner].w) + dot(around, around / inertia)), SIMD3(hard(0), hard(1), hard(2)))
  }
}
