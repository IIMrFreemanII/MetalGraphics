import Foundation
import simd

public struct EffectError: LocalizedError, Equatable, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}

/// Shapes that the air knows exactly, around their middle and upright along y. Lengths in metres.
public enum AirShape: Codable, Equatable, Sendable {
  case sphere(radius: Float)
  case box(half: SIMD3<Float>)
  /// `half` is half the length of its axis, without the round ends.
  case capsule(radius: Float, half: Float)
  /// `half` is half its height.
  case cylinder(radius: Float, half: Float)

  /// How far its furthest point is from its middle.
  public var reach: Float {
    switch self {
    case .sphere(let radius): radius
    case .box(let half): simd_length(half)
    case .capsule(let radius, let half): radius + half
    case .cylinder(let radius, let half): (radius * radius + half * half).squareRoot()
    }
  }
  /// Cubic metres.
  public var volume: Float {
    switch self {
    case .sphere(let r): 4 / 3 * .pi * r * r * r
    case .box(let half): 8 * half.x * half.y * half.z
    case .capsule(let r, let half): .pi * r * r * (2 * half + 4 / 3 * r)
    case .cylinder(let r, let half): 2 * .pi * r * r * half
    }
  }
}

/// Where smoke and heat come into the air.
public struct AirSource: Equatable, Sendable {
  public var shape: AirShape
  public var position: SIMD3<Float>
  public var rotation: simd_quatf
  /// Grams of soot a second.
  public var smoke: Float
  /// Kilowatts that go into the air.
  public var heat: Float
  /// Metres a second with which the gas comes out, along the axes of the world.
  public var speed: SIMD3<Float>
  /// 0 for the same everywhere and all the time, 1 for puffs.
  public var uneven: Float

  public init(shape: AirShape, position: SIMD3<Float> = .zero, rotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
              smoke: Float = 0, heat: Float = 0, speed: SIMD3<Float> = .zero, uneven: Float = 0) {
    self.shape = shape
    self.position = position
    self.rotation = rotation
    self.smoke = smoke
    self.heat = heat
    self.speed = speed
    self.uneven = uneven
  }
}

/// A solid thing in the air, where it is at the end of a step.
public struct AirObstacle: Equatable, Sendable {
  public var shape: AirShape
  public var position: SIMD3<Float>
  public var rotation: simd_quatf
  /// Metres a second, of its middle.
  public var velocity: SIMD3<Float>
  /// Radians a second around the axes of the world.
  public var spin: SIMD3<Float>

  public init(shape: AirShape, position: SIMD3<Float> = .zero, rotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
              velocity: SIMD3<Float> = .zero, spin: SIMD3<Float> = .zero) {
    self.shape = shape
    self.position = position
    self.rotation = rotation
    self.velocity = velocity
    self.spin = spin
  }
}

/// What moves the air and wears the smoke down.
public struct AirWeather: Codable, Equatable, Sendable {
  /// Metres a second. A box with a floor takes only what goes along the floor.
  public var wind = SIMD3<Float>.zero
  /// How much the wind comes and goes, 0 to 1.
  public var gusts: Float = 0
  /// Pushes of changing direction on the smoke, in m/s².
  public var turbulence: Float = 0
  /// How large the largest of them are, in metres.
  public var turbulenceSize: Float = 0.5
  /// How much small eddies, which the cells wear down, are made stronger: 0 for not at all, 10 for very lively.
  public var swirl: Float = 0
  /// The part of the heat that is lost in a second.
  public var cooling: Float = 0
  /// The part of the smoke that is lost in a second.
  public var fading: Float = 0

  public init(wind: SIMD3<Float> = .zero, gusts: Float = 0, turbulence: Float = 0, turbulenceSize: Float = 0.5, swirl: Float = 0, cooling: Float = 0,
              fading: Float = 0) {
    self.wind = wind
    self.gusts = gusts
    self.turbulence = turbulence
    self.turbulenceSize = turbulenceSize
    self.swirl = swirl
    self.cooling = cooling
    self.fading = fading
  }
}

/// Sides of a box that no air goes through.
public struct AirSides: OptionSet, Codable, Equatable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let left = AirSides(rawValue: 1), right = AirSides(rawValue: 2)
  public static let floor = AirSides(rawValue: 4), ceiling = AirSides(rawValue: 8)
  public static let back = AirSides(rawValue: 16), front = AirSides(rawValue: 32)
  public static let all = AirSides(rawValue: 63)
}

/// The room that air is worked out in, along the axes of the world.
public struct AirBox: Equatable, Sendable {
  /// Air is worked out in blocks of so many cells a side, and only in those that need it.
  public static let block = 32
  /// The most cells a box may have, counting those that are never needed.
  public static let mostCells = 256 << 20

  /// Its lowest corner.
  public let origin: SIMD3<Float>
  /// The side of a cell in metres.
  public let cell: Float
  /// In whole blocks, so the box may be larger than asked for.
  public let cells: SIMD3<Int>
  public let closed: AirSides
  public var size: SIMD3<Float> { cell * SIMD3<Float>(cells) }

  /// A box of at least `size` metres around `middle` and, upwards, from `bottom` on.
  public init(middle: SIMD2<Float> = .zero, bottom: Float = 0, size: SIMD3<Float>, cell: Float, closed: AirSides = .floor) throws {
    guard cell >= 0.001, cell <= 1, size.min() > 0, size.max() / cell <= 2048 else {
      throw EffectError("Cells are 1 mm to 1 m, and at most 2048 in a row.")
    }
    let blocks = (size / (cell * Float(Self.block)) - 0.001).rounded(.up)
    cells = simd_max(SIMD3<Int>(blocks), .one) &* Self.block
    guard cells.x * cells.y * cells.z <= Self.mostCells else { throw EffectError("That box would have more than 256 million cells.") }
    self.cell = cell
    self.closed = closed
    let whole = cell * SIMD3<Float>(cells)
    origin = [middle.x - whole.x / 2, bottom, middle.y - whole.z / 2]
  }
}

/// How smoke looks.
public struct SmokeLook: Codable, Equatable, Sendable {
  /// The part of the light that a grain throws back, for each colour: 0.9 is white smoke, 0.2 is soot.
  public var color: SIMD3<Float>
  /// 1 for soot, which takes away 8.7 m² of light for each gram.
  public var density: Float

  public init(color: SIMD3<Float> = .init(repeating: 0.8), density: Float = 1) {
    self.color = color
    self.density = density
  }
}
