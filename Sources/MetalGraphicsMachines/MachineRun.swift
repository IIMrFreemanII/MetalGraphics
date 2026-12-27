import Foundation
import simd

/// A machine along a time line. It remembers its state at every tick, so any tick already passed can be shown
/// again at once and always looks the same. A change of its controls at some tick keeps everything before.
///
/// Reading a tick far ahead can take longer than a frame has. With `patience` the machine then goes on in the
/// background, and shows the last tick it has until it arrives.
public final class MachineRun: @unchecked Sendable {
  /// Ticks of the time line in a second.
  public static let rate = 120.0
  /// Fills in the controls at a tick, in the model's order.
  public typealias Controls = @Sendable (Int, UnsafeMutableBufferPointer<Double>) -> Void

  public let model: MachineModel
  private let lock = NSLock()
  private let solver: MachineGroup
  private let block = 256
  private var states = [UnsafeMutablePointer<Double>]()
  private var inputs = [UnsafeMutablePointer<Double>]()
  /// What a vehicle's tyres did to the road at every tick, and the marks they left there.
  private var scuffs = [UnsafeMutablePointer<Scuff>]()
  private var scuff = [Scuff]()
  private var trail: SkidTrail?
  /// What burns in an engine's exhaust, by tick. Empty without an engine.
  private var burns = [AfterBurn]()
  private let breathes: Bool
  /// How many ticks are known, from the first.
  private var count = 0
  private var controls: Controls
  private let scratch: UnsafeMutableBufferPointer<Double>
  private var goal = -1, working = false
  private var watchers = [(Int) -> Void]()
  private let width, size: Int
  /// What somebody listens for, what it told of the last ticks, and the ticks at which it was steered another way.
  private var heeded = [MachineSign](), tap: MachineTap?, told = [Int: MachineTold](), turns = [Int]()
  /// The controls that what it does depends on, and those that it only looks or sounds by.
  private let felt, shown: [Int]

  public init(_ model: MachineModel, controls: Controls? = nil) throws {
    self.model = model
    solver = try MachineGroup(model)
    width = max(1, model.controls.count)
    size = solver.stateSize
    felt = model.controls.indices.filter { !model.drawn.contains($0) }
    shown = model.drawn
    breathes = model.couplings.contains { if case .cylinder = $0 { true } else { false } }
    if let corners = solver.chassis?.count {
      scuff = Array(repeating: .air, count: corners)
      trail = SkidTrail(corners: corners)
    }
    scratch = .allocate(capacity: width)
    scratch.initialize(repeating: 0)
    let own = model.controls.map(\.value)
    self.controls = controls ?? { _, out in for (i, v) in own.enumerated() { out[i] = v } }
  }
  deinit {
    for p in states + inputs { p.deallocate() }
    for p in scuffs { p.deallocate() }
    scratch.deallocate()
  }

  /// Another set of controls. Ticks before the first difference are kept; `first` is where the caller knows it cannot
  /// be earlier.
  public func steer(_ next: @escaping Controls, from first: Int = 0) {
    lock.withLock {
      controls = next
      var turned = false
      for tick in max(0, first)..<max(count, first, 0) {
        next(tick, scratch)
        let old = inputs[tick / block] + (tick % block) * width
        if shown.contains(where: { scratch[$0] != old[$0] }) {
          for i in shown { old[i] = scratch[i] }
          told[tick] = nil
          if !turned { turns.append(tick) }
          turned = true
        }
        guard felt.allSatisfy({ scratch[$0] == old[$0] }) else {
          // The state at this tick came from the controls before it; only the first tick's also comes from its own.
          count = tick == 0 ? 0 : tick + 1
          turns.append(tick)
          for k in told.keys where k >= tick { told[k] = nil }
          if count > 0 { for i in 0..<width { old[i] = scratch[i] } }
          trail = trail?.cut(after: count - 1)
          break
        }
      }
    }
  }

  /// Every tick up to this one is known.
  public var known: Int { lock.withLock { count - 1 } }
  /// Whether it is still on its way to a tick somebody asked for.
  public var catchingUp: (from: Int, to: Int)? {
    lock.withLock { working && goal >= count ? (count - 1, goal) : nil }
  }

  /// What the machine does at a tick, or at a `part` of the way to the next one, and the tick that is.
  /// Without `patience` it waits for as long as that takes.
  public func reading(at tick: Int, part: Double = 0, patience: Double? = nil, progress: ((Int) -> Void)? = nil) -> (reading: MachineReading, tick: Int) {
    lock.lock()
    defer { lock.unlock() }
    let limit = patience.map { DispatchTime.now().uptimeNanoseconds + UInt64($0 * 1e9) }
    while count <= tick {
      advance()
      if let limit, count <= tick, DispatchTime.now().uptimeNanoseconds > limit {
        goal = tick
        if let progress { watchers = [progress] }
        if !working {
          working = true
          DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.work() }
        }
        break
      }
    }
    if goal >= 0, tick < goal { goal = tick }
    let shown = min(tick, count - 1)
    solver.load(from: states[shown / block] + (shown % block) * size)
    if part > 0, shown == tick {
      take(inputs[shown / block] + (shown % block) * width)
      solver.advance(seconds(), part: part)
    }
    return (solver.read(), shown)
  }

  /// Asks it to tell these signs of every tick from now on, for `told`. None: it tells nothing. This changes nothing it does.
  public func listen(for signs: [MachineSign]) {
    lock.withLock {
      guard signs != heeded else { return }
      heeded = signs
      tap = signs.isEmpty ? nil : MachineTap(signs, in: solver)
      told.removeAll()
    }
  }
  /// What it told on its way from a tick to the next one, or nil while it does not know that yet. Ticks that went by long ago or before
  /// anyone listened are gone through once more.
  public func told(from tick: Int) -> MachineTold? {
    lock.withLock {
      guard let tap, tick >= 0, tick + 1 < count else { return nil }
      if let t = told[tick] { return t }
      solver.load(from: states[tick / block] + (tick % block) * size)
      take(inputs[tick / block] + (tick % block) * width)
      return tell(tap, tick)
    }
  }
  /// The first tick from which it went another way than what was told before, or nil. `seen` is how many changes the caller knows of.
  public func changed(since seen: inout Int) -> Int? {
    lock.withLock {
      defer { seen = turns.count }
      return seen < turns.count ? turns[seen...].min() : nil
    }
  }
  /// Goes on from a tick to the next and writes down how.
  @discardableResult private func tell(_ tap: MachineTap, _ tick: Int) -> MachineTold {
    let seconds = seconds(), frame = solver.chassis?.frame, things = tap.things(solver)
    tap.begin()
    solver.tap = tap
    let burns = run(from: tick)
    solver.tap = nil
    let t = tap.told(seconds, frame: frame, things: things, burns)
    told[tick] = t
    // Two seconds are enough for whoever keeps up.
    if told.count > 300 { for k in told.keys where k < tick - 240 || k > tick + 60 { told[k] = nil } }
    return t
  }

  /// The marks that a vehicle's tyres have left on the road by a tick, or by the last one that is known: the first `count` of a trail.
  public func marks(at tick: Int) -> (trail: SkidTrail, count: Int)? {
    lock.withLock { trail.map { ($0, $0.hand(at: min(tick, count - 1))) } }
  }

  /// The smoke over a vehicle's tyres at a tick, or at the last one that is known. `out` is emptied first.
  public func smoke(at tick: Int, into out: inout [SmokePuff]) {
    lock.withLock {
      let corners = scuff.count
      guard corners > 0, count > 0 else { return out.removeAll() }
      TyreSmoke.puffs(at: min(tick, count - 1), corners: corners, scuffs: { scuffs[$0 / block][$0 % block * corners + $1] }, into: &out)
    }
  }

  /// What it does to the air around it at a tick. Nil for a later one than it has got to. Without `bodies` it is quick, and leaves those out.
  public func stir(at tick: Int, bodies: Bool = true) -> MachineStir? {
    lock.withLock {
      guard tick >= 0, tick < count else { return nil }
      var stir = MachineStir()
      if !scuff.isEmpty { stir.scuffs = Array(UnsafeBufferPointer(start: scuffs[tick / block] + (tick % block) * scuff.count, count: scuff.count)) }
      let jet = jet(at: tick)
      guard bodies || jet != nil else { return stir }
      solver.load(from: states[tick / block] + (tick % block) * size)
      if let chassis = solver.chassis { (stir.bodies, stir.speed) = chassis.stirs() }
      guard var jet else { return stir }
      // Its places go with the frame of a vehicle.
      if solver.chassis != nil, let base = solver.read().base {
        func turned(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3<Float>(base.turn.act(SIMD3<Double>(v))) }
        (jet.place, jet.way, jet.speed) = (SIMD3<Float>(base.position) + turned(jet.place), turned(jet.way), stir.speed)
      }
      stir.jet = jet
      return stir
    }
  }
  /// What comes out of the exhaust still burning in the tick before this one.
  private func jet(at tick: Int) -> MachineStir.Jet? {
    guard breathes, let pipe = model.voice.engine else { return nil }
    let silenced = pipe.silencer.map { inputs[tick / block][(tick % block) * width + $0] > 0.5 } ?? true
    let out = AfterBurn.gets(out: pipe, silenced: silenced), k = tick - Int((out.after * Self.rate).rounded())
    guard k > 0, Double(max(burns[k].burnt, burns[k - 1].burnt)) * out.share > 1.5e-5 else { return nil }
    let seconds = long(k), parts = 16
    let burnt = (0..<parts).reduce(0.0) { $0 + burns[k].burning(at: (Double($1) + 0.5) / Double(parts) * seconds, of: seconds, before: burns[k - 1]) } * seconds / Double(parts)
    guard burnt > 0 else { return nil }
    return .init(place: SIMD3<Float>(silenced ? pipe.mouth : pipe.end), speed: .zero, way: SIMD3<Float>(simd_normalize(pipe.way)), radius: Float(out.tube.bore / 2), grams: Float(1000 * burnt * out.share))
  }

  /// What the machine did at the last `count` ticks before and at a tick, as far as they are known, oldest first.
  public func past(_ ticks: Int, at tick: Int) -> [MachineReading] {
    lock.withLock {
      let last = min(tick, count - 1)
      guard last >= 0 else { return [] }
      return (max(0, last - ticks)...last).map { i in
        solver.load(from: states[i / block] + (i % block) * size)
        return solver.read()
      }
    }
  }

  private func work() {
    var told = DispatchTime.now().uptimeNanoseconds
    while true {
      lock.lock()
      let start = DispatchTime.now().uptimeNanoseconds
      while count <= goal, DispatchTime.now().uptimeNanoseconds - start < 4_000_000 { advance() }
      let done = count > goal
      if done { working = false }
      let (at, tell) = (count - 1, watchers)
      if done { watchers = [] }
      lock.unlock()
      let now = DispatchTime.now().uptimeNanoseconds
      if done || now - told > 100_000_000 {
        told = now
        for w in tell { w(at) }
      }
      if done { return }
      // Let a frame that waits for the lock have it.
      Thread.sleep(forTimeInterval: 0.0002)
    }
  }

  /// Goes on from a tick to the next, and gives what burns in the exhaust at both.
  @discardableResult private func run(from tick: Int) -> (before: AfterBurn, after: AfterBurn)? {
    _ = solver.takeSpent()
    solver.advance(seconds())
    guard breathes else { return nil }
    let next = burns[tick].after(solver.takeSpent(), seconds(), seed: tick)
    if burns.count > tick + 1 { burns[tick + 1] = next } else { burns.append(next) }
    return (burns[tick], next)
  }
  /// The machine's own seconds from the tick before to this one.
  private func long(_ tick: Int) -> Double {
    (model.timeScale.map { min(1, max(0.0001, inputs[(tick - 1) / block][((tick - 1) % block) * width + $0])) } ?? 1) / Self.rate
  }
  /// What burns in the exhaust at a tick, for tests: whether a bang began since the one before, the kg of mixture that wait, how many K the pipe has, and the kg of the last bang.
  package func burnt(_ tick: Int) -> (new: Bool, waits: Float, warmth: Float, kg: Float) {
    lock.withLock { (tick > 0 && burns[tick].begins(within: long(tick)), burns[tick].waits, burns[tick].warmth, burns[tick].burnt) }
  }
  /// The flames at the end of an engine's exhaust at a tick, or at the last one that is known, where a `MachineVoice` has its places.
  /// They are added to `out`.
  public func flames(at tick: Int, into out: inout [SmokePuff]) {
    lock.withLock {
      guard breathes, count > 0, let pipe = model.voice.engine else { return }
      let last = min(tick, count - 1)
      var age: Float = 0
      // As far back as the last bang began: that every tick knows.
      for k in stride(from: last, to: max(0, last - 4000), by: -1) {
        guard burns[k].burnt > 0, age + burns[k].age < 0.1 else { break }
        let long = long(k)
        if burns[k].begins(within: long) {
          burns[k].flame(age + burns[k].age, pipe, silenced: pipe.silencer.map { inputs[last / block][(last % block) * width + $0] > 0.5 } ?? true, seed: k, into: &out)
        }
        age += Float(long)
        if age > 0.08 { break }
      }
    }
  }

  private func take(_ values: UnsafeMutablePointer<Double>) {
    for i in 0..<model.controls.count { solver.setControl(i, values[i]) }
    scale = model.timeScale.map { min(1, max(0.0001, values[$0])) } ?? 1
  }
  private var scale = 1.0
  private func seconds() -> Double { scale / Self.rate }

  /// One more tick.
  private func advance() {
    if count % block == 0, states.count == count / block {
      states.append(.allocate(capacity: block * size))
      inputs.append(.allocate(capacity: block * width))
      if !scuff.isEmpty { scuffs.append(.allocate(capacity: block * scuff.count)) }
    }
    controls(count, scratch)
    let mine = inputs[count / block] + (count % block) * width
    for i in 0..<width { mine[i] = scratch[i] }
    if count == 0 {
      take(mine)
      let running = model.running.map { mine[$0] > 0.5 } ?? true
      solver.reset(running: running)
      take(mine)
      if running, model.settle > 0 { solver.advance(settling: model.settle) }
      if breathes { burns = [AfterBurn(warmth: running ? AfterBurn.warm : AfterBurn.cold)] }
    } else {
      let before = count - 1
      solver.load(from: states[before / block] + (before % block) * size)
      take(inputs[before / block] + (before % block) * width)
      if let tap { tell(tap, before) } else { run(from: before) }
    }
    solver.save(into: states[count / block] + (count % block) * size)
    if let trail {
      solver.chassis!.scuffs(&scuff)
      trail.add(scuff)
      let mine = scuffs[count / block] + (count % block) * scuff.count
      for i in scuff.indices { mine[i] = scuff[i] }
    }
    count += 1
  }
}
