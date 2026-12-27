import Foundation
import simd

extension SceneObject {
  /// Whether `applyingRelief` has something to apply.
  public var hasRelief: Bool { assembly == nil && material.relief != nil && (material.graph?.heightSpan ?? 0) > 0 }

  /// The object with its relief made into a mesh of its own, at most `limit` triangles. Its material no
  /// longer has a height, which would shade the same relief twice.
  public func applyingRelief(limit: Int = 1_000_000) throws -> SceneObject {
    guard assembly == nil, rig == nil, deformation == nil else { throw StudioError.invalid("Only an object with a shape of its own can have relief applied.") }
    guard hasRelief, var graph = material.graph, let surface = graph.nodes.firstIndex(where: { $0.kind.isSurface }) else {
      throw StudioError.invalid("This material has no relief to apply.")
    }
    let cut = try cutSurface(limit: limit)
    // Pieces repeat the points along their borders, and folds leave triangles without area.
    var seen = [StudioVertex: UInt32](), points = [SIMD3<Float>](), normals = points, uv = [SIMD2<Float>]()
    seen.reserveCapacity(cut.points.count)
    let ids = cut.points.indices.map { i -> UInt32 in
      let v = StudioVertex(cut.points[i], cut.normals[i], cut.uv[i])
      if let old = seen[v] { return old }
      seen[v] = UInt32(points.count)
      points.append(cut.points[i])
      normals.append(cut.normals[i])
      uv.append(cut.uv[i])
      return UInt32(points.count - 1)
    }
    var corners = [UInt32]()
    corners.reserveCapacity(cut.indices.count)
    for t in stride(from: 0, to: cut.indices.count, by: 3) {
      let a = ids[Int(cut.indices[t])], b = ids[Int(cut.indices[t + 1])], c = ids[Int(cut.indices[t + 2])]
      if points[Int(a)] != points[Int(b)], points[Int(b)] != points[Int(c)], points[Int(a)] != points[Int(c)] { corners += [a, b, c] }
    }
    var used = [UInt32](repeating: .max, count: points.count), kept = [Int]()
    for i in corners.indices {
      let old = Int(corners[i])
      if used[old] == .max { used[old] = UInt32(kept.count); kept.append(old) }
      corners[i] = used[old]
    }
    var out = self
    out.mesh = try SceneMesh(positions: kept.map { points[$0] }, normals: kept.map { normals[$0] }, uv: kept.map { uv[$0] },
                             indices: corners, copies: mesh?.copies)
    out.shape = .mesh
    out.generator = nil
    graph.nodes[surface].inputs["height"] = nil
    var live: Set<String> = []
    var next = graph.nodes.filter { $0.kind == .output }.map(\.id)
    while let id = next.popLast() {
      if live.insert(id).inserted { next += graph.nodes.first { $0.id == id }?.inputs.values.map { $0 } ?? [] }
    }
    graph.nodes.removeAll { !live.contains($0.id) }
    out.material.relief = nil
    out.material = try graph.resolve(out.material)
    return out
  }
}
