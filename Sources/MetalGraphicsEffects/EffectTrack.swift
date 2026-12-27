import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif

/// The air of one effect along the timeline: at the same tick it is the same, however one got there.
///
/// Each tick has a name made of all that its steps were told (`AirName`), and pictures are kept under it, in memory and on disk. So a change needs new steps only from the tick on
/// where it tells them something else, and a change that is undone needs none. What is not kept is worked out from the nearest tick before it whose whole air is kept, one
/// for each second.
///
/// Now and then macOS stops the GPU (docs/GPUStops.md), and what it had not done by then is lost. That costs time, but no picture: another solver goes on from the last air that is whole,
/// and makes the lost ones again on its way. Where it does not come by any more, as after the last picture of all, they are in `lost` after `finish()`.
///
/// Use it from one thread at a time.
public final class EffectTrack {
  /// What the step to a tick is told, from tick 1 on. It must depend on nothing but the tick.
  public typealias Input = (_ tick: Int) throws -> AirInput
  /// Ticks between two airs that are kept.
  static let apart = 120
  /// How often it may be stopped at the same tick.
  static let tries = 3

  public let box: AirBox
  /// Another one after macOS has stopped the GPU.
  public private(set) var solver: AirSolver
  /// The tick up to which it is shown as was asked for: where the air rests, nothing is.
  public private(set) var tick = 0
  /// What is shown, and of which tick it is.
  public private(set) var shown: (tick: Int, volume: AirVolume)?
  /// The tick that the air itself has got to. Its picture may be of another one.
  public private(set) var at = 0
  /// How many steps it has worked out in all.
  public private(set) var steps = 0
  /// Whether the GPU has not got through all that it was given: `finish()` would wait for it.
  public var isAtWork: Bool { solver.stopReason == nil && solver.pieces.done < solver.pieces.sent }
  /// The ticks whose pictures were lost when macOS stopped the GPU, as far as that is known, and not made again yet. For `prepare(_:)` when the air does not come by there any more.
  public var lost: [Int] { again.sorted() }

  private let device: any MTLDevice
  private let memory: EffectMemory
  private let store: EffectStore?
  private let fading: Float
  private let pace: Int, isLean: Bool
  /// By tick, as far as they are known. The first is still air.
  private(set) var names: [AirName]
  private let start: AirSolver.Moment
  private var name: AirName
  /// The steps that have not told yet what they found out, and the pictures that wait for it before they go to the disk.
  private var untold = [AirName](), unsaved = [(tick: Int, name: AirName, volume: AirVolume)]()
  /// The pictures and airs in memory that the GPU may not have made yet, each with the piece of the solver's work that it is.
  private var unsure = [(tick: Int, name: AirName, piece: UInt64, air: AirSolver.Moment?)]()
  /// The ticks whose pictures were lost. They are made again as the air comes by.
  private var again = Set<Int>()
  /// The tick that the air had got to when the GPU was stopped, and how often it was there.
  private var stop = (tick: -1, times: 0)

  /// What goes to the disk with a picture.
  private struct Info: Codable {
    let state: AirSolver.State, heat: [Float]
    /// How loud it popped, by tick, where it did.
    let pops: [Int: Float]
  }

  /// `fading` is the room before open sides over which smoke is shown ever thinner, in metres. A step takes `pace` ticks: with 2, every other tick has the picture of the one before it.
  /// `isLean` leaves out air that moves but has no smoke in it. Without a store nothing goes to the disk.
  public init(_ box: AirBox, fading: Float = 0, pace: Int = 1, isLean: Bool = false, on device: any MTLDevice, memory: EffectMemory, store: EffectStore? = nil) throws {
    self.box = box
    self.pace = max(1, pace)
    self.isLean = isLean
    self.fading = fading
    self.memory = memory
    self.device = device
    self.store = store
    solver = try Self.solver(box, isLean, device)
    start = try solver.save()
    name = AirName(box, fading: fading, cells: solver.mostCells, pace: self.pace, isLean: isLean, on: device)
    names = [name]
    memory.add(self)
  }
  private static func solver(_ box: AirBox, _ isLean: Bool, _ device: any MTLDevice) throws -> AirSolver {
    let solver = try AirSolver(box, on: device)
    if isLean { (solver.quiet, solver.thinning) = (1000, 0.001) }
    return solver
  }
  deinit {
    // What it kept may serve another one of the same box.
    try? solver.finish()
    hear()
    if solver.stopReason != nil { forgetLost() }
  }

  /// Steps after this tick may be told something else from now on. What was worked out stays, and is used again where they are not.
  public func change(after tick: Int = 0) {
    names.removeSubrange(min(tick + 1, names.count)...)
    if !again.isEmpty { again = again.filter { $0 <= tick } }
  }

  /// Shows the air at a tick and says whether it is there. Without `going` it stops on its way, and shows what it has got to or a picture shortly before. With `near`, a kept
  /// picture up to so many ticks before does as well, where the air itself is elsewhere and later ones are kept too: for playing. `whole` brings the air itself there, for looking into it.
  @discardableResult
  public func go(to tick: Int, near: Int = 0, whole: Bool = false, input: Input, going: () -> Bool = { true }) throws -> Bool {
    try mending {
      let there = try show(tick, near, whole, input, going)
      self.tick = shown?.tick ?? (there ? max(0, tick) : min(at, tick))
      return there
    }
  }
  private func show(_ tick: Int, _ near: Int, _ whole: Bool, _ input: Input, _ going: () -> Bool) throws -> Bool {
    hear()
    guard tick > 0 else {
      shown = nil
      return true
    }
    try learn(tick, input)
    if rests(tick) {
      shown = nil
      return true
    }
    if !whole {
      if let volume = try kept(tick) {
        shown = (tick, volume)
        return true
      }
      if near > 0, let last = lately(tick, near), (tick + 1...tick + near).contains(where: { $0 < names.count && memory.has(names[$0]) }) {
        shown = last
        return true
      }
    }
    let there = try work(to: tick, input, going)
    if !there, let last = lately(tick, 12) {
      shown = last
      return false
    }
    // It may have been stopped before anything smoked.
    if rests(at) {
      shown = nil
      return there
    }
    if there, let volume = memory.picture(name, on: device) {
      shown = (tick, volume)
      return true
    }
    let volume = try solver.volume(fading: fading, moves: true)
    shown = (at, volume)
    if there { put(volume) }
    return there
  }

  /// Works out the picture of a tick and keeps it, while what is shown stays as it is, and says whether it is there. Without `going` it stops on its way. For working ahead of
  /// the timeline.
  public func prepare(_ tick: Int, input: Input, going: () -> Bool = { true }) throws -> Bool {
    try mending {
      hear()
      guard tick > 0 else { return true }
      try learn(tick, input)
      if rests(tick) || memory.touch(names[tick]) { return true }
      if try kept(tick) != nil { return true }
      guard try work(to: tick, input, going) else { return false }
      put(try solver.volume(fading: fading, moves: true))
      return true
    }
  }

  /// Names the ticks up to this one.
  private func learn(_ tick: Int, _ input: Input) throws {
    for t in names.count..<max(names.count, tick + 1) {
      guard t % pace == 0 else {
        names.append(names[t - 1])
        continue
      }
      let next = try input(t)
      names.append(next.rests ? names[0] : names[t - 1].after(next))
    }
  }
  /// Whether the air at a tick is as at the start, and nothing is to be seen.
  private func rests(_ tick: Int) -> Bool { names[tick] == names[0] }
  /// Brings the air to a tick, or on its way there.
  private func work(to tick: Int, _ input: Input, _ going: () -> Bool) throws -> Bool {
    try begin(tick)
    while at < tick {
      if again.contains(at) { put(try solver.volume(fading: fading, moves: true)) }
      guard !rests(at + 1), (at + 1) % pace == 0 else {
        at += 1
        name = names[at]
        continue
      }
      if rests(at), solver.steps > 0 { try solver.restore(start) }
      let next = try input(at + 1)
      if let place = next.follows { try solver.follow(place) }
      try solver.step(Float(pace) * AirSolver.tick, weather: next.weather, sources: next.sources, obstacles: next.obstacles, fuel: next.fuel, burning: next.burning,
                      water: next.fuel == nil && next.burning.isEmpty ? [] : next.water.map { try $0.picture() })
      at += 1
      steps += 1
      name = names[at]
      untold.append(name)
      // After an even number of steps it takes less.
      if at % Self.apart == 0 && (pace > 1 || solver.steps % 2 == 0) || at % Self.apart == 1 && at > 1 { try keep() }
      if at < tick, !going() { break }
    }
    return at == tick
  }
  /// Keeps the picture of the tick that the air has got to.
  private func put(_ volume: AirVolume) {
    memory.put(volume, name)
    unsure.append((at, name, solver.pieces.sent, nil))
    again.remove(at)
    if store?.contains(name.text) == false { unsaved.append((at, name, volume)) }
  }

  /// The picture of a tick from memory or from the disk.
  private func kept(_ tick: Int) throws -> AirVolume? {
    if let volume = memory.picture(names[tick], on: device) { return volume }
    guard let store, let (volume, data) = try? store.load(names[tick].text, on: device),
      let info = try? PropertyListDecoder().decode(Info.self, from: data), info.heat.count == tick
    else { return nil }
    for (t, q) in info.heat.enumerated() where memory.state(names[t + 1]) == nil {
      var state = AirSolver.State()
      state.burning = Double(q)
      state.crackle = info.pops[t + 1] ?? 0
      memory.put(state, names[t + 1])
    }
    memory.put(info.state, names[tick])
    memory.put(volume, names[tick])
    return volume
  }
  /// The last kept picture shortly before a tick, but after the tick that the air itself has got to.
  private func lately(_ tick: Int, _ most: Int) -> (tick: Int, volume: AirVolume)? {
    let from = max(isRight && at <= tick ? at : 0, tick - most - 1, 0)
    for t in stride(from: tick - 1, to: from, by: -1) { if let volume = memory.picture(names[t], on: device) { return (t, volume) } }
    return nil
  }
  /// Whether the air is one of this timeline, as far as that is known.
  private var isRight: Bool { at < names.count && names[at] == name }

  /// Brings the air to the best tick to go on from.
  private func begin(_ tick: Int) throws {
    let mine = isRight && at <= tick ? at : -1
    guard mine < 0 || tick - mine > 30 else { return }
    try solver.finish()
    var best: (tick: Int, moment: AirSolver.Moment)?
    for t in stride(from: tick, to: max(mine, 0), by: -1) {
      if rests(t) {
        best = (t, start)
        break
      }
      if let moment = memory.air(names[t]), moment.isWhole {
        best = (t, moment)
        break
      }
    }
    if best == nil {
      if mine >= 0 { return }
      best = (0, start)
    }
    // Whoever looked back goes on from here afterwards.
    if isRight, at % Self.apart > 30, best!.tick < at { try keep() }
    try solver.restore(best!.moment)
    (at, name) = (best!.tick, names[best!.tick])
  }
  private func keep() throws {
    let last = at - at % Self.apart
    if at == last + 1, last < names.count, memory.air(names[last]) != nil { return }
    guard isRight, !rests(at), memory.air(name) == nil, memory.takes(solver.momentBytes) else { return }
    let moment = try solver.save()
    memory.put(moment, name, at: at)
    unsure.append((at, name, solver.pieces.sent, moment))
  }

  // MARK: When macOS stops the GPU

  /// Does something again as often as the GPU was stopped meanwhile.
  private func mending<T>(_ work: () throws -> T) throws -> T {
    while true {
      if solver.stopReason != nil { try mend() }
      do { return try work() } catch where solver.stopReason != nil {}
    }
  }
  /// Goes on with another solver. Not when the GPU was stopped at the same tick again and again: then something is wrong with the Mac, or that tick is too much for it.
  private func mend() throws {
    let reason = solver.stopReason ?? "", got = forgetLost()
    stop = (got, got > stop.tick ? 1 : stop.times + 1)
    guard stop.times < Self.tries else {
      stop = (-1, 0)
      throw EffectError("\(reason) That was \(Self.tries) times at the same moment of an effect. Larger cells are less work for it. If they do not help, restart the Mac.")
    }
    // Without a pause all tries could fall into one stop.
    Thread.sleep(forTimeInterval: 0.05)
    solver = try Self.solver(box, isLean, device)
    (at, name) = (0, names[0])
  }
  /// Nothing may be shown, kept or gone on from that the GPU did not get done. Gives the last tick that it did.
  @discardableResult
  private func forgetLost() -> Int {
    hear()
    let got = at - untold.count
    for lost in unsure {
      guard lost.air == nil else {
        memory.dropAir(lost.name)
        continue
      }
      memory.drop(lost.name)
      if lost.tick < names.count, names[lost.tick] == lost.name { again.insert(lost.tick) }
    }
    if let volume = shown?.volume, solver.hasLost(volume) { shown = nil }
    (unsure, untold, unsaved) = ([], [], [])
    return got
  }

  // MARK: What it found out

  /// Takes in what the steps have found out by now.
  private func hear() {
    for state in solver.takeStates() where !untold.isEmpty { memory.put(state, untold.removeFirst()) }
    let done = solver.pieces.done
    unsure.removeAll { $0.piece <= done && $0.air?.isWhole != false }
    while let store, let next = unsaved.first, (next.volume.ready?.value ?? 0) <= done {
      if next.tick < names.count, names[next.tick] == next.name {
        guard let state = memory.state(next.name) else { break }
        let heat = burnt(from: 1)
        if heat.count >= next.tick {
          let pops = crackled(from: 1)[..<next.tick].enumerated().filter { $0.element > 0 }.map { ($0.offset + 1, $0.element) }
          let info = Info(state: state, heat: Array(heat[..<next.tick]), pops: Dictionary(uniqueKeysWithValues: pops))
          if let data = try? PropertyListEncoder().encode(info) { store.save(next.name.text, next.volume, info: data) }
        }
      }
      unsaved.removeFirst()
    }
  }
  /// Waits until all its steps have told what they found out, and until its pictures are on the disk.
  public func finish() throws {
    try mending {
      try solver.finish()
      hear()
    }
    store?.wait()
  }
  /// The kilowatts that burnt in the steps from one tick on, as far as all before them are known.
  public func burnt(from tick: Int) -> [Float] { told(from: tick) { Float($0.burning) } }
  /// How loud it popped in each step from one tick on, 0 where it did not, as far as all before them are known.
  public func crackled(from tick: Int) -> [Float] { told(from: tick) { $0.crackle } }
  private func told(from tick: Int, _ what: (AirSolver.State) -> Float) -> [Float] {
    var out = [Float]()
    for t in max(1, tick)..<max(1, tick, names.count) {
      if rests(t) {
        out.append(what(AirSolver.State()))
        continue
      }
      guard let state = memory.state(names[t]) else { break }
      out.append(what(state))
    }
    return out
  }
  /// Whether the picture of a tick is in memory.
  public func isKept(_ tick: Int) -> Bool { names.indices.contains(tick) && (tick > 0 && rests(tick) || memory.has(names[tick])) }
  /// What tells the air at a tick from any other. Nil where nobody has asked for that tick yet.
  public func name(at tick: Int) -> AirName? { names.indices.contains(tick) ? names[tick] : nil }
  /// How the air is that is shown. Without `waiting` it may be that of a few ticks before.
  public func state(waiting: Bool = true) throws -> AirSolver.State {
    if waiting { try mending { try solver.finish() } }
    hear()
    var s = AirSolver.State()
    if let tick = shown?.tick, tick < names.count {
      for t in stride(from: tick, to: max(0, waiting ? tick - 1 : tick - 12), by: -1) {
        if let known = memory.state(names[t]) {
          s = known
          break
        }
      }
    }
    let now = try solver.state(waiting: false)
    (s.cells, s.bytes, s.milliseconds, s.passes) = (now.cells, now.bytes, now.milliseconds, now.passes)
    return s
  }
  /// How many ticks of the timeline have a picture in memory, and how many on the disk.
  public func kept(to tick: Int) -> (memory: Int, disk: Int) {
    names.prefix(tick + 1).dropFirst().reduce(into: (0, 0)) { n, name in
      if memory.has(name) { n.0 += 1 }
      if store?.contains(name.text) == true { n.1 += 1 }
    }
  }
}
