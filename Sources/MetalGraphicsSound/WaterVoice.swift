import Foundation
import simd

/// What water did in a tick that can be heard.
public struct WaterNoise: Equatable, Sendable {
  /// Litres of air that it caught, and how fast the water went there, in m/s.
  public var air: Float, speed: Float
  /// Drops that hit something: how many, how wide they are in mm, and how fast they were, in m/s.
  public var drops: Float, size: Float, hits: Float
  public init(air: Float = 0, speed: Float = 0, drops: Float = 0, size: Float = 0, hits: Float = 0) {
    self.air = air
    self.speed = speed
    self.drops = drops
    self.size = size
    self.hits = hits
  }

  /// With nothing in it that no water does, so that a wrong number of a simulation is never heard as a bang.
  fileprivate var possible: WaterNoise {
    func within(_ value: Float, _ most: Float) -> Float { value > 0 ? min(value, most) : 0 }
    return WaterNoise(air: within(air, 1000), speed: within(speed, 100), drops: within(drops, 1e6), size: within(size, 100), hits: within(hits, 100))
  }
}

/// The sound of water, from what it did tick by tick: the air that it caught rings as bubbles, and its drops hit. docs/Sound.md says what is worked out and what is chosen.
///
/// A bubble rings at the note of its size (Minnaert), dies away as van den Doel says, and rises a little in pitch while it nears the surface. How many there are of each size
/// is after Deane and Stokes, "Scale dependence of bubble creation mechanisms in breaking waves", 2002. A drop pushes the air as fast as its force on what it hits changes.
///
/// The bubbles and drops of a tick follow from its numbers, its number and the seed alone, and nothing is remembered from sample to sample, so any stretch can be asked
/// for at any time.
public final class WaterVoice: SoundTape, @unchecked Sendable {
  /// Samples in a tick.
  static let samples = Int(Air.rate) / 120

  /// A bubble: the sample at which it begins, its radius in m, and its pressure in Pa at 1 m as it begins.
  struct Bubble {
    let start: Int
    let radius, loud: Float
  }
  /// A drop that hits: the sample at which it does, how many samples its push lasts, and its highest pressure in Pa at 1 m.
  private struct Drop {
    let start: Int
    let length, loud: Float
  }

  private let lock = NSLock()
  private let seed: Int
  /// By tick, what the water did.
  private var noises = [WaterNoise]()
  /// The bubbles and drops of the known ticks, one tick after the other, and by tick where its own end.
  private var bubbles = [Bubble](), drops = [Drop](), bubbleEnds = [Int](), dropEnds = [Int]()
  /// Those of a tick that is not known yet, while it is played. Kept so that playing takes no new memory.
  private var laterBubbles = [Bubble](), laterDrops = [Drop]()
  /// How much the pitch of a bubble rises while it rings, as a part of what it dies away by. 0 in tests of the note alone.
  var rise = 0.1

  /// `seed` gives every water bubbles of its own.
  public init(name: String = "Water", seed: Int = 0) {
    self.seed = seed
    super.init([SoundSource(name: name, group: .water)])
  }

  public override var known: Int { lock.withLock { noises.count } }
  public override var goesOn: Bool { true }

  /// What the water did from a tick on. Ticks that are known already stay as they are.
  public func add(_ noises: [WaterNoise], from tick: Int) {
    lock.withLock {
      for (i, noise) in noises.enumerated() where tick + i == self.noises.count {
        let noise = noise.possible
        Self.make(noise, tick: tick + i, seed: seed, into: &bubbles)
        Self.make(noise, tick: tick + i, seed: seed, into: &drops)
        end(noise)
      }
    }
  }
  private func end(_ noise: WaterNoise) {
    noises.append(noise)
    bubbleEnds.append(bubbles.count)
    dropEnds.append(drops.count)
  }

  /// A tick with one bubble and nothing else in it, at its first sample. For tests.
  func add(bubble radius: Double, speed: Float) {
    lock.withLock {
      bubbles.append(Bubble(start: noises.count * Self.samples, radius: Float(radius), loud: Float(Self.pressure(radius: radius, speed: speed))))
      end(WaterNoise())
    }
  }
  /// A tick with one drop of so many mm and nothing else in it, at its first sample. For tests.
  func add(drop width: Float, speed: Float) {
    lock.withLock {
      drops.append(Self.drop(at: noises.count * Self.samples, width: Double(width) / 1000, speed: Double(speed)))
      end(WaterNoise())
    }
  }
  /// The bubbles of a known tick. For tests.
  func bubbles(of tick: Int) -> [Bubble] { lock.withLock { Array(bubbles[(tick > 0 ? bubbleEnds[tick - 1] : 0)..<bubbleEnds[tick]]) } }

  // MARK: A bubble

  /// Heat that the air in a bubble keeps as it is squeezed, the pressure around it in Pa, the weight of water in kg/m³, and what holds its surface together in N/m.
  private static let gamma = 1.4, around = 101_325.0, water = 1000.0, tension = 0.0726
  /// The part of the pressure of the water's speed that is out of balance when a bubble closes. Chosen by ear and not measured.
  static let share = 0.1

  /// Hz at which a bubble of so many metres radius rings (Minnaert).
  public static func pitch(radius: Double) -> Double { (3 * gamma * around / water).squareRoot() / (2 * .pi * radius) }
  /// How fast its ringing dies away, 1/s.
  public static func damping(radius: Double) -> Double { 0.13 / radius + 0.0072 / (radius * radius.squareRoot()) }

  /// Pa at 1 m in the air above the water. The bubble moves the surface by as much as its own volume changes.
  private static func pressure(radius: Double, speed: Float) -> Double {
    let off = 2 * tension / radius + share * 0.5 * water * Double(speed) * Double(speed)
    return 2 * (Air.density / water) * radius * off
  }

  // MARK: Which bubbles and drops a tick has

  /// The radii in m: the smallest, where the two slopes meet, and the bounds of the largest of a tick.
  static let smallest = 0.00015, bend = 0.001, least = 0.0003, largest = 0.01
  /// At most so many are made of a tick. Where there are more, each of those is louder in their place.
  static let most = 48, mostDrops = 32

  /// How many bubbles there are of each radius (Deane and Stokes): as r^−3/2 below 1 mm and as r^−10/3 above, up to a largest one.
  struct Sizes {
    /// Makes the two slopes meet.
    private static let meet = pow(bend, 10.0 / 3 - 1.5)
    /// The number below 1 mm and of all, in no unit, and the mean volume of a bubble in m³.
    private let below, all, top: Double
    let volume: Double

    init(largest: Double) {
      let low = min(largest, bend), high = max(largest, bend)
      below = 2 * (1 / smallest.squareRoot() - 1 / low.squareRoot())
      all = below + Self.meet * 3 / 7 * (pow(bend, -7.0 / 3) - pow(high, -7.0 / 3))
      let cubes = 0.4 * (pow(low, 2.5) - pow(smallest, 2.5)) + Self.meet * 1.5 * (pow(high, 2.0 / 3) - pow(bend, 2.0 / 3))
      volume = 4 * .pi / 3 * cubes / all
      top = largest
    }
    /// The radius below which a part of all bubbles lies.
    func radius(_ part: Double) -> Double {
      let number = part * all
      if number < below {
        let root = 1 / smallest.squareRoot() - number / 2
        return 1 / (root * root)
      }
      return min(top, pow(pow(bend, -7.0 / 3) - (number - below) * 7 / (3 * Self.meet), -3.0 / 7))
    }
  }

  /// Numbers in 0..<1 that are the same for the same tick and seed, whatever was asked before.
  private struct Random {
    private var state: UInt64
    init(tick: Int, seed: Int, stream: UInt64) {
      state = (UInt64(truncatingIfNeeded: tick) &* 2 &+ stream) &* 0xD1B5_4A32_D192_ED03 ^ UInt64(truncatingIfNeeded: seed) &* 0xABC9_8388_FB8F_AC03
    }
    mutating func next() -> Double {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
  }

  private static func make(_ noise: WaterNoise, tick: Int, seed: Int, into list: inout [Bubble]) {
    guard noise.air > 0 else { return }
    var random = Random(tick: tick, seed: seed, stream: 0)
    let air = Double(noise.air) / 1000
    // The largest holds no more than a tenth of the air.
    let sizes = Sizes(largest: min(largest, max(least, cbrt(air / 10 * 3 / (4 * .pi)))))
    let number = air / sizes.volume, crowd = number > Double(most)
    let count = crowd ? most : Int(number + random.next()), louder = crowd ? (number / Double(most)).squareRoot() : 1
    for _ in 0..<count {
      let radius = sizes.radius(random.next()), start = tick * samples + Int(random.next() * Double(samples))
      list.append(Bubble(start: start, radius: Float(radius), loud: Float(louder * pressure(radius: radius, speed: noise.speed))))
    }
  }

  private static func make(_ noise: WaterNoise, tick: Int, seed: Int, into list: inout [Drop]) {
    guard noise.drops > 0, noise.size > 0, noise.hits > 0 else { return }
    var random = Random(tick: tick, seed: seed, stream: 1)
    let number = Double(noise.drops), crowd = number > Double(mostDrops)
    let count = crowd ? mostDrops : Int(number + random.next()), louder = crowd ? (number / Double(mostDrops)).squareRoot() : 1
    for _ in 0..<count {
      let width = Double(noise.size) / 1000 * (0.7 + 0.7 * random.next()), start = tick * samples + Int(random.next() * Double(samples))
      list.append(drop(at: start, width: width, speed: Double(noise.hits), louder: louder))
    }
  }

  /// The force of a drop rises and falls once while it runs its own width, F = m·u/τ · (1 − cos 2πt/τ), and what is heard is F' / (4π c r), at 1 m.
  private static func drop(at start: Int, width: Double, speed: Double, louder: Double = 1) -> Drop {
    // Shorter than 4 samples is higher than any ear hears, so it is made longer and with that softer.
    let length = min(Double((rings - 1) * samples), max(4, width / speed * Air.rate)), lasts = length / Air.rate
    let momentum = water * .pi * width * width * width / 6 * speed
    return Drop(start: start, length: Float(length), loud: Float(louder * momentum / (2 * Air.speed * lasts * lasts)))
  }

  // MARK: The samples

  /// A bubble is heard until it has died away to this part.
  private static let gone = 1.0 / 1000
  /// Ticks for which the longest one is heard, from the tick in which it begins.
  static let rings = Int((-log(gone) / damping(radius: largest) * Air.rate / Double(samples)).rounded(.up)) + 1
  /// Samples from one exact value of a bubble to the next.
  private static let block = 64

  /// Adds what of a bubble lies in a stretch. Its blocks are counted from its own first sample, so that every stretch gets the same numbers.
  private func ring(_ bubble: Bubble, from: Int, into out: inout [Float], count: Int) -> Bool {
    let radius = Double(bubble.radius), dies = Self.damping(radius: radius)
    let length = min((Self.rings - 1) * Self.samples, Int(-log(Self.gone) / dies * Air.rate))
    let first = max(0, from - bubble.start), end = min(length, from + count - bubble.start)
    guard first < end else { return false }
    let turn = 2 * .pi * Self.pitch(radius: radius) / Air.rate, lift = rise * dies / Air.rate, fade = dies / Air.rate, shrink = exp(-fade)
    out.withUnsafeMutableBufferPointer { out in
      for start in stride(from: first / Self.block * Self.block, to: end, by: Self.block) {
        // Where it is at the start of the block, and the one turn that leads to where it is at the start of the next.
        let n = Double(start), phase = turn * (n + 0.5 * lift * n * n), loud = Double(bubble.loud) * exp(-fade * n)
        let angle = turn * (1 + lift * (n + 0.5 * Double(Self.block)))
        let a = Float(shrink * cos(angle)), b = Float(shrink * sin(angle))
        var x = Float(loud * cos(phase)), y = Float(loud * sin(phase))
        let skip = max(0, first - start), stop = min(Self.block, end - start), at = bubble.start + start - from
        for _ in 0..<skip { (x, y) = (x * a - y * b, x * b + y * a) }
        for i in skip..<stop {
          out[at + i] += y
          (x, y) = (x * a - y * b, x * b + y * a)
        }
      }
    }
    return true
  }

  private func hit(_ drop: Drop, from: Int, into out: inout [Float], count: Int) -> Bool {
    let first = max(0, from - drop.start), end = min(Int(drop.length.rounded(.up)), from + count - drop.start)
    guard first < end else { return false }
    let turn = 2 * .pi / drop.length
    for i in first..<end { out[drop.start + i - from] += drop.loud * sin(turn * Float(i)) }
    return true
  }

  // MARK: What a listener needs

  override func read(_ body: (any SoundReading) -> Void) { lock.withLock { body(Reader(voice: self)) } }
  private struct Reader: SoundReading {
    let voice: WaterVoice
    var any: Bool { !voice.noises.isEmpty }
    func time(at tick: Double) -> Double { tick / 120 }
    func tick(of time: Double, near: Int) -> Int { max(0, Int(time * 120)) }
    func place(_ source: Int, at time: Double, tick: Int) -> SIMD3<Double> { .zero }
    func samples(_ source: Int, from: Int, into out: inout [Float], count: Int) -> Bool { voice.play(from: from, into: &out, count: count) }
  }
  private func play(from: Int, into out: inout [Float], count: Int) -> Bool {
    if out.count < count { out = [Float](repeating: 0, count: count) }
    for i in 0..<count { out[i] = 0 }
    guard let last = noises.last, from + count > 0 else { return false }
    var any = false
    // By tick, then in the order in which they were made: the sum of a sample is the same whatever the stretch.
    for tick in max(0, from / Self.samples - Self.rings)..<((from + count - 1) / Self.samples + 1) {
      if tick < noises.count {
        for bubble in bubbles[(tick > 0 ? bubbleEnds[tick - 1] : 0)..<bubbleEnds[tick]] where ring(bubble, from: from, into: &out, count: count) { any = true }
        for drop in drops[(tick > 0 ? dropEnds[tick - 1] : 0)..<dropEnds[tick]] where hit(drop, from: from, into: &out, count: count) { any = true }
      } else {
        laterBubbles.removeAll(keepingCapacity: true)
        laterDrops.removeAll(keepingCapacity: true)
        Self.make(last, tick: tick, seed: seed, into: &laterBubbles)
        Self.make(last, tick: tick, seed: seed, into: &laterDrops)
        for bubble in laterBubbles where ring(bubble, from: from, into: &out, count: count) { any = true }
        for drop in laterDrops where hit(drop, from: from, into: &out, count: count) { any = true }
      }
    }
    return any
  }
}
