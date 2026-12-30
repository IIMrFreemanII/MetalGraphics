import Foundation
import MetalGraphicsSimulation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import os
import simd

/// Water that falls, splashes, comes to rest and carries things, worked out on the GPU (docs/Effects.md ▸ Water).
///
/// Particles carry the water and its speed, eight for a full cell, and a grid keeps it from being squeezed. How the shaders do that is in Water.metal. The same steps give the
/// same water, bit for bit.
///
/// Use it from one thread at a time.
public final class WaterSolver {
  /// Raised whenever the same steps come out in another way.
  public static let version = 1
  /// The usual step, a tick of a timeline.
  public static let tick: Float = 1 / 120
  /// Particles in a full cell.
  public static let full = 8
  /// The radius of the ball that a particle on its own is, in cells.
  public static let dropRadius: Float = 0.3102
  /// kg/m³
  public static let density: Float = 1000
  /// The most cells that a particle goes in a step.
  public static let farthest: Float = 6
  /// The most solid things and bodies together.
  public static let mostSolids = 32
  /// Steps that may be on their way to the GPU at once.
  static let ahead = 3
  static let parts = ["sort", "to the grid", "solids", "pressure", "move"]
  /// Of a litre of water that is as wild as can be, how many litres of air it takes with it in a second. Chosen, not measured.
  static let catches: Float = 3
  /// How many balls of foam or spray come from a particle in a second where it is as wild. Chosen by how it looks.
  private static let tears: Float = 12
  /// The mean radius of a ball of spray or foam, in cells. They go from half of it to half as much again.
  static let beadRadius: Float = 0.05
  /// How fast a bubble of more than a millimetre rises, in m/s (Dev and others 2024, arXiv 2311.17572).
  static let rises: Float = 0.22
  /// kg/m³ of the air, and how much a ball is held back by it.
  private static let air: Float = 1.2, drag: Float = 0.47

  public let box: WaterBox
  /// Nil for water without any.
  public let spray: WaterSpray?
  /// The part of its own speed that a particle keeps beside what the grid says: 0 for thick, calm water, 1 for wild splashes.
  public var splash: Float = 0.9
  /// How often the pressure is made better. Each time leaves about a quarter of what was wrong.
  public var rounds = 5
  /// The same for what moves particles apart where there are too many.
  public var roundsApart = 2
  /// Whether `State.passes` has times. They cost some time themselves.
  public var measuresPasses = false { didSet { if measuresPasses, !hasClock { AirFrame.time(frames, device); hasClock = true } } }
  public private(set) var steps = 0

  private let device: any MTLDevice
  private let work: GPUWork
  private let pipelines: GPUPipelines
  private let residency: any MTLResidencySet
  /// Bytes of what never grows.
  private let fixed: Int
  private let frames: [AirFrame]
  private var hasClock = false
  private let outcome = OSAllocatedUnfairLock(initialState: Outcome())
  private struct Outcome { var milliseconds = 0.0, passes = [String: Double]() }

  // By particle: those that are, and those they are sorted into.
  private var places, ways, bends: [any MTLBuffer]
  private var order: any MTLBuffer
  private var turn = 0
  private var capacity = 0
  // By cell, and for the pressure with those of its coarser levels after them.
  private let counts, firsts, sums, away, nearest, open, whose, level, mended, speed, next: any MTLBuffer
  private let weights, guess, wrong, crowd, press, shove, way, turned, apart: any MTLBuffer
  // By block.
  private let marks, live, list, starts, tally, heaps: any MTLBuffer
  // By solid, and single numbers.
  private let gives, still, state, search: any MTLBuffer
  private var grips: any MTLBuffer
  /// How many balls of spray come from each 64 particles, where theirs begin, and the sums on the way there. Then the balls themselves.
  private var births = [any MTLBuffer]()
  private var beads: (any MTLBuffer)?
  private static let beadBytes = 32
  private let levels: [(cells: SIMD3<Int>, first: Int)]

  /// Where the water was after some step, as far as it is known: which blocks had some, how many particles there were, and where the next ball of spray goes.
  fileprivate struct Known: Sendable { var step = 0, marks: [Bool], count = 0, next = 0 }
  private var known: Known
  /// What the steps that are done told, up to `takeHeard()`.
  private var heard = [(step: Int, heard: WaterHeard)]()
  /// How many particles have ever come, how many of them since `known`, by step, and the part of a particle that each jet has still to give.
  private var born = 0, recent = [(step: Int, count: Int)](), owed = [Double]()
  private var touching: (obstacles: [AirObstacle], masks: [UInt32], from: Int)?
  private var lastBodies = [WaterBody](), lastTime: Float = WaterSolver.tick
  private var found = State()

  public init(_ box: WaterBox, spray: WaterSpray? = nil, on device: any MTLDevice) throws {
    self.box = box
    self.spray = spray.map { WaterSpray(spray: max(0, $0.spray), foam: max(0, $0.foam), lasts: max(0.05, $0.lasts), most: min(max(1024, $0.most), 1 << 20)) }
    self.device = device
    work = try GPUWork(on: device)
    pipelines = try airKernels.pipelines(on: device)
    residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    frames = try (0..<Self.ahead).map { _ in try AirFrame(device, parts: Self.parts, exact: true) }
    let n = box.grid, all = n.x * n.y * n.z, blocks = all / 512
    var levels = [(cells: n, first: 0)], size = n, first = all
    while size.max() > 4 {
      size = (size &+ 1) / 2
      levels.append((size, first))
      first += size.x * size.y * size.z
    }
    self.levels = levels
    var made = [any MTLBuffer]()
    func room(_ bytes: Int) throws -> any MTLBuffer {
      guard let b = device.makeBuffer(length: max(bytes, 256), options: .storageModePrivate) else { throw EffectError("There is no memory for the water.") }
      made.append(b)
      return b
    }
    (counts, firsts, sums, away, nearest) = try (room(4 * all), room(4 * all), room(32 * all), room(4 * all), room(4 * all))
    (open, whose, level, mended, speed, next) = try (room(16 * all), room(4 * all), room(8 * all), room(8 * all), room(16 * all), room(16 * all))
    (weights, guess, wrong, crowd) = try (room(16 * first), room(4 * first), room(4 * first), room(4 * first))
    (press, shove, way, turned, apart) = try (room(4 * all), room(4 * all), room(4 * all), room(4 * all), room(16 * all))
    (marks, live, list, starts, tally, heaps) = try (room(4 * blocks), room(4 * blocks), room(4 * blocks), room(4 * blocks), room(4 * (blocks / 64 + 1)), room(4 * blocks))
    (gives, still, state, search, grips) = try (room(48 * Self.mostSolids), room(48 * Self.mostSolids), room(64), room(64), room(256))
    (places, ways, bends, order) = ([], [], [], state)
    if let spray = self.spray { beads = try room(Self.beadBytes * spray.most) }
    known = Known(marks: Array(repeating: false, count: blocks))
    fixed = made.reduce(-grips.length) { $0 + $1.length }
    for b in made { residency.addAllocation(b) }
    residency.commit()
    work.queue.addResidencySet(residency)
    try grow(4096, copying: 0)
    try run { encoder, _ in for b in made where b !== self.grips { encoder.fill(buffer: b, range: 0..<b.length, value: 0) } }
  }
  deinit { work.settle() }

  // As the shaders take them.
  private struct Tank { var box: SIMD4<Float>, cells, blocks, room: SIMD4<Int32>, pull, keep: SIMD4<Float>, count: SIMD4<UInt32> }
  private struct Jet { var place, way: SIMD4<Float>, which: SIMD4<UInt32> }
  private struct Mover { var speed, spin, place: SIMD4<Float> }
  private struct Load { var mass, x, y, z: SIMD4<Float>, which: SIMD4<UInt32> }
  private struct Level { var cells, above, how: SIMD4<Int32> }
  private struct Froth { var rates, cuts, wind, rise: SIMD4<Float>, count: SIMD4<UInt32> }

  // MARK: Memory

  /// Room for so many particles, with those that are there already.
  private func grow(_ needed: Int, copying count: Int) throws {
    guard needed > capacity else { return }
    let size = max(needed, capacity + capacity / 2), had = capacity > 0 ? [places[turn], ways[turn], bends[turn]] : [], old = places + ways + bends + births + (capacity > 0 ? [order] : [])
    func room(_ bytes: Int) throws -> any MTLBuffer {
      guard let b = device.makeBuffer(length: bytes, options: .storageModePrivate) else { throw EffectError("There is no memory for so much water.") }
      residency.addAllocation(b)
      return b
    }
    func pair(_ bytes: Int) throws -> [any MTLBuffer] { try [room(size * bytes), room(size * bytes)] }
    (places, ways, bends) = try (pair(16), pair(16), pair(24))
    order = try room(size * 4)
    births = try [room(4 * (size / 64 + 1)), room(4 * (size / 64 + 1)), room(4 * (size / 4096 + 1))]
    residency.commit()
    capacity = size
    if count > 0 {
      try run { encoder, _ in
        for (from, to) in zip(had, [self.places[self.turn], self.ways[self.turn], self.bends[self.turn]]) {
          encoder.copy(sourceBuffer: from, sourceOffset: 0, destinationBuffer: to, destinationOffset: 0, size: count * (from === had[2] ? 24 : 16))
        }
      }
    }
    if !old.isEmpty {
      try work.wait(for: work.count)
      for b in old { residency.removeAllocation(b) }
      residency.commit()
    }
  }
  /// Work beside the steps, and waits for it.
  private func run(_ body: (any MTL4ComputeCommandEncoder, AirFrame) throws -> Void) throws {
    let frame = try AirFrame(device)
    frame.begin()
    guard let encoder = frame.command.makeComputeCommandEncoder() else { frame.command.endCommandBuffer(); throw EffectError("The GPU takes no more work.") }
    encoder.barrier(afterQueueStages: [.dispatch, .blit], beforeStages: [.dispatch, .blit], visibilityOptions: .device)
    defer { if frame.value == 0 { encoder.endEncoding(); frame.command.endCommandBuffer() } }
    try body(encoder, frame)
    frame.residency.commit()
    encoder.endEncoding()
    frame.command.endCommandBuffer()
    frame.value = work.commit(frame.command) { [frame] _ in withExtendedLifetime(frame) {} }
    try work.wait(for: frame.value)
  }

  // MARK: Water that is there from the start

  /// Puts water where it is not yet, before the first step or between two. What is in something solid is left out.
  public func fill(_ fills: [WaterFill], obstacles: [AirObstacle] = [], time: Float = WaterSolver.tick) throws {
    try finish()
    var spots = [SIMD4<Float>](), speeds = [SIMD4<Float>]()
    let h = box.cell / 2, corner = box.corner, inside = box.cells &* 2
    for fill in fills {
      let middle = fill.position, back = fill.rotation.inverse, reach = fill.shape.reach
      let low = simd_max(SIMD3<Int>(((middle - reach - box.origin) / h).rounded(.down)), .zero), high = simd_min(SIMD3<Int>(((middle + reach - box.origin) / h).rounded(.up)), inside &- 1)
      guard all(low .<= high) else { continue }
      let velocity = SIMD4(fill.velocity * time / box.cell, 0)
      for z in low.z...high.z { for y in low.y...high.y { for x in low.x...high.x {
        // In the middle of an eighth of a cell, and a little beside it.
        let number = UInt32(truncatingIfNeeded: born + spots.count)
        let chance = SIMD3<Float>(SIMD3<UInt32>(number &* 3_518_319_155, number &* 2_882_110_345, number &* 2_360_945_575) &>> 8) / 16_777_216
        let p = box.origin + h * (SIMD3(Float(x), Float(y), Float(z)) + 0.5 + 0.4 * (chance - 0.5))
        guard p.y < fill.top, fill.shape.distance(back.act(p - middle)) < 0 else { continue }
        guard !obstacles.contains(where: { $0.shape.distance($0.rotation.inverse.act(p - $0.position)) < 0.1 * box.cell }) else { continue }
        spots.append(SIMD4((p - corner) / box.cell, Float(bitPattern: number)))
        speeds.append(velocity)
      } } }
    }
    guard !spots.isEmpty else { return }
    try add(spots, speeds)
    born += spots.count
  }
  private func add(_ spots: [SIMD4<Float>], _ speeds: [SIMD4<Float>]) throws {
    let had = known.count, count = had + spots.count
    try grow(count, copying: had)
    guard let from = device.makeBuffer(length: spots.count * 56, options: .storageModeShared) else { throw EffectError("There is no memory for so much water.") }
    let m = from.contents()
    spots.withUnsafeBytes { m.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    speeds.withUnsafeBytes { (m + 16 * spots.count).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    memset(m + 32 * spots.count, 0, 24 * spots.count)
    for p in spots { known.marks[block(SIMD3<Int>(SIMD3(p.x, p.y, p.z)) / 8)] = true }
    known.count = count
    found.particles += spots.count
    try run { encoder, frame in
      frame.residency.addAllocation(from)
      self.each { b, at, size in encoder.copy(sourceBuffer: from, sourceOffset: at * spots.count, destinationBuffer: b, destinationOffset: size * had, size: size * spots.count) }
      try self.writeKnown(encoder, frame)
    }
  }
  /// Tells the GPU what is known.
  private func writeKnown(_ encoder: any MTL4ComputeCommandEncoder, _ frame: AirFrame) throws {
    let blocks = known.marks.count, m = try frame.room("known", blocks + 8, of: UInt32.self, device)
    m.update(repeating: 0, count: 8)
    (m[0], m[4]) = (UInt32(known.count), UInt32(known.next))
    for (i, mark) in known.marks.enumerated() { m[8 + i] = mark ? 1 : 0 }
    let from = frame.buffer("known")
    encoder.copy(sourceBuffer: from, sourceOffset: 0, destinationBuffer: state, destinationOffset: 0, size: 32)
    encoder.copy(sourceBuffer: from, sourceOffset: 32, destinationBuffer: marks, destinationOffset: 0, size: 4 * blocks)
  }
  private func block(_ c: SIMD3<Int>) -> Int { c.x + box.blocks.x * (c.y + box.blocks.y * c.z) }

  // MARK: A step

  /// Works out the water `time` seconds on. It comes back at once, unless the GPU is three steps behind.
  public func step(_ time: Float = WaterSolver.tick, _ input: WaterInput = WaterInput()) throws {
    guard time > 0, time <= 0.1 else { throw EffectError("A step is at most a tenth of a second.") }
    guard input.obstacles.count + input.bodies.count <= Self.mostSolids else { throw EffectError("Water meets at most \(Self.mostSolids) objects.") }
    guard input.bodies.allSatisfy({ $0.mass > 0 && $0.inertia.min() > 0 }) else { throw EffectError("What floats needs a mass.") }
    let frame = frames[steps % Self.ahead]
    try wait(for: frame.value)
    note()
    (lastBodies, lastTime) = (input.bodies, time)
    let h = box.cell, each = Double(h * h * h) / Double(Self.full), grid = box.grid, blocks = box.blocks, all = known.marks.count

    // What the jets give.
    if owed.count != input.jets.count { owed = Array(repeating: 0, count: input.jets.count) }
    var jets = [Jet](), new = 0
    for (k, j) in input.jets.enumerated() {
      owed[k] += Double(j.flow) * Double(time) / each
      let count = Int(owed[k])
      owed[k] -= Double(count)
      guard count > 0 else { continue }
      jets.append(Jet(place: SIMD4((j.position - box.corner) / h, j.radius / h), way: SIMD4(j.velocity * time / h, 0), which: [UInt32(new), UInt32(count), UInt32(truncatingIfNeeded: born + new), 0]))
      new += count
    }
    let had = known.count + recent.reduce(0) { $0 + $1.count }
    guard had + new > 0 else {
      steps += 1
      (known.step, frame.value, frame.used) = (steps, 0, nil)
      heard.append((steps, WaterHeard()))
      return
    }
    guard had + new <= 24_000_000 else { throw EffectError("That is more water than 24 million particles. Take larger cells.") }
    if had + new > capacity {
      try finish()
      try grow(known.count + new, copying: known.count)
    }
    born += new
    let particles = known.count + recent.reduce(0) { $0 + $1.count } + new, slots = bound(jets)
    recent.append((steps, new))

    frame.begin()
    var submitted = false
    defer { if !submitted { frame.command.endCommandBuffer() } }
    // What is around.
    let things = input.bodies.map(\.obstacle) + input.obstacles, pull = input.gravity * time * time / h
    let solids = try frame.room("solids", max(1, things.count), of: AirSolver.Solid.self, device), movers = try frame.room("movers", Self.mostSolids, of: Mover.self, device)
    for (i, o) in things.enumerated() {
      solids[i] = try AirSolver.Solid(o.shape, o.position, o.rotation, speed: o.velocity, spin: o.spin, in: frame, device)
      movers[i] = Mover(speed: SIMD4(o.velocity * time / h + (i < input.bodies.count ? pull : .zero), 0), spin: SIMD4(o.spin * time, 0), place: SIMD4((o.position - box.corner) / h, 0))
    }
    let masks = touches(input), touch = try frame.room("touch", all, of: UInt32.self, device)
    masks.withUnsafeBufferPointer { touch.update(from: $0.baseAddress!, count: all) }
    // The bodies, and the blocks beside each.
    var pairs = [SIMD2<UInt32>]()
    let loads = try frame.room("loads", Self.mostSolids, of: Load.self, device), water = Self.density * h * h * h
    for (i, b) in input.bodies.enumerated() {
      let first = pairs.count
      for k in masks.indices where masks[k] >> UInt32(i) & 1 == 1 { pairs.append([UInt32(i), UInt32(k)]) }
      let r = simd_float3x3(b.obstacle.rotation), i3 = r * simd_float3x3(diagonal: water * h * h / b.inertia) * r.transpose
      loads[i] = Load(mass: [water / b.mass, 0, 0, 0], x: SIMD4(i3[0], 0), y: SIMD4(i3[1], 0), z: SIMD4(i3[2], 0), which: [UInt32(i), UInt32(first), UInt32(pairs.count - first), 0])
    }
    let floats = !pairs.isEmpty
    if floats {
      let list = try frame.room("pairs", pairs.count, of: SIMD2<UInt32>.self, device)
      pairs.withUnsafeBufferPointer { list.update(from: $0.baseAddress!, count: $0.count) }
      if grips.length < 32 * pairs.count {
        try work.wait(for: work.count)
        guard let larger = device.makeBuffer(length: 48 * pairs.count, options: .storageModePrivate) else { throw EffectError("There is no memory for the water.") }
        residency.removeAllocation(grips)
        residency.addAllocation(larger)
        residency.commit()
        grips = larger
      }
    }
    let tank = try frame.room("tank", 1, of: Tank.self, device)
    tank[0] = Tank(box: SIMD4(box.corner, h), cells: SIMD4(SIMD3<Int32>(truncatingIfNeeded: grid), Int32(box.closed.rawValue)), blocks: SIMD4(SIMD3<Int32>(truncatingIfNeeded: blocks), Int32(all)),
                   room: SIMD4(SIMD3<Int32>(truncatingIfNeeded: box.cells &+ 1), Int32(bitPattern: input.bodies.count == 32 ? .max : (1 << UInt32(input.bodies.count)) - 1)), pull: SIMD4(pull, time),
                   keep: [splash, 1, Self.farthest, 2], count: [UInt32(new), UInt32(slots), 0, 0])
    let scales = try frame.room("levels", levels.count * 8, of: Level.self, device)
    /// `other` is the level that is looked at beside it, or itself for none.
    func scale(_ l: Int, _ other: Int, _ color: Int) -> Int {
      let i = l * 8 + (other > l ? 4 : other < l ? 2 : 0) + color
      func place(_ l: Int) -> SIMD4<Int32> { SIMD4(SIMD3<Int32>(truncatingIfNeeded: levels[l].cells), Int32(levels[l].first)) }
      scales[i] = Level(cells: place(l), above: place(other), how: [l < 3 ? Int32(8 >> l) : 0, Int32(color), l == 3 ? 1 : 0, 0])
      return i * MemoryLayout<Level>.stride
    }
    // Whole numbers that shaders are given: 0, 1, 2, how many blocks, how many slots and where their sums go.
    let numbers = try frame.room("numbers", 16, of: UInt32.self, device)
    let groups = (particles + 63) / 64
    for (i, n) in [0, 1, 2, 3, all, 1, slots, 2, groups, 3].enumerated() { numbers[i] = UInt32(n) }
    let spouts = try frame.room("jets", max(1, jets.count), of: Jet.self, device)
    for (i, j) in jets.enumerated() { spouts[i] = j }
    _ = try frame.room("report", 5, of: UInt32.self, device)
    _ = try frame.room("bits", all / 32 + 1, of: UInt32.self, device)
    frame.seconds = time
    try frame.room("told", 16, of: UInt32.self, device).update(repeating: 0, count: 16)
    let rate = time / h, most = spray?.most ?? 1024, up = simd_length(pull) > 0 ? -simd_normalize(pull) : .zero
    let balls = Self.tears * time
    try frame.room("froth", 1, of: Froth.self, device)[0] = Froth(
      rates: [balls * (spray?.foam ?? 0), balls * (spray?.spray ?? 0), spray?.lasts ?? 1, Self.beadRadius], cuts: [0.5 * rate, 2 * rate, 2.25 * rate * rate, 25 * rate * rate],
      wind: SIMD4(input.wind * rate, 0.375 * Self.air / Self.density * Self.drag), rise: SIMD4(up * Self.rises * rate, Float(bitPattern: UInt32(truncatingIfNeeded: steps))),
      count: [UInt32(most), UInt32(max(64, Int(2 * Float(most) * time / (spray?.lasts ?? 1)))), UInt32(groups), 0])
    let notes = (particles + 255) / 256
    _ = try frame.room("notes", notes, of: SIMD4<Float>.self, device)

    guard let encoder = frame.command.makeComputeCommandEncoder() else { throw EffectError("The GPU takes no more work.") }
    var ended = false
    defer { if !ended { encoder.endEncoding() } }
    encoder.barrier(afterQueueStages: [.dispatch, .blit], beforeStages: [.dispatch, .blit], visibilityOptions: .device)
    let run = GPUPass(encoder, frame, pipelines), cells = SIMD3(8, 8, 8 * slots)
    func set(_ list: KeyValuePairs<Int, any MTLBuffer>) { for (i, b) in list { run.table.setAddress(b.gpuAddress, index: i) } }
    func number(_ i: Int, at index: Int) { run.buffer("numbers", index, offset: 4 * i) }
    run.buffer("tank", 0)
    run.time(0, measuresPasses)

    // New ones, then which blocks there are.
    set([1: state, 3: places[turn], 4: ways[turn], 5: bends[turn], 6: marks])
    for (i, j) in jets.enumerated() {
      run.buffer("jets", 7, offset: i * MemoryLayout<Jet>.stride)
      run.row("waterPour", Int(j.which.y))
    }
    if new > 0 {
      run.barrier()
      run.row("waterMore", 1)
      run.barrier()
    }
    set([3: marks, 4: live])
    run.row("waterSpread", all)
    run.barrier()
    count(live, all, number: 4, into: starts)
    set([2: list, 3: live, 6: starts])
    run.row("waterList", all)
    run.barrier()
    func count(_ each: any MTLBuffer, _ n: Int, number i: Int, into starts: any MTLBuffer) {
      set([1: state, 3: each, 4: tally, 6: starts])
      number(i, at: 5)
      run.row("waterTally", (n + 63) / 64)
      run.barrier()
      run.row("waterLine", 1)
      run.barrier()
      run.row("waterStarts", (n + 63) / 64)
      run.barrier()
    }
    // The particles in the order of the blocks and cells.
    set([3: sums, 4: counts, 5: shove])
    run("waterClear", cells)
    run.barrier()
    set([3: places[turn]])
    run.row("waterTell", particles)
    run.barrier()
    set([5: heaps])
    run.row("waterHeap", slots)
    run.barrier()
    count(heaps, slots, number: 6, into: starts)
    set([4: counts, 5: starts, 6: firsts])
    run.row("waterFirst", slots)
    run.barrier()
    set([3: places[turn], 7: order])
    run.row("waterDrop", particles)
    run.barrier()
    run("waterSettle", cells)
    run.barrier()
    set([4: ways[turn], 5: bends[turn], 8: places[1 - turn], 9: ways[1 - turn], 10: bends[1 - turn]])
    run.row("waterGather", particles)
    run.barrier()
    run.row("waterCount", 1)
    run.barrier()
    turn = 1 - turn
    run.time(1, measuresPasses)

    set([3: places[turn], 4: ways[turn], 5: bends[turn], 6: sums])
    run.row("waterGive", particles)
    run.time(2, measuresPasses)
    run.buffer("solids", 3)
    run.buffer("touch", 4)
    set([5: away, 6: nearest])
    run("waterWalls", cells)
    run.barrier()
    set([3: away, 4: nearest, 5: open, 6: whose])
    run("waterOpen", cells)
    run.barrier()
    set([3: sums, 4: open, 5: speed])
    run("waterSpeed", cells)
    run.barrier()
    run.buffer("touch", 5)
    // What is over is only needed until it is known how far that moves the particles apart.
    set([6: level, 7: apart])
    run("waterLevel", cells)
    run.barrier()
    for (from, to) in [(level, mended), (mended, level), (level, mended)] {
      set([6: from, 7: to])
      run("waterMend", cells)
      run.barrier()
    }
    run.time(3, measuresPasses)

    // The pressure. What floats goes by its weight and by what the depth does to its skin; then it and the water are found together.
    func weigh() {
      set([1: state, 2: list, 3: open, 4: whose, 5: mended, 6: speed, 8: weights, 9: wrong, 10: press, 11: crowd, 12: apart])
      run.buffer("movers", 7)
      run("waterWeigh", cells)
      run.barrier()
    }
    weigh()
    /// 0 for the first time, 1 for a way to go and 2 for the pressure as it is at last.
    func grip(_ what: Int, _ pressure: any MTLBuffer) {
      guard floats else { return }
      set([1: open, 2: whose, 3: weights, 4: pressure, 5: away, 8: grips, 10: live])
      run.buffer("pairs", 6)
      run.buffer("movers", 7)
      number(what == 0 ? 1 : 0, at: 9)
      run.sums("waterGrip", blocks: pairs.count)
      run.barrier()
      run.buffer("loads", 1)
      set([2: grips, 3: gives])
      run.buffer("movers", 4)
      number(what, at: 5)
      run.row("waterHeave", input.bodies.count)
      run.barrier()
      set([1: state, 2: list])
    }
    if floats {
      grip(0, press)
      weigh()
    }
    func size(_ l: Int, half: Bool = false) -> SIMD3<Int> {
      if l < 3 { let m = 8 >> l; return [half ? m / 2 : m, m, m * slots] }
      let n = levels[l].cells
      return [half ? (n.x + 1) / 2 : n.x, n.y, n.z]
    }
    set([3: weights])
    for l in 1..<levels.count {
      run.buffer("levels", 4, offset: scale(l, l - 1, 0))
      set([5: live])
      run("waterJoin", size(l))
      run.barrier()
    }
    func relax(_ l: Int, _ color: Int) {
      run.buffer("levels", 4, offset: scale(l, l, color))
      run("waterRelax", size(l, half: true))
      run.barrier()
    }
    func better(_ wrong: any MTLBuffer) {
      set([3: weights, 5: guess, 6: wrong, 7: live])
      for l in levels.indices {
        run.buffer("levels", 4, offset: scale(l, l, 0))
        run("waterBegin", size(l))
        run.barrier()
        relax(l, 1)
        guard l + 1 < levels.count else {
          for _ in 0..<6 { relax(l, 0); relax(l, 1) }
          relax(l, 0)
          break
        }
        run.buffer("levels", 4, offset: scale(l + 1, l, 0))
        run("waterRest", size(l + 1))
        run.barrier()
      }
      for l in (0..<levels.count - 1).reversed() {
        run.buffer("levels", 4, offset: scale(l, l + 1, 0))
        run("waterRefine", size(l))
        run.barrier()
        relax(l, 1)
        relax(l, 0)
      }
    }
    /// Finds `press` for what is `wrong`. Bodies give way to it only when they are `free`.
    func solve(_ wrong: any MTLBuffer, _ press: any MTLBuffer, _ rounds: Int, free: Bool) {
      func seek(_ what: Int) {
        set([7: tally])
        run.table.setAddress(search.gpuAddress + (free ? 0 : 32), index: 8)
        run.row("waterFold", (slots + 63) / 64)
        run.barrier()
        number(what, at: 9)
        run.row("waterSeek", 1)
        run.barrier()
      }
      for round in 0..<rounds {
        better(wrong)
        set([3: guess, 4: wrong, 5: weights, 6: heaps])
        run.sums("waterDot", blocks: slots)
        run.barrier()
        seek(round == 0 ? 0 : 2)
        set([3: guess, 5: way, 7: weights])
        run("waterWay", cells)
        run.barrier()
        if free { grip(1, way) }
        set([3: weights, 4: way, 5: turned, 6: heaps, 7: open, 8: whose, 9: free ? gives : still])
        run.buffer("touch", 10)
        run.sums("waterTurn", blocks: slots)
        run.barrier()
        seek(1)
        set([3: press, 4: wrong, 5: way, 6: turned, 7: weights])
        run("waterStride", cells)
        run.barrier()
      }
    }
    solve(wrong, press, rounds, free: true)
    grip(2, press)
    solve(crowd, shove, roundsApart, free: false)
    run.time(4, measuresPasses)

    // Back to the particles, which then go on.
    set([1: state, 2: list, 3: open, 4: mended, 5: press, 6: speed])
    run("waterPush", cells)
    run.barrier()
    for (from, to) in [(speed, next), (next, speed)] {
      set([3: from, 4: to])
      run("waterReach", cells)
      run.barrier()
    }
    set([3: open, 4: whose, 5: away, 7: speed, 8: next])
    run.buffer("movers", 6)
    run("waterHold", cells)
    run.barrier()
    set([4: mended, 5: shove, 7: apart])
    run("waterApart", cells)
    // What is torn off and stirred in goes by where the particles are now.
    set([3: places[turn], 4: ways[turn], 5: mended, 6: births[0]])
    run.buffer("froth", 2)
    run.buffer("told", 7)
    run.row("waterBear", groups)
    if let beads, let spray {
      run.barrier()
      set([3: births[0], 4: births[2], 6: births[1]])
      number(8, at: 5)
      run.row("waterTally", (groups + 63) / 64)
      run.barrier()
      run.row("waterLine", 1)
      run.barrier()
      run.row("waterStarts", (groups + 63) / 64)
      run.barrier()
      set([3: places[turn], 4: ways[turn], 5: mended, 7: beads])
      run.row("waterLay", groups)
      run.barrier()
      run.buffer("told", 7)
      run.row("waterNext", 1)
      set([1: live, 5: mended, 6: next, 8: beads, 9: state])
      run.buffer("solids", 3)
      run.buffer("touch", 4)
      run.row("waterDrift", spray.most)
      set([1: state])
    }
    encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: [.dispatch, .blit])
    encoder.fill(buffer: marks, range: 0..<4 * all, value: 0)
    encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
    set([2: apart, 3: places[turn], 4: ways[turn], 5: bends[turn], 6: next, 7: sums, 8: away, 9: whose, 11: marks])
    run.buffer("movers", 10)
    run.row("waterMove", particles)
    run.barrier()
    run.buffer("notes", 5)
    run.row("waterNote", notes)
    set([3: marks, 5: search])
    run.buffer("bits", 4)
    run.buffer("report", 6)
    run.row("waterReport", (all + 31) / 32)
    run.time(5, measuresPasses)
    encoder.endEncoding()
    ended = true
    frame.residency.commit()
    frame.command.endCommandBuffer()
    submitted = true
    let times = measuresPasses
    frame.value = work.commit(frame.command) { [pipelines, frame, outcome] feedback in
      withExtendedLifetime(pipelines) {}
      let time = (feedback.gpuEndTime - feedback.gpuStartTime) * 1000, passes = times ? frame.times() : [:]
      outcome.withLock { ($0.milliseconds, $0.passes) = (time, passes) }
    }
    steps += 1
    frame.used = [steps, notes]
  }

  /// How many blocks may have water in this step, or be beside some: at least as many as the GPU finds.
  private func bound(_ jets: [Jet]) -> Int {
    let n = box.blocks, gap = steps - known.step, reach = 1 + Int((Float(gap) * Self.farthest / 8).rounded(.up))
    var marks = known.marks
    for j in jets {
      let far = SIMD3(j.way.x, j.way.y, j.way.z) * Float(gap + 1), at = SIMD3(j.place.x, j.place.y, j.place.z), r = SIMD3<Float>(repeating: j.place.w + 1)
      let low = simd_max(SIMD3<Int>((simd_min(at, at + far) - r) / 8), .zero), high = simd_min(SIMD3<Int>((simd_max(at, at + far) + r) / 8), n &- 1)
      guard all(low .<= high) else { continue }
      for z in low.z...high.z { for y in low.y...high.y { for x in low.x...high.x { marks[x + n.x * (y + n.y * z)] = true } } }
    }
    // One axis after the other.
    for a in 0..<3 {
      let stride = [1, n.x, n.x * n.y][a], length = n[a]
      var next = marks
      marks.withUnsafeBufferPointer { m in
        next.withUnsafeMutableBufferPointer { out in
          for i in m.indices where m[i] {
            let place = i / stride % length
            for k in max(-reach, -place)...min(reach, length - 1 - place) { out[i + k * stride] = true }
          }
        }
      }
      marks = next
    }
    return max(1, marks.reduce(0) { $0 + ($1 ? 1 : 0) })
  }
  /// For each block a bit for each thing that is near: the bodies come first.
  private func touches(_ input: WaterInput) -> [UInt32] {
    let first = input.bodies.count
    if touching?.from != first || touching?.obstacles != input.obstacles {
      var masks = [UInt32](repeating: 0, count: known.marks.count)
      box.touch(input.obstacles, from: first, side: 8, near: 2, &masks)
      touching = (input.obstacles, masks, first)
    }
    var masks = touching!.masks
    box.touch(input.bodies.map(\.obstacle), from: 0, side: 8, near: 2, &masks)
    return masks
  }

  // MARK: What it found out

  /// Why macOS stopped the GPU at something that this solver gave it (docs/GPUStops.md); nil while all is well. All else throws from then on.
  public var stopReason: String? { work.stopReason }
  /// How many pieces of work it gave to the GPU, and up to which of them all are done.
  var pieces: (sent: UInt64, done: UInt64) { (work.count, work.done) }
  /// Whether the GPU is so far behind that the next step would wait for it.
  public var isBusy: Bool { work.isWaiting(for: frames[steps % Self.ahead].value) }
  private func wait(for value: UInt64) throws {
    try work.wait(for: value)
    if let stopReason { throw EffectError(stopReason) }
  }
  /// Waits for the steps on their way.
  public func finish() throws {
    try wait(for: work.count)
    note()
  }
  /// Takes in what the steps that are done have told.
  private func note() {
    for frame in frames.sorted(by: { ($0.used?[0] ?? 0) < ($1.used?[0] ?? 0) }) {
      guard let used = frame.used, frame.value > 0, frame.value <= work.done, used[0] > known.step,
        let report = frame.contents("report", of: UInt32.self), let bits = frame.contents("bits", of: UInt32.self), let notes = frame.contents("notes", of: SIMD4<Float>.self)
      else { continue }
      known.step = used[0]
      (known.count, known.next) = (Int(report[0]), Int(report[4]))
      for i in known.marks.indices { known.marks[i] = bits[i / 32] >> UInt32(i % 32) & 1 == 1 }
      recent.removeAll { $0.step < used[0] }
      var s = State(), speeds = 0.0, heights = 0.0, fastest: Float = 0
      for k in 0..<used[1] {
        speeds += Double(notes[k].x)
        heights += Double(notes[k].y)
        s.particles += Int(notes[k].z)
        fastest = max(fastest, notes[k].w)
      }
      s.blocks = Int(report[1])
      if let told = frame.contents("told", of: UInt32.self) {
        var h = WaterHeard()
        let caught = Float(told[0]) / 1024, fast = Float(told[1]) / 256, hits = Float(told[2]), speed = box.cell / frame.seconds
        h.air = caught * Self.catches * frame.seconds * box.cell * box.cell * box.cell / Float(Self.full) * 1000
        h.speed = caught > 0 ? fast / caught * speed : 0
        (h.drops, h.hits) = (hits, hits > 0 ? Float(told[3]) / 1024 / hits * speed : 0)
        h.size = hits > 0 ? Float(told[4]) / 4096 / hits * 2 * box.cell * 1000 : 0
        heard.append((used[0], h))
        (s.spray, s.foam, s.bubbles) = (Int(told[5]), Int(told[6]), Int(told[7]))
      }
      let first = Float(bitPattern: report[2]), left = Float(bitPattern: report[3]), rate = box.cell / lastTime, each = Double(box.cell * box.cell * box.cell) / Double(Self.full) * Double(Self.density)
      s.left = first > 0 ? (max(left, 0) / first).squareRoot() : 0
      s.fastest = fastest.squareRoot() * rate
      s.motion = 0.5 * each * speeds * Double(rate * rate)
      s.height = s.particles > 0 ? Float(heights / Double(s.particles)) * box.cell : 0
      found = s
    }
  }

  /// How the water is after a step.
  public struct State: Codable, Equatable, Sendable {
    public var particles = 0
    /// Litres.
    public var litres = 0.0
    /// Blocks of 512 cells that were worked out.
    public var blocks = 0
    public var bytes = 0
    /// Time on the GPU of the last step, and of each part of it when asked for with `measuresPasses`.
    public var milliseconds = 0.0, passes = [String: Double]()
    /// m/s
    public var fastest: Float = 0
    /// Joules of all that moves.
    public var motion = 0.0
    /// Metres that its middle is above the bottom of the room.
    public var height: Float = 0
    /// How many balls there are of each.
    public var spray = 0, foam = 0, bubbles = 0
    /// What the pressure left wrong, as a part of what was wrong before.
    public var left: Float = 0
    public init() {}
  }
  /// What could be heard in each step that nobody was told of yet, as far as it is known by now: the last few steps are still on their way.
  public func takeHeard() -> [(step: Int, heard: WaterHeard)] {
    note()
    defer { heard = [] }
    return heard
  }
  /// Without `waiting` it is what the last step that is done found out.
  public func state(waiting: Bool = true) throws -> State {
    if waiting { try finish() } else { note() }
    var s = found
    s.litres = Double(s.particles) * Double(box.cell * box.cell * box.cell) / Double(Self.full) * 1000
    s.bytes = fixed + ([grips, order] + places + ways + bends + births).reduce(0) { $0 + $1.length }
    (s.milliseconds, s.passes) = outcome.withLock { ($0.milliseconds, $0.passes) }
    return s
  }
  /// What the last step did to each of its bodies, beside gravity. It waits for that step.
  public func pushes(gravity: SIMD3<Float> = [0, -9.81, 0]) throws -> [WaterPush] {
    let frame = frames[(steps + Self.ahead - 1) % Self.ahead]
    try wait(for: frame.value)
    note()
    guard steps > 0, frame.value > 0, let movers = frame.contents("movers", of: Mover.self) else { return lastBodies.map { _ in WaterPush(velocity: .zero, spin: .zero) } }
    let rate = box.cell / lastTime
    return lastBodies.enumerated().map { i, b in
      let m = movers[i]
      return WaterPush(velocity: SIMD3(m.speed.x, m.speed.y, m.speed.z) * rate - b.obstacle.velocity - gravity * lastTime, spin: SIMD3(m.spin.x, m.spin.y, m.spin.z) / lastTime - b.obstacle.spin)
    }
  }

  // MARK: Pictures, and going back

  /// The water as it is now, for making its surface. It waits for the steps on their way.
  public func picture() throws -> WaterPicture {
    try finish()
    let n = known.count, blocks = known.marks.indices.filter { known.marks[$0] }.map(UInt32.init)
    guard n > 0 else { return try WaterPicture(box, positions: [], on: device) }
    guard let buffer = device.makeBuffer(length: n * WaterPicture.each, options: .storageModeShared) else { throw EffectError("There is no memory for a picture of the water.") }
    let frame = try AirFrame(device)
    frame.begin()
    guard let encoder = frame.command.makeComputeCommandEncoder() else { frame.command.endCommandBuffer(); throw EffectError("The GPU takes no more work.") }
    encoder.barrier(afterQueueStages: [.dispatch, .blit], beforeStages: .dispatch, visibilityOptions: .device)
    frame.residency.addAllocation(buffer)
    let rate = try frame.room("rate", 1, of: Float.self, device), run = GPUPass(encoder, frame, pipelines)
    rate[0] = box.cell / lastTime
    run.buffer("rate", 0)
    for (i, b) in [places[turn], ways[turn], buffer].enumerated() { run.table.setAddress(b.gpuAddress, index: i + 1) }
    run.row("waterPicture", n)
    var balls: (any MTLBuffer, Int)?
    if let spray, let beads {
      guard let to = device.makeBuffer(length: 16 * spray.most, options: .storageModeShared) else { throw EffectError("There is no memory for a picture of the spray.") }
      frame.residency.addAllocation(to)
      for (i, b) in [beads, to].enumerated() { run.table.setAddress(b.gpuAddress, index: i + 1) }
      run.row("waterBeads", spray.most)
      balls = (to, spray.most)
    }
    frame.residency.commit()
    encoder.endEncoding()
    frame.command.endCommandBuffer()
    frame.value = work.commit(frame.command) { [pipelines, frame] _ in withExtendedLifetime((pipelines, frame)) {} }
    return WaterPicture(box, buffer, count: n, blocks: blocks, beads: balls, made: (work, frame.value))
  }

  /// All that later steps go by.
  public final class Moment {
    let box: WaterBox, steps, born, count, next: Int, marks: [Bool], owed: [Double], time: Float
    /// Places, speeds and slopes, one after the other, and then the balls of spray and foam.
    let buffer: (any MTLBuffer)?
    let made: (by: GPUWork, piece: UInt64)?
    public var bytes: Int { buffer?.length ?? 0 }
    /// Whether the GPU has got it done.
    var isWhole: Bool { made.map { $0.by.done >= $0.piece } ?? true }
    fileprivate init(_ box: WaterBox, _ steps: Int, _ born: Int, _ known: Known, _ owed: [Double], _ time: Float, _ buffer: (any MTLBuffer)?, _ made: (GPUWork, UInt64)?) {
      (self.box, self.steps, self.born, count, next, marks) = (box, steps, born, known.count, known.next, known.marks)
      (self.owed, self.time, self.buffer) = (owed, time, buffer)
      self.made = made.map { ($0.0, $0.1) }
    }
  }
  public func save() throws -> Moment {
    try finish()
    let n = known.count
    guard n > 0 else { return Moment(box, steps, born, known, owed, lastTime, nil, nil) }
    let more = beads?.length ?? 0
    guard let buffer = device.makeBuffer(length: 56 * n + more, options: .storageModePrivate) else { throw EffectError("There is no memory to keep the water.") }
    try run { encoder, frame in
      frame.residency.addAllocation(buffer)
      self.each { b, at, size in encoder.copy(sourceBuffer: b, sourceOffset: 0, destinationBuffer: buffer, destinationOffset: at * n, size: size * n) }
      if let beads = self.beads { encoder.copy(sourceBuffer: beads, sourceOffset: 0, destinationBuffer: buffer, destinationOffset: 56 * n, size: more) }
    }
    return Moment(box, steps, born, known, owed, lastTime, buffer, (work, work.count))
  }
  public func restore(_ moment: Moment) throws {
    guard moment.box == box else { throw EffectError("That water is of another room.") }
    try finish()
    try grow(moment.count, copying: 0)
    (steps, born, owed, lastTime, recent) = (moment.steps, moment.born, moment.owed, moment.time, [])
    known = Known(step: moment.steps, marks: moment.marks, count: moment.count, next: moment.next)
    heard = []
    for frame in frames { frame.used = nil }
    lastBodies = []
    found = State()
    found.particles = moment.count
    try run { encoder, frame in
      if let buffer = moment.buffer {
        frame.residency.addAllocation(buffer)
        self.each { b, at, size in encoder.copy(sourceBuffer: buffer, sourceOffset: at * moment.count, destinationBuffer: b, destinationOffset: 0, size: size * moment.count) }
      }
      if let beads = self.beads {
        // One of a solver without spray has none.
        if let buffer = moment.buffer, buffer.length >= 56 * moment.count + beads.length {
          encoder.copy(sourceBuffer: buffer, sourceOffset: 56 * moment.count, destinationBuffer: beads, destinationOffset: 0, size: beads.length)
        } else { encoder.fill(buffer: beads, range: 0..<beads.length, value: 0) }
      }
      try self.writeKnown(encoder, frame)
    }
  }
  /// What is kept of every particle: where it begins and how many bytes it takes.
  private func each(_ body: (any MTLBuffer, Int, Int) -> Void) {
    body(places[turn], 0, 16)
    body(ways[turn], 16, 16)
    body(bends[turn], 32, 24)
  }

  /// The particles as plain numbers, by their numbers.
  public struct Particles: Equatable, Sendable {
    public var numbers = [UInt32]()
    /// In metres, and m/s.
    public var positions = [SIMD3<Float>](), velocities = [SIMD3<Float>]()
  }
  public func read() throws -> Particles {
    let (spots, speeds) = try raw()
    let rate = box.cell / lastTime
    var p = Particles()
    for i in spots.indices.sorted(by: { spots[$0].w.bitPattern < spots[$1].w.bitPattern }) where spots[i].x >= 0 {
      p.numbers.append(spots[i].w.bitPattern)
      p.positions.append(box.corner + box.cell * SIMD3(spots[i].x, spots[i].y, spots[i].z))
      p.velocities.append(rate * SIMD3(speeds[i].x, speeds[i].y, speeds[i].z))
    }
    return p
  }
  private func raw() throws -> (spots: [SIMD4<Float>], speeds: [SIMD4<Float>]) {
    try finish()
    let n = known.count
    guard n > 0 else { return ([], []) }
    guard let to = device.makeBuffer(length: 56 * n, options: .storageModeShared) else { throw EffectError("There is no memory to read the water.") }
    try run { encoder, frame in
      frame.residency.addAllocation(to)
      self.each { b, at, size in encoder.copy(sourceBuffer: b, sourceOffset: 0, destinationBuffer: to, destinationOffset: at * n, size: size * n) }
    }
    let m = to.contents()
    return (Array(UnsafeBufferPointer(start: m.assumingMemoryBound(to: SIMD4<Float>.self), count: n)),
            Array(UnsafeBufferPointer(start: (m + 16 * n).assumingMemoryBound(to: SIMD4<Float>.self), count: n)))
  }
}
