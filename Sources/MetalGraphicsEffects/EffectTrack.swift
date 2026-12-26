import Foundation
import Metal

/// The air of one effect along the timeline: at the same tick it is the same, however one got there.
///
/// Each tick has a name made of all that its steps were told (`AirName`), and pictures are kept under it, in memory and on disk. So a change needs new steps only from the tick on
/// where it tells them something else, and a change that is undone needs none. What is not kept is worked out from the nearest tick before it whose whole air is kept, one
/// for each second.
///
/// Use it from one thread at a time.
public final class EffectTrack {
  /// What the step to a tick is told, from tick 1 on. It must depend on nothing but the tick.
  public typealias Input = (_ tick: Int) throws -> AirInput
  /// Ticks between two airs that are kept.
  static let apart = 120

  public let box: AirBox
  public let solver: AirSolver
  /// What is shown, and of which tick it is.
  public private(set) var shown: (tick: Int, volume: AirVolume)?
  /// The tick that the air itself has got to. Its picture may be of another one.
  public private(set) var at = 0
  /// How many steps it has worked out in all.
  public private(set) var steps = 0

  private let device: any MTLDevice
  private let memory: EffectMemory
  private let store: EffectStore?
  private let fading: Float
  /// By tick, as far as they are known. The first is still air.
  private(set) var names: [AirName]
  private let start: AirSolver.Moment
  private var name: AirName
  /// The steps that have not told yet what they found out, and the pictures that wait for it before they go to the disk.
  private var untold = [AirName](), unsaved = [(tick: Int, name: AirName, volume: AirVolume)]()

  /// What goes to the disk with a picture.
  private struct Info: Codable {
    let state: AirSolver.State, heat: [Float]
    /// How loud it popped, by tick, where it did.
    let pops: [Int: Float]
  }

  /// `fading` is the room before open sides over which smoke is shown ever thinner, in metres. Without a store nothing goes to the disk.
  public init(_ box: AirBox, fading: Float = 0, on device: any MTLDevice, memory: EffectMemory, store: EffectStore? = nil) throws {
    self.box = box
    self.fading = fading
    self.memory = memory
    self.device = device
    self.store = store
    solver = try AirSolver(box, on: device)
    start = try solver.save()
    name = AirName(box, fading: fading, cells: solver.mostCells, on: device)
    names = [name]
    memory.add(self)
  }
  deinit {
    // What it kept may serve another one of the same box.
    try? solver.finish()
    hear()
  }

  /// Steps after this tick may be told something else from now on. What was worked out stays, and is used again where they are not.
  public func change(after tick: Int = 0) { names.removeSubrange(min(tick + 1, names.count)...) }

  /// Shows the air at a tick and says whether it is there. Without `going` it stops on its way, and shows what it has got to or a picture shortly before. With `near`, a kept
  /// picture up to so many ticks before does as well, where the air itself is elsewhere and later ones are kept too: for playing. `whole` brings the air itself there, for looking into it.
  @discardableResult
  public func go(to tick: Int, near: Int = 0, whole: Bool = false, input: Input, going: () -> Bool = { true }) throws -> Bool {
    hear()
    guard tick > 0 else {
      shown = nil
      return true
    }
    try learn(tick, input)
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
    hear()
    guard tick > 0 else { return true }
    try learn(tick, input)
    if memory.touch(names[tick]) { return true }
    if try kept(tick) != nil { return true }
    guard try work(to: tick, input, going) else { return false }
    put(try solver.volume(fading: fading, moves: true))
    return true
  }

  /// Names the ticks up to this one.
  private func learn(_ tick: Int, _ input: Input) throws {
    for t in names.count..<max(names.count, tick + 1) { names.append(names[t - 1].after(try input(t))) }
  }
  /// Brings the air to a tick, or on its way there.
  private func work(to tick: Int, _ input: Input, _ going: () -> Bool) throws -> Bool {
    try begin(tick)
    while at < tick {
      let next = try input(at + 1)
      try solver.step(weather: next.weather, sources: next.sources, obstacles: next.obstacles, fuel: next.fuel, burning: next.burning)
      at += 1
      steps += 1
      name = names[at]
      untold.append(name)
      // After an even number of steps it takes less.
      if at % Self.apart == 0 && solver.steps % 2 == 0 || at % Self.apart == 1 && at > 1 { try keep() }
      if at < tick, !going() { break }
    }
    return at == tick
  }
  /// Keeps the picture of the tick that the air has got to.
  private func put(_ volume: AirVolume) {
    memory.put(volume, name)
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
    guard isRight, memory.air(name) == nil, memory.takes(solver.momentBytes) else { return }
    memory.put(try solver.save(), name, at: at)
  }

  // MARK: What it found out

  /// Takes in what the steps have found out by now.
  private func hear() {
    for state in solver.takeStates() where !untold.isEmpty { memory.put(state, untold.removeFirst()) }
    while let store, let next = unsaved.first {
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
    try solver.finish()
    hear()
    store?.wait()
  }
  /// The kilowatts that burnt in the steps from one tick on, as far as all before them are known.
  public func burnt(from tick: Int) -> [Float] { told(from: tick) { Float($0.burning) } }
  /// How loud it popped in each step from one tick on, 0 where it did not, as far as all before them are known.
  public func crackled(from tick: Int) -> [Float] { told(from: tick) { $0.crackle } }
  private func told(from tick: Int, _ what: (AirSolver.State) -> Float) -> [Float] {
    var out = [Float]()
    for t in max(1, tick)..<max(1, tick, names.count) {
      guard let state = memory.state(names[t]) else { break }
      out.append(what(state))
    }
    return out
  }
  /// Whether the picture of a tick is in memory.
  public func isKept(_ tick: Int) -> Bool { names.indices.contains(tick) && memory.has(names[tick]) }
  /// What tells the air at a tick from any other. Nil where nobody has asked for that tick yet.
  public func name(at tick: Int) -> AirName? { names.indices.contains(tick) ? names[tick] : nil }
  /// How the air is that is shown. Without `waiting` it may be that of a few ticks before.
  public func state(waiting: Bool = true) throws -> AirSolver.State {
    if waiting { try solver.finish() }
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
