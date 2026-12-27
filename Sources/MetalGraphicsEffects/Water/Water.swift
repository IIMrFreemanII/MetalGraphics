import Foundation
import simd

/// The room that water is worked out in, along the axes of the world.
public struct WaterBox: Equatable, Sendable {
  /// The most cells a room may have.
  public static let mostCells = 12 << 20

  /// Its lowest corner.
  public let origin: SIMD3<Float>
  /// The side of a cell in metres.
  public let cell: Float
  public let cells: SIMD3<Int>
  /// The sides that no water goes through. Through the others it leaves for good.
  public let closed: AirSides
  public var size: SIMD3<Float> { cell * SIMD3<Float>(cells) }
  /// The grid has some more cells around the room, and whole blocks of 8 a side.
  var grid: SIMD3<Int> { (cells &+ 9) / 8 &* 8 }
  var corner: SIMD3<Float> { origin - cell }
  var blocks: SIMD3<Int> { grid / 8 }

  /// A room of `size` metres, or up to a cell more, around `middle` and, upwards, from `bottom` on.
  public init(middle: SIMD2<Float> = .zero, bottom: Float = 0, size: SIMD3<Float>, cell: Float, closed: AirSides = .floor) throws {
    guard cell >= 0.001, cell <= 1, size.min() > 0, size.max() / cell <= 1000 else { throw EffectError("Cells of water are 1 mm to 1 m, and at most 1000 in a row.") }
    cells = simd_max(SIMD3<Int>((size / cell - 0.001).rounded(.up)), SIMD3(repeating: 2))
    self.cell = cell
    self.closed = closed
    let whole = cell * SIMD3<Float>(cells)
    origin = [middle.x - whole.x / 2, bottom, middle.y - whole.z / 2]
    guard grid.x * grid.y * grid.z <= Self.mostCells else { throw EffectError("That room would have more than 12 million cells for water. Take larger cells or a smaller room.") }
  }
}

extension WaterBox {
  /// Sets a bit for each thing in every block of `side` cells that has it nearer than `near` cells, or a little farther. The blocks go along x, then y, then z, from `corner` on.
  func touch(_ things: [AirObstacle], from first: Int, side: Int, near: Float, _ masks: inout [UInt32]) {
    let n = grid / side, length = Float(side) * cell, reach = 0.5 * length * Float(3).squareRoot() + near * cell
    for (i, o) in things.enumerated() {
      let at = (o.position - corner) / length, r = (o.shape.reach + near * cell) / length
      let low = simd_max(SIMD3<Int>((at - r).rounded(.down)), .zero), high = simd_min(SIMD3<Int>((at + r).rounded(.down)), n &- 1), back = o.rotation.inverse
      guard all(low .<= high) else { continue }
      for z in low.z...high.z { for y in low.y...high.y { for x in low.x...high.x {
        let p = corner + length * (SIMD3(Float(x), Float(y), Float(z)) + 0.5)
        if o.shape.distance(back.act(p - o.position)) < reach { masks[x + n.x * (y + n.y * z)] |= 1 << UInt32(first + i) }
      } } }
    }
  }
}

/// A round jet of water, as out of a tap or a hose.
public struct WaterJet: Codable, Equatable, Sendable {
  /// The middle of its mouth.
  public var position: SIMD3<Float>
  /// Where it goes and how fast, in metres a second.
  public var velocity: SIMD3<Float>
  /// Of its mouth, in metres.
  public var radius: Float
  /// Cubic metres a second.
  public var flow: Float { .pi * radius * radius * simd_length(velocity) }

  public init(position: SIMD3<Float>, velocity: SIMD3<Float>, radius: Float) { (self.position, self.velocity, self.radius) = (position, velocity, radius) }
}

/// Water that is there from the start: what is in the shape and not in anything solid.
public struct WaterFill: Equatable, Sendable {
  public var shape: AirShape
  public var position: SIMD3<Float>
  public var rotation: simd_quatf
  public var velocity: SIMD3<Float>
  /// How high the water stands at most, in the world.
  public var top: Float

  public init(shape: AirShape, position: SIMD3<Float> = .zero, rotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), velocity: SIMD3<Float> = .zero, top: Float = .infinity) {
    (self.shape, self.position, self.rotation, self.velocity, self.top) = (shape, position, rotation, velocity, top)
  }
}

/// A thing with a mass that water carries. Its middle is that of its mass.
public struct WaterBody: Equatable, Sendable {
  public var obstacle: AirObstacle
  /// Kilograms.
  public var mass: Float
  /// How hard it is to turn around its own axes, in kg·m².
  public var inertia: SIMD3<Float>

  public init(_ obstacle: AirObstacle, mass: Float, inertia: SIMD3<Float>) { (self.obstacle, self.mass, self.inertia) = (obstacle, mass, inertia) }
  /// Of the same stuff all through.
  public init(_ obstacle: AirObstacle, density: Float) {
    let m = density * obstacle.shape.volume, i: SIMD3<Float>
    switch obstacle.shape {
    case .sphere(let r): i = SIMD3(repeating: 0.4 * r * r)
    case .box(let h): i = [h.y * h.y + h.z * h.z, h.x * h.x + h.z * h.z, h.x * h.x + h.y * h.y] / 3
    case .cylinder(let r, let h): i = [r * r / 4 + h * h / 3, r * r / 2, r * r / 4 + h * h / 3]
    case .capsule(let r, let h):
      let ends = 4 / 3 * r / (4 / 3 * r + 2 * h), tube = 1 - ends, across = tube * (r * r / 4 + h * h / 3) + ends * (0.4 * r * r + h * h + 0.75 * h * r)
      i = [across, tube * r * r / 2 + ends * 0.4 * r * r, across]
    case .field(let field):
      let h = (field.end - field.origin) / 2 - 3 * field.cell
      i = [h.y * h.y + h.z * h.z, h.x * h.x + h.z * h.z, h.x * h.x + h.y * h.y] / 3
    }
    self.init(obstacle, mass: m, inertia: m * i)
  }
}

/// What water did to a body in a step, beside its weight: how much faster it goes and turns, in the world.
public struct WaterPush: Equatable, Sendable {
  /// Metres a second.
  public var velocity: SIMD3<Float>
  /// Radians a second.
  public var spin: SIMD3<Float>

  public init(velocity: SIMD3<Float> = .zero, spin: SIMD3<Float> = .zero) { (self.velocity, self.spin) = (velocity, spin) }
}

/// All that a step of water is told.
public struct WaterInput: Equatable, Sendable {
  public var jets: [WaterJet]
  public var obstacles: [AirObstacle]
  public var bodies: [WaterBody]
  /// m/s²
  public var gravity: SIMD3<Float>
  /// How the air goes that spray flies through, in m/s. The water itself does not feel it.
  public var wind: SIMD3<Float>

  public init(jets: [WaterJet] = [], obstacles: [AirObstacle] = [], bodies: [WaterBody] = [], gravity: SIMD3<Float> = [0, -9.81, 0], wind: SIMD3<Float> = .zero) {
    (self.jets, self.obstacles, self.bodies, self.gravity, self.wind) = (jets, obstacles, bodies, gravity, wind)
  }
}

/// Spray that is torn off the water, and air that is stirred into it, rises as bubbles and lies on it as foam: many small balls, which take nothing from the water.
public struct WaterSpray: Codable, Equatable, Sendable {
  /// How much there is of each, with 1 for the usual.
  public var spray: Float, foam: Float
  /// Seconds that foam lasts. Bubbles and spray last longer, or until they are foam.
  public var lasts: Float
  /// The most balls there are at once. The oldest go first.
  public var most: Int

  public init(spray: Float = 1, foam: Float = 1, lasts: Float = 3, most: Int = 1 << 15) { (self.spray, self.foam, self.lasts, self.most) = (spray, foam, lasts, most) }
}

/// What can be heard of water in a step.
public struct WaterHeard: Codable, Equatable, Sendable {
  /// Litres of air that it caught, and how fast it went against the water around it there, in m/s.
  public var air: Float = 0, speed: Float = 0
  /// Drops of the spray that hit something: how many, how wide they are in mm, and how fast they were, in m/s.
  public var drops: Float = 0, size: Float = 0, hits: Float = 0
  public init() {}
}
