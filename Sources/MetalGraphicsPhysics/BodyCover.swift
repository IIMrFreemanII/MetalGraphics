import os
import simd

/// What cloth meets in place of a body's own form, where that only comes near to the thing. A hull with few corners is good enough for all that falls on it, but whatever sticks out of it would show
/// through the cloth that lies on it. Bodies of the same thing share one. Only with cloth are its triangles asked for, once.
public final class BodyCover: Sendable {
  struct Made { let rows: [R4], half: R3, reach: Float }
  private let make: @Sendable () -> (corners: [SIMD3<Float>], indices: [UInt32])?
  private let known = OSAllocatedUnfairLock(initialState: Made??.none)

  /// `make` gives the corners as they are seen from the middle of the body, in its axes, and three for each triangle, against the clock seen from outside. With nil the body is met by its own form, and so it is
  /// with what cannot be met.
  public init(_ make: @escaping @Sendable () -> (corners: [SIMD3<Float>], indices: [UInt32])?) { self.make = make }

  var made: Made? {
    known.withLock { known in
      if let known { return known }
      let made = make().flatMap { all -> Made? in
        guard let rows = try? ExactTriangles(Welded(all.corners, all.indices), about: .zero, forCloth: true).rows else { return nil }
        return Made(rows: rows, half: all.corners.reduce(.zero) { simd_max($0, simd_abs($1)) }, reach: all.corners.reduce(0) { max($0, length($1)) })
      }
      known = .some(made)
      return made
    }
  }
}
