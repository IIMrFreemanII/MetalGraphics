import simd

/// Something that sounds along a time line, and keeps what it sounded like: the `SoundTrack` of a machine, the `FireTrack` of a fire.
///
/// The same tick always has the same samples, however one gets there.
public class SoundTape: @unchecked Sendable {
  /// What sounds at places of its own, in Pa at 1 m each.
  public let sources: [SoundSource]
  /// How many ticks have their sound.
  public var known: Int { 0 }
  /// Whether it can be heard before its ticks are known: it goes on as it was last, until they are.
  public var goesOn: Bool { false }
  /// Where each source is at rest, in the space of the player's place. A source may have several places, or none.
  public var rests: [[SIMD3<Double>]] { sources.map { _ in [.zero] } }

  init(_ sources: [SoundSource]) { self.sources = sources }

  /// Lets whatever it is the sound of go on until the sound of a tick is there, if that is in its hands: in step from the last tick that is known, or, with
  /// `patience` in seconds and `limit`, a time of the system's clock in ns, only as far as that allows.
  public func reach(_ tick: Int, patience: Double? = nil, until limit: UInt64? = nil) {}
  /// How far it has gone from where it began at a place on the time line, in ticks. Zero for what stands.
  public func journey(at tick: Double) -> SIMD3<Double> { .zero }
  /// The notes that it has at a tick, as they are heard.
  public func notes(at tick: Int) -> [SoundNote] { [] }

  /// Runs with nothing else changing it.
  func read(_ body: (any SoundReading) -> Void) {}
}

/// What a listener needs of a tape.
protocol SoundReading {
  /// Whether anything is known of it.
  var any: Bool { get }
  /// Its own time at a place on the time line, in ticks.
  func time(at tick: Double) -> Double
  /// The tick in which a time of its own lies, `near` one that is known.
  func tick(of time: Double, near: Int) -> Int
  /// Where a source is at a time of its own.
  func place(_ source: Int, at time: Double, tick: Int) -> SIMD3<Double>
  /// The samples of a source from a number on, silence where there are none. Says whether any of them is heard.
  func samples(_ source: Int, from: Int, into out: inout [Float], count: Int) -> Bool
}
