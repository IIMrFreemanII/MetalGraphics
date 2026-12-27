import Foundation

/// The kinds of sound that machines and effects make, as a mixer has them.
public enum SoundGroup: String, CaseIterable, Codable, Sendable { case exhaust, intake, engine, gears, tyres, brakes, wind, road, fire, water }

/// How much of each kind of sound is heard. With nothing set all of it is as loud as it really is.
public struct SoundMix: Equatable, Sendable, Codable {
  public struct Strip: Equatable, Sendable {
    /// dB more or less than it really is, within `SoundMix.levels`.
    public var level: Double
    public var muted: Bool
    public init(level: Double = 0, muted: Bool = false) {
      self.level = level
      self.muted = muted
    }
  }
  public static let levels = -40.0...12.0
  /// Only those that are not as they really are.
  private var strips = [SoundGroup: Strip]()
  public init() {}

  public subscript(group: SoundGroup) -> Strip {
    get { strips[group] ?? Strip() }
    set {
      let level = newValue.level.isFinite ? min(Self.levels.upperBound, max(Self.levels.lowerBound, newValue.level)) : 0, new = Strip(level: level, muted: newValue.muted)
      strips[group] = new == Strip() ? nil : new
    }
  }
  /// What a pressure of this kind is multiplied by.
  public func gain(_ group: SoundGroup) -> Float {
    let strip = self[group]
    return strip.muted ? 0 : Float(pow(10, strip.level / 20))
  }

  // By name, so that a kind that a later version adds takes nothing away here.
  private struct Saved: Codable { var level: Double?, muted: Bool? }
  public init(from decoder: any Decoder) throws {
    for (name, saved) in try decoder.singleValueContainer().decode([String: Saved].self) {
      if let group = SoundGroup(rawValue: name) { self[group] = Strip(level: saved.level ?? 0, muted: saved.muted ?? false) }
    }
  }
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(Dictionary(uniqueKeysWithValues: strips.map { ($0.rawValue, Saved(level: $1.level == 0 ? nil : $1.level, muted: $1.muted ? true : nil)) }))
  }
}
