import Foundation
import simd

/// Where somebody listens in a scene, in metres: the middle of the head and the way to its right ear. Without that way it is a single microphone.
public struct SoundListener: Equatable, Sendable {
  public var place: SIMD3<Double>
  public var right: SIMD3<Double>?
  public init(_ place: SIMD3<Double>, right: SIMD3<Double>? = nil) {
    self.place = place
    self.right = right
  }
}

/// A machine or a fire that sounds in a scene.
public struct SoundPlayer {
  public var track: SoundTape
  /// From the space of the machine to the scene, or to where a fire is.
  public var place: simd_double4x4
  /// How high the ground under it lies in the scene, which gives its sound back. Nil: there is none.
  public var ground: Double?
  /// By source, how much of it is heard, 1 for all.
  public var gains: [Float]
  /// By how many ticks it is heard late. While the timeline plays, the last ticks of a fire are not known yet.
  public var late = 0.0
  public init(_ track: SoundTape, place: simd_double4x4 = matrix_identity_double4x4, ground: Double? = nil, gains: [Float]? = nil) {
    self.track = track
    self.place = place
    self.ground = ground
    self.gains = gains ?? track.sources.map { _ in 1 }
  }
}

/// What reaches a listener: every source from where it was when it gave off what arrives now, straight and by way of the ground.
///
/// The machine's time is slowed as on a tape, and the way through the air with it. A moment sounds the same however one gets to it: nothing here is remembered.
public enum SoundScene {
  /// Samples in a second of all sound.
  public static let rate = Air.rate
  /// Metres from the middle of the head to an ear.
  static let head = 0.0875
  /// What the ground gives back.
  static let ground = 0.85
  /// Samples from one place to the next at which the ways are worked out.
  private static let hop = 96
  /// Nobody's ear is closer than this to the end of a pipe.
  private static let near = 0.15

  /// Adds the pressure, in Pa, that one machine makes at a listener, for as many samples as `out` has, evenly from one place on the time line, in ticks, to
  /// another. The listener goes from one place to another meanwhile. `out` has one channel for a microphone, two for ears.
  public static func add(_ player: SoundPlayer, from: Double, to: Double, listener: (SoundListener, SoundListener), into out: inout [[Float]]) {
    let count = out.first?.count ?? 0
    guard count > 0 else { return }
    let steps = (count + hop - 1) / hop
    player.track.read { tape in
      guard tape.any else { return }
      var reads = [Double](repeating: 0, count: steps + 1), louds = reads, times = reads, ticks = [Int](repeating: 0, count: steps + 1), sound = [Float]()
      for k in 0...steps {
        let at = from + (to - from) * Double(min(count, k * hop)) / Double(count) - player.late
        times[k] = tape.time(at: at)
        ticks[k] = tape.tick(of: times[k], near: Int(at))
      }
      for s in player.gains.indices where player.gains[s] > 0 {
        for (channel, side) in (out.count == 2 ? [-1.0, 1] : [0]).enumerated() {
          for mirrored in player.ground == nil ? [false] : [false, true] {
            for k in 0...steps {
              let part = Double(min(count, k * hop)) / Double(count), middle = listener.0.place + (listener.1.place - listener.0.place) * part
              var ear = middle, way = SIMD3<Double>.zero
              if side != 0, let a = listener.0.right, let b = listener.1.right {
                way = simd_normalize(a + (b - a) * part) * side
                ear += way * head
              }
              var left = times[k], tick = ticks[k], far = 1.0, from = SIMD3<Double>.zero
              // It left before it arrives by as long as it takes from where it was then.
              for _ in 0..<3 {
                let p = player.place * SIMD4(tape.place(s, at: left, tick: tick), 1)
                from = SIMD3(p.x, p.y, p.z)
                if mirrored { from.y = 2 * player.ground! - from.y }
                far = max(near, simd_length(ear - from))
                left = times[k] - far / Air.speed
                tick = tape.tick(of: left, near: tick)
              }
              reads[k] = left * Air.rate
              // The head keeps some of it from the ear on its other side.
              let turned = side == 0 ? 1 : 1 + 0.35 * simd_dot(simd_normalize(from - middle + SIMD3(repeating: 1e-9)), way)
              louds[k] = Double(player.gains[s]) * turned * (mirrored ? ground : 1) / far
            }
            let low = Int(reads.min()!.rounded(.down)) - 8, high = Int(reads.max()!.rounded(.down)) + 9
            guard high > 0, high - low < 4_000_000 else { continue }
            guard tape.samples(s, from: low, into: &sound, count: high - low) else { continue }
            sound.withUnsafeBufferPointer { sound in
              out[channel].withUnsafeMutableBufferPointer { out in
                for k in 0..<steps {
                  let first = k * hop, n = min(count, first + hop) - first, x0 = reads[k] - Double(low), dx = (reads[k + 1] - reads[k]) / Double(n)
                  let g0 = Float(louds[k]), dg = Float(louds[k + 1] - louds[k]) / Float(n)
                  for i in 0..<n { out[first + i] += (g0 + dg * Float(i)) * SoundTaps.read(sound.baseAddress!, x0 + dx * Double(i)) }
                }
              }
            }
          }
        }
      }
    }
  }
}

/// Reads between two samples: a windowed sine wave over eight of them.
enum SoundTaps {
  static let parts = 256
  /// Eight weights for each part of the way from a sample to the next, both ends included, and one more.
  nonisolated(unsafe) static let table: UnsafePointer<SIMD8<Float>> = {
    let p = UnsafeMutablePointer<SIMD8<Float>>.allocate(capacity: parts + 2)
    for k in 0...parts {
      let u = Double(k) / Double(parts)
      var w = SIMD8<Double>.zero
      for i in 0..<8 {
        let x = Double(i) - 3 - u, a = .pi * x
        w[i] = (abs(x) < 1e-9 ? 1 : sin(a) / a) * (abs(x) < 4 ? pow(cos(.pi * x / 8), 2) : 0)
      }
      // A steady pressure stays as it is.
      p[k] = SIMD8<Float>(w / w.sum())
    }
    // A place a hair before a whole sample is rounded up to it, and then the entry after the last is read as well.
    p[parts + 1] = p[parts]
    return UnsafePointer(p)
  }()
  @inline(__always) static func read(_ x: UnsafePointer<Float>, _ at: Double) -> Float {
    let whole = Int(at), u = Float(at - Double(whole)) * Float(parts), k = Int(u), t = table
    let w = t[k] + (t[k + 1] - t[k]) * (u - Float(k))
    return (w * UnsafeRawPointer(x + whole - 3).loadUnaligned(as: SIMD8<Float>.self)).sum()
  }
}
