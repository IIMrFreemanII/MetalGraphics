import Foundation
import simd

/// What a listener hears of a scene while time goes on, piece by piece, for loudspeakers that must never wait. It keeps up with a clock that is not quite as fast,
/// and wherever the sound goes on in another way, after a jump, a turn of the steering wheel or a cut to another camera, the old blends into the new.
public struct SoundStream {
  /// Samples in a piece.
  public static let piece = 256
  /// Ticks in a second, and in a piece.
  static let rate = 120.0, step = Double(piece) / Air.rate * rate
  /// How far it may be from the clock before it jumps there, in ticks, and how much faster or slower it runs to get there.
  private static let apart = 5.0, hurry = 0.003

  /// Where it is on the time line, in ticks. Nil: it is silent.
  public private(set) var at: Double?
  /// What the sound before would have gone on with.
  private var rest = [[Float]](repeating: [Float](repeating: 0, count: piece), count: 2)
  /// The middle of the head as it is now, and how fast it goes, in metres a piece. The camera that it follows moves picture by picture.
  private var head: (place: SIMD3<Double>, way: SIMD3<Double>, right: SIMD3<Double>)?
  private var sound = [[Float]](repeating: [Float](repeating: 0, count: 2 * piece), count: 2)
  /// How many machines were missing in the last piece, as they are not worked out so far yet.
  public private(set) var missing = 0

  public init() {}

  /// The last tick that has to be known for the next piece, when that shall lie at `wanted`.
  public func needs(_ wanted: Double) -> Int { Int((begin(wanted) + 2.1 * Self.step).rounded(.down)) + 1 }
  private func begin(_ wanted: Double) -> Double { at.map { abs(wanted - $0) > Self.apart ? wanted : $0 } ?? wanted }

  /// The next piece in Pa, for two ears. `wanted` is where the clock is on the time line, in ticks, nil while it stands. `drift` is how far the listener is taken along
  /// at a tick, on top of where it stands.
  public mutating func next(
    _ wanted: Double?, _ players: [SoundPlayer], listener: SoundListener, drift: ((Double) -> SIMD3<Double>)? = nil
  ) -> [[Float]] {
    let n = Self.piece
    for c in 0..<2 { for i in 0..<(2 * n) { sound[c][i] = 0 } }
    missing = 0
    if let wanted {
      let from = begin(wanted)
      if from != at { head = nil }
      let step = Self.step * (1 + min(Self.hurry, max(-Self.hurry, (wanted - from) * 0.01))), to = from + 2 * step
      let (a, b) = move(listener)
      // A microphone has no sides.
      let sided = listener.right != nil
      let first = SoundListener(a.0 + (drift?(from) ?? .zero), right: sided ? a.1 : nil), last = SoundListener(b.0 + (drift?(to) ?? .zero), right: sided ? b.1 : nil)
      for p in players {
        guard p.track.known > max(0, Int(to)) else {
          missing += 1
          continue
        }
        SoundScene.add(p, from: from, to: to, listener: (first, last), into: &sound)
      }
      at = from + step
    } else {
      at = nil
      head = nil
    }
    var out = rest
    for c in 0..<2 {
      for i in 0..<n {
        let w = Float(i) / Float(n), smooth = w * w * (3 - 2 * w)
        out[c][i] += (sound[c][i] - out[c][i]) * smooth
        rest[c][i] = sound[c][n + i]
      }
    }
    return out
  }
  /// Whether anything of it is still to be heard after it became silent.
  public var rings: Bool { rest.contains { $0.contains { $0 != 0 } } }

  /// Where the head is at the start of this piece and would be at the end of the next.
  private mutating func move(_ to: SoundListener) -> ((SIMD3<Double>, SIMD3<Double>), (SIMD3<Double>, SIMD3<Double>)) {
    let right = to.right ?? [1, 0, 0]
    guard let h = head, simd_distance(h.place, to.place) < 3 else {
      head = (to.place, .zero, right)
      return ((to.place, right), (to.place, right))
    }
    // As on a damped spring: it is there after about 50 ms and never changes its speed at once.
    let k = Double(Self.piece) / Air.rate / 0.025
    var way = h.way
    way = (way + (to.place - h.place) * k * k) / (1 + 2 * k + k * k)
    let turned = simd_length(h.right + (right - h.right) * 0.1) > 1e-3 ? simd_normalize(h.right + (right - h.right) * 0.1) : right
    head = (h.place + way, way, turned)
    return ((h.place, h.right), (h.place + 2 * way, simd_normalize(turned * 2 - h.right)))
  }
}
