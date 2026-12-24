import Foundation
import simd

/// A soft ball of smoke or of fire.
public struct SmokePuff: Equatable, Sendable {
  /// Its middle in the ground's space and its radius, in metres.
  public var ball: SIMD4<Float>
  /// How much of the light a ray through its middle loses: the optical depth there.
  public var depth: Float
  /// How bright it glows by itself. Then it is fire: it takes no light away, and `depth` counts for nothing.
  public var glow: Float

  public init(ball: SIMD4<Float>, depth: Float, glow: Float = 0) {
    self.ball = ball
    self.depth = depth
    self.glow = glow
  }
}

/// The smoke over sliding tyres, worked out from what each tyre did in the last seconds, so that any moment of a drive can be asked for.
///
/// A corner lets go a puff every few ticks, with the rubber it burnt in them. The puff is thrown after the wheel, stopped by the air, rises,
/// grows and thins out.
public enum TyreSmoke {
  /// The ticks before a moment that its smoke depends on.
  public static let reach = 420
  /// Most puffs at one moment.
  public static let most = 256
  /// Optical depth of a ball of radius 1 m per joule burnt. Chosen by eye.
  static let thickness: Float = 9.0e-5

  private static let second: Float = 120
  /// Ticks a puff gathers rubber for.
  private static let gathers = 6
  /// Seconds.
  private static let lives: Float = 3.4, stops: Float = 0.35
  /// J, below which there is no puff.
  private static let least: Float = 15
  private static let thinnest: Float = 0.002
  /// Room for the puffs of one corner in a key; more than a puff's life holds.
  private static let ages = 128

  /// The smoke `part` of the way (0..<1) from tick `tick` to the next. `scuffs(t, corner)` gives what a corner did at a tick; it is only asked for
  /// ticks from `max(0, tick - reach)` to `tick`. The result holds at most `most`, and is written into `out` from its start (`out` is emptied first).
  public static func puffs(at tick: Int, part: Float = 0, corners: Int, scuffs: (Int, Int) -> Scuff, into out: inout [SmokePuff]) {
    out.removeAll(keepingCapacity: true)
    guard tick >= gathers - 1 else { return }
    let newest = (tick - (gathers - 1)) / gathers
    // Newest first, and lower corners first among those of one age: when there is no more room, the oldest are what is left out.
    gathering: for back in 0...newest {
      let puff = newest - back
      let age = (Float(tick - born(puff)) + part) / second
      if age >= lives { break }
      for corner in 0..<corners {
        guard var found = one(puff, corner, age: age, scuffs: scuffs) else { continue }
        // Until they are in order, the place of the radius holds where each belongs.
        found.ball.w = Float(corner * ages + (ages - 1 - back))
        out.append(found)
        if out.count == most { break gathering }
      }
    }
    out.sort { $0.ball.w < $1.ball.w }
    for i in out.indices {
      let key = Int(out[i].ball.w), puff = newest - (ages - 1 - key % ages)
      var random = seed(puff, key / ages)
      out[i].ball.w = radius((Float(tick - born(puff)) + part) / second, next(&random))
    }
  }

  private static func born(_ puff: Int) -> Int { puff * gathers + gathers - 1 }

  private static func radius(_ age: Float, _ random: Float) -> Float { (0.10 + 0.55 * pow(age, 0.6)) * (0.85 + 0.3 * random) }

  /// Puff number `puff` of a corner, `age` seconds after its birth, if there is enough of it to see.
  private static func one(_ puff: Int, _ corner: Int, age: Float, scuffs: (Int, Int) -> Scuff) -> SmokePuff? {
    var joules: Float = 0
    var first = -1, last = -1
    var from = SIMD3<Float>.zero, to = SIMD3<Float>.zero, slides = SIMD2<Float>.zero
    for tick in puff * gathers...born(puff) {
      let scuff = scuffs(tick, corner)
      guard scuff.touches else { continue }
      joules += scuff.burns / second
      if first < 0 { (first, from) = (tick, scuff.at) }
      (last, to, slides) = (tick, scuff.at, scuff.slides)
    }
    guard joules >= least else { return nil }

    var random = seed(puff, corner)
    let size = radius(age, next(&random))
    let thins = simd_smoothstep(1.2, lives, age)
    let depth = thickness * joules * (1 - thins) / (size * size) * min(1, age / 0.05)
    guard depth >= thinnest else { return nil }

    var speed = SIMD3<Float>.zero
    if last > first, simd_distance(from, to) <= 0.6 * Float(last - first) { speed = (to - from) * (second / Float(last - first)) }
    let x = next(&random) * 2 - 1, z = next(&random) * 2 - 1
    let thrown = 0.35 * speed + 0.12 * SIMD3(slides.x, 0, slides.y) + 0.25 * SIMD3(x, 0, z)
    var middle = to + thrown * (stops * (1 - exp(-age / stops)))
    middle.y += 0.55 * size + 0.30 * age + 0.05 * age * age
    return SmokePuff(ball: SIMD4(middle, size), depth: depth)
  }

  private static func seed(_ puff: Int, _ corner: Int) -> UInt64 { UInt64(truncatingIfNeeded: corner) << 40 ^ UInt64(truncatingIfNeeded: puff) }

  /// A number in 0..<1: a step of splitmix64.
  private static func next(_ state: inout UInt64) -> Float {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return Float((z ^ (z >> 31)) >> 40) * 0x1p-24
  }
}
