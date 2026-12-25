import simd

/// Where a list starts. All lie round the origin with +y up; UV is counter-clockwise seen from outside.
extension PolyMesh {
  static func cube(_ x: OperationInput) throws -> PolyMesh {
    let size = x.vector("size"), n = x.counts("segments")
    let all = (n.x + 1) * (n.y + 1) * (n.z + 1), within = max(0, n.x - 1) * max(0, n.y - 1) * max(0, n.z - 1)
    try checkSize(all - within)
    var points = [SIMD3<Float>](), number = [Int: Int32](), corners = [Int32](), starts: [Int32] = [0], uv = [Float]()
    func point(_ at: SIMD3<Int>) -> Int32 {
      let key = at.x + (n.x + 1) * (at.y + (n.y + 1) * at.z)
      if let old = number[key] { return old }
      var p = SIMD3<Float>.zero
      for k in 0..<3 { p[k] = (Float(at[k]) / Float(n[k]) - 0.5) * size[k] }
      let new = Int32(points.count)
      points.append(p)
      number[key] = new
      return new
    }
    // For the sides towards −x, +x, −y, +y, −z, +z: the axis that u runs along and that v runs along, with their signs.
    let across: [(u: Int, su: Int, v: Int, sv: Int)] = [(2, 1, 1, 1), (2, -1, 1, 1), (0, 1, 2, 1), (0, 1, 2, -1), (0, -1, 1, 1), (0, 1, 1, 1)]
    for axis in 0..<3 {
      let a = (axis + 1) % 3, b = (axis + 2) % 3
      for side in 0..<2 {
        let map = across[axis * 2 + side]
        for i in 0..<n[a] {
          try x.goOn()
          for j in 0..<n[b] {
            var ring = [(i, j), (i + 1, j), (i + 1, j + 1), (i, j + 1)].map { da, db in
              var at = SIMD3<Int>.zero
              at[axis] = side * n[axis]
              at[a] = da
              at[b] = db
              return at
            }
            if side == 0 { ring.reverse() }
            for at in ring {
              corners.append(point(at))
              let u = Float(at[map.u]) / Float(n[map.u]), v = Float(at[map.v]) / Float(n[map.v])
              uv.append(map.su > 0 ? u : 1 - u)
              uv.append(map.sv > 0 ? v : 1 - v)
            }
            starts.append(Int32(corners.count))
          }
        }
      }
    }
    var mesh = PolyMesh(positions: points, corners: corners, starts: starts)
    mesh.columns[Self.uv] = PolyColumn(.corner, .pair, uv)
    return mesh
  }

  static func sphere(_ x: OperationInput) throws -> PolyMesh {
    let radius = x.float("radius"), around = x.int("segments"), rings = x.int("rings")
    try checkSize(around * (rings - 1) + 2)
    var made = Made()
    made.points.append([0, -radius, 0])
    for j in 1..<rings {
      try x.goOn()
      let down = Float.pi * Float(j) / Float(rings)
      for k in 0..<around {
        let turn = 2 * Float.pi * Float(k) / Float(around)
        made.points.append([radius * sin(down) * sin(turn), -radius * cos(down), radius * sin(down) * cos(turn)])
      }
    }
    let north = made.points.count
    made.points.append([0, radius, 0])
    func point(_ j: Int, _ k: Int) -> Int { 1 + (j - 1) * around + k % around }
    for j in 0..<rings {
      try x.goOn()
      let v0 = Float(j) / Float(rings), v1 = Float(j + 1) / Float(rings)
      for k in 0..<around {
        let u0 = Float(k) / Float(around), u1 = Float(k + 1) / Float(around), middle = (Float(k) + 0.5) / Float(around)
        if j == 0 {
          made.face([0, point(1, k + 1), point(1, k)], [[middle, 0], [u1, v1], [u0, v1]])
        } else if j == rings - 1 {
          made.face([point(j, k), point(j, k + 1), north], [[u0, v0], [u1, v0], [middle, 1]])
        } else {
          made.face([point(j, k), point(j, k + 1), point(j + 1, k + 1), point(j + 1, k)], [[u0, v0], [u1, v0], [u1, v1], [u0, v1]])
        }
      }
    }
    return made.mesh { _, _ in false }
  }

  static func cylinder(_ x: OperationInput) throws -> PolyMesh {
    let radius = x.float("radius"), height = x.float("height"), around = x.int("segments"), rings = x.int("rings"), caps = x.flag("caps")
    try checkSize(around * (rings + 1))
    var made = Made()
    var circle = [SIMD2<Float>]()  // x, z of one round
    for k in 0..<around {
      let turn = 2 * Float.pi * Float(k) / Float(around)
      circle.append([sin(turn), cos(turn)])
    }
    for j in 0...rings {
      try x.goOn()
      let y = (Float(j) / Float(rings) - 0.5) * height
      for c in circle { made.points.append([c.x * radius, y, c.y * radius]) }
    }
    func point(_ j: Int, _ k: Int) -> Int { j * around + k % around }
    for j in 0..<rings {
      try x.goOn()
      let v0 = Float(j) / Float(rings), v1 = Float(j + 1) / Float(rings)
      for k in 0..<around {
        let u0 = Float(k) / Float(around), u1 = Float(k + 1) / Float(around)
        made.face([point(j, k), point(j, k + 1), point(j + 1, k + 1), point(j + 1, k)], [[u0, v0], [u1, v0], [u1, v1], [u0, v1]])
      }
    }
    if caps {
      // Seen from outside, the picture's up is −z on top and +z below.
      made.face((0..<around).map { point(rings, $0) }, circle.map { [0.5 + 0.5 * $0.x, 0.5 - 0.5 * $0.y] })
      made.face((0..<around).reversed().map { point(0, $0) }, circle.reversed().map { [0.5 + 0.5 * $0.x, 0.5 + 0.5 * $0.y] })
    }
    let top = rings * around
    return made.mesh { a, b in caps && (b < around && a < around || a >= top && b >= top) }
  }

  static func torus(_ x: OperationInput) throws -> PolyMesh {
    let radius = x.float("radius"), tube = x.float("tube"), around = x.int("segments"), sides = x.int("sides")
    guard tube < radius else { throw GeometryFault("The tube is thicker than the hole allows: Tube must be less than Radius.") }
    try checkSize(around * sides)
    var made = Made()
    for j in 0..<sides {
      try x.goOn()
      let up = 2 * Float.pi * Float(j) / Float(sides)
      for k in 0..<around {
        let turn = 2 * Float.pi * Float(k) / Float(around), far = radius + tube * cos(up)
        made.points.append([far * sin(turn), tube * sin(up), far * cos(turn)])
      }
    }
    func point(_ j: Int, _ k: Int) -> Int { (j % sides) * around + k % around }
    for j in 0..<sides {
      try x.goOn()
      let v0 = Float(j) / Float(sides), v1 = Float(j + 1) / Float(sides)
      for k in 0..<around {
        let u0 = Float(k) / Float(around), u1 = Float(k + 1) / Float(around)
        made.face([point(j, k), point(j, k + 1), point(j + 1, k + 1), point(j + 1, k)], [[u0, v0], [u1, v0], [u1, v1], [u0, v1]])
      }
    }
    return made.mesh { _, _ in false }
  }

  static func grid(_ x: OperationInput) throws -> PolyMesh {
    let width = x.float("width"), depth = x.float("depth"), columns = x.int("columns"), rows = x.int("rows")
    try checkSize((columns + 1) * (rows + 1))
    var made = Made()
    for z in 0...rows {
      try x.goOn()
      for i in 0...columns { made.points.append([(Float(i) / Float(columns) - 0.5) * width, 0, (Float(z) / Float(rows) - 0.5) * depth]) }
    }
    for z in 0..<rows {
      try x.goOn()
      let v0 = 1 - Float(z) / Float(rows), v1 = 1 - Float(z + 1) / Float(rows)
      for i in 0..<columns {
        let a = z * (columns + 1) + i, u0 = Float(i) / Float(columns), u1 = Float(i + 1) / Float(columns)
        made.face([a, a + columns + 1, a + columns + 2, a + 1], [[u0, v0], [u0, v1], [u1, v1], [u1, v0]])
      }
    }
    return made.mesh()
  }

  /// Points, faces and their UV as a source lays them down.
  private struct Made {
    var points = [SIMD3<Float>]()
    private var corners = [Int32](), starts: [Int32] = [0], uv = [Float]()

    mutating func face(_ points: [Int], _ places: [SIMD2<Float>]) {
      for (p, at) in zip(points, places) {
        corners.append(Int32(p))
        uv.append(at.x)
        uv.append(at.y)
      }
      starts.append(Int32(corners.count))
    }

    /// `hard` says for the edge between two points whether it shows as sharp; without it the angle decides.
    func mesh(hard: ((Int, Int) -> Bool)? = nil) -> PolyMesh {
      var mesh = PolyMesh(positions: points, corners: corners, starts: starts)
      mesh.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, uv)
      if let hard {
        mesh.columns[PolyMesh.hard] = PolyColumn(.edge, .number, PolyTopology(mesh).edges.map { hard(Int($0.x), Int($0.y)) ? 1 : 0 })
      }
      return mesh
    }
  }
}
