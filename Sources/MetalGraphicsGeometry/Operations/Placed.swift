import simd

extension PolyMesh {
  /// Moved, turned, scaled or mirrored as a whole. A mirrored one keeps its outside outside.
  public func placed(by matrix: simd_float4x4) -> PolyMesh {
    if matrix == matrix_identity_float4x4 { return self }
    var out = self
    for i in positions.indices {
      let p = matrix * SIMD4(positions[i], 1)
      out.positions[i] = [p.x, p.y, p.z]
    }
    return matrix.determinant < 0 ? out.flipped() : out
  }
}
