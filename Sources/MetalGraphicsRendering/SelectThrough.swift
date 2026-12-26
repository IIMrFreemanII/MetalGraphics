import Dispatch
import Foundation
import simd

/// What lies behind a point or a box of the picture, worked out on the CPU, for an app without Metal. With it, `SceneGPU.selectThrough` cuts triangles the same way.
extension OrbitCamera {
  /// The objects of the scene that show inside the box from `from` to `to`, in points from the top left, nearest first, whatever hides them.
  public func selectThrough(scene: RenderScene, viewportSize size: SIMD2<Float>, from: SIMD2<Float>, to: SIMD2<Float>, hiding hidden: Set<UUID> = []) throws -> [UUID] {
    guard !scene.objects.isEmpty, size.min() > 0 else { return [] }
    var hidden = hidden.union(scene.hiddenByOperations)
    let (scene, owners) = scene.withCopies()
    for (id, owner) in owners where hidden.contains(owner) { hidden.insert(id) }
    let low = simd_max(.zero, simd_min(from, to)), high = simd_min(size, simd_max(from, to))
    guard (high - low).min() >= 0 else { return [] }
    // A box without a width still has to meet something.
    let a = (low - 0.001) / size * 2 - 1, b = (high + 0.001) / size * 2 - 1, box = SIMD4(a.x, -b.y, b.x, -a.y)
    let view = viewProjection(aspect: size.x / size.y), objects = scene.objects.filter { $0.effect == nil && !hidden.contains($0.id) }
    let found = Depths(objects.count)
    DispatchQueue.concurrentPerform(iterations: objects.count) { i in found.set(i, Result { try Self.depth(of: objects[i], view, box) }) }
    return try found.all().enumerated().compactMap { i, depth in try depth.get().map { (objects[i].id, $0) } }.sorted { $0.1 < $1.1 }.map { owners[$0.0] ?? $0.0 }
      .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
  }

  /// Each is set by one thread.
  private final class Depths: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<Float?, any Error>]
    init(_ count: Int) { results = .init(repeating: .success(nil), count: count) }
    func set(_ i: Int, _ result: Result<Float?, any Error>) { lock.withLock { results[i] = result } }
    func all() -> [Result<Float?, any Error>] { lock.withLock { results } }
  }

  private static func depth(of object: SceneObject, _ view: simd_float4x4, _ box: SIMD4<Float>) throws -> Float? {
    var object = object
    let copies = object.mesh?.copies
    try object.freezeDeformation()
    let mesh = try object.triangleMesh(), model = view * object.transform.matrix
    var nearest = Float(2), points = [SIMD4<Float>](repeating: .zero, count: mesh.positions.count)
    for copy in 0..<(copies?.count ?? 1) {
      let m = copies.map { model * $0.matrix(copy) } ?? model
      for (i, p) in mesh.positions.enumerated() { points[i] = m * SIMD4(p, 1) }
      for i in stride(from: 0, to: mesh.indices.count, by: 3) {
        nearest = min(nearest, depth(points[Int(mesh.indices[i])], points[Int(mesh.indices[i + 1])], points[Int(mesh.indices[i + 2])], box))
      }
    }
    return nearest <= 1 ? abs(nearest) : nil
  }

  /// How deep the part of a triangle inside the box begins, 2 when no part of it is there. It is cut by the six planes before it is divided by its distance,
  /// so that one that crosses the box without a corner in it counts too.
  static func depth(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ c: SIMD4<Float>, _ box: SIMD4<Float>) -> Float {
    func side(_ p: SIMD4<Float>, _ plane: Int) -> Float {
      switch plane {
      case 0: p.x - box.x * p.w
      case 1: box.z * p.w - p.x
      case 2: p.y - box.y * p.w
      case 3: box.w * p.w - p.y
      case 4: p.z
      default: p.w - p.z
      }
    }
    var crossed = [Int]()
    for plane in 0..<6 {
      let x = side(a, plane), y = side(b, plane), z = side(c, plane)
      if x < 0, y < 0, z < 0 { return 2 }
      if x < 0 || y < 0 || z < 0 { crossed.append(plane) }
    }
    if crossed.isEmpty { return min(a.z / a.w, b.z / b.w, c.z / c.w) }
    var shape = [a, b, c]
    for plane in crossed {
      var cut = [SIMD4<Float>](), last = shape[shape.count - 1], d = side(last, plane)
      for point in shape {
        let e = side(point, plane)
        if d < 0 && e > 0 || d > 0 && e < 0 { cut.append(last + (point - last) * (d / (d - e))) }
        if e >= 0 { cut.append(point) }
        (last, d) = (point, e)
      }
      if cut.isEmpty { return 2 }
      shape = cut
    }
    return shape.reduce(2) { $1.w > 0 ? min($0, simd_clamp($1.z / $1.w, 0, 1)) : $0 }
  }
}
