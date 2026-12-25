import simd

struct MeshVertex {
  var position: SIMD4<Float>
  var normal: SIMD4<Float>

  init(_ point: SIMD3<Float>, _ normal: SIMD3<Float>) {
    self.position = SIMD4(point, 1)
    self.normal = SIMD4(normal, 0)
  }
}

/// Rasterization and ray traversal use the same triangles, including the sphere's silhouette.
struct PrimitiveMeshes: Sendable {
  static let shared = PrimitiveMeshes()
  var vertices: [MeshVertex] = []
  var spans: [SceneShape: Range<Int>] = [:]
  /// See `SceneMesh.inner`.
  private var inner: [UInt8] = []
  /// Each shape as a mesh with every point once.
  private(set) var shapes: [SceneShape: (vertices: [StudioVertex], indices: [UInt32])] = [:]
  func innerSides(_ shape: SceneShape) -> [UInt8] { spans[shape].map { Array(inner[$0.lowerBound / 3..<$0.upperBound / 3]) } ?? [] }

  init() {
    typealias V = SIMD3<Float>
    func face(_ normal: V, tangent: V, bitangent: V, center: V) -> [MeshVertex] {
      let u = tangent * 0.5
      let v = bitangent * 0.5
      return [center - u - v, center + u - v, center + u + v,
              center - u - v, center + u + v, center - u + v].map { MeshVertex($0, normal) }
    }
    let x = V(1, 0, 0), y = V(0, 1, 0), z = V(0, 0, 1)
    for (n, u, v) in [(x, y, z), (-x, z, y), (y, z, x), (-y, x, z), (z, x, y), (-z, y, x)] {
      self.vertices += face(n, tangent: u, bitangent: v, center: n * 0.5)
    }
    self.spans[.cube] = 0..<self.vertices.count
    let planeStart = self.vertices.count
    self.vertices += face(y, tangent: z, bitangent: x, center: .zero)
    self.spans[.plane] = planeStart..<self.vertices.count
    self.inner = Array(repeatElement([4, 1], count: self.vertices.count / 6).joined())

    let sphereStart = self.vertices.count
    let rings = 32, segments = 64
    func vertex(_ ring: Int, _ segment: Int) -> MeshVertex {
      let latitude = Float(ring) / Float(rings) * .pi
      let longitude = Float(segment % segments) / Float(segments) * 2 * .pi
      let n: V
      switch ring {
      case 0: n = y
      case rings: n = -y
      default: n = V(sin(latitude) * cos(longitude), cos(latitude), sin(latitude) * sin(longitude))
      }
      return MeshVertex(n * 0.5, n)
    }
    for ring in 0..<rings {
      for segment in 0..<segments {
        let a = vertex(ring, segment), b = vertex(ring, segment + 1)
        let c = vertex(ring + 1, segment), d = vertex(ring + 1, segment + 1)
        // The faces at the poles are triangles.
        if ring > 0 { self.vertices += [a, b, c]; self.inner.append(ring + 1 < rings ? 2 : 0) }
        if ring + 1 < rings { self.vertices += [b, d, c]; self.inner.append(ring > 0 ? 4 : 0) }
      }
    }
    self.spans[.sphere] = sphereStart..<self.vertices.count
    for (shape, span) in self.spans {
      var seen = [StudioVertex: UInt32](), points = [StudioVertex](), corners = [UInt32]()
      for v in self.vertices[span] {
        let p = SIMD3(v.position.x, v.position.y, v.position.z)
        let vertex = StudioVertex(p, SIMD3(v.normal.x, v.normal.y, v.normal.z), [p.x + 0.5, p.z + 0.5])
        if seen[vertex] == nil {
          seen[vertex] = UInt32(points.count)
          points.append(vertex)
        }
        corners.append(seen[vertex]!)
      }
      self.shapes[shape] = (points, corners)
    }
  }
}
