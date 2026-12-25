import Accelerate
import Foundation
import simd

/// The roar of a fire, from the heat it gives tick by tick, and the crackle of the wood in it. docs/Sound.md says what is worked out and what is chosen.
///
/// Gas that burns swells, and pushes the air away as fast as the heat of the whole fire changes: p = (γ − 1) / (4π c² r) · dQ/dt (Strahle). A tick holds what is slower than
/// some 20 Hz. What is faster is noise, as strong as the heat just below that flutters, and weaker with f^−5/2 (Clavin and Siggia), as in Chadwick and James,
/// "Animating Fire with Sound", 2011. What is slower than any ear hears, above all the puffs of the flame, is left out: it is far stronger than the rest.
///
/// Where water boils in wood, it bursts now and then: a pop that rings for a few thousandths of a second, of which the solver says when and how loud.
///
/// Nothing is remembered from sample to sample, so any stretch can be asked for at any time.
public final class FireTrack: SoundTape, @unchecked Sendable {
  /// Samples in a tick.
  static let samples = Int(Air.rate) / 120
  /// Pa at 1 m for each kW that the heat changes in a second. γ of air is 1.4.
  static let push = 0.4 / (4 * .pi * Air.speed * Air.speed) * 1000

  private let lock = NSLock()
  /// By tick, the kilowatts it gave, and how strongly they fluttered up to there: the density of dQ/dt at `middle`, in kW/s for a root of Hz.
  private var heats = [Float](), flutters = [Float]()
  /// By tick, how loud it popped. 0 where it did not.
  private var pops = [Float]()
  /// By tick, how fast the heat changed up to there, in kW/s, without what is too slow to be heard.
  private var changes = [Float]()
  private var power = 0.0, past = SIMD2<Double>.zero
  /// Takes out what lies below 16 Hz, tick by tick: Butterworth's second order.
  private static let cut: (b: Double, a1: Double, a2: Double) = {
    let k = tan(Double.pi * 16 / 120), d = 1 / (1 + 2.0.squareRoot() * k + k * k)
    return (d, 2 * (k * k - 1) * d, (1 - 2.0.squareRoot() * k + k * k) * d)
  }()
  /// Where in the noise it begins, so that two fires do not roar in step.
  private let begin: Int

  /// `seed` gives every fire a roar of its own.
  public init(name: String = "Fire", seed: Int = 0) {
    begin = Int(UInt(bitPattern: seed) % 1_000_003) * 7
    super.init([SoundSource(name: name, group: .fire)])
    // Whoever plays cannot wait for it.
    DispatchQueue.global(qos: .userInitiated).async { _ = Self.noise }
  }

  public override var known: Int { lock.withLock { heats.count } }
  public override var goesOn: Bool { true }

  /// What it gave from a tick on, in kilowatts, and how loud it popped, as `AirSolver.State.crackle` says. Ticks that are known already stay as they are.
  public func add(_ kilowatts: [Float], pops: [Float] = [], from tick: Int) {
    lock.withLock {
      for (i, q) in kilowatts.enumerated() where tick + i == heats.count {
        let change = Double(q - (heats.last ?? 0)) * 120, heard = Self.cut.b * change + past.x
        past = [past.y - 2 * Self.cut.b * change - Self.cut.a1 * heard, Self.cut.b * change - Self.cut.a2 * heard]
        changes.append(Float(heard))
        heats.append(q)
        self.pops.append(i < pops.count ? pops[i] : 0)
        // The noise follows within a tenth of a second.
        let v = Double(band(heats.count - 1)), share = 1 - exp(-1 / (120 * Self.follows))
        power += (v * v - power) * share
        flutters.append(Float((power / Self.wide).squareRoot()))
      }
    }
  }

  // MARK: How strongly it flutters

  /// The frequency where the noise takes over, and how fast it follows, in seconds.
  static let middle = 15.0
  private static let follows = 0.1
  /// A window of 16 ticks lets about 10 to 20 Hz of dQ/dt through.
  private static let taps: [Float] = {
    let n = 16, shape = (0..<n).map { i in (0.5 - 0.5 * cos(2 * .pi * (Double(i) + 0.5) / Double(n))) * cos(2 * .pi * middle / 120 * (Double(i) - Double(n - 1) / 2)) }
    let mean = shape.reduce(0, +) / Double(n)
    return shape.map { Float($0 - mean) }
  }()
  /// The Hz that it lets through, each counted by how much of a noise with the slope of the fire's comes out of it there.
  private static let wide: Double = {
    var sum = 0.0
    for k in 0..<600 {
      let hertz = (Double(k) + 0.5) / 10
      var (a, b) = (0.0, 0.0)
      for (i, t) in taps.enumerated() {
        a += Double(t) * cos(2 * .pi * hertz / 120 * Double(i))
        b += Double(t) * sin(2 * .pi * hertz / 120 * Double(i))
      }
      // Below a few Hz the flame puffs, which is no noise.
      sum += (a * a + b * b) * pow(max(hertz, 4) / middle, slope) * 0.1
    }
    return sum
  }()
  /// How the power of the noise goes with the frequency.
  static let slope = -2.5
  private func band(_ last: Int) -> Float {
    var sum: Float = 0
    for (i, t) in Self.taps.enumerated() { sum += t * (heat(last - i) - heat(last - i - 1)) * 120 }
    return sum
  }
  private func heat(_ tick: Int) -> Float { tick < 0 ? 0 : heats[min(tick, heats.count - 1)] }

  // MARK: The noise above it

  /// Four loops that never come round together within a minute, each with the frequencies between two of `parts`. Their power at `middle` would be 1 for each Hz.
  private static let parts = [8.0, 120, 500, 2000, 18_000]
  static let noise: [[Float]] = zip([262_144, 245_760, 196_608, 163_840], zip(parts, parts.dropFirst())).enumerated().map { loop($1.0, from: $1.1.0, to: $1.1.1, seed: $0) }
  private static func loop(_ count: Int, from low: Double, to high: Double, seed: Int) -> [Float] {
    let half = count / 2
    var state = UInt64(seed + 1) &* 0x9E37_79B9_7F4A_7C15, whole = 0.0
    var (re, im) = ([Float](repeating: 0, count: half), [Float](repeating: 0, count: half))
    for k in 1..<half {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      let hertz = Double(k) * Air.rate / Double(count)
      guard hertz >= low, hertz < high else { continue }
      // The ticks themselves hold what is below: together they are the straight line.
      let four = pow(hertz / 30, 4), square = pow(hertz / middle, slope) * four / (1 + four) * Air.rate / Double(count)
      let size = square.squareRoot(), turn = 2 * .pi * Double(state >> 11) / Double(1 << 53)
      whole += square
      (re[k], im[k]) = (Float(size * cos(turn)), Float(size * sin(turn)))
    }
    guard whole > 0, let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(count), .INVERSE) else { return [Float](repeating: 0, count: count) }
    defer { vDSP_DFT_DestroySetup(setup) }
    var (even, odd) = (re, im)
    vDSP_DFT_Execute(setup, re, im, &even, &odd)
    var out = [Float](repeating: 0, count: count)
    for i in 0..<half { (out[2 * i], out[2 * i + 1]) = (even[i], odd[i]) }
    return vDSP.multiply(Float((whole / Double(vDSP.meanSquare(out))).squareRoot()), out)
  }

  // MARK: Pops

  /// Pa at 1 m of a pop that is 1 loud, at its first and highest wave.
  static let pop: Float = 0.25
  /// Ticks for which the longest one is heard.
  private static let rings = 10
  /// One pop, the same whenever it is asked for: a note that wood gives, between 0.9 and 8 kHz, rough with noise. The louder, the longer.
  private func pop(_ tick: Int, _ loud: Float, from: Int, into out: inout [Float], count: Int) -> Bool {
    var state = (UInt64(tick) &+ 1) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(begin)
    func next() -> Float {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return Float(state >> 40) / Float(1 << 24)
    }
    _ = next()
    let start = tick * Self.samples + Int(next() * Float(Self.samples)), hertz = 900 * pow(9, next()), rough = 0.3 + 0.4 * next()
    let fades = (0.0006 + 0.0024 * next()) * (1 + min(loud, 2)) * Float(Air.rate), last = start + Int(8 * fades)
    let first = max(start, from), end = min(last, from + count)
    guard first < end else { return false }
    for i in first..<end {
      let t = Float(i - start), noise = Float(UInt32(truncatingIfNeeded: i &+ begin) &* 0x9E37_79B1 ^ 0x5BD1_E995) / Float(UInt32.max) * 2 - 1
      let wave = (1 - rough) * sin(2 * .pi * hertz / Float(Air.rate) * t) + rough * noise
      out[i - from] += Self.pop * loud * exp(-t / fades) * min(1, t / 3) * wave
    }
    return true
  }

  // MARK: What a listener needs

  override func read(_ body: (any SoundReading) -> Void) { lock.withLock { body(Reader(track: self)) } }
  private struct Reader: SoundReading {
    let track: FireTrack
    var any: Bool { !track.heats.isEmpty }
    func time(at tick: Double) -> Double { tick / 120 }
    func tick(of time: Double, near: Int) -> Int { max(0, Int(time * 120)) }
    func place(_ source: Int, at time: Double, tick: Int) -> SIMD3<Double> { .zero }
    func samples(_ source: Int, from: Int, into out: inout [Float], count: Int) -> Bool { track.play(from: from, into: &out, count: count) }
  }
  private func play(from: Int, into out: inout [Float], count: Int) -> Bool {
    if out.count < count { out = [Float](repeating: 0, count: count) }
    guard !heats.isEmpty else {
      for i in 0..<count { out[i] = 0 }
      return false
    }
    let n = Self.samples, push = Float(Self.push), noise = Self.noise
    var i = 0, any = false
    while i < count {
      let at = from + i
      guard at >= 0 else {
        out[i] = 0
        i += 1
        continue
      }
      // All of a tick has the same neighbours: half a tick on, for what burns in a tick belongs to its middle.
      let shifted = at + n / 2, tick = shifted / n, first = shifted % n, some = min(count - i, n - first)
      let a = change(tick - 1), b = change(tick), c = change(tick + 1)
      let old = flutter(tick - 2), new = flutter(tick - 1)
      any = any || a != 0 || b != 0 || c != 0 || old != 0 || new != 0
      let loops = noise.map { ($0, (at + begin) % $0.count) }
      for k in 0..<some {
        let u = Float(first + k) / Float(n), v = 1 - u
        // The slope of a curve that goes smoothly by the ticks.
        let slope = 0.5 * v * v * a + (0.5 + u * v) * b + 0.5 * u * u * c
        var hiss: Float = 0
        for (loop, start) in loops {
          let j = start + k
          hiss += loop[j < loop.count ? j : j - loop.count]
        }
        out[i + k] = push * (slope + (old + (new - old) * u) * hiss)
      }
      i += some
    }
    for tick in max(0, from / n - Self.rings)..<max(0, from / n - Self.rings, min(pops.count, (from + count) / n + 1)) where pops[tick] > 0 {
      if pop(tick, pops[tick], from: from, into: &out, count: count) { any = true }
    }
    return any
  }
  private func change(_ tick: Int) -> Float { changes.indices.contains(tick) ? changes[tick] : 0 }
  private func flutter(_ tick: Int) -> Float { tick < 0 ? 0 : flutters[min(tick, flutters.count - 1)] }
}
