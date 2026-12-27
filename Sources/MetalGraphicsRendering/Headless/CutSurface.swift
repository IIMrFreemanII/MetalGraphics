extension SceneObject {
  /// Its surface with its relief, cut into at most `limit` triangles.
  func cutSurface(limit: Int) throws -> (points: [SIMD3<Float>], normals: [SIMD3<Float>], uv: [SIMD2<Float>], indices: [UInt32]) {
    guard let cut = Self.reliefCutter else { throw StudioError.invalid("Relief is applied only where a GPU can cut it.") }
    return try cut(self, limit)
  }
  /// What cuts relief on this machine. The app puts it in at its start.
  public nonisolated(unsafe) static var reliefCutter: ((SceneObject, Int) throws -> (points: [SIMD3<Float>], normals: [SIMD3<Float>], uv: [SIMD2<Float>], indices: [UInt32]))?
}
