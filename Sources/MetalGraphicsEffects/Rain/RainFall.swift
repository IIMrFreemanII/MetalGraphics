import Foundation
import simd

/// Rain as it was measured: Marshall and Palmer's sizes, and how fast drops of each size fall after Atlas and others (1973).
public struct RainFall: Codable, Equatable, Sendable {
  /// Millimetres an hour.
  public var rate: Float
  /// Metres a second. Only x and z count.
  public var wind: SIMD3<Float>

  public init(rate: Float, wind: SIMD3<Float> = .zero) {
    self.rate = min(max(rate, 0.1), 200)
    self.wind = wind
  }

  /// How fast there are fewer drops the larger they are, for each mm.
  public var steepness: Float { 4.1 * pow(rate, -0.21) }
  /// Drops in a cubic metre with a diameter between two, in mm.
  public func count(from a: Float, to b: Float) -> Float {
    let steep = steepness
    return 8000 / steep * (exp(-steep * a) - exp(-steep * b))
  }
  /// Metres a second through still air, for a diameter in mm.
  public static func speed(_ diameter: Float) -> Float { max(0.1, 9.65 - 10.3 * exp(-0.6 * diameter)) }
  /// The diameter of the largest drops in mm.
  public static let largest: Float = 6
  /// Grams of water that reach a square metre in a second.
  public var grams: Float { rate / 3.6 }

  /// A drop in the air.
  public struct Drop: Equatable, Sendable {
    /// Metres, and metres a second.
    public var position: SIMD3<Float>
    public var velocity: SIMD3<Float>
    /// In mm.
    public var diameter: Float
    /// How many times as large it is drawn, 1 for near ones.
    public var shown: Float
    /// How much more light it bends than one of its size does, for those that are too small to be drawn.
    public var more: Float

    public init(position: SIMD3<Float>, velocity: SIMD3<Float>, diameter: Float, shown: Float = 1, more: Float = 1) {
      (self.position, self.velocity, self.diameter, self.shown, self.more) = (position, velocity, diameter, shown, more)
    }
  }

  /// What of the rain around an eye is wanted.
  public struct View: Equatable, Sendable {
    /// Where the eye looks, of length 1.
    public var forward: SIMD3<Float>
    /// Of half the widest angle of the picture, with some room. -1 for all sides.
    public var cosine: Float
    /// The most drops that are wanted.
    public var most: Int
    /// Metres: how far drops are drawn at all, and how far all of them are.
    public var reach: Float
    public var near: Float

    public init(forward: SIMD3<Float>, cosine: Float, most: Int = 40_000, reach: Float = 14, near: Float = 3) {
      (self.forward, self.cosine, self.most, self.reach, self.near) = (forward, cosine, most, reach, near)
    }
  }

  /// Seconds that the splash of a drop is seen.
  static let splash: Float = 0.10
  /// A drop nearer to the eye than this would fill the picture.
  static let closest: Float = 0.5
  private static let classes = 6

  /// The smallest diameter that is drawn, in mm: so large that no more than about `most` drops are in view.
  func least(_ view: View) -> Float {
    let near = max(min(view.near, view.reach), Self.closest), closest = Self.closest
    let volume = 2 * .pi * (1 - view.cosine) * ((near * near * near - closest * closest * closest) / 3 + view.near * view.near * max(0, view.reach - view.near))
    var tenths = 6
    while tenths < 59, count(from: Float(tenths) / 10, to: Self.largest) * volume > Float(view.most) { tenths += 1 }
    return Float(tenths) / 10
  }

  /// How much of the light that all drops bend goes through those larger than so many mm: as the squares of their diameters.
  func bends(from least: Float) -> Float {
    let steep = steepness
    return exp(-steep * least) * (steep * steep * least * least / 2 + steep * least + 1)
  }

  /// From where to where along x a row of places comes within `around` of what an eye sees, a cone. `row` is how far the row is from the eye in y and z. Nil where that is not so easy to say,
  /// and a stretch that ends before it starts where none of it does.
  private static func inView(_ cosine: Float, _ sine: Float, _ forward: SIMD3<Float>, _ row: SIMD2<Float>, _ around: Float) -> (lowerBound: Float, upperBound: Float)? {
    guard cosine > 0.05 else { return nil }
    // A place p is in it if the root of |p|² - (p·f)² is no more than (p·f · sine + around) / cosine: a square in x.
    let along = row.x * forward.y + row.y * forward.z, wide = (along * sine + around) / cosine, slope = forward.x * sine / cosine
    let a = 1 - forward.x * forward.x - slope * slope, b = -forward.x * along - slope * wide, c = simd_length_squared(row) - along * along - wide * wide
    // Rows that go along with the view never leave it on one side.
    guard a > 0.01 else { return nil }
    let under = b * b - a * c
    guard under >= 0 else { return (1, -1e9) }
    let root = under.squareRoot()
    return ((-b - root) / a, (-b + root) / a)
  }

  /// The drops around an eye at a moment, and the splashes of those that have just met the top of something, as places and radii in metres. The same moment always gives the same
  /// drops. Without `tops` no drop ends.
  public func drops(near eye: SIMD3<Float>, at seconds: Double, view: View, tops: TopMap?) -> (drops: [Drop], splashes: [SIMD4<Float>]) {
    let steep = steepness, least = least(view), more = 1 / bends(from: least)
    let lowest = exp(-steep * least), highest = exp(-steep * Self.largest), share = (lowest - highest) / Float(Self.classes)
    let each = count(from: least, to: Self.largest) / Float(Self.classes)
    guard each > 0, view.reach > 0 else { return ([], []) }
    // Cells that have 2 drops on average.
    let side = cbrt(2 / each)
    let cosine = simd_clamp(view.cosine, -1, 1), sine = (1 - cosine * cosine).squareRoot(), forward = view.forward
    // The chances of up to so many drops in such a cell.
    let upTo = {
      var chances = [Float](), term = exp(Float(-2)), sum = term
      for i in 1...8 {
        chances.append(sum)
        term *= 2 / Float(i)
        sum += term
      }
      return chances
    }()
    /// How much larger a drop so far from the eye is drawn, or nil if it is not.
    @Sendable func shown(_ from: SIMD3<Float>, _ luck: Float) -> Float? {
      let distance = simd_length(from)
      guard distance >= Self.closest, distance <= view.reach, simd_dot(from, forward) >= cosine * distance else { return nil }
      if distance <= view.near { return 1 }
      let part = view.near / distance
      return luck < part * part ? distance / view.near : nil
    }

    /// The drops of one size class, which know nothing of the others.
    @Sendable func fall(_ kind: Int) -> (drops: [Drop], splashes: [SIMD4<Float>]) {
      var drops = [Drop](), splashes = [SIMD4<Float>]()
      let top = lowest - share * Float(kind)
      var speed: Float = 0
      for m in 0..<16 { speed += Self.speed(-log(top - share * (Float(m) + 0.5) / 16) / steep) / 16 }
      let velocity = SIMD3<Float>(wind.x, -speed, wind.z)
      // The frame that moves with these drops, in whole cells and a rest.
      let gone = SIMD3<Double>(velocity) * seconds, whole = (gone / Double(side)).rounded(.down)
      let rest = SIMD3<Float>(gone - whole * Double(side)), shift = SIMD3<Int>(whole)
      // A drop that has gone through something may still splash in view.
      let beyond = tops == nil ? 0 : simd_length(velocity) * Self.splash
      let reach = view.reach + beyond, around = 0.5 * Float(3).squareRoot() * side + beyond
      let low = SIMD3<Int>(((eye - reach - rest) / side).rounded(.down)), high = SIMD3<Int>(((eye + reach - rest) / side).rounded(.down))
      for y in low.y...high.y {
        for z in low.z...high.z {
          // Only the part of the row that comes within reach.
          let dy = max(0, abs((Float(y) + 0.5) * side + rest.y - eye.y) - side / 2), dz = max(0, abs((Float(z) + 0.5) * side + rest.z - eye.z) - side / 2)
          let left = reach * reach - dy * dy - dz * dz
          guard left > 0 else { continue }
          var half = left.squareRoot(), start = -half
          // And only the part of it in view, with a cell to spare on either side. Each cell is still looked at on its own.
          if let part = Self.inView(cosine, sine, forward, SIMD2((Float(y) + 0.5) * side + rest.y - eye.y, (Float(z) + 0.5) * side + rest.z - eye.z), around) {
            (start, half) = (max(start, part.lowerBound - 1.5 * side), min(half, part.upperBound + 1.5 * side))
          }
          guard start <= half else { continue }
          let first = max(low.x, Int(((eye.x + start - rest.x) / side).rounded(.down))), last = min(high.x, Int(((eye.x + half - rest.x) / side).rounded(.down)))
          guard first <= last else { continue }
          for x in first...last {
            let cell = SIMD3<Float>(Float(x), Float(y), Float(z))
            let middle = (cell + 0.5) * side + rest - eye, square = simd_length_squared(middle)
            let farthest = view.reach + around
            guard square <= farthest * farthest else { continue }
            let along = simd_dot(middle, forward)
            guard max(0, square - along * along).squareRoot() * cosine - along * sine <= around else { continue }
            let hash = mixed(mixed(UInt32(truncatingIfNeeded: x &- shift.x), UInt32(truncatingIfNeeded: y &- shift.y), UInt32(truncatingIfNeeded: z &- shift.z)), UInt32(kind), 0)
            let luck = chance(hash)
            var number = 0
            while number < 8, luck >= upTo[number] { number += 1 }
            guard number > 0 else { continue }
            let nearest = max(square.squareRoot() - around, 0)
            let most = nearest <= view.near ? 1 : (view.near / nearest) * (view.near / nearest)
            for i in 0..<UInt32(number) {
              // Whether a far one stays goes by the drop, so that it is the same one each time.
              let keep = chance(mixed(hash, i, 1))
              guard keep < most else { continue }
              let inCell = SIMD3(chance(mixed(hash, i, 2)), chance(mixed(hash, i, 3)), chance(mixed(hash, i, 4)))
              let position = (cell + inCell) * side + rest
              let diameter = -log(top - share * chance(mixed(hash, i, 5))) / steep
              if let tops, position.y < tops.height(at: [position.x, position.z]) {
                var age: Float = 0
                for _ in 0..<3 { age = (tops.height(at: [position.x - velocity.x * age, position.z - velocity.z * age]) - position.y) / speed }
                guard age >= 0, age <= Self.splash else { continue }
                var hit = position - velocity * age
                hit.y = tops.height(at: [hit.x, hit.z])
                guard let shown = shown(hit - eye, keep) else { continue }
                let radius = max(0.18 * diameter / 2, 0.25) * shown / 1000
                for ball in 0..<UInt32(4) {
                  let way = 2 * .pi * chance(mixed(hash, i, 8 + 3 * ball))
                  let out = 0.6 + 0.8 * chance(mixed(hash, i, 9 + 3 * ball)), up = 0.7 + 0.9 * chance(mixed(hash, i, 10 + 3 * ball))
                  let at = hit + SIMD3(cos(way) * out, up - 4.905 * age, sin(way) * out) * age
                  if at.y >= tops.height(at: [at.x, at.z]) { splashes.append(SIMD4(at, radius)) }
                }
              } else {
                guard let shown = shown(position - eye, keep) else { continue }
                drops.append(Drop(position: position, velocity: velocity, diameter: diameter, shown: shown, more: more))
              }
            }
          }
        }
      }
      return (drops, splashes)
    }
    // Each on a core of its own, and one after the other in what comes out.
    var parts = [(drops: [Drop], splashes: [SIMD4<Float>])](repeating: ([], []), count: Self.classes)
    parts.withUnsafeMutableBufferPointer { parts in
      nonisolated(unsafe) let parts = parts
      DispatchQueue.concurrentPerform(iterations: Self.classes) { parts[$0] = fall($0) }
    }
    return (parts.flatMap(\.drops), parts.flatMap(\.splashes))
  }
}

/// Three whole numbers mixed into one that looks random, as `mixed` in Air.h.
@inline(__always) func mixed(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 {
  var h = x &* 0x9E37_79B1 ^ y &* 0x85EB_CA77 ^ z &* 0xC2B2_AE3D
  h ^= h >> 15
  h = h &* 0x2C1B_3C6D
  h ^= h >> 12
  h = h &* 0x297A_2D39
  return h ^ (h >> 15)
}
/// A number from 0 to just below 1 out of a mixed one.
@inline(__always) func chance(_ hash: UInt32) -> Float { Float(hash >> 8) * 0x1p-24 }
