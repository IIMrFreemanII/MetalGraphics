import Foundation
import MetalGraphicsMachines
import simd

/// Something of a machine that sounds at one place.
public struct SoundSource: Equatable, Sendable {
  public let name: String
  public let group: SoundGroup
}

/// A note that a machine has because something in it comes round so often.
public struct SoundNote: Equatable, Sendable {
  public enum Kind: String, Sendable { case turns, firing, teeth }
  public let kind: Kind, name: String, hertz: Double
}

/// The sound of a machine along a time line, by its own clock: 48,000 samples for every second that its time goes on, of what each of its sources
/// gives off, in Pa at 1 m. In slow motion a tick has few of them, so they are heard slower, and deeper.
///
/// It follows a `MachineRun` from its first tick on. The same tick always has the same samples, however one gets there. What is long ago is given
/// up when it gets too much, and made once more when it is asked for.
public final class SoundTrack: SoundTape, @unchecked Sendable {
  public let run: MachineRun
  /// Where each source is on the machine at rest, in the space of `MachineVoice`. The end of an exhaust has two places, with its silencer and without. What only lies in the
  /// machine's way has none.
  public override var rests: [[SIMD3<Double>]] { voice.rests }
  /// Bytes of samples that are kept.
  private let room: Int
  private let lock = NSLock()

  /// So many ticks belong together: they are kept, given up and made once more as one.
  private static let ticks = 30
  private struct Segment {
    /// What the voice remembered before its first tick.
    let state: MachineSounds.State
    /// Its samples, source by source, or nil while they are given up. A source that was silent all along has none. `first` is the number of the first,
    /// `count` how many there are.
    var samples: [[Float16]]?
    let first: Int
    var count = 0
    /// What is silent takes no room.
    mutating func pack() {
      guard samples != nil else { return }
      for s in samples!.indices where samples![s].allSatisfy({ $0 == 0 }) { samples![s] = [] }
    }
    var used = 0
  }
  private var segments = [Segment](), voice, spare: MachineSounds
  /// By tick, the machine's own seconds when it begins, and where every source is then.
  private var begins = [0.0], places = [SIMD3<Double>](), frames = [SIMD3<Double>]()
  /// What the voice remembered before the last ticks: whoever steers changes only those.
  private var recent = [(tick: Int, state: MachineSounds.State)]()
  private var turns = 0, kept = 0

  /// Nil when the machine makes no sound.
  public convenience init?(_ run: MachineRun, room: Int = 100_000_000) { self.init(run, room: room, tone: nil) }
  init?(_ run: MachineRun, room: Int = 100_000_000, tone: Double?) {
    self.run = run
    self.room = room
    voice = MachineSounds(run.model, tone: tone)
    spare = MachineSounds(run.model, tone: tone)
    super.init(voice.sources)
    guard !sources.isEmpty else { return nil }
    run.listen(for: voice.signs)
  }

  /// How many ticks have their sound.
  public override var known: Int { lock.withLock { begins.count - 1 } }

  /// Goes on until the sound of this tick is there, as far as the machine knows what it did. With `until`, a time of the system's clock in ns, only so long.
  @discardableResult public func work(to tick: Int, until limit: UInt64? = nil) -> Bool {
    lock.withLock {
      catchUp()
      while begins.count - 1 <= tick {
        guard let told = run.told(from: begins.count - 1) else { return false }
        add(told)
        if let limit, DispatchTime.now().uptimeNanoseconds > limit { return begins.count - 1 > tick }
      }
      return true
    }
  }
  public override func reach(_ tick: Int, patience: Double? = nil, until limit: UInt64? = nil) {
    guard patience == nil, limit == nil else {
      if run.known <= tick { _ = run.reading(at: tick + 1, patience: patience) }
      work(to: tick, until: limit)
      return
    }
    // What a machine told a while ago would have to be gone through once more.
    let first = known
    guard first <= tick else { return }
    for t in first...tick {
      _ = run.reading(at: t + 1)
      work(to: t)
    }
  }
  /// Gives up what the machine meanwhile did in another way.
  private func catchUp() {
    guard let first = run.changed(since: &turns), first < begins.count - 1 else { return }
    let k = first / Self.ticks
    for s in segments[(k + 1)...] { kept -= Self.size(s.samples) }
    segments.removeSubrange((k + 1)...)
    recent.removeAll { $0.tick > first }
    if let (tick, state) = recent.last, tick > k * Self.ticks, segments[k].samples != nil {
      let count = state.clock - segments[k].first
      kept -= Self.size(segments[k].samples)
      for s in sources.indices {
        if segments[k].samples![s].isEmpty { segments[k].samples![s] = [Float16](repeating: 0, count: count) } else { segments[k].samples![s].removeLast(segments[k].count - count) }
      }
      segments[k].count = count
      kept += Self.size(segments[k].samples)
      voice.load(state)
      begins.removeSubrange((tick + 1)...)
      places.removeSubrange((tick * sources.count)...)
      if !frames.isEmpty { frames.removeSubrange(tick...) }
      return
    }
    kept -= Self.size(segments[k].samples)
    voice.load(segments[k].state)
    segments.removeLast()
    begins.removeSubrange((k * Self.ticks + 1)...)
    places.removeSubrange((k * Self.ticks * sources.count)...)
    if !frames.isEmpty { frames.removeSubrange((k * Self.ticks)...) }
    recent.removeAll()
  }
  private static func size(_ samples: [[Float16]]?) -> Int { (samples ?? []).reduce(0) { $0 + $1.count * 2 } }

  private func add(_ told: MachineTold) {
    let tick = begins.count - 1, state = voice.state
    if tick % Self.ticks == 0 {
      if let last = segments.indices.last {
        kept -= Self.size(segments[last].samples)
        segments[last].pack()
        kept += Self.size(segments[last].samples)
      }
      segments.append(Segment(state: state, samples: sources.map { _ in [] }, first: voice.clock))
      forget()
    }
    recent.append((tick, state))
    if recent.count > 12 { recent.removeFirst() }
    if let frame = told.frame { frames.append(frame.position) }
    voice.play(told, from: begins[tick]) { count, sample in
      for s in sources.indices { segments[segments.count - 1].samples![s].append(contentsOf: UnsafeBufferPointer(start: sample + s * MachineSounds.most, count: count)) }
      segments[segments.count - 1].count += count
      kept += count * 2 * sources.count
    }
    for s in sources.indices { places.append(voice.place(s, told)) }
    begins.append(begins[tick] + told.seconds)
  }
  /// Gives up what was not used for the longest time.
  private func forget() {
    while kept > room, let old = segments.indices.dropLast(4).filter({ segments[$0].samples != nil }).min(by: { segments[$0].used < segments[$1].used }) {
      kept -= Self.size(segments[old].samples)
      segments[old].samples = nil
    }
  }
  /// Makes the samples of a segment once more.
  private func recall(_ k: Int) {
    spare.load(segments[k].state)
    var samples = sources.map { _ in [Float16]() }
    for tick in (k * Self.ticks)..<min((k + 1) * Self.ticks, begins.count - 1) {
      guard let told = run.told(from: tick) else { break }
      spare.play(told, from: begins[tick]) { count, sample in
        for s in sources.indices { samples[s].append(contentsOf: UnsafeBufferPointer(start: sample + s * MachineSounds.most, count: count)) }
      }
    }
    var made = segments[k]
    made.samples = samples
    made.pack()
    kept += Self.size(made.samples)
    // Others go for it, not these.
    forget()
    segments[k].samples = made.samples
  }

  /// How far a vehicle has gone from where it began at a place on the time line, in ticks, in the space of its machine. Zero for what stands.
  public override func journey(at tick: Double) -> SIMD3<Double> {
    lock.withLock {
      guard frames.count > 1 else { return .zero }
      let i = max(0, min(frames.count - 2, Int(tick)))
      return frames[i] + (frames[i + 1] - frames[i]) * min(1, max(0, tick - Double(i)))
    }
  }

  /// The notes that its speeds give it at a tick, as they are heard: slow motion makes them deeper. The turns of its crank and the strokes that fire, and in each of its
  /// housings the teeth that do the most. Empty where the machine is not known yet, and for what stands.
  public override func notes(at tick: Int) -> [SoundNote] {
    guard tick >= 0, tick < known else { return [] }
    let pace = lock.withLock { (begins[tick + 1] - begins[tick]) * MachineRun.rate }, now = run.reading(at: tick).reading, model = run.model
    var out = [SoundNote]()
    func add(_ kind: SoundNote.Kind, _ name: String, _ hertz: Double) { if hertz * pace > 1 { out.append(.init(kind: kind, name: name, hertz: hertz * pace)) } }
    let cranks = model.couplings.compactMap { if case .rod(_, let crank, _, _) = $0 { crank } else { nil } }
    if let crank = cranks.first {
      let turns = abs(now.speeds[crank]) / (2 * .pi)
      add(.turns, "Turns", turns)
      // Four strokes: every cylinder fires at every other turn.
      add(.firing, "Firing", turns * Double(cranks.count) / 2)
    }
    for c in model.voice.cases {
      var most = 1.0, hertz = 0.0
      for i in c.works {
        guard case .gears(let g) = model.couplings[i] else { continue }
        let watts = abs(now.forces[i] * g.radii.x * now.speeds[g.first])
        if watts > most { (most, hertz) = (watts, abs(now.speeds[g.first] * g.radii.x / g.pitch)) }
      }
      add(.teeth, "\(c.name) teeth", hertz)
    }
    return out
  }

  // MARK: What a listener needs

  func reading<T>(_ body: (Reader) -> T) -> T { lock.withLock { body(Reader(track: self)) } }
  override func read(_ body: (any SoundReading) -> Void) { reading(body) }
  struct Reader: SoundReading {
    fileprivate let track: SoundTrack
    var any: Bool { track.begins.count > 1 }
    func time(at tick: Double) -> Double {
      let b = track.begins, last = b.count - 1, i = max(0, min(last - 1, Int(tick)))
      guard last > 0 else { return 0 }
      return b[i] + (b[i + 1] - b[i]) * (tick - Double(i))
    }
    func tick(of time: Double, near: Int) -> Int {
      let b = track.begins
      var i = max(0, min(b.count - 2, near))
      while i > 0, b[i] > time { i -= 1 }
      while i < b.count - 2, b[i + 1] <= time { i += 1 }
      return max(0, i)
    }
    /// Smoothly from tick to tick.
    func place(_ source: Int, at time: Double, tick i: Int) -> SIMD3<Double> {
      let n = track.sources.count, last = track.places.count / n - 1
      func p(_ k: Int) -> SIMD3<Double> { track.places[max(0, min(last, k)) * n + source] }
      let b = track.begins, long = b[min(i + 1, b.count - 1)] - b[i]
      guard long > 0 else { return p(i) }
      let u = min(1, max(0, (time - b[i]) / long)), v = 1 - u, a = p(i), c = p(i + 1)
      let first = (c - p(i - 1)) / 2, second = (p(i + 2) - a) / 2
      return v * v * (1 + 2 * u) * a + u * u * (1 + 2 * v) * c + u * v * (v * first - u * second)
    }
    @discardableResult func samples(_ source: Int, from: Int, into out: inout [Float], count: Int) -> Bool {
      if out.count < count { out = [Float](repeating: 0, count: count) }
      var at = from, end = from + count
      for i in 0..<count { out[i] = 0 }
      let last = track.voice.clock
      at = max(0, at)
      end = min(end, last)
      guard at < end else { return false }
      var any = false
      var low = 0, high = track.segments.count
      while high - low > 1 {
        let mid = (low + high) / 2
        if track.segments[mid].first <= at { low = mid } else { high = mid }
      }
      while at < end, low < track.segments.count {
        if track.segments[low].samples == nil { track.recall(low) }
        track.segments[low].used = track.begins.count
        let first = track.segments[low].first, mine = track.segments[low].samples![source]
        while at < end, at - first < mine.count {
          let x = mine[at - first]
          any = any || x != 0
          out[at - from] = Float(x)
          at += 1
        }
        low += 1
        if low < track.segments.count { at = max(at, track.segments[low].first) }
      }
      return any
    }
  }
}
