import simd
@testable import MetalGraphicsPhysics

/// Closed cloths for the tests. All their triangles look outwards.
enum Balloons {
  typealias Mesh = (points: [V], triangles: [SIMD3<UInt32>])
  /// What a shape makes of triangles whose corners it has in the same place: these become one.
  private static func sewn(_ triangles: [[V]], _ place: (V) -> V) -> Mesh {
    var numbers = [SIMD3<Int32>: UInt32](), points = [V](), all = [SIMD3<UInt32>]()
    for t in triangles {
      let c = t.map { p -> UInt32 in
        let key = SIMD3<Int32>((p * 1e5).rounded(.toNearestOrAwayFromZero))
        if let k = numbers[key] { return k }
        numbers[key] = UInt32(points.count)
        points.append(place(p))
        return UInt32(points.count - 1)
      }
      all.append([c[0], c[1], c[2]])
    }
    return (points, all)
  }
  /// A ball whose triangles are all about as large: each side of a body with twenty of them is cut into `n` parts.
  static func ball(_ radius: Float, _ n: Int, at middle: V = .zero) -> Mesh {
    let g = (1 + Float(5).squareRoot()) / 2
    let corners: [V] = [[-1, g, 0], [1, g, 0], [-1, -g, 0], [1, -g, 0], [0, -1, g], [0, 1, g], [0, -1, -g], [0, 1, -g], [g, 0, -1], [g, 0, 1], [-g, 0, -1], [-g, 0, 1]].map { normalize($0) }
    let sides = [[0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11], [1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8], [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9], [4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1]]
    var all = [[V]]()
    for s in sides {
      let a = corners[s[0]], b = corners[s[1]], c = corners[s[2]]
      func at(_ i: Int, _ j: Int) -> V { a + (b - a) * (Float(i) / Float(n)) + (c - a) * (Float(j) / Float(n)) }
      for i in 0..<n {
        for j in 0..<n - i {
          all.append([at(i, j), at(i + 1, j), at(i, j + 1)])
          if i + j < n - 1 { all.append([at(i + 1, j), at(i + 1, j + 1), at(i, j + 1)]) }
        }
      }
    }
    return sewn(all) { middle + radius * normalize($0) }
  }
  /// Two round sheets of foil on each other, sewn together all around: `rings` of triangles from the middle out.
  static func foil(_ radius: Float, _ rings: Int, apart: Float = 0.004) -> Mesh {
    func at(_ k: Int, _ i: Int) -> SIMD2<Float> {
      guard k > 0 else { return .zero }
      let a = 2 * .pi * Float(i % (6 * k)) / Float(6 * k)
      return [cos(a), sin(a)] * (Float(k) / Float(rings))
    }
    var flat = [[SIMD2<Float>]]()
    for k in 1...rings {
      for side in 0..<6 {
        for i in 0..<k {
          let out = side * k + i, own = side * (k - 1) + i
          flat.append([at(k, out), at(k, out + 1), at(k - 1, own)])
          if i < k - 1 { flat.append([at(k - 1, own), at(k, out + 1), at(k - 1, own + 1)]) }
        }
      }
    }
    func lifted(_ p: SIMD2<Float>, _ side: Float) -> V { [p.x, side * (1 - length_squared(p) > 1e-4 ? 1 : 0), -p.y] }
    let all = flat.map { t in t.map { lifted($0, 1) } } + flat.map { t in [t[0], t[2], t[1]].map { lifted($0, -1) } }
    return sewn(all) { [radius * $0.x, $0.y * apart / 2 * max(0, 1 - $0.x * $0.x - $0.z * $0.z), radius * $0.z] }
  }
  /// Two sheets on each other, sewn together all around.
  static func cushion(_ wide: Float, _ long: Float, _ gap: Float, apart: Float = 0.004, at middle: V = .zero) -> Mesh {
    let sheet = Cloths.sheet(wide, long, gap, even: true) { [$0, 0, -$1] }
    func side(_ p: V, _ way: Float) -> V { abs(abs(p.x) - wide / 2) < 1e-5 || abs(abs(p.z) - long / 2) < 1e-5 ? p : [p.x, way, p.z] }
    let all = sheet.triangles.map { t in [t.x, t.y, t.z].map { side(sheet.points[Int($0)], 1) } } + sheet.triangles.map { t in [t.x, t.z, t.y].map { side(sheet.points[Int($0)], -1) } }
    return sewn(all) { p in middle + [p.x, p.y * apart / 2 * min(1, 20 * (0.5 - abs(p.x) / wide)) * min(1, 20 * (0.5 - abs(p.z) / long)), p.z] }
  }
  static func room(_ x: [V], _ mesh: Mesh) -> Float { Float(ClothGas.room(mesh.triangles.map { SIMD3(Int($0.x), Int($0.y), Int($0.z)) }) { x[$0] }) }
  static func blown(_ mesh: Mesh, _ settings: ClothSettings, _ gas: ClothGas, settles: Int = 0, pins: [ClothPin] = [], speed: V? = nil) -> BodyCloth {
    BodyCloth(points: mesh.points, triangles: mesh.triangles, speeds: speed.map { Array(repeating: $0, count: mesh.points.count) }, settings: settings, pins: pins, settles: settles, gas: gas)
  }
}
