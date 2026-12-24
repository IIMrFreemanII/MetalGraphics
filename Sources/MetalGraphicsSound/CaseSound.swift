import Foundation
import simd

/// A housing of cast metal that rings when something pushes it: the block of an engine, the case of a gearbox. Sixteen notes, each with a place in it where it is pushed
/// easily and one where it is not. Below its lowest note it hardly sounds at all, as it is stiff.
///
/// The notes and how long they ring are chosen; bolts and oil make that short. How loud: as blocks of car engines are, which let through
/// some 110 dB less than there is in a cylinder at 500 Hz, 100 dB less at 1 kHz and 88 dB less from 2 to 4 kHz.
struct CaseSound {
  typealias Notes = SIMD16<Float>
  /// Kept: the last two pushes and the last two swings of every note.
  private let at: Int
  private let k, a1, a2, loud: Notes

  /// `size` is how large it is against the block of a car's engine: a smaller one rings higher. `gain`: Pa at 1 m for a push of 1 N where it sounds best, from
  /// 1.8 to 5 kHz. At 1 kHz it is a quarter of that, at 500 Hz a thirtieth.
  init(_ memory: SoundMemory, size: Double, gain: Double, damping: Double = 0.045, seed: Int = 0) {
    at = memory.takeWide(4 * 8)
    var k = Notes.zero, a1 = k, a2 = k, loud = k
    for i in 0..<16 {
      // From 800 to 5,600 Hz, never two in step.
      let spread = Double(((i + seed) * 7) % 16) / 16 - 0.5, own = 800 * pow(7, (Double(i) + 0.55 * spread) / 15), hertz = min(0.42 * Air.rate, own / size)
      let w = tan(.pi * hertz / Air.rate), z = damping * (1 + 0.5 * Double((i * 5 + seed) % 7) / 7), d = 1 + 2 * z * w + w * w
      k[i] = Float(1 / d)
      a1[i] = Float(2 * (w * w - 1) / d)
      a2[i] = Float((1 - 2 * z * w + w * w) / d)
      // Low ones send out little, and little gets to the high ones.
      loud[i] = Float(gain * 0.12 * (i % 2 == 0 ? 1 : -1) * pow(own / 2000, 2.5) / (1 + pow(own / 3000, 4.5)))
    }
    (self.k, self.a1, self.a2, self.loud) = (k, a1, a2, loud)
  }

  /// Sixteen notes in Hz and how loud each is, in Pa at 1 m for a N that pushes it, by their numbers and by their notes. Each gets louder where a push comes in time with it.
  init(_ memory: SoundMemory, damping: Double, seed: Int, hertz: (Double) -> Double, loud: (Double) -> Double) {
    at = memory.takeWide(4 * 8)
    var k = Notes.zero, a1 = k, a2 = k, louds = k
    for i in 0..<16 {
      let spread = Double(((i + seed) * 7) % 16) / 16 - 0.5, note = min(0.42 * Air.rate, hertz(max(0, Double(i) + 0.55 * spread)))
      let w = tan(.pi * note / Air.rate), z = damping * (1 + 0.5 * Double((i * 5 + seed) % 7) / 7), d = 1 + 2 * z * w + w * w
      k[i] = Float(1 / d)
      a1[i] = Float(2 * (w * w - 1) / d)
      a2[i] = Float((1 - 2 * z * w + w * w) / d)
      louds[i] = Float(loud(note) * (i % 2 == 0 ? 1 : -1))
    }
    (self.k, self.a1, self.a2, self.loud) = (k, a1, a2, louds)
  }
  /// Whether nothing of it swings any more. Then it is still.
  func still(_ m: UnsafeMutablePointer<Double>) -> Bool {
    let s = UnsafeMutableRawPointer(m + at).assumingMemoryBound(to: Notes.self)
    return simd_reduce_max(simd_abs(s[2])) < 1e-2 && simd_reduce_max(simd_abs(s[3])) < 1e-2
  }

  /// How well a push at some place moves each note. `along` goes from 0 to 1 through the housing.
  static func reach(_ along: Double, seed: Int = 0) -> Notes {
    var r = Notes.zero
    for i in 0..<16 { r[i] = Float(cos(.pi * along * Double(1 + (i + seed) % 5) + Double(i + seed) * 1.7)) }
    return r
  }

  /// The pressure at 1 m for a push of so many N on every note.
  @inline(__always) func ring(_ m: UnsafeMutablePointer<Double>, _ push: Notes) -> Double {
    let s = UnsafeMutableRawPointer(m + at).assumingMemoryBound(to: Notes.self)
    let y = k * (push - 2 * s[0] + s[1]) - a1 * s[2] - a2 * s[3]
    (s[1], s[0], s[3], s[2]) = (s[0], push, s[2], y)
    return Double((y * loud).sum())
  }
}
