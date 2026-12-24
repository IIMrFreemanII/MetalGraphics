import Foundation
import simd

/// Mixture that left an engine's cylinders unburnt and catches fire in its exhaust, from tick to tick: with a bang and, where it gets as far as the
/// open end, with a flame.
///
/// It gathers where the pipes of all cylinders meet, and gas that follows pushes it out. A hot pipe lights it, or the hot gas of the next cylinder that did fire, and
/// some of it burns after a moment. How hot, how soon, how much and how fast is chosen.
public struct AfterBurn: Equatable, Sendable {
  /// kg of mixture that wait, and how warm the pipe is, in K.
  private(set) var waits: Float = 0, warmth: Float
  /// Seconds until it catches fire, below 0 when nothing glows.
  private var fuse: Float = -1
  /// The last bang: kg of mixture that burn in it, how many seconds ago it began, and for how many it lasts.
  private(set) var burnt: Float = 0, age: Float = 1e6, lasts: Float = 1

  /// What went out through the exhaust valves in a time: kg of gas, how many of them unburnt mixture, kg times K, and how many kg were hot enough to light mixture.
  typealias Spent = SIMD4<Double>
  static let lights = 1000.0

  /// How many times in a second it catches fire where everything is there for it.
  private static let often: Float = 9
  private static let least: Float = 4e-5, hot: Float = 700, holds: Float = 1.2e-3
  /// kg of gas that bring the pipe two thirds of the way to their own heat, and how much of that heat it gets.
  private static let warms: Float = 0.12, share: Float = 0.8
  static let cold: Float = 300, warm: Float = 720

  init(warmth: Float) { self.warmth = warmth }

  /// So many seconds later. `seed` is another number for each.
  func after(_ spent: Spent, _ seconds: Double, seed: Int) -> AfterBurn {
    var next = self, random = UInt64(truncatingIfNeeded: seed) &* 0x9E37_79B9_7F4A_7C15
    func chance() -> Float {
      random &+= 0x9E37_79B9_7F4A_7C15
      var z = (random ^ (random >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return Float((z ^ (z >> 31)) >> 40) * 0x1p-24
    }
    let long = Float(seconds), out = Float(max(0, spent.x))
    if out > 0 {
      next.warmth += (Self.share * Float(spent.z / spent.x) - warmth) * (1 - exp(-out / Self.warms))
      next.waits = (waits + Float(spent.y)) * exp(-out / Self.holds)
    }
    next.warmth += (Self.cold - next.warmth) * (1 - exp(-long / 40))
    next.age += long
    if fuse >= 0 {
      next.fuse -= long
      if next.fuse < 0, next.waits > Self.least / 2 {
        next.burnt = next.waits * (0.15 + 0.45 * chance() * chance())
        next.waits -= next.burnt
        next.age = min(long, -next.fuse)
        next.lasts = 0.003 + 0.007 * chance()
      }
    } else if next.waits > Self.least, next.warmth > Self.hot || spent.w > 1.2e-3 * seconds, next.age > lasts + 0.004, chance() < 1 - exp(-Self.often * long) {
      next.fuse = 0.002 + 0.006 * chance()
    }
    return next
  }
  /// Whether this bang began in the last `seconds`.
  func begins(within seconds: Double) -> Bool { burnt > 0 && age < Float(seconds) }

  /// kg that burn in a second, so long after it began: quickly more, then slowly less.
  private func burning(_ age: Double) -> Double {
    let x = age / Double(lasts)
    return x > 0 && x < 1 ? Double(burnt / lasts) * 12 * x * (1 - x) * (1 - x) : 0
  }
  /// The same at a time between two ticks, `seconds` apart, of which this is the later.
  func burning(at time: Double, of seconds: Double, before: AfterBurn) -> Double {
    let began = seconds - Double(age)
    return begins(within: seconds) && time >= began ? burning(time - began) : before.burning(Double(before.age) + time)
  }

  /// What a bang sends out of the open end: balls of flame, that grow, fly off and are gone after a twentieth of a second.
  func flame(_ age: Float, _ pipe: MachineVoice.Engine, silenced: Bool, seed: Int, into out: inout [SmokePuff]) {
    let before = pipe.pipes.firstIndex { $0.can != nil } ?? pipe.pipes.count, tubes = silenced ? pipe.pipes[...] : pipe.pipes[..<max(1, before)]
    let long = Float(tubes.reduce(0) { $0 + $1.length }), age = age - long / 400, lives: Float = 0.055
    guard age > 0, age < lives else { return }
    let comes = burnt * exp(-long / 0.9) * (silenced && before < pipe.pipes.count ? 0.5 : 1)
    guard comes > 1.5e-5 else { return }
    // A ball of burning petrol is 5.8 m wide for the cube root of its kg. Here it comes out as a jet.
    let wide = 5.8 * cbrt(comes / 15), x = age / lives, grows = min(1, 0.35 + 3 * x), fades = 1 - simd_smoothstep(0.35, 1, x)
    let mouth = SIMD3<Float>(silenced ? pipe.mouth : pipe.end), way = SIMD3<Float>(pipe.way)
    var turn = UInt64(truncatingIfNeeded: seed) &* 0x9E37_79B9_7F4A_7C15 | 1
    for i in 0..<5 {
      let k = Float(i) / 4
      turn = turn &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      let aside = SIMD3<Float>(Float(turn >> 48 & 255), Float(turn >> 40 & 255), Float(turn >> 32 & 255)) / 127.5 - 1
      let size = wide * grows * (0.28 + 0.75 * k * (1.35 - k))
      let at = mouth + way * (wide * (0.15 + 2.1 * k) * grows) + aside * (0.22 * wide * k) + SIMD3(0, 0.6 * wide * k * x, 0)
      out.append(SmokePuff(ball: SIMD4(at, size), depth: 0, glow: 5 * fades * (1.25 - 0.75 * k)))
    }
  }
}
