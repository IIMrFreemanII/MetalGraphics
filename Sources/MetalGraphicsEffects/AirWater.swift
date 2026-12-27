import simd


/// Water that gets into the air of a fire: it takes the heat of the flames, turns to steam, and wets what burns. It is worked out by itself, first, and does not feel the air.
public struct AirWater: Equatable, Sendable {
  /// Tells it from any other water: where two are named alike, so are their pictures.
  public let name: AirName
  /// Where the water is at the end of the step.
  public let picture: @Sendable () throws -> WaterPicture

  public init(name: AirName, picture: @escaping @Sendable () throws -> WaterPicture) {
    self.name = name
    self.picture = picture
  }
  public static func == (a: AirWater, b: AirWater) -> Bool { a.name == b.name }
}

extension SmokeLook {
  /// How it looks when this part of all that is seen of it is steam, whose drops take no light away.
  public func with(steam: Float) -> SmokeLook {
    var look = self
    look.color = simd_mix(color, SIMD3(repeating: 0.98), SIMD3(repeating: simd_clamp(steam, 0, 1)))
    return look
  }
}
