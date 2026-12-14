import Foundation
import simd

/// A rectangular atlas of consistently oriented parametric panels. The +U seam
/// of each patch faces its right neighbour, the +V seam faces the next row.
/// Closures are evaluated only during construction. Send the baked data to a worker.
public struct SurfaceNetwork {
  public struct Audit: Sendable, Equatable {
    public let seams, corners, samples: Int
    /// Distance in model units, tangent and normal angles in degrees and change of
    /// curvature vector of seam-crossing sections in inverse model units.
    public let maxGap, maxAngleDegrees, maxNormalDegrees, maxCurvatureJump: Float
  }

  public struct Shell: Sendable {
    public let geometry: Geometry
    public let thickness, radius, gap: Float
    public let attempts: Int
  }

  private typealias P = SIMD3<Double>
  private let patches: [[SurfacePanel]]
  public let columns, rows: Int
  public let width: Float

  public init(patches: [[SurfacePanel]], width: Float = 0.18) throws {
    guard let first = patches.first, !first.isEmpty,
      patches.count <= 4096 / first.count, patches.allSatisfy({ $0.count == first.count }),
      (0.01...0.3).contains(width)
    else { throw GeometryInputError.curve }
    self.patches = patches
    self.columns = first.count
    self.rows = patches.count
    self.width = width
  }

  /// The top-left patch fixes the parameter frame. For each remaining tile,
  /// score all eight U/V permutations against the already oriented left and
  /// previous-row edges. Reject a disconnected or ambiguous join.
  public static func oriented(
    _ patches: [[SurfacePanel]], maximumGap: Float, width: Float = 0.18, samples: Int = 8
  ) throws -> Self {
    let shape = try Self(patches: patches, width: width)
    guard maximumGap.isFinite, maximumGap >= 0, (2...256).contains(samples) else {
      throw GeometryInputError.points
    }
    var output = patches
    let parameters = (0...samples).map { Float($0) / Float(samples) }
    let bound = Double(maximumGap) * Double(maximumGap)
    for j in 0..<shape.rows {
      for i in 0..<shape.columns where i != 0 || j != 0 {
        let raw = patches[j][i]
        let left = i > 0 ? parameters.map { P(output[j][i - 1].point(1, $0)) } : []
        let lower = j > 0 ? parameters.map { P(output[j - 1][i].point($0, 1)) } : []
        var best: SurfacePanel?
        var score = Double.infinity
        var second = Double.infinity
        for code in 0..<8 {
          let candidate = SurfacePanel { u, v in
            let x = code & 1 == 0 ? u : 1 - u
            let y = code & 2 == 0 ? v : 1 - v
            return code & 4 == 0 ? raw.point(x, y) : raw.point(y, x)
          }
          var cost = 0.0
          var valid = true
          for k in parameters.indices {
            let t = parameters[k]
            let du = left.isEmpty ? 0 : distance_squared(left[k], P(candidate.point(0, t)))
            let dv = lower.isEmpty ? 0 : distance_squared(lower[k], P(candidate.point(t, 0)))
            if !(du <= bound && dv <= bound) {
              valid = false
              break
            }
            cost += du + dv
          }
          guard valid else { continue }
          if cost < score {
            second = score
            score = cost
            best = candidate
          } else {
            second = min(second, cost)
          }
        }
        guard let best, second > score * (1 + 1e-8) else { throw GeometryInputError.topology }
        output[j][i] = best
      }
    }
    return try Self(patches: output, width: width)
  }

  /// Partition a single patch before replacing individual tiles.
  public static func split(
    _ panel: SurfacePanel, columns: Int, rows: Int, width: Float = 0.18
  ) throws -> Self {
    guard columns > 0, rows > 0, rows <= 4096 / columns else { throw GeometryInputError.points }
    let patches = (0..<rows).map { j in
      (0..<columns).map { i in
        SurfacePanel { u, v in
          panel.point((Float(i) + u) / Float(columns), (Float(j) + v) / Float(rows))
        }
      }
    }
    return try Self(patches: patches, width: width)
  }

  public func replacing(column i: Int, row j: Int, with patch: SurfacePanel) throws -> Self {
    guard (0..<rows).contains(j), (0..<columns).contains(i) else { throw GeometryInputError.points }
    var next = patches
    next[j][i] = patch
    return try Self(patches: next, width: width)
  }

  /// Reflect three samples over a seam. Their first three moments are
  /// identical to those of a point continued through order two. Both
  /// sides meet in the middle, with no dependence on processing order.
  private func axis(_ x: Double, _ count: Int, _ f: (Int, Float) -> P) -> P {
    let seam = Int(x.rounded())
    let delta = x - Double(seam)
    let w = Double(width)
    guard seam > 0, seam < count, abs(delta) < w else {
      let i = min(Int(x), count - 1)
      return f(i, Float(x - Double(i)))
    }
    func side(_ index: Int, _ edge: Double, _ direction: Double) -> P {
      func at(_ d: Double) -> P { f(index, Float(edge + direction * d)) }
      if direction * delta >= 0 { return at(abs(delta)) }
      let d = abs(delta)
      let a = at(d)
      let b = at(2 * d)
      let c = at(3 * d)
      return a + (a - b) * 5 + (c - b) * 3
    }
    let t = 0.5 + delta / (2 * w)
    let s = t * t * t * (10 + t * (6 * t - 15))
    return side(seam - 1, 1, -1) * (1 - s) + side(seam, 0, 1) * s
  }

  /// Tensor product blends the four incident tiles within a corner.
  /// At a seam itself each side contributes equally. The patch interiors
  /// outside the bands retain their original analytic evaluators.
  private func evaluate(_ x: Double, _ y: Double) -> P {
    axis(y, rows) { j, v in
      axis(x, columns) { i, u in P(patches[j][i].point(u, v)) }
    }
  }

  public var panel: SurfacePanel {
    SurfacePanel { u, v in
      guard u.isFinite && v.isFinite else { return .init(repeating: .nan) }
      let x = Double(min(1, max(0, u))) * Double(columns)
      let y = Double(min(1, max(0, v))) * Double(rows)
      return SIMD3<Float>(evaluate(x, y))
    }
  }

  /// Sample the unsmoothed joins or the completed atlas, including the
  /// intersecting seams at four-way corners. Derivatives are estimated
  /// from one side at a time, with the same parameter orientation.
  public func audit(samples: Int = 12, blended: Bool = true) throws -> Audit {
    guard (2...256).contains(samples) else { throw GeometryInputError.points }
    var gap = 0.0
    var normal = 0.0
    var angle = 0.0
    var curvature = 0.0
    var checked = 0
    let h = Double(width) / 10
    func inspect(_ fraction: Double, _ section: (Double, Double, Double) -> P) throws {
      func jet(_ sign: Double) throws -> (P, P, P, P) {
        let a = section(sign, 0, fraction)
        let b = section(sign, h, fraction) - a
        let c = section(sign, 2 * h, fraction) - a
        let d = section(sign, 3 * h, fraction) - a
        let e = section(sign, 4 * h, fraction) - a
        let t0 = 48 * b - 36 * c
        let t1 = 16 * d - 3 * e
        let t = (t0 + t1) * (sign / (12 * h))
        let k0 = 114 * c - 104 * b
        let k1 = 11 * e - 56 * d
        let k = (k0 + k1) / (12 * h * h)
        let speed = length_squared(t)
        let forward = section(sign, 0, min(1, fraction + h / 2))
        let backward = section(sign, 0, max(0, fraction - h / 2))
        let tangent = forward - backward
        let n = cross(t, tangent)
        guard speed > 1e-24, speed.isFinite, length_squared(k).isFinite,
          length_squared(n) > 1e-14 * length_squared(tangent) * speed
        else {
          throw GeometryInputError.topology
        }
        let unit = t / sqrt(speed)
        return (a, unit, (k - unit * dot(k, unit)) / speed, normalize(n))
      }
      let (p, t, k, a) = try jet(-1)
      let (q, u, l, b) = try jet(1)
      gap = max(gap, distance(p, q))
      angle = max(angle, atan2(length(cross(t, u)), dot(t, u)))
      normal = max(normal, atan2(length(cross(a, b)), dot(a, b)))
      curvature = max(curvature, distance(k, l))
      checked += 1
    }
    for vertical in [true, false] {
      let along = vertical ? rows : columns
      let across = vertical ? columns : rows
      for seam in 1..<across {
        for tile in 0..<along {
          for k in 0...samples {
            let fraction = Double(k) / Double(samples)
            try inspect(fraction) { sign, d, fraction in
              if blended {
                let a = Double(seam) + sign * d
                let b = Double(tile) + fraction
                return vertical ? evaluate(a, b) : evaluate(b, a)
              }
              let i = sign < 0 ? seam - 1 : seam
              let t = Float(sign < 0 ? 1 - d : d)
              return vertical
                ? P(patches[tile][i].point(t, Float(fraction)))
                : P(patches[i][tile].point(Float(fraction), t))
            }
          }
        }
      }
    }
    return Audit(
      seams: (columns - 1) * rows + (rows - 1) * columns,
      corners: (columns - 1) * (rows - 1), samples: checked,
      maxGap: Float(gap), maxAngleDegrees: Float(angle * 180 / .pi),
      maxNormalDegrees: Float(normal * 180 / .pi), maxCurvatureJump: Float(curvature))
  }

  /// Try the requested wall first, then reduce rim radius before changing
  /// wall thickness. Never weaken the supplied minimum or alter the outer
  /// atlas. A failed candidate produces no usable geometry.
  public func repairedShell(
    _ columns: Int, _ rows: Int, wrapped: Bool = false, flipped: Bool = false,
    thickness: Float, minimumThickness: Float, gap: Float = 0, radius: Float = 0,
    segments: Int = 3
  ) throws -> Shell {
    guard thickness.isFinite, minimumThickness.isFinite,
      thickness >= minimumThickness, minimumThickness > 0, radius >= 0, radius.isFinite,
      gap >= 0, gap.isFinite, (1...32).contains(segments),
      (1...4096).contains(columns), (1...4096).contains(rows)
    else { throw GeometryInputError.points }
    let source = panel
    var attempts = 0
    var last: any Error = GeometryInputError.topology
    let fractions: [Float] = thickness == minimumThickness ? [1] : [1, 0.65, 0.3, 0.1]
    for fraction in fractions {
      let wall =
        fraction == 1 ? thickness : minimumThickness + (thickness - minimumThickness) * fraction
      let rim = min(radius, 0.48 * wall)
      let candidates: [Float] = rim > 0 ? [rim, 0.5 * rim, 0] : [0]
      for candidate in candidates {
        attempts += 1
        do {
          let solid = try source.validatedShell(
            columns, rows, wrapped: wrapped, flipped: flipped,
            thickness: wall, minimumThickness: minimumThickness, gap: gap,
            segments: segments, radius: { _, _ in candidate })
          return Shell(
            geometry: solid, thickness: wall, radius: candidate,
            gap: gap, attempts: attempts)
        } catch {
          last = error
        }
      }
    }
    throw last
  }
}
