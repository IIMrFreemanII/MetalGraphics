import Foundation
import simd

/// Curves that a groom takes its guides from, such as those traced through a scanned or sculpted hairstyle. Each begins at its root, in the coordinates of the skin that hair is planted on.
public struct GroomCurves: Codable, Equatable, Sendable {
  public static let most = 20_000, mostPoints = 64
  public let count: Int
  /// Points of each.
  public let points: Int
  /// A corner of the box they are all in, and the step from one number to the next, in metres.
  public let low: SIMD3<Float>, step: Float
  /// x, y and z of every point, each as 16 bits, lowest byte first: the first curve from its root to its tip, then the next one.
  public let bytes: Data
  /// The lock that each curve belongs to: those with the same number are one lock, which hair follows and gathers in. Nil when they are not sorted into locks.
  public let locks: [Int]?

  public init(_ curves: [[SIMD3<Float>]], locks: [Int]? = nil) throws {
    let points = curves.first?.count ?? 0, all = curves.joined()
    guard curves.allSatisfy({ $0.count == points }) else { throw HairError("Guide curves need the same number of points each.") }
    guard all.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw HairError("The guide curves have points that are nowhere.") }
    let low = all.reduce(SIMD3<Float>(repeating: .infinity), simd_min), high = all.reduce(-SIMD3<Float>(repeating: .infinity), simd_max)
    let step = all.isEmpty ? 1 : max(simd_reduce_max(high - low) / 65535, 1e-9)
    var bytes = Data(capacity: 6 * all.count)
    for p in all {
      let at = SIMD3<UInt16>(clamping: SIMD3<Int32>(((p - low) / step).rounded(.toNearestOrEven)))
      for n in [at.x, at.y, at.z] { bytes.append(UInt8(n & 255)); bytes.append(UInt8(n >> 8)) }
    }
    try self.init(count: curves.count, points: points, low: all.isEmpty ? .zero : low, step: step, bytes: bytes, locks: locks)
  }
  public init(count: Int, points: Int, low: SIMD3<Float>, step: Float, bytes: Data, locks: [Int]? = nil) throws {
    guard (3...Self.most).contains(count), (2...Self.mostPoints).contains(points) else {
      throw HairError("A set of guide curves has 3 to \(Self.most) curves of 2 to \(Self.mostPoints) points.")
    }
    guard bytes.count == 6 * count * points else { throw HairError("Guide curves need three numbers of 16 bits for each point.") }
    guard step > 0, step.isFinite, low.x.isFinite, low.y.isFinite, low.z.isFinite else { throw HairError("The guide curves are nowhere.") }
    guard locks.map({ $0.count == count }) ?? true else { throw HairError("Guide curves that are sorted into locks need the number of a lock for each curve.") }
    (self.count, self.points, self.low, self.step, self.bytes, self.locks) = (count, points, low, step, bytes, locks)
  }

  private enum Key: String, CodingKey { case count, points, low, step, bytes, locks }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: Key.self)
    try self.init(count: c.decode(Int.self, forKey: .count), points: c.decode(Int.self, forKey: .points), low: c.decode(SIMD3<Float>.self, forKey: .low),
                  step: c.decode(Float.self, forKey: .step), bytes: c.decode(Data.self, forKey: .bytes), locks: c.decodeIfPresent([Int].self, forKey: .locks))
  }

  /// All points, curve after curve.
  public var places: [SIMD3<Float>] {
    bytes.withUnsafeBytes { all in
      (0..<count * points).map { i in
        func number(_ k: Int) -> Float { Float(UInt16(littleEndian: all.loadUnaligned(fromByteOffset: 6 * i + 2 * k, as: UInt16.self))) }
        return low + step * SIMD3(number(0), number(1), number(2))
      }
    }
  }

  /// The curves on another form of the skin they are for: each where its root has gone, and turned as the skin has there.
  public func carried(from old: HairSkin, to new: HairSkin) throws -> GroomCurves {
    guard old.matches(new) else { throw HairError("Guide curves go only to another form of the same skin.") }
    let places = places, n = points
    let moved = filled(places.count, SIMD3<Float>.zero, by: 16 * n) { range, out in
      for i in range.lowerBound / n..<range.upperBound / n {
        let first = places[i * n], root = old.nearest(first), at = new.place(root), turn = GroomCook.turn(root, from: old, to: new)
        for k in i * n..<(i + 1) * n { out[k] = at + turn * (places[k] - first) }
      }
    }
    return try GroomCurves((0..<count).map { Array(moved[$0 * n..<($0 + 1) * n]) }, locks: locks)
  }
}
