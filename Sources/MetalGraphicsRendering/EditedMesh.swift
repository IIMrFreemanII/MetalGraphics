import MetalGraphicsGeometry
import simd

/// A mesh that is worked on by hand: finds the points, edges and faces under the pointer, and holds what it takes to draw them.
/// Made once for each mesh, off the main thread when it is large.
public final class EditedMesh: Equatable, Sendable {
  public let mesh: PolyMesh
  public let topology: PolyTopology
  /// The faces in triangles, one face after the other, by their points.
  let triangles: [UInt32]
  /// Where the triangles of each face start, and the end of the last.
  let firstTriangle: [Int32]
  private let rays: MeshRays
  let middle: SIMD3<Float>, size: Float
  /// How long an edge is on the average.
  let edgeLength: Float

  public static func == (a: EditedMesh, b: EditedMesh) -> Bool { a === b }

  public init(_ mesh: PolyMesh) {
    self.mesh = mesh
    topology = PolyTopology(mesh)
    var triangles = [UInt32](), first: [Int32] = [0]
    triangles.reserveCapacity(3 * max(0, mesh.corners.count - 2 * mesh.faceCount))
    first.reserveCapacity(mesh.faceCount + 1)
    for f in 0..<mesh.faceCount {
      for t in mesh.triangles(of: f) { for k in 0..<3 { triangles.append(UInt32(mesh.corners[t[k]])) } }
      first.append(Int32(triangles.count / 3))
    }
    self.triangles = triangles
    firstTriangle = first
    rays = MeshRays(mesh.positions, triangles)
    let box = mesh.isEmpty ? (min: SIMD3<Float>.zero, max: SIMD3<Float>.zero) : mesh.bounds
    middle = (box.min + box.max) / 2
    size = simd_distance(box.min, box.max)
    edgeLength = topology.edges.reduce(0) { $0 + simd_distance(mesh.positions[Int($1.x)], mesh.positions[Int($1.y)]) } / Float(max(1, topology.edges.count))
  }

  func face(of triangle: Int) -> Int {
    var low = 0, high = mesh.faceCount - 1
    while low < high {
      let half = (low + high + 1) / 2
      if Int(firstTriangle[half]) <= triangle { low = half } else { high = half - 1 }
    }
    return low
  }

  public func count(_ domain: PolyDomain) -> Int {
    switch domain {
    case .point: mesh.pointCount
    case .edge: topology.edges.count
    default: mesh.faceCount
    }
  }

  /// The middle of a point, edge or face.
  public func center(_ domain: PolyDomain, _ i: Int) -> SIMD3<Float> {
    switch domain {
    case .point: mesh.positions[i]
    case .edge: (mesh.positions[Int(topology.edges[i].x)] + mesh.positions[Int(topology.edges[i].y)]) / 2
    default: mesh.center(i)
    }
  }

  /// How the mesh is looked at: where its places show in the viewport, and what hides them.
  public struct View {
    public let mesh: EditedMesh
    public let size: SIMD2<Float>
    /// What lies behind the mesh itself is picked as well.
    public let seesThrough: Bool
    private static let large = 3 * 20_000
    private let toClip: simd_float4x4, toMesh: simd_float4x4
    private let camera: OrbitCamera
    private let eye: SIMD3<Float>, back: SIMD3<Float>?

    public init?(_ mesh: EditedMesh, _ camera: OrbitCamera, size: SIMD2<Float>, transform: SceneTransform, seesThrough: Bool = false) {
      let matrix = transform.matrix
      guard size.min() > 0, abs(matrix.determinant) > 1e-20 else { return nil }
      (self.mesh, self.camera, self.size, self.seesThrough) = (mesh, camera, size, seesThrough)
      toClip = camera.viewProjection(aspect: size.x / size.y) * matrix
      toMesh = matrix.inverse
      eye = Self.point(toMesh, camera.position)
      let away = -camera.ray(at: size / 2, viewportSize: size).direction
      back = camera.projection == .orthographic ? simd_normalize(Self.way(toMesh, away)) : nil
    }

    private static func point(_ m: simd_float4x4, _ p: SIMD3<Float>) -> SIMD3<Float> { let q = m * SIMD4(p, 1); return [q.x, q.y, q.z] }
    private static func way(_ m: simd_float4x4, _ v: SIMD3<Float>) -> SIMD3<Float> { let q = m * SIMD4(v, 0); return [q.x, q.y, q.z] }

    /// Where a place of the mesh shows in the viewport, in points from its top left. Nil behind the camera.
    public func screen(_ p: SIMD3<Float>) -> SIMD2<Float>? {
      let clip = toClip * SIMD4(p, 1)
      guard clip.w > 0, clip.z >= 0 else { return nil }
      return size * (SIMD2(clip.x, -clip.y) / clip.w + 1) / 2
    }

    /// The ray under a point of the viewport, in the mesh's own space.
    public func ray(at point: SIMD2<Float>) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
      let ray = camera.ray(at: point, viewportSize: size)
      return (Self.point(toMesh, ray.origin), Self.way(toMesh, ray.direction))
    }

    /// Whether nothing of the mesh lies in front of a place on it.
    public func isVisible(_ p: SIMD3<Float>) -> Bool {
      if seesThrough { return true }
      let from = back.map { p + $0 * (2 * mesh.size + 1) } ?? eye
      return mesh.rays.hit(mesh.mesh.positions, mesh.triangles, from, p - from, limit: 0.9998) == nil
    }

    /// The face under a point of the viewport, and the place on it in the mesh's own space.
    public func face(at point: SIMD2<Float>) -> (face: Int, place: SIMD3<Float>)? {
      var (origin, direction) = ray(at: point)
      // Without perspective there is something to see behind the camera's place as well.
      if let back { origin += back * (simd_distance(origin, mesh.middle) + mesh.size) }
      guard let hit = mesh.rays.hit(mesh.mesh.positions, mesh.triangles, origin, direction) else { return nil }
      return (mesh.face(of: hit.triangle), origin + direction * hit.distance)
    }

    /// The point, edge or face at a point of the viewport: a face right under it, a point or an edge up to `reach` away.
    public func element(at point: SIMD2<Float>, _ domain: PolyDomain, reach: Float = 10) -> Int? {
      var near = [(index: Int, distance: Float, place: SIMD3<Float>)]()
      // In a large mesh only what bounds the face under the pointer: nothing of the face's own side is nearer.
      let under = mesh.triangles.count > Self.large && !seesThrough ? face(at: point).map { mesh.mesh.face($0.face) } : nil
      switch domain {
      case .point:
        for i in under.map({ $0.map { Int(mesh.mesh.corners[$0]) } }) ?? Array(mesh.mesh.positions.indices) {
          let p = mesh.mesh.positions[i]
          guard let q = screen(p) else { continue }
          let distance = simd_distance(q, point)
          if distance <= reach { near.append((i, distance, p)) }
        }
      case .edge:
        for i in under.map({ $0.map { Int(mesh.topology.edgeOf[$0]) } }) ?? Array(mesh.topology.edges.indices) {
          let ends = mesh.topology.edges[i]
          let a = mesh.mesh.positions[Int(ends.x)], b = mesh.mesh.positions[Int(ends.y)]
          guard let (distance, part) = distance(point, a, b), distance <= reach else { continue }
          near.append((i, distance, simd_mix(a, b, SIMD3(repeating: part))))
        }
      default: return face(at: point)?.face
      }
      near.sort { $0.distance < $1.distance }
      return near.prefix(32).first { isVisible($0.place) }?.index
    }

    /// How far a point of the viewport is from an edge, and at which part of the edge it is nearest.
    private func distance(_ point: SIMD2<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> (Float, Float)? {
      let p = toClip * SIMD4(a, 1), q = toClip * SIMD4(b, 1)
      // Only the part in front of the camera.
      var low: Float = 0, high: Float = 1
      if p.z < 0 { guard q.z > 0 else { return nil }; low = p.z / (p.z - q.z) } else if q.z < 0 { high = p.z / (p.z - q.z) }
      let u = simd_mix(p, q, SIMD4(repeating: low)), v = simd_mix(p, q, SIMD4(repeating: high))
      guard u.w > 0, v.w > 0 else { return nil }
      let s = size * (SIMD2(u.x, -u.y) / u.w + 1) / 2, e = size * (SIMD2(v.x, -v.y) / v.w + 1) / 2, line = e - s
      let length = simd_length_squared(line), t = length > 0 ? min(1, max(0, simd_dot(point - s, line) / length)) : 0
      // Back from the picture to the edge itself.
      let part = t * u.w / (t * u.w + (1 - t) * v.w)
      return (simd_distance(point, s + t * line), low + (high - low) * part)
    }

    /// Everything whose middle shows inside a box in the viewport.
    public func elements(in a: SIMD2<Float>, _ b: SIMD2<Float>, _ domain: PolyDomain) -> PolyPick {
      let low = simd_min(a, b), high = simd_max(a, b)
      return PolyPick(domain, (0..<mesh.count(domain)).map { i in
        let p = mesh.center(domain, i)
        guard let q = screen(p), q.x >= low.x, q.y >= low.y, q.x <= high.x, q.y <= high.y else { return false }
        return isVisible(p)
      })
    }
  }
}
