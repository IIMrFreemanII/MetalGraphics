import Foundation
import simd

/// Moves the points of a surface by a list of steps, each as far as an amount says: some points go along, others turn
/// about a line. A step starts from where the ones before it left the points, so lips that smile still open with the jaw.
///
/// Built once for a surface and shared. `pose` works in a `Room` that is kept from one time to the next, on the points and
/// triangles that a step reaches.
public final class ShapeBlend: Sendable {
  /// What one step does to its points at an amount of 1.
  public enum Move: Sendable {
    /// How far each point goes.
    case along([SIMD3<Float>])
    /// Each point turns about a line by so much of the amount, which is in degrees.
    case about(SIMD3<Float>, axis: SIMD3<Float>, [Float])
  }
  public struct Step: Sendable {
    public let points: [UInt32]
    public let move: Move
    /// `points` are the numbers of those that move, one for each entry of `move`.
    public init(_ points: [UInt32], _ move: Move) {
      self.points = points
      self.move = move
    }
  }

  public let points: [SIMD3<Float>]
  public let triangles: [SIMD3<UInt32>]
  public let steps: [Step]
  /// The normal of each point at rest, the sum over its triangles, by their area.
  private let sums: [SIMD3<Float>]
  /// The triangles at each point: `around[first[i]..<first[i + 1]]`.
  private let first, around: [UInt32]

  /// Where the last pose left the points, for one surface that moves.
  public struct Room: Sendable {
    fileprivate var place, sum: [SIMD3<Float>]
    /// The points that are not where they rest and the triangles there, each with a mark so that none is listed twice.
    fileprivate var moved = [UInt32](), bent = [UInt32](), turned = [UInt32]()
    fileprivate var marks: [UInt8]
    fileprivate var faceMarks: [Bool]
    public init(_ blend: ShapeBlend) {
      place = blend.points
      sum = blend.sums
      marks = [UInt8](repeating: 0, count: blend.points.count)
      faceMarks = [Bool](repeating: false, count: blend.triangles.count)
    }
  }

  /// Nil when a step names a point that is not there, or not one entry for each of its points.
  public init?(points: [SIMD3<Float>], triangles: [SIMD3<UInt32>], steps: [Step]) {
    let count = UInt32(points.count)
    guard triangles.allSatisfy({ $0.max() < count }), steps.allSatisfy({ step in
      guard step.points.allSatisfy({ $0 < count }) else { return false }
      switch step.move {
      case .along(let moves): return moves.count == step.points.count
      case .about(_, let axis, let shares): return shares.count == step.points.count && simd_length_squared(axis) > 1e-12
      }
    }) else { return nil }
    self.points = points
    self.triangles = triangles
    self.steps = steps
    var sums = [SIMD3<Float>](repeating: .zero, count: points.count), first = [UInt32](repeating: 0, count: points.count + 1)
    for t in triangles {
      let n = Self.normal(t, points)
      for k in 0..<3 {
        sums[Int(t[k])] += n
        first[Int(t[k]) + 1] += 1
      }
    }
    for i in points.indices { first[i + 1] += first[i] }
    var free = first, around = [UInt32](repeating: 0, count: triangles.count * 3)
    for (i, t) in triangles.enumerated() {
      for k in 0..<3 {
        around[Int(free[Int(t[k])])] = UInt32(i)
        free[Int(t[k])] += 1
      }
    }
    self.sums = sums
    self.first = first
    self.around = around
  }

  private static func normal(_ t: SIMD3<UInt32>, _ p: [SIMD3<Float>]) -> SIMD3<Float> {
    let a = p[Int(t.x)]
    return simd_cross(p[Int(t.y)] - a, p[Int(t.z)] - a)
  }

  /// Writes for every point what takes it, and its normal, from rest to where the steps put it: three columns of a turn
  /// and one of a shift, with zeros below. `amounts` has one entry for each step, `out` four rows for each point.
  public func pose(_ amounts: [Float], in room: inout Room, into out: UnsafeMutableBufferPointer<SIMD4<Float>>) {
    precondition(amounts.count == steps.count && out.count == 4 * points.count)
    // Back to rest, only where the last pose moved something.
    for i in room.moved { room.place[Int(i)] = points[Int(i)]; room.marks[Int(i)] = 0 }
    for i in room.turned { room.sum[Int(i)] = sums[Int(i)]; room.marks[Int(i)] = 0 }
    for t in room.bent { room.faceMarks[Int(t)] = false }
    room.moved.removeAll(keepingCapacity: true)
    room.turned.removeAll(keepingCapacity: true)
    room.bent.removeAll(keepingCapacity: true)
    for (step, amount) in zip(steps, amounts) where amount != 0 {
      switch step.move {
      case .along(let moves):
        for (k, i) in step.points.enumerated() { room.place[Int(i)] += moves[k] * amount }
      case .about(let center, let axis, let shares):
        let axis = simd_normalize(axis), radians = amount * (.pi / 180)
        for (k, i) in step.points.enumerated() {
          let angle = shares[k] * radians, s = sin(angle), c = cos(angle), p = room.place[Int(i)] - center
          room.place[Int(i)] = center + p * c + simd_cross(axis, p) * s + axis * (simd_dot(axis, p) * (1 - c))
        }
      }
      for i in step.points where room.marks[Int(i)] & 1 == 0 {
        room.marks[Int(i)] |= 1
        room.moved.append(i)
      }
    }
    for i in room.moved {
      for k in Int(first[Int(i)])..<Int(first[Int(i) + 1]) {
        let t = Int(around[k])
        if room.faceMarks[t] { continue }
        room.faceMarks[t] = true
        room.bent.append(UInt32(t))
        let corners = triangles[t], change = Self.normal(corners, room.place) - Self.normal(corners, points)
        for j in 0..<3 {
          let q = Int(corners[j])
          room.sum[q] += change
          if room.marks[q] & 2 == 0 {
            room.marks[q] |= 2
            room.turned.append(corners[j])
          }
        }
      }
    }
    for i in points.indices {
      let at = 4 * i
      if room.marks[i] == 0 {
        out[at] = [1, 0, 0, 0]
        out[at + 1] = [0, 1, 0, 0]
        out[at + 2] = [0, 0, 1, 0]
        out[at + 3] = .zero
        continue
      }
      let turn = Self.turn(sums[i], room.sum[i]), p = points[i], shift = room.place[i] - turn * p
      out[at] = SIMD4(turn.columns.0, 0)
      out[at + 1] = SIMD4(turn.columns.1, 0)
      out[at + 2] = SIMD4(turn.columns.2, 0)
      out[at + 3] = SIMD4(shift, 0)
    }
  }

  /// The shortest turn from one way to another. None when either has no length, or when they are opposite.
  static func turn(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> simd_float3x3 {
    let la = simd_length(a), lb = simd_length(b)
    guard la > 0, lb > 0 else { return matrix_identity_float3x3 }
    let n = a / la, m = b / lb, c = simd_dot(n, m)
    guard c > -0.9999 else { return matrix_identity_float3x3 }
    let v = simd_cross(n, m), w = v / (1 + c)
    return simd_float3x3(columns: (
      SIMD3(w.x * v.x + c, w.x * v.y + v.z, w.x * v.z - v.y),
      SIMD3(w.x * v.y - v.z, w.y * v.y + c, w.y * v.z + v.x),
      SIMD3(w.x * v.z + v.y, w.y * v.z - v.x, w.z * v.z + c)))
  }
}
