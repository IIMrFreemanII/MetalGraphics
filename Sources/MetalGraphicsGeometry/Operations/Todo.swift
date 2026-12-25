import simd

private let todo = GeometryFault("Not made yet.")
extension PolyMesh {
  static func cube(_ x: OperationInput) throws -> PolyMesh { throw todo }
  static func sphere(_ x: OperationInput) throws -> PolyMesh { throw todo }
  static func cylinder(_ x: OperationInput) throws -> PolyMesh { throw todo }
  static func torus(_ x: OperationInput) throws -> PolyMesh { throw todo }
  static func grid(_ x: OperationInput) throws -> PolyMesh { throw todo }
  func sharpened(_ x: OperationInput) -> PolyMesh { self }
  func flipped() -> PolyMesh { self }
  func transformed(_ x: OperationInput) throws -> PolyMesh { throw todo }
  func twisted(_ x: OperationInput) throws -> PolyMesh { throw todo }
  func bent(_ x: OperationInput) throws -> PolyMesh { throw todo }
  func tapered(_ x: OperationInput) throws -> PolyMesh { throw todo }
  func inLattice(_ x: OperationInput) throws -> PolyMesh { throw todo }
  func roughened(_ x: OperationInput) throws -> PolyMesh { throw todo }
  func arrayed(_ x: OperationInput) throws -> PolyMesh { throw todo }
  func unwrapped(_ x: OperationInput) throws -> PolyMesh { throw todo }
  func projected(_ x: OperationInput) throws -> PolyMesh { throw todo }
  func picked(by x: OperationInput) throws -> (PolyPick, PickReport) { throw todo }
}
