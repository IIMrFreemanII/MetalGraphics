import simd

/// The smoke and the flames of one moment. Without Metal there is no air yet that could carry some, so a scene has none.
public final class AirVolume: Equatable, Sendable {
  /// The lowest corner of its box, and the side of a cell, in metres.
  public let origin: SIMD3<Float>
  public let cell: Float
  public let cells: SIMD3<Int>
  init(origin: SIMD3<Float>, cell: Float, cells: SIMD3<Int>) { (self.origin, self.cell, self.cells) = (origin, cell, cells) }
  /// It never waits for a GPU.
  public func finish() throws {}
  public var isWhole: Bool { true }
  public static func == (a: AirVolume, b: AirVolume) -> Bool { a === b }
}
