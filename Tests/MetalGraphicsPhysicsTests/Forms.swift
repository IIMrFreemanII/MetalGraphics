import Foundation
import simd

@testable import MetalGraphicsPhysics

/// Forms with holes and hollows, as triangles that go round against the clock where they are seen from.
struct Form {
  var positions = [V](), indices = [UInt32]()

  func moved(_ by: V, turned: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) -> Form { Form(positions: positions.map { turned.act($0) + by }, indices: indices) }
  static func + (a: Form, b: Form) -> Form { Form(positions: a.positions + b.positions, indices: a.indices + b.indices.map { $0 + UInt32(a.positions.count) }) }
  /// As a body whose origin is at `at`: one that stands or is moved without a mass, a loose one with it.
  func body(_ at: V = .zero, _ mass: Float = 0, turned: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), cell: Float? = nil, _ more: (inout RigidSettings) -> Void = { _ in }) throws -> RigidBody {
    let shape = mass > 0 ? try ExactShape(loose: positions, indices, cell: cell) : try ExactShape(standing: positions, indices), place = shape.body(at, turned)
    return Scenes.body(.exact(shape), place.position, mass, turned: place.rotation, more)
  }
  /// Its points in the world, where a body with it is.
  func points(_ body: RigidBody, _ pose: RigidPose) -> [V] {
    guard case .exact(let shape) = body.shape else { return [] }
    let place = shape.thing(pose.position, pose.rotation)
    return positions.map { place.rotation.act($0) + place.position }
  }
  mutating func quad(_ a: Int, _ b: Int, _ c: Int, _ d: Int) { for k in [a, b, c, a, c, d] { indices.append(UInt32(k)) } }

  static func box(_ half: V) -> Form {
    var f = Form(positions: (0..<8).map { half * V($0 & 1 == 0 ? -1 : 1, $0 & 2 == 0 ? -1 : 1, $0 & 4 == 0 ? -1 : 1) })
    for q in [(0, 4, 6, 2), (1, 3, 7, 5), (0, 1, 5, 4), (2, 6, 7, 3), (0, 2, 3, 1), (4, 5, 7, 6)] { f.quad(q.0, q.1, q.2, q.3) }
    return f
  }
  /// What a line from the axis y and around it back to its beginning goes over when it turns about that axis: seen from +z with the axis on its left, against the clock.
  static func turned(_ line: [SIMD2<Float>], _ around: Int = 48) -> Form {
    var f = Form()
    for k in 0..<around {
      let a = 2 * .pi * Float(k) / Float(around)
      f.positions += line.map { V($0.x * cos(a), $0.y, -$0.x * sin(a)) }
    }
    let n = line.count
    for k in 0..<around { for i in 0..<n { f.quad(k * n + i, (k + 1) % around * n + i, (k + 1) % around * n + (i + 1) % n, k * n + (i + 1) % n) } }
    return f
  }
  static func ring(_ radius: Float, _ thick: Float, _ around: Int = 48, _ over: Int = 16) -> Form {
    turned((0..<over).map { let a = 2 * .pi * Float($0) / Float(over); return [radius + thick * cos(a), thick * sin(a)] }, around)
  }
  /// Half of a hollow ball, open at the top, with walls of `wall`. Its inside goes down to 0 at the lowest.
  static func bowl(_ inside: Float, _ wall: Float, _ steps: Int = 24, _ around: Int = 48) -> Form {
    var line = [SIMD2<Float>]()
    for k in 0...steps { let a = 0.5 * .pi * Float(k) / Float(steps); line.append([(inside + wall) * max(sin(a), 1e-4), inside - (inside + wall) * cos(a)]) }
    for k in (0...steps).reversed() { let a = 0.5 * .pi * Float(k) / Float(steps); line.append([inside * max(sin(a), 1e-4), inside - inside * cos(a)]) }
    return turned(line, around)
  }
  /// A cup that stands on 0: as wide as `foot` around its axis at the bottom and as `rim` at the top, on the outside.
  static func cup(_ foot: Float, _ rim: Float, _ high: Float, _ wall: Float, _ around: Int = 48) -> Form {
    turned([[1e-4, 0], [foot, 0], [rim, high], [rim - wall, high], [foot - wall, wall], [1e-4, wall]], around)
  }
  /// A sheet over x and z, open at its edges.
  static func sheet(_ size: Float, _ many: Int, _ height: (Float, Float) -> Float = { _, _ in 0 }) -> Form {
    var f = Form()
    for j in 0...many { for i in 0...many {
      let x = size * (Float(i) / Float(many) - 0.5), z = size * (Float(j) / Float(many) - 0.5)
      f.positions.append([x, height(x, z), z])
    } }
    for j in 0..<many { for i in 0..<many { let k = j * (many + 1) + i; f.quad(k, k + many + 1, k + many + 2, k + 1) } }
    return f
  }
  /// Steps that go up along +x, as one closed piece: each `deep` and `high`.
  static func stairs(_ steps: Int, _ deep: Float, _ high: Float, _ wide: Float) -> Form {
    var side: [SIMD2<Float>] = [[0, -high], [deep * Float(steps), -high]]
    for k in (0..<steps).reversed() { side += [[deep * Float(k + 1), high * Float(k)], [deep * Float(k), high * Float(k)]] }
    let n = side.count
    var f = Form(positions: side.map { V($0.x, $0.y, wide / 2) } + side.map { V($0.x, $0.y, -wide / 2) })
    for i in 0..<n { f.quad(i, i + n, (i + 1) % n + n, (i + 1) % n) }
    // The two sides: ears that are cut off one by one.
    var left = Array(0..<n)
    func area(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Float { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
    while left.count > 2 {
      let k = left.indices.first { k in
        let (a, b, c) = (left[(k + left.count - 1) % left.count], left[k], left[(k + 1) % left.count])
        guard area(side[a], side[b], side[c]) > 1e-9 else { return false }
        return !left.contains { p in p != a && p != b && p != c && area(side[a], side[b], side[p]) >= 0 && area(side[b], side[c], side[p]) >= 0 && area(side[c], side[a], side[p]) >= 0 }
      }!
      let (a, b, c) = (left[(k + left.count - 1) % left.count], left[k], left[(k + 1) % left.count])
      for i in [a, b, c] { f.indices.append(UInt32(i)) }
      for i in [a, c, b] { f.indices.append(UInt32(i + n)) }
      left.remove(at: k)
    }
    return f
  }

  /// How much is inside, in m³: below 0 when it looks inward.
  var volume: Float {
    var sum: Float = 0
    for t in stride(from: 0, to: indices.count, by: 3) { sum += dot(positions[Int(indices[t])], cross(positions[Int(indices[t + 1])], positions[Int(indices[t + 2])])) / 6 }
    return sum
  }
  /// How far a place is from the nearest triangle, and whether it is behind that.
  func distance(_ p: V) -> Float {
    var best = Float.infinity, behind = false, steepest: Float = 0
    for t in stride(from: 0, to: indices.count, by: 3) {
      let (a, b, c) = (positions[Int(indices[t])], positions[Int(indices[t + 1])], positions[Int(indices[t + 2])]), n = cross(b - a, c - a)
      guard length(n) > 1e-12 else { continue }
      let q = Self.nearest(p, a, b, c), l = length(p - q), side = dot(p - q, normalize(n))
      // At an edge the one that it is seen from most steeply says which side it is on.
      if l < best - 1e-6 || l < best + 1e-6 && abs(side) > steepest { (best, behind, steepest) = (min(best, l), side < 0, abs(side)) }
    }
    return behind ? -best : best
  }
  static func nearest(_ p: V, _ a: V, _ b: V, _ c: V) -> V {
    let ab = b - a, ac = c - a, ap = p - a, d1 = dot(ab, ap), d2 = dot(ac, ap)
    if d1 <= 0, d2 <= 0 { return a }
    let bp = p - b, d3 = dot(ab, bp), d4 = dot(ac, bp)
    if d3 >= 0, d4 <= d3 { return b }
    let vc = d1 * d4 - d3 * d2
    if vc <= 0, d1 >= 0, d3 <= 0 { return a + d1 / (d1 - d3) * ab }
    let cp = p - c, d5 = dot(ab, cp), d6 = dot(ac, cp)
    if d6 >= 0, d5 <= d6 { return c }
    let vb = d5 * d2 - d1 * d6
    if vb <= 0, d2 >= 0, d6 <= 0 { return a + d2 / (d2 - d6) * ac }
    let va = d3 * d6 - d5 * d4
    if va <= 0, d4 >= d3, d5 >= d6 { return b + (d4 - d3) / ((d4 - d3) + (d5 - d6)) * (c - b) }
    return a + (vb * ab + vc * ac) / (va + vb + vc)
  }
}
