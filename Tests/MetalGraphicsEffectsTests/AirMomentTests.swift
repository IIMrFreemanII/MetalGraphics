#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects
import MetalGraphicsSimulation

/// Air that was kept goes on as if nothing had happened, bit for bit; and pictures that are shown a moment later.
final class AirMomentTests: XCTestCase {
  private var device: (any MTLDevice)!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }
  private func note(_ line: String) { print("MEASURED \(name): \(line)") }

  /// A fire in the wind with a ball that flies through it: everything that a step can depend on.
  private func step(_ air: AirSolver, _ tick: Int, fuel: Fuel?) throws {
    let t = Float(tick) / 120, x = 1.2 - 1.5 * t
    let burner = AirSource(shape: .cylinder(radius: 0.2, half: 0.02), position: [0, 0.15, 0], smoke: 0.3, heat: fuel == nil ? 5 : 0, uneven: 0.5, fuel: fuel == nil ? 0 : 2)
    let ball = AirObstacle(shape: .sphere(radius: 0.2), position: [x, 0.8, 0], velocity: [-1.5, 0, 0])
    try air.step(weather: AirWeather(wind: [0.5, 0, 0.1], gusts: 0.5, turbulence: 1, swirl: 2), sources: [burner],
                 obstacles: [burner.plate(cell: air.box.cell), ball], fuel: fuel)
  }
  private func same(_ a: AirSolver.Cells, _ b: AirSolver.Cells, _ what: String, line: UInt = #line) {
    XCTAssertEqual(a.speed, b.speed, "speed, \(what)", line: line)
    XCTAssertEqual(a.warmth, b.warmth, "warmth, \(what)", line: line)
    XCTAssertEqual(a.smoke, b.smoke, "smoke, \(what)", line: line)
    XCTAssertEqual(a.fuel, b.fuel, "fuel, \(what)", line: line)
    XCTAssertEqual(a.burning, b.burning, "burning, \(what)", line: line)
  }

  private func check(_ fuel: Fuel?, sparse: Bool) throws {
    try XCTSkipUnless(!sparse || CellStore.hasTiles(device), "This GPU has no textures in tiles.")
    let box = try AirBox(size: [4, 3, 3], cell: 1.0 / 32)
    let air = try AirSolver(box, on: device, sparse: sparse)
    let start = try air.save()
    var kept = [Int: AirSolver.Moment](), cells = [Int: AirSolver.Cells](), states = [AirSolver.State]()
    for tick in 1...200 {
      try step(air, tick, fuel: fuel)
      if [2, 90, 91, 150].contains(tick) { kept[tick] = try air.save() }
      if [2, 90, 96, 200].contains(tick) { cells[tick] = try air.read() }
    }
    try air.wait()
    states = air.takeStates()
    XCTAssertEqual(states.count, 200)
    let blocks = [90, 91].map { kept[$0]!.bytes }, used = try air.state().used / 32768
    note("\(fuel == nil ? "smoke" : "fire")\(sparse ? ", sparse" : ""): \(used) blocks used, a moment takes \(blocks[0] >> 20) MB after an even step, \(blocks[1] >> 20) after an odd one")

    // Back in the same solver, to and fro, with blocks that came and went meanwhile.
    for (from, to) in [(90, 96), (150, 200), (2, 2), (91, 200)] {
      try air.restore(XCTUnwrap(kept[from]))
      XCTAssertEqual(try air.state().smoke, states[from - 1].smoke)
      XCTAssertTrue(air.takeStates().isEmpty, "its last step was told already")
      if from == to { same(try air.read(), try XCTUnwrap(cells[to]), "as it was at \(to)"); continue }
      for tick in from + 1...to { try step(air, tick, fuel: fuel) }
      same(try air.read(), try XCTUnwrap(cells[to]), "from \(from) to \(to)")
      try air.wait()
      XCTAssertEqual(air.takeStates(), Array(states[from..<to]))
    }
    // From the very start.
    try air.restore(start)
    XCTAssertEqual(air.steps, 0)
    for tick in 1...96 { try step(air, tick, fuel: fuel) }
    same(try air.read(), try XCTUnwrap(cells[96]), "from the start")
    // In a new one, and of a fork: other steps in between leave no trace.
    let other = try AirSolver(box, on: device, sparse: sparse)
    for tick in 1...30 { try step(other, 300 - 5 * tick, fuel: fuel) }
    try other.restore(XCTUnwrap(kept[150]))
    for tick in 151...200 { try step(other, tick, fuel: fuel) }
    same(try other.read(), try XCTUnwrap(cells[200]), "in another solver")
    // In one that has done nothing yet.
    let new = try AirSolver(box, on: device, sparse: sparse)
    try new.restore(XCTUnwrap(kept[90]))
    for tick in 91...96 { try step(new, tick, fuel: fuel) }
    same(try new.read(), try XCTUnwrap(cells[96]), "in a new solver")
  }
  func testSmokeGoesOnFromWhereItWasKept() throws { try check(nil, sparse: false) }
  func testSmokeInALargeBoxGoesOnFromWhereItWasKept() throws { try check(nil, sparse: true) }
  func testFireGoesOnFromWhereItWasKept() throws { try check(.propane, sparse: false) }
  func testFireInALargeBoxGoesOnFromWhereItWasKept() throws { try check(.propane, sparse: true) }

  /// A picture that is taken as soon as the air is back shows that air: it waits until all of it is there.
  func testAPictureRightAfterGoingBackIsTheSame() throws {
    let air = try AirSolver(AirBox(size: [4, 3, 3], cell: 1.0 / 32), on: device, sparse: CellStore.hasTiles(device))
    func picture() throws -> [[UInt16]] {
      let volume = try air.volume(moves: true)
      if let ready = volume.ready { XCTAssertTrue(ready.event.wait(untilSignaledValue: ready.value, timeoutMS: 10_000)) }
      // What each block has, wherever its brick lies.
      let pages = texels(volume.pages, SIMD2<UInt16>()), smoke = texels(volume.bricks, UInt16()), fire = texels(try XCTUnwrap(volume.fire), SIMD4<UInt16>())
      func brick(_ page: UInt16, _ texture: any MTLTexture, _ value: (Int) -> UInt16) -> [UInt16] {
        guard page > 0 else { return [] }
        let to = AirVolume.Memory.place(Int(page) - 1)
        return (0..<34 * 34 * 34).map { i in value(to.x + i % 34 + texture.width * (to.y + i / 34 % 34 + texture.height * (to.z + i / (34 * 34)))) }
      }
      return try pages.flatMap { [brick($0.x, volume.bricks) { smoke[$0] }, brick($0.y, try XCTUnwrap(volume.fire)) { fire[$0].x }] }
    }
    for tick in 1...90 { try step(air, tick, fuel: .propane) }
    let kept = try air.save(), was = try picture()
    XCTAssertGreaterThan(was.filter { !$0.isEmpty }.count, 20)
    for round in 0..<6 {
      for tick in 91...100 { try step(air, tick, fuel: .propane) }
      try air.restore(kept)
      let now = try picture()
      let other = zip(was, now).filter { $0 != $1 }.count
      XCTAssertEqual(other, 0, "bricks that are not the same, round \(round)")
    }
  }

  func testAirOfAnotherBoxIsRefused() throws {
    let kept = try AirSolver(AirBox(size: [1, 1, 1], cell: 1.0 / 32), on: device).save()
    XCTAssertThrowsError(try AirSolver(AirBox(size: [2, 1, 1], cell: 1.0 / 32), on: device).restore(kept)) {
      XCTAssertEqual($0.localizedDescription, "That air is of another box.")
    }
  }

  // MARK: a moment later

  private func texels<T>(_ texture: any MTLTexture, _ nothing: T) -> [T] {
    var values = [T](repeating: nothing, count: texture.width * texture.height * texture.depth)
    let row = texture.width * MemoryLayout<T>.stride
    values.withUnsafeMutableBytes {
      texture.getBytes($0.baseAddress!, bytesPerRow: row, bytesPerImage: row * texture.height, from: MTLRegionMake3D(0, 0, 0, texture.width, texture.height, texture.depth), mipmapLevel: 0, slice: 0)
    }
    return values
  }
  /// Grams, and where their middle is, by the bricks without the cell more around them.
  private func middle(_ volume: AirVolume, fire: Bool = false) throws -> (sum: Float, at: SIMD3<Float>) {
    if let ready = volume.ready { XCTAssertTrue(ready.event.wait(untilSignaledValue: ready.value, timeoutMS: 10_000)) }
    let texture = fire ? try XCTUnwrap(volume.fire) : volume.bricks, blocks = volume.cells / 32, both = volume.fire != nil
    let values: [Float] = fire ? texels(texture, SIMD4<Float16>()).map { Float($0.z) } : texels(texture, Float16()).map { Float($0) }
    let pages: [Int] = both ? texels(volume.pages, SIMD2<UInt16>()).map { Int(fire ? $0.y : $0.x) } : texels(volume.pages, UInt16()).map { Int($0) }
    var sum: Float = 0, at = SIMD3<Float>.zero
    for (i, page) in pages.enumerated() where page > 0 {
      let to = AirVolume.Memory.place(page - 1), block = SIMD3(i % blocks.x, i / blocks.x % blocks.y, i / (blocks.x * blocks.y))
      for z in 0..<32 { for y in 0..<32 { for x in 0..<32 {
        let v = values[to.x + x + 1 + texture.width * (to.y + y + 1 + texture.height * (to.z + z + 1))]
        sum += v
        at += v * (SIMD3<Float>(block &* 32 &+ SIMD3(x, y, z)) + 0.5)
      } } }
    }
    return (sum, volume.origin + volume.cell * at / sum)
  }

  func testAPictureGoesOnAlongItsSpeed() throws {
    let box = try AirBox(size: [2, 1, 1], cell: 1.0 / 64), mover = try AirMover(on: device), start = SIMD3<Float>(-0.45, 0.5, 0)
    func puff(_ p: SIMD3<Float>) -> Float { max(0, 1 - simd_distance(p, start) / 0.2) }
    let volume = try AirVolume(box, on: device, density: puff, fire: { [1500, puff($0), 2 * puff($0)] }, speed: { _ in [4, 0, -2] })
    let was = try middle(volume), burnt = try middle(volume, fire: true)
    for seconds: Float in [0, 0.01, 0.05, -0.02] {
      let moved = try mover.moved(volume, by: seconds)
      XCTAssertEqual([moved.count, moved.fires], [volume.count, volume.fires])
      XCTAssertNil(moved.speeds)
      // Its bricks stay, so smoke that has left all of them is gone.
      for (now, before) in [(try middle(moved), was), (try middle(moved, fire: true), burnt)] {
        XCTAssertEqual(now.sum, before.sum, accuracy: 0.03 * before.sum, "\(seconds) s")
        XCTAssertLessThan(simd_distance(now.at, before.at + seconds * SIMD3(4, 0, -2)), 0.003, "\(seconds) s")
      }
    }
    let same = try mover.moved(volume, by: 0)
    XCTAssertTrue(same.ready!.event.wait(untilSignaledValue: same.ready!.value, timeoutMS: 10_000))
    XCTAssertEqual(texels(same.most, SIMD2<Float16>()), texels(volume.most, SIMD2<Float16>()))
    XCTAssertThrowsError(try mover.moved(same, by: 0.01))
  }

  /// A picture that was lost when macOS stopped the GPU says so. Those before it are whole, and so are those that are made later.
  func testAPictureThatTheGPUWasStoppedAtSaysSo() throws {
    let box = try AirBox(size: [2, 1, 1], cell: 1.0 / 64), mover = try AirMover(on: device), air = try AirSolver(box, on: device)
    let volume = try AirVolume(box, on: device, density: { max(0, 1 - simd_distance($0, [-0.45, 0.5, 0]) / 0.2) }, speed: { _ in [4, 0, -2] })
    defer { GPUWork.stops.withLock { $0 = [] } }
    func stop(after pieces: Int) { GPUWork.stops.withLock { $0 = [pieces] } }
    XCTAssertNoThrow(try volume.finish())
    stop(after: 1)
    let first = try mover.moved(volume, by: 0.01), lost = try mover.moved(volume, by: 0.01)
    XCTAssertThrowsError(try lost.finish()) { XCTAssertEqual($0.localizedDescription, "macOS stopped the GPU: its work took too long.") }
    let next = try mover.moved(volume, by: 0.01)
    for picture in [first, next] { XCTAssertNoThrow(try picture.finish()) }
    XCTAssertEqual([volume, first, lost, next].map(\.isWhole), [true, true, false, true])
    XCTAssertEqual(try cells(next), try cells(first))
    XCTAssertGreaterThan(try middle(next).sum, 1)

    try step(air, 1, fuel: nil)
    let whole = try air.volume()
    stop(after: 1)
    try step(air, 2, fuel: nil)
    XCTAssertThrowsError(try air.volume().finish())
    XCTAssertNoThrow(try whole.finish())
    XCTAssertEqual(air.stopReason, "macOS stopped the GPU: its work took too long.")
    XCTAssertThrowsError(try step(air, 3, fuel: nil))
    XCTAssertFalse(air.isBusy, "nobody waits for what does not come")
  }

  /// A flame is a cell or two thick with cold air beside it, and its light goes with a high power of how hot it is. It shines as much between cells as in one.
  func testAThinFlameShinesAsMuchWhereverItGoes() throws {
    let box = try AirBox(size: [1, 1, 1], cell: 1.0 / 32), mover = try AirMover(on: device)
    // A sheet one cell thick, hotter to one side.
    func burns(_ p: SIMD3<Float>) -> Bool { p.x > -0.2 && p.x < -0.2 + 1.0 / 32 && simd_length(SIMD2(p.y - 0.5, p.z)) < 0.3 }
    let volume = try AirVolume(box, on: device, density: { _ in 0 }, fire: { burns($0) ? [1700 + 300 * $0.z, 200, 60] : [293, 0, 0] }, speed: { _ in [1, 0.3, 0] })
    func light(_ volume: AirVolume) throws -> Float {
      if let ready = volume.ready { XCTAssertTrue(ready.event.wait(untilSignaledValue: ready.value, timeoutMS: 10_000)) }
      let texture = try XCTUnwrap(volume.fire), values = texels(texture, SIMD4<Float16>()), side = AirVolume.brick
      return values.indices.reduce(0) { sum, i in
        let at = SIMD3(i % texture.width, i / texture.width % texture.height, i / (texture.width * texture.height))
        guard at.min() > 0, at.max() < side - 1 else { return sum }
        // Red light, of 600 nm.
        return sum + Float(values[i].y) * exp(-23.98 * Float(values[i].y) / max(Float(values[i].x), 1e-5))
      }
    }
    let was = try light(volume)
    for cells: Float in [0, 0.1, 0.5, 0.9, 1, 2.5] { XCTAssertEqual(try light(mover.moved(volume, by: cells / 32)) / was, 1, accuracy: 0.01, "\(cells) cells") }
  }

  /// Every cell of a picture, by the bricks without the cell more around them.
  private func cells(_ volume: AirVolume) throws -> [Float] {
    if let ready = volume.ready { XCTAssertTrue(ready.event.wait(untilSignaledValue: ready.value, timeoutMS: 10_000)) }
    let n = volume.cells, blocks = n / 32, values = texels(volume.bricks, Float16()), w = volume.bricks.width, h = volume.bricks.height
    let pages: [Int] = volume.fire != nil ? texels(volume.pages, SIMD2<UInt16>()).map { Int($0.x) } : texels(volume.pages, UInt16()).map { Int($0) }
    var out = [Float](repeating: 0, count: n.x * n.y * n.z)
    for (i, page) in pages.enumerated() where page > 0 {
      let from = AirVolume.Memory.place(page - 1) &+ 1, to = 32 &* SIMD3(i % blocks.x, i / blocks.x % blocks.y, i / (blocks.x * blocks.y))
      for z in 0..<32 { for y in 0..<32 { for x in 0..<32 {
        out[to.x + x + n.x * (to.y + y + n.y * (to.z + z))] = Float(values[from.x + x + w * (from.y + y + h * (from.z + z))])
      } } }
    }
    return out
  }
  /// What a shutter sees is about what the next steps would have brought.
  func testAPictureFourTicksLaterIsNearlyTheOneThatComes() throws {
    let air = try AirSolver(AirBox(size: [3, 3, 3], cell: 1.0 / 32), on: device), mover = try AirMover(on: device)
    let source = AirSource(shape: .sphere(radius: 0.25), position: [-0.6, 0.5, 0], smoke: 1, heat: 20), weather = AirWeather(wind: [1.5, 0, 0], turbulence: 1)
    for _ in 1...100 { try air.step(weather: weather, sources: [source]) }
    let now = try air.volume(moves: true)
    for _ in 1...4 { try air.step(weather: weather) }
    // Reading between cells smooths what is as small as they are, so that is left out.
    func groups(_ volume: AirVolume) throws -> [Float] {
      let all = try cells(volume), n = volume.cells, m = n / 4
      var out = [Float](repeating: 0, count: m.x * m.y * m.z)
      for i in all.indices { out[i % n.x / 4 + m.x * (i / n.x % n.y / 4 + m.y * (i / (n.x * n.y) / 4))] += all[i] }
      return out
    }
    let next = try groups(air.volume()), moved = try groups(mover.moved(now, by: 4 * AirSolver.tick)), was = try groups(now)
    func off(_ a: [Float]) -> Float { zip(a, next).reduce(0) { $0 + abs($1.0 - $1.1) } / next.reduce(0, +) }
    note("off by \(off(was)) where it stands still, \(off(moved)) where it goes on")
    XCTAssertLessThan(off(moved), 0.4 * off(was))
  }
}
