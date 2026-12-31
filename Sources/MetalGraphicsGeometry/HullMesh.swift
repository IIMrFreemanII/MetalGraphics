import Dispatch
import simd

/// The hull around points, in triangles that look outwards. It is closed, and none of its triangles is without an area. Nil for points in a plane, which have none.
public struct HullMesh: Sendable {
  public private(set) var corners: [SIMD3<Float>] = [], indices: [UInt32] = []

  /// Of points that lie closer together than a few thousandths of a whole only some become corners: nothing stands out of it by more than a four-thousandth of its size.
  public init?(_ points: [SIMD3<Float>]) {
    guard let first = points.first else { return nil }
    let low = points.reduce(first) { simd_min($0, $1) }, high = points.reduce(first) { simd_max($0, $1) }, size = Double((high - low).max())
    guard size > 0, size.isFinite else { return nil }
    let unit = size / Growing.steps, all = points.map { ((V($0) - V(low)) / unit).rounded(.toNearestOrAwayFromZero) }
    guard var hull = Growing(all.count > 500 ? Self.outermost(all, 500) : all) else { return nil }
    // Whatever still stands out of it is taken in, what is farthest before each triangle first.
    for _ in 0..<12 {
      let out = hull.standingOut(all, by: Growing.steps / 4000)
      if out.isEmpty { break }
      for p in out { hull.add(p) }
    }
    var number = [Int: UInt32]()
    for face in hull.faces {
      for i in [face.a, face.b, face.c] {
        if number[i] == nil {
          number[i] = UInt32(corners.count)
          corners.append(SIMD3<Float>(V(low) + hull.x[i] * unit))
        }
        indices.append(number[i]!)
      }
    }
  }

  /// Whole numbers, up to `Growing.steps`: with these it is known exactly on which side of a plane a point is, so that nothing can come out open or inside out.
  private typealias V = SIMD3<Double>
  private struct Face {
    let a, b, c: Int, way: V, far, size: Double
    init(_ a: Int, _ b: Int, _ c: Int, _ x: [V]) {
      (self.a, self.b, self.c, way) = (a, b, c, cross(x[b] - x[a], x[c] - x[a]))
      (far, size) = (dot(way, x[a]), length(way))
    }
  }
  private struct Growing {
    static let steps = 32_768.0
    var x: [V], faces: [Face]

    init?(_ points: [V]) {
      var known = Set<SIMD3<Double>>()
      let all = points.filter { known.insert($0).inserted }
      // As large a body as there is without looking at all of them.
      func farthest(_ far: (V) -> Double) -> V { all.max { far($0) < far($1) }! }
      let a = farthest { length_squared($0 - all[0]) }, b = farthest { length_squared($0 - a) }, c = farthest { length_squared(cross($0 - a, b - a)) }
      let out = cross(b - a, c - a), d = farthest { abs(dot($0 - a, out)) }, tall = dot(d - a, out)
      guard length(out) > 1e-4 * length_squared(b - a), abs(tall) > 1e-4 * length(b - a) * length(out) else { return nil }
      x = tall < 0 ? [a, b, c, d] : [a, c, b, d]
      faces = [Face(0, 1, 2, x), Face(0, 3, 1, x), Face(1, 3, 2, x), Face(2, 3, 0, x)]
      for p in all { add(p) }
    }
    mutating func add(_ p: V) {
      var seen = [Int]()
      for k in faces.indices where dot(faces[k].way, p) > faces[k].far { seen.append(k) }
      guard !seen.isEmpty else { return }
      let sides = seen.flatMap { (k: Int) -> [SIMD2<Int>] in [[faces[k].a, faces[k].b], [faces[k].b, faces[k].c], [faces[k].c, faces[k].a]] }, all = Set(sides)
      for k in seen.reversed() {
        faces.swapAt(k, faces.count - 1)
        faces.removeLast()
      }
      // What it sees goes, and it is joined to the rim of the hole.
      x.append(p)
      for side in sides where !all.contains([side.y, side.x]) { faces.append(Face(side.x, side.y, x.count - 1, x)) }
    }
    /// The farthest of the points before each triangle, of those that are at least so far before one.
    func standingOut(_ points: [V], by least: Double) -> [V] {
      let part = 1024, parts = (points.count + part - 1) / part
      nonisolated(unsafe) let found = UnsafeMutablePointer<(face: Int, far: Double)>.allocate(capacity: points.count)
      defer { found.deallocate() }
      DispatchQueue.concurrentPerform(iterations: parts) { n in
        for i in n * part..<min(points.count, (n + 1) * part) {
          var most = least, best = -1
          for k in faces.indices {
            let far = (dot(faces[k].way, points[i]) - faces[k].far) / faces[k].size
            if far > most { (most, best) = (far, k) }
          }
          found[i] = (best, most)
        }
      }
      var farthest = [Int](repeating: -1, count: faces.count)
      for i in points.indices where found[i].face >= 0 {
        let k = found[i].face
        if farthest[k] < 0 || found[i].far > found[farthest[k]].far { farthest[k] = i }
      }
      return farthest.filter { $0 >= 0 }.map { points[$0] }
    }
  }
  /// Those that lie farthest out along so many ways, evenly spread.
  private static func outermost(_ points: [V], _ count: Int) -> [V] {
    (0..<count).map { i in
      let y = 1 - (2 * Double(i) + 1) / Double(count), r = (1 - y * y).squareRoot(), turn = Double(i) * 2.399963, way = V(cos(turn) * r, y, sin(turn) * r)
      var most = -Double.infinity, best = points[0]
      for p in points {
        let far = dot(p, way)
        if far > most { (most, best) = (far, p) }
      }
      return best
    }
  }
}
