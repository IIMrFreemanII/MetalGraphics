import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// Things that water carries, which something else moves tick by tick: gravity, what they hit and what holds them is worked out there, and what the water does to them here.
public struct WaterFloats {
  /// Tells them from any others: all that they go by beside the water. With the same name the same water does the same to them.
  public var name: [UInt8]
  /// The first tick that has not had its pushes yet: that far they are known.
  public var told: () -> Int
  /// How they are at a tick that is known.
  public var bodies: (_ tick: Int) throws -> [WaterBody]
  /// What the water did to each of them in the step that begins at a tick. Every tick comes once, one after the other.
  public var push: (_ tick: Int, _ pushes: [WaterPush]) throws -> Void

  public init(name: [UInt8], told: @escaping () -> Int, bodies: @escaping (_ tick: Int) throws -> [WaterBody], push: @escaping (_ tick: Int, _ pushes: [WaterPush]) throws -> Void) {
    (self.name, self.told, self.bodies, self.push) = (name, told, bodies, push)
  }
}

/// The water of one effect along the timeline: at the same tick it is the same, however one got there. `EffectTrack` is the same for air, and says more about names, about what is kept
/// and about a GPU that macOS stops.
///
/// What floats goes along: the water works out a step, tells what it did to the bodies in it, and only then do they go on. That is kept for every tick, so that others with the same
/// name go the same way without the water being worked out again.
///
/// Use it from one thread at a time.
public final class WaterTrack {
  /// What the step from the tick before to this one is told, from tick 1 on, without what floats: things are where they were at the tick before, with the speed that takes them to where
  /// they are at this one. It must depend on nothing but the tick.
  public typealias Input = (_ tick: Int) throws -> WaterInput
  /// Ticks between two moments that are kept.
  static let apart = 120
  /// How often it may be stopped at the same tick.
  static let tries = 3

  public let box: WaterBox
  /// Another one after macOS has stopped the GPU.
  public private(set) var solver: WaterSolver
  /// What is shown, and of which tick it is.
  public private(set) var shown: (tick: Int, picture: WaterPicture)?
  /// The tick that the water itself has got to.
  public private(set) var at = 0
  /// How many steps it has worked out in all.
  public private(set) var steps = 0
  /// Bytes that all it keeps may take: a quarter of it for whole moments, the rest for pictures.
  public let limit: Int
  public var bytes: Int { pictureBytes + momentBytes + passed.reduce(0) { $0 + $1.picture.bytes } }

  /// Whether the picture of every tick on the way is made, and the last of them kept: for a fire that the water meets, whose air asks for each (`picture(at:)`).
  public var showsEach = false
  private var passed = [(name: AirName, picture: WaterPicture)]()

  private let device: any MTLDevice, splash: Float, spray: WaterSpray?
  private let start: WaterSolver.Moment
  private(set) var names: [AirName]
  private var name: AirName
  private var pictures = [AirName: (picture: WaterPicture, used: Int)](), pictureBytes = 0, uses = 0
  private var moments = [AirName: (moment: WaterSolver.Moment, tick: Int)](), momentBytes = 0
  private var pushes = [AirName: [WaterPush]]()
  /// What could be heard in the step to each tick.
  private var heard = [AirName: WaterHeard]()
  /// The tick that the water had got to when the GPU was stopped, and how often it was there.
  private var stop = (tick: -1, times: 0)

  /// `fills` are there from the start, but for what is in `obstacles`, those that float among them. `floats` is the name of what floats, or empty.
  public init(_ box: WaterBox, fills: [WaterFill] = [], obstacles: [AirObstacle] = [], floats: [UInt8] = [], splash: Float = 0.9, spray: WaterSpray? = nil, on device: any MTLDevice, limit: Int = 1_500_000_000) throws {
    (self.box, self.device, self.splash, self.spray, self.limit) = (box, device, splash, spray, limit)
    solver = try WaterSolver(box, spray: spray, on: device)
    solver.splash = splash
    try solver.fill(fills, obstacles: obstacles)
    start = try solver.save()
    name = AirName(box, fills, obstacles, floats: floats, splash: splash, spray: spray, on: device)
    names = [name]
  }

  /// Steps after this tick may be told something else from now on. What was worked out stays, and is used again where they are not.
  public func change(after tick: Int = 0) { names.removeSubrange(min(tick + 1, names.count)...) }

  /// Shows the water at a tick and says whether it is there. Without `going` it stops on its way, and shows what it has got to. With `near`, a kept picture up to so many ticks before
  /// does as well, where the water itself is elsewhere and later ones are kept too: for playing.
  @discardableResult
  public func go(to tick: Int, near: Int = 0, floats: WaterFloats? = nil, input: Input, going: () -> Bool = { true }) throws -> Bool {
    try mending {
      let tick = max(0, tick)
      try learn(tick, floats, input)
      let told = floats?.told() ?? .max
      if told >= tick {
        if let picture = kept(tick) {
          shown = (tick, picture)
          return true
        }
        if near > 0, let last = lately(tick, near), (tick + 1...tick + near).contains(where: { $0 < names.count && pictures[names[$0]] != nil }) {
          shown = last
          return true
        }
      }
      let there = try work(to: tick, floats, input, going)
      shown = (at, try picture())
      return there
    }
  }
  /// Works out the picture of a tick and keeps it, while what is shown stays as it is, and says whether it is there. For working ahead of the timeline.
  public func prepare(_ tick: Int, floats: WaterFloats? = nil, input: Input, going: () -> Bool = { true }) throws -> Bool {
    try mending {
      try learn(tick, floats, input)
      if (floats?.told() ?? .max) >= tick, kept(tick) != nil { return true }
      guard try work(to: tick, floats, input, going) else { return false }
      _ = try picture()
      return true
    }
  }

  /// The picture of a tick that is known by now, while what is shown stays as it is. The water goes there again when that is not kept.
  public func picture(at tick: Int, floats: WaterFloats? = nil, input: Input) throws -> WaterPicture {
    try mending {
      try learn(tick, floats, input)
      if let picture = kept(tick) ?? passed.last(where: { $0.name == names[tick] })?.picture { return picture }
      _ = try work(to: tick, floats, input, { true })
      return try passed.last { $0.name == names[tick] }?.picture ?? picture()
    }
  }
  /// Works the water out up to a tick and keeps no picture of it, and says whether it is there. For several waters that carry the same bodies: they go tick by tick, one after the other.
  public func hold(_ tick: Int, floats: WaterFloats? = nil, input: Input, going: () -> Bool = { true }) throws -> Bool {
    try mending {
      try learn(tick, floats, input)
      if let floats, floats.told() >= tick { return true }
      return try work(to: tick, floats, input, going)
    }
  }
  /// Whether another picture has room beside those from a tick on. Earlier ones and those of other timelines go first.
  public func hasRoom(from tick: Int) -> Bool {
    let mine = names.dropFirst(max(0, tick)).reduce((bytes: 0, last: 0)) { sum, name in pictures[name].map { (sum.bytes + $0.picture.bytes, $0.picture.bytes) } ?? sum }
    return mine.bytes + mine.last <= limit / 4 * 3
  }

  /// What could be heard in the steps from one tick on, as far as all before them are known.
  public func heard(from tick: Int) -> [WaterHeard] {
    var out = [WaterHeard]()
    for t in max(1, tick)..<max(1, tick, names.count) {
      guard let one = heard[names[t]] else { break }
      out.append(one)
    }
    return out
  }
  /// The steps that nobody was told of are all of this timeline: `change(after:)` comes between two calls, and each ends with `listen()`.
  private func listen() throws {
    try solver.finish()
    for (step, one) in solver.takeHeard() where step < names.count { heard[names[step]] = one }
    if heard.count > 400_000 {
      let needed = Set(names)
      heard = heard.filter { needed.contains($0.key) }
    }
  }

  /// Names the ticks up to this one, and tells what floats all that is known already.
  private func learn(_ tick: Int, _ floats: WaterFloats?, _ input: Input) throws {
    for t in names.count..<max(names.count, tick + 1) { names.append(names[t - 1].after(try input(t))) }
    guard let floats else { return }
    while floats.told() < tick, let known = pushes[names[floats.told() + 1]] { try floats.push(floats.told(), known) }
  }
  private func work(to tick: Int, _ floats: WaterFloats?, _ input: Input, _ going: () -> Bool) throws -> Bool {
    try begin(tick, told: floats?.told() ?? .max)
    while at < tick {
      var next = try input(at + 1)
      if let floats { next.bodies = try floats.bodies(at) }
      try solver.step(WaterSolver.tick, next)
      if let floats {
        let done = try solver.pushes(gravity: next.gravity)
        put(done, names[at + 1])
        if floats.told() == at { try floats.push(at, done) }
      }
      at += 1
      steps += 1
      name = names[at]
      if at % Self.apart == 0 { try keep() }
      if showsEach { try pass() }
      if at < tick, !going() { break }
    }
    try listen()
    return at == tick
  }
  /// Whether the water is one of this timeline, as far as that is known.
  private var isRight: Bool { at < names.count && names[at] == name }
  /// Brings the water to the best tick to go on from. That of what floats must be known there.
  private func begin(_ tick: Int, told: Int) throws {
    let mine = isRight && at <= min(tick, told) ? at : -1
    guard mine < 0 || tick - mine > 30 else { return }
    var best = (tick: 0, moment: start)
    for t in stride(from: min(tick, told), to: max(mine, 0), by: -1) {
      if let kept = moments[names[t]]?.moment, kept.isWhole {
        best = (t, kept)
        break
      }
    }
    if mine >= 0, best.tick <= mine { return }
    // Whoever looked back goes on from here afterwards.
    if isRight, at % Self.apart > 30, best.tick < at { try keep() }
    try solver.restore(best.moment)
    (at, name) = (best.tick, names[best.tick])
  }

  // MARK: What is kept

  /// Keeps the picture of the tick it has just got to, and of so many before that a fire which goes from picture to picture finds all between them.
  private func pass() throws {
    guard !passed.contains(where: { $0.name == name }) else { return }
    passed.append((name, try kept(at) ?? solver.picture()))
    var bytes = passed.reduce(0) { $0 + $1.picture.bytes }
    while passed.count > 16, bytes > limit / 8 || passed.count > 240 { bytes -= passed.removeFirst().picture.bytes }
  }
  /// The water as it is now.
  private func picture() throws -> WaterPicture {
    if isRight, let picture = kept(at) { return picture }
    let picture = try passed.last { $0.name == name }?.picture ?? solver.picture()
    uses += 1
    pictures[name] = (picture, uses)
    pictureBytes += picture.bytes
    if pictureBytes > limit / 4 * 3 {
      // Some at once, for each time all are looked at.
      for (old, kept) in pictures.sorted(by: { $0.value.used < $1.value.used }) where pictureBytes > limit / 4 * 3 - limit / 50 && old != name {
        pictures[old] = nil
        pictureBytes -= kept.picture.bytes
      }
    }
    return picture
  }
  private func kept(_ tick: Int) -> WaterPicture? {
    guard let picture = pictures[names[tick]]?.picture else { return nil }
    uses += 1
    pictures[names[tick]]!.used = uses
    return picture
  }
  private func lately(_ tick: Int, _ most: Int) -> (tick: Int, picture: WaterPicture)? {
    for t in stride(from: tick - 1, through: max(isRight && at <= tick ? at + 1 : 0, tick - most), by: -1) { if let picture = kept(t) { return (t, picture) } }
    return nil
  }
  private func put(_ done: [WaterPush], _ name: AirName) {
    pushes[name] = done
    // Hours of trying things out.
    if pushes.count > 200_000 {
      let needed = Set(names)
      pushes = pushes.filter { needed.contains($0.key) }
    }
  }
  /// Those of other timelines go first, then every second one, so that a long timeline has them further apart.
  private func keep() throws {
    guard isRight, at > 0, moments[name] == nil else { return }
    let moment = try solver.save()
    guard moment.bytes <= limit / 4 else { return }
    moments[name] = (moment, at)
    momentBytes += moment.bytes
    while momentBytes > limit / 4 {
      let line = moments.filter { $1.tick < names.count && names[$1.tick] == $0 }.sorted { $0.value.tick < $1.value.tick }
      var gone = moments.first { kept in !line.contains { $0.key == kept.key } }?.key
      if gone == nil {
        gone = line.indices.filter { line[$0].key != name }.min { a, b in
          func gap(_ i: Int) -> Int { (i + 1 < line.count ? line[i + 1].value.tick : .max / 2) - (i > 0 ? line[i - 1].value.tick : 0) }
          return (gap(a), a) < (gap(b), b)
        }.map { line[$0].key }
      }
      guard let gone, let old = moments.removeValue(forKey: gone) else { break }
      momentBytes -= old.moment.bytes
    }
  }
  /// Whether the picture of a tick is in memory.
  public func isKept(_ tick: Int) -> Bool { names.indices.contains(tick) && pictures[names[tick]] != nil }
  /// How many ticks of the timeline have a picture in memory.
  public func kept(to tick: Int) -> Int { names.prefix(tick + 1).count { pictures[$0] != nil } }
  /// What tells the water at a tick from any other. Nil where nobody has asked for that tick yet.
  public func name(at tick: Int) -> AirName? { names.indices.contains(tick) ? names[tick] : nil }
  /// Lets go of all but what is shown.
  public func clear() {
    (pictures, moments, passed, pictureBytes, momentBytes) = ([:], [:], [], 0, 0)
  }
  public func finish() throws { try mending { try solver.finish() } }

  // MARK: When macOS stops the GPU

  /// Does something again as often as the GPU was stopped meanwhile.
  private func mending<T>(_ work: () throws -> T) throws -> T {
    while true {
      if solver.stopReason != nil { try mend() }
      do { return try work() } catch where solver.stopReason != nil {}
    }
  }
  /// Goes on with another solver from the last moment that the GPU got done. Not when it was stopped at the same tick again and again.
  private func mend() throws {
    let reason = solver.stopReason ?? ""
    stop = (at, at > stop.tick ? 1 : stop.times + 1)
    guard stop.times < Self.tries else {
      stop = (-1, 0)
      throw EffectError("\(reason) That was \(Self.tries) times at the same moment of an effect. Larger cells are less work for it. If they do not help, restart the Mac.")
    }
    for (name, kept) in pictures where !kept.picture.isWhole {
      pictures[name] = nil
      pictureBytes -= kept.picture.bytes
    }
    for (name, kept) in moments where !kept.moment.isWhole {
      moments[name] = nil
      momentBytes -= kept.moment.bytes
    }
    passed.removeAll { !$0.picture.isWhole }
    if shown?.picture.isWhole == false { shown = nil }
    // Without a pause all tries could fall into one stop.
    Thread.sleep(forTimeInterval: 0.05)
    solver = try WaterSolver(box, spray: spray, on: device)
    solver.splash = splash
    try solver.restore(start)
    (at, name) = (0, names[0])
  }
}
