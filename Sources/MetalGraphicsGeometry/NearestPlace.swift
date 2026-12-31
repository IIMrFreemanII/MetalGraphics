import Dispatch
import simd

/// The place on a surface that is nearest to another one.
public struct NearestPlace: Equatable, Sendable {
  public let place: SIMD3<Float>, distance: Float
  /// Which of the triangles it is on.
  public let triangle: Int

  /// On the triangles of a mesh that is `scale` times as large along its axes: `p`, the place and how far away that is are in that size. It looks at each of them, a few
  /// milliseconds for a million: not in a frame. Nil when none is nearer than `most`.
  public init?(to p: SIMD3<Float>, positions: [SIMD3<Float>], indices: [UInt32], scale: SIMD3<Float> = .one, within most: Float = .infinity) {
    var best = most * most, found = -1, at = SIMD3<Float>.zero
    positions.withUnsafeBufferPointer { positions in
      indices.withUnsafeBufferPointer { indices in
        for t in 0..<indices.count / 3 {
          let a = positions[Int(indices[3 * t])] * scale - p, b = positions[Int(indices[3 * t + 1])] * scale - p, c = positions[Int(indices[3 * t + 2])] * scale - p
          // Most are farther away with the whole of their box.
          let low = simd_min(simd_min(a, b), c), high = simd_max(simd_max(a, b), c), gap = simd_max(simd_max(low, -high), .zero)
          guard simd_length_squared(gap) < best else { continue }
          let near = Self.nearest(a, b, c), far = simd_length_squared(near)
          if far < best { (best, found, at) = (far, t, near) }
        }
      }
    }
    guard found >= 0 else { return nil }
    (place, distance, triangle) = (p + at, best.squareRoot(), found)
  }

  /// The triangles of something, and what takes them to where it is.
  public struct Thing {
    public var positions: [SIMD3<Float>], indices: [UInt32], place: simd_float4x4
    public init(positions: [SIMD3<Float>], indices: [UInt32], place: simd_float4x4 = matrix_identity_float4x4) { (self.positions, self.indices, self.place) = (positions, indices, place) }
  }
  /// Which of many places are no farther than `most` from the triangles of any of some things, by their numbers.
  public static func within(_ most: Float, of things: [Thing], _ places: [SIMD3<Float>]) -> [Int] {
    guard let first = places.first else { return [] }
    let (low, high) = places.reduce((first, first)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }, around = most * 1.001 + 1e-6
    // Three of their own for each triangle that counts.
    var near = [SIMD3<Float>](), corners = [Int32]()
    for thing in things {
      let there = thing.positions.map { p in
        let q = thing.place * SIMD4(p, 1)
        return SIMD3(q.x, q.y, q.z)
      }
      // What is far from all of them costs only this look.
      for i in stride(from: 0, to: thing.indices.count - 2, by: 3) {
        let a = there[Int(thing.indices[i])], b = there[Int(thing.indices[i + 1])], c = there[Int(thing.indices[i + 2])]
        let least = simd_min(a, simd_min(b, c)) - around, most = simd_max(a, simd_max(b, c)) + around
        guard all(least .<= high), all(most .>= low) else { continue }
        for corner in [a, b, c] {
          corners.append(Int32(near.count))
          near.append(corner)
        }
      }
    }
    guard !corners.isEmpty else { return [] }
    let surface = Distance(PolyMesh(positions: near, corners: corners, starts: (0...corners.count / 3).map { Int32(3 * $0) }))
    var isNear = [Bool](repeating: false, count: places.count)
    isNear.withUnsafeMutableBufferPointer { isNear in
      nonisolated(unsafe) let isNear = isNear
      let each = 512
      DispatchQueue.concurrentPerform(iterations: (places.count + each - 1) / each) { part in
        for i in part * each..<min(places.count, (part + 1) * each) { isNear[i] = surface(SIMD3<Double>(places[i]), within: Double(most) * 1.001) <= Double(most) }
      }
    }
    return isNear.indices.filter { isNear[$0] }
  }

  /// The place of a triangle that is nearest to 0: a corner, on a side, or inside. One without an area gives one of its own places, if not always the nearest.
  private static func nearest(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
    let ab = b - a, ac = c - a, ofA = (-simd_dot(ab, a), -simd_dot(ac, a))
    if ofA.0 <= 0, ofA.1 <= 0 { return a }
    let ofB = (-simd_dot(ab, b), -simd_dot(ac, b))
    if ofB.0 >= 0, ofB.1 <= ofB.0 { return b }
    func part(_ x: Float, _ whole: Float) -> Float { whole > 0 ? min(max(x / whole, 0), 1) : 0 }
    let atC = ofA.0 * ofB.1 - ofB.0 * ofA.1
    if atC <= 0, ofA.0 >= 0, ofB.0 <= 0 { return a + ab * part(ofA.0, ofA.0 - ofB.0) }
    let ofC = (-simd_dot(ab, c), -simd_dot(ac, c))
    if ofC.1 >= 0, ofC.0 <= ofC.1 { return c }
    let atB = ofC.0 * ofA.1 - ofA.0 * ofC.1
    if atB <= 0, ofA.1 >= 0, ofC.1 <= 0 { return a + ac * part(ofA.1, ofA.1 - ofC.1) }
    let atA = ofB.0 * ofC.1 - ofC.0 * ofB.1, up = ofB.1 - ofB.0, down = ofC.0 - ofC.1
    if atA <= 0, up >= 0, down >= 0 { return b + (c - b) * part(up, up + down) }
    let whole = atA + atB + atC
    return a + ab * part(atB, whole) + ac * part(atC, whole)
  }
}
