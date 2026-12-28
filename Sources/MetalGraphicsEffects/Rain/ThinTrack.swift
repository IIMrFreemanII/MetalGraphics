import Foundation

/// The film that rain leaves on all that is out in it, along a timeline.
public struct RainFilm: Equatable, Sendable {
  /// Millimetres of rain an hour, how many times faster than in truth it gathers, and minutes that it has rained when the timeline starts.
  public var rate, pace, before: Float

  public init(rate: Float, pace: Float, before: Float) { (self.rate, self.pace, self.before) = (rate, pace, before) }

  /// Millimetres at a tick. More than 0.4 runs off.
  public func at(_ tick: Int) -> Float { min(0.4, rate * (max(0, before) / 60 + pace * Float(max(0, tick)) / 120 / 3600)) }
}

/// The layer along a timeline: at the same tick it is the same, however one got there.
///
/// Use it from one thread at a time.
public final class ThinTrack {
  /// What the layer is made from.
  public struct Setup: Equatable, Sendable {
    public var ground: ThinWater.Ground
    /// Millimetres of rain an hour.
    public var rate: Float
    /// How many times faster than in truth it gathers and runs together.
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

  public let setup: Setup
  private let water: ThinWater
  private let start: [Float16]
  private var kept: [(tick: Int, depths: [Float16])] = []
  /// The tick it has got to, and the depths in mm there.
  public private(set) var at = 0
  public var depths: [Float] { water.depths }

  public init(_ setup: Setup) throws {
    self.setup = setup
    water = try ThinWater(setup.ground)
    let seconds = max(0, setup.before) * 60
    if seconds > 0 {
      // Parts of a fifth of a second, at most so many: with more minutes each gets more rain.
      let time = min((seconds / 0.2).rounded(.up), 3000) * 0.2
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
    go(to: tick)
    return water.depths
  }
  /// The wheels do something else from now on after a tick.
  public func change(after tick: Int) {
    kept.removeAll { $0.tick > tick }
    guard at > tick else { return }
    at = kept.last?.tick ?? 0
    water.load(kept.last?.depths ?? start)
  }
  /// Brings it to a tick, or as far as `going` lets it, and says whether it is there.
  @discardableResult public func go(to tick: Int, going: () -> Bool = { true }) -> Bool {
    let tick = max(0, tick) / Self.stride * Self.stride
    let best = kept.last { $0.tick <= tick }
    if tick < at || (best?.tick ?? 0) > at {
      at = best?.tick ?? 0
      water.load(best?.depths ?? start)
    }
    while at < tick {
      at += Self.stride
      let seconds = Float(Self.stride) / 120 * setup.pace
      water.step(seconds, rain: setup.rate, longest: max(0.2, seconds / 16))
      for wheel in wheels?(at, water.millimetres) ?? [] { water.roll(from: wheel.from, to: wheel.to, width: wheel.width, left: Self.left) }
      if at % Self.apart == 0 { keep() }
      if at < tick, !going() { return false }
    }
    return true
  }

  /// Millimetres on whatever else is out in the rain and not in the map.
  public func film(at tick: Int) -> Float { RainFilm(rate: setup.rate, pace: setup.pace, before: setup.before).at(tick) }

  /// Rounds the water to what is kept, whether it is kept or not, so that going on from a kept moment is going on.
  private func keep() {
    let depths = water.rounded()
    water.load(depths)
    guard at > (kept.last?.tick ?? 0) else { return }
    if kept.count >= Self.most { kept = kept.enumerated().filter { $0.offset % 2 == 0 }.map(\.element) }
    kept.append((at, depths))
  }
}
