import Foundation
import MetalGraphicsSimulation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import os
import ProfilerRuntime
import simd

/// The stops that tests of an app ask for: from another package they do not see `GPUWork`.
enum AirWork { static var stops: OSAllocatedUnfairLock<[Int]> { GPUWork.stops } }

/// Air that flows and carries heat and smoke, worked out on the GPU step by step. docs/Effects.md says how.
///
/// The same box, with the same settings for every step, gives the same bits. Use it from one thread at a time.
public final class AirSolver {
  /// To be raised with every change of this file after which a step comes to something else. Pictures on disk then count no more. A change of the shaders is noticed by itself.
  static let version = 3
  /// A step of 1/120 s is one tick of the timeline.
  public static let tick: Float = 1 / 120
  /// The most obstacles there may be, things that burn among them, and the most sources.
  public static let most = 32
  /// So many steps are on their way at once. What a step found out tells the one so many later which blocks it needs.
  private static let ahead = 4
  /// Heat that a cubic metre of air takes for each kelvin, in J.
  private static let heatOfAir: Float = 1206

  /// The room. It may go along with something: `follow`.
  public private(set) var box: AirBox
  public private(set) var steps = 0
  /// Goes up with every step and every `restore`, for `steps` can go back. What the GPU still uses goes by it.
  private var turn = 0
  /// Seconds since the start.
  public private(set) var seconds: Double = 0
  /// Above so many cells no more blocks are taken in: smoke goes out there as through an open side.
  public var mostCells = 48 << 20
  /// Rounds of the multigrid for each step. One is enough, for each step starts from what an earlier one found.
  public var rounds = 1
  /// Air slower than this part of the fastest counts as still, away from smoke and heat.
  public var quiet: Float = 0.05
  /// Air with less smoke than this counts as clean, in grams in a cubic metre.
  public var faint: Float = 0.0005
  /// Grams of smoke that go from every cubic metre in a second. Thick smoke does not show it, and thin smoke is gone before its block is let go, which would leave an edge.
  public var thinning: Float = 0
  /// Whether to find out how long each pass takes. It costs a little.
  public var measuresPasses = false
  /// Only once it is needed, for there are few in the system.
  private var hasClock = false

  private let device: any MTLDevice
  private let work: GPUWork
  private let residency: any MTLResidencySet
  private let pipelines: GPUPipelines
  private let all: Bool
  private var tiles: CellTiles
  /// Nil until the first step, for it may take gigabytes, and there are rooms in which nothing ever smokes: a car has two.
  private var store: CellStore?
  private let isSparse: Bool
  /// The speed, what the speed is worked out from in the next step, the smoke, and two for what comes in between. They come with the store.
  private var speed, moving, smoke, one, two: (any MTLTexture)!
  /// Those that the next step goes on from, as `parts` counts them.
  private var lasting: [any MTLTexture] { [speed, moving, smoke, one] }
  private let noise: any MTLTexture
  /// One for even steps and one for odd ones, for they are nothing alike: `letGo` says why. Each step starts from the one two steps ago.
  private var pressures: [any MTLBuffer]
  private var pressure: any MTLBuffer { pressures[steps % 2] }
  private var wrong: any MTLBuffer
  /// Blocks that there is pressure for.
  private var room = 0
  private var weights: any MTLBuffer
  private var solidRoom = 0
  private let frames: [AirFrame]
  private let shows: [AirFrame]
  private var shown = 0
  private let pool = VolumePool()
  private let outcome = OSAllocatedUnfairLock(initialState: Outcome())
  private var seeds: [Bool]?
  /// Blocks that smoke is in or could get into.
  private var smoky: [Bool]
  /// The same for flames.
  private var flaming: [Bool]
  /// The fastest air as of four steps ago, in m/s.
  private var fastest: Float = 0
  /// In how many shorter steps the last one was taken, and the fastest air that this goes by, with the wind. It is forgotten slowly.
  private(set) var parts = 1
  private var rush: Float = 0
  /// For how many more seconds after an explosion that is forgotten fast, and how many it is at first.
  private var calm: Float = 0
  private static let settles: Float = 4
  /// How many sparks were thrown so far, which says where the next ones go.
  private var thrown = 0
  private var amounts = [(source: AirSource, covers: [AirObstacle], volume: Float)]()
  /// The wind of the last step.
  private var gust = SIMD3<Float>.zero
  /// What burnt in the last step.
  private var burns: Fuel?
  /// The warmth that gas of 1000 kelvins would have to give off in a second for all of it together to give off as much as burns.
  private var radiates: Float = 0
  private var noiseIsMade = false
  /// The things that burn, each with the first of its points, and all points one after the other.
  private var bodies = [Body]()
  /// The same, where they were in the last step.
  private var things = [Burning]()
  private var skin, burnt, embers, cells: (any MTLBuffer)?
  /// Blocks beside skin that there is room for in `cells`.
  private var skinRoom = 0

  fileprivate struct Body: Equatable { var id: UUID, skin: BurningSkin, first: Int }
  private static let mostEmbers = 8192, emberBytes = 32, burntBytes = 116

  private struct Outcome {
    var milliseconds = 0.0
    var passes = [String: Double]()
  }

  /// `all` works out every block, whether it needs it or not. `sparse` says whether memory comes only with the blocks that are used; without it that goes by
  /// the size of the box.
  public init(_ box: AirBox, on device: any MTLDevice, all: Bool = false, sparse: Bool? = nil) throws {
    work = try GPUWork(on: device)
    self.box = box
    self.device = device
    self.all = all
    residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    pipelines = try airKernels.pipelines(on: device)
    tiles = CellTiles(box)
    smoky = Array(repeating: false, count: tiles.slots.count)
    flaming = smoky
    isSparse = try CellStore.isSparse(box, asked: sparse, on: device)
    let shape = MTLTextureDescriptor()
    (shape.textureType, shape.pixelFormat, shape.storageMode, shape.usage) = (.type3D, .rgba16Float, .private, [.shaderRead, .shaderWrite])
    (shape.width, shape.height, shape.depth) = (64, 64, 64)
    guard let noise = device.makeTexture(descriptor: shape), let nothing = device.makeBuffer(length: 256, options: .storageModePrivate) else {
      throw EffectError("There is no memory for the air.")
    }
    self.noise = noise
    (pressures, wrong, weights) = ([nothing, nothing], nothing, nothing)
    frames = try (0..<Self.ahead).map { _ in try AirFrame(device) }
    shows = try (0..<3).map { _ in try AirFrame(device) }
    residency.addAllocation(noise)
    residency.addAllocation(nothing)
    residency.commit()
    work.queue.addResidencySet(residency)
  }

  deinit { work.settle() }

  /// The store, made for whoever needs it first.
  private func cellStore() throws -> CellStore {
    if let store { return store }
    let made = try CellStore(box, count: 5, sparse: isSparse, device: device, queue: work.queue, residency: residency), t = made.textures
    (speed, moving, smoke, one, two) = (t[0], t[1], t[2], t[3], t[4])
    store = made
    return made
  }

  // The lists as the shaders take them.
  private struct Step { var box: SIMD4<Float>, cells: SIMD4<Int32>, wind, push, keep: SIMD4<Float>, count: SIMD4<UInt32>, fuel, fire, glow: SIMD4<Float> }
  private struct Block { var at, of: SIMD4<Int32> }
  struct Solid {
    var place, turn, size, speed, spin: SIMD4<Float>, low = SIMD4<Float>.zero, high = SIMD4<Float>.zero, many = SIMD4<Float>.zero, field = SIMD2<UInt64>.zero
    init(_ shape: AirShape, _ position: SIMD3<Float>, _ rotation: simd_quatf, speed: SIMD3<Float>, spin: SIMD3<Float> = .zero, in frame: AirFrame, _ device: any MTLDevice) throws {
      let kind: Float
      switch shape {
      case .sphere(let r): (kind, size) = (0, [r, 0, 0, 0])
      case .box(let half): (kind, size) = (1, SIMD4(half, 0))
      case .capsule(let r, let half): (kind, size) = (2, [r, half, 0, 0])
      case .cylinder(let r, let half): (kind, size) = (3, [r, half, 0, 0])
      case .field(let field):
        (kind, size) = (4, .zero)
        (low, high, many) = (SIMD4(field.origin, field.cell), SIMD4(field.end, 0), SIMD4(SIMD3<Float>(field.count), 0))
        let texture = try field.texture(on: device)
        frame.residency.addAllocation(texture)
        self.field.x = unsafeBitCast(texture.gpuResourceID, to: UInt64.self)
      }
      size.w = shape.reach
      place = SIMD4(position, kind)
      turn = rotation.vector
      self.speed = SIMD4(speed, 0)
      self.spin = SIMD4(spin, 0)
    }
  }
  private struct Source { var shape: Solid, gives, burns: SIMD4<Float> }
  /// The sparks that a source throws in a step, as Skin.metal takes them.
  private struct Shower { var shape: Solid, way, how: SIMD4<Float>, which: SIMD4<UInt32> }
  private struct Level { var m, turn, count: UInt32 }
  fileprivate struct Holds { var air, smoke: UInt32, fast, dense, hot, flame: Float, fire: UInt32 }
  private struct Skin { var x, y, z, area, outX, outY, outZ, depth: Float, body: UInt32 }
  fileprivate struct Burning { var place, turn, speed, spin, `is`: SIMD4<Float> }
  /// What a step finds out about skin and embers. The first nine say which are born and which pops.
  fileprivate struct Sparks {
    var born = SIMD8<UInt32>.zero, pop: UInt32 = 0, loud: Float = 0, embers: UInt32 = 0, hottest: UInt32 = 0, wood: UInt32 = 0, glowing: UInt32 = 0, gas: UInt32 = 0, misted: UInt32 = 0
  }
  /// Where water is in the air, as `Wet` in Air.h.
  private struct Wet { var low = SIMD4<Int32>.zero, cells = SIMD4<Int32>.zero, box = SIMD4<Float>.zero, each = SIMD4<Float>.zero }
  /// The cells that it has at most, of 16 bytes each. Beyond that they are larger than those of the air.
  private static let mostWet = 1 << 21
  /// How much soot takes as much light away as a gram of steam, as in Air.metal, and for how many seconds its drops last on average until dry air has taken them.
  static let mists: Float = 0.035, lasts: Float = 4
  private struct Brick { var at: SIMD4<Int32>, to, fire: SIMD4<UInt32> }

  /// Works out the air `time` seconds on. It comes back at once, unless the GPU is four steps behind. `fuel` says what the fuel of the sources is; without
  /// it nothing burns. `water` puts out what it gets to. Things burn as wood does, so with them it is wood, or nil for the same. Where the air goes farther than twelve cells it takes two or more shorter steps.
  public func step(_ time: Float = AirSolver.tick, weather: AirWeather = AirWeather(), sources: [AirSource] = [], obstacles: [AirObstacle] = [],
                   fuel: Fuel? = nil, burning: [AirBurning] = [], water: [WaterPicture] = []) throws {
    let obstacles = obstacles + burning.map(\.obstacle), fuel = fuel ?? (burning.isEmpty ? nil : .wood), water = fuel == nil ? [] : water
    for w in water { try w.finish() }
    guard sources.count <= Self.most, obstacles.count <= Self.most else { throw EffectError("Air meets at most \(Self.most) objects and \(Self.most) sources.") }
    guard burning.isEmpty || fuel == .wood else { throw EffectError("Objects burn as wood does, so a burner beside them has to burn wood too.") }
    guard Set(burning.map(\.id)).count == burning.count else { throw EffectError("Two things that burn have the same id.") }
    guard burning.reduce(0, { $0 + $1.skin.points.count }) <= BurningSkin.most else {
      throw EffectError("Things that burn may have \(BurningSkin.most) points on their skin together. Take larger cells for them.")
    }
    guard time > 0, time <= 0.1 else { throw EffectError("A step is at most a tenth of a second.") }
    // In shorter steps a flame burns a little less, and at each change its heat would jump, which is heard. So there are more of them at once, but fewer again only when the
    // air has been far slower for some seconds. They change between two pairs, for the pressure pushes the next step in advance (`letGo`), which has to be as long.
    rush = max(fastest + simd_reduce_max(simd_abs(wind(weather, at: seconds))), rush * exp(-time / (calm > 0 ? 0.3 : 10)))
    calm = max(0, calm - time)
    let need = { (speed: Float) in min(max(Int((speed * time / (12 * self.box.cell)).rounded(.up)), 1), 8) }
    let bursts = sources.contains { $0.thrown > 0 }
    if bursts {
      // Gas that burns at once swells to seven times its size, and may do so by two fifths in a step.
      (calm, parts) = (Self.settles, 8)
    } else if steps % 2 == 0, need(rush) > parts || need(1.5 * rush) < parts { parts = need(rush) }
    for part in 1...parts { try advance(time / Float(parts), weather, sources, obstacles, burning, fuel, water, share: 1 / Double(parts), ends: part == parts) }
  }
  private func advance(_ time: Float, _ weather: AirWeather, _ sources: [AirSource], _ obstacles: [AirObstacle], _ burning: [AirBurning], _ fuel: Fuel?, _ water: [WaterPicture], share: Double, ends: Bool) throws {
    let frame = frames[steps % Self.ahead]
    try wait(for: frame.value)
    note()
    look(at: frame)
    keep(frame, of: steps - Self.ahead)
    let throwers = sources.filter { ($0.sparks?.rate ?? 0) > 0 }, sources = sources.map(fitted)

    // Which blocks there are.
    var needed = Array(repeating: all, count: tiles.slots.count)
    if !all {
      for i in needed.indices where reached[i] { needed[i] = true }
      if let seeds, steps < Self.ahead { for i in needed.indices where seeds[i] { needed[i] = true } }
    }
    let wind = wind(weather, at: seconds)
    for s in sources {
      // As far as what comes out of it gets before anybody has looked.
      let reach = s.shape.reach + max(12 * box.cell, Float(Self.ahead) * time * (simd_length(wind) + simd_length(s.speed) + 2 * s.thrown))
      mark(&needed, s.position, reach)
      mark(&smoky, s.position, reach)
      if fuel != nil, s.fuel > 0 { mark(&flaming, s.position, reach) }
    }
    let skins = beside(burning)
    for index in skins { (needed[index], flaming[index]) = (true, true) }
    let changes = tiles.take(needed, most: all ? .max : mostCells / (32 * 32 * 32))
    var empty = try cellStore().follow(tiles, new: changes.new, gone: changes.gone, step: turn, done: turn - Self.ahead)
    if steps == 0, seeds == nil, !isSparse { empty = tiles.slots.indices.map(tiles.place) }
    frame.begin()
    var submitted = false
    defer { if !submitted { frame.command.endCommandBuffer() } }
    guard let encoder = frame.command.makeComputeCommandEncoder() else { throw EffectError("The GPU takes no more work.") }
    let run = GPUPass(encoder, frame, pipelines)
    var ended = false
    defer { if !ended { encoder.endEncoding() } }
    begin(encoder)
    try grow(tiles.room, encoder)

    // The lists.
    let used = tiles.used, count = used.count
    let solids = try obstacles.map { try Solid($0.shape, $0.position, $0.rotation, speed: $0.velocity, spin: $0.spin, in: frame, device) }
    let gives = try sources.map { s -> Source in
      let full = amount(s, obstacles.filter { simd_distance($0.position, s.position) < $0.shape.reach + s.shape.reach + box.cell })
      return Source(shape: try Solid(s.shape, s.position, s.rotation, speed: s.speed, in: frame, device),
                    gives: full > 0 ? [s.smoke * time / full, s.heat * 1000 * time / (Self.heatOfAir * full), s.uneven, 0] : .zero,
                    burns: full > 0 && fuel != nil ? [s.fuel * time / full, s.isLit && s.fuel > 0 ? 1 : 0, max(s.thrown, 0), 0.37 * s.position.x + 0.59 * s.position.z + 0.17] : .zero)
    }
    let blocks = try frame.room("blocks", max(1, count), of: Block.self, device)
    var solidCount = 0, skinCount = 0
    let places = try frame.room("where", tiles.slots.count, of: Int32.self, device)
    if !burning.isEmpty { for i in tiles.slots.indices { places[i] = -1 } }
    for (i, index) in used.enumerated() {
      let at = tiles.place(index)
      var near: (UInt32, UInt32) = (0, 0)
      for (k, o) in obstacles.enumerated() where touches(at, o.position, o.shape.reach + 2 * box.cell) { near.0 |= 1 << UInt32(k) }
      for (k, s) in sources.enumerated() where touches(at, s.position, s.shape.reach + (fuel == nil ? 1 : 3) * box.cell) { near.1 |= 1 << UInt32(k) }
      var place: Int32 = -1
      if near.0 != 0 || fuel != nil { place = Int32(solidCount); solidCount += 1 }
      if skins.contains(index) { places[index] = Int32(skinCount); skinCount += 1 }
      blocks[i] = Block(at: SIMD4(SIMD3<Int32>(truncatingIfNeeded: at &* 32), tiles.slots[index]),
                        of: [place, Int32(bitPattern: near.0), Int32(bitPattern: near.1), skins.contains(index) ? Int32(skinCount) : 0])
    }
    try grow(solids: solidCount)
    try grow(skins: skinCount, encoder)
    let starts = try arrange(burning.map { ($0.id, $0.skin) }, encoder)
    let sparks = try frame.room("sparks", 1, of: Sparks.self, device)
    sparks[0] = Sparks()
    frame.skin = bodies.reduce(0) { $0 + $1.skin.area }
    let near = try frame.room("near", max(1, tiles.room) * 28, of: UInt32.self, device)
    if frame.generation != tiles.generation {
      for index in used {
        let row = Int(tiles.slots[index]) * 28
        tiles.neighbours(index) { near[row + $0] = $1 }
      }
      frame.generation = tiles.generation
    }
    for i in 0..<count { near[Int(blocks[i].at.w) * 28 + 27] = UInt32(bitPattern: blocks[i].of.x) }
    let list = try frame.room("solids", Self.most, of: Solid.self, device)
    for (i, s) in solids.enumerated() { list[i] = s }
    let gifts = try frame.room("sources", Self.most, of: Source.self, device)
    for (i, s) in gives.enumerated() { gifts[i] = s }
    let holds = try frame.room("holds", max(1, count), of: Holds.self, device)
    for i in 0..<count { holds[i] = Holds(air: 0, smoke: 0, fast: 0, dense: 0, hot: 0, flame: 0, fire: 0) }
    _ = try frame.room("sums", max(1, count) * 128, of: SIMD4<Float>.self, device)
    (frame.used, frame.moves, frame.share, frame.ends, frame.seconds) = (used, box.moves, fuel == nil ? 0 : share, ends, time)
    let constants = try frame.room("step", 1, of: Step.self, device)
    constants[0] = settings(time, wind, weather, fuel)
    constants[0].count.z = UInt32(solids.count)
    things = burning.map { b in
      Burning(place: SIMD4(b.position, simd_clamp(b.pace, 0.1, 500)), turn: b.rotation.vector, speed: SIMD4(b.velocity, simd_clamp(b.strength, 0, 20)), spin: SIMD4(b.spin, 0),
              is: [simd_clamp(b.moisture, 0, 2), max(b.warmed, 0), max(b.embers, 0), max(b.crackle, 0)])
    }
    let told = try frame.room("bodies", max(1, things.count), of: Burning.self, device)
    for (i, t) in things.enumerated() { told[i] = t }
    (burns, gust) = (fuel, wind)
    let levels = try frame.room("levels", 32, of: SIMD4<UInt32>.self, device)
    for l in 0..<6 {
      for t in 0..<2 { levels[2 * l + t] = [UInt32(32 >> l), UInt32(t), UInt32(count), 0] }
    }
    // Enough for what is wrong to get from one end of the box to the other.
    levels[12] = [1, UInt32(8 + 2 * tiles.blocks.max()), UInt32(count), 0]

    let ways = try frame.room("ways", 6, of: SIMD4<Int32>.self, device)
    for i in 0..<6 { ways[i] = [Int32(i < 3 ? i : 5 - i), Int32(i % 3), i < 3 ? 0 : 1, 0] }

    #if MG_PROFILER
    let measures = measuresPasses || Profiler.isRecording
    #else
    let measures = measuresPasses
    #endif
    if measures, !hasClock {
      AirFrame.time(frames, device)
      hasClock = true
    }
    run.time(0, measures)
    if !noiseIsMade {
      run.textures(noise)
      run("makeNoise", [64, 64, 64])
      run.barrier()
      noiseIsMade = true
    }
    if !empty.isEmpty {
      let places = try frame.room("empty", empty.count, of: Block.self, device)
      for (i, at) in empty.enumerated() { places[i] = Block(at: SIMD4(SIMD3<Int32>(truncatingIfNeeded: at &* 32), 0), of: .zero) }
      run.buffer("empty", 1)
      run.textures(speed, moving, smoke, one, two)
      run("clear", [32, 32, 32 * empty.count])
      run.barrier()
    }
    try rain(water, burning, run, encoder)
    func bindWater() {
      run.buffer("wet", 7)
      run.table.setAddress(wet?.gpuAddress ?? frame.address("wet"), index: 8)
    }
    // As many sparks as are due by the end of the step, for each source in its turn.
    var showers = [(count: Int, shower: Shower)]()
    for s in throwers {
      guard let sparks = s.sparks else { continue }
      let rate = Double(min(sparks.rate, 2e6)), due = Int((seconds + Double(time)) * rate) - Int(seconds * rate)
      let count = min(due, Self.mostEmbers / 4)
      guard count > 0 else { continue }
      let way = simd_length(sparks.way) > 1e-6 ? simd_normalize(sparks.way) : .zero
      showers.append((count, Shower(shape: try Solid(s.shape, s.position, s.rotation, speed: .zero, in: frame, device), way: SIMD4(way, max(sparks.spread, 0)), how: [simd_clamp(sparks.speed, 0, 200), simd_clamp(sparks.size, 0.05, 10), 0, 0],
                                    which: [UInt32(thrown % Self.mostEmbers), UInt32(truncatingIfNeeded: steps), 0, 0])))
      thrown += count
    }
    if !showers.isEmpty { try makeEmbers(encoder) }
    if let skin, let burnt, embers != nil, let beside = self.cells {
      let points = bodies.last.map { $0.first + $0.skin.points.count } ?? 0
      func bind() {
        run.buffer("step", 0)
        run.table.setAddress(skin.gpuAddress, index: 1)
        run.table.setAddress(burnt.gpuAddress, index: 2)
        run.buffer("bodies", 3)
        run.table.setAddress(beside.gpuAddress, index: 4)
        run.buffer("where", 5)
        run.buffer("sparks", 6)
      }
      bind()
      if !starts.isEmpty {
        let which = try frame.room("starts", starts.count, of: SIMD2<UInt32>.self, device)
        for (i, range) in starts.enumerated() {
          which[i] = [UInt32(range.lowerBound), UInt32(range.count)]
          run.buffer("starts", 7, offset: 8 * i)
          run("startSkin", [range.count, 1, 1])
        }
        run.barrier()
      }
      if skinCount > 0 {
        run.textures(one)
        run("glowSkin", [points, 1, 1])
        run.barrier()
        bindWater()
        run.textures(speed, smoke, one)
        run("burnSkin", [points, 1, 1])
        run.barrier()
      }
    }
    if let embers {
      run.buffer("step", 0)
      run.table.setAddress(embers.gpuAddress, index: 4)
      if !showers.isEmpty {
        let list = try frame.room("showers", showers.count, of: Shower.self, device)
        for (i, s) in showers.enumerated() {
          list[i] = s.shower
          run.buffer("showers", 1, offset: i * MemoryLayout<Shower>.stride)
          run("throwSparks", [s.count, 1, 1])
        }
        run.barrier()
      }
      run.textures(speed)
      // Without skin nobody looks at it.
      run.table.setAddress((skin ?? embers).gpuAddress, index: 1)
      run.buffer("solids", 2)
      run.buffer("bodies", 3)
      run.buffer("sparks", 6)
      bindWater()
      run("moveEmbers", [Self.mostEmbers, 1, 1])
      run.barrier()
    }
    run.time(1, measures)
    if count > 0 {
      let cells = SIMD3(32, 32, 32 * count)
      run.buffer("step", 0)
      run.buffer("blocks", 1)
      run.buffer("solids", 2)
      run.table.setAddress(weights.gpuAddress, index: 4)
      run.textures(speed, moving, one)
      run("carrySpeed", cells)
      run.barrier()
      run.textures(speed, moving, one, two)
      run("settleSpeed", cells)
      run.barrier()
      run.time(2, measures)
      // Forth in one step and back in the next, so that no direction always comes first.
      for (turn, from, to) in [(0, smoke, one), (1, one, moving), (2, moving, smoke)] as [(Int, any MTLTexture, any MTLTexture)] {
        run.textures(speed, from, to, two)
        run.buffer("ways", 7, offset: 16 * (turn + 3 * (steps % 2)))
        run("carrySmoke", cells)
        run.barrier()
      }
      run.time(3, measures)
      swap(&speed, &two)

      run.buffer("sources", 3)
      if fuel != nil {
        run.textures(smoke, noise, moving, speed)
        if let beside = self.cells { run.table.setAddress(beside.gpuAddress, index: 4) }
        run.buffer("sparks", 6)
        bindWater()
        run("burn", cells)
        run.table.setAddress(weights.gpuAddress, index: 4)
        run.barrier()
      } else if solidCount > 0 || !sources.isEmpty {
        run.textures(smoke, noise)
        run("feed", cells)
        run.barrier()
      }
      if weather.swirl > 0 {
        run.textures(speed, one)
        run("turns", cells)
        run.barrier()
      }
      run.textures(speed, smoke, one, noise, two, moving)
      run("push", cells)
      run.barrier()
      swap(&speed, &two)
      run.time(4, measures)

      if solidCount > 0 {
        run.textures(moving)
        run("weigh", cells)
        for l in 1..<6 {
          run.barrier()
          run.table.setAddress(weightsAt(l - 1), index: 4)
          run.table.setAddress(weightsAt(l), index: 5)
          run.buffer("levels", 7, offset: 32 * l)
          run("weighCoarse", [32 >> l, 32 >> l, (32 >> l) * solidCount])
        }
        run.table.setAddress(weights.gpuAddress, index: 4)
        run.barrier()
      }
      run.buffer("near", 3)
      run.textures(speed, moving)
      run.table.setAddress(wrong.gpuAddress, index: 6)
      run("squeezed", cells)
      run.barrier()
      // Blocks that just came or went change what is wrong all along their sides, and the first steps have nothing to start from.
      solve(run, count, rounds: changes.new.isEmpty && changes.gone.isEmpty && steps >= 8 ? rounds : rounds + 2)
      run.table.setAddress(pressure.gpuAddress, index: 5)
      run.table.setAddress(weights.gpuAddress, index: 4)
      run.textures(speed, one, moving)
      run("letGo", cells)
      run.barrier()
      // What burnt is in `one` from here on, until the next step.
      swap(&one, &moving)
      run.time(5, measures)

      run.textures(speed, smoke, one)
      run.buffer("holds", 5)
      run.buffer("sums", 6)
      encoder.setThreadgroupMemoryLength(1024, index: 0)
      run("measure", cells)
      run.time(6, measures)
    }
    end(encoder)
    ended = true
    submitted = true
    commit(frame, times: measures && count > 0)
    turn += 1
    steps += 1
    seconds += Double(time)
  }

  /// The kelvins of a flame that uses up its fuel and its air and gives none of its heat to anything else.
  static func hottest(_ fuel: Fuel) -> Float {
    let heat = max(fuel.heat, 0.01), oxygen: Float = 0.232 * 13.1
    // Kilojoules for each gram of what is burnt, as kelvins.
    let full = oxygen / (1 + oxygen / heat) * 1204 * 1000 / heatOfAir
    return 293 + 2 * full / (1 + (1 + 4 * 1.3e-4 * full).squareRoot())
  }

  private func settings(_ time: Float, _ wind: SIMD3<Float>, _ weather: AirWeather, _ fuel: Fuel?) -> Step {
    var gives = SIMD4<Float>.zero, fire = gives, glow = gives
    glow.z = simd_clamp(weather.settling, 0, 50) * time / box.cell
    glow.w = max(thinning, 0) * time
    if let fuel {
      let heat = max(fuel.heat, 0.01)
      gives = [heat * 1000 / Self.heatOfAir, heat / 13.1, max(fuel.soot, 0), heat / (1000 * time)]
      // Between hot gas and the cold air beside it fuel catches fire long before the cell that holds both is as hot. In still air the pull of the earth
      // mixes them.
      fire = [0.6 * (9.81 / (2 * box.cell)).squareRoot() * time, 293 + 0.25 * max(fuel.ignition - 293, 0), exp(-weather.cooling * time), Self.hottest(fuel)]
      glow.x = min(radiates * max(fuel.radiated, 0), 4000) * time
      // Flames give 1.2 MW for each cubic metre of theirs, large or small (Orloff and de Ris 1982).
      glow.y = max(fuel.glow, 0) / 1.2
    }
    let cooling = fuel == nil ? exp(-weather.cooling * time) : 1
    return Step(box: SIMD4(box.origin, box.cell), cells: SIMD4(SIMD3<Int32>(truncatingIfNeeded: box.cells), Int32(box.closed.rawValue)), wind: SIMD4(wind, time),
         push: [weather.turbulence, 1 / max(weather.turbulenceSize, 0.01), weather.swirl, Float(seconds)],
         keep: [cooling, exp(-weather.fading * time) * (1 - white * (1 - exp(-time / Self.lasts))), max(0.02, quiet * fastest), faint], count: [UInt32(truncatingIfNeeded: steps), 0, 0, 0],
         fuel: gives, fire: fire, glow: glow)
  }

  /// The pressure that lets no air be squeezed, by a multigrid: from the smallest cells down to whole blocks and up again.
  private func solve(_ run: GPUPass, _ count: Int, rounds: Int) {
    func level(_ l: Int, _ m: Int) {
      run.table.setAddress(pressure.gpuAddress + offset(l), index: 5)
      run.table.setAddress(wrong.gpuAddress + offset(l), index: 6)
      run.table.setAddress(weightsAt(l), index: 4)
    }
    func relax(_ l: Int, _ m: Int) {
      for t in 0..<4 {
        run.buffer("levels", 7, offset: 16 * (2 * l + t % 2))
        run("relax", [m / 2, m, m * count])
        run.barrier()
      }
    }
    for _ in 0..<rounds {
      for l in 0..<5 {
        let m = 32 >> l
        level(l, m)
        relax(l, m)
        run.table.setAddress(pressure.gpuAddress + offset(l + 1), index: 8)
        run.table.setAddress(wrong.gpuAddress + offset(l + 1), index: 9)
        run("coarsen", [m / 2, m / 2, m / 2 * count])
        run.barrier()
      }
      level(5, 1)
      run.buffer("levels", 7, offset: 16 * 12)
      run.single("bottom", threads: min(256, max(8, (count + 7) / 8 * 8)))
      run.barrier()
      for l in (0..<5).reversed() {
        let m = 32 >> l
        level(l, m)
        run.table.setAddress(pressure.gpuAddress + offset(l + 1), index: 8)
        run.table.setAddress(weightsAt(l + 1), index: 9)
        run.buffer("levels", 7, offset: 32 * l)
        run("refine", [m, m, m * count])
        run.barrier()
        relax(l, m)
      }
    }
  }
  /// Cells of a block in all levels above `l`.
  private static func above(_ l: Int) -> Int { (0..<l).reduce(0) { let m = 32 >> $1; return $0 + m * m * m } }
  private func offset(_ l: Int) -> UInt64 { UInt64(4 * room * Self.above(l)) }
  private func weightsAt(_ l: Int) -> UInt64 { weights.gpuAddress + UInt64(16 * solidRoom * Self.above(l)) }

  /// Makes room for the pressure of so many blocks and keeps what there is, for the next step starts from it.
  private func grow(_ places: Int, _ encoder: any MTL4ComputeCommandEncoder) throws {
    guard places > room else { return }
    let next = max(16, places + places / 2), bytes = 4 * next * Self.above(6)
    let made = (0..<3).compactMap { _ in device.makeBuffer(length: bytes, options: .storageModePrivate) }
    guard made.count == 3 else { throw EffectError("There is no memory for the air.") }
    for m in made { residency.addAllocation(m) }
    residency.commit()
    for m in made[..<2] { encoder.fill(buffer: m, range: 0..<bytes, value: 0) }
    if room > 0 {
      encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .blit)
      for i in 0..<2 { encoder.copy(sourceBuffer: pressures[i], sourceOffset: 0, destinationBuffer: made[i], destinationOffset: 0, size: 4 * room * Self.above(1)) }
    }
    encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
    drop(pressures + [wrong])
    (pressures, wrong, room) = (Array(made[..<2]), made[2], next)
  }
  private func grow(solids: Int) throws {
    guard solids > solidRoom else { return }
    let next = solids + solids / 2 + 2
    guard let made = device.makeBuffer(length: 16 * next * Self.above(6), options: .storageModePrivate) else { throw EffectError("There is no memory for the air.") }
    residency.addAllocation(made)
    residency.commit()
    drop([weights])
    (weights, solidRoom) = (made, next)
  }
  private func grow(skins: Int, _ encoder: any MTL4ComputeCommandEncoder) throws {
    guard skins > skinRoom else { return }
    let next = skins + skins / 2 + 2, bytes = 32 * 32 * 32 * 16 * next
    guard let made = device.makeBuffer(length: bytes, options: .storageModePrivate) else { throw EffectError("There is no memory for the skin of things that burn.") }
    residency.addAllocation(made)
    residency.commit()
    // From here on each step leaves nothing behind in it.
    encoder.fill(buffer: made, range: 0..<bytes, value: 0)
    encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
    drop([cells].compactMap { $0 })
    (cells, skinRoom) = (made, next)
  }

  // MARK: things that burn

  /// Makes room for the skin of these things, and keeps what has burnt of those that were there. Returns the points that start afresh.
  private func arrange(_ things: [(id: UUID, skin: BurningSkin)], _ encoder: any MTL4ComputeCommandEncoder) throws -> [Range<Int>] {
    var next = [Body](), count = 0
    for t in things {
      next.append(Body(id: t.id, skin: t.skin, first: count))
      count += t.skin.points.count
    }
    guard next != bodies else { return [] }
    let had = bodies
    bodies = next
    guard count > 0 else {
      drop([skin, burnt].compactMap { $0 })
      (skin, burnt) = (nil, nil)
      return []
    }
    guard let points = device.makeBuffer(length: count * MemoryLayout<Skin>.stride, options: .storageModeShared),
          let state = device.makeBuffer(length: count * Self.burntBytes, options: .storageModePrivate) else {
      throw EffectError("There is no memory for the skin of things that burn.")
    }
    let to = points.contents().assumingMemoryBound(to: Skin.self)
    for (k, b) in next.enumerated() {
      for (i, p) in b.skin.points.enumerated() {
        to[b.first + i] = Skin(x: p.place.x, y: p.place.y, z: p.place.z, area: p.area, outX: p.normal.x, outY: p.normal.y, outZ: p.normal.z, depth: p.depth, body: UInt32(k))
      }
    }
    for b in [points, state] { residency.addAllocation(b) }
    residency.commit()
    try makeEmbers(encoder)
    var starts = [Range<Int>]()
    for b in next {
      let size = b.skin.points.count
      if let burnt, let old = had.first(where: { $0.id == b.id && $0.skin == b.skin }) {
        encoder.copy(sourceBuffer: burnt, sourceOffset: old.first * Self.burntBytes, destinationBuffer: state, destinationOffset: b.first * Self.burntBytes, size: size * Self.burntBytes)
      } else { starts.append(b.first..<b.first + size) }
    }
    encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
    drop([skin, burnt].compactMap { $0 })
    (skin, burnt) = (points, state)
    return starts
  }
  /// Makes room for embers and sparks where there is none yet.
  private func makeEmbers(_ encoder: any MTL4ComputeCommandEncoder) throws {
    guard embers == nil else { return }
    guard let made = device.makeBuffer(length: Self.mostEmbers * Self.emberBytes, options: .storageModePrivate) else { throw EffectError("There is no memory for sparks.") }
    residency.addAllocation(made)
    residency.commit()
    encoder.fill(buffer: made, range: 0..<made.length, value: 0)
    encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
    embers = made
  }
  /// Finds out where the water is, over all that it can get to and all that burns, for that may be wet for longer.
  private func rain(_ water: [WaterPicture], _ burning: [AirBurning], _ run: GPUPass, _ encoder: any MTL4ComputeCommandEncoder) throws {
    // A tap that has not opened yet has no drops: then there is no water.
    let water = water.filter { $0.count > 0 }
    let frame = run.frame, told = try frame.room("wet", max(1, water.count), of: Wet.self, device), h = box.cell
    told[0] = Wet()
    frame.needs = water
    guard !water.isEmpty else { return }
    var low = SIMD3<Float>(repeating: .infinity), high = -low
    for w in water where !w.blocks.isEmpty {
      var first = SIMD3<Int>(repeating: .max), last = SIMD3<Int>.zero
      let n = w.box.blocks
      for b in w.blocks {
        let k = Int(b), at = SIMD3(k % n.x, k / n.x % n.y, k / (n.x * n.y))
        (first, last) = (simd_min(first, at), simd_max(last, at))
      }
      low = simd_min(low, w.box.corner + 8 * w.box.cell * SIMD3<Float>(first))
      high = simd_max(high, w.box.corner + 8 * w.box.cell * SIMD3<Float>(last &+ 1))
    }
    for b in burning {
      let reach = b.skin.field.reach + 4 * h
      (low, high) = (simd_min(low, b.position - reach), simd_max(high, b.position + reach))
    }
    let from = simd_max(((low - box.origin) / h).rounded(.down) - 1, .zero), to = simd_min(((high - box.origin) / h).rounded(.up) + 1, SIMD3<Float>(box.cells))
    guard from.x < to.x, from.y < to.y, from.z < to.z else { return }
    let size = SIMD3<Int>(to - from)
    var side = 1, cells = size
    while cells.x * cells.y * cells.z > Self.mostWet {
      side += 1
      cells = (size &+ (side - 1)) / side
    }
    let bytes = 16 * cells.x * cells.y * cells.z
    if (wet?.length ?? 0) < bytes {
      guard let made = device.makeBuffer(length: bytes + bytes / 2, options: .storageModePrivate) else { throw EffectError("There is no memory for the water in the air.") }
      residency.addAllocation(made)
      residency.commit()
      drop([wet].compactMap { $0 })
      wet = made
    }
    for (i, w) in water.enumerated() {
      told[i] = Wet(low: SIMD4(SIMD3<Int32>(from), 0), cells: SIMD4(SIMD3<Int32>(truncatingIfNeeded: cells), Int32(side)), box: SIMD4(w.box.corner, w.box.cell),
                    each: [pow(w.box.cell / (Float(side) * h), 3) / 8, 0.05 / (Float(side) * h), 0, 0])
      frame.residency.addAllocation(w.particles)
    }
    encoder.fill(buffer: wet!, range: 0..<bytes, value: 0)
    encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
    run.buffer("step", 0)
    run.table.setAddress(wet!.gpuAddress, index: 8)
    for (i, w) in water.enumerated() {
      run.table.setAddress(w.particles.gpuAddress, index: 1)
      run.buffer("wet", 7, offset: i * MemoryLayout<Wet>.stride)
      run("wetAir", [w.count, 1, 1])
    }
    run.barrier()
    // Along x, then y, then z.
    let ways = try frame.room("runs", 3, of: SIMD4<Int32>.self, device)
    for (axis, way) in [SIMD4<Int32>(0, 0, 2, 0), [1, 2, 3, 0], [2, 3, 2, 0]].enumerated() {
      ways[axis] = way
      run.buffer("runs", 9, offset: 16 * axis)
      run("runWet", cells)
      run.barrier()
    }
  }
  private var wet: (any MTLBuffer)?
  /// Grams of soot that take as much light away as all steam in the air does, and the part of all smoke that this is.
  private var steam: Float = 0, white: Float = 0

  /// The blocks that the skin of something that burns goes through or passes by.
  private func beside(_ things: [AirBurning]) -> Set<Int> {
    var all = Set<Int>()
    let side = 32 * box.cell, near = 0.5 * side * Float(3).squareRoot() + 4 * box.cell
    for t in things {
      let reach = t.skin.field.reach + 4 * box.cell
      let low = simd_max(((t.position - reach - box.origin) / side).rounded(.down), .zero)
      let high = simd_min(((t.position + reach - box.origin) / side).rounded(.down), SIMD3<Float>(tiles.blocks &- 1))
      guard low.x <= high.x, low.y <= high.y, low.z <= high.z else { continue }
      for z in Int(low.z)...Int(high.z) { for y in Int(low.y)...Int(high.y) { for x in Int(low.x)...Int(high.x) {
        let at = SIMD3(x, y, z), middle = box.origin + side * (SIMD3<Float>(at) + 0.5)
        if abs(t.skin.field.distance(t.rotation.inverse.act(middle - t.position))) < near { all.insert(tiles.index(at)) }
      } } }
    }
    return all
  }

  private var old = [(buffer: any MTLBuffer, step: Int)]()
  /// Lets go of memory once no step uses it any more.
  private func drop(_ buffers: [any MTLBuffer]) {
    old += buffers.map { ($0, turn) }
    let done = old.filter { $0.step <= turn - 2 * Self.ahead }
    old.removeAll { $0.step <= turn - 2 * Self.ahead }
    for d in done { residency.removeAllocation(d.buffer) }
  }

  // MARK: which blocks

  private lazy var reached = Array(repeating: false, count: tiles.slots.count)
  /// Takes in what a step found out.
  private func look(at frame: AirFrame) {
    guard frame.value > 0, let used = frame.used, let holds = frame.contents("holds", of: Holds.self) else { return }
    reached.withUnsafeMutableBufferPointer { $0.update(repeating: false) }
    smoky.withUnsafeMutableBufferPointer { $0.update(repeating: false) }
    flaming.withUnsafeMutableBufferPointer { $0.update(repeating: false) }
    fastest = 0
    if burns != nil, let sums = frame.contents("sums", of: SIMD4<Float>.self) {
      var sum = SIMD4<Float>.zero
      for i in 0..<used.count * 64 { sum += sums[2 * i + 1] }
      // Megawatts as warmth: all that burns, shared out among the hot cells.
      radiates = sum.z > 0 ? sum.y * 1e6 / Self.heatOfAir / sum.z : 0
      let misted = frame.contents("sparks", of: Sparks.self)?[0].misted ?? 0
      if misted > 0 || steam > 0 {
        let volume = pow(box.cell, 3)
        var smoke: Float = 0
        for i in 0..<used.count * 64 { smoke += sums[2 * i].y }
        steam = min((steam + Float(misted) * 1e-3 * volume) * exp(-frame.seconds / Self.lasts), smoke * volume)
        if steam < 1e-6 { steam = 0 }
        white = steam > 0 ? steam / (smoke * volume) : 0
      }
    }
    for (i, index) in used.enumerated() {
      let h = holds[i], at = tiles.place(index) &+ frame.moves &- box.moves
      fastest = max(fastest, h.fast)
      for (kind, bits) in [h.air, h.smoke, h.fire].enumerated() {
        // What is very fast gets to the block after next.
        let far = bits >> 27 == 0 ? 1 : 2
        var bits = bits & ((1 << 27) - 1)
        while bits != 0 {
          let k = bits.trailingZeroBitCount
          bits &= bits - 1
          for n in 1...far {
            let other = at &+ n &* SIMD3(k % 3 - 1, k / 3 % 3 - 1, k / 9 - 1)
            guard tiles.isInside(other) else { continue }
            switch kind {
            case 0: reached[tiles.index(other)] = true
            case 1: smoky[tiles.index(other)] = true
            default: flaming[tiles.index(other)] = true
            }
          }
        }
      }
    }
  }
  private func touches(_ block: SIMD3<Int>, _ middle: SIMD3<Float>, _ reach: Float) -> Bool {
    let side = 32 * box.cell, low = box.origin + side * SIMD3<Float>(block)
    let nearest = simd_clamp(middle, low, low + side)
    return simd_distance_squared(nearest, middle) < reach * reach
  }
  private func mark(_ list: inout [Bool], _ middle: SIMD3<Float>, _ reach: Float) {
    let side = 32 * box.cell
    let low = simd_max(((middle - reach - box.origin) / side).rounded(.down), .zero)
    let high = simd_min(((middle + reach - box.origin) / side).rounded(.down), SIMD3<Float>(tiles.blocks &- 1))
    guard low.x <= high.x, low.y <= high.y, low.z <= high.z else { return }
    for z in Int(low.z)...Int(high.z) { for y in Int(low.y)...Int(high.y) { for x in Int(low.x)...Int(high.x) {
      let at = SIMD3(x, y, z)
      if touches(at, middle, reach) { list[tiles.index(at)] = true }
    } } }
  }

  // MARK: sources

  /// A source that is smaller than a cell could miss them all.
  private func fitted(_ s: AirSource) -> AirSource {
    let least = 0.75 * box.cell
    var s = s
    switch s.shape {
    case .sphere(let r): s.shape = .sphere(radius: max(r, least))
    case .box(let half): s.shape = .box(half: simd_max(half, SIMD3(repeating: least)))
    case .capsule(let r, let half): s.shape = .capsule(radius: max(r, least), half: half)
    case .cylinder(let r, let half): s.shape = .cylinder(radius: max(r, least), half: max(half, least))
    case .field: break
    }
    return s
  }
  /// The cubic metres of a source as its cells have it, without those that an object covers, so that exactly as much comes out as asked for.
  private func amount(_ s: AirSource, _ covers: [AirObstacle]) -> Float {
    func same(_ a: AirObstacle, _ b: AirObstacle) -> Bool { a.shape == b.shape && a.position == b.position && a.rotation == b.rotation }
    let known = amounts.first {
      $0.source.shape == s.shape && $0.source.position == s.position && $0.source.rotation == s.rotation && $0.covers.count == covers.count
        && zip($0.covers, covers).allSatisfy(same)
    }
    if let known { return known.volume }
    let reach = s.shape.reach + box.cell, h = box.cell
    let low = simd_max(((s.position - reach - box.origin) / h).rounded(.down), .zero)
    let high = simd_min(((s.position + reach - box.origin) / h).rounded(.up), SIMD3<Float>(box.cells))
    var sum: Float = 0
    if low.x < high.x, low.y < high.y, low.z < high.z {
      let size = high - low
      if size.x * size.y * size.z > 300_000 { sum = s.shape.volume / (h * h * h) } else {
        for z in Int(low.z)..<Int(high.z) { for y in Int(low.y)..<Int(high.y) { for x in Int(low.x)..<Int(high.x) {
          let p = box.origin + h * (SIMD3(Float(x), Float(y), Float(z)) + 0.5)
          let part = simd_clamp(0.5 - s.shape.distance(s.rotation.inverse.act(p - s.position)) / h, 0, 1)
          if part > 0, !covers.contains(where: { $0.shape.distance($0.rotation.inverse.act(p - $0.position)) < 0 }) { sum += part }
        } } }
      }
    }
    let volume = sum * h * h * h
    amounts.append((s, covers, volume))
    if amounts.count > 2 * Self.most { amounts.removeFirst() }
    return volume
  }
  /// The wind as it comes and goes, slowly and never quite the same.
  private func wind(_ w: AirWeather, at t: Double) -> SIMD3<Float> {
    let sway = 0.5 * sin(0.9 * t) + 0.3 * sin(2.3 * t + 1.3) + 0.2 * sin(5.1 * t + 4.1)
    var wind = w.wind * (1 + w.gusts * Float(sway))
    if box.closed.contains(.floor) || box.closed.contains(.ceiling) { wind.y = 0 }
    if box.closed.contains(.left) || box.closed.contains(.right) { wind.x = 0 }
    if box.closed.contains(.back) || box.closed.contains(.front) { wind.z = 0 }
    return wind
  }

  // MARK: what comes out

  /// The smoke as it stands after the last step. It is ready once its event says so, unless macOS stopped the GPU at it: `AirVolume.finish` tells.
  /// Over the last `fading` metres before an open side it is shown ever thinner, so that it does not end in an edge there. With `moves` it also says how
  /// fast the air goes, for `AirMover`.
  public func volume(fading: Float = 0, moves: Bool = false) throws -> AirVolume {
    let frame = shows[shown % shows.count]
    try wait(for: frame.value)
    shown += 1
    let burns = burns != nil
    let list = tiles.used.filter { smoky[$0] || burns && flaming[$0] || all }
    var smokes = 0, fires = 0
    let places = list.map { index in
      let isSmoke = smoky[index] || all, isFire = burns && (flaming[index] || all)
      if isSmoke { smokes += 1 }
      if isFire { fires += 1 }
      func place(_ number: Int) -> SIMD4<UInt32> { SIMD4(SIMD3<UInt32>(truncatingIfNeeded: AirVolume.Memory.place(number - 1)), UInt32(number)) }
      return Brick(at: SIMD4(SIMD3<Int32>(truncatingIfNeeded: tiles.place(index) &* 32), 0), to: isSmoke ? place(smokes) : .zero, fire: isFire ? place(fires) : .zero)
    }
    // Embers and sparks are drawn with the flames, so there is room for these with them too.
    let memory = try pool.take(box.cells, room: max(1, smokes), fires: burns || embers != nil ? max(1, fires) : nil, moves: moves, points: bodies.reduce(0) { $0 + $1.skin.points.count },
                               embers: embers != nil, device: device)
    frame.begin()
    var submitted = false
    defer { if !submitted { frame.command.endCommandBuffer() } }
    for t in memory.all { frame.residency.addAllocation(t) }
    frame.residency.commit()
    guard let encoder = frame.command.makeComputeCommandEncoder() else { throw EffectError("The GPU takes no more work.") }
    let run = GPUPass(encoder, frame, pipelines)
    begin(encoder)
    let constants = try frame.room("step", 1, of: Step.self, device)
    constants[0] = settings(Self.tick, .zero, AirWeather(), self.burns)
    constants[0].count.y = UInt32(max(0, min(fading / box.cell, 4096)))
    // Those of smoke, those of fire, then all blocks that have either.
    let bricks = try frame.room("bricks", max(1, 3 * list.count), of: Brick.self, device)
    for (i, b) in (places.filter { $0.to.w > 0 } + places.filter { $0.fire.w > 0 } + places).enumerated() { bricks[i] = b }
    let stride = MemoryLayout<Brick>.stride
    run.textures(memory.bricks, memory.most, memory.pages)
    run("showNothing", box.cells / 8)
    if let speeds = memory.speeds {
      run.textures(speeds)
      run("showStill", box.cells / 4)
    }
    if !list.isEmpty {
      run.buffer("step", 0)
      if smokes > 0 {
        run.buffer("bricks", 1)
        run.textures(smoke, memory.bricks)
        run("show", [34, 34, 34 * smokes])
      }
      if fires > 0, let fire = memory.fire {
        run.buffer("bricks", 1, offset: smokes * stride)
        run.textures(smoke, one, fire)
        run("showFire", [34, 34, 34 * fires])
      }
      run.barrier()
      run.buffer("bricks", 1, offset: (smokes + fires) * stride)
      run.textures(memory.bricks, memory.most, memory.pages, memory.fire ?? memory.bricks)
      run("showMost", [4, 4, 4 * list.count])
      if let speeds = memory.speeds {
        run.textures(speed, speeds, smoke)
        run("showSpeed", [8, 8, 8 * list.count])
      }
    }
    if let embers, let flying = memory.embers, let heads = memory.heads {
      run.textures(heads)
      run.table.setAddress(flying.gpuAddress, index: 1)
      run("noEmbers", box.cells / 8)
      run.barrier()
      run.buffer("step", 0)
      if let skin, let burnt, let skins = memory.skins {
        let told = try frame.room("bodies", things.count, of: Burning.self, device)
        for (i, t) in things.enumerated() { told[i] = t }
        for (i, b) in [skin, burnt].enumerated() { run.table.setAddress(b.gpuAddress, index: 1 + i) }
        run.buffer("bodies", 3)
        run.table.setAddress(skins.gpuAddress, index: 4)
        run.table.setAddress(flying.gpuAddress, index: 5)
        run("showSkin", [skins.length / 8, 1, 1])
        run.barrier()
      }
      run.table.setAddress(flying.gpuAddress, index: 1)
      run.table.setAddress(embers.gpuAddress, index: 2)
      encoder.setThreadgroupMemoryLength(1024, index: 0)
      run.single("showEmbers", threads: 256)
    }
    end(encoder)
    submitted = true
    commit(frame, times: false)
    return AirVolume(origin: box.origin, cell: box.cell, cells: box.cells, memory, count: smokes, fires: fires, points: (memory.skins?.length ?? 0) / 8, wind: gust, steam: white, made: (work, work.count)) { [pool] in pool.put($0) }
  }

  /// Waits until the GPU has worked out every step. Throws when macOS stopped it at one.
  public func wait() throws { try wait(for: work.count) }
  /// Why macOS stopped the GPU at something that this solver gave it (docs/GPUStops.md); nil while all is well. All else throws from then on: go on with another solver, from the last
  /// air that was kept, as `EffectTrack` does.
  public var stopReason: String? { work.stopReason }
  /// How many pieces of work it gave to the GPU, and up to which of them all are done, as far as is known.
  var pieces: (sent: UInt64, done: UInt64) { (work.count, work.done) }
  /// Whether a picture is one of its own that the GPU did not get to before it was stopped.
  func hasLost(_ volume: AirVolume) -> Bool { stopReason != nil && volume.ready.map { $0.event === work.event && $0.value > work.done } ?? false }
  /// Whether the GPU is so far behind that the next step, its picture or keeping its air would wait for it.
  public var isBusy: Bool {
    work.isWaiting(for: max(frames[(steps + min(parts, Self.ahead) - 1) % Self.ahead].value, shows[(shown + 1) % shows.count].value))
  }
  private func wait(for value: UInt64) throws {
    try work.wait(for: value)
    if let stopReason { throw EffectError(stopReason) }
  }
  /// What comes in here waits for all that came before: steps, air that is copied, memory that was given to blocks.
  private func begin(_ encoder: any MTL4ComputeCommandEncoder) {
    encoder.barrier(afterQueueStages: [.dispatch, .blit, .resourceState], beforeStages: [.dispatch, .blit], visibilityOptions: isSparse ? [.device, .resourceAlias] : .device)
  }
  /// The next step may give memory to blocks that this work still reads as nothing, or take it from some: that waits for it.
  private func end(_ encoder: any MTL4ComputeCommandEncoder) {
    if isSparse { encoder.barrier(afterStages: [.dispatch, .blit], beforeQueueStages: .resourceState, visibilityOptions: [.device, .resourceAlias]) }
    encoder.endEncoding()
  }
  private func commit(_ frame: AirFrame, times: Bool) {
    frame.residency.commit()
    frame.command.endCommandBuffer()
    let isStep = frames.contains { $0 === frame }
    frame.value = work.commit(frame.command) { [pipelines, frame, outcome] feedback in
      withExtendedLifetime(pipelines) {}
      let time = (feedback.gpuEndTime - feedback.gpuStartTime) * 1000
      let passes = times ? frame.times() : [:]
      #if MG_PROFILER
      if Profiler.isRecording {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let ticks = { (seconds: Double) -> UInt64 in UInt64(max(seconds, 0) * 1e9 * Double(info.denom) / Double(info.numer)) }
        Profiler.gpuPass(isStep ? "air" : "smoke to bricks", start: ticks(feedback.gpuStartTime), end: ticks(feedback.gpuEndTime), window: 0)
        var from = feedback.gpuStartTime
        for (name, title) in zip(AirFrame.parts, AirFrame.titles) {
          guard let part = passes[name] else { continue }
          Profiler.gpuPass(title, start: ticks(from), end: ticks(from + part / 1000), window: 0)
          from += part / 1000
        }
      }
      #endif
      outcome.withLock {
        if isStep { $0.milliseconds = time }
        if times { $0.passes = passes }
      }
    }
  }

  /// How the air is after the last step.
  public struct State: Codable, Equatable, Sendable {
    /// Cells that are worked out, and that the box has.
    public var used = 0, cells = 0
    public var bytes = 0
    /// Time on the GPU of the last step.
    public var milliseconds = 0.0
    /// Of each part of it, when asked for with `measuresPasses`.
    public var passes = [String: Double]()
    /// Grams of soot in the air.
    public var smoke = 0.0
    /// Kilojoules that the air has more than its surroundings.
    public var heat = 0.0
    /// Joules of all that moves, seen from the wind.
    public var motion = 0.0
    /// m/s
    public var fastest: Float = 0
    /// Grams in a cubic metre.
    public var densest: Float = 0
    /// How much more air a cell takes in than it gives, as a part of what flows through it. On average, over the cells away from objects and open sides.
    public var squeezed: Float = 0
    /// Grams of fuel gas that have not burnt yet.
    public var fuel = 0.0
    /// Kilowatts that the fire gives, with what it radiates.
    public var burning = 0.0
    /// The hottest place, in kelvins.
    public var hottest: Float = 293
    /// How high the flame reaches above the bottom of the box, in metres. 0 without one.
    public var flame: Float = 0
    /// Whether smoke was cut off since the box had no more cells to give.
    public var isFull = false
    /// Of all things that burn, the part of their wood that has not turned to gas and char yet.
    public var wood: Float = 1
    /// Grams of gas that they give in a second.
    public var gas: Float = 0
    /// Square metres of their skin that are hotter than 800 kelvins, and how hot the hottest place is.
    public var glowing: Float = 0, hottestSkin: Float = 293
    /// How many embers and sparks fly.
    public var embers = 0
    /// How loud something popped in the step: 0 for nothing, 0.2 as most do, 3 for the loudest.
    public var crackle: Float = 0
    /// Grams of water that boiled in the step, as far as the steam got into the air.
    public var boiled: Float = 0
    public init() {}
  }
  /// Waits for the last step and looks at it. With `waiting` false it is what the last step that is done found out, a few steps ago at most.
  /// Before the first step it is empty, whatever `fill` put there.
  public func state(waiting: Bool = true) throws -> State {
    if waiting { try wait() }
    note()
    var s = found
    s.cells = box.cells.x * box.cells.y * box.cells.z
    if steps > 0, waiting { s.used = tiles.used.count * 32 * 32 * 32 }
    s.bytes = (store?.bytes ?? 0) + 3 * wrong.length + weights.length + [skin, burnt, embers, cells, wet].reduce(0) { $0 + ($1?.length ?? 0) }
    (s.milliseconds, s.passes) = outcome.withLock { ($0.milliseconds, $0.passes) }
    return s
  }
  /// What was burnt in each call of `step` that nobody was told of yet, in kilowatts, as far as it is known by now: the last few steps are still on their way.
  /// Whoever makes a sound of it asks for it after every step. A step without a fuel gives 0.
  public func takeBurnt() -> [Float] { takeStates().map { Float($0.burning) } }
  /// How the air was after each call of `step` that nobody was told of yet, `takeBurnt` included. What it burnt is that of the whole call. The memory it takes and the time
  /// it took are left out.
  public func takeStates() -> [State] {
    note()
    defer { told.removeAll(keepingCapacity: true) }
    return told
  }
  /// What the last step that is done found out, how many are, and what each found.
  private var found = State(), noted = 0, told = [State](), part = 0.0, popped: Float = 0, boiled: Float = 0
  private func note() {
    let done = work.done
    while noted < steps, case let frame = frames[noted % Self.ahead], frame.value <= done {
      noted += 1
      guard let used = frame.used, let holds = frame.contents("holds", of: Holds.self), let sums = frame.contents("sums", of: SIMD4<Float>.self) else { continue }
      var sum = SIMD4<Double>.zero, more = SIMD4<Double>.zero, s = State()
      for i in 0..<used.count * 64 {
        sum += SIMD4<Double>(sums[2 * i])
        more += SIMD4<Double>(sums[2 * i + 1])
      }
      for i in 0..<used.count {
        let h = holds[i]
        (s.fastest, s.densest, s.hottest, s.flame) = (max(s.fastest, h.fast), max(s.densest, h.dense), max(s.hottest, h.hot), max(s.flame, h.flame))
      }
      let volume = pow(Double(box.cell), 3)
      s.heat = sum.x * volume * Double(Self.heatOfAir) / 1000
      s.smoke = sum.y * volume
      s.fuel = more.x * volume
      s.burning = more.y * volume * 1000
      s.motion = 0.5 * 1.2 * sum.z * volume
      s.squeezed = sum.z > 0 ? Float((sum.w / sum.z).squareRoot()) : 0
      s.used = used.count * 32 * 32 * 32
      s.cells = box.cells.x * box.cells.y * box.cells.z
      s.isFull = !all && s.used + 32 * 32 * 32 > mostCells
      if frame.skin > 0, let k = frame.contents("sparks", of: Sparks.self)?[0] {
        (s.wood, s.gas, s.glowing) = (Float(k.wood) / 1e7 / frame.skin, Float(k.gas) / 1e6, Float(k.glowing) / 1e7)
        (s.hottestSkin, s.crackle) = (max(Float(k.hottest), 293), k.loud)
      }
      if let k = frame.contents("sparks", of: Sparks.self)?[0] { (s.embers, s.boiled) = (Int(k.embers), Float(k.misted) * 1e-3 * Float(volume) / Self.mists) }
      found = s
      guard let share = frame.share else { continue }
      if share > 0 { part += share * s.burning }
      popped = max(popped, s.crackle)
      boiled += s.boiled
      if frame.ends {
        (s.burning, s.crackle, s.boiled) = (part, popped, boiled)
        told.append(s)
        (part, popped, boiled) = (0, 0, 0)
      }
    }
  }

  /// Every cell of the box, for tests and for looking at single places.
  public struct Cells: Sendable {
    public let cells: SIMD3<Int>
    /// Through the low side of each cell along x, y and z, in m/s and without the wind.
    public var speed: [SIMD3<Float>]
    /// The heat that a cubic metre holds more than the air around, over what a cubic metre of that air takes for each kelvin. Mildly warm air is as many
    /// kelvins warmer than the air around. `warmth(at:)` gives it for hot gas.
    public var warmth: [Float]
    /// Grams in a cubic metre.
    public var smoke: [Float]
    /// Grams of fuel gas in a cubic metre, and of fuel that has burnt.
    public var fuel, burnt: [Float]
    /// Megawatts in a cubic metre that the last step burnt. `fill` leaves it out.
    public var burning: [Float]
    /// Still, clean air.
    public init(_ cells: SIMD3<Int>) {
      self.cells = cells
      let count = cells.x * cells.y * cells.z
      speed = Array(repeating: .zero, count: count)
      warmth = Array(repeating: 0, count: count)
      (smoke, fuel, burnt, burning) = (warmth, warmth, warmth, warmth)
    }
    public func index(_ x: Int, _ y: Int, _ z: Int) -> Int { x + cells.x * (y + cells.y * z) }
    /// The warmth of gas of so many kelvins. `hotter` in Air.metal goes the other way.
    public static func warmth(at temperature: Float) -> Float {
      let hotter = max(temperature - 293, 0)
      return 293 * hotter * (1 + 1.3e-4 * hotter) / (293 + hotter)
    }
  }
  public func read() throws -> Cells {
    try wait()
    let n = box.cells, count = n.x * n.y * n.z
    guard count <= 32 << 20 else { throw EffectError("That is too much to read at once.") }
    guard store != nil else { return Cells(n) }
    guard let buffer = device.makeBuffer(length: 3 * count * 8, options: .storageModeShared) else { throw EffectError("That is too much to read at once.") }
    try transfer(buffer) { encoder in
      for (i, texture) in ([speed, smoke, one] as [any MTLTexture]).enumerated() {
        encoder.copy(sourceTexture: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: n.x, height: n.y, depth: n.z),
                     destinationBuffer: buffer, destinationOffset: i * count * 8, destinationBytesPerRow: n.x * 8, destinationBytesPerImage: n.x * n.y * 8)
      }
    }
    try wait()
    let all = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: SIMD4<Float16>.self), count: 3 * count)
    var out = Cells(n)
    out.speed = all[..<count].map { SIMD3(Float($0.x), Float($0.y), Float($0.z)) }
    out.warmth = all[count..<2 * count].map { Float($0.x) }
    out.smoke = all[count..<2 * count].map { Float($0.y) }
    out.fuel = all[count..<2 * count].map { Float($0.z) }
    out.burnt = all[count..<2 * count].map { Float($0.w) }
    if burns != nil { out.burning = all[(2 * count)...].map { Float($0.y) } }
    return out
  }
  /// How the air is in one place.
  public struct Sample: Equatable, Sendable {
    /// Kelvins.
    public var temperature: Float
    /// m/s, with the wind.
    public var speed: SIMD3<Float>
    /// Grams in a cubic metre.
    public var smoke, fuel: Float
    public init(temperature: Float = 293, speed: SIMD3<Float> = .zero, smoke: Float = 0, fuel: Float = 0) {
      self.temperature = temperature
      self.speed = speed
      self.smoke = smoke
      self.fuel = fuel
    }
  }
  /// The air after the last step in up to 4096 places of the world, read between the cells around them. It waits for the GPU. Outside of the box, and where
  /// nothing is worked out, the air is clean, 293 K and goes with the wind.
  public func sample(_ places: [SIMD3<Float>]) throws -> [Sample] {
    guard places.count <= 4096 else { throw EffectError("At most 4096 places at once.") }
    guard steps > 0, !places.isEmpty else { return places.map { _ in Sample(speed: gust) } }
    let frame = shows[shown % shows.count]
    try wait(for: frame.value)
    shown += 1
    frame.begin()
    var submitted = false
    defer { if !submitted { frame.command.endCommandBuffer() } }
    guard let encoder = frame.command.makeComputeCommandEncoder() else { throw EffectError("The GPU takes no more work.") }
    let run = GPUPass(encoder, frame, pipelines)
    begin(encoder)
    try frame.room("step", 1, of: Step.self, device)[0] = settings(Self.tick, gust, AirWeather(), burns)
    let list = try frame.room("places", places.count, of: SIMD4<Float>.self, device)
    for (i, p) in places.enumerated() { list[i] = SIMD4(p, 0) }
    let found = try frame.room("found", 2 * places.count, of: SIMD4<Float>.self, device)
    run.buffer("step", 0)
    run.buffer("places", 1)
    run.buffer("found", 2)
    run.textures(speed, smoke, one)
    run("look", [places.count, 1, 1])
    end(encoder)
    submitted = true
    commit(frame, times: false)
    try wait()
    return places.indices.map { i in
      let (a, b) = (found[2 * i], found[2 * i + 1])
      return Sample(temperature: a.x, speed: SIMD3(b.x, b.y, b.z), smoke: a.y, fuel: a.z)
    }
  }

  /// Puts air into the box before the first step.
  public func fill(_ value: Cells) throws {
    let n = box.cells, count = n.x * n.y * n.z
    guard steps == 0, value.cells == n, value.speed.count == count, value.warmth.count == count, value.smoke.count == count, value.fuel.count == count,
          value.burnt.count == count else {
      throw EffectError("Air is filled in before the first step, for every cell.")
    }
    guard let buffer = device.makeBuffer(length: 2 * count * 8, options: .storageModeShared) else { throw EffectError("There is no memory for the air.") }
    let to = buffer.contents().assumingMemoryBound(to: SIMD4<Float16>.self)
    var seeds = Array(repeating: all, count: tiles.slots.count)
    for i in 0..<count {
      let v = value.speed[i]
      to[i] = SIMD4(Float16(v.x), Float16(v.y), Float16(v.z), 0)
      to[count + i] = SIMD4(Float16(value.warmth[i]), Float16(value.smoke[i]), Float16(value.fuel[i]), Float16(value.burnt[i]))
      if v != .zero || value.warmth[i] != 0 || value.smoke[i] != 0 || value.fuel[i] != 0 {
        let at = SIMD3(i % n.x, i / n.x % n.y, i / (n.x * n.y))
        for k in 0..<8 {
          // As far as `measure` looks around.
          let near = (at &+ SIMD3(k & 1 == 0 ? -12 : 12, k & 2 == 0 ? -12 : 12, k & 4 == 0 ? -12 : 12)).clamped(lowerBound: .zero, upperBound: n &- 1)
          seeds[tiles.index(near / 32)] = true
        }
      }
    }
    self.seeds = seeds
    for i in smoky.indices { smoky[i] = seeds[i] }
    flaming = smoky
    let new = tiles.take(seeds).new
    _ = try cellStore().follow(tiles, new: new, gone: [], step: 0, done: -1)
    try transfer(buffer) { encoder in
      for (i, texture) in [(0, speed), (0, moving), (1, smoke)] as [(Int, any MTLTexture)] {
        encoder.copy(sourceBuffer: buffer, sourceOffset: i * count * 8, sourceBytesPerRow: n.x * 8, sourceBytesPerImage: n.x * n.y * 8,
                     sourceSize: MTLSize(width: n.x, height: n.y, depth: n.z), destinationTexture: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
      }
    }
  }
  private func transfer(_ buffer: any MTLBuffer, _ body: (any MTL4ComputeCommandEncoder) throws -> Void) throws {
    try transfer(buffer) { encoder, _ in try body(encoder) }
  }
  private func transfer(_ buffer: any MTLBuffer, _ body: (any MTL4ComputeCommandEncoder, AirFrame) throws -> Void) throws {
    let frame = shows[shown % shows.count]
    try wait(for: frame.value)
    shown += 1
    frame.begin()
    frame.residency.addAllocation(buffer)
    frame.residency.commit()
    guard let encoder = frame.command.makeComputeCommandEncoder() else { frame.command.endCommandBuffer(); throw EffectError("The GPU takes no more work.") }
    begin(encoder)
    defer {
      end(encoder)
      commit(frame, times: false)
    }
    try body(encoder, frame)
  }

  // MARK: going along

  /// Moves the room by whole blocks so that a place is about in the middle of it, once that is more than a block and a half away from there. The air stays where it is in the world, and what is
  /// not in the room any more is gone. It does not wait for the GPU.
  public func follow(_ place: SIMD3<Float>) throws {
    let way = box.way(to: place)
    guard way != .zero else { return }
    let had = tiles, next = tiles.moved(by: way)
    func shifted(_ list: [Bool]) -> [Bool] {
      var out = Array(repeating: false, count: list.count)
      for i in list.indices where list[i] { let at = had.place(i) &- way; if had.isInside(at) { out[had.index(at)] = true } }
      return out
    }
    let kept = had.used.enumerated().compactMap { n, i in let at = had.place(i) &- way; return had.isInside(at) ? (n: n, from: had.place(i) &* 32, to: at &* 32) : nil }
    // What is worked out from nothing in each step need not come along.
    let parts = Array(Self.parts(steps)[..<(burns == nil ? 3 : 4)]), textures = store == nil ? [] : lasting
    let bytes = (parts.last! + 1) * had.used.count * Self.blockBytes, cells = MTLSize(width: 32, height: 32, depth: 32)
    if !kept.isEmpty {
      if (aside?.length ?? 0) < bytes {
        guard let made = device.makeBuffer(length: bytes + bytes / 2, options: .storageModePrivate) else { throw EffectError("There is no memory to move the air.") }
        residency.addAllocation(made)
        residency.commit()
        drop([aside].compactMap { $0 })
        aside = made
      }
      try transfer(aside!) { encoder in
        for (n, texture) in Dictionary(zip(parts, textures), uniquingKeysWith: { a, _ in a }) {
          for k in kept {
            encoder.copy(sourceTexture: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: k.from.x, y: k.from.y, z: k.from.z), sourceSize: cells, destinationBuffer: aside!,
                         destinationOffset: (n * had.used.count + k.n) * Self.blockBytes, destinationBytesPerRow: 32 * 8, destinationBytesPerImage: 32 * 32 * 8)
          }
        }
      }
    }
    let before = Set(had.used), after = Set(next.used)
    // The last steps may all be on their way still.
    let empty = try store?.follow(next, new: next.used.filter { !before.contains($0) }, gone: had.used.filter { !after.contains($0) }, step: turn, done: turn - Self.ahead - 1) ?? []
    if !had.used.isEmpty {
      try transfer(aside ?? wrong) { encoder, frame in
        if !empty.isEmpty {
          let places = try frame.room("empty", empty.count, of: Block.self, device)
          for (i, at) in empty.enumerated() { places[i] = Block(at: SIMD4(SIMD3<Int32>(truncatingIfNeeded: at &* 32), 0), of: .zero) }
          frame.residency.commit()
          let run = GPUPass(encoder, frame, pipelines)
          run.buffer("empty", 1)
          run.textures(speed, moving, smoke, one, two)
          run("clear", [32, 32, 32 * empty.count])
          encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .blit)
        }
        for (n, texture) in zip(parts, textures) {
          for k in kept {
            encoder.copy(sourceBuffer: aside!, sourceOffset: (n * had.used.count + k.n) * Self.blockBytes, sourceBytesPerRow: 32 * 8, sourceBytesPerImage: 32 * 32 * 8, sourceSize: cells,
                         destinationTexture: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: k.to.x, y: k.to.y, z: k.to.z))
          }
        }
      }
    }
    (smoky, flaming, seeds) = (shifted(smoky), shifted(flaming), seeds.map(shifted))
    tiles = next
    box.moves &+= way
  }
  /// Where the air is while it moves.
  private var aside: (any MTLBuffer)?

  // MARK: going back

  /// All that the steps to come depend on, as it was after a step: `save` makes one, and `restore` goes on from it bit for bit. It never changes. Only the solver
  /// that made it, or one with the same box, can use it.
  public final class Moment {
    /// What the last few steps found out, which tells later ones what they need. It comes in while these are worked out.
    fileprivate struct Found { let used: [Int]; let moves: SIMD3<Int>; let holds: [Holds]; let sums: [SIMD4<Float>]; let sparks: Sparks?; let skin, seconds: Float }
    fileprivate let box: AirBox, tiles: CellTiles
    public let steps: Int
    fileprivate let seconds: Double, fastest, radiates, rush, calm, steam, white: Float, parted, thrown: Int, hasEmbers: Bool, gust: SIMD3<Float>, burns: Fuel?
    fileprivate let smoky, flaming, reached: [Bool], seeds: [Bool]?
    /// By how many steps earlier, from the first of them on.
    fileprivate var found: [Found?]
    fileprivate let bodies: [Body], things: [Burning]
    /// Textures of all used blocks, one after the other, then the pressures of all places, what has burnt of all things, and the embers.
    fileprivate let buffer: any MTLBuffer
    /// Which of them each texture is. After every second step what the speed is worked out from is the speed itself (`letGo`).
    fileprivate var parts: [Int] { AirSolver.parts(steps) }
    public var bytes: Int { buffer.length }
    /// Whether the last steps before it are done. Only its own solver goes on from one that is not whole: it waits for them.
    var isWhole: Bool { found.allSatisfy { $0 != nil } }

    fileprivate init(_ s: AirSolver, _ buffer: any MTLBuffer) {
      (box, tiles, steps, seconds, fastest, radiates, rush, calm, parted) = (s.box, s.tiles, s.steps, s.seconds, s.fastest, s.radiates, s.rush, s.calm, s.parts)
      (thrown, hasEmbers, steam, white) = (s.thrown, s.embers != nil, s.steam, s.white)
      (gust, burns, smoky, flaming, reached, seeds) = (s.gust, s.burns, s.smoky, s.flaming, s.reached, s.seeds)
      found = Array(repeating: nil, count: min(s.steps, AirSolver.ahead))
      (bodies, things) = (s.bodies, s.things)
      self.buffer = buffer
    }
  }
  private static func parts(_ steps: Int) -> [Int] { steps % 2 == 0 ? [0, 0, 1, 2] : [0, 1, 2, 3] }
  /// Bytes of a block in one texture, and of its pressure.
  private static let blockBytes = 32 * 32 * 32 * 8, pressureBytes = 32 * 32 * 32 * 4
  /// Those that wait for what the last steps before them find out.
  private var unfinished = [Moment]()
  /// How much `save` would take now.
  public var momentBytes: Int { Self.airBytes(steps, tiles) + (burnt?.length ?? 0) + (embers?.length ?? 0) }
  private static func airBytes(_ steps: Int, _ tiles: CellTiles) -> Int { (parts(steps)[3] + 1) * blockBytes * tiles.used.count + 2 * pressureBytes * tiles.room }

  /// Keeps the air as it is after the last step. It does not wait for the GPU.
  public func save() throws -> Moment {
    guard let buffer = device.makeBuffer(length: max(16, momentBytes), options: .storageModePrivate) else { throw EffectError("There is no memory to keep the air.") }
    let moment = Moment(self, buffer)
    try transfer(buffer) { encoder, frame in
      for (n, texture) in Dictionary(zip(moment.parts, tiles.used.isEmpty ? [] : lasting), uniquingKeysWith: { a, _ in a }) {
        for (i, index) in tiles.used.enumerated() {
          let at = tiles.place(index) &* 32
          encoder.copy(sourceTexture: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: at.x, y: at.y, z: at.z),
                       sourceSize: MTLSize(width: 32, height: 32, depth: 32), destinationBuffer: buffer,
                       destinationOffset: (n * tiles.used.count + i) * Self.blockBytes, destinationBytesPerRow: 32 * 8, destinationBytesPerImage: 32 * 32 * 8)
        }
      }
      let first = (moment.parts[3] + 1) * tiles.used.count * Self.blockBytes, size = tiles.room * Self.pressureBytes
      if size > 0 { for i in 0..<2 { encoder.copy(sourceBuffer: pressures[i], sourceOffset: 0, destinationBuffer: buffer, destinationOffset: first + i * size, size: size) } }
      var next = first + 2 * size
      for b in [burnt, embers].compactMap({ $0 }) {
        encoder.copy(sourceBuffer: b, sourceOffset: 0, destinationBuffer: buffer, destinationOffset: next, size: b.length)
        next += b.length
      }
    }
    if !moment.found.isEmpty { unfinished.append(moment) }
    return moment
  }
  /// Hands what a step found out to those that need it, before it is written over.
  private func keep(_ frame: AirFrame, of step: Int) {
    guard !unfinished.isEmpty, step >= 0, let used = frame.used, let holds = frame.contents("holds", of: Holds.self), let sums = frame.contents("sums", of: SIMD4<Float>.self) else { return }
    for m in unfinished {
      let i = step - m.steps + m.found.count
      guard m.found.indices.contains(i), m.found[i] == nil else { continue }
      m.found[i] = Moment.Found(used: used, moves: frame.moves, holds: Array(UnsafeBufferPointer(start: holds, count: used.count)), sums: Array(UnsafeBufferPointer(start: sums, count: 128 * used.count)),
                                sparks: frame.contents("sparks", of: Sparks.self)?[0], skin: frame.skin, seconds: frame.seconds)
    }
    unfinished.removeAll { m in m.found.allSatisfy { $0 != nil } }
  }
  /// Waits for the steps on their way. Every moment is whole then.
  func finish() throws {
    try wait()
    note()
    for step in max(0, steps - Self.ahead)..<steps { keep(frames[step % Self.ahead], of: step) }
  }
  /// The air is again as it was when that was saved, and the next step goes on from there. It waits for the steps on their way: `takeStates` still tells of them.
  public func restore(_ moment: Moment) throws {
    var began = moment.box
    began.moves = box.moves
    guard began == box else { throw EffectError("That air is of another box.") }
    try finish()
    guard moment.found.allSatisfy({ $0 != nil }) else { throw EffectError("That air was not kept to the end.") }
    let next = moment.tiles, had = tiles, before = Set(had.used), after = Set(next.used)
    turn += 1
    // A solver that has done nothing yet waits for what is copied here instead: 0 would say that nobody found anything out.
    let done = max(work.count, 1)
    // Air in which nothing has happened yet needs no store.
    let store = try moment.steps > 0 || !next.used.isEmpty ? cellStore() : self.store
    let empty = try store?.follow(next, new: next.used.filter { !before.contains($0) }, gone: had.used.filter { !after.contains($0) }, step: turn, done: turn - 1) ?? []
    try transfer(moment.buffer) { encoder, frame in
      if !empty.isEmpty {
        let places = try frame.room("empty", empty.count, of: Block.self, device)
        for (i, at) in empty.enumerated() { places[i] = Block(at: SIMD4(SIMD3<Int32>(truncatingIfNeeded: at &* 32), 0), of: .zero) }
        frame.residency.commit()
        let run = GPUPass(encoder, frame, pipelines)
        run.buffer("empty", 1)
        run.textures(speed, moving, smoke, one, two)
        run("clear", [32, 32, 32 * empty.count])
        encoder.barrier(afterEncoderStages: .dispatch, beforeEncoderStages: .blit)
      }
      try grow(next.room, encoder)
      _ = try arrange(moment.bodies.map { ($0.id, $0.skin) }, encoder)
      if moment.hasEmbers { try makeEmbers(encoder) } else if let embers {
        drop([embers])
        self.embers = nil
      }
      encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .blit)
      frame.residency.commit()
      let count = next.used.count
      for (n, texture) in zip(moment.parts, count == 0 ? [] : lasting) {
        for (i, index) in next.used.enumerated() {
          let at = next.place(index) &* 32
          encoder.copy(sourceBuffer: moment.buffer, sourceOffset: (n * count + i) * Self.blockBytes, sourceBytesPerRow: 32 * 8, sourceBytesPerImage: 32 * 32 * 8,
                       sourceSize: MTLSize(width: 32, height: 32, depth: 32), destinationTexture: texture, destinationSlice: 0, destinationLevel: 0,
                       destinationOrigin: MTLOrigin(x: at.x, y: at.y, z: at.z))
        }
      }
      let first = (moment.parts[3] + 1) * count * Self.blockBytes, size = next.room * Self.pressureBytes
      for i in 0..<2 where room > 0 {
        if size > 0 { encoder.copy(sourceBuffer: moment.buffer, sourceOffset: first + i * size, destinationBuffer: pressures[i], destinationOffset: 0, size: size) }
        // A place that nobody had by then starts from nothing.
        if room > next.room { encoder.fill(buffer: pressures[i], range: size..<room * Self.pressureBytes, value: 0) }
      }
      var from = first + 2 * size
      for b in [burnt, embers].compactMap({ $0 }) {
        encoder.copy(sourceBuffer: moment.buffer, sourceOffset: from, destinationBuffer: b, destinationOffset: 0, size: b.length)
        from += b.length
      }
    }
    (box, tiles, steps, seconds, fastest, radiates, rush, calm, parts) = (moment.box, next, moment.steps, moment.seconds, moment.fastest, moment.radiates, moment.rush, moment.calm, moment.parted)
    (thrown, steam, white) = (moment.thrown, moment.steam, moment.white)
    things = moment.things
    (gust, burns, smoky, flaming, reached, seeds) = (moment.gust, moment.burns, moment.smoky, moment.flaming, moment.reached, moment.seeds)
    for frame in frames { (frame.value, frame.used, frame.share, frame.ends, frame.generation, frame.skin) = (0, nil, nil, true, -1, 0) }
    for (i, found) in moment.found.enumerated() {
      guard let found else { continue }
      let frame = frames[(steps - moment.found.count + i) % Self.ahead]
      try frame.room("holds", max(1, found.used.count), of: Holds.self, device).update(from: found.holds, count: found.holds.count)
      try frame.room("sums", max(1, found.used.count) * 128, of: SIMD4<Float>.self, device).update(from: found.sums, count: found.sums.count)
      if let sparks = found.sparks { try frame.room("sparks", 1, of: Sparks.self, device)[0] = sparks }
      (frame.used, frame.moves, frame.value, frame.skin, frame.seconds) = (found.used, found.moves, done, found.skin, found.seconds)
    }
    // What its last step found out is read again, but was told already.
    (self.found, noted, part, popped, boiled) = (State(), max(0, steps - 1), 0, 0, 0)
  }
}

extension AirShape {
  /// How far a place is outside of it, in metres, seen from its middle. Below 0 inside. `outside` in Air.metal is the same.
  public func distance(_ p: SIMD3<Float>) -> Float {
    switch self {
    case .sphere(let r): return simd_length(p) - r
    case .box(let half):
      let d = simd_abs(p) - half
      return simd_length(simd_max(d, .zero)) + min(d.max(), 0)
    case .capsule(let r, let half): return simd_length(p - [0, simd_clamp(p.y, -half, half), 0]) - r
    case .cylinder(let r, let half):
      let d = SIMD2(simd_length(SIMD2(p.x, p.z)) - r, abs(p.y) - half)
      return simd_length(simd_max(d, .zero)) + min(d.max(), 0)
    case .field(let field): return field.distance(p)
    }
  }
}
