import Foundation

/// The layer along a timeline: at the same tick it is the same, however one got there.
///
/// Use it from one thread at a time.
public final class ThinTrack {
  /// What the layer is made from.
  public struct Setup: Equatable, Sendable {
    public var ground: ThinWater.Ground
    /// Millimetres of rain an hour.
    public var rate: Float
    /// How many times faster than in truth it gathers.
    public var pace: Float
    /// Minutes that it has rained when the timeline starts, in truth.
    public var before: Float

    public init(ground: ThinWater.Ground, rate: Float, pace: Float, before: Float) { (self.ground, self.rate, self.pace, self.before) = (ground, rate, pace, before) }
  }

  /// Ticks between two steps, and between two moments that are kept.
  public static let stride = 4
  private static let apart = 240
  private static let most = 64
  /// Millimetres that a wheel leaves where it has rolled.
  private static let left: Float = 0.2

  private let setup: Setup
  private let water: ThinWater
  private let start: [Float16]
  private var kept: [(tick: Int, depths: [Float16])] = []
  private var at = 0

  public init(_ setup: Setup) throws {
    self.setup = setup
    water = try ThinWater(setup.ground)
    let seconds = max(0, setup.before) * 60
    if seconds > 0 {
      // Parts of half a second, at most so many: with more minutes each gets more rain.
      let time = min((seconds / 0.5).rounded(.up), 2400) * 0.5
      water.step(time, rain: setup.rate * seconds / time)
    }
    start = water.rounded()
    water.load(start)
  }

  /// Metres of wheel tracks, by tick, asked once for each step: nil for none. It is given how many millimetres stand at a place before the wheels roll there, nil beside the map.
  public var wheels: ((_ tick: Int, _ depth: (SIMD2<Float>) -> Float?) -> [(from: SIMD2<Float>, to: SIMD2<Float>, width: Float)])? {
    didSet {
      kept = []
      water.load(start)
      at = 0
    }
  }

  /// The depths in mm at a tick. Rain falls from tick 0 on.
  public func depths(at tick: Int) -> [Float] {
    let tick = max(0, tick) / Self.stride * Self.stride
    let best = kept.last { $0.tick <= tick }
    if tick < at || (best?.tick ?? 0) > at {
      at = best?.tick ?? 0
      water.load(best?.depths ?? start)
    }
    while at < tick {
      at += Self.stride
      water.step(Float(Self.stride) / 120, rain: setup.rate * setup.pace)
      for wheel in wheels?(at, water.millimetres) ?? [] { water.roll(from: wheel.from, to: wheel.to, width: wheel.width, left: Self.left) }
      if at % Self.apart == 0 { keep() }
    }
    return water.depths
  }

  /// Millimetres on whatever else is out in the rain and not in the map.
  public func film(at tick: Int) -> Float {
    min(0.4, setup.rate * (max(0, setup.before) / 60 + setup.pace * Float(max(0, tick)) / 120 / 3600))
  }

  /// Rounds the water to what is kept, whether it is kept or not, so that going on from a kept moment is going on.
  private func keep() {
    let depths = water.rounded()
    water.load(depths)
    guard at > (kept.last?.tick ?? 0) else { return }
    if kept.count >= Self.most { kept = kept.enumerated().filter { $0.offset % 2 == 0 }.map(\.element) }
    kept.append((at, depths))
  }
}
