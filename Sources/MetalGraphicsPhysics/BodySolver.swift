import Foundation
import MetalGraphicsSimulation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import os
import simd

private let bodyKernels = KernelSet(.module, files: ["Bodies.metal", "Cloth.metal", "ClothSharp.metal", "ClothThings.metal", "Contacts.metal", "Exact.metal", "Gas.metal", "Joints.metal", "Links.metal", "Press.metal", "Rubs.metal", "Soft.metal", "Ties.metal", "Weave.metal"],
                                  headers: ["Bodies.h", "Press.h", "Shapes.h", "Away.h", "Exact.h", "Links.h", "Cloth.h", "Soft.h"], prefix: "body")

/// Where all bodies are at one tick, as `RigidPoseBuffer` has it. Once nobody holds its memory any more it is used for another tick.
final class BodySlice {
  let buffer: any MTLBuffer
  private(set) var memory: KernelMemory
  init(_ bytes: Int, _ device: any MTLDevice) throws {
    guard let buffer = device.makeBuffer(length: bytes, options: .storageModeShared) else { throw ComputeError.allocation }
    (self.buffer, memory) = (buffer, KernelMemory(buffer))
  }
  /// Whether somebody still reads it.
  var isLent: Bool { !isKnownUniquelyReferenced(&memory) }
  func write(_ data: Data) { data.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) } }
  /// The same as another one, while the GPU does nothing.
  func write(_ other: BodySlice) { buffer.contents().copyMemory(from: other.memory.contents, byteCount: min(buffer.length, other.buffer.length)) }
  /// Where some of the `count` bodies are and how they go, while the GPU does nothing: what each weighs stays.
  func write(_ poses: [(body: Int, pose: RigidPose)], of count: Int) {
    let rows = buffer.contents().assumingMemoryBound(to: R4.self)
    for (i, p) in poses {
      rows[i] = R4(p.position, rows[i].w)
      rows[count + i] = p.rotation.vector
      rows[2 * count + i] = R4(p.velocity, rows[2 * count + i].w)
      rows[3 * count + i] = R4(p.angular, rows[3 * count + i].w)
    }
  }
}

/// What ties need on the GPU (Shaders/Ties.metal).
private struct TieRoom {
  /// How many rounds look for what ties bear in a tick, an even number, and before the first; and how much of its last way each goes once more, and of its next. With twice that and 2 more than twice
  /// the other it would swing for ever where every body only has neighbours that are no neighbours of each other.
  static let rounds = 8, before = 2000, again: (Float, Float) = (0.9, 1.8), first: (Float, Float) = (0.98, 1.9)
  /// How many rounds there are for what comes suddenly: as many bodies far does it get in a tick, about as far as a wall of bricks can bend in that time.
  static let soon = 8
  /// The same shares for each of those, so that they find together as much as so many can (Chebyshev's polynomials): all but a few hundredths of what gets there in some of them.
  static var shares: [(Float, Float)] {
    let least: Float = 0.15, most: Float = 2, far = 2 / (most + least), wide = (most - least) / (most + least)
    var all = [(Float(0), far)], last: Float = 1
    for k in 1..<soon {
      last = k == 1 ? 1 / (1 - wide * wide / 2) : 1 / (1 - wide * wide * last / 4)
      all.append((last - 1, last * far))
    }
    return all
  }
  let input: TieInput
  let knots, links, ties: any MTLBuffer
  /// Which ties no longer hold. The CPU writes it while nothing is on its way.
  let cut: any MTLBuffer
  let loads, peaks, bears: any MTLBuffer
  /// The bodies at the beginning of a tick in which there are other wholes than before.
  let began: any MTLBuffer
  /// Where what stands holds a body that is tied to others.
  let held: any MTLBuffer
  /// What a tick leaves for the next, as the sides of `BodySolver`: how all is strained by what goes on pushing, with a third that is written in between, and what pushes: first what goes on and what
  /// what stands carries of it, and then what comes suddenly.
  let strain, forces: [any MTLBuffer]
  /// How all is strained by what comes suddenly.
  let sudden: [any MTLBuffer]
  var all: [any MTLBuffer] { [knots, links, ties, cut, loads, held, peaks, bears, began] + strain + forces + sudden }
  /// What of `strain` and `forces` is kept, in bytes for each body that is tied.
  static let kept = (strain: 64, forces: 64)
}

/// Gives ticks of solid bodies to the GPU, and has the memory that they need there. What is in a tick is in Shaders/Bodies.metal; which ticks, and what for, `BodyWorld` knows.
final class BodySolver {
  /// What the shaders count in a tick, in the order of Bodies.h.
  struct Numbers {
    var halt: UInt32 = 0, pairs: UInt32 = 0, rows: UInt32 = 0, fresh: UInt32 = 0, deepest: UInt32 = 0, points: UInt32 = 0, known: UInt32 = 0, sunk: UInt32 = 0, levels: UInt32 = 0, left: UInt32 = 0
    var colors: UInt32 = 0, error: UInt32 = 0, bounces: UInt32 = 0, parts: UInt32 = 0, touches: UInt32 = 0, looks: UInt32 = 0, tight: UInt32 = 0, sudden: UInt32 = 0
    /// Of cloth: the pairs of patches, of points, triangles and edges, and those of them that touch, the most at once; the most things near a patch; and how often it goes through itself.
    var sides: UInt32 = 0, nears: UInt32 = 0, meets: UInt32 = 0, things: UInt32 = 0, tangles: UInt32 = 0
    private var spare: UInt32 = 0
    static let count = 24
    static let morePairs: UInt32 = 1, moreRows: UInt32 = 2, moreColors: UInt32 = 4, breaks: UInt32 = 8, lost: UInt32 = 16, moreParts: UInt32 = 32, moreTouches: UInt32 = 64, otherLooks: UInt32 = 128
    static let snaps: UInt32 = 256, moreSides: UInt32 = 512, moreNears: UInt32 = 1024, moreMeets: UInt32 = 2048, moreThings: UInt32 = 4096, tangled: UInt32 = 8192
  }
  /// A tick: from which slice to which, which groups no longer hold in it, what is another whole in it because ties gave way, whether more of them do when they bear too much, what pushes, and how
  /// those go that move by themselves.
  /// `finer` is how often its small steps are cut in four for cloth.
  struct Order { let from, to: BodySlice, tick: Int; var frees = [Int](), moves = [BodyWholes.Move](), tries = 0, pushes = [BodyPush](), leads = [BodyLead](), finer = 0 }
  /// What the ticks of a piece told: the groups and the ties that no longer hold after the last of them, the joints that gave way at the end of a tick, and how many milliseconds the GPU took.
  struct Told { let numbers: [Numbers], broken, snapped: [Int], torn: [(joint: Int, tick: Int)], milliseconds: Double }
  /// Ticks that were given to the GPU together.
  struct Piece {
    let number: UInt64, count: Int
    fileprivate let frame: GPUFrame
    /// For how many pairs and rows there was room in the copy of the state after it, if there is one.
    fileprivate let copied: (pairs: Int, rows: Int)?
  }
  /// All that a tick begins with.
  struct State {
    var slice, spans, pulls, strain: Data
    var pairs = Data(), rows = Data(), marks = Data()
    var bytes: Int { slice.count + spans.count + pulls.count + strain.count + pairs.count + rows.count + marks.count }
  }
  private struct World { var count, room: U4, pull, soft, loose, grid: R4, pushes, exact: U4, spring: R4, ties = U4.zero, links = U4.zero }
  /// As the shaders have them, in bytes.
  private static let row = 96, mark = 64, arm = 128, part = 16, touch = 160, felt = 96
  /// The last colour, of rows that found none.
  private static let last = 31
  /// In which place of `sizes` something begins.
  private static let ofPairs = 0, ofRows = 1, ofFresh = 2, ofColors = 3, ofBounces = 35, ofParts = 67, ofManyParts = 68, sizes = 69
  /// How a row or a joint is solved. For a joint the last is `rest` once more, and tells how much is wrong.
  private static let rest = 0, again = 1, apart = 2, bounce = 3, told = 3
  /// How often rows without a colour bid for one.
  private static let rounds = 10
  /// How many pieces may be on their way at once.
  static let ahead = 3
  /// The length of a tick in seconds.
  static let tick: Float = 1 / 120
  /// What is close to something touches it, in metres.
  static let near: Float = 0.002
  /// What holds a flat thing back that rocks: this share of what presses, at half of how wide it lies. A real one loses more; without any a tall stack would sway for a long time.
  static let rocking: Float = 0.01

  let input: BodyInput
  let steps: Int
  /// The tick on the timeline with which it begins: what is worked out before the timeline does begins before 0.
  private let first: Int
  let device: any MTLDevice
  private let pipelines: GPUPipelines
  private var work: GPUWork
  private var frames: [GPUFrame]
  private let residency: any MTLResidencySet
  private let world: World
  private let cells: Int

  /// What a tick leaves for the next: the one is read while the other is written. A third is there for what the parts of a tick leave each other.
  private struct Side { var spans, pulls, pairs, rows, marks: any MTLBuffer }
  private var sides = [Side](), turn = 0
  private(set) var room = (pairs: 0, rows: 0)
  private let dims, tags, clothTags, geometry, lists, joints, passes: any MTLBuffer
  private let bounds, heads, next, base, given, bids, hits, bins, sizes, ctl: any MTLBuffer
  /// The last has how what touches bodies with joints is in the equations of these.
  private var arms, fresh, sorted, felt: any MTLBuffer
  /// Where pairs with holes and hollows are shared out, and what each part finds. Only when there are any.
  private var parts, touches: any MTLBuffer
  private(set) var exact = (parts: 0, touches: 0)
  /// Where bodies are between the parts of a tick.
  private let between: (any MTLBuffer)?
  /// What ties need, when there are any.
  private let tied: TieRoom?
  /// What joints need that are solved at once, when there are any.
  private let linked: LinkRoom?
  /// What cloth needs, when there is any.
  let clothed: ClothRoom?
  /// What hangs together, as `dims` has it.
  private var hanging: UUID?
  /// In how many parts a tick is done, each with a look of its own at what touches: 1, 2 or 4. When it has to be another number it is given again.
  var looks = 1
  /// How many colours are sent. With fewer than there are a tick is given again.
  var colors = 8

  private let times = OSAllocatedUnfairLock(initialState: [UInt64: Double]())
  private(set) var submissions = 0, dispatches = 0
  /// Whether the GPU still holds that a tick was not done: the next piece begins by forgetting it.
  private var isHalted = false
  var count: Int { input.count }
  private var groups: Int { input.count - input.first }
  private var jointCount: Int { input.joints.count / 6 }
  /// What joints leave for the next tick, in bytes.
  private var pulls: Int { input.links.map { 16 * $0.kept(besideCloth: input.cloth != nil) } ?? 32 * jointCount }

  init(_ input: BodyInput, gravity: R3, steps: Int, first: Int = 0, on device: any MTLDevice) throws {
    (self.input, self.steps, self.first, self.device) = (input, steps, first, device)
    pipelines = try bodyKernels.pipelines(on: device)
    work = try GPUWork(on: device)
    frames = try Self.frames(input, device)
    residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    let n = input.count
    var cells = 256
    while cells < 2 * n { cells *= 2 }
    self.cells = cells
    // Contacts are springs that a small step can still follow, and so are joints, of half the pitch (Catto, Soft Constraints, 2011; Solver2D, 2024).
    let h = Self.tick / Float(steps)
    func soft(_ hertz: Float, _ damping: Float) -> R4 {
      let turns = 2 * .pi * hertz, a = 2 * damping + h * turns, b = h * turns * a, c = 1 / (1 + b)
      return R4(turns / a, b * c, c, 3)
    }
    world = World(count: U4(UInt32(n), UInt32(input.first), UInt32(input.planes), UInt32(cells)), room: .zero, pull: R4(gravity, h), soft: soft(0.25 / h, 2), loose: soft(0.125 / h, 2),
                  grid: R4(input.cell, 1 / input.cell, Self.tick, input.ends ? 2 : input.goes ? 1 : 0), pushes: .zero, exact: .zero, spring: R4(2 * .pi * 0.25, 2 * 2, Self.rocking, 0),
                  ties: U4(UInt32(input.wholes?.input.knots.count ?? 0), UInt32(input.wholes?.input.ties.count ?? 0), 0, 0),
                  links: input.links.map { U4(UInt32($0.plan.nodes.count), UInt32($0.count), UInt32($0.bodies.count), 0) } ?? .zero)

    var made = [any MTLBuffer]()
    func fixed<T>(_ values: [T]) throws -> any MTLBuffer {
      let bytes = values.count * MemoryLayout<T>.stride
      guard let b = device.makeBuffer(length: max(16, bytes), options: .storageModeShared) else { throw ComputeError.allocation }
      values.withUnsafeBytes { if let from = $0.baseAddress { b.contents().copyMemory(from: from, byteCount: bytes) } }
      made.append(b)
      return b
    }
    func own(_ bytes: Int) throws -> any MTLBuffer {
      let b = try Self.own(bytes, device)
      made.append(b)
      return b
    }
    (dims, tags, geometry, lists, joints) = try (fixed(input.dims), fixed(input.tags), fixed(input.geometry), fixed(input.lists), fixed(input.joints))
    clothTags = try input.cloth == nil ? tags : fixed(input.clothTags)
    // What a kernel is told: for each colour its number and each way to solve it, and for each colour of joints its first one and the same.
    var told = [U4]()
    for c in 0..<32 { for how in 0..<4 { told.append(U4(UInt32(c), UInt32(how), 0, 0)) } }
    for c in input.colors {
      for how in 0..<3 { told.append(U4(UInt32(c.lowerBound), UInt32(how), 0, 0)) }
      told.append(U4(UInt32(c.lowerBound), UInt32(Self.rest), 1, 0))
    }
    // How far a round goes that looks for what ties bear: in a tick, before the first, and for what comes suddenly.
    for x in [TieRoom.again, TieRoom.first] { told.append(U4(x.0.bitPattern, x.1.bitPattern, 0, 0)) }
    for (k, x) in TieRoom.shares.enumerated() { told.append(U4(x.0.bitPattern, x.1.bitPattern, k == 0 ? 2 : 1, 0)) }
    passes = try fixed(told)
    (bounds, heads, next, base, given, bids) = try (own(48 * n), own(4 * cells), own(4 * n), own(32 * n), own(32 * n), own(12 * n))
    (hits, bins, sizes, ctl) = try (own(4 * (n - input.first)), own(4 * 96), own(12 * Self.sizes), own(4 * Numbers.count))
    (arms, fresh, sorted, felt, parts, touches) = (ctl, ctl, ctl, ctl, ctl, ctl)
    between = input.hasFields ? try own(64 * n) : nil
    tied = try input.wholes.map { wholes in
      let ties = wholes.input, k = ties.knots.count
      return try TieRoom(input: ties, knots: fixed(ties.knotRows), links: fixed(ties.linkRows), ties: fixed(ties.tieRows), cut: fixed(wholes.isCut.map { $0 ? UInt32(1) : 0 }), loads: own(4 * (22 * k + 34 * ties.places)),
                         peaks: own(4 * n), bears: own(4 * ties.ties.count), began: own(64 * n), held: own(48 * k), strain: (0..<3).map { _ in try own(TieRoom.kept.strain * k) },
                         forces: (0..<2).map { _ in try own(96 * k) }, sudden: (0..<2).map { _ in try own(64 * k) })
    }
    hanging = input.wholes?.version
    linked = try input.links.map { l in
      let nodes = l.plan.nodes.count
      return try LinkRoom(input: l, joints: fixed(l.rows), members: fixed(l.members), holds: fixed(l.holds), order: fixed(l.plan.nodes), later: fixed(l.plan.links), targets: fixed(l.plan.targets), takes: fixed(l.plan.takes),
                          rounds: fixed(l.plan.rows), light: own(16 * n), sums: own(32 * nodes),
                          nodes: own(LinkRoom.node * nodes), links: own(LinkRoom.link * l.plan.links.count), said: own(LinkRoom.said * l.count), worst: own(4 * l.count), 
                          woven: input.cloth == nil ? nil : LinkRoom.Woven(pulled: own(32 * nodes), count: fixed([U4(UInt32(nodes), UInt32(l.bodies.count), UInt32(l.plan.rounds.count), 0)]), wholes: fixed(l.wholes), awake: own(4 * (l.wholeCount + 1))))
    }
    clothed = try input.cloth.map { try ClothRoom($0, bodies: n, on: device) { try Self.own($0, device) } }
    for b in made + (clothed.map { $0.still + $0.grown } ?? []) { residency.addAllocation(b) }
    work.queue.addResidencySet(residency)
    try grow(pairs: 8 * input.loose + 1024, rows: 4 * input.loose + 512, keeping: (0, 0))
    if input.hasExact { try share(parts: 4 * input.loose + 1024, touches: 4 * input.loose + 1024) }
  }
  deinit { work.settle() }

  // MARK: Memory

  private static func own(_ bytes: Int, _ device: any MTLDevice) throws -> any MTLBuffer {
    guard let b = device.makeBuffer(length: max(16, bytes), options: .storageModePrivate) else { throw ComputeError.allocation }
    return b
  }
  /// How many bytes it has on the GPU, but for the slices.
  var bytes: Int {
    let still: [any MTLBuffer] = [dims, tags, geometry, lists, joints, passes, bounds, heads, next, base, given, bids, hits, bins, sizes, ctl, arms, fresh, sorted] + (input.hasExact ? [parts, touches] : []) + (between.map { [$0] } ?? []) + (tied?.all ?? []) + (linked.map { $0.all + [felt] } ?? []) + (clothed.map { $0.still + $0.grown } ?? [])
    return (clothed == nil ? 0 : clothTags.length) + still.reduce(0) { $0 + $1.length } + sides.reduce(0) { $0 + $1.spans.length + $1.pulls.length + $1.pairs.length + $1.rows.length + $1.marks.length }
  }
  /// Makes room for more pairs and rows, while nothing is on its way. `keeping` is how many there are of what the next tick begins with.
  func grow(pairs: Int, rows: Int, keeping: (pairs: Int, rows: Int)) throws {
    let new = (pairs: max(pairs, room.pairs), rows: max(rows, room.rows)), n = count, had = sides
    guard new != room else { return }
    func side(_ old: Side?) throws -> Side {
      try Side(spans: old?.spans ?? Self.own(8 * n, device), pulls: old?.pulls ?? Self.own(pulls, device), pairs: Self.own(16 * new.pairs, device),
               rows: Self.own(Self.row * new.rows, device), marks: Self.own(Self.mark * new.rows, device))
    }
    let made = try had.isEmpty ? (0..<(input.hasFields ? 3 : 2)).map { _ in try side(nil) } : had.map(side)
    let more = try (arms: Self.own(Self.arm * new.rows, device), fresh: Self.own(8 * new.rows, device), sorted: Self.own(4 * new.rows, device), felt: Self.own(linked == nil ? 0 : Self.felt * new.rows, device))
    func sized(_ sides: [Side], _ others: [any MTLBuffer]) -> [any MTLBuffer] { sides.flatMap { [$0.pairs, $0.rows, $0.marks] } + others }
    let added = sized(made, [more.arms, more.fresh, more.sorted, more.felt]) + (had.isEmpty ? made.flatMap { [$0.spans, $0.pulls] } : [])
    func drop(_ old: [any MTLBuffer]) {
      for b in old { residency.removeAllocation(b) }
      residency.commit()
    }
    for b in added { residency.addAllocation(b) }
    residency.commit()
    if !had.isEmpty {
      let (from, to) = (had[turn], made[turn])
      do {
        try run { encoder, _ in
          for (a, b, bytes) in [(from.pairs, to.pairs, 16 * keeping.pairs), (from.rows, to.rows, Self.row * keeping.rows), (from.marks, to.marks, Self.mark * keeping.rows)] where bytes > 0 {
            encoder.copy(sourceBuffer: a, sourceOffset: 0, destinationBuffer: b, destinationOffset: 0, size: bytes)
          }
        }
      } catch {
        work.settle()
        drop(added)
        throw error
      }
      drop(sized(had, [arms, fresh, sorted, felt]))
    }
    (sides, room) = (made, new)
    (arms, fresh, sorted, felt) = more
  }
  /// Makes room for more parts of pairs and for what they find, while nothing is on its way. A tick leaves nothing of either to the next.
  func share(parts more: Int, touches found: Int) throws {
    let new = (parts: max(more, exact.parts), touches: max(found, exact.touches))
    let made = try (Self.own(Self.part * new.parts, device), Self.own(Self.touch * new.touches, device))
    if exact.parts > 0 { for b in [parts, touches] { residency.removeAllocation(b) } }
    (parts, touches) = made
    for b in [parts, touches] { residency.addAllocation(b) }
    residency.commit()
    exact = new
  }
  /// Makes room for more that cloth may touch, while nothing is on its way, and for half as much again.
  func spread(_ n: Numbers) throws {
    guard let clothed else { return }
    let old = clothed.grown
    func more(_ halt: UInt32, _ count: UInt32) -> Int { n.halt & halt != 0 ? Int(count) * 3 / 2 : 0 }
    try clothed.grow(ClothRoom.Room(sides: more(Numbers.moreSides, n.sides), nears: more(Numbers.moreNears, n.nears), meets: more(Numbers.moreMeets, n.meets), things: min(max(1, count), more(Numbers.moreThings, n.things)))) { try Self.own($0, device) }
    for b in old { residency.removeAllocation(b) }
    for b in clothed.grown { residency.addAllocation(b) }
    residency.commit()
  }
  /// How large a slice is, in bytes: 64 for each body, and behind them the cloth.
  var slice: Int { 64 * count + (input.cloth.map { ClothRoom.bytes($0).all } ?? 0) }
  /// What the pieces need that are on their way at once. The kernels of soft bodies have three lists of buffers of their own.
  private static func frames(_ input: BodyInput, _ device: any MTLDevice) throws -> [GPUFrame] {
    try (0..<ahead).map { _ in
      let frame = try GPUFrame(device)
      let tables = input.cloth.map { ClothRoom.tables($0) + (input.links == nil ? 0 : 1) } ?? 0
      if tables > 0 { try frame.add(tables: tables, device) }
      return frame
    }
  }
  /// Work beside the ticks, while nothing else is on its way, and waits for it.
  private func run(_ frame: GPUFrame? = nil, _ body: (any MTL4ComputeCommandEncoder, GPUFrame) throws -> Void) throws {
    let frame = try frame ?? GPUFrame(device)
    frame.begin()
    guard let encoder = frame.command.makeComputeCommandEncoder() else { frame.command.endCommandBuffer(); throw ComputeError.unavailable }
    encoder.barrier(afterQueueStages: [.dispatch, .blit], beforeStages: [.dispatch, .blit], visibilityOptions: .device)
    defer { if frame.value == 0 { encoder.endEncoding(); frame.command.endCommandBuffer() } }
    try body(encoder, frame)
    frame.residency.commit()
    encoder.endEncoding()
    frame.command.endCommandBuffer()
    frame.value = work.commit(frame.command) { [frame] _ in withExtendedLifetime(frame) {} }
    submissions += 1
    try work.wait(for: frame.value)
  }

  // MARK: States

  /// What the first tick begins with.
  func start() throws -> State {
    State(slice: input.state.withUnsafeBytes { Data($0) } + (input.cloth.map(ClothRoom.start) ?? Data()), spans: Data(count: 8 * count), pulls: Data(count: pulls), strain: try settled())
  }
  /// The cloths begin as they were at the end of the world before (`BodyWorld.before`), whose slice has them there, while nothing is on its way.
  func begin(after before: BodySolver, _ cloth: UnsafeRawPointer, _ state: inout State) {
    guard let input = input.cloth, let last = before.input.cloth, let clothed else { return }
    let sizes = ClothRoom.bytes(input), begin = 64 * count
    func take(_ range: Range<Int>) { state.slice.replaceSubrange(begin + range.lowerBound..<begin + range.upperBound, with: UnsafeRawBufferPointer(start: cloth + range.lowerBound, count: range.count)) }
    for (number, (one, was)) in zip(input.cloths, last.cloths).enumerated() where one.gas != nil || was.before == .settles {
      let points = cloth.assumingMemoryBound(to: ClothInput.Point.self)
      take(32 * one.points.lowerBound..<32 * one.points.upperBound)
      // What was only blown up there is as fast as it was given.
      if was.before != .settles {
        state.slice.withUnsafeMutableBytes { bytes in
          for i in one.points { bytes.storeBytes(of: points[i].moved(to: points[i].place, speed: input.state[i].speed), toByteOffset: begin + 32 * i, as: ClothInput.Point.self) }
        }
      }
      take(sizes.likes + 8 * one.triangles.lowerBound..<sizes.likes + 8 * one.triangles.upperBound)
      take(sizes.lies + 4 * one.points.lowerBound..<sizes.lies + 4 * one.points.upperBound)
      if let k = one.blown {
        clothed.shut(number, room: was.isBlowing ? input.room(of: one) { points[$0] } : before.clothed!.gas!.shut[k]) { points[$0] }
      }
      guard let body = one.soft.map({ input.soft!.bodies[$0] }) else { continue }
      take(sizes.nodes + 32 * body.nodes.lowerBound..<sizes.nodes + 32 * body.nodes.upperBound)
      take(sizes.kept + SoftRoom.memory * body.cells.lowerBound..<sizes.kept + SoftRoom.memory * body.cells.upperBound)
    }
    // How often they go through themselves is known too, but only when no other cloth had to stand.
    if last.cloths.allSatisfy({ $0.before != .stands }) { take(sizes.tangles..<sizes.lies) }
  }
  /// What ties bear before the first tick: the weight of what hangs on something that stands, and what a whole pulls apart that spins.
  private func settled() throws -> Data {
    guard let tied, let wholes = input.wholes else { return Data() }
    let k = wholes.input.knots.count, frame = try GPUFrame(device)
    let spins = wholes.wholes.indices.contains { wholes.wholes[$0] != nil && input.state[3 * count + wholes.input.base + $0] != .zero }
    guard spins || wholes.owners.contains(where: { (0..<Int32(input.first)).contains($0) }) else { return Data(count: (TieRoom.kept.strain + TieRoom.kept.forces) * k) }
    try run(frame) { encoder, frame in
      var w = world
      (w.pushes, w.exact) = (U4(0, 0, UInt32(steps), 0), U4(0, 0, 0, 1))
      try frame.room("worlds", 1, of: World.self, device)[0] = w
      try input.state.withUnsafeBufferPointer { try frame.room("state", $0.count, of: R4.self, device).update(from: $0.baseAddress!, count: $0.count) }
      _ = try frame.room("strain", (TieRoom.kept.strain + TieRoom.kept.forces) * k, of: UInt8.self, device)
      for buffer in [ctl, tied.loads, tied.strain[0], tied.forces[0]] { encoder.fill(buffer: buffer, range: 0..<buffer.length, value: 0) }
      encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
      let run = GPUPass(encoder, frame, pipelines)
      func set(_ list: KeyValuePairs<Int, any MTLBuffer>) { for (i, b) in list { run.table.setAddress(b.gpuAddress, index: i) } }
      run.buffer("worlds", 0)
      run.buffer("state", 1)
      run.table.setAddress(passes.gpuAddress + UInt64(16 * (4 * (32 + input.colors.count) + 1)), index: 4)
      set([2: dims, 3: tied.knots, 5: ctl, 6: tied.links, 8: tied.held, 10: tied.forces[0], 11: tied.forces[1], 12: tied.cut, 13: tied.peaks, 14: tied.loads])
      run.row("bodyTieForce", k)
      run.barrier()
      for i in 0..<2 * (TieRoom.before / 2) {
        set([9: tied.strain[i % 2], 10: tied.strain[1 - i % 2]])
        run.row("bodyTieRound", k)
        run.barrier()
      }
      encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .blit)
      encoder.copy(sourceBuffer: tied.strain[0], sourceOffset: 0, destinationBuffer: frame.buffer("strain"), destinationOffset: 0, size: TieRoom.kept.strain * k)
      encoder.copy(sourceBuffer: tied.forces[1], sourceOffset: 0, destinationBuffer: frame.buffer("strain"), destinationOffset: TieRoom.kept.strain * k, size: TieRoom.kept.forces * k)
    }
    return Data(bytes: frame.contents("strain", of: UInt8.self)!, count: (TieRoom.kept.strain + TieRoom.kept.forces) * k)
  }
  /// Whether the GPU knows that this hangs together.
  func hangs(_ wholes: BodyWholes) -> Bool { hanging == wholes.version }
  /// What hangs together from the next tick on that is given to the GPU, while nothing is on its way.
  func hang(_ wholes: BodyWholes) {
    guard let tied, !hangs(wholes) else { return }
    hanging = wholes.version
    let rows = dims.contents().assumingMemoryBound(to: R4.self), cut = tied.cut.contents().assumingMemoryBound(to: UInt32.self)
    wholes.rows(count) { rows[$0] = $1 }
    for (i, isCut) in wholes.isCut.enumerated() { cut[i] = isCut ? 1 : 0 }
  }
  /// Begins with a state, while nothing is on its way, and after a tick that was not done.
  func load(_ state: State, _ slice: BodySlice) throws {
    try grow(pairs: state.pairs.count / 16, rows: state.rows.count / Self.row, keeping: (0, 0))
    slice.write(state.slice)
    let side = sides[turn]
    var strain = [(Data, any MTLBuffer)]()
    if let tied {
      let k = tied.input.knots.count * TieRoom.kept.strain
      strain = [(state.strain.prefix(k), tied.strain[turn]), (state.strain.dropFirst(k), tied.forces[turn])]
    }
    let parts: [(Data, any MTLBuffer)] = [(state.spans, side.spans), (state.pulls, side.pulls), (state.pairs, side.pairs), (state.rows, side.rows), (state.marks, side.marks)] + strain
    try run { encoder, frame in
      let to = try frame.room("state", state.bytes, of: UInt8.self, device)
      var at = 0
      for (data, buffer) in parts where !data.isEmpty {
        data.withUnsafeBytes { UnsafeMutableRawPointer(to + at).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        encoder.copy(sourceBuffer: frame.buffer("state"), sourceOffset: at, destinationBuffer: buffer, destinationOffset: 0, size: data.count)
        at += data.count
      }
      encoder.fill(buffer: ctl, range: 0..<ctl.length, value: 0)
    }
    isHalted = false
  }
  /// Goes on after a tick that was not done, from what that one began with.
  func resume() { isHalted = true }
  /// What a piece left behind, `last` being what its last tick told. Nil when it was not asked for or there was not enough room for it.
  func state(after piece: Piece, _ last: Numbers, _ slice: BodySlice) -> State? {
    guard let room = piece.copied, last.pairs <= room.pairs, last.rows <= room.rows, let from = piece.frame.contents("copy", of: UInt8.self) else { return nil }
    var at = 0
    func part(_ each: Int, _ count: Int, of all: Int) -> Data {
      defer { at += each * all }
      return Data(bytes: from + at, count: each * count)
    }
    let knots = tied?.input.knots.count ?? 0
    let spans = part(8, count, of: count), pulls = part(1, self.pulls, of: self.pulls), strain = part(TieRoom.kept.strain + TieRoom.kept.forces, knots, of: knots), pairs = part(16, Int(last.pairs), of: room.pairs)
    return State(slice: Data(bytes: slice.memory.contents, count: self.slice), spans: spans, pulls: pulls, strain: strain, pairs: pairs,
                 rows: part(Self.row, Int(last.rows), of: room.rows), marks: part(Self.mark, Int(last.rows), of: room.rows))
  }

  // MARK: Pieces

  /// Whether a piece is done, or lost.
  func isOver(_ piece: Piece) -> Bool { !work.isWaiting(for: piece.number) }
  /// Why macOS stopped the GPU. Then `restart()`, and `load` a state.
  var stopReason: String? { work.stopReason }
  func restart() throws {
    work.settle()
    work = try GPUWork(on: device)
    frames = try Self.frames(input, device)
    work.queue.addResidencySet(residency)
  }
  /// Waits for a piece.
  func wait(for piece: Piece) throws -> Told {
    try work.wait(for: piece.number)
    let told = piece.frame.contents("records", of: Numbers.self)!, broken = groups > 0 ? piece.frame.contents("broken", of: UInt32.self)! : nil
    var snapped = [Int]()
    if let tied, told[piece.count - 1].halt & Numbers.snaps != 0 {
      let snaps = piece.frame.contents("snaps", of: UInt32.self)!
      snapped = (0..<tied.input.ties.count).filter { snaps[$0 / 32] >> UInt32($0 % 32) & 1 != 0 }
    }
    var torn = [(joint: Int, tick: Int)]()
    if let links = input.links, links.snaps {
      let ticks = piece.frame.contents("torn", of: UInt32.self)!
      torn = (0..<links.count).filter { ticks[$0] != 0 }.map { ($0, Int(ticks[$0])) }
    }
    piece.frame.needs = []
    return Told(numbers: (0..<piece.count).map { told[$0] }, broken: (0..<groups).filter { broken![$0] != 0 }, snapped: snapped, torn: torn, milliseconds: times.withLock { $0.removeValue(forKey: piece.number) } ?? 0)
  }

  /// Gives ticks to the GPU, one after the other. `copying` asks for the state after them, with room for so many pairs and rows. There may be no more than `ahead` pieces on their way.
  func send(_ orders: [Order], copying: (pairs: Int, rows: Int)? = nil) throws -> Piece {
    let frame = frames[submissions % Self.ahead], n = count
    try work.wait(for: frame.value)
    frame.begin()
    let worlds = try frame.room("worlds", orders.count * looks, of: World.self, device), pushes = try frame.room("pushes", orders.reduce(0) { $0 + $1.pushes.count }, of: BodyPush.self, device)
    let frees = try frame.room("frees", groups * orders.reduce(0) { $0 + ($1.frees.isEmpty ? 0 : 1) }, of: UInt32.self, device)
    let leads = try frame.room("leads", orders.reduce(0) { $0 + $1.leads.count }, of: BodyLead.self, device)
    let moves = try frame.room("moves", orders.reduce(0) { $0 + $1.moves.count }, of: BodyWholes.Move.self, device)
    if let tied {
      let words = (tied.input.ties.count + 31) / 32
      try frame.room("snaps", words, of: UInt32.self, device).update(repeating: 0, count: words)
    }
    if let links = input.links { try frame.room("torn", links.count, of: UInt32.self, device).update(repeating: 0, count: links.count) }
    _ = try frame.room("records", orders.count, of: Numbers.self, device)
    let sheets = try clothed.map { _ in try frame.room("sheets", orders.count * looks, of: ClothRoom.Sheets.self, device) }
    if groups > 0 { try frame.room("broken", groups, of: UInt32.self, device).update(repeating: 0, count: groups) }
    let copied = copying.map { (pairs: min($0.pairs, room.pairs), rows: min($0.rows, room.rows)) }
    if let copied { _ = try frame.room("copy", 8 * n + pulls + (TieRoom.kept.strain + TieRoom.kept.forces) * (tied?.input.knots.count ?? 0) + 16 * copied.pairs + (Self.row + Self.mark) * copied.rows, of: UInt8.self, device) }
    guard let encoder = frame.command.makeComputeCommandEncoder() else { frame.command.endCommandBuffer(); throw ComputeError.unavailable }
    encoder.barrier(afterQueueStages: [.dispatch, .blit], beforeStages: [.dispatch, .blit], visibilityOptions: .device)
    if isHalted {
      encoder.fill(buffer: ctl, range: 0..<ctl.length, value: 0)
      encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
    }
    let run = GPUPass(encoder, frame, pipelines)
    var at = (push: 0, free: 0, lead: 0, move: 0)
    frame.needs = []
    for (k, order) in orders.enumerated() {
      for slice in [order.from, order.to] { frame.residency.addAllocation(slice.buffer); frame.needs.append(slice) }
      var w = world
      w.room = U4(UInt32(room.pairs), UInt32(room.rows), UInt32(colors), UInt32(jointCount))
      w.pushes = U4(UInt32(order.pushes.count), UInt32(k), UInt32(steps), UInt32(order.leads.count))
      (w.ties.z, w.ties.w) = (UInt32(order.tick) << 8 | UInt32(min(order.tries, 255)), UInt32(order.moves.count))
      for look in 0..<looks {
        // The first look is for all of the tick: how many it takes must not depend on how many there are.
        w.grid.z = look == 0 ? Self.tick : Self.tick / Float(looks)
        w.exact = U4(UInt32(exact.parts), UInt32(exact.touches), UInt32(look), UInt32(looks))
        worlds[k * looks + look] = w
        if let clothed, let sheets { sheets[k * looks + look] = clothed.sheets(gravity: R3(world.pull.x, world.pull.y, world.pull.z), seconds: Float(first + order.tick - 1) * Self.tick, look: w.grid.z, level: order.finer) }
      }
      for (i, p) in order.pushes.enumerated() { pushes[at.push + i] = p }
      for (i, l) in order.leads.enumerated() { leads[at.lead + i] = l }
      for (i, m) in order.moves.enumerated() { moves[at.move + i] = m }
      if !order.frees.isEmpty {
        for i in 0..<groups { frees[at.free + i] = 0 }
        for g in order.frees { frees[at.free + g] = 1 }
      }
      for look in 0..<looks { encode(order, k, look, at, run) }
      at.push += order.pushes.count
      at.lead += order.leads.count
      at.move += order.moves.count
      at.free += order.frees.isEmpty ? 0 : groups
      turn = 1 - turn
    }
    if let copied {
      encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .blit)
      let side = sides[turn], to = frame.buffer("copy")
      var at = 0
      let strain = tied.map { t in [(t.strain[turn], TieRoom.kept.strain * t.input.knots.count), (t.forces[turn], TieRoom.kept.forces * t.input.knots.count)] } ?? []
      for (from, bytes) in [(side.spans, 8 * n), (side.pulls, pulls)] + strain + [(side.pairs, 16 * copied.pairs), (side.rows, Self.row * copied.rows), (side.marks, Self.mark * copied.rows)] where bytes > 0 {
        encoder.copy(sourceBuffer: from, sourceOffset: 0, destinationBuffer: to, destinationOffset: at, size: bytes)
        at += bytes
      }
    }
    encoder.endEncoding()
    frame.residency.commit()
    frame.command.endCommandBuffer()
    frame.value = work.commit(frame.command) { [pipelines, frame, times, number = work.count + 1] feedback in
      withExtendedLifetime((pipelines, frame)) {}
      let time = (feedback.gpuEndTime - feedback.gpuStartTime) * 1000
      times.withLock { $0[number] = time }
    }
    submissions += 1
    isHalted = false
    return Piece(number: frame.value, count: orders.count, frame: frame, copied: copied)
  }
  /// From 0 to 1 by a number, as if by chance (splitmix64).
  static func chance(_ number: UInt64) -> Float {
    var m = number &* 0x9e37_79b9_7f4a_7c15
    m = (m ^ m >> 30) &* 0xbf58_476d_1ce4_e5b9
    m = (m ^ m >> 27) &* 0x94d0_49bb_1331_11eb
    return Float((m ^ m >> 31) >> 40) / Float(1 << 24)
  }
  /// The state that the next tick begins with is that before the last `ticks` again: they were not done.
  func takeBack(_ ticks: Int) { if ticks % 2 == 1 { turn = 1 - turn } }

  /// One tick, as Bodies.metal has it, or the part of it that begins with the `look`th look at what touches. `at` is where what it is told begins in the memory of its frame.
  private func encode(_ order: Order, _ k: Int, _ look: Int, _ at: (push: Int, free: Int, lead: Int, move: Int), _ run: GPUPass) {
    let isFirst = look == 0, isLast = look == looks - 1, steps = steps / looks
    // The last part leaves what the tick does, and the others go there and between: so what the tick begins with stays as it is.
    func isBetween(_ look: Int) -> Bool { (looks - look) % 2 == 0 }
    let old = isFirst ? sides[turn] : sides[isBetween(look - 1) ? 2 : 1 - turn], new = sides[isBetween(look) ? 2 : 1 - turn]
    let from = isFirst ? (order.moves.isEmpty ? order.from.buffer : tied!.began) : isBetween(look - 1) ? between! : order.to.buffer, to = isBetween(look) ? between! : order.to.buffer
    let n = count, table = run.table
    func set(_ list: KeyValuePairs<Int, any MTLBuffer>) { for (i, b) in list { table.setAddress(b.gpuAddress, index: i) } }
    func row(_ name: String, _ count: Int) { run.row(name, count); dispatches += 1 }
    func one(_ name: String) { run.single(name, threads: 1); dispatches += 1 }
    func sized(_ name: String, _ place: Int, width: Int = 64) { run.indirect(name, sizes.gpuAddress + UInt64(12 * place), width: width); dispatches += 1 }
    func pass(_ x: Int, _ how: Int = 0) { table.setAddress(passes.gpuAddress + UInt64(16 * (4 * x + how)), index: 4) }
    /// Before the first small step (0) what moves by itself takes on its speed, and after each it is as far as it has come by then.
    func lead(_ step: Int) {
      run.buffer("leads", 3, offset: at.lead * MemoryLayout<BodyLead>.stride)
      pass(step)
      row("bodyLead", order.leads.count)
    }

    run.buffer("worlds", 0, offset: (k * looks + look) * MemoryLayout<World>.stride)
    if isFirst, !order.moves.isEmpty {
      // It begins with other wholes than the last one ended with.
      set([1: from, 5: ctl, 9: order.from.buffer, 11: given, 13: bids, 14: hits])
      row("bodyStart", n)
      run.barrier()
      run.buffer("moves", 8, offset: at.move * MemoryLayout<BodyWholes.Move>.stride)
      row("bodyRegroup", order.moves.count)
      run.barrier()
    }
    set([1: to, 2: dims, 3: tags, 5: ctl, 9: from, 11: given, 13: bids, 14: hits])
    row("bodyStart", n)
    if isFirst, let tied {
      set([14: tied.loads])
      row("bodyTieClear", tied.loads.length / 4)
      set([14: hits])
    }
    // Cloth goes beside the bodies: it is lent what is near in every small step, and has the rest of its tick to itself.
    var cloth = clothed.map { ClothRoom.Pass(run, $0, sheets: (k * looks + look) * MemoryLayout<ClothRoom.Sheets>.stride, level: order.finer) }
    let clothFrom = 64 * n, lent = clothed.map { _ in
      ClothRoom.Bodies(state: to, dims: dims, tags: clothTags, geometry: geometry, bounds: bounds, base: base, given: given, ctl: ctl, light: linked?.light ?? dims, lightFrom: linked == nil ? 16 * n : 0,
                       world: (k * looks + look) * MemoryLayout<World>.stride, linked: linked.map { ($0, new.pulls) })
    }
    /// What every kernel of the bodies is told, after those of cloth.
    func back() {
      run.buffer("worlds", 0, offset: (k * looks + look) * MemoryLayout<World>.stride)
      set([1: to, 2: dims, 3: tags, 5: ctl, 9: from, 11: given, 13: bids, 14: hits])
    }
    if isFirst, cloth != nil {
      cloth!.begin(from: order.from.buffer, to: order.to.buffer, at: clothFrom)
      back()
    }
    set([9: heads])
    row("bodyClear", cells)
    if jointCount > 0 {
      set([9: old.pulls, 12: new.pulls])
      row("bodyJointStart", 2 * jointCount)
    }
    if let links = input.links {
      set([9: old.pulls, 12: new.pulls])
      row("bodyLinkStart", links.kept(besideCloth: cloth != nil))
      if links.snaps, isLast, let linked {
        set([8: linked.worst])
        row("bodyLinkCalm", links.count)
      }
    }
    run.barrier()
    if isFirst, !order.frees.isEmpty {
      run.buffer("frees", 8, offset: 4 * at.free)
      row("bodyFree", n)
      run.barrier()
    }
    if isFirst, !order.pushes.isEmpty {
      run.buffer("pushes", 8, offset: at.push * MemoryLayout<BodyPush>.stride)
      row("bodyPush", order.pushes.count)
      run.barrier()
      if groups > 0 {
        one("bodyPushHeld")
        run.barrier()
      }
    }

    if isFirst, !order.leads.isEmpty {
      lead(0)
      run.barrier()
      set([3: tags])
    }

    // What may touch, where it does, and a colour for each two that do.
    set([6: new.pairs, 7: new.spans, 8: bounds, 9: heads, 10: next, 11: lists])
    row("bodyReach", n)
    run.barrier()
    if cloth != nil {
      cloth!.seek(lent!)
      back()
      set([6: new.pairs, 7: new.spans, 8: bounds, 9: heads, 10: next, 11: lists])
    }
    row("bodyInsert", n)
    run.barrier()
    row("bodyFind", n)
    run.barrier()
    pass(0)
    set([11: bins, 12: sizes])
    one("bodySizes")
    run.barrier()
    if input.hasExact {
      // Pairs with holes and hollows are shared out, and what each part finds is put together.
      set([4: geometry, 7: parts])
      sized("bodyShare", Self.ofPairs)
      run.barrier()
      pass(2)
      one("bodySizes")
      run.barrier()
      set([4: geometry, 8: touches])
      for name in (input.hasMeshes ? ["bodyTouchMesh"] : []) + (input.hasFields ? ["bodyTouchField"] : []) {
        sized(name, Self.ofParts, width: 1)
        sized(name, Self.ofManyParts)
      }
      run.barrier()
    }
    set([4: geometry, 7: new.rows, 8: new.marks, 9: old.spans, 10: old.pairs, 11: old.rows, 12: old.marks, 14: fresh, 15: arms])
    sized("bodyMeet", Self.ofPairs)
    if input.hasExact {
      set([3: parts, 4: touches])
      sized("bodySettle", Self.ofPairs)
    }
    run.barrier()
    pass(1)
    set([11: bins, 12: sizes])
    one("bodySizes")
    run.barrier()
    for i in 0..<Self.rounds {
      pass(i % 2)
      sized("bodyBid", Self.ofFresh)
      run.barrier()
      sized("bodyTake", Self.ofFresh)
      run.barrier()
    }
    set([10: sorted])
    sized("bodyCount", Self.ofRows)
    run.barrier()
    one("bodyRanges")
    run.barrier()
    sized("bodySort", Self.ofRows)
    run.barrier()
    one("bodyOrder")
    run.barrier()

    set([6: joints, 8: base, 9: from, 12: new.pulls, 13: given])
    func join(_ how: Int) {
      for (i, c) in input.colors.enumerated() {
        pass(32 + i, how)
        row("bodyJoint", c.count)
        run.barrier()
      }
    }
    /// Goes over what touches, colour by colour, with a kernel and with that for those that found no colour.
    func press(_ how: Int, _ name: String, _ last: String) {
      let first = how == Self.bounce ? Self.ofBounces : Self.ofColors
      for c in 0..<colors {
        pass(c, how)
        sized(name, first + c)
        run.barrier()
      }
      pass(Self.last, how)
      sized(last, first + Self.last, width: 1)
      run.barrier()
    }
    let kernel = input.ends ? "bodyPressEnds" : input.goes ? "bodyPressAlong" : "bodyPress"
    func press(_ how: Int) { press(how, kernel, kernel + "Last") }
    /// The cloth's part of a small step, between what pulls at the bodies and what pushes them apart.
    func weave(_ step: Int) {
      guard cloth != nil else { return }
      cloth!.go(lent!) { part in
        // At the first of a tick it is looked at at once.
        look + step + part == 0 ? 0 : Self.chance(UInt64(order.tick) << 24 | UInt64(look) << 20 | UInt64(step) << 8 | UInt64(part))
      }
      back()
      set([6: joints, 7: new.rows, 8: base, 9: from, 10: sorted, 11: bins, 12: new.pulls, 13: given, 15: arms])
      if let linked { set([13: linked.said, 14: linked.light]) }
    }
    /// Before a small step: gravity, and what pushed in the last one once more.
    func pull(_ step: Int) {
      pass(step > 0 ? 1 : isFirst ? 0 : 2)
      row("bodyPull", n)
    }
    if let linked {
      let links = linked.input, plan = links.plan
      /// What reads the rows also reads or fills two other places.
      func touch(_ kernel: String, _ how: Int, _ third: any MTLBuffer, _ sixth: any MTLBuffer) {
        set([3: third, 6: sixth, 7: new.rows, 8: base, 9: from, 10: sorted, 11: bins, 15: arms])
        press(how, kernel, kernel + "Last")
      }
      func round(_ r: Int, _ part: Int) { table.setAddress(linked.rounds.gpuAddress + UInt64(16 * (2 * r + part)), index: 4) }
      /// The equations of all joints at once, with all that touches what they hold, and what comes out.
      func work(_ how: Int) {
        set([3: linked.sums, 6: linked.joints, 7: linked.nodes, 9: linked.links, 10: linked.members])
        pass(0, how)
        row("bodyLinkNode", links.bodies.count)
        row("bodyLinkSay", links.count)
        run.barrier()
        touch("bodyLinkGather", how, felt, linked.nodes)
        set([7: linked.nodes, 8: linked.takes, 9: linked.links, 10: linked.order, 11: linked.later, 15: linked.targets])
        let group = plan.group
        for (r, x) in plan.rounds[..<group.first].enumerated() {
          round(r, 0)
          row("bodyLinkInvert", x.nodes.count)
          run.barrier()
          guard !x.targets.isEmpty else { continue }
          round(r, 1)
          row("bodyLinkReduce", x.columns)
          run.barrier()
        }
        if group.last < plan.rounds.count {
          set([13: linked.rounds])
          round(plan.rounds.count, 0)
          run.single("bodyLinkRounds", threads: LinkPlan.threads)
          dispatches += 1
          run.barrier()
          set([13: linked.said])
        }
        for (r, x) in plan.rounds[..<group.last].enumerated().reversed() {
          round(r, 0)
          row("bodyLinkSolve", x.nodes.count)
          run.barrier()
        }
      }
      /// Works them out, and gives it to the bodies and the joints.
      func solve(_ how: Int) {
        work(how)
        set([6: linked.joints, 10: linked.members])
        pass(0, how)
        row("bodyLinkApply", links.count)
        row("bodyLinkTake", links.bodies.count)
        run.barrier()
        touch("bodyLinkTell", how, felt, linked.sums)
      }
      /// Gives back what motors could not do.
      func owe() {
        guard links.hasMotors else { return }
        set([10: linked.members, 11: linked.holds])
        row("bodyLinkOwed", links.bodies.count)
        run.barrier()
      }
      set([14: linked.light])
      for step in 0..<steps {
        set([8: base, 13: given])
        pull(step)
        set([3: linked.sums, 6: linked.joints, 13: linked.said])
        if step == 0 { row("bodyLinkClear", max(n, plan.nodes.count)) }
        row("bodyLinkAgain", links.count)
        run.barrier()
        if step == 0 { touch("bodyLinkPress", Self.again, linked.sums, linked.sums) }
        set([3: linked.sums, 8: base, 10: linked.members, 11: linked.holds])
        row("bodyLinkPull", links.bodies.count)
        if let woven = linked.woven {
          set([7: woven.awake])
          row("bodyLinkSleep", links.wholeCount + 1)
        }
        run.barrier()
        if let woven = linked.woven {
          set([6: woven.wholes])
          row("bodyLinkLoad", links.bodies.count)
          run.barrier()
          // How all would go on if the cloth did nothing more, and how each gives way when it does. That none feels it is the same to these kernels as a tick that came to a halt.
          set([5: woven.awake])
          work(Self.again)
          set([5: ctl])
        }
        weave(step)
        touch("bodyLinkPress", Self.apart, linked.sums, linked.sums)
        solve(Self.apart)
        row("bodyLinkDrift", n)
        if !order.leads.isEmpty { lead(step + 1) }
        run.barrier()
        owe()
        touch("bodyLinkPress", Self.rest, linked.sums, linked.sums)
        solve(Self.rest)
        owe()
      }
      if input.bounces { touch("bodyLinkPress", Self.bounce, linked.sums, linked.sums) }
      if isLast {
        set([6: linked.joints, 8: linked.worst])
        row("bodyLinkEnd", links.count)
        if links.snaps {
          run.barrier()
          run.buffer("torn", 7)
          row("bodyLinkSnap", links.count)
        }
      }
      set([6: joints, 7: new.rows, 8: base, 9: from, 10: sorted, 11: bins, 13: given, 15: arms])
    } else {
      for step in 0..<steps {
        pull(step)
        run.barrier()
        join(Self.again)
        if step == 0 { press(Self.again) }
        weave(step)
        join(Self.apart)
        press(Self.apart)
        row("bodyDrift", n)
        if !order.leads.isEmpty { lead(step + 1) }
        run.barrier()
        join(isLast && step == steps - 1 ? Self.told : Self.rest)
        press(Self.rest)
      }
      if input.bounces { press(Self.bounce) }
    }

    row("bodyEnd", n)
    if groups > 0 {
      set([14: hits])
      sized("bodyHits", Self.ofRows)
      run.barrier()
    }
    if isLast, groups > 0 {
      run.buffer("broken", 8)
      row("bodyBreak", groups)
    }
    run.barrier()
    if let tied {
      // What pushes the bodies that ties hold, and what the ties bear by that.
      set([3: tied.knots, 14: tied.loads])
      sized("bodyTieLoad", Self.ofRows)
      if isFirst, !order.pushes.isEmpty {
        run.buffer("pushes", 8, offset: at.push * MemoryLayout<BodyPush>.stride)
        row("bodyTiePush", order.pushes.count)
      }
      run.barrier()
    }
    guard isLast else { return }
    if let tied {
      let old = tied.strain[turn], new = tied.strain[1 - turn], knots = tied.input.knots.count, ties = tied.input.ties.count
      row("bodyTieSum", knots)
      run.barrier()
      pass(0)
      set([6: tied.links, 8: tied.held, 10: tied.forces[turn], 11: tied.forces[1 - turn], 12: tied.cut, 13: tied.peaks])
      row("bodyTieForce", knots)
      run.barrier()
      for i in 0..<max(TieRoom.rounds, TieRoom.soon) {
        if i < TieRoom.rounds {
          pass(32 + input.colors.count)
          set([9: i == 0 ? old : i % 2 == 1 ? tied.strain[2] : new, 10: i % 2 == 0 ? tied.strain[2] : new, 11: tied.forces[1 - turn]])
          row("bodyTieRound", knots)
        }
        if i < TieRoom.soon {
          // What comes suddenly, beside that.
          pass(32 + input.colors.count, 2 + i)
          set([9: tied.sudden[1 - i % 2], 10: tied.sudden[i % 2]])
          table.setAddress(tied.forces[1 - turn].gpuAddress + UInt64(TieRoom.kept.forces * knots), index: 11)
          row("bodyTieRound", knots)
        }
        run.barrier()
      }
      set([6: tied.ties, 9: new, 10: tied.sudden[1 - TieRoom.soon % 2], 11: tied.bears])
      row("bodyTieStress", ties)
      run.barrier()
      run.buffer("snaps", 8)
      row("bodyTieSnap", ties)
      run.barrier()
    }
    if cloth != nil {
      cloth!.end(ctl, from: order.from.buffer, to: order.to.buffer, at: clothFrom)
      back()
      dispatches += cloth!.dispatches
    }
    run.buffer("records", 8)
    row("bodyRecord", Numbers.count)
    run.barrier()
  }
}
