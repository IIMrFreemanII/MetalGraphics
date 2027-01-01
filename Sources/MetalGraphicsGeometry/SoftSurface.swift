import simd

/// The surface of a thing whose points go their own ways: these points, the triangles between them, and what is drawn of it, each vertex of which goes with one of them.
public struct SoftSurface: Sendable {
  public private(set) var points: [SIMD3<Float>], triangles: [SIMD3<UInt32>]
  public private(set) var drawn: DrawnMesh
  /// The point of each vertex that is drawn.
  public let of: [Int32]
  /// Of a surface that was split, the two points that each of its last points is halfway between, and the two vertices so for its last vertices. Both of a pair come before it.
  public let points2: [SIMD2<Int32>], vertices2: [SIMD2<UInt32>]

  /// As operations give it.
  public init(_ mesh: PolyMesh) {
    (points2, vertices2) = ([], [])
    (drawn, of) = mesh.drawnFrom()
    points = mesh.positions
    triangles = Self.between(drawn.indices, of)
  }
  /// As it was drawn: vertices at the very same place are one point.
  public init(_ drawn: DrawnMesh) {
    var seen = [SIMD3<Float>: Int32](minimumCapacity: drawn.positions.count), points = [SIMD3<Float>]()
    (points2, vertices2) = ([], [])
    self.drawn = drawn
    of = drawn.positions.map { p in
      if let old = seen[p] { return old }
      seen[p] = Int32(points.count)
      points.append(p)
      return Int32(points.count - 1)
    }
    self.points = points
    triangles = Self.between(drawn.indices, of)
  }

  /// Those that have three points.
  private static func between(_ indices: [UInt32], _ of: [Int32]) -> [SIMD3<UInt32>] {
    var triangles = [SIMD3<UInt32>]()
    triangles.reserveCapacity(indices.count / 3)
    for t in 0..<indices.count / 3 {
      let a = of[Int(indices[3 * t])], b = of[Int(indices[3 * t + 1])], c = of[Int(indices[3 * t + 2])]
      if a != b, b != c, c != a { triangles.append([UInt32(a), UInt32(b), UInt32(c)]) }
    }
    return triangles
  }

  /// Makes it so many times as large along its axes, which none of these numbers turns round.
  public mutating func stretch(_ by: SIMD3<Float>) {
    for i in points.indices { points[i] *= by }
    for i in drawn.positions.indices {
      drawn.positions[i] *= by
      drawn.normals[i] = normalize(drawn.normals[i] / by)
    }
  }
  /// How large all its triangles are together.
  public var area: Float { triangles.reduce(0) { $0 + length(cross(points[Int($1.y)] - points[Int($1.x)], points[Int($1.z)] - points[Int($1.x)])) / 2 } }
  /// The numbers of all points that a triangle has.
  public var used: [Int] {
    var isUsed = [Bool](repeating: false, count: points.count)
    for t in triangles { for i in [t.x, t.y, t.z] { isUsed[Int(i)] = true } }
    return isUsed.indices.filter { isUsed[$0] }
  }
}

extension SoftSurface {
  private init(points: [SIMD3<Float>], drawn: DrawnMesh, of: [Int32], _ points2: [SIMD2<Int32>], _ vertices2: [SIMD2<UInt32>]) {
    (self.points, self.drawn, self.of, self.points2, self.vertices2) = (points, drawn, of, points2, vertices2)
    triangles = Self.between(drawn.indices, of)
  }

  /// The same surface with every side that is longer than `longest` halved, again and again, so that it can bend between its corners. A side is told by its two points, so the triangles at it are of one
  /// mind and nothing opens. What there was keeps its numbers and comes first. The wireframe goes on showing the sides that it showed, in halves, and none of those that are new within a triangle.
  public func split(longest: Float) -> SoftSurface {
    precondition(longest > 0)
    var surface = self
    while let next = surface.halved(longest) { surface = next }
    return surface
  }

  /// Every side that is too long halved once: nil when there is none.
  private func halved(_ longest: Float) -> SoftSurface? {
    var points = points, of = of, drawn = drawn, indices = [UInt32](), inner = [UInt8](), isSplit = false, points2 = points2, vertices2 = vertices2
    // The middles that there are, by the two points and by the two vertices at their ends.
    var middlePoint = [SIMD2<Int32>: Int32](), middleVertex = [SIMD2<UInt32>: UInt32]()
    indices.reserveCapacity(drawn.indices.count)
    inner.reserveCapacity(drawn.indices.count / 3)
    func far(_ a: UInt32, _ b: UInt32) -> Float { distance(points[Int(of[Int(a)])], points[Int(of[Int(b)])]) }
    func middle(_ a: UInt32, _ b: UInt32) -> UInt32 {
      let pair = SIMD2(min(a, b), max(a, b))
      if let old = middleVertex[pair] { return old }
      let (i, j) = (Int(pair.x), Int(pair.y)), ends = SIMD2(min(of[i], of[j]), max(of[i], of[j]))
      let point: Int32
      if let old = middlePoint[ends] {
        point = old
      } else {
        point = Int32(points.count)
        middlePoint[ends] = point
        points2.append(ends)
        points.append((points[Int(ends.x)] + points[Int(ends.y)]) / 2)
      }
      let made = UInt32(drawn.positions.count), sum = drawn.normals[i] + drawn.normals[j], size = length(sum)
      drawn.positions.append((drawn.positions[i] + drawn.positions[j]) / 2)
      drawn.normals.append(size > 1e-6 ? sum / size : drawn.normals[i])
      drawn.uv.append((drawn.uv[i] + drawn.uv[j]) / 2)
      of.append(point)
      vertices2.append(pair)
      middleVertex[pair] = made
      return made
    }
    /// A triangle, and for each of its sides from each corner on whether the wireframe leaves it out.
    func add(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ ab: UInt8, _ bc: UInt8, _ ca: UInt8) {
      indices += [a, b, c]
      inner.append(ab | bc << 1 | ca << 2)
    }
    for t in 0..<drawn.indices.count / 3 {
      var v = SIMD3(drawn.indices[3 * t], drawn.indices[3 * t + 1], drawn.indices[3 * t + 2])
      let bits = drawn.inner.isEmpty ? 0 : drawn.inner[t]
      var hidden = SIMD3<UInt8>(bits & 1, bits >> 1 & 1, bits >> 2 & 1)
      let long = [far(v.x, v.y) > longest, far(v.y, v.z) > longest, far(v.z, v.x) > longest], many = long.filter { $0 }.count
      if many > 0 { isSplit = true }
      // Turned so that with one it is the first side, and with two the first two.
      if many == 1 || many == 2 {
        let first = many == 1 ? long.firstIndex(of: true)! : (long.firstIndex(of: false)! + 1) % 3
        v = SIMD3(v[first], v[(first + 1) % 3], v[(first + 2) % 3])
        hidden = SIMD3(hidden[first], hidden[(first + 1) % 3], hidden[(first + 2) % 3])
      }
      let (a, b, c) = (v.x, v.y, v.z), (ab, bc, ca) = (hidden.x, hidden.y, hidden.z)
      switch many {
      case 0: add(a, b, c, ab, bc, ca)
      case 1:
        let m = middle(a, b)
        add(a, m, c, ab, 1, ca)
        add(m, b, c, ab, bc, 1)
      case 2:
        let m = middle(a, b), n = middle(b, c)
        add(m, b, n, ab, bc, 1)
        // The four corners that are left are cut the shorter way across.
        if far(a, n) <= far(m, c) {
          add(a, m, n, ab, 1, 1)
          add(a, n, c, 1, bc, ca)
        } else {
          add(a, m, c, ab, 1, ca)
          add(m, n, c, 1, bc, 1)
        }
      default:
        let m = middle(a, b), n = middle(b, c), o = middle(c, a)
        add(a, m, o, ab, 1, ca)
        add(m, b, n, ab, bc, 1)
        add(o, n, c, 1, bc, ca)
        add(m, n, o, 1, 1, 1)
      }
    }
    guard isSplit else { return nil }
    drawn.indices = indices
    drawn.inner = inner
    return SoftSurface(points: points, drawn: drawn, of: of, points2, vertices2)
  }

  /// What its last points have of something that each of its first ones has: `middle` of what the two have that each is halfway between.
  public func spread<T>(_ values: [T], overPoints: Bool, _ middle: (T, T) -> T) -> [T] {
    var values = values
    if overPoints {
      for pair in points2 { values.append(middle(values[Int(pair.x)], values[Int(pair.y)])) }
    } else {
      for pair in vertices2 { values.append(middle(values[Int(pair.x)], values[Int(pair.y)])) }
    }
    return values
  }

  /// Its form in even triangles whose sides are about so long, for what others meet in place of what is drawn: sharp edges stay, all smaller detail goes. It is closed when this is, and looks the same way.
  /// Something rough is full of sharp edges, and with these it would have many times as many triangles: there they are rounded off.
  public func even(edge: Float, _ goOn: @escaping () throws -> Void = {}) throws -> SoftSurface {
    var number = [Int](repeating: -1, count: points.count), kept = [SIMD3<Float>](), faces = [[Int]]()
    faces.reserveCapacity(triangles.count)
    for t in triangles {
      faces.append([t.x, t.y, t.z].map { i in
        if number[Int(i)] < 0 {
          number[Int(i)] = kept.count
          kept.append(points[Int(i)])
        }
        return number[Int(i)]
      })
    }
    let mesh = PolyMesh(points: kept, faces: faces), expected = area / (0.433 * edge * edge)
    func made(sharp: Bool) throws -> SoftSurface {
      let step = GeometryNode(id: "even", kind: .triangles, settings: ["edge": .number(Double(edge)), "sharp": .flag(sharp)])
      return SoftSurface(try mesh.inTriangles(OperationInput(step, mesh, goOn: goOn)))
    }
    let sharp = try made(sharp: true)
    guard Float(sharp.triangles.count) > 2.5 * expected + 200 else { return sharp }
    let smooth = try made(sharp: false)
    return smooth.triangles.count < sharp.triangles.count ? smooth : sharp
  }

  /// Its points moved inwards, so that each of the planes in which their triangles lie is `by` farther in: for what has to stay that much inside of the surface. A point goes no farther than three times
  /// that, and one of no triangle stays.
  public func inset(by: Float) -> [SIMD3<Float>] {
    // What each point's way has to make up for, the planes weighed by their triangles.
    var sums = [(x: SIMD3<Double>, y: SIMD3<Double>, z: SIMD3<Double>, way: SIMD3<Double>, area: Double)](repeating: (.zero, .zero, .zero, .zero, 0), count: points.count)
    for t in triangles {
      let a = SIMD3<Double>(points[Int(t.x)]), up = cross(SIMD3<Double>(points[Int(t.y)]) - a, SIMD3<Double>(points[Int(t.z)]) - a), size = length(up)
      guard size > 0 else { continue }
      let n = up / size, area = size / 2
      for i in [Int(t.x), Int(t.y), Int(t.z)] {
        sums[i].x += n * (n.x * area)
        sums[i].y += n * (n.y * area)
        sums[i].z += n * (n.z * area)
        sums[i].way += n * area
        sums[i].area += area
      }
    }
    let far = 3 * abs(Double(by))
    return points.indices.map { i in
      let sum = sums[i], held = 1e-4 * sum.area
      let x = sum.x + SIMD3(held, 0, 0), y = sum.y + SIMD3(0, held, 0), z = sum.z + SIMD3(0, 0, held), size = dot(x, cross(y, z))
      guard size > 0 else { return points[i] }
      let to = sum.way * -Double(by)
      var d = SIMD3(dot(to, cross(y, z)), dot(x, cross(to, z)), dot(x, cross(y, to))) / size
      let long = length(d)
      if long > far { d *= far / long }
      return points[i] + SIMD3<Float>(d)
    }
  }
}
