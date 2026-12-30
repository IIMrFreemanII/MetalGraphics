import Foundation
import MetalGraphicsSimulation
import simd

/// What keeps the air or water from going on.
public typealias EffectError = SimulationError
/// What to say about work that the GPU did not finish.
package func whyStopped(_ error: any Error) -> String { MetalGraphicsSimulation.whyStopped(error) }
/// How far places are from a solid thing.
public typealias SolidField = MetalGraphicsSimulation.SolidField

/// Shapes that the air knows, around their middle and upright along y. Lengths in metres.
public enum AirShape: Equatable, Sendable {
  case sphere(radius: Float)
  case box(half: SIMD3<Float>)
  /// `half` is half the length of its axis, without the round ends.
  case capsule(radius: Float, half: Float)
  /// `half` is half its height.
  case cylinder(radius: Float, half: Float)
  /// A thing of any form.
  case field(SolidField)

  /// How far its furthest point is from its middle.
  public var reach: Float {
    switch self {
    case .sphere(let radius): radius
    case .box(let half): simd_length(half)
    case .capsule(let radius, let half): radius + half
    case .cylinder(let radius, let half): (radius * radius + half * half).squareRoot()
    case .field(let field): field.reach
    }
  }
  /// Cubic metres.
  public var volume: Float {
    switch self {
    case .sphere(let r): 4 / 3 * .pi * r * r * r
    case .box(let half): 8 * half.x * half.y * half.z
    case .capsule(let r, let half): .pi * r * r * (2 * half + 4 / 3 * r)
    case .cylinder(let r, let half): 2 * .pi * r * r * half
    case .field(let field): field.volume
    }
  }
}

/// What burns in the air. A gram of it takes as much oxygen as it gives heat: 13.1 kJ for each gram, as nearly every fuel does.
public struct Fuel: Codable, Equatable, Sendable {
  /// Kilojoules that a gram gives.
  public var heat: Float
  /// The part of that heat which leaves at once as light and warmth that is felt from afar, and does not go into the air.
  public var radiated: Float
  /// Grams of soot that a burnt gram leaves in the smoke.
  public var soot: Float
  /// Grams of soot in a cubic metre of flame. It is what glows, and it burns away with the flame.
  public var glow: Float
  /// The temperature at which it catches fire, in kelvins.
  public var ignition: Float

  public init(heat: Float, radiated: Float = 0.3, soot: Float = 0.02, glow: Float = 1, ignition: Float = 700) {
    self.heat = heat
    self.radiated = radiated
    self.soot = soot
    self.glow = glow
    self.ignition = ignition
  }

  /// The gas that hot wood gives off.
  public static let wood = Fuel(heat: 14, radiated: 0.3, soot: 0.015, glow: 0.25, ignition: 620)
  public static let petrol = Fuel(heat: 43.7, radiated: 0.35, soot: 0.038, glow: 3, ignition: 550)
  public static let propane = Fuel(heat: 46.4, radiated: 0.29, soot: 0.024, glow: 1, ignition: 740)
}

/// Where smoke, heat and fuel come into the air.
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
  /// Grams of fuel gas a second. It burns once it is mixed with air and hot enough.
  public var fuel: Float
  /// Whether something keeps its fuel alight, as a pilot flame does.
  public var isLit: Bool
  /// Metres a second with which lumps of its gas are thrown apart, to all sides, as by an explosion. While there is such a source, the air goes in short steps.
  public var thrown: Float
  /// The sparks that fly out of it.
  public var sparks: AirSparks?

  public init(shape: AirShape, position: SIMD3<Float> = .zero, rotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
              smoke: Float = 0, heat: Float = 0, speed: SIMD3<Float> = .zero, uneven: Float = 0, fuel: Float = 0, isLit: Bool = true, thrown: Float = 0,
              sparks: AirSparks? = nil) {
    self.shape = shape
    self.position = position
    self.rotation = rotation
    self.smoke = smoke
    self.heat = heat
    self.speed = speed
    self.uneven = uneven
    self.fuel = fuel
    self.isLit = isLit
    self.thrown = thrown
    self.sparks = sparks
  }

  /// What a burner stands on: a plate of the same form right under it, at least a cell thick. Air then gets to its gas only from above and from the sides.
  /// Without it a flame draws air in from below and burns up where it begins, a tenth as tall as real ones.
  public func plate(cell: Float) -> AirObstacle {
    let half = max(0.05, cell), under: AirShape, up: Float
    switch shape {
    case .sphere(let r): (under, up) = (.cylinder(radius: r, half: half), r)
    case .box(let size): (under, up) = (.box(half: [size.x, half, size.z]), size.y)
    case .capsule(let r, let long): (under, up) = (.cylinder(radius: r, half: half), long + r)
    case .cylinder(let r, let high): (under, up) = (.cylinder(radius: r, half: half), high)
    case .field(let field): (under, up) = (.box(half: [0.5 * (field.end.x - field.origin.x), half, 0.5 * (field.end.z - field.origin.z)]), -field.origin.y)
    }
    return AirObstacle(shape: under, position: position - rotation.act([0, up + half, 0]), rotation: rotation)
  }
}

/// Bits of hot metal and burning grains that fly out of a source. The air slows them, they fall and bounce, and cool from yellow to dark red until they go out.
public struct AirSparks: Codable, Equatable, Sendable {
  /// How many come out in a second.
  public var rate: Float
  /// Metres a second with which most of them fly. Some are half as fast, and a few half as fast again.
  public var speed: Float
  /// Where they fly to, along the axes of the world. Zero for all sides.
  public var way: SIMD3<Float>
  /// How far they spread around that way: 0 for a thin jet, 1 for all sides.
  public var spread: Float
  /// Millimetres across. Large ones fly farther and glow longer.
  public var size: Float

  public init(rate: Float, speed: Float = 12, way: SIMD3<Float> = .zero, spread: Float = 1, size: Float = 0.6) {
    self.rate = rate
    self.speed = speed
    self.way = way
    self.spread = spread
    self.size = size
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
  /// Where it is some seconds later, when it just goes on.
  public func after(_ seconds: Float) -> AirObstacle {
    var next = self
    next.position += seconds * velocity
    let fast = simd_length(spin)
    if fast * abs(seconds) > 1e-7 { next.rotation = (simd_quatf(angle: fast * seconds, axis: spin / fast) * rotation).normalized }
    return next
  }
}

/// All that a step of the air is told.
public struct AirInput: Equatable, Sendable {
  public var weather: AirWeather
  public var sources: [AirSource]
  public var obstacles: [AirObstacle]
  public var fuel: Fuel?
  /// Things that can catch fire. They need not be among the obstacles too.
  public var burning: [AirBurning]
  /// Water that puts out what it gets to. It does nothing where nothing can burn.
  public var water: [AirWater]
  /// A place that the room goes along with, by whole blocks (`AirSolver.follow`). Nil leaves it where it is.
  public var follows: SIMD3<Float>?
  /// Nothing smokes or burns, and what did is gone: the air is as it was at the very start, and there is nothing to work out. The rest does not count then.
  public var rests = false

  public init(weather: AirWeather = AirWeather(), sources: [AirSource] = [], obstacles: [AirObstacle] = [], fuel: Fuel? = nil, burning: [AirBurning] = [],
              water: [AirWater] = []) {
    self.weather = weather
    self.sources = sources
    self.obstacles = obstacles
    self.fuel = fuel
    self.burning = burning
    self.water = water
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
  /// Metres a second by which the smoke sinks through the air, as dust does. What gets to a floor stays there and is gone.
  public var settling: Float = 0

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

  /// Its lowest corner where it began, and by how many blocks it has moved since then.
  public let start: SIMD3<Float>
  public internal(set) var moves = SIMD3<Int>.zero
  /// Its lowest corner.
  public var origin: SIMD3<Float> { start + cell * Float(Self.block) * SIMD3<Float>(moves) }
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
    start = [middle.x - whole.x / 2, bottom, middle.y - whole.z / 2]
  }
}

extension AirBox {
  /// By how many blocks it has to go for a place to be in the middle of it again, once that is more than a block and a half away from there. It does not go along an axis that it is
  /// closed on, so one with a floor stays on that.
  func way(to place: SIMD3<Float>) -> SIMD3<Int> {
    let off = (place - origin - size / 2) / (cell * Float(Self.block)), shut: [AirSides] = [[.left, .right], [.floor, .ceiling], [.back, .front]]
    var way = SIMD3<Int>.zero
    for a in 0..<3 where abs(off[a]) > 1.5 && closed.isDisjoint(with: shut[a]) { way[a] = Int(simd_clamp(off[a], -1e6, 1e6).rounded()) }
    return way
  }
}

/// How smoke looks.
public struct SmokeLook: Codable, Equatable, Sendable {
  /// The part of the light that a grain throws back, for each colour: 0.9 is white smoke, 0.2 is soot.
  public var color: SIMD3<Float>
  /// 1 for soot, which takes away 8.7 m² of light for each gram.
  public var density: Float
  /// How much of the light goes on the way that it came: 0 for as much to all sides, which is what Metal draws, 0.5 to 0.7 for real smoke, at most 0.95. The path tracer on NVIDIA GPUs
  /// draws it with physical surfaces.
  public var onwards: Float

  public init(color: SIMD3<Float> = .init(repeating: 0.8), density: Float = 1, onwards: Float = 0.5) {
    self.color = color
    self.density = density
    self.onwards = onwards
  }
}

/// How fire looks. Its colour comes from how hot it is.
public struct FireLook: Codable, Equatable, Sendable {
  /// 1 for fire as a camera sees it that is set for dusk.
  public var brightness: Float
  /// How strong the blue at the foot of the flame is: 1 as in clean gas flames.
  public var blue: Float
  /// How much hot air bends what is seen through it: 1 is as in truth, 0 not at all.
  public var shimmer: Float
  /// How much the glow gathers in thin sheets, as that of flames does, though they are much thinner than a cell: 0 spreads it evenly, 1 leaves nothing between them.
  public var sheets: Float

  public init(brightness: Float = 1, blue: Float = 1, shimmer: Float = 1, sheets: Float = 0.8) {
    self.brightness = brightness
    self.blue = blue
    self.shimmer = shimmer
    self.sheets = sheets
  }
}
