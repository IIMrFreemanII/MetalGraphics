import Foundation
import simd

/// Negative inside. The evaluator is transient. Only an extracted surface
/// or a built-in parameter recipe crosses the document boundary.
public struct SignedVolume: Sendable {
  public typealias V = SIMD3<Float>
  public let sample: @Sendable (V) -> Float
  public init(_ field: @escaping @Sendable (V) -> Float) { sample = field }
  public static func sphere(_ p: V, radius: Float) -> Self { Self { distance($0, p) - radius } }
  public static func capsule(_ a: V, _ b: V, radius: Float) -> Self {
    let delta = b - a
    return Self { p in
      let t = min(
        Float(1), max(Float(0), dot(p - a, delta) / max(Float(1e-12), length_squared(delta))))
      return length(p - a - delta * t) - radius
    }
  }
  public func union(_ other: Self, blend: Float = 0) -> Self {
    Self { p in
      let a = sample(p)
      let b = other.sample(p)
      let h = max(0, blend - abs(a - b))
      return min(a, b) - h * h / (4 * max(blend, 1e-8))
    }
  }
  public func subtract(_ other: Self) -> Self { Self { max(sample($0), -other.sample($0)) } }
  public func intersect(_ other: Self) -> Self { Self { max(sample($0), other.sample($0)) } }
  /// Surface nets. One vertex per sign-changing cell. Each crossing through
  /// a grid edge joins the four adjacent cells in outward order. Where two walls meet along a line within
  /// a cell, everything is made of finer, uneven triangles instead; `settled` moves the nearer wall out of
  /// the way there, by less than a cell, and keeps the even ones.
  public func remesh(minimum: V, maximum: V, resolution n: Int, settled: Bool = false) throws -> SurfaceModel {
    guard (4...128).contains(n), (maximum - minimum).min() > 0, length(maximum - minimum).isFinite
    else { throw GeometryInputError.points }
    let size = n + 1
    let plane = size * size
    let step = (maximum - minimum) / Float(n)
    let strides = [1, size, plane]
    let corner = [0, 1, size, size + 1, plane, plane + 1, plane + size, plane + size + 1]
    let direction: [V] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
    var values = [Float](repeating: 0, count: plane * size)
    var index = [Int](repeating: -1, count: plane * size)
    // The field is what takes the time: each layer of it on a core of its own.
    var faults = [GeometryInputError?](repeating: nil, count: size)
    values.withUnsafeMutableBufferPointer { values in
      faults.withUnsafeMutableBufferPointer { faults in
        nonisolated(unsafe) let values = values, faults = faults
        DispatchQueue.concurrentPerform(iterations: size) { z in
          for y in 0...n {
            for x in 0...n {
              let value = sample(minimum + V(Float(x), Float(y), Float(z)) * step)
              guard value.isFinite else { faults[z] = .points; return }
              if value <= 0 && (x == 0 || y == 0 || z == 0 || x == n || y == n || z == n) { faults[z] = .topology; return }
              values[x + y * size + z * plane] = abs(value) < 1e-7 ? 1e-7 : value
            }
          }
        }
      }
    }
    if let fault = faults.lazy.compactMap({ $0 }).first { throw fault }
    if settled {
      // A square of the grid with its corners in and out in turns belongs to two walls at once.
      var again = true, rounds = 0
      while again, rounds < 16 {
        again = false
        rounds += 1
        for z in 1..<n {
          for y in 1..<n {
            for x in 1..<n {
              let i = x + y * size + z * plane
              for d in 0..<3 {
                let u = strides[(d + 1) % 3], v = strides[(d + 2) % 3], inside = values[i] < 0
                if (values[i + u + v] < 0) != inside || (values[i + u] < 0) == inside || (values[i + v] < 0) == inside { continue }
                // Only a place that is outside becomes solid, so that this comes to an end.
                let pair = inside ? (i + u, i + v) : (i, i + u + v)
                let k = values[pair.0] < values[pair.1] ? pair.0 : pair.1
                values[k] = -1e-7
                again = true
              }
            }
          }
        }
      }
    }
    var points = [V]()
    var faces = [[Int]]()
    for z in 0..<n {
      for y in 0..<n {
        for x in 0..<n {
          let i = x + y * size + z * plane
          let inside = values[i] < 0
          if !corner.contains(where: { (values[i + $0] < 0) != inside }) { continue }
          var sum = V.zero
          var hits: Float = 0
          for c in 0..<8 {
            for d in 0..<3 where c & (1 << d) == 0 {
              let a = values[i + corner[c]]
              let b = values[i + corner[c] + strides[d]]
              if (a < 0) == (b < 0) { continue }
              let base = V(Float(c & 1), Float(c >> 1 & 1), Float(c >> 2 & 1))
              let t: Float = min(0.999, max(0.001, a / (a - b)))
              sum += base + direction[d] * t
              hits += 1
            }
          }
          index[i] = points.count
          points.append(minimum + (V(Float(x), Float(y), Float(z)) + sum / hits) * step)
          for d in 0..<3 where (values[i + strides[d]] < 0) != inside {
            let u = strides[(d + 1) % 3]
            let v = strides[(d + 2) % 3]
            guard i >= u + v else { throw GeometryInputError.topology }
            let face = [index[i], index[i - u], index[i - u - v], index[i - v]]
            faces.append(inside ? face : Array(face.reversed()))
          }
        }
      }
    }
    if let result = try? SurfaceModel(.init(points: points, primitives: faces)) { return result }
    // A checkerboard sign pattern can give a dual edge four owners.
    // Resolve ambiguous cells with a consistent tetrahedral decomposition.
    points = []
    faces = []
    var cache = [ModelEdge: Int]()
    func xyz(_ i: Int) -> V { V(Float(i % size), Float(i / size % size), Float(i / plane)) }
    func interpolate(_ a: Int, _ b: Int) -> Int {
      let edge = ModelEdge(a, b)
      if let found = cache[edge] { return found }
      let t = min(Float(0.999), max(Float(0.001), values[a] / (values[a] - values[b])))
      let v = xyz(a) + (xyz(b) - xyz(a)) * t
      cache[edge] = points.count
      points.append(minimum + v * step)
      return points.count - 1
    }
    let templates = [
      [0, 1, 3, 7], [0, 3, 2, 7], [0, 2, 6, 7], [0, 6, 4, 7], [0, 4, 5, 7], [0, 5, 1, 7],
    ]
    for z in 0..<n {
      for y in 0..<n {
        for x in 0..<n {
          let i = x + y * size + z * plane
          if index[i] < 0 { continue }
          for tetra in templates {
            let keys = tetra.map { i + corner[$0] }
            let a = keys.filter { values[$0] < 0 }
            let b = keys.filter { values[$0] > 0 }
            if a.isEmpty || b.isEmpty { continue }
            var v = [Int]()
            if a.count == 2 {
              v = [
                interpolate(a[0], b[0]), interpolate(a[0], b[1]), interpolate(a[1], b[1]),
                interpolate(a[1], b[0]),
              ]
            } else if a.count == 1 {
              v = b.map { interpolate(a[0], $0) }
            } else {
              v = a.map { interpolate($0, b[0]) }
            }
            let normal = cross(points[v[1]] - points[v[0]], points[v[2]] - points[v[0]])
            if dot(normal, (xyz(b[0]) - xyz(a[0])) * step) < 0 { v.reverse() }
            for j in 2..<v.count { faces.append([v[0], v[j - 1], v[j]]) }
          }
        }
      }
    }
    return try SurfaceModel(.init(points: points, primitives: faces))
  }
}
