/// Without Metal `SurfaceMesher` works on the processor.
final class SurfaceCompute: Sendable {
  init() throws { throw GeometryInputError.points }
  func generate(_ batch: GridBatch) throws -> [SurfaceGrid] { throw GeometryInputError.points }
}
