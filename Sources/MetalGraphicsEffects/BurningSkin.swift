import Foundation
import MetalGraphicsSimulation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// The skin of a solid thing that can burn: points all over it, one in each cell of its field that the surface goes through. Fire keeps for each of them how hot the wood under it
/// is and what is left of it (docs/Effects.md, Things that burn). It is made once and never changes.
public final class BurningSkin: Equatable, Sendable {
  /// The most points that all things in one air may have together.
  public static let most = 1 << 18
  public struct Point: Equatable, Sendable {
    public var place: SIMD3<Float>
    /// Square metres that it stands for.
    public var area: Float
    /// Straight out.
    public var normal: SIMD3<Float>
    /// How much of the thing lies under it, in metres: its cubic metres for each square metre of skin there.
    public var depth: Float
  }
  public let field: SolidField
  public let points: [Point]
  /// For each cube between eight places of the field 1 more than the number of its point, or 0. There is one cube less than places along each axis.
  public let cubes: [UInt32]
  /// Square metres in all.
  public let area: Float
  let textures = GridTextures()

  public init(_ field: SolidField) throws {
    let n = field.count, m = n &- 1, d = field.distances
    var cubes = [UInt32](repeating: 0, count: m.x * m.y * m.z), places = [SIMD3<Float>]()
    func cube(_ x: Int, _ y: Int, _ z: Int) -> Int { x + m.x * (y + m.y * z) }
    // Each point lies in the middle of where the surface goes through the edges of its cube.
    for z in 0..<m.z { for y in 0..<m.y { for x in 0..<m.x {
      let first = field.index(x, y, z)
      var bits = 0
      for k in 0..<8 where d[first + (k & 1) + n.x * (k >> 1 & 1) + n.x * n.y * (k >> 2)] < 0 { bits |= 1 << k }
      guard bits != 0, bits != 255 else { continue }
      var sum = SIMD3<Float>.zero, many: Float = 0
      for a in 0..<8 { for axis in 0..<3 where a >> axis & 1 == 0 {
        let b = a | 1 << axis
        guard bits >> a & 1 != bits >> b & 1 else { continue }
        func at(_ k: Int) -> Float { d[first + (k & 1) + n.x * (k >> 1 & 1) + n.x * n.y * (k >> 2)] }
        var p = SIMD3<Float>(Float(a & 1), Float(a >> 1 & 1), Float(a >> 2))
        p[axis] = at(a) / (at(a) - at(b))
        sum += p
        many += 1
      } }
      places.append(field.origin + field.cell * (SIMD3(Float(x), Float(y), Float(z)) + sum / many))
      cubes[cube(x, y, z)] = UInt32(places.count)
    } } }
    guard !places.isEmpty, places.count <= Self.most else {
      throw EffectError("A thing that burns may have \(Self.most) points on its skin, and this has \(places.count). Take larger cells for it.")
    }
    // Each edge that the surface goes through has a face between the four cubes around it.
    var areas = [Float](repeating: 0, count: places.count)
    let step = SIMD3(1, n.x, n.x * n.y)
    for z in 1..<m.z { for y in 1..<m.y { for x in 1..<m.x {
      let i = field.index(x, y, z), at = SIMD3(x, y, z)
      for axis in 0..<3 where (d[i] < 0) != (d[i + step[axis]] < 0) {
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        let four = [(0, 0), (1, 0), (1, 1), (0, 1)].map { o -> Int in
          var c = at
          c[u] -= o.0
          c[v] -= o.1
          return Int(cubes[cube(c.x, c.y, c.z)]) - 1
        }
        guard four.allSatisfy({ $0 >= 0 }) else { continue }
        let p = four.map { places[$0] }
        let face = 0.5 * (simd_length(simd_cross(p[1] - p[0], p[2] - p[0])) + simd_length(simd_cross(p[2] - p[0], p[3] - p[0])))
        for k in four { areas[k] += face / 4 }
      }
    } } }
    points = places.enumerated().map { i, p in
      let normal = field.normal(p)
      // Straight in until the other side comes nearer. Under a round skin there is half as much as under a flat one that is as thick.
      var deepest: Float = 0, t: Float = 0
      while t < 1 {
        t += 0.5 * field.cell
        let deep = -field.distance(p - t * normal)
        if deep <= deepest { break }
        deepest = deep
      }
      return Point(place: p, area: areas[i], normal: normal, depth: min(max(0.6 * deepest, 0.002), 0.05))
    }
    self.field = field
    self.cubes = cubes
    area = areas.reduce(0, +)
  }

  public static func == (a: BurningSkin, b: BurningSkin) -> Bool { a === b || a.field == b.field }

  /// The point that is nearest to a place on the skin.
  public func point(at p: SIMD3<Float>) -> Int? {
    let m = field.count &- 1, at = SIMD3<Int>(((p - field.origin) / field.cell).rounded(.down))
    var best: (Int, Float)?
    for z in at.z - 1...at.z + 1 { for y in at.y - 1...at.y + 1 { for x in at.x - 1...at.x + 1 {
      guard min(x, y, z) >= 0, x < m.x, y < m.y, z < m.z, case let k = Int(cubes[x + m.x * (y + m.y * z)]) - 1, k >= 0 else { continue }
      let far = simd_distance(points[k].place, p)
      if best == nil || far < best!.1 { best = (k, far) }
    } } }
    return best?.0
  }
}

/// A solid thing that catches fire where flames or glowing neighbours make it hot enough, where it is at the end of a step. The air flows around it as around an `AirObstacle`.
public struct AirBurning: Equatable, Sendable {
  /// Tells it from others: what has burnt goes with it from step to step.
  public var id: UUID
  public var skin: BurningSkin
  public var position: SIMD3<Float>
  public var rotation: simd_quatf
  /// Metres a second, of its middle.
  public var velocity: SIMD3<Float>
  /// Radians a second around the axes of the world.
  public var spin: SIMD3<Float>
  /// Water for each part of dry wood: 0.12 has wood that was stored for a year.
  public var moisture: Float
  /// How many times faster than in truth it heats up, chars and burns down. Its flames stay as they are. A log takes half an hour at 1.
  public var pace: Float
  /// How much gas a square metre gives, as a part of what smooth wood does. Bark and split wood have more surface than their mesh: 2 to 3 times as much.
  public var strength: Float
  /// How many embers it lets go and how much it crackles. 1 is as usual.
  public var embers, crackle: Float
  /// Kilowatts that fall on each square metre of it from outside of the air, as from a heater.
  public var warmed: Float

  public init(id: UUID, skin: BurningSkin, position: SIMD3<Float> = .zero, rotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), velocity: SIMD3<Float> = .zero,
              spin: SIMD3<Float> = .zero, moisture: Float = 0.12, pace: Float = 10, strength: Float = 1, embers: Float = 1, crackle: Float = 1, warmed: Float = 0) {
    self.id = id
    self.skin = skin
    self.position = position
    self.rotation = rotation
    self.velocity = velocity
    self.spin = spin
    self.moisture = moisture
    self.pace = pace
    self.strength = strength
    self.embers = embers
    self.crackle = crackle
    self.warmed = warmed
  }
  /// What the air flows around.
  public var obstacle: AirObstacle { AirObstacle(shape: .field(skin.field), position: position, rotation: rotation, velocity: velocity, spin: spin) }
}

extension BurningSkin {
  /// `cubes` for shaders, made once for each GPU. Cubes up to two away from the skin have the point that is nearest to them, so that every place near it finds some.
  public func texture(on device: any MTLDevice) throws -> any MTLTexture { try textures.texture(on: device, field.count &- 1, .r32Uint, spread()) }
  private func spread() -> [UInt32] {
    let m = field.count &- 1
    func far(_ v: SIMD3<Int>) -> Int { v.x * v.x + v.y * v.y + v.z * v.z }
    var around = [SIMD3<Int>]()
    for z in -2...2 { for y in -2...2 { for x in -2...2 where (x, y, z) != (0, 0, 0) { around.append([x, y, z]) } } }
    around.sort { far($0) < far($1) }
    var all = cubes
    cubes.withUnsafeBufferPointer { cubes in
      all.withUnsafeMutableBufferPointer { all in
        for step in around { for z in max(0, -step.z)..<min(m.z, m.z - step.z) { for y in max(0, -step.y)..<min(m.y, m.y - step.y) {
          let from = m.x * (y + m.y * z), to = from + step.x + m.x * (step.y + m.y * step.z)
          for x in max(0, -step.x)..<max(max(0, -step.x), min(m.x, m.x - step.x)) where cubes[from + x] != 0 && all[to + x] == 0 { all[to + x] = cubes[from + x] }
        } } }
      }
    }
    return all
  }
}
