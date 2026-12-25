import Foundation

/// Brings real pressures to what loudspeakers can give, as a camera's exposure does with light: by how loud it is, and slowly. A fire at night is heard as well as an
/// engine. What is still too loud is held back just before it comes.
public struct SoundLevel: Sendable {
  /// Whether it follows the loudness. Else 100 dB always come out the same.
  public var automatic = true
  /// 0 to 1, after everything else.
  public var volume: Float = 1

  /// The loudness lies at 20 dB below full. Between these, in dB, all is brought there.
  private static let loud = 110.0, quiet = 25.0, still = 100.0
  /// Below this in dB it follows much more slowly, so that what an engine leaves behind as it stops is not lifted up.
  private static let calm = 80.0
  /// What 1 Pa becomes, in dB, so that a sound of this level lies 20 dB below full.
  private static func gain(_ level: Double) -> Double { -20 - (level + 20 * log10(Air.quiet)) }
  private static let ahead = 48, ceiling: Float = 0.89

  private var now: Double?, meanSquare = 0.0, old = 0.0, heard = 0
  /// Slow parts of a sound count less, as for the ear.
  private var low = [Double]()
  private var late = [[Float]](), needs = [Float](repeating: 1, count: ahead), at = 0, held: Float = 1, applied: Float = 0

  public init() {}

  /// As after a pause: what comes next is taken at once for how loud it is.
  public mutating func reset() { self = with(Self()) { [automatic, volume] in ($0.automatic, $0.volume) = (automatic, volume) } }
  private func with(_ new: Self, _ change: (inout Self) -> Void) -> Self {
    var new = new
    change(&new)
    return new
  }

  /// How loud it is now, in dB, by what counts for the level.
  public var loudness: Double { meanSquare > 0 ? 10 * log10(meanSquare / (Air.quiet * Air.quiet)) : 0 }
  /// What 1 Pa becomes.
  public var gain: Double { pow(10, (now ?? Self.gain(Self.still)) / 20) }

  /// Pa become samples between −1 and 1, a millisecond later. All channels have as many samples.
  public mutating func play(_ sound: inout [[Float]]) {
    let count = sound.first?.count ?? 0
    guard count > 0 else { return }
    if late.count != sound.count {
      late = sound.map { _ in [Float](repeating: 0, count: Self.ahead) }
      low = sound.map { _ in 0 }
    }
    var sum = 0.0
    let slow = 1 - exp(-2 * .pi * 250 / Air.rate)
    for c in sound.indices {
      var l = low[c]
      for x in sound[c] {
        l += slow * (Double(x) - l)
        let high = Double(x) - l
        sum += high * high
      }
      low[c] = l
    }
    let time = Double(count) / Air.rate, fresh = sum / Double(count * sound.count)
    // In the first moments a short while must do for the mean.
    let audible = fresh > 1e-13
    if audible { heard += count }
    let known = Double(heard) / Air.rate
    meanSquare += (fresh - meanSquare) * (1 - exp(-time / min(0.4, max(0.02, known / 3))))
    if audible || now == nil {
      let wanted = Self.gain(automatic ? min(Self.loud, max(Self.quiet, loudness)) : Self.still), was = now ?? wanted
      let pace = known < 0.4 || !automatic ? 0.05 : wanted < was ? 0.2 : was < Self.gain(Self.calm) ? 2.5 : 10
      now = was + (wanted - was) * (1 - exp(-time / pace))
    }
    let to = Float(gain), from = applied == 0 ? to : applied, step = (to - from) / Float(count)
    applied = to
    for i in 0..<count {
      let g = from + step * Float(i + 1)
      var peak: Float = 0
      for c in sound.indices {
        sound[c][i] *= g
        peak = max(peak, abs(sound[c][i]))
      }
      needs[at] = peak > Self.ceiling ? Self.ceiling / peak : 1
      // The least that is needed for anything on its way, reached as it comes, and let go slowly.
      var least: Float = 1
      if peak > Self.ceiling || held < 1 || needs.contains(where: { $0 < 1 }) { least = needs.min()! }
      held = least < held ? max(least, held - (1 - least) / Float(Self.ahead - 1)) : min(least, held + 1 / Float(0.08 * Air.rate))
      for c in sound.indices {
        let x = late[c][at]
        late[c][at] = sound[c][i]
        sound[c][i] = min(1, max(-1, x * held)) * volume
      }
      at = (at + 1) % Self.ahead
    }
  }
}
