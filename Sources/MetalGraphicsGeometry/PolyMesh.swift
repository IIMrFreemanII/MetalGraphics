import Foundation
import simd

/// Why an operation cannot be done, in words for the person who asked for it.
public struct GeometryFault: LocalizedError, Equatable, Sendable {
  public let message: String
  /// Where on the mesh, when it can be said.
  public let place: SIMD3<Float>?
  /// The edges without a face on one side, where that is the fault: two ends each.
  public let open: [SIMD3<Float>]
  /// It is the other object's fault, not that of the shape itself.
  public let isOther: Bool
  public init(_ message: String, at place: SIMD3<Float>? = nil, open: [SIMD3<Float>] = [], isOther: Bool = false) {
    self.message = message
    self.place = place
    self.open = open
    self.isOther = isOther
  }
  public var errorDescription: String? { message }
}

public enum PolyDomain: String, Codable, CaseIterable, Sendable { case point, edge, face, corner }

/// One value for each point, edge, face or corner, under a name. Edges are counted as `PolyTopology.edges` does.
public struct PolyColumn: Equatable, Sendable {
  /// `vector` is a direction and turns with the mesh; `colour` and `pair` (such as UV) do not.
  public enum Kind: Sendable { case number, pair, vector, colour
    public var width: Int { switch self { case .number: 1; case .pair: 2; case .vector, .colour: 3 } }
  }
  public let domain: PolyDomain
  public let kind: Kind
  /// Row after row, `kind.width` numbers each.
  public var values: [Float]
  public init(_ domain: PolyDomain, _ kind: Kind = .number, _ values: [Float]) {
    self.domain = domain
    self.kind = kind
    self.values = values
  }
  public var count: Int { values.count / kind.width }
}

/// Some of a mesh's points, edges or faces.
public struct PolyPick: Equatable, Sendable {
  public let domain: PolyDomain
  /// One for each element of the domain.
  public var members: [Bool]
  public init(_ domain: PolyDomain, _ members: [Bool]) {
    self.domain = domain
    self.members = members
  }
  public var count: Int { members.reduce(0) { $0 + ($1 ? 1 : 0) } }
}

/// A line through points of a mesh. A closed one goes on from its last point to the first, which is not repeated.
public struct PolyLine: Equatable, Sendable {
  public var points: [Int32]
  public var isClosed: Bool
  public init(_ points: [Int32], isClosed: Bool = false) {
    self.points = points
    self.isClosed = isClosed
  }
}

/// A polygon mesh in flat arrays. Every point and face has an identity that stays its own while operations change the
/// mesh around it. Values and groups go along under their names.
public struct PolyMesh: Equatable, Sendable {
  public static let mostPoints = 4_000_000
  public static let uv = "corner.uv"
  /// 1 for an edge that shows as sharp whatever its angle, 0 for one that never does. Without it, `sharpAngle` decides.
  public static let hard = "edge.hard"

  public var positions: [SIMD3<Float>]
  /// The points of all faces, one face after the other, against the clock seen from outside.
  public var corners: [Int32]
  /// Where each face starts in `corners`, and the end of the last: one more than there are faces.
  public var starts: [Int32]
  public var pointIDs: [UInt64]
  public var faceIDs: [UInt64]
  public var columns: [String: PolyColumn] = [:]
  public var groups: [String: PolyPick] = [:]
  /// Curves that no face has been made of yet. Steps that move points take them along; those that make faces of a mesh leave them out.
  public var lines: [PolyLine] = []
  /// Faces that meet at more than so many degrees show an edge between them. At 180 none do.
  public var sharpAngle: Float = 30

  public var pointCount: Int { positions.count }
  public var faceCount: Int { starts.count - 1 }
  /// Without faces.
  public var isEmpty: Bool { faceCount == 0 }
  /// Only curves, nothing that shows as a surface.
  public var isCurve: Bool { isEmpty && !lines.isEmpty }
  public func face(_ f: Int) -> Range<Int> { Int(starts[f])..<Int(starts[f + 1]) }

  /// Without identities, points and faces get their numbers.
  public init(positions: [SIMD3<Float>], corners: [Int32], starts: [Int32], pointIDs: [UInt64]? = nil, faceIDs: [UInt64]? = nil) {
    self.positions = positions
    self.corners = corners
    self.starts = starts.isEmpty ? [0] : starts
    self.pointIDs = pointIDs ?? positions.indices.map { PolyID.number($0) }
    self.faceIDs = faceIDs ?? (0..<max(0, starts.count - 1)).map { PolyID.number($0) }
  }

  public init(points: [SIMD3<Float>], faces: [[Int]]) {
    var starts: [Int32] = [0], corners = [Int32]()
    for face in faces {
      corners += face.map(Int32.init)
      starts.append(Int32(corners.count))
    }
    self.init(positions: points, corners: corners, starts: starts)
  }

  /// Memory it takes, about.
  public var bytes: Int {
    positions.count * 24 + corners.count * 4 + starts.count * 12
      + columns.values.reduce(0) { $0 + $1.values.count * 4 } + groups.values.reduce(0) { $0 + $1.members.count }
      + lines.reduce(0) { $0 + $1.points.count * 4 + 40 }
  }

  public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
    guard var lo = positions.first else { return (.zero, .zero) }
    var hi = lo
    for p in positions {
      lo = simd_min(lo, p)
      hi = simd_max(hi, p)
    }
    return (lo, hi)
  }

  /// Twice the area of a face along its normal.
  public func areaVector(_ f: Int) -> SIMD3<Float> {
    let range = face(f), first = positions[Int(corners[range.lowerBound])]
    var sum = SIMD3<Float>.zero
    for c in range.lowerBound + 1..<range.upperBound - 1 {
      sum += cross(positions[Int(corners[c])] - first, positions[Int(corners[c + 1])] - first)
    }
    return sum
  }

  public func center(_ f: Int) -> SIMD3<Float> {
    let range = face(f)
    var sum = SIMD3<Float>.zero
    for c in range { sum += positions[Int(corners[c])] }
    return sum / Float(range.count)
  }

  /// What it holds, for a closed mesh.
  public var volume: Double {
    var sum = 0.0
    for f in 0..<faceCount {
      let range = face(f), a = SIMD3<Double>(positions[Int(corners[range.lowerBound])])
      for c in range.lowerBound + 1..<range.upperBound - 1 {
        sum += dot(a, cross(SIMD3<Double>(positions[Int(corners[c])]), SIMD3<Double>(positions[Int(corners[c + 1])])))
      }
    }
    return sum / 6
  }

  /// Throws what is wrong with the arrays. Done once, on what the last operation gives.
  public func check() throws {
    guard positions.count <= Self.mostPoints else { throw Self.tooLarge(positions.count) }
    guard pointIDs.count == positions.count, faceIDs.count == faceCount, starts.first == 0, Int(starts.last ?? -1) == corners.count else {
      throw GeometryFault("The mesh does not hold together.")
    }
    for p in positions where !(p.x.isFinite && p.y.isFinite && p.z.isFinite) { throw GeometryFault("A point went out to infinity.") }
    for f in 0..<faceCount {
      let range = Int(starts[f])..<max(Int(starts[f]), Int(starts[f + 1]))
      guard range.count >= 3 else { throw GeometryFault("A face has fewer than three corners.") }
      for c in range {
        let point = Int(corners[c])
        guard positions.indices.contains(point) else { throw GeometryFault("A face has a corner without a point.") }
        for other in c + 1..<max(c + 1, range.upperBound) where corners[other] == corners[c] {
          throw GeometryFault("A face touches one of its own points twice.", at: positions[point])
        }
      }
    }
    for line in lines {
      guard line.points.count >= (line.isClosed ? 3 : 2), line.points.allSatisfy({ positions.indices.contains(Int($0)) }) else {
        throw GeometryFault("A curve has fewer points than it needs.")
      }
    }
    var edges: Int?
    for (name, column) in columns {
      let count = switch column.domain { case .point: pointCount; case .face: faceCount; case .corner: corners.count
      case .edge: { if edges == nil { edges = PolyTopology(self).edges.count }; return edges! }() }
      guard column.values.count == count * column.kind.width else { throw GeometryFault("The values of \"\(name)\" do not fit the mesh.") }
      guard column.values.allSatisfy(\.isFinite) else { throw GeometryFault("\"\(name)\" went out to infinity.") }
    }
  }

  static func tooLarge(_ count: Int) -> GeometryFault {
    GeometryFault("This would make \(count.formatted(.number.locale(Locale(identifier: "en_US")))) points; the most is 4,000,000.")
  }
  /// To ask before the work, not after.
  static func checkSize(_ points: Int) throws { if points > mostPoints { throw tooLarge(points) } }
}

/// Identities of what operations make: worked out from the operation, what it was made from and a count, so the same change gives
/// the same identities every time.
public enum PolyID {
  /// Spreads the bits (SplitMix64).
  static func spread(_ value: UInt64) -> UInt64 {
    var z = value &+ 0x9E37_79B9_7F4A_7C15
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  /// Of something that was there from the start, by its number.
  public static func number(_ i: Int) -> UInt64 { spread(UInt64(i)) }
  /// Of an operation, by the id of its node.
  public static func operation(_ node: String) -> UInt64 {
    spread(node.utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 })
  }
  public static func made(by operation: UInt64, from parent: UInt64, _ count: Int = 0) -> UInt64 {
    spread(spread(operation ^ (parent &* 0xD6E8_FEB8_6659_FD93)) &+ UInt64(bitPattern: Int64(count)))
  }
  /// Of an edge, by its two points, either way round.
  public static func edge(_ a: UInt64, _ b: UInt64) -> UInt64 { spread(min(a, b) ^ spread(max(a, b))) }

  /// As picks and commands write it.
  public static func text(_ id: UInt64) -> String { String(id, radix: 16) }
  public static func read(_ text: String) -> UInt64? { UInt64(text, radix: 16) }
}
