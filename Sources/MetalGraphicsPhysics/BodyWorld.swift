import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import simd

/// What works out solid bodies along a timeline: `RigidWorld`, or `BodyWorld`, which takes many more of them.
public protocol SolidWorld: AnyObject {
  /// Another one whenever what comes after some tick may be different.
  var version: UUID { get }
  /// Bodies, with those that stand for a group that is held together after all others.
  var count: Int { get }
  var duration: Int { get }
  /// The groups that are held together.
  var bonds: [UUID] { get }
  /// The last tick that was worked out.
  var through: Int { get }
  /// The last tick that has pushes of `push`, or −1.
  var pushed: Int { get }
  /// What a body weighs in kilograms, and how hard it is to turn around its own axes in kg·m². Nil for what stands.
  func weight(of body: Int) -> (mass: Float, inertia: SIMD3<Float>)?
  func poseBuffer(at tick: Int) throws -> RigidPoseBuffer
  func body(_ index: Int, at tick: Int) throws -> RigidPose
  func evaluate(at tick: Int) throws -> RigidFrame
  /// The tick from which a group is no longer held together, as far as it has been worked out.
  func broken(_ group: UUID) -> Int?
  /// Pushes that are found from where bodies are at a tick.
  func control(at tick: Int, reading indices: [Int], _ compute: ([RigidPose]) throws -> [(body: Int, event: RigidImpulse)]) throws
  /// How much faster bodies go, in m/s, and turn, in 1/s around the axes of the world, by something that is worked out beside this world, tick by tick in step with it, as water is.
  func push(at tick: Int, _ pushes: [(body: Int, velocity: SIMD3<Float>, spin: SIMD3<Float>)]) throws
  /// Works out the whole timeline.
  func prepare() throws
  /// Goes towards a tick for at most some seconds, and says to which it got: this one, or an earlier one whose poses are there. For whoever draws while it works on.
  func advance(to tick: Int, within seconds: Double) throws -> Int
  /// Numbers for whoever asks how it does.
  var retries: Int { get }
  var submissions: Int { get }
  var dispatches: Int { get }
  var allocatedBytes: Int { get }
  var waitMilliseconds: Double { get }
}
extension RigidWorld: SolidWorld {
  /// It is always waited for.
  public func advance(to tick: Int, within seconds: Double) throws -> Int { min(tick, duration) }
}

/// How a scene's solid bodies are worked out by `BodyWorld`.
public struct BodySettings: Codable, Equatable, Hashable, Sendable {
  /// How many small steps each tick has: one of `BodyWorld.choices`. More of them carry heavy things on light ones, and take longer.
  public var steps: Int
  /// Whether things are met as they are shown: the copies that operations put on a thing are bodies when what they are copies of is one, and a mesh whose settings leave its form open is met by its
  /// own. None in scenes saved before that could be: there copies stand as if nothing were there, and such a mesh is its box.
  public var asShown: Bool?
  /// Whether all joints that hang together are solved at once, so that a chain bears what it should and its last link does not lag behind. None in scenes saved before that could be: there they are
  /// solved one after the other, and what is new about them (`RigidJoint.needsLinks`) is refused.
  public var linked: Bool?
  public init(steps: Int = 4, asShown: Bool? = true, linked: Bool? = true) { (self.steps, self.asShown, self.linked) = (steps, asShown, linked) }
  public var isValid: Bool { BodyWorld.choices.contains(steps) }
}

/// A joint among bodies: which of them has it in its settings, and which one of its joints it is.
public struct BodyJoint: Hashable, Sendable {
  public let body, index: Int
  public init(_ body: Int, _ index: Int = 0) { (self.body, self.index) = (body, index) }
}

/// Where something that moves by itself is at a tick: a thing with keys, a part of a machine, a limb.
public struct BodyPlace: Equatable, Sendable {
  public var position: SIMD3<Float>, rotation: simd_quatf
  /// It got here without having been between here and where it was a tick ago, as a walk does that begins again: then it pushes nothing on the way.
  public var jumps: Bool
  public init(_ position: SIMD3<Float>, _ rotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), jumps: Bool = false) {
    (self.position, self.rotation, self.jumps) = (position, rotation, jumps)
  }
  /// For what is not there at a tick: far below all else. It pushes nothing on the way there, and nothing when it comes back.
  public static let away = BodyPlace([0, -50_000, 0], jumps: true)
  fileprivate var isValid: Bool { length(position) < 1e6 && abs(length(rotation.vector) - 1) < 0.001 }
}

/// Solid bodies along a timeline, up to 65,536 of them, worked out on the GPU (docs/Physics.md ▸ Many bodies).
///
/// The same bodies and pushes come out the same, bit for bit, whether a tick is reached by playing on, by jumping or in another run. It keeps where they were at the last ticks, of a few bodies
/// those of the whole timeline, and all that a tick begins with twice a second: a jump back to an older tick begins at the last of those before it.
///
/// Use it from one thread at a time.
public final class BodyWorld: SolidWorld {
  /// The most bodies, with those that stand for a group.
  public static let most = BodyInput.most
  /// The most ticks: ten minutes.
  public static let longest = RigidWorld.longest
  /// How many small steps a tick can have.
  public static let choices = [4, 8, 16]

  public private(set) var version = UUID()
  public let count, duration: Int
  public let bonds: [UUID]
  public private(set) var through = 0, pushed = -1, retries = 0
  public private(set) var waitMilliseconds = 0.0
  public var submissions: Int { solver.submissions }
  public var dispatches: Int { solver.dispatches }
  public var allocatedBytes: Int {
    let poses = slices.count + idle.count
    return solver.bytes + solver.slice * poses + keptBytes + (before?.allocatedBytes ?? 0)
  }
  /// Small steps in a tick.
  public var steps: Int { solver.steps }
  /// The bodies that move by themselves. They push what is loose, and nothing pushes them back.
  public let driven: [Int]
  /// Where they are at a tick from the first one on, in the order of `driven`: nil when that is not known yet and nobody `waits` for it. A tick has to get the same answer every time. When it
  /// no longer does, call `changed(after:)`.
  public var places: ((_ tick: Int, _ waits: Bool) throws -> [BodyPlace]?)?
  /// What has a solver of its own and goes in step with this world, tick by tick: nothing is given to the GPU before both have done all that comes before it.
  public let guests: [BodyGuest]
  /// How long the GPU took for a tick lately, in milliseconds.
  public private(set) var tickMilliseconds = 0.0

  private let input: BodyInput
  private let solver: BodySolver
  /// How many slices stay to go back to.
  private let recent: Int
  /// What they may take, in bytes, and what the smallest takes.
  private static let mostSlices = 256 << 20, page = 16 << 10
  private var slices = [Int: BodySlice](), idle = [BodySlice]()
  /// The tick that the GPU has got to, as far as is known, and the last that it was given.
  private var done = 0, sent = 0
  private var pieces = [(piece: BodySolver.Piece, first: Int)]()
  /// What each tick told, from the first one on.
  private var told = [BodySolver.Numbers]()
  /// All that some ticks begin with, by tick. There are no gaps of more than `gap` ticks but where the timeline has not been yet.
  private var kept = [(tick: Int, state: BodySolver.State)](), gap = BodyWorld.firstGap
  static let firstGap = 60
  /// What the kept states may take, in bytes.
  private static let mostKept = 400 << 20
  private var keptBytes: Int { kept.reduce(0) { $0 + $1.state.bytes } }
  /// What pushes in each tick, one for each body, in the order of their numbers, and beside that what `push` was told.
  private var pushes: [Int: [BodyPush]], floats = [Int: [BodyPush]]()
  /// Where those that move by themselves begin, and where they were at the last tick that was given.
  private let begins: [BodyPlace]
  private var led: (tick: Int, places: [BodyPlace])?
  /// What hangs on those and on nothing else, and the last tick after which some of it goes elsewhere at once with them: that has to be done before.
  private let trains: [BodyTrain]
  private var jumping: Int?
  /// Which tick the guests were last put into, and how they went there.
  private var seated: (tick: Int, motions: [BodyMotion])?
  /// What their own solvers push them with in the tick after each, as far as they have got.
  private var owns = [[BodyGuest.Own]]()
  /// What they push others with by themselves in the tick after each, as far as they were asked.
  private var shoves = [[BodyPush]]()
  private let gravity: SIMD3<Float>
  /// The groups that no longer hold in the tick after this one.
  private var frees = [Int: [Int]]()
  /// The ties that no longer hold in the tick after this one, and how often that was given because of them.
  private var cuts = [Int: [Int]](), tries = [Int: Int]()
  /// How often the small steps of the tick after this one are cut in four, for in longer ones cloth went through itself.
  private var finer = [Int: Int]()
  /// What hangs together by ties from the tick after this one on, and how that comes about. The first is what does at the beginning.
  private var hung: [(tick: Int, wholes: BodyWholes, moves: [BodyWholes.Move])]
  /// The joints that gave way, by their number, with the tick from which each no longer holds.
  private var torn = [Int: Int]()
  /// The tick that was asked for last.
  private var asked = 0
  /// How many ticks the cloths get before the first one (`BodyCloth.settles`), and the world in which they do, or in which they are only blown up, until that is done.
  public let settles: Int
  private var before: BodyWorld?
  /// How often macOS stopped the GPU since the last tick that was done.
  private var stops = 0
  private var failure: (any Error)?

  /// `ties` hold bodies together until they bear too much, but none that a joint or a group has. `driven` are the bodies that move by themselves, those without a mass that `places` tells the ways
  /// of; at tick 0 they are where they are given here. `guests` are made of bodies too and have a solver of their own. `cloths` lie, hang and fly among them. `linked` solves all joints that hang
  /// together at once (`BodySettings.linked`).
  /// `device` is the GPU of this Mac when there is none.
  public convenience init(_ bodies: [RigidBody], ties: [BodyTie] = [], gravity: SIMD3<Float> = [0, -9.81, 0], duration: Int = 720, steps: Int = 4, driven: [Int] = [], guests: [BodyGuest] = [],
                          cloths: [BodyCloth] = [], linked: Bool = true, on device: (any MTLDevice)? = nil) throws {
    try self.init(bodies, ties, gravity, duration, steps, driven, guests, cloths, linked, device, settles: cloths.map(\.settles).max() ?? 0)
    before = try Self.before(bodies, cloths, settles, gravity, steps, linked, solver.device)
  }
  private init(_ bodies: [RigidBody], _ ties: [BodyTie], _ gravity: SIMD3<Float>, _ duration: Int, _ steps: Int, _ driven: [Int], _ guests: [BodyGuest], _ cloths: [BodyCloth], _ linked: Bool,
               _ device: (any MTLDevice)?, settles: Int = 0, first: Int = 0) throws {
    guard (1...Self.longest).contains(duration), Self.choices.contains(steps), length(gravity) < 10000, Set(driven).count == driven.count,
          driven.allSatisfy({ bodies.indices.contains($0) && bodies[$0].settings.mass == 0 && bodies[$0].shape != .plane }) else { throw ComputeError.invalidBatch }
    (self.driven, begins, self.guests) = (driven, driven.map { BodyPlace(bodies[$0].position, bodies[$0].rotation) }, guests)
    guard let device = device ?? MTLCreateSystemDefaultDevice() else { throw ComputeError.unavailable }
    input = try BodyInput(bodies, ties: ties, guests: guests, cloths: cloths, linked: linked, steps: steps)
    hung = input.wholes.map { [(-1, $0, [])] } ?? []
    (count, self.duration, bonds, pushes) = (input.count, duration, input.bonds, input.pushes)
    (self.gravity, owns) = (gravity, [guests.map { _ in .init() }])
    solver = try BodySolver(input, gravity: gravity, steps: steps, first: first, on: device)
    self.settles = settles
    trains = BodyTrain.all(bodies, ties: ties, cloths: cloths, driven: driven)
    recent = min(max(8, Self.mostSlices / max(solver.slice, Self.page)), duration + 1)
    kept = [(0, try solver.start())]
    told = [BodySolver.Numbers()]
    try load(kept[0])
  }
  /// The world before the first tick, if there is anything to do in it: all bodies stand there as they are given. First whatever is to be blown up is, all else held, while nothing weighs anything and no
  /// wind blows. Then those cloths move that get some ticks for that, in a world of their own.
  private static func before(_ bodies: [RigidBody], _ cloths: [BodyCloth], _ settles: Int, _ gravity: SIMD3<Float>, _ steps: Int, _ linked: Bool, _ device: any MTLDevice) throws -> BodyWorld? {
    let blows = cloths.filter { $0.gas != nil }.map { GasInput.ticks($0.size) }.max()
    guard settles > 0 || blows != nil else { return nil }
    let still = bodies.map { body in
      var settings = RigidSettings(mass: 0)
      (settings.friction, settings.group, settings.mask) = (body.settings.friction, body.settings.group, body.settings.mask)
      return RigidBody(id: body.id, shape: body.shape, position: body.position, rotation: body.rotation, settings: settings)
    }
    func world(_ ticks: Int, _ gravity: SIMD3<Float>, _ what: (BodyCloth) -> BodyCloth.Before) throws -> BodyWorld {
      let all = cloths.map { cloth in
        var cloth = cloth
        cloth.before = what(cloth)
        if cloth.before == .stands { cloth.pins = (cloth.filling?.nodes.indices ?? cloth.points.indices).map { ClothPin($0) } }
        if case .blows = cloth.before { (cloth.speeds, cloth.settings.wind) = (nil, .zero) }
        return cloth
      }
      return try BodyWorld(still, [], gravity, ticks, steps, [], [], all, linked, device, first: -ticks)
    }
    let first = try blows.map { ticks in try world(ticks, .zero) { $0.gas == nil ? .stands : .blows(seconds: Float(ticks) * BodySolver.tick) } }
    guard settles > 0 else { return first }
    let all = try world(settles, gravity) { $0.settles > 0 ? .settles : .stands }
    all.before = first
    return all
  }
  /// Whether these bodies can be worked out, without doing so: throws what the initializer would.
  public static func validate(_ bodies: [RigidBody], ties: [BodyTie] = [], cloths: [BodyCloth] = [], linked: Bool = true) throws { _ = try BodyInput(bodies, ties: ties, cloths: cloths, linked: linked) }

  // MARK: What it is asked

  public func poseBuffer(at tick: Int) throws -> RigidPoseBuffer {
    let slice = try slice(at: tick)
    return RigidPoseBuffer(version: version, tick: tick, count: count, offset: 0, memory: slice.memory)
  }
  public func body(_ index: Int, at tick: Int) throws -> RigidPose {
    guard (0..<count).contains(index) else { throw ComputeError.invalidBatch }
    return pose(try slice(at: tick), index)
  }
  public func evaluate(at tick: Int) throws -> RigidFrame {
    let slice = try slice(at: tick), n = told[tick]
    return RigidFrame(version: version, tick: tick, pairs: Int(n.pairs), points: Int(n.points), penetration: Float(bitPattern: n.deepest), jointError: Float(bitPattern: n.error), bodies: (0..<count).map { pose(slice, $0) })
  }
  /// How large all that is kept of a tick is, in bytes.
  var slice: Int { solver.slice }
  /// What the shaders counted in a tick that was worked out.
  func numbers(at tick: Int) -> BodySolver.Numbers { told[tick] }
  public func weight(of body: Int) -> (mass: Float, inertia: SIMD3<Float>)? {
    guard (0..<count).contains(body) else { return nil }
    let light = input.dims[body].w, turning = input.dims[count + body]
    return light > 0 ? (1 / light, 1 / R3(turning.x, turning.y, turning.z)) : nil
  }
  public func broken(_ group: UUID) -> Int? {
    guard let k = bonds.firstIndex(of: group) else { return nil }
    return frees.first { $0.value.contains(k) }.map { $0.key + 1 }
  }
  /// The ties that gave way, as far as that has been worked out, each with the tick from which it no longer holds.
  public var snapped: [Int: Int] {
    var all = [Int: Int]()
    for (tick, ties) in cuts { for t in ties { all[t] = tick + 1 } }
    return all
  }
  /// The joints that gave way (`RigidJoint.snapsAt`), as far as that has been worked out, each with the tick from which it no longer holds.
  public var parted: [BodyJoint: Int] {
    guard let links = input.links else { return [:] }
    return Dictionary(uniqueKeysWithValues: torn.map { (links.owners[$0.key], $0.value) })
  }
  public func prepare() throws { try reach(duration) }
  public func advance(to tick: Int, within seconds: Double) throws -> Int {
    guard tick >= 0 else { throw ComputeError.invalidBatch }
    if let failure { throw failure }
    let tick = min(tick, duration), start = DispatchTime.now().uptimeNanoseconds
    asked = tick
    guard try settle(within: seconds) else { return 0 }
    if slices[tick] != nil, tick <= done || tick > sent { return tick }
    if tick <= done { try goBack(to: tick) }
    while true {
      try goAhead(to: tick)
      guard done < tick, Double(DispatchTime.now().uptimeNanoseconds - start) < seconds * 1e9 else { break }
      Thread.sleep(forTimeInterval: 1e-4)
    }
    waitMilliseconds += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    return min(tick, done)
  }
  /// Gives work to the GPU as far as `tick`, as much as it takes without waiting.
  public func goAhead(to tick: Int) throws {
    if let failure { throw failure }
    guard try settle(within: 0) else { return }
    let tick = min(tick, duration)
    // No more than that at once, for there are GPUs whose queue only takes work when it has done some (docs/Physics.md ▸ On other GPUs).
    for _ in 0..<BodySolver.ahead {
      while let next = pieces.first, solver.isOver(next.piece) { try hear() }
      guard done < tick, sent < tick, pieces.count < BodySolver.ahead, !hasToWait, try send(to: tick, waits: false) else { return }
    }
  }

  public func control(at tick: Int, reading indices: [Int], _ compute: ([RigidPose]) throws -> [(body: Int, event: RigidImpulse)]) throws {
    guard (0..<duration).contains(tick), indices.allSatisfy({ (0..<count).contains($0) }) else { throw ComputeError.invalidBatch }
    let slice = try slice(at: tick), batch = try compute(indices.map { pose(slice, $0) })
    guard !batch.isEmpty else { return }
    var new = [Int: [BodyPush]]()
    for (i, event) in batch {
      guard (0..<count).contains(i), input.dims[i].w != 0, (tick..<duration).contains(event.tick), length(event.impulse) < 1e6, length(event.lever) < 1e5 else { throw ComputeError.invalidBatch }
      var push = BodyPush(i)
      push.impulse += R4(event.impulse, 0)
      push.turn += R4(cross(event.lever, event.impulse), 0)
      new[event.tick, default: []].append(push)
    }
    // What came after it is another way now.
    try forget(after: tick)
    for (tick, list) in new { pushes[tick] = Self.join(pushes[tick] ?? [], list) }
    version = UUID()
  }
  public func push(at tick: Int, _ pushes: [(body: Int, velocity: SIMD3<Float>, spin: SIMD3<Float>)]) throws {
    if let failure { throw failure }
    guard tick > pushed, (0..<duration).contains(tick), sent <= tick, through <= tick else { throw ComputeError.invalidBatch }
    var new = [BodyPush]()
    for (i, velocity, spin) in pushes where velocity != .zero || spin != .zero {
      guard let weight = weight(of: i) else { continue }
      guard weight.mass * length(velocity) < 1e6, weight.inertia.max() * length(spin) < 1e6 else { throw ComputeError.invalidBatch }
      var push = BodyPush(i)
      (push.speed, push.spin) = (R4(velocity, 0), R4(spin, 0))
      new.append(push)
    }
    pushed = tick
    if !new.isEmpty { floats[tick] = new }
  }
  /// What moves by itself goes another way after a tick than `places` said so far.
  public func changed(after tick: Int) throws {
    guard (0...duration).contains(tick) else { throw ComputeError.invalidBatch }
    if let failure { throw failure }
    led = nil
    try forget(after: tick)
    // What water did after it is no longer so either.
    floats = floats.filter { $0.key <= tick }
    pushed = min(pushed, tick)
    version = UUID()
  }
  /// One for each body, in the order of their numbers: what pushes a body twice pushes it once by as much.
  private static func join(_ a: [BodyPush], _ b: [BodyPush]) -> [BodyPush] {
    if b.isEmpty { return a }
    var all = [Int: BodyPush]()
    for p in a + b {
      guard var one = all[p.body] else { all[p.body] = p; continue }
      one.impulse += R4(p.impulse.x, p.impulse.y, p.impulse.z, 0)
      one.turn += p.turn
      one.speed += p.speed
      one.spin += p.spin
      all[p.body] = one
    }
    return all.values.sorted { $0.body < $1.body }
  }
  private func pose(_ slice: BodySlice, _ i: Int) -> RigidPose {
    let p = slice.memory.contents.assumingMemoryBound(to: R4.self)
    func xyz(_ v: R4) -> R3 { R3(v.x, v.y, v.z) }
    return RigidPose(position: xyz(p[i]), velocity: xyz(p[2 * count + i]), angular: xyz(p[3 * count + i]), rotation: simd_quatf(vector: p[count + i]), isHeld: p[i].w < 0)
  }

  /// Whether what comes before the first tick is worked out.
  public var isSettled: Bool { before == nil }
  /// Where the points of a cloth have got to so far before the first tick, for whoever does not wait until that is there. Nil once it is.
  public func settling(_ cloth: Int) throws -> [SIMD3<Float>]? { try before.map { try $0.settling(cloth) ?? $0.points(of: cloth, at: $0.done) } }
  /// Where the points of a cloth are at a tick, in the order in which they were given.
  public func points(of cloth: Int, at tick: Int) throws -> [SIMD3<Float>] { try read(cloth, tick, \.place) }
  /// How fast they are, in m/s.
  public func speeds(of cloth: Int, at tick: Int) throws -> [SIMD3<Float>] { try read(cloth, tick, \.speed) }
  /// Where the nodes are that a cloth is filled with at a tick, in the order in which they were given.
  public func nodes(of cloth: Int, at tick: Int) throws -> [SIMD3<Float>] { try read(nodes: cloth, tick, \.place) }
  /// Where they have got to so far before the first tick, as `settling` has it for the points.
  public func settlingNodes(_ cloth: Int) throws -> [SIMD3<Float>]? { try before.map { try $0.settlingNodes(cloth) ?? $0.nodes(of: cloth, at: $0.done) } }
  /// How much room the gas in a cloth has at a tick, in m³, and how much harder it pushes there than the air outside, in Pa. Nil for one that is not blown up.
  public func gas(of cloth: Int, at tick: Int) throws -> (room: Float, pressure: Float)? {
    guard let all = input.cloth, all.cloths.indices.contains(cloth) else { throw ComputeError.invalidBatch }
    let one = all.cloths[cloth]
    guard let k = one.blown, let gas = one.gas else { return nil }
    let slice = try slice(at: tick), told = solver.clothed!.gas!.told[k]
    return withExtendedLifetime(slice) {
      let rows = UnsafeRawPointer(slice.memory.contents + 64 * count).assumingMemoryBound(to: ClothInput.Point.self), room = all.room(of: one) { rows[$0] }
      return (room, one.isBlowing ? gas.pressure : told.pressure(room))
    }
  }
  /// How often cloth goes through itself or through another one at a tick, all of it together.
  public func crossings(at tick: Int) throws -> Int {
    _ = try slice(at: tick)
    return Int(told[tick].tangles)
  }
  /// Whether the triangles of a cloth are too small for how stiff and how light it is: then it gives more than its settings say.
  public func isSofter(_ cloth: Int) -> Bool { input.cloth?.cloths[cloth].isSofter ?? false }
  /// What the points of a cloth lie on at a tick, for whoever draws it: the way out of that, and how near they are to it, from 0 for not at all to 1.
  public func lying(_ cloth: Int, at tick: Int) throws -> [SIMD4<Float>] {
    try read(cloth, tick) { all, slice, i in
      let bits = (slice + ClothRoom.bytes(all).lies).load(fromByteOffset: 4 * i, as: UInt32.self)
      guard bits >> 24 > 0 else { return .zero }
      let p = SIMD2(Float(bits & 0xfff), Float(bits >> 12 & 0xfff)) / 4095 * 2 - 1, z = 1 - abs(p.x) - abs(p.y)
      let way = z >= 0 ? SIMD3(p.x, p.y, z) : SIMD3((1 - abs(p.y)) * (p.x >= 0 ? 1 : -1), (1 - abs(p.x)) * (p.y >= 0 ? 1 : -1), z)
      return SIMD4(way / length(way), Float(bits >> 24) / 255)
    }
  }
  private func read(nodes cloth: Int, _ tick: Int, _ what: (ClothInput.Point) -> SIMD3<Float>) throws -> [SIMD3<Float>] {
    guard let all = input.cloth, all.cloths.indices.contains(cloth), let body = all.cloths[cloth].soft.map({ all.soft!.bodies[$0] }) else { throw ComputeError.invalidBatch }
    let slice = try slice(at: tick)
    return withExtendedLifetime(slice) {
      let rows = UnsafeRawPointer(slice.memory.contents + 64 * count + ClothRoom.bytes(all).nodes).assumingMemoryBound(to: ClothInput.Point.self)
      return body.nodes.map { what(rows[$0]) }
    }
  }
  private func read(_ cloth: Int, _ tick: Int, _ what: (ClothInput.Point) -> SIMD3<Float>) throws -> [SIMD3<Float>] {
    try read(cloth, tick) { _, slice, i in what(slice.load(fromByteOffset: MemoryLayout<ClothInput.Point>.stride * i, as: ClothInput.Point.self)) }
  }
  private func read<T>(_ cloth: Int, _ tick: Int, _ what: (_ all: ClothInput, _ slice: UnsafeRawPointer, _ point: Int) -> T) throws -> [T] {
    guard let all = input.cloth, all.cloths.indices.contains(cloth) else { throw ComputeError.invalidBatch }
    let slice = try slice(at: tick)
    return withExtendedLifetime(slice) {
      let rows = UnsafeRawPointer(slice.memory.contents + 64 * count)
      return all.cloths[cloth].numbers.map { what(all, rows, $0) }
    }
  }

  // MARK: Along the timeline

  private func slice(at tick: Int) throws -> BodySlice {
    guard (0...duration).contains(tick) else { throw ComputeError.invalidBatch }
    if let failure { throw failure }
    asked = tick
    try settle()
    // What the GPU is still at is not there yet.
    if let known = slices[tick], tick <= done || tick > sent { return known }
    if tick <= done { try goBack(to: tick) }
    try reach(tick)
    return slices[tick]!
  }
  private func reach(_ tick: Int) throws {
    if let failure { throw failure }
    try settle()
    let start = DispatchTime.now().uptimeNanoseconds
    defer { waitMilliseconds += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
    while done < tick {
      guard sent < tick, pieces.count < BodySolver.ahead, !hasToWait else { try hear(); continue }
      // Whoever is waited for has to know where it is.
      guard try send(to: tick, waits: true) || hasToWait else { throw ComputeError.invalidBatch }
    }
  }
  /// Works out what comes before the first tick, all of it or for some seconds, and says whether that is done. What the cloths are like by then is how they begin.
  @discardableResult private func settle(within seconds: Double? = nil) throws -> Bool {
    guard let before else { return true }
    do {
      if let seconds {
        guard try before.advance(to: before.duration, within: seconds) == before.duration else { return false }
      } else { try before.reach(before.duration) }
      let slice = try before.slice(at: before.duration)
      withExtendedLifetime(slice) { solver.begin(after: before.solver, UnsafeRawPointer(slice.memory.contents + 64 * before.count), &kept[0].state) }
      self.before = nil
      try load(kept[0])
    } catch {
      failure = failure ?? error
      throw error
    }
    return true
  }
  /// Goes back to the last kept state that is not after `tick`.
  private func goBack(to tick: Int) throws {
    while !pieces.isEmpty { try hear() }
    try load(kept.last { $0.tick <= tick }!)
  }
  /// Begins with a kept state, while nothing is on its way.
  private func load(_ from: (tick: Int, state: BodySolver.State)) throws {
    while true {
      do {
        let slice = try room()
        try solver.load(from.state, slice)
        if let old = slices.updateValue(slice, forKey: from.tick) { idle.append(old) }
        (done, sent, seated) = (from.tick, from.tick, nil)
        return
      } catch { try stopped(error) }
    }
  }
  /// Everything after a tick is no longer so.
  private func forget(after tick: Int) throws {
    while !pieces.isEmpty { try hear() }
    for t in slices.keys where t > tick { idle.append(slices.removeValue(forKey: t)!) }
    kept.removeAll { $0.tick > tick }
    frees = frees.filter { $0.key < tick }
    (cuts, tries, finer) = (cuts.filter { $0.key < tick }, tries.filter { $0.key < tick }, finer.filter { $0.key < tick })
    hung.removeAll { $0.tick >= tick }
    // One that gives way does so at the end of a tick.
    torn = torn.filter { $0.value <= tick + 1 }
    through = min(through, tick)
    for guest in guests { try guest.solver.forget(after: tick) }
    // One that begins another way, as with more speed, does so at the first tick already.
    seated = nil
    owns.removeLast(max(0, owns.count - 1 - tick))
    shoves.removeLast(max(0, shoves.count - tick))
    if done > tick { try load(kept.last!) }
  }

  /// Puts the guests where their own solvers have them at a tick, while nothing is on its way.
  private func seat(_ tick: Int) throws {
    guard !guests.isEmpty, seated?.tick != tick else { return }
    var poses = [(body: Int, pose: RigidPose)](), motions = [BodyMotion]()
    for (guest, c) in zip(guests, input.guests) {
      let now = try guest.solver.motion(at: tick), place = R3(now.place), turn = simd_quatf(vector: R4(now.turn.normalized.vector)), v = R3(now.speed), w = R3(now.spin)
      guard length(place) < 1e6, abs(length(turn.vector) - 1) < 0.001, length(v) < 1e5, length(w) < 1e5 else { throw ComputeError.failed("Non-finite rigid pose or world bounds exceeded.") }
      poses.append((c, RigidPose(position: place, velocity: v, angular: w, rotation: turn, isHeld: false)))
      for i in guest.bodies {
        let at = input.dims[2 * count + i], r = turn.act(R3(at.x, at.y, at.z)), own = simd_quatf(vector: input.dims[3 * count + i])
        poses.append((i, RigidPose(position: place + r, velocity: v + cross(w, r), angular: w, rotation: (turn * own).normalized, isHeld: true)))
      }
      // As the shaders have it.
      motions.append(BodyMotion(poses[poses.count - 1 - guest.bodies.count].pose))
    }
    slices[tick]!.write(poses, of: count)
    seated = (tick, motions)
  }
  /// What the guests push others with by themselves in the tick after `tick`, as a car does with its wheels, while nothing is on its way.
  private func shove(_ tick: Int) throws -> [BodyPush] {
    guard !guests.isEmpty else { return [] }
    if tick < shoves.count { return shoves[tick] }
    let pull = length(gravity), rows = UnsafePointer(slices[tick]!.memory.contents.assumingMemoryBound(to: R4.self))
    let search = BodySearch(input: input, rows: rows, wholes: hung.last { $0.tick <= tick }?.wholes, up: pull > 0 ? SIMD3<Double>(-gravity / pull) : [0, 1, 0])
    var all = [BodyPush]()
    for guest in guests {
      let reaches = try guest.solver.reaches(at: tick), near = reaches.isEmpty ? [] : search.near(reaches, but: guest.passes.union(guest.bodies))
      guard !near.isEmpty else { continue }
      all = Self.join(all, try guest.solver.pushes(from: tick, near: near).map { s in
        guard near.contains(where: { $0.body == s.body }), length(s.impulse) < 1e6, length(s.twist) < 1e6 else { throw ComputeError.invalidBatch }
        var push = BodyPush(s.body)
        push.impulse += R4(R3(s.impulse), 0)
        push.turn = R4(R3(s.twist), 0)
        return push
      })
    }
    shoves.append(all)
    return all
  }
  /// The guests go through the tick too that was done last, with what it did to them.
  private func take() throws {
    guard !guests.isEmpty, let from = seated, from.tick == done - 1 else { return }
    let blows = guests.enumerated().map { k, guest in guest.blow(from: from.motions[k], to: BodyMotion(pose(slices[done]!, input.guests.lowerBound + k)), owns[from.tick][k], steps: steps) }
    for (guest, blow) in zip(guests, blows) { try guest.solver.go(from: from.tick, with: blow) }
    try seat(done)
    if owns.count == done { owns.append(guests.indices.map { guests[$0].own(from: from.motions[$0], to: seated!.motions[$0], blows[$0]) }) }
  }

  /// How those go in the tick after `tick` that move by themselves, or nil when that is not known yet, and what hangs only on some that are elsewhere at once.
  private func leads(_ tick: Int, waits: Bool) throws -> (all: [BodyLead], from: [BodyPlace], to: [BodyPlace], jumps: [BodyTrain])? {
    guard !driven.isEmpty, let places else { return ([], [], [], []) }
    func there(_ tick: Int) throws -> [BodyPlace]? {
      if tick == 0 { return begins }
      if let led, led.tick == tick { return led.places }
      guard let all = try places(tick, waits) else { return nil }
      guard all.count == driven.count, all.allSatisfy(\.isValid) else { throw ComputeError.invalidBatch }
      return all
    }
    guard let from = try there(tick), let to = try there(tick + 1) else { return nil }
    led = (tick + 1, to)
    // One that comes from nowhere brings nothing along.
    let jumps = trains.filter { $0.holders.allSatisfy { to[$0].jumps && from[$0] != .away && to[$0] != .away } }
    return (driven.indices.map { BodyLead(driven[$0], from: from[$0], to: to[$0]) }, from, to, jumps)
  }
  /// Whether ties gave way in the last ticks: then more of them are likely to in the next one, and all that is given after that is given for nothing.
  private var isBreaking: Bool { (max(0, done - 2)...done).contains { tries[$0] != nil } }
  /// Whether the next tick has to wait for those before it: there are guests, ties are giving way, something goes elsewhere at once, or other bodies hang together in it than the GPU knows of. That it
  /// can only be told when it has done all that it was given.
  private var hasToWait: Bool {
    guard !pieces.isEmpty else { return false }
    guard guests.isEmpty, jumping != sent else { return true }
    guard let next = hung.last(where: { $0.tick <= sent }) else { return false }
    return isBreaking || !solver.hangs(next.wholes)
  }
  /// Gives the GPU the next ticks: as many as it works out in a few milliseconds, so that a picture does not wait for long, and none after a tick whose state is kept. False when there were
  /// none to give, for what moves by itself is not that far yet and nobody `waits` for it.
  private func send(to tick: Int, waits: Bool) throws -> Bool {
    let each = isBreaking || !guests.isEmpty ? 1 : tickMilliseconds > 0 ? min(max(1, Int(8 / tickMilliseconds)), 60) : 2, next = (sent / gap + 1) * gap, first = sent
    var orders = [BodySolver.Order](), moved: BodySlice?
    let hang = hung.last { $0.tick <= first }
    if let hang { solver.hang(hang.wholes) }
    try seat(first)
    let holds = guests.isEmpty ? [] : Self.join(zip(input.guests, owns[first]).map { $1.push($0, against: gravity) }, try shove(first))
    for t in sent..<min(tick, sent + each, next) {
      // From there on other bodies hang together.
      if t > first, cuts[t] != nil { break }
      guard let leads = try leads(t, waits: waits) else { break }
      if !leads.jumps.isEmpty {
        jumping = t
        guard t == first, pieces.isEmpty else { break }
        // It begins that tick where it goes to, and the one before ends where it was.
        moved = try room()
        moved!.write(slices[t]!)
        for train in leads.jumps { train.go(leads.from, leads.to, driven, in: moved!.buffer.contents(), of: count, input.cloth) }
      }
      let to = try room(), from = t == first ? moved ?? slices[t]! : slices[t]!
      if let old = slices.updateValue(to, forKey: t + 1) { idle.append(old) }
      orders.append(BodySolver.Order(from: from, to: to, tick: t + 1, frees: frees[t] ?? [], moves: hang.map { $0.tick == t ? $0.moves : [] } ?? [], tries: tries[t] ?? 0,
                                     pushes: Self.join(Self.join(pushes[t] ?? [], floats[t] ?? []), holds), leads: leads.all, finer: finer[t] ?? 0))
    }
    guard !orders.isEmpty else { return false }
    let end = first + orders.count
    // The last that is known may be some ticks old.
    let keeps = end % gap == 0 && !kept.contains { $0.tick == end }, last = told[done]
    pieces.append((try solver.send(orders, copying: keeps ? (Int(last.pairs) * 5 / 4 + 1024, Int(last.rows) * 5 / 4 + 512) : nil), first))
    sent = end
    if let moved { idle.append(moved) }
    return true
  }
  /// Waits for the oldest piece and takes in what it told. When macOS stopped the GPU, what was not done by then is done again from the last kept state.
  private func hear() throws {
    do { try listen() } catch {
      try stopped(error)
      pieces.removeAll()
      if sent > done { for t in done + 1...sent { slices.removeValue(forKey: t) } }
      try load(kept.last { $0.tick <= done }!)
    }
  }
  /// After a stop the GPU is asked anew, but not for ever. All other errors stay.
  private func stopped(_ error: any Error) throws {
    stops += 1
    guard failure == nil, solver.stopReason != nil, stops < 4 else {
      failure = failure ?? error
      throw error
    }
    try solver.restart()
  }
  private func listen() throws {
    let (piece, first) = pieces.removeFirst(), result = try solver.wait(for: piece), good = first + (result.numbers.firstIndex { $0.halt != 0 } ?? result.numbers.count)
    for (joint, tick) in result.torn where tick <= good { torn[joint] = tick + 1 }
    for (k, n) in result.numbers.enumerated() {
      guard n.halt == 0 else {
        try mend(n, result)
        return
      }
      done = first + k + 1
      if done < told.count { told[done] = n } else { told.append(n) }
    }
    through = max(through, done)
    stops = 0
    try take()
    let each = result.milliseconds / Double(result.numbers.count)
    if each > 0 { tickMilliseconds = tickMilliseconds == 0 ? each : 0.7 * tickMilliseconds + 0.3 * each }
    // Fewer colours than there were lately, but never so few that the next tick has to be given again.
    solver.colors = min(31, max(4, Int(result.numbers.map(\.colors).max()!) + 2, solver.colors - 1))
    if let state = solver.state(after: piece, result.numbers.last!, slices[done]!) { keep(state) }
    trim()
  }
  /// The tick after `done` could not be done as it was given, and all that was given after it did nothing.
  private func mend(_ n: BodySolver.Numbers, _ told: BodySolver.Told) throws {
    while !pieces.isEmpty { _ = try solver.wait(for: pieces.removeFirst().piece) }
    for t in done + 1...sent { if let old = slices.removeValue(forKey: t) { idle.append(old) } }
    solver.takeBack(sent - done)
    sent = done
    retries += 1
    typealias N = BodySolver.Numbers
    if n.halt & N.lost != 0 {
      let error = ComputeError.failed("Non-finite rigid pose or world bounds exceeded.")
      failure = error
      throw error
    }
    let last = self.told[done]
    if n.halt & (N.morePairs | N.moreRows) != 0 {
      let room = solver.room
      try solver.grow(pairs: n.halt & N.morePairs != 0 ? Int(n.pairs) * 3 / 2 : room.pairs, rows: n.halt & N.moreRows != 0 ? Int(n.rows) * 3 / 2 : room.rows, keeping: (Int(last.pairs), Int(last.rows)))
    }
    if n.halt & (N.moreParts | N.moreTouches) != 0 { try solver.share(parts: Int(n.parts) * 3 / 2, touches: Int(n.touches) * 3 / 2) }
    if n.halt & (N.moreSides | N.moreNears | N.moreMeets | N.moreThings) != 0 { try solver.spread(n) }
    if n.halt & N.tangled != 0 { finer[done, default: 0] += 1 }
    if n.halt & N.moreColors != 0 { solver.colors = min(31, Int(n.colors) + 2) }
    if n.halt & N.otherLooks != 0 { solver.looks = max(1, Int(n.looks)) }
    if n.halt & N.breaks != 0 { frees[done] = (frees[done] ?? []) + told.broken }
    if n.halt & N.snaps != 0 {
      cuts[done, default: []] += told.snapped
      tries[done, default: 0] += 1
      hung.removeAll { $0.tick >= done }
      var wholes = hung.last!.wholes
      let moves = wholes.cut(cuts[done]!)
      hung.append((done, wholes, moves))
    }
    solver.resume()
  }
  private func room() throws -> BodySlice {
    for i in idle.indices where isKnownUniquelyReferenced(&idle[i]) && !idle[i].isLent {
      idle.swapAt(i, idle.count - 1)
      return idle.removeLast()
    }
    return try BodySlice(solver.slice, solver.device)
  }
  /// Lets go of the slices that are farthest from where it was asked last, of many some at a time.
  private func trim() {
    if slices.count > recent + recent / 8 {
      let far = slices.keys.filter { $0 < done || $0 > sent }.sorted { abs($0 - asked) > abs($1 - asked) }
      for t in far.prefix(slices.count - recent) { idle.append(slices.removeValue(forKey: t)!) }
    }
    if idle.count > 2 * BodySolver.ahead { idle.removeFirst(idle.count - 2 * BodySolver.ahead) }
  }
  private func keep(_ state: BodySolver.State) {
    let at = kept.firstIndex { $0.tick > done } ?? kept.count
    guard kept[at - 1].tick != done else { return }
    kept.insert((done, state), at: at)
    // When there is no more room every second one goes.
    while kept.count > 2, keptBytes > Self.mostKept {
      gap *= 2
      kept.removeAll { $0.tick % gap != 0 }
    }
  }
}
