import CryptoKit
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects
import MetalGraphicsSimulation

/// An effect along the timeline: the same tick is the same air, however one gets there, and nothing is worked out that is known.
final class EffectTrackTests: XCTestCase {
  private var device: (any MTLDevice)!
  private var box: AirBox!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
    box = try AirBox(size: [2, 2, 2], cell: 1.0 / 32)
  }
  private func note(_ line: String) { print("MEASURED \(name): \(line)") }

  /// A fire in a wind that is stronger from a tick on, and a ball that comes by.
  private func input(windier tick: Int = .max) -> EffectTrack.Input {
    { [box] t in
      let burner = AirSource(shape: .cylinder(radius: 0.15, half: 0.02), position: [0, 0.15, 0], uneven: 0.5, fuel: 1)
      let ball = AirObstacle(shape: .sphere(radius: 0.15), position: [1 - Float(t) / 100, 0.8, 0], velocity: [-1.2, 0, 0])
      return AirInput(weather: AirWeather(wind: [t < tick ? 0.3 : 0.6, 0, 0], turbulence: 1), sources: [burner], obstacles: [burner.plate(cell: box!.cell), ball], fuel: .propane)
    }
  }
  private func bits(_ volume: AirVolume?) throws -> [Data] {
    let volume = try XCTUnwrap(volume)
    if let ready = volume.ready { XCTAssertTrue(ready.event.wait(untilSignaledValue: ready.value, timeoutMS: 10_000)) }
    func data(_ texture: any MTLTexture, _ size: Int, _ from: SIMD3<Int> = .zero, _ side: SIMD3<Int>? = nil) -> Data {
      let n = side ?? SIMD3(texture.width, texture.height, texture.depth)
      var out = Data(count: n.x * n.y * n.z * size)
      out.withUnsafeMutableBytes {
        texture.getBytes($0.baseAddress!, bytesPerRow: n.x * size, bytesPerImage: n.x * n.y * size, from: MTLRegionMake3D(from.x, from.y, from.z, n.x, n.y, n.z), mipmapLevel: 0, slice: 0)
      }
      return out
    }
    let side = SIMD3(repeating: AirVolume.brick)
    return [data(volume.pages, 4), data(volume.most, 4), data(volume.speeds!, 8)] + (0..<volume.count).map { data(volume.bricks, 2, AirVolume.Memory.place($0), side) }
      + (0..<volume.fires).map { data(volume.fire!, 8, AirVolume.Memory.place($0), side) }
  }

  func testATickIsTheSameHoweverOneGetsThere() throws {
    let memory = EffectMemory(), played = try EffectTrack(box, fading: 0.2, on: device, memory: memory), input = input()
    var pictures = [Int: [Data]]()
    for tick in stride(from: 2, through: 300, by: 2) {
      XCTAssertTrue(try played.go(to: tick, near: 4, input: input))
      XCTAssertEqual(played.shown?.tick, tick)
      if [50, 51, 199, 200, 300].contains(tick) { pictures[tick] = try bits(played.shown?.volume) }
    }
    XCTAssertEqual(played.steps, 300)
    XCTAssertEqual(try played.state().burning, Double(try XCTUnwrap(played.burnt(from: 300).first)), accuracy: 1e-3)
    let heat = played.burnt(from: 1)
    XCTAssertEqual(heat.count, 300)
    XCTAssertGreaterThan(heat[299], 10)

    // Back to what is kept: nothing is worked out.
    XCTAssertTrue(try played.go(to: 200, input: input))
    XCTAssertEqual(try bits(played.shown?.volume), pictures[200])
    XCTAssertEqual(played.steps, 300)
    XCTAssertEqual(played.at, 300)
    // Between two pictures: from the full second before it.
    XCTAssertTrue(try played.go(to: 199, input: input))
    XCTAssertEqual(played.at, 199)
    let steps = played.steps - 300
    XCTAssertTrue((78...79).contains(steps), "\(steps)")
    pictures[199] = try bits(played.shown?.volume)
    // Played on from there the kept ones do, and at their end the air is there soon.
    for tick in stride(from: 202, through: 300, by: 2) { XCTAssertTrue(try played.go(to: tick, near: 4, input: input)) }
    XCTAssertEqual(played.steps, 300 + steps)
    XCTAssertTrue(try played.go(to: 302, near: 4, input: input))
    XCTAssertEqual(played.steps, 300 + steps + 2, "it was kept where it had got to")

    // In one go, in another one, which has nothing.
    let other = try EffectTrack(box, fading: 0.2, on: device, memory: EffectMemory())
    for tick in [51, 199, 200, 300, 50] {
      XCTAssertTrue(try other.go(to: tick, input: input))
      if let kept = pictures[tick] { XCTAssertEqual(try bits(other.shown?.volume), kept, "tick \(tick)") }
    }
    XCTAssertEqual(other.burnt(from: 1), heat)
    // To the beginning and into the air itself.
    XCTAssertTrue(try other.go(to: 0, input: input))
    XCTAssertNil(other.shown)
    let before = other.steps
    XCTAssertTrue(try other.go(to: 200, whole: true, input: input))
    XCTAssertEqual(other.at, 200)
    XCTAssertTrue((79...80).contains(other.steps - before))
    XCTAssertEqual(try bits(other.shown?.volume), pictures[200])
  }

  func testAChangeCountsFromWhereItIs() throws {
    let memory = EffectMemory(), track = try EffectTrack(box, on: device, memory: memory), calm = input(), windy = input(windier: 151)
    for tick in stride(from: 10, through: 200, by: 10) { try track.go(to: tick, input: calm) }
    try track.finish()
    let before = try bits(track.shown?.volume), heat = track.burnt(from: 1), name = track.name(at: 200)
    XCTAssertEqual(track.steps, 200)

    track.change()
    XCTAssertTrue(try track.go(to: 150, input: windy))
    XCTAssertEqual(track.steps, 200, "until then all is as it was")
    XCTAssertTrue(try track.go(to: 200, input: windy))
    XCTAssertTrue((279...280).contains(track.steps), "from the last full second before the change: \(track.steps)")
    let steps = track.steps
    XCTAssertNotEqual(try bits(track.shown?.volume), before)
    XCTAssertNotEqual(track.name(at: 200), name)
    try track.finish()
    XCTAssertEqual(Array(track.burnt(from: 1)[..<150]), Array(heat[..<150]))
    XCTAssertNotEqual(track.burnt(from: 151), Array(heat[150...]))
    // Undone, everything is still there.
    track.change()
    XCTAssertTrue(try track.go(to: 200, input: calm))
    XCTAssertEqual(try bits(track.shown?.volume), before)
    XCTAssertEqual([track.steps, track.name(at: 200) == name ? 1 : 0], [steps, 1])
    XCTAssertEqual(track.burnt(from: 1), heat)
    // While it plays, a change acts on the air that is there.
    track.change(after: 200)
    XCTAssertTrue(try track.go(to: 202, near: 4, input: input(windier: 0)))
    XCTAssertTrue((81...82).contains(track.steps - steps), "its own air was that of the change before: \(track.steps - steps)")
    XCTAssertEqual(track.name(at: 200), name)

    // Another one of the same box, as after its place was changed and changed back, finds it all.
    let again = try EffectTrack(box, on: device, memory: memory)
    XCTAssertTrue(try again.go(to: 200, input: calm))
    XCTAssertEqual(again.steps, 0)
    XCTAssertEqual(again.burnt(from: 1), heat)
    XCTAssertTrue(try again.go(to: 201, input: calm))
    XCTAssertTrue((80...81).contains(again.steps))
  }

  func testItStopsOnItsWayAndSaysSo() throws {
    let track = try EffectTrack(box, on: device, memory: EffectMemory()), input = input()
    var asked = 0
    XCTAssertFalse(try track.go(to: 100, input: input) {
      asked += 1
      return asked < 7
    })
    XCTAssertEqual([track.at, track.shown?.tick], [7, 7])
    while try !track.go(to: 100, input: input, going: { false }) {}
    XCTAssertEqual([track.at, track.shown?.tick, track.steps], [100, 100, 100])
    // Shortly after a kept picture that one is shown meanwhile.
    let other = try EffectTrack(box, on: device, memory: EffectMemory())
    for tick in [20, 5] { XCTAssertTrue(try other.go(to: tick, input: input)) }
    XCTAssertFalse(try other.go(to: 22, input: input, going: { false }))
    XCTAssertEqual([other.at, other.shown?.tick], [6, 20])
  }

  func testMemoryKeepsWithinItsLimit() throws {
    let input = input(), whole = EffectMemory(), track = try EffectTrack(box, on: device, memory: whole)
    var seen = [Data]()
    // Pictures are packed beside the work, and until then they are large. On a busy machine that takes longer than the steps do, so it is waited for.
    for tick in 1...600 {
      try track.go(to: tick, input: input)
      if tick == 7 { seen = try bits(track.shown?.volume) }
      if tick.isMultiple(of: 10) { whole.settle() }
    }
    whole.settle()
    note("\(whole.count) pictures and 5 airs take \(whole.bytes / 1_000_000) MB, the last picture \(Double(track.shown!.volume.bytes) / 1e6) MB")
    XCTAssertEqual(whole.count, 600)
    XCTAssertTrue(try track.go(to: 7, input: input))
    XCTAssertEqual(track.steps, 600)
    XCTAssertEqual(try bits(track.shown?.volume), seen, "a packed picture is the same")

    let limit = 150_000_000, small = EffectMemory(limit: limit), tight = try EffectTrack(box, on: device, memory: small)
    for tick in 1...600 {
      try tight.go(to: tick, input: input)
      XCTAssertLessThanOrEqual(small.bytes, limit)
      small.settle()
    }
    note("\(small.count) pictures in \(small.bytes / 1_000_000) MB of \(limit / 1_000_000)")
    small.wait()
    small.settle()
    XCTAssertGreaterThan(small.count, 60)
    XCTAssertEqual([1, 600, 601].map(tight.isKept), [false, true, false], "the oldest is gone, and nobody asked for the last one")
    XCTAssertEqual((1...600).count(where: tight.isKept), small.count)
    // The newest are there, the oldest are not, and an air is left further back.
    let steps = tight.steps
    try tight.go(to: 595, input: input)
    XCTAssertEqual(tight.steps, steps)
    try tight.go(to: 150, input: input)
    XCTAssertGreaterThan(tight.steps, steps)
    XCTAssertEqual(try bits(tight.shown?.volume), try { try track.go(to: 150, input: input); return try bits(track.shown?.volume) }())

    small.clear()
    XCTAssertEqual([small.bytes, small.count], [0, 0])
    XCTAssertFalse(tight.isKept(595))
    try tight.go(to: 152, input: input)
    XCTAssertEqual(tight.burnt(from: 1).count, 600, "what is heard of it stays")
  }

  func testPicturesAreMadeReadyBesideTheOneThatIsShown() throws {
    let input = input(), memory = EffectMemory(), track = try EffectTrack(box, on: device, memory: memory), other = try EffectTrack(box, on: device, memory: EffectMemory())
    try track.go(to: 10, input: input)
    let shown = track.shown?.volume
    for tick in stride(from: 12, through: 60, by: 2) { XCTAssertTrue(try track.prepare(tick, input: input)) }
    XCTAssertEqual(track.shown?.tick, 10)
    XCTAssertTrue(track.shown?.volume === shown)
    XCTAssertEqual([10, 11, 12, 60, 62].map(track.isKept), [true, false, true, true, false])
    XCTAssertEqual([track.at, track.steps], [60, 60])
    // They are those of a film, and going along them works nothing out.
    for tick in [12, 40, 60, 10] {
      try track.go(to: tick, input: input)
      try other.go(to: tick, input: input)
      XCTAssertEqual(try bits(track.shown?.volume), try bits(other.shown?.volume), "at \(tick)")
    }
    XCTAssertEqual(track.steps, 60)
    XCTAssertTrue(try track.prepare(30, input: input), "what is there is there")
    XCTAssertEqual(track.steps, 60)
    // It stops on its way when it is told to, and goes on from there.
    XCTAssertFalse(try track.prepare(80, input: input, going: { false }))
    XCTAssertEqual([track.steps, track.shown?.tick], [61, 10])
    XCTAssertFalse(track.isKept(80))
    XCTAssertTrue(try track.prepare(80, input: input))
    XCTAssertEqual(track.steps, 80)
  }

  func testHowFullTheMemoryIsRisesUntilNothingFitsAnyMore() throws {
    let input = input(), memory = EffectMemory(limit: 150_000_000), track = try EffectTrack(box, on: device, memory: memory)
    XCTAssertEqual(memory.packedBytes, 0)
    var full = [Double](), taken = [Double]()
    for tick in 1..<2000 {
      if memory.isFull(since: 0) {
        memory.wait()
        if memory.isFull(since: 0) { break }
      }
      XCTAssertTrue(try track.prepare(tick, input: input))
      full.append(Double(memory.packedBytes) / Double(memory.limit))
      taken.append(Double(memory.bytes) / Double(memory.limit))
    }
    let half = full.count / 2
    note(String(format: "%d pictures: %.2f of the memory at half of them, where %.2f is taken, and %.2f at the last", full.count, full[half], taken[half], full.last!))
    // The unpacked copies fill it early on. How full it is follows the pictures.
    XCTAssertLessThan(full[half], 0.7)
    XCTAssertGreaterThan(full[half], 0.3)
    XCTAssertLessThanOrEqual(full.max()!, 1)
    // That the last ones are packed changes little of it.
    let packed = memory.packedBytes
    XCTAssertEqual(Double(packed) / Double(memory.limit), full.last!, accuracy: 0.05)
    // It is full when there is no room for the next picture beside the one that is shown.
    try track.go(to: full.count, input: input)
    XCTAssertGreaterThan(packed + 2 * track.shown!.volume.bytes, memory.limit * 97 / 100)
    memory.clear()
    XCTAssertEqual(memory.packedBytes, 0)
  }

  func testAFullMemorySaysSoBeforeWhatWasJustMadeHasToGo() throws {
    let input = input(), memory = EffectMemory(limit: 60_000_000), track = try EffectTrack(box, on: device, memory: memory)
    // What was there before may go. These are more than there is room for, however quickly they are packed.
    for tick in 1...450 { try track.go(to: tick, input: input) }
    memory.wait()
    XCTAssertFalse(track.isKept(1))
    XCTAssertTrue(track.isKept(450))
    track.change()
    let windy = self.input(windier: 0)
    try track.go(to: 20, input: windy)
    let begun = memory.now
    XCTAssertFalse(memory.isFull(since: begun))
    var tick = 20
    while tick < 2000 {
      if memory.isFull(since: begun) {
        memory.wait()
        if memory.isFull(since: begun) { break }
      }
      tick += 1
      XCTAssertTrue(try track.prepare(tick, input: windy))
    }
    note("\(tick - 20) pictures in \(memory.bytes / 1_000_000) MB of 60")
    XCTAssertTrue((40..<2000).contains(tick - 20))
    XCTAssertEqual((20...tick).first { !track.isKept($0) }, nil, "none of them had to go")
    XCTAssertGreaterThan(memory.bytes, memory.limit * 2 / 3)
    XCTAssertTrue(memory.isFull(since: 0))
    // Nor has any while they are shown one after another, which unpacks them.
    let steps = track.steps
    for t in 20...tick {
      try track.go(to: t, input: windy)
      XCTAssertLessThanOrEqual(memory.bytes, memory.limit)
    }
    XCTAssertEqual(track.steps, steps)
    memory.clear()
    XCTAssertFalse(memory.isFull(since: 0))
  }

  func testWhatIsOnDiskIsNotWorkedOutAgain() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("effect-track-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try EffectStore(folder, spare: 0), first = try EffectTrack(box, fading: 0.2, on: device, memory: EffectMemory(limit: 100_000_000, packs: false), store: store)
    var pictures = [Int: [Data]]()
    for tick in stride(from: 4, through: 120, by: 4) {
      try first.go(to: tick, input: input(windier: 61))
      if tick % 60 == 0 { pictures[tick] = try bits(first.shown?.volume) }
    }
    try first.finish()
    XCTAssertEqual(store.count, 30)
    XCTAssertEqual(first.kept(to: 120).disk, 30)
    let state = try first.state(), heat = first.burnt(from: 1)
    XCTAssertEqual(heat.count, 120)

    // Another run of the app, say.
    let again = try EffectStore(folder, spare: 0), second = try EffectTrack(box, fading: 0.2, on: device, memory: EffectMemory(limit: 100_000_000), store: again)
    for tick in [120, 60] {
      XCTAssertTrue(try second.go(to: tick, input: input(windier: 61)))
      XCTAssertEqual(try bits(second.shown?.volume), pictures[tick])
      if tick == 120 { XCTAssertEqual([try second.state().burning, try second.state().smoke], [state.burning, state.smoke]) }
    }
    XCTAssertEqual(second.steps, 0)
    XCTAssertEqual(second.burnt(from: 1), heat)
    // Another wind from tick 31 on leaves the pictures before that.
    second.change()
    XCTAssertTrue(try second.go(to: 28, input: input(windier: 31)))
    XCTAssertEqual(second.steps, 0)
    XCTAssertTrue(try second.go(to: 32, input: input(windier: 31)))
    XCTAssertEqual(second.steps, 32)
    try second.finish()
    XCTAssertEqual(again.count, 31)
  }

  /// The sound of a fire that comes from the disk crackles as it did.
  func testPopsComeBackFromTheDisk() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("effect-track-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try EffectStore(folder, spare: 0), body = AirBurning(id: UUID(), skin: try BurningTests.pile(cell: 0.012), pace: 60, warmed: 80)
    let input: EffectTrack.Input = { _ in AirInput(fuel: .wood, burning: [body]) }
    let first = try EffectTrack(box, on: device, memory: EffectMemory(), store: store)
    try first.go(to: 240, input: input)
    try first.finish()
    let pops = first.crackled(from: 1)
    XCTAssertEqual(pops.count, 240)
    XCTAssertGreaterThan(pops.filter { $0 > 0 }.count, 5)
    let second = try EffectTrack(box, on: device, memory: EffectMemory(), store: store)
    try second.go(to: 240, input: input)
    XCTAssertEqual(second.steps, 0)
    XCTAssertEqual(second.crackled(from: 1), pops)
  }

  /// What the GPU had not done when macOS stopped it is lost. That may cost time, but nobody may see or hear it, now or when it comes from the disk.
  func testWhatTheGPUWasStoppedAtIsMadeAgain() throws {
    let input = input(), ticks = Array(stride(from: 2, through: 200, by: 2))
    func pictures(_ track: EffectTrack) throws -> [SHA256.Digest] {
      try ticks.map { tick in
        XCTAssertTrue(try track.go(to: tick, input: input))
        XCTAssertEqual(track.shown?.tick, tick)
        return SHA256.hash(data: try bits(track.shown?.volume).reduce(into: Data()) { $0.append($1) })
      }
    }
    func run(_ stops: [Int], ahead: Bool = false) throws -> (pictures: [SHA256.Digest], heat: [Float], steps: Int) {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("effect-track-\(UUID().uuidString)", isDirectory: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let store = try EffectStore(folder, spare: 0)
      // Once with so little memory that pictures are packed on the way.
      let track = try EffectTrack(box, fading: 0.2, on: device, memory: EffectMemory(limit: ahead ? 2_000_000_000 : 100_000_000), store: store)
      GPUWork.stops.withLock { $0 = stops }
      defer { GPUWork.stops.withLock { $0 = [] } }
      for tick in ticks { XCTAssertTrue(try ahead ? track.prepare(tick, input: input) : track.go(to: tick, input: input)) }
      try track.finish()
      XCTAssertEqual(GPUWork.stops.withLock { $0 }, [], "not all of them came")
      let kept = track.kept(to: 200), steps = track.steps, seen = try pictures(track), heat = track.burnt(from: 1)
      XCTAssertEqual(kept.disk, 100, "the lost ones were made again on the way, \(stops)")
      if ahead {
        XCTAssertEqual(kept.memory, 100, "\(stops)")
        XCTAssertEqual(track.steps, steps)
      }
      let again = try EffectTrack(box, fading: 0.2, on: device, memory: EffectMemory(), store: EffectStore(folder, spare: 0))
      XCTAssertEqual(try pictures(again), seen, "from the disk, \(stops)")
      XCTAssertEqual(again.steps, 0)
      XCTAssertEqual(again.burnt(from: 1), heat)
      return (seen, heat, steps)
    }
    let calm = try run([])
    XCTAssertEqual(calm.steps, 200)
    // Two steps and a picture for every second tick, and after tick 120 an air: what is lost is that air, the picture after it, a step, and now this and now that.
    for (stops, ahead) in [([179], false), ([180], false), ([178], true), ([40, 90, 3, 200], false), ([40, 90, 3, 200], true)] {
      let stopped = try run(stops, ahead: ahead)
      XCTAssertGreaterThan(stopped.steps, 200)
      XCTAssertEqual(stopped.pictures, calm.pictures, "\(stops)")
      XCTAssertEqual(stopped.heat, calm.heat, "\(stops)")
      note("stopped after \(stops) pieces of work\(ahead ? " ahead of what is shown" : ""), it took \(stopped.steps) steps instead of 200")
    }
  }
  func testWhatWasLostAtTheEndIsTold() throws {
    let input = input(), track = try EffectTrack(box, on: device, memory: EffectMemory()), calm = try EffectTrack(box, on: device, memory: EffectMemory())
    for tick in [10, 20, 30] { XCTAssertTrue(try calm.go(to: tick, input: input)) }
    // Ten steps and a picture, three times: the last picture is lost. Of a step before it a quick GPU would tell while it is still made, and then it is made again at once.
    GPUWork.stops.withLock { $0 = [32] }
    defer { GPUWork.stops.withLock { $0 = [] } }
    for tick in [10, 20, 30] { XCTAssertTrue(try track.prepare(tick, input: input)) }
    XCTAssertEqual(track.lost, [], "nobody knows yet")
    try track.finish()
    XCTAssertEqual([track.lost, [10, 20, 30].filter(track.isKept)], [[30], [10, 20]])
    XCTAssertFalse(track.isAtWork)
    XCTAssertTrue(try track.prepare(30, input: input))
    try track.finish()
    XCTAssertEqual(track.lost, [])
    XCTAssertFalse(track.isAtWork)
    XCTAssertTrue(try track.go(to: 30, input: input))
    XCTAssertEqual(track.shown?.volume.isWhole, true)
    XCTAssertEqual(try bits(track.shown?.volume), try bits(calm.shown?.volume))
  }
  func testStoppedAtTheSameTickAgainAndAgainItSaysSo() throws {
    let input = input(), memory = EffectMemory(), track = try EffectTrack(box, on: device, memory: memory), calm = try EffectTrack(box, on: device, memory: EffectMemory())
    GPUWork.stops.withLock { $0 = [7, 7, 7] }
    defer { GPUWork.stops.withLock { $0 = [] } }
    XCTAssertThrowsError(try track.go(to: 40, input: input)) {
      XCTAssertEqual($0.localizedDescription, "macOS stopped the GPU: its work took too long. That was 3 times at the same moment of an effect. "
        + "Larger cells are less work for it. If they do not help, restart the Mac.")
    }
    XCTAssertEqual([memory.count, memory.bytes], [0, 0])
    // Asked again it tries again.
    for t in [track, calm] { XCTAssertTrue(try t.go(to: 40, input: input)) }
    XCTAssertEqual(try bits(track.shown?.volume), try bits(calm.shown?.volume))
    XCTAssertEqual(try track.state().burning, try calm.state().burning)
  }

  /// Keeping and going back must not make a picture late.
  func testKeepingAndGoingBackAreQuick() throws {
    let big = try AirBox(size: [2.5, 4, 2.5], cell: 0.02), air = try AirSolver(big, on: device)
    let burner = AirSource(shape: .cylinder(radius: 0.15, half: 0.02), position: [0, 0.15, 0], uneven: 0.5, fuel: 2)
    func step() throws { try air.step(weather: AirWeather(turbulence: 1), sources: [burner], obstacles: [burner.plate(cell: big.cell)], fuel: .wood) }
    for _ in 0..<240 { try step() }
    try air.wait()
    func milliseconds(_ body: () throws -> Void) rethrows -> Double {
      let begun = DispatchTime.now().uptimeNanoseconds
      try body()
      return Double(DispatchTime.now().uptimeNanoseconds - begun) / 1e6
    }
    var moments = [AirSolver.Moment](), save = 0.0, whole = 0.0
    for _ in 0..<4 {
      save += try milliseconds { moments.append(try air.save()) } / 4
      whole += try milliseconds { try air.wait() } / 4
      try step()
      try air.wait()
    }
    let back = try milliseconds { try air.restore(moments[0]) }, done = try milliseconds { try air.wait() }
    let one = try milliseconds { for _ in 0..<20 { try step() }; try air.wait() } / 20
    note("a moment of \(moments[0].bytes / 1_000_000) MB is kept in \(save) ms and \(whole) ms of the GPU; going back takes \(back) ms and \(done) ms; a step \(one) ms")
    let volume = try air.volume(moves: true)
    note("its picture takes \(Double(volume.bytes) / 1e6) MB: \(volume.count) bricks of smoke and \(volume.fires) of fire")
    XCTAssertLessThan(save, 100)
  }
}
