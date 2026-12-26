import Foundation
import MetalGraphicsGeometry
import simd

/// How far controls take something: the sum of some drives times others, within limits.
struct DriveSum: Sendable {
  let by, times: [(slot: Int, drive: Drive)]
  let within: ClosedRange<Float>?

  func amount(_ values: [Float], at seconds: Float) -> Float {
    var sum: Float = 0
    for (slot, drive) in by { sum += drive.value(values[slot], at: seconds) }
    for (slot, drive) in times { sum *= drive.value(values[slot], at: seconds) }
    return within.map { min($0.upperBound, max($0.lowerBound, sum)) } ?? sum
  }
}

/// How far a shape of a part goes, by the recipe's `RigOperator.shape`.
struct ShapeDrive: Sendable {
  let name: String
  let sum: DriveSum
  let about: ShapeTurn?
  let side: ShapeSide?
}

/// A part whose points follow controls: shared by every placement of the assembly.
struct ShapedPart: Sendable {
  let drives: [ShapeDrive]
  let blend: ShapeBlend
  /// The point of the surface behind each vertex, as the one "joint" it follows. Vertices along a seam share theirs.
  let weights: [SkinWeight]

  init(_ drives: [ShapeDrive], _ geometry: Geometry, _ mesh: SceneMesh, part: String) throws {
    guard let surface = geometry.surface, geometry.recipe == nil, geometry.deformation == nil, mesh.copies == nil else {
      throw StudioError.invalid("\(part) needs a surface of its own, without copies, to take shapes.")
    }
    let points = surface.points
    // The corners in the order in which the mesh was made from them.
    var corners = [UInt32]()
    corners.reserveCapacity(mesh.indices.count)
    let isLoose = geometry.modelData?.isLoose == true
    if !isLoose, surface.primitives.allSatisfy({ $0.count <= 4 }), geometry.modelData != nil || surface.primitives.allSatisfy({ $0.count == 3 }) {
      for face in surface.primitives {
        for k in 1..<(face.count - 1) { corners += [UInt32(face[0]), UInt32(face[k]), UInt32(face[k + 1])] }
      }
    } else {
      corners = try surface.triangulate(copies: nil, modeled: geometry.modelData != nil, loose: isLoose).indices
    }
    var owner = [UInt32](repeating: .max, count: mesh.positions.count)
    guard corners.count == mesh.indices.count else { throw StudioError.invalid("The mesh of \(part) does not match its surface.") }
    for (corner, vertex) in zip(corners, mesh.indices) {
      guard points[Int(corner)] == mesh.positions[Int(vertex)] else { throw StudioError.invalid("The mesh of \(part) does not match its surface.") }
      owner[Int(vertex)] = corner
    }
    weights = owner.map { $0 == .max ? SkinWeight(0, 0, 0) : SkinWeight(Int($0), Int($0), 0) }

    var steps = [ShapeBlend.Step]()
    for drive in drives {
      let share = drive.side.map { side in points.map(side.share) }
      var ids = [UInt32]()
      if let turn = drive.about {
        guard let all = geometry.modelData?.scalars[drive.name], all.count == points.count else {
          throw StudioError.invalid("The surface of \(part) has no numbers called \(drive.name).")
        }
        var shares = [Float]()
        for i in all.indices {
          let s = all[i] * (share?[i] ?? 1)
          if abs(s) > 1e-6 { ids.append(UInt32(i)); shares.append(s) }
        }
        steps.append(ShapeBlend.Step(ids, .about(turn.center, axis: turn.axis, shares)))
      } else {
        guard let all = geometry.modelData?.vectors?[drive.name], all.count == points.count else {
          throw StudioError.invalid("The surface of \(part) has no vectors called \(drive.name).")
        }
        var moves = [SIMD3<Float>]()
        for i in all.indices {
          let m = all[i] * (share?[i] ?? 1)
          if simd_length_squared(m) > 1e-14 { ids.append(UInt32(i)); moves.append(m) }
        }
        steps.append(ShapeBlend.Step(ids, .along(moves)))
      }
    }
    let triangles = stride(from: 0, to: corners.count, by: 3).map { SIMD3(corners[$0], corners[$0 + 1], corners[$0 + 2]) }
    guard let blend = ShapeBlend(points: points, triangles: triangles, steps: steps) else {
      throw StudioError.invalid("The shapes of \(part) do not fit its surface.")
    }
    self.drives = drives
    self.blend = blend
  }
}

/// One placement's shaped part. The same amounts give the same motion, down to its storage.
struct ShapeMotion {
  let part: ShapedPart
  private var room: ShapeBlend.Room
  private var amounts = [Float]()
  private var motion: VertexMotion?

  init(_ part: ShapedPart) {
    self.part = part
    room = ShapeBlend.Room(part.blend)
  }

  mutating func at(_ values: [Float], _ tick: Int) -> VertexMotion {
    let now = part.drives.map { $0.sum.amount(values, at: Float(tick) / 120) }
    if let motion, now == amounts { return motion }
    amounts = now
    let count = part.blend.points.count
    let matrices = [SkinMatrix](unsafeUninitializedCapacity: count) { raw, made in
      raw.withMemoryRebound(to: SIMD4<Float>.self) { rows in
        part.blend.pose(now, in: &room, into: rows)
      }
      made = count
    }
    let new = VertexMotion(weights: part.weights, matrices: matrices)
    motion = new
    return new
  }
}
