import Foundation
import MetalGraphicsMachines
import simd

/// Whoever makes sound of what a machine tells says here what it has to be told, and gets the numbers of the columns.
struct SoundEar {
  private(set) var signs = [MachineSign]()
  mutating func hears(_ sign: MachineSign) -> Int {
    if let i = signs.firstIndex(of: sign) { return i }
    signs.append(sign)
    return signs.count - 1
  }
}

/// All sounds of one machine, tick by tick, from what it tells.
final class MachineSounds {
  /// The most samples between two rows.
  static let most = 1024
  let sources: [SoundSource], signs: [MachineSign]
  private let memory = SoundMemory()
  private var engine: (sound: EngineSound, voice: MachineVoice.Engine, exhaust: Int, intake: Int, block: Int)?
  private let silencer: Int?
  /// What works in the block, and every other housing.
  private var works: GearSound?
  private var cases = [(sound: CaseSound, works: GearSound, place: SIMD3<Double>, source: Int)]()
  /// A vehicle's wheels, each with its tyre and its brake, the wind, its frame and what lies about.
  private var wheels = [(tyre: TyreSound, brake: BrakeSound?, sources: (Int, Int))]()
  private var wind: (sound: WindSound, source: Int)?, frame: (sound: FrameSound, source: Int)?
  private var things = [(sound: ThingSound, source: Int)]()
  /// Where each source is on the machine. What lies about is where it is told to be.
  private var spots = [SIMD3<Double>]()
  /// The same for whoever wants to know what sounds near a part, by source: an exhaust ends in two places, with and without its silencer. None for what lies about.
  let rests: [[SIMD3<Double>]]
  /// Pa at 1 m for a N on a housing of gears: chosen, less than an engine's block, as it is small and hangs in rubber.
  private static let rings = 1.5e-3
  /// Which signs are means over the time since the row before.
  private let means: [Bool]

  /// The rows that still count: four, each with its time and values, the last of which the next sample lies before; and one that is still too short.
  private var rows = [Double](), times = SIMD4<Double>(repeating: -1), had = 0
  private var short = [Double](), since = 0.0
  /// The number of the next sample.
  private(set) var clock = 0

  struct State {
    fileprivate let memory: [Double], engine: EngineSound?, rows: [Double], times: SIMD4<Double>, had: Int, short: [Double], since: Double
    let clock: Int
  }
  var state: State { State(memory: memory.snapshot, engine: engine?.sound, rows: rows, times: times, had: had, short: short, since: since, clock: clock) }
  func load(_ s: State) {
    memory.snapshot = s.memory
    if let e = s.engine { engine?.sound = e }
    (rows, times, had, short, since, clock) = (s.rows, s.times, s.had, s.short, s.since, s.clock)
  }

  /// Instead of all its sounds a steady note, from the middle of the machine, to try out what listens.
  private let tone: Double?

  init(_ model: MachineModel, tone: Double? = nil) {
    self.tone = tone
    var ear = SoundEar(), sources = [SoundSource]()
    func source(_ name: String, _ group: SoundGroup) -> Int {
      sources.append(SoundSource(name: name, group: group))
      return sources.count - 1
    }
    let cylinders = model.couplings.compactMap { if case .cylinder(let c) = $0 { c } else { nil } }
    var silencer: Int?
    if tone != nil { _ = (source("Tone", .engine), ear.hears(.pressure(-1))) }
    if tone == nil, let v = model.voice.engine, !cylinders.isEmpty {
      silencer = v.silencer.map { ear.hears(.control($0)) }
      let columns = cylinders.enumerated().map { i, c in
        let seats = model.couplings.indices.filter { if case .stop(let body, _, _, _, _) = model.couplings[$0] { body == c.intake || body == c.exhaust } else { false } }
        return EngineSound.Cylinder(
          pressure: ear.hears(.pressure(i)), heat: ear.hears(.heat(i)), volume: ear.hears(.volume(i)), exhaust: ear.hears(.exhaustOpening(i)), intake: ear.hears(.intakeOpening(i)),
          knocks: seats.map { ear.hears(.force($0)) }, area: .pi * c.bore * c.bore / 4)
      }
      engine = (
        EngineSound(memory, columns, throttle: ear.hears(.throttleOpening(0)), silencer: silencer, burns: ear.hears(.afterBurn), v),
        v, source("Exhaust", .exhaust), source("Intake", .intake), source("Engine", .engine))
      works = GearSound(memory, &ear, model, works: v.works, seed: 1)
    }
    if tone == nil {
      for (i, c) in model.voice.cases.enumerated() {
        cases.append((CaseSound(memory, size: c.size, gain: Self.rings, seed: i + 5), GearSound(memory, &ear, model, works: c.works, seed: i + 5), c.place, source(c.name, .gears)))
      }
    }
    var spots = [SIMD3<Double>](repeating: .zero, count: sources.count)
    for c in cases { spots[c.source] = c.place }
    if let e = engine { (spots[e.exhaust], spots[e.intake], spots[e.block]) = (e.voice.mouth, e.voice.inlet, e.voice.block) }
    if tone == nil, let c = model.chassis {
      func add(_ name: String, _ group: SoundGroup, _ place: SIMD3<Double>) -> Int {
        spots.append(place)
        return source(name, group)
      }
      let up = -simd_normalize(model.gravity), water = c.water?.control
      for (i, k) in c.corners.enumerated() {
        let body = model.bodies[k.wheel], hub = body.place + body.turn.act(body.center), name = body.name.hasSuffix(" wheel") ? String(body.name.dropLast(6)) : body.name
        let title = name.prefix(1).uppercased() + name.dropFirst()
        let tyre = TyreSound(memory, &ear, wheel: i, radius: k.tyre.radius, water: water), brake = k.brakes.isEmpty ? nil : BrakeSound(memory, &ear, wheel: i)
        // Most of it comes from where the tread meets the road.
        wheels.append((tyre, brake, (add("\(title) tyre", .tyres, hub - up * (k.tyre.radius - 0.05)), brake == nil ? -1 : add("\(title) brake", .brakes, hub))))
      }
      if c.drag > 0 { wind = (WindSound(memory, &ear, drag: c.drag, tubes: model.voice.tubes), add("Wind", .wind, c.air?.place ?? c.center)) }
      frame = (FrameSound(memory, &ear, wheels: c.corners.count), add("Frame", .road, c.center))
      for (i, l) in (model.world?.loose ?? []).enumerated() {
        things.append((ThingSound(memory, &ear, thing: i, size: l.size, mass: l.mass), add(l.name, .road, .zero)))
      }
    }
    self.spots = spots
    let ends = engine.flatMap { e in e.voice.silencer.map { _ in (e.exhaust, e.voice.end) } }, first = things.first?.source ?? sources.count
    rests = spots.indices.map { s in s >= first ? [] : ends.map { $0.0 == s ? [spots[s], $0.1] : [spots[s]] } ?? [spots[s]] }
    self.sources = sources
    self.silencer = silencer
    signs = ear.signs
    means = signs.map {
      switch $0 {
      case .force, .faces, .knock, .bump, .scrape: true
      default: false
      }
    }
    rows = [Double](repeating: 0, count: 4 * signs.count)
    short = [Double](repeating: 0, count: signs.count)
    weights = .allocate(capacity: Self.most)
    sound = .allocate(capacity: Self.most * max(1, sources.count))
    small = .allocate(capacity: Self.most * max(1, sources.count))
  }
  private let weights: UnsafeMutablePointer<SIMD4<Double>>
  private let pushes = UnsafeMutablePointer<CaseSound.Notes>.allocate(capacity: MachineSounds.most)
  private let sound: UnsafeMutablePointer<Double>, small: UnsafeMutablePointer<Float16>
  deinit {
    weights.deallocate()
    pushes.deallocate()
    sound.deallocate()
    small.deallocate()
  }

  /// Where a source is at a tick, in the space in which the machine's ground lies.
  func place(_ source: Int, _ told: MachineTold) -> SIMD3<Double> {
    if let first = things.first?.source, source >= first { return source - first < told.things.count ? told.things[source - first] : .zero }
    var at = spots[source]
    if let e = engine, source == e.exhaust, let s = silencer, told.values[s] < 0.5 { at = e.voice.end }
    return told.frame.map { $0.position + $0.turn.act(at) } ?? at
  }

  /// Takes what was told from a tick on, which begins at a time, and hands over all samples that are settled by it: how many, and those of every source,
  /// `most` apart.
  func play(_ told: MachineTold, from begin: Double, _ hand: (Int, UnsafePointer<Float16>) -> Void) {
    told.values.withUnsafeBufferPointer { all in
      for r in 0..<told.rows {
        let row = all.baseAddress! + r * told.width, time = begin + told.times[r], long = time - since
        // In slow motion rows lie closer than anyone can hear. Then several make one.
        for i in 0..<told.width { short[i] = means[i] ? short[i] + row[i] * (r > 0 ? told.times[r] - told.times[r - 1] : told.times[r]) : row[i] }
        guard long > 1.2e-4 else { continue }
        for i in 0..<told.width where means[i] { short[i] /= long }
        take(time)
        since = time
        for i in 0..<told.width where means[i] { short[i] = 0 }
        guard had == 4 else { continue }
        span(hand)
      }
    }
  }
  /// A row more. The first stands for all before it.
  private func take(_ time: Double) {
    let w = signs.count
    if had == 0 {
      for k in 0..<3 { for i in 0..<w { rows[k * w + i] = short[i] } }
      times = SIMD4(-2e-3, -1e-3, 0, time)
      had = 4
    } else {
      rows.withUnsafeMutableBufferPointer { p in
        for i in 0..<(3 * w) { p[i] = p[i + w] }
      }
      times = SIMD4(times[1], times[2], times[3], time)
    }
    for i in 0..<w { rows[3 * w + i] = short[i] }
  }
  /// The samples between the second row and the third.
  private func span(_ hand: (Int, UnsafePointer<Float16>) -> Void) {
    let w = signs.count
    while Double(clock) / Air.rate < times[2] {
      var n = 0
      while n < Self.most, Double(clock + n) / Air.rate < times[2] {
        weights[n] = SoundSpan.weights(times, at: Double(clock + n) / Air.rate)
        n += 1
      }
      for i in 0..<(sources.count * Self.most) { sound[i] = 0 }
      rows.withUnsafeBufferPointer { p in
        let base = p.baseAddress!
        let span = SoundSpan(rows: (base, base + w, base + 2 * w, base + 3 * w), times: times, weights: weights, count: n)
        if let (_, _, exhaust, intake, block) = engine {
          pushes.update(repeating: .zero, count: n)
          works?.play(memory.values, span, into: pushes)
          engine!.sound.play(
            memory.values, span, exhaust: sound + exhaust * Self.most, intake: sound + intake * Self.most, block: sound + block * Self.most, pushed: pushes)
        }
        for c in cases {
          pushes.update(repeating: .zero, count: n)
          c.works.play(memory.values, span, into: pushes)
          let out = sound + c.source * Self.most
          for i in 0..<n { out[i] += c.sound.ring(memory.values, pushes[i]) }
        }
        for w in wheels {
          w.tyre.add(memory.values, span, into: sound + w.sources.0 * Self.most)
          w.brake?.add(memory.values, span, into: sound + w.sources.1 * Self.most)
        }
        if let w = wind { w.sound.add(memory.values, span, into: sound + w.source * Self.most) }
        if let f = frame { f.sound.add(memory.values, span, into: sound + f.source * Self.most) }
        for t in things { t.sound.add(memory.values, span, into: sound + t.source * Self.most) }
        if let tone { for i in 0..<n { sound[i] = sin(2 * .pi * tone * Double(clock + i) / Air.rate) } }
      }
      // It begins softly, as nothing was there before.
      if clock < 960 { for s in sources.indices { for i in 0..<n { sound[s * Self.most + i] *= min(1, Double(clock + i) / 960) } } }
      for s in sources.indices { for i in 0..<n { small[s * Self.most + i] = Float16(sound[s * Self.most + i]) } }
      hand(n, small)
      clock += n
    }
  }
}
