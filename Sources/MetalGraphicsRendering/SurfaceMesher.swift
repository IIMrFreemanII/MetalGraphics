import Foundation
import simd

/// A regular lattice of sampled positions, U varying fastest. A wrapped
/// lattice omits the duplicated final column. Counts are nodes, not cells.
public struct SurfaceCage: Sendable {
  public let positions: [SIMD3<Float>]
  public let columns, rows: Int
  public let wrapped: Bool

  private static func check(_ w: Int, _ h: Int, _ wrapped: Bool) throws {
    guard w >= (wrapped ? 3 : 2), h >= 2, w <= 1_000_000 / h else {
      throw GeometryInputError.points
    }
  }

  public init(positions: [SIMD3<Float>], columns: Int, rows: Int, wrapped: Bool = false) throws {
    try Self.check(columns, rows, wrapped)
    guard positions.count == columns * rows,
      positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
    else { throw GeometryInputError.points }
    self.positions = positions
    self.columns = columns
    self.rows = rows
    self.wrapped = wrapped
  }

  public init(panel: SurfacePanel, columns: Int, rows: Int, wrapped: Bool = false) throws {
    try Self.check(columns, rows, wrapped)
    let cells = wrapped ? columns : columns - 1
    var pts = [SIMD3<Float>]()
    pts.reserveCapacity(columns * rows)
    for j in 0..<rows {
      for i in 0..<columns {
        pts.append(panel.point(Float(i) / Float(cells), Float(j) / Float(rows - 1)))
      }
    }
    try self.init(positions: pts, columns: columns, rows: rows, wrapped: wrapped)
  }
}

/// A baked open surface, with welded periodic U when requested. Normals
/// use analytic derivatives of the same tensor interpolant as the positions.
public struct SurfaceGrid: Sendable {
  public let positions, normals: [SIMD3<Float>]
  public let indices: [UInt32]
  public let columns, rows: Int
  public let wrapped: Bool

  /// Materialize editor polygons on demand. Display previews can keep the
  /// flat arrays without allocating an Array per triangle.
  public var geometry: Geometry {
    var faces = [[Int]]()
    faces.reserveCapacity(indices.count / 3)
    for i in stride(from: 0, to: indices.count, by: 3) {
      faces.append([Int(indices[i]), Int(indices[i + 1]), Int(indices[i + 2])])
    }
    return Geometry(surface: PolygonSurface(points: positions, primitives: faces))
  }

  /// Use the generated vertices as the outer skin. The shell builder
  /// queries only grid nodes in this untrimmed path.
  public func validatedShell(
    flipped: Bool = false, thickness: Float, minimumThickness: Float? = nil,
    gap: Float = 0, radius: Float = 0, segments: Int = 3
  ) throws -> Geometry {
    let cells = wrapped ? columns : columns - 1
    let mesh = SurfacePanel { u, v in
      let x = Int((u * Float(cells)).rounded()) % columns
      let y = Int((v * Float(rows - 1)).rounded())
      return positions[y * columns + x]
    }
    return try mesh.validatedShell(
      cells, rows - 1, wrapped: wrapped, flipped: flipped, thickness: thickness,
      minimumThickness: minimumThickness, gap: gap, segments: segments, radius: { _, _ in radius })
  }
}

/// Build-time batch. One packed dispatch generates positions, analytic normals
/// and local triangle indices. CPU and GPU share the exact same basis table.
public enum SurfaceMesher {
  public struct Bake: Sendable {
    public let meshes: [SurfaceGrid]
    public let backend: String
  }

  private static let metal = try? SurfaceCompute()
  public static func generate(
    _ cages: [SurfaceCage], subdivisions: Int = 2, accelerated: Bool = true
  ) throws -> Bake {
    let batch = try GridBatch(cages, subdivisions: subdivisions)
    if accelerated, let metal, let result = try? metal.generate(batch) {
      return Bake(meshes: result, backend: "metal")
    }
    return Bake(meshes: try batch.reference(), backend: "cpu")
  }
}

typealias GridVector = SIMD3<Float>
private typealias V4 = SIMD4<Float>
private typealias U4 = SIMD4<UInt32>

/// Quintic Hermite interpolation with centered first and second derivatives
/// at each node. Both polynomials touching a node use the same 2-jet, so
/// an interpolated surface is C² across the full grid, including corners.
struct GridBasis {
  let indices: SIMD4<UInt32>
  let weights, derivative: SIMD4<Float>

  init(_ outputIndex: Int, count: Int, stride: Int, wrapped: Bool) {
    let i = min(outputIndex / stride, wrapped ? count - 1 : count - 2)
    let t = Double(outputIndex - i * stride) / Double(stride)
    let s = 1 - t
    let q = t * t * t * (10 + t * (6 * t - 15))
    let dq = 30 * t * t * s * s
    // Basis for the endpoint slopes and accelerations, and their derivatives.
    let a = t * s * s * s * (1 + 3 * t)
    let b = -s * t * t * t * (1 + 3 * s)
    let c = 0.5 * t * t * s * s * s
    let d = 0.5 * s * s * t * t * t
    let da = s * s * (1 + 2 * t - 15 * t * t)
    let db = t * t * (1 + 2 * s - 15 * s * s)
    let dc = t * s * s * (1 - 2.5 * t)
    let dd = -s * t * t * (1 - 2.5 * s)
    func combine(
      _ left: Double, _ right: Double, _ a: Double, _ b: Double, _ c: Double, _ d: Double
    ) -> V4 {
      var w = SIMD4<Double>(
        c - 0.5 * a, left - 0.5 * b - 2 * c + d,
        right + 0.5 * a + c - 2 * d, d + 0.5 * b)
      // Linear ghost samples at open boundaries. Fold into the endpoint
      // coefficients; the GPU never needs to read a ghost vertex.
      if !wrapped && i == 0 {
        w.y += 2 * w.x
        w.z -= w.x
        w.x = 0
      }
      if !wrapped && i == count - 2 {
        w.z += 2 * w.w
        w.y -= w.w
        w.w = 0
      }
      return V4(w)
    }
    func index(_ n: Int) -> UInt32 {
      UInt32(wrapped ? (n + count) % count : min(max(n, 0), count - 1))
    }
    indices = [index(i - 1), index(i), index(i + 1), index(i + 2)]
    weights = combine(1 - q, q, a, b, c, d)
    derivative = combine(-dq, dq, da, db, dc, dd)
  }
}

struct GridJob {
  let source, grid, destination: SIMD4<UInt32>
  var columns: Int { Int(grid.z) }
  var rows: Int { Int(grid.w) }
  var wrapped: Bool { destination.z != 0 }
  var cells: Int { wrapped ? columns : columns - 1 }
  var vertices: Int { columns * rows }
  var elements: Int { cells * (rows - 1) * 6 }
}

struct GridBatch {
  var points = [GridVector]()
  var basis = [GridBasis]()
  var jobs = [GridJob]()
  var vertices = 0
  var elements = 0

  init(_ cages: [SurfaceCage], subdivisions: Int) throws {
    guard (1...16).contains(subdivisions), (1...4096).contains(cages.count) else {
      throw GeometryInputError.points
    }
    var axes = [Int: UInt32]()
    func axis(_ count: Int, _ periodic: Bool, _ size: Int) -> UInt32 {
      let key = periodic ? -count : count
      if let start = axes[key] { return start }
      let start = UInt32(basis.count)
      axes[key] = start
      for i in 0..<size {
        basis.append(GridBasis(i, count: count, stride: subdivisions, wrapped: periodic))
      }
      return start
    }
    for cage in cages {
      let w = cage.wrapped ? cage.columns * subdivisions : (cage.columns - 1) * subdivisions + 1
      let h = (cage.rows - 1) * subdivisions + 1
      guard w <= (1_000_000 - vertices) / h else { throw GeometryInputError.points }
      let x = axis(cage.columns, cage.wrapped, w)
      let y = axis(cage.rows, false, h)
      let job = GridJob(
        source: [UInt32(points.count), UInt32(cage.columns), 0, 0],
        grid: [x, y, UInt32(w), UInt32(h)],
        destination: [UInt32(vertices), UInt32(elements), cage.wrapped ? 1 : 0, 0])
      jobs.append(job)
      points += cage.positions
      vertices += job.vertices
      elements += job.elements
    }
  }

  func reference() throws -> [SurfaceGrid] {
    var positions = [GridVector](repeating: .zero, count: vertices)
    var normals = [GridVector](repeating: .zero, count: vertices)
    var indices = [UInt32](repeating: 0, count: elements)
    for job in jobs {
      for y in 0..<job.rows {
        let v = basis[Int(job.grid.y) + y]
        for x in 0..<job.columns {
          let u = basis[Int(job.grid.x) + x]
          let i = y * job.columns + x
          let target = i + Int(job.destination.x)
          var p = GridVector.zero
          var du = GridVector.zero
          var dv = GridVector.zero
          for j in 0..<4 {
            let base = Int(job.source.x + job.source.y * v.indices[j])
            var row = GridVector.zero
            var tangent = GridVector.zero
            for k in 0..<4 {
              let a = points[base + Int(u.indices[k])]
              row += a * u.weights[k]
              tangent += a * u.derivative[k]
            }
            p += row * v.weights[j]
            du += tangent * v.weights[j]
            dv += row * v.derivative[j]
          }
          positions[target] = p
          normals[target] = normalize(cross(du, dv))
          if x < job.cells, y < job.rows - 1 {
            let start = Int(job.destination.y) + 6 * (job.cells * y + x)
            let a = UInt32(i)
            let b = UInt32(x + 1 < job.columns ? i + 1 : i + 1 - job.columns)
            let c = b + UInt32(job.columns)
            let d = a + UInt32(job.columns)
            indices[start] = a
            indices[start + 1] = b
            indices[start + 2] = c
            indices[start + 3] = a
            indices[start + 4] = c
            indices[start + 5] = d
          }
        }
      }
    }
    return try positions.withUnsafeBufferPointer { p in
      try normals.withUnsafeBufferPointer { n in
        try indices.withUnsafeBufferPointer { i in
          try unpack(p, n, i)
        }
      }
    }
  }

  func unpack(
    _ positions: UnsafeBufferPointer<GridVector>, _ normals: UnsafeBufferPointer<GridVector>,
    _ indices: UnsafeBufferPointer<UInt32>
  ) throws -> [SurfaceGrid] {
    try jobs.map { job in
      let start = Int(job.destination.x)
      let offset = Int(job.destination.y)
      let range = start..<(start + job.vertices)
      for i in range {
        let n = length_squared(normals[i])
        guard length_squared(positions[i]).isFinite, n > 0.99 && n < 1.01 else {
          throw GeometryInputError.topology
        }
      }
      let ids = indices[offset..<(offset + job.elements)]
      for i in stride(from: ids.startIndex, to: ids.endIndex, by: 3) {
        let a = Int(ids[i])
        let b = Int(ids[i + 1])
        let c = Int(ids[i + 2])
        guard max(a, b, c) < job.vertices else { throw GeometryInputError.topology }
        let pa = positions[start + a]
        let face = cross(positions[start + b] - pa, positions[start + c] - pa)
        guard length_squared(face) > 1e-24, length_squared(face).isFinite else {
          throw GeometryInputError.topology
        }
      }
      return SurfaceGrid(
        positions: Array(positions[range]), normals: Array(normals[range]),
        indices: Array(ids), columns: job.columns, rows: job.rows, wrapped: job.wrapped)
    }
  }
}
