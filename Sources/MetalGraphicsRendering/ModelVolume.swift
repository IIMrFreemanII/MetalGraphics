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

extension SignedVolume {
  /// How two volumes meet. The size is how far from their crossing the join begins on each of them,
  /// measured where they meet at a right angle. Further away both keep their own surface.
  public enum Join: Sendable {
    case sharp
    /// Soft, with curvature that starts from nothing at both ends: reflections run on evenly.
    /// `union(_:blend:)` reaches as far, but its curvature jumps there.
    case smooth(Float)
    /// A quarter circle of this radius.
    case round(Float)
    /// A flat cut across the corner.
    case chamfer(Float)

    /// The lower of two distances, joined.
    func lower(_ a: Float, _ b: Float) -> Float {
      let least = min(a, b)
      switch self {
      case .smooth(let size) where size > 0:
        let h = max(0, 1 - abs(a - b) / size)
        return least - h * h * h * (4 - h) * size / 16
      case .round(let r) where r > 0:
        return max(r, least) - length(simd_max(SIMD2(r - a, r - b), .zero))
      case .chamfer(let size) where size > 0:
        return min(least, (a + b - size) * Float(0.5).squareRoot())
      default: return least
      }
    }
  }

  public func union(_ other: Self, _ join: Join) -> Self {
    Self { join.lower(sample($0), other.sample($0)) }
  }
  public func subtract(_ other: Self, _ join: Join = .sharp) -> Self {
    Self { -join.lower(-sample($0), other.sample($0)) }
  }
  public func intersect(_ other: Self, _ join: Join = .sharp) -> Self {
    Self { -join.lower(-sample($0), -other.sample($0)) }
  }

  /// Grown by `distance`, or shrunk by a negative one. Exact as far as the distances are: inside a
  /// union, and outside a cut, they are only a lower bound.
  public func offset(_ distance: Float) -> Self { Self { sample($0) - distance } }

  /// A wall of this thickness inside the surface, which stays where it is.
  public func shell(_ thickness: Float) -> Self {
    Self {
      let d = sample($0)
      return max(d, -d - thickness)
    }
  }

  /// A round bar along a line, for grooves and ribs.
  public static func tube(_ line: [V], radius: Float) -> Self {
    guard let first = line.first else { return Self { _ in .infinity } }
    guard line.count > 1 else { return sphere(first, radius: radius) }
    let bars = zip(line, line.dropFirst()).map { capsule($0, $1, radius: radius) }
    return Self { p in bars.reduce(Float.infinity) { min($0, $1.sample(p)) } }
  }

  /// All the space the volume takes in these poses, each a rotation and a shift. Subtract it, grown
  /// by the room to keep, from what a moving part must not touch. Between two poses nothing is
  /// covered, so give them closer together than that room.
  public func swept(through poses: [simd_float4x4]) -> Self {
    let back = poses.map(\.inverse)
    return Self { p in
      back.reduce(Float.infinity) { least, m in
        let q = m * SIMD4(p, 1)
        return min(least, sample([q.x, q.y, q.z]))
      }
    }
  }

  /// How far from `p` along `n` the surface is: outwards from a place inside, inwards from one
  /// outside. Nil where that line does not meet it.
  func way(from p: V, along n: V) -> Float? {
    let close = 4 * max(simd_reduce_max(simd_abs(p)), 1e-3).ulp
    var t: Float = 0
    var value = sample(p)
    var slope: Float = 1
    var inside: Float?
    var outside: Float?
    for _ in 0..<64 {
      guard value.isFinite else { return nil }
      if abs(value) <= close { return t }
      if value < 0 { inside = t } else { outside = t }
      var next = t - value / max(0.25, min(1, slope))
      if let a = inside, let b = outside {
        if next <= min(a, b) || next >= max(a, b) { next = (a + b) / 2 }
        // The two sides have met as closely as numbers can tell.
        if next == a || next == b { return next }
      }
      let after = sample(p + n * next)
      slope = (after - value) / (next - t)
      (t, value) = (next, after)
    }
    return nil
  }
}

extension SurfacePanel {
  /// The panel with soft shapes added to it or carved out of it. `shape` is given the panel as a
  /// volume, solid behind it, and returns the volume whose surface the result follows:
  ///
  ///     let body = side.shaped(step: 0.004) {
  ///       $0.union(knuckle, .smooth(0.02))
  ///         .subtract(thumb.swept(through: poses).offset(0.001), .smooth(0.008))
  ///     }
  ///
  /// Shape the whole body first and cut every plate from the result, so that both sides of a seam
  /// follow it. Every point moves along the panel's normal, so shapes make swellings, saddles and
  /// grooves, never overhangs: keep a join at least as wide as the shape is high. A plate's inner
  /// wall follows too, so a groove must turn wider than the wall; draw fine lines as slits.
  ///
  /// `step` is a length in model units to measure the panel's direction over, about the plates'
  /// `spacing`. `flipped` puts the outside on the other side of du × dv. Where the panel has no
  /// direction, or its normal does not meet the shape, the result is not a number and a shell is
  /// refused there.
  public func shaped(
    step: Float, flipped: Bool = false, _ shape: @escaping (SignedVolume) -> SignedVolume
  ) -> SurfacePanel {
    SurfacePanel { u, v in
      guard let frame = try? ShellFrame(self, [u, v], step) else { return Point(repeating: .nan) }
      let p = frame.point
      let n = flipped ? -frame.normal : frame.normal
      // Along its own normal, the way to the panel is the way to its tangent plane.
      guard let way = shape(SignedVolume { dot($0 - p, n) }).way(from: p, along: n) else {
        return Point(repeating: .nan)
      }
      return p + n * way
    }
  }
}
