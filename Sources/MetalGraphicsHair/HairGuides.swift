import Foundation
import simd

/// How the guides of a groom move: the settings of its Simulate node, in metres and seconds.
public struct HairSettings: Equatable, Sendable {
  /// 1 is a human hair.
  public var stiffness: Float = 1
  /// How strongly it is drawn to its style, 0...1.
  public var hold: Float = 0.4
  /// 0...1.
  public var damping: Float = 0.4
  /// 1 is what slows down a single hair on its own.
  public var air: Float = 0.12
  /// How strongly it stays as full as its style, and how much hairs that touch take each other along, 0...1.
  public var volume: Float = 0.2, rub: Float = 0.4
  /// How far off the body it stays.
  public var gap: Float = 0.0015
  /// 1 is that of the earth.
  public var weight: Float = 1
  /// Metres a second, in the scene.
  public var wind = SIMD3<Float>.zero
  /// How much of the wind comes and goes, 0...1.
  public var gusts: Float = 0.4
  public init() {}

  init(_ node: GroomTrace) {
    (stiffness, hold, damping, air) = (node.number("stiffness"), node.number("hold"), node.number("damping"), node.number("air"))
    (volume, rub, gap, weight) = (node.number("volume"), node.number("rub"), node.number("gap") * 0.001, node.number("weight"))
    (wind, gusts) = (node.vector("wind"), node.number("gusts"))
  }

  static let gravity: Float = 9.81
  /// What bends a human hair, 72 µm thick, by the mass that a metre of it has: m⁴/s².
  static let bend: Float = 1e-3
}

/// Something that moving hair stays out of: the skin it grows on, or an object beside it.
public struct HairObstacle: Sendable {
  public var body: HairBody
  /// For a skin that several bones move: how much of each place goes with this one. The obstacles of a skin have one body.
  public var share: Share?
  public init(_ body: HairBody, share: Share? = nil) { (self.body, self.share) = (body, share) }

  /// Numbers from 0 to 1 in space, on a grid as `HairBody` has it.
  public struct Share: Sendable {
    public var origin: SIMD3<Float>, cell: Float, count: SIMD3<Int>, values: [Float]
    public init(origin: SIMD3<Float>, cell: Float, count: SIMD3<Int>, values: [Float]) {
      precondition(simd_reduce_min(count) >= 2 && values.count == count.x * count.y * count.z)
      (self.origin, self.cell, self.count, self.values) = (origin, cell, count, values)
    }
  }
}

/// A point of a guide, and the piece from there to the next one, at rest. As the shaders take it.
struct HairBead {
  /// Where the style has it, and how long the piece is: 0 at the tip.
  var place: SIMD4<Float>
  /// Which way the piece goes when nothing pulls at it, as seen from the one before, and how stiff the bend between the two is.
  var way = SIMD4<Float>(1, 0, 0, 0)
  /// Which way it is held, as the style has it, and how strongly.
  var hold = SIMD4<Float>(1, 0, 0, 0)
  /// Its mass, how far from the body it stays, how dense hair is around it, and how strongly the piece keeps its length.
  var more = SIMD4<Float>.zero
}

/// The guides of a groom at rest, ready to be moved. All masses are metres of hair, so that a hair's own weight does not matter.
///
/// The style is what the hair comes to rest in: every bend is made a little stronger the other way, by just as much as the weight of the hair takes out of it. Where
/// that would take too much, near the root of long hair, what the piece is held by does the rest.
final class HairGuides: Sendable {
  let beads: [HairBead]
  let points: Int
  let settings: HairSettings
  let obstacles: [HairObstacle]
  /// How many of the obstacles are bones of the skin: the first ones.
  let bones: Int
  /// Of the grid in which hairs feel each other.
  let cell: Float
  var count: Int { beads.count / points }
  let buffers = Once<HairMotionBuffers?>()

  static let grid = 64
  /// The most that a bend is made stronger, and that a hold is turned: the sine of the angle.
  static let most: Float = 0.35

  /// What is not like a single hair about a guide: half of how thick it is, for one that stands for a whole braid, and whether it keeps its form.
  struct Kind: Sendable, Equatable { var radius: Float = 0, isFixed = false }
  /// How much stiffer than a hair a braid bends, for its weight.
  private static let rod: Float = 40

  /// `gravity` as the style has it, in m/s². `kinds` has one for each guide, or none when all are hairs.
  init(_ places: [SIMD3<Float>], points: Int, settings: HairSettings, gravity: SIMD3<Float>, obstacles: [HairObstacle] = [], bones: Int = 0, kinds: [Kind] = []) {
    precondition(points >= 4 && places.count % points == 0 && bones <= obstacles.count)
    (self.points, self.settings, self.obstacles, self.bones) = (points, settings, obstacles, bones)
    let body = obstacles.first?.body
    var beads = filled(places.count, HairBead(place: .zero), by: 32 * points) { range, out in
      for g in range.lowerBound / points..<range.upperBound / points {
        let p = Array(places[g * points..<(g + 1) * points]), kind = kinds.isEmpty ? Kind() : kinds[g]
        var own = settings
        if kind.radius > 0 { own.stiffness *= Self.rod }
        for (k, bead) in Self.settled(p, own, gravity).enumerated() {
          var bead = bead
          // What the style has closer to the body stays there.
          if bones > 0, let body { bead.more.y = min(max(settings.gap, kind.radius), body.sample(p[k]).distance) } else { bead.more.y = kind.radius }
          if kind.isFixed { bead.hold = SIMD4(k + 1 < points ? unit(p[k + 1] - p[k], or: [0, -1, 0]) : [0, -1, 0], 100) }
          out[g * points + k] = bead
        }
      }
    }
    var low = SIMD3<Float>(repeating: .infinity), high = -low
    for p in places { (low, high) = (simd_min(low, p), simd_max(high, p)) }
    cell = min(max(simd_reduce_max(high - low) / Float(Self.grid - 8), 0.005), 0.04)
    // How dense the hair is where the style has it.
    let grid = HairKernel.gather(beads.map(\.place), Array(repeating: .zero, count: beads.count), beads, cell)
    for i in beads.indices { beads[i].more.z = HairKernel.feel(grid, places[i], cell).dense }
    // Nothing presses a braid apart.
    for (g, kind) in kinds.enumerated() where kind.radius > 0 { for k in 0..<points { beads[g * points + k].more.z = 1e9 } }
    self.beads = beads
  }

  @inline(__always) static func at(_ p: SIMD4<Float>) -> SIMD3<Float> { SIMD3(p.x, p.y, p.z) }

  /// A guide with bends and holds that keep it as it is under its own weight.
  static func settled(_ p: [SIMD3<Float>], _ s: HairSettings, _ gravity: SIMD3<Float>) -> [HairBead] {
    let n = p.count
    var beads = p.map { HairBead(place: SIMD4($0, 0)) }
    let l = (0..<n - 1).map { max(simd_distance(p[$0 + 1], p[$0]), 1e-5) }, whole = l.reduce(0, +)
    let e = (0..<n - 1).map { unit(p[$0 + 1] - p[$0], or: [0, -1, 0]) }
    for k in 0..<n { beads[k].more.x = 0.5 * ((k > 0 ? l[k - 1] : 0) + (k < n - 1 ? l[k] : 0)) }
    // A thousandth longer at ten times the earth's pull.
    let stretch = 1e5 * whole
    var frames = [HairFrame.start(e[0])]
    for i in 1..<n - 1 { frames.append(frames[i - 1].turned(to: e[i])) }
    var load = SIMD3<Float>.zero, next = SIMD3<Float>.zero, x = whole
    for i in (0..<n - 1).reversed() {
      load += beads[i + 1].more.x * gravity
      x -= 0.5 * l[i]
      let way = e[i], k = stretch / l[i]
      beads[i].place.w = l[i] - simd_dot(load, way) / k
      beads[i].more.w = k
      if i > 0 {
        // The first bend is one from the root on.
        let bend = s.stiffness * HairSettings.bend / (i == 1 ? l[0] + 0.5 * l[1] : 0.5 * (l[i - 1] + l[i]))
        let pull = next + l[i] * load, need = -(pull - simd_dot(pull, way) * way)
        var own = need / bend, much = simd_length(own)
        if much > Self.most { own *= Self.most / much; much = Self.most }
        let to = own + (1 - much * much).squareRoot() * way
        let left = need - bend * own, share = 1 - x / whole
        var hold = l[i] * s.hold * 10 * HairSettings.gravity * (whole - x) * share * share
        // Hair that stands up falls over unless it is held.
        hold += 1.5 * l[i] * max(0, -simd_dot(load, way))
        hold = max(hold, simd_length(left) / Self.most)
        beads[i].way = SIMD4(frames[i - 1].seen(to), bend)
        if hold > 0 {
          let off = left / hold
          beads[i].hold = SIMD4(off + max(1 - simd_length_squared(off), 0).squareRoot() * way, hold)
        } else { beads[i].hold = SIMD4(way, 0) }
        // What the piece before feels of this bend.
        next = bend * HairFrame.back(from: e[i - 1], to: to, way)
      } else {
        beads[0].way = SIMD4(way, 0)
        beads[0].hold = SIMD4(way, 0)
      }
      x -= 0.5 * l[i]
    }
    return beads
  }
}

/// How a piece of a hair lies: along it, and across. From piece to piece it turns no further than it has to.
struct HairFrame {
  var x, y: SIMD3<Float>
  static func start(_ x: SIMD3<Float>) -> HairFrame {
    let a = simd_abs(x), other: SIMD3<Float> = a.x <= a.y && a.x <= a.z ? [1, 0, 0] : a.y <= a.z ? [0, 1, 0] : [0, 0, 1]
    return HairFrame(x: x, y: unit(simd_cross(x, other), or: [0, 1, 0]))
  }
  func turned(to b: SIMD3<Float>) -> HairFrame {
    let c = max(1 + simd_dot(x, b), 0.01), to = y - simd_dot(y, b) / c * (x + b)
    return HairFrame(x: b, y: unit(to - simd_dot(to, b) * b, or: Self.start(b).y))
  }
  func seen(_ v: SIMD3<Float>) -> SIMD3<Float> { [simd_dot(v, x), simd_dot(v, y), simd_dot(v, simd_cross(x, y))] }
  func world(_ v: SIMD3<Float>) -> SIMD3<Float> { v.x * x + v.y * y + v.z * simd_cross(x, y) }
  /// The shortest turn from one way to another.
  static func turn(from a: SIMD3<Float>, to b: SIMD3<Float>) -> simd_float3x3 {
    let s = a + b, c = 1 / max(1 + simd_dot(a, b), 0.01), one = matrix_identity_float3x3.columns
    return simd_float3x3(one.0 - c * s.x * s + 2 * a.x * b, one.1 - c * s.y * s + 2 * a.y * b, one.2 - c * s.z * s + 2 * a.z * b)
  }
  /// `v` turned the other way around.
  static func back(from a: SIMD3<Float>, to b: SIMD3<Float>, _ v: SIMD3<Float>) -> SIMD3<Float> { turn(from: a, to: b).transpose * v }
}
