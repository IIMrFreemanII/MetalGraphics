import Foundation
import MetalGraphicsMachines
import simd

/// The air around a vehicle. What its eddies give off grows with the sixth power of the speed (Curle). Tubes across it add a note: eddies leave them by turns on
/// both sides, 0.2 times for every width of the tube that the air goes.
struct WindSound {
  private let speeds: (Int, Int, Int)
  private let bands: NoiseBands, noise: SoundNoise
  /// Kept: two steps of the tubes' note.
  private let at: Int
  private let drag: Double, tubes: MachineVoice.Tubes?
  /// dB at 1 m for a square metre of drag at 100 km/h; how many metres the largest eddies are wide; and how strongly tubes behind each other swing the air. Chosen.
  private static let level = 74.0, wide = 0.35, swings = 0.1
  init(_ memory: SoundMemory, _ ear: inout SoundEar, drag: Double, tubes: MachineVoice.Tubes?) {
    speeds = (ear.hears(.frame(0)), ear.hears(.frame(1)), ear.hears(.frame(2)))
    bands = NoiseBands(memory, seed: 40)
    noise = SoundNoise(memory, seed: 41)
    at = memory.take(2)
    self.drag = drag
    self.tubes = tubes
  }
  func add(_ m: UnsafeMutablePointer<Double>, _ span: SoundSpan, into out: UnsafeMutablePointer<Double>) {
    let fast = simd_length(SIMD3(span.last(speeds.0), span.last(speeds.1), span.last(speeds.2))), s = m + at
    guard fast > 0.5 else {
      bands.add(m, span.count, loud: .zero, into: out)
      return
    }
    var shape = SIMD8<Double>.zero
    for i in 0..<8 {
      let x = NoiseBands.middles[i] * Self.wide / fast
      shape[i] = x / (1 + pow(x, 2.6))
    }
    let six = pow(fast / 27.78, 6)
    bands.add(m, span.count, loud: shape * (NoiseBands.square(Self.level) * drag * six / shape.sum()), into: out)
    guard let t = tubes else { return }
    // Phillips: ρ U³ St κ √(L · l) / (4 c), eddies being alike over five widths of the tube.
    let hertz = min(8000, 0.2 * fast / t.width), size = Air.density * fast * fast * fast * 0.2 * Self.swings * (t.length * 5 * t.width).squareRoot() / (4 * Air.speed)
    let r = exp(-.pi * 0.12 * hertz / Air.rate), one = 2 * r * cos(2 * .pi * hertz / Air.rate), two = -r * r
    // What noise of that size comes out with, for a mean square of 1.
    let gain = size * (3 * (1 + two) * ((1 - two) * (1 - two) - one * one) / (1 - two)).squareRoot()
    var (a, b) = (s[0], s[1])
    for i in 0..<span.count {
      let y = noise.next(m) + one * a + two * b
      (b, a) = (a, y)
      out[i] += gain * y
    }
    (s[0], s[1]) = (a, b)
  }
}

/// A vehicle's frame: it thumps with every sudden change of what its wheels carry, and with what it hits; and grates over the ground.
struct FrameSound {
  private let loads: [Int], bump, scrape: Int
  private let ring: CaseSound, bands: NoiseBands
  private let reach: [CaseSound.Notes], hit: CaseSound.Notes
  /// N at which what it hits, or itself, gives way.
  private static let gives = 20_000.0
  /// Kept: what each wheel carries for a while.
  private let at: Int
  /// Pa at 1 m for a N, and the part of the power of grating that is heard: chosen.
  private static let gain = 1.2e-4, grates = 2e-6 * SIMD8<Double>(0, 0, 0.03, 0.09, 0.2, 0.28, 0.25, 0.15)
  init(_ memory: SoundMemory, _ ear: inout SoundEar, wheels: Int) {
    loads = (0..<wheels).map { ear.hears(.wheel($0, .load)) }
    (bump, scrape) = (ear.hears(.bump), ear.hears(.scrape))
    // Tubes and sheets from 45 to 900 Hz.
    ring = CaseSound(memory, damping: 0.07, seed: 3, hertz: { 45 * pow(20, $0 / 15) }, loud: { Self.gain * pow($0 / 150, 0.5) / (1 + pow($0 / 350, 2)) })
    reach = (0..<wheels).map { CaseSound.reach((Double($0) + 0.5) / Double(wheels), seed: 3) }
    hit = CaseSound.reach(0.4, seed: 8)
    bands = NoiseBands(memory, seed: 50)
    at = memory.take(wheels + 1)
  }
  func add(_ m: UnsafeMutablePointer<Double>, _ span: SoundSpan, into out: UnsafeMutablePointer<Double>) {
    let s = m + at
    bands.add(m, span.count, loud: max(0, span.last(scrape)) * TyreSound.watt * Self.grates, into: out)
    // At the start they carry what they carry.
    if s[loads.count] == 0 {
      for (w, c) in loads.enumerated() { s[w] = span.value(c, 0) }
      s[loads.count] = 1
    }
    for i in 0..<span.count {
      let hits = max(0, span.value(bump, i))
      var push = hit * Float(hits / (1 + hits / Self.gives))
      for w in 0..<loads.count {
        let load = span.value(loads[w], i)
        // What changes slower than 15 times a second is not heard.
        s[w] += 2e-3 * (load - s[w])
        push += reach[w] * Float(load - s[w])
      }
      out[i] += ring.ring(m, push)
    }
  }
}

/// Something that lies about and rings when it is hit, higher the smaller and the lighter for its size it is. What it is made of nobody says: it sounds like wood.
struct ThingSound {
  private let force: Int, ring: CaseSound, reach: CaseSound.Notes
  /// N at which it gives way instead of being pushed harder: some hundred times its weight.
  private let most: Double
  init(_ memory: SoundMemory, _ ear: inout SoundEar, thing i: Int, size: Double, mass: Double) {
    force = ear.hears(.knock(i))
    most = 1000 * mass
    // A board of its weight over all its sides is as thick as that makes it, and swings the slower the longer and the thinner it is.
    let thick = min(0.3 * size, max(0.004, mass / (600 * 5 * size * size))), low = min(1500, max(60, 0.9 * 3800 * thick / (size * size)))
    let gain = Air.density * size * size / (4 * .pi * mass)
    ring = CaseSound(memory, damping: 0.03, seed: 60 + i, hertz: { low * (1 + 0.62 * $0 + 0.02 * $0 * $0) }, loud: { gain * 0.1 / (1 + pow($0 / 2500, 2)) })
    reach = CaseSound.reach(0.3, seed: 60 + i)
  }
  func add(_ m: UnsafeMutablePointer<Double>, _ span: SoundSpan, into out: UnsafeMutablePointer<Double>) {
    if span.quiet(force), ring.still(m) { return }
    for i in 0..<span.count {
      let push = max(0, span.value(force, i))
      out[i] += ring.ring(m, reach * Float(push / (1 + push / most)))
    }
  }
}
extension MachineLoose {
  /// How long, wide and high it is, as a cube of the same extent would be.
  var size: Double {
    switch shape {
    case .ball(_, let radius): return 2 * radius
    case .hull(let points):
      guard var low = points.first else { return 0.1 }
      var high = low
      for p in points { (low, high) = (simd_min(low, p), simd_max(high, p)) }
      let d = simd_max(high - low, SIMD3(repeating: 0.01))
      return cbrt(d.x * d.y * d.z)
    }
  }
}
