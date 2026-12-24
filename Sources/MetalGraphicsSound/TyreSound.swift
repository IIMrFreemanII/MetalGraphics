import Foundation
import MetalGraphicsMachines
import simd

/// A tyre on the road: it rolls, squeals and rubs when it slides, and hisses in water.
///
/// How loud it rolls in every octave, and how that grows with the speed, is the table of the European Union for cars (2015/996, table F-1). It squeals like a
/// bowed string: rubber holds better the slower it slides, so blocks of the tread are pulled along, snap back and are caught again, each of them at the note at
/// which it swings. Water in between leaves no such difference, so there it does not squeal.
struct TyreSound {
  /// Columns of the wheel.
  private let load, along, across, forceAlong, forceAcross, use, speed: Int, water: Int?
  private let radius: Double
  private let bands: NoiseBands, rough: SoundNoise
  /// Kept: place and speed of the three swings, how rough the road is just there, and two steps on the way through the rubber.
  private let at: Int
  /// The swings: what each is held by and loses, as the parts of its place and speed that are left after a sample; and what a N does to it.
  private let holds, keeps, gives: SIMD4<Double>

  /// dB for all four tyres at 70 km/h by octave, and for ten times the speed.
  static let rolls = SIMD8<Double>(79.7, 85.7, 84.5, 90.2, 97.3, 93.9, 84.1, 74.3), grows = SIMD8<Double>(30, 41.5, 38.9, 25.7, 32.5, 37.2, 39, 40)
  /// From the power of four tyres over half a space to the pressure of one of them at 1 m, without what the ground gives back, which comes on the way.
  static let one = -8 - 20 * log10(1 + 0.85) - 6.02
  /// N on a tyre of the cars in that table: chosen. A tyre with twice as much is 1.5 dB louder.
  private static let usual = 3200.0
  /// Of the power that sliding takes, how much is heard, and in which octaves. Chosen, as is what water adds.
  private static let rubs = 1e-6 * SIMD8<Double>(0, 0.02, 0.08, 0.2, 0.27, 0.23, 0.14, 0.06), hisses = SIMD8<Double>(0, 0, 0.01, 0.03, 0.08, 0.25, 0.38, 0.25)
  /// The pressure at 1 m of a source with a power of 1 W, squared.
  static let watt = Air.density * Air.speed / (4 * .pi)
  /// kg of tread that swing at each note, the notes, what they lose, and what better holds than slides, in parts of the load, below about a speed in m/s.
  private static let mass = SIMD3<Double>(0.9, 0.8, 0.7), notes = SIMD3<Double>(610, 770, 990), loses = 0.03, slides = 0.75, better = 0.4, slow = 1.2
  /// m² of tread that push the air.
  private static let area = 0.0035

  init(_ memory: SoundMemory, _ ear: inout SoundEar, wheel i: Int, radius: Double, water: Int?) {
    (load, along, across, forceAlong, forceAcross, use, speed) = (
      ear.hears(.wheel(i, .load)), ear.hears(.wheel(i, .slipAlong)), ear.hears(.wheel(i, .slipAcross)), ear.hears(.wheel(i, .forceAlong)), ear.hears(.wheel(i, .forceAcross)),
      ear.hears(.wheel(i, .use)), ear.hears(.wheel(i, .speed)))
    self.water = water.map { ear.hears(.control($0)) }
    self.radius = radius
    bands = NoiseBands(memory, seed: 10 + i)
    rough = SoundNoise(memory, seed: 20 + i)
    at = memory.take(9)
    var holds = SIMD4<Double>.zero, keeps = holds, gives = holds
    let h = 1 / Air.rate
    for k in 0..<3 {
      // No two wheels squeal the same.
      let w = 2 * .pi * Self.notes[k] * (1 + 0.035 * Double((i * 5 + k) % 4 - 1)), c = h * Self.loses * w, s = h * h * w * w / 4, d = 1 + c + s
      (holds[k], keeps[k], gives[k]) = (h * w * w / d, (1 - c - s) / d, h / Self.mass[k] / d)
    }
    (self.holds, self.keeps, self.gives) = (holds, keeps, gives)
  }

  /// The mean square at 1 m of one tyre in every octave, at a speed in m/s and under a load in N.
  static func rolling(_ speed: Double, _ load: Double) -> SIMD8<Double> {
    guard speed > 0.05, load > 0 else { return .zero }
    let lg = log10(speed * 3.6 / 70), more = one + 1.5 * log2(load / usual)
    var out = SIMD8<Double>.zero
    for i in 0..<8 { out[i] = NoiseBands.square(rolls[i] + grows[i] * lg + more) }
    return out
  }

  func add(_ m: UnsafeMutablePointer<Double>, _ span: SoundSpan, into out: UnsafeMutablePointer<Double>) {
    let load = max(0, span.last(self.load)), slip = SIMD2(span.last(along), span.last(across)), slides = simd_length(slip), use = span.last(self.use)
    let rolls = abs(span.last(speed)) * radius
    // All of the tread slides once it has used up its grip, and none of it below two thirds of that.
    let part = min(1, max(0, (use - 0.65) / 0.35)), sliding = part * part * (3 - 2 * part)
    let power = max(0, -simd_dot(slip, SIMD2(span.last(forceAlong), span.last(forceAcross)))) * sliding
    var loud = Self.rolling(rolls, load), rubs = power * Self.watt, dry = 1.0
    if let water {
      let depth = max(0, span.last(water)), covers = 1 - exp(-depth / 0.42)
      dry = 1 - covers
      let fast = max(rolls, slides) / 22.2, wet = covers * pow(max(1, depth), 0.6) * fast * fast * fast * fast * (load / Self.usual).squareRoot()
      loud += Self.hisses * (wet * NoiseBands.square(80))
      // It carries most of the tread, and greases the rest.
      rubs *= 1 - 0.9 * covers
    }
    loud += rubs * Self.rubs
    bands.add(m, span.count, loud: loud, into: out)
    squeal(m, span, load: load * sliding * (0.1 + 0.9 * dry), slides: slides, better: Self.better * dry, into: out)
  }

  /// The tread's blocks are pulled along by the road, and swing.
  private func squeal(_ m: UnsafeMutablePointer<Double>, _ span: SoundSpan, load: Double, slides: Double, better: Double, into out: UnsafeMutablePointer<Double>) {
    let s = m + at
    var x = SIMD4(s[0], s[1], s[2], 0), v = SIMD4(s[3], s[4], s[5], 0), rough = s[6], (a, b) = (s[7], s[8])
    guard load > 1 && slides > 0.02 || simd_length_squared(v) > 1e-8 else {
      for i in 0..<9 where i != 6 { s[i] = 0 }
      return
    }
    let give = gives.sum(), h = 1 / Air.rate, radiates = Air.density * Self.area / (4 * .pi) * Air.rate
    for i in 0..<span.count {
      rough += 0.12 * (self.rough.next(m) - rough)
      let pushed = max(0, load * (1 + 0.9 * rough)) * give, free = v * keeps - x * holds, goes = slides - free.sum()
      // How fast it slides on the road after this, `r`: r + pushed · (slides + better · slow / (slow + r)) = goes. If nothing above zero fits, it is caught.
      let size = abs(goes), c = pushed * Self.slides, p = Self.slow + c - size, q = Self.slow * (c + pushed * better - size), root = p * p / 4 - q
      let r = root > 0 ? max(0, -p / 2 + root.squareRoot()) : 0, takes = (goes < 0 ? -1 : 1) * (size - r) / give
      let next = free + gives * takes, faster = next - v
      x += (v + next) * (h / 2)
      v = next
      // Rubber does not pass on what is quick.
      a += 0.35 * (faster.sum() * radiates - a)
      b += 0.35 * (a - b)
      out[i] += b
    }
    (s[0], s[1], s[2], s[3], s[4], s[5], s[6], s[7], s[8]) = (x.x, x.y, x.z, v.x, v.y, v.z, rough, a, b)
  }
}

/// A brake that rubs: softly, and louder once in every turn, as no disc is quite even.
struct BrakeSound {
  private let torque, speed, place: Int
  private let bands: NoiseBands
  /// Of the power that it takes, what is heard, by octave: chosen.
  private static let rubs = 1.2e-8 * SIMD8<Double>(0, 0, 0.03, 0.12, 0.25, 0.3, 0.2, 0.1)
  init(_ memory: SoundMemory, _ ear: inout SoundEar, wheel i: Int) {
    (torque, speed, place) = (ear.hears(.wheel(i, .brake)), ear.hears(.wheel(i, .speed)), ear.hears(.wheel(i, .place)))
    bands = NoiseBands(memory, seed: 30 + i)
  }
  func add(_ m: UnsafeMutablePointer<Double>, _ span: SoundSpan, into out: UnsafeMutablePointer<Double>) {
    let power = abs(span.last(torque) * span.last(speed)), even = 1 + 0.6 * cos(span.last(place))
    bands.add(m, span.count, loud: power * TyreSound.watt * even * Self.rubs, into: out)
  }
}
