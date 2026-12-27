#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// Pictures of smoke and flames that were kept on disk come back bit for bit.
final class EffectStoreTests: XCTestCase {
  private var device: (any MTLDevice)!
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("effect-store-\(UUID().uuidString)", isDirectory: true)
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }
  override func tearDown() { try? FileManager.default.removeItem(at: folder) }

  private func note(_ line: String) { print("MEASURED \(name): \(line)") }
  private func store(limit: Int = 1 << 30, spare: Int = 0) throws -> EffectStore { try EffectStore(folder, limit: limit, spare: spare) }
  private func file(_ name: String) -> URL { folder.appendingPathComponent(name + ".air") }
  private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }

  // MARK: pictures

  /// Three blocks in a row, of which the first two have smoke, or all of them.
  private func made(fire: Bool = false, moves: Bool = false, everywhere: Bool = false, nothing: Bool = false) throws -> AirVolume {
    let box = try AirBox(size: [3, 1, 1], cell: 1.0 / 32)
    let density = { (p: SIMD3<Float>) -> Float in nothing ? 0 : (everywhere ? 0.5 : 0) + max(0, 1 - simd_length_squared(p - [-0.5, 0.5, 0]) / 0.09) * 3 }
    let flames: (SIMD3<Float>) -> SIMD3<Float> = { [293 + 900 * density($0), density($0), 2 * density($0)] }
    return try AirVolume(box, on: device, density: density, fire: fire ? flames : nil, speed: moves ? { [$0.y, 1, -$0.x] } : nil, steam: fire ? 0.25 : 0)
  }

  private func smoking(fire: Bool, ticks: Int = 90, size: SIMD3<Float> = [3, 2, 2]) throws -> AirVolume {
    let air = try AirSolver(AirBox(size: size, cell: 1.0 / 32), on: device)
    let source = AirSource(shape: .cylinder(radius: 0.25, half: 0.03), position: [-0.3, 0.15, 0], smoke: 0.5, heat: fire ? 0 : 6, uneven: 0.5,
                           fuel: fire ? 3 : 0)
    for _ in 0..<ticks {
      try air.step(weather: AirWeather(wind: [0.5, 0, 0.1], turbulence: 1, swirl: 2), sources: [source], obstacles: [source.plate(cell: air.box.cell)],
                   fuel: fire ? .propane : nil)
    }
    let volume = try air.volume(moves: true)
    try air.wait()
    return volume
  }

  // MARK: reading textures

  private func texels(_ texture: any MTLTexture, _ components: Int, at: SIMD3<Int> = .zero, size: SIMD3<Int>? = nil) -> [UInt16] {
    let size = size ?? [texture.width, texture.height, texture.depth], row = 2 * components * size.x
    var values = [UInt16](repeating: 0, count: components * size.x * size.y * size.z)
    values.withUnsafeMutableBytes {
      texture.getBytes($0.baseAddress!, bytesPerRow: row, bytesPerImage: row * size.y, from: MTLRegionMake3D(at.x, at.y, at.z, size.x, size.y, size.z),
                       mipmapLevel: 0, slice: 0)
    }
    return values
  }

  /// Puts what `value` gives into every component.
  private func fill(_ texture: any MTLTexture, _ components: Int, at: SIMD3<Int> = .zero, size: SIMD3<Int>? = nil, _ value: () -> UInt16) {
    let size = size ?? [texture.width, texture.height, texture.depth], row = 2 * components * size.x
    let values = (0..<components * size.x * size.y * size.z).map { _ in value() }
    values.withUnsafeBytes {
      texture.replace(region: MTLRegionMake3D(at.x, at.y, at.z, size.x, size.y, size.z), mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!,
                      bytesPerRow: row, bytesPerImage: row * size.y)
    }
  }

  /// Everything that a picture holds, bit for bit.
  private func same(_ a: AirVolume, _ b: AirVolume, line: UInt = #line) {
    if let ready = a.ready { XCTAssertTrue(ready.event.wait(untilSignaledValue: ready.value, timeoutMS: 10_000), line: line) }
    XCTAssertEqual(a.origin, b.origin, line: line)
    XCTAssertEqual(a.cell, b.cell, line: line)
    XCTAssertEqual(a.cells, b.cells, line: line)
    XCTAssertEqual(a.wind, b.wind, line: line)
    XCTAssertEqual(a.steam, b.steam, line: line)
    XCTAssertEqual([a.count, a.fires], [b.count, b.fires], line: line)
    XCTAssertEqual(a.fire == nil, b.fire == nil, line: line)
    XCTAssertEqual(a.speeds == nil, b.speeds == nil, line: line)
    let components = a.fire == nil ? 1 : 2, pages = texels(a.pages, components)
    XCTAssertEqual(pages, texels(b.pages, components), "pages", line: line)
    XCTAssertEqual(texels(a.most, components), texels(b.most, components), "most", line: line)
    let brick = SIMD3<Int>(repeating: AirVolume.brick)
    for i in 0..<a.count {
      let at = AirVolume.Memory.place(i)
      XCTAssertTrue(texels(a.bricks, 1, at: at, size: brick) == texels(b.bricks, 1, at: at, size: brick), "brick \(i) of smoke", line: line)
    }
    if let fire = a.fire, let other = b.fire {
      for i in 0..<a.fires {
        let at = AirVolume.Memory.place(i)
        XCTAssertTrue(texels(fire, 4, at: at, size: brick) == texels(other, 4, at: at, size: brick), "brick \(i) of fire", line: line)
      }
    }
    if let speeds = a.speeds, let other = b.speeds {
      let blocks = a.cells / 32
      for i in 0..<blocks.x * blocks.y * blocks.z {
        let at = 8 &* SIMD3(i % blocks.x, i / blocks.x % blocks.y, i / (blocks.x * blocks.y)), eight = SIMD3<Int>(repeating: 8)
        let used = pages[components * i..<components * (i + 1)].contains { $0 > 0 }
        let wanted = used ? texels(speeds, 4, at: at, size: eight) : [UInt16](repeating: 0, count: 4 * 512)
        XCTAssertTrue(wanted == texels(other, 4, at: at, size: eight), "speeds of block \(i)", line: line)
      }
    }
  }

  /// Saves, loads with a new store and compares.
  private func keep(_ volume: AirVolume, _ name: String = "a1", line: UInt = #line) throws {
    let info = Data("about \(name)".utf8), first = try store()
    first.save(name, volume, info: info)
    first.wait()
    XCTAssertNil(first.failure, line: line)
    let second = try store()
    XCTAssertTrue(second.contains(name), line: line)
    let (loaded, about) = try XCTUnwrap(second.load(name, on: device), line: line)
    XCTAssertEqual(about, info, line: line)
    XCTAssertNil(loaded.ready, line: line)
    same(volume, loaded, line: line)
  }

  // MARK: there and back

  func testSmokeComesBack() throws {
    let volume = try smoking(fire: false)
    XCTAssertGreaterThan(volume.count, 1)
    try keep(volume, "smoke")
    try keep(made(), "function")
  }
  func testFireComesBack() throws {
    let volume = try smoking(fire: true)
    XCTAssertGreaterThan(volume.fires, 0)
    try keep(volume, "fire")
    try keep(made(fire: true, moves: true), "function")
  }
  func testAPictureWithSpeedsOrWithoutComesBack() throws {
    try keep(made(moves: true), "with")
    try keep(made(fire: true), "without")
    let still = try made()
    XCTAssertNil(still.speeds)
    try keep(still, "still")
  }
  func testAPictureWithoutAnyBrickComesBack() throws {
    let empty = try made(nothing: true), burnt = try made(fire: true, moves: true, nothing: true)
    XCTAssertEqual([empty.count, burnt.count, burnt.fires], [0, 0, 0])
    try keep(empty, "empty")
    try keep(burnt, "burnt")
  }

  func testAnyBitsComeBack() throws {
    var random = SystemRandomNumberGenerator()
    for (name, mask) in [("all", UInt16.max), ("high", 0xFC00), ("odd", 0x8001)] {
      let volume = try made(fire: true, moves: true, everywhere: true), brick = SIMD3<Int>(repeating: AirVolume.brick)
      func value() -> UInt16 { UInt16.random(in: 0...UInt16.max, using: &random) & mask }
      XCTAssertEqual([volume.count, volume.fires], [3, 3])
      for i in 0..<3 {
        fill(volume.bricks, 1, at: AirVolume.Memory.place(i), size: brick, value)
        fill(try XCTUnwrap(volume.fire), 4, at: AirVolume.Memory.place(i), size: brick, value)
      }
      fill(volume.most, 2, value)
      fill(try XCTUnwrap(volume.speeds), 4, value)
      try keep(volume, name)
    }
  }

  func testMemoryOfAnEarlierPictureLeavesNothingBehind() throws {
    let large = try made(fire: true, moves: true, everywhere: true), small = try made(fire: true, moves: true)
    let empty = try made(fire: true, moves: true, nothing: true)
    let store = try store()
    for (name, volume) in [("large", large), ("small", small), ("empty", empty)] { store.save(name, volume, info: Data()) }
    store.wait()
    var seen = [ObjectIdentifier]()
    for (name, volume) in [("large", large), ("small", small), ("large", large), ("empty", empty)] {
      try autoreleasepool {
        let loaded = try XCTUnwrap(store.load(name, on: device)).volume
        seen.append(ObjectIdentifier(loaded.bricks as AnyObject))
        same(volume, loaded)
      }
    }
    XCTAssertEqual(Set(seen).count, 1, "the memory was not used again, so nothing was checked")
  }

  // MARK: names

  func testInfoNeedsNoPicture() throws {
    let store = try store(), info = Data((0..<1000).map { UInt8(truncatingIfNeeded: $0) })
    store.save("a", try made(), info: info)
    XCTAssertEqual(store.info("a"), info)
    store.wait()
    XCTAssertEqual(store.info("a"), info)
    XCTAssertNil(store.info("b"))
    // What is packed is not looked at.
    var bytes = try Data(contentsOf: file("a"))
    for i in bytes.count - 100..<bytes.count { bytes[i] = 0xFF }
    try bytes.write(to: file("a"))
    XCTAssertEqual(store.info("a"), info)
  }

  func testAPictureCountsAsSoonAsItIsSaved() throws {
    let store = try store(), volume = try made()
    XCTAssertFalse(store.contains("a"))
    for name in ["a", "b", "c", "d", "e", "f", "g"] {
      store.save(name, volume, info: Data(name.utf8))
      XCTAssertTrue(store.contains(name))
      XCTAssertEqual(try XCTUnwrap(store.load(name, on: device)).info, Data(name.utf8))
    }
    store.wait()
    XCTAssertEqual(store.count, 7)
  }

  func testANameThatIsThereIsNotWrittenAgain() throws {
    let store = try store()
    store.save("a", try made(), info: Data([1]))
    store.save("a", try made(fire: true), info: Data([2]))
    store.wait()
    let bytes = store.bytes, written = try Data(contentsOf: file("a"))
    store.save("a", try made(fire: true), info: Data([3]))
    store.wait()
    XCTAssertEqual(try Data(contentsOf: file("a")), written)
    XCTAssertEqual([store.bytes, store.count], [bytes, 1])
    XCTAssertEqual(bytes, written.count)
    XCTAssertEqual(store.info("a"), Data([1]))
  }

  // MARK: room

  /// What one of the pictures of these tests takes.
  private func size(_ volume: AirVolume) throws -> Int {
    let store = try store()
    store.save("size", volume, info: Data())
    store.wait()
    defer { try? store.clear() }
    return store.bytes
  }

  func testTheOldestGoFirstAlsoAfterARestart() throws {
    let volume = try made(), size = try size(volume), limit = 3 * size + size / 2
    let first = try store(limit: limit)
    for name in ["a", "b", "c"] { first.save(name, volume, info: Data()) }
    first.wait()
    XCTAssertNotNil(try first.load("a", on: device))
    first.save("d", volume, info: Data())
    first.wait()
    XCTAssertEqual(["a", "b", "c", "d"].map(first.contains), [true, false, true, true])
    XCTAssertEqual(["a", "b", "c", "d"].map(exists), [true, false, true, true])
    XCTAssertEqual([first.count, first.bytes], [3, 3 * size])
    XCTAssertNotNil(first.info("c"))
    // From the dates: a, d, c.
    let second = try store(limit: limit)
    XCTAssertEqual([second.count, second.bytes], [3, 3 * size])
    second.save("e", volume, info: Data())
    second.wait()
    XCTAssertEqual(["a", "c", "d", "e"].map(second.contains), [false, true, true, true])
    second.save("f", volume, info: Data())
    second.wait()
    XCTAssertEqual(["c", "d", "e", "f"].map(second.contains), [true, false, true, true])
  }

  func testOneLargerThanTheLimitIsNotKept() throws {
    let volume = try made(), size = try size(volume), store = try store(limit: size)
    store.save("small", volume, info: Data())
    store.wait()
    store.save("large", try made(fire: true, everywhere: true), info: Data())
    store.wait()
    XCTAssertEqual(["small", "large"].map(store.contains), [true, false])
    XCTAssertFalse(exists("large"))
    XCTAssertFalse(store.isFull)
    XCTAssertNil(store.failure)
  }

  func testADiskThatIsTooFullKeepsNothing() throws {
    let volume = try made(), size = try size(volume), store = try store(spare: 1000)
    store.free = { size + 999 }
    store.save("a", volume, info: Data())
    store.wait()
    XCTAssertTrue(store.isFull)
    XCTAssertNil(store.failure)
    XCTAssertFalse(store.contains("a"))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    store.free = { size + 1000 }
    store.save("a", volume, info: Data())
    store.wait()
    XCTAssertFalse(store.isFull)
    XCTAssertTrue(store.contains("a"))
    // The disk itself has this much.
    let asked = try self.store(spare: 1)
    asked.save("b", volume, info: Data())
    asked.wait()
    XCTAssertTrue(asked.contains("b"))
  }

  func testAFailureIsTold() throws {
    let store = try store()
    try FileManager.default.removeItem(at: folder)
    store.save("a", try made(), info: Data())
    store.wait()
    XCTAssertNotNil(store.failure)
    XCTAssertFalse(store.isFull)
    XCTAssertFalse(store.contains("a"))
  }

  // MARK: what goes wrong

  func testDamagedFilesGiveNothingAndAreDeleted() throws {
    let store = try store()
    store.save("a", try made(fire: true, moves: true), info: Data([1, 2, 3]))
    store.wait()
    let good = try Data(contentsOf: file("a"))
    func with(_ word: Int, _ value: UInt32) -> Data {
      var bytes = good
      withUnsafeBytes(of: value) { bytes.replaceSubrange(word..<word + 4, with: $0) }
      return bytes
    }
    // The table of lengths comes after 76 bytes of numbers and 3 of info.
    let damaged: [(String, Data)] = [0, 3, 75, 78, 83, good.count / 2, good.count - 1].map { ("cut at \($0)", good.prefix($0)) } + [
      ("longer", good + [0]), ("magic", with(0, 0)), ("version", with(4, 1)), ("flags", with(8, 17)), ("info", with(12, .max)), ("parts", with(16, .max)),
      ("cells", with(20, 33)), ("too many cells", with(24, 2048)), ("count", with(32, 4000)), ("fires", with(36, .max)), ("fewer bricks", with(32, 1)), ("points", with(40, 7)), ("too many points", with(40, .max)),
      ("length", with(79, .max)), ("another length", with(83, 1)),
    ]
    for (what, bytes) in damaged {
      try bytes.write(to: file("a"))
      XCTAssertNil(try store.load("a", on: device), what)
      XCTAssertFalse(exists("a"), what)
      XCTAssertFalse(store.contains("a"), what)
      XCTAssertEqual([store.count, store.bytes], [0, 0], what)
    }
    try good.prefix(78).write(to: file("a"))
    XCTAssertNil(store.info("a"))
    XCTAssertFalse(exists("a"))
    // Damage anywhere may go unseen, but does no harm.
    var random = SystemRandomNumberGenerator()
    for _ in 0..<300 {
      var bytes = good
      let at = Int.random(in: 0..<(Bool.random() ? 300 : good.count), using: &random)
      bytes[at] ^= UInt8.random(in: 1...255, using: &random)
      try bytes.write(to: file("a"))
      _ = try? store.load("a", on: device)
    }
  }

  func testAnotherStoreOnTheSameFolder() throws {
    let first = try store(), second = try store(), volume = try made()
    second.save("a", volume, info: Data())
    second.wait()
    XCTAssertFalse(first.contains("a"), "it does not look at the disk for that")
    XCTAssertNotNil(try first.load("a", on: device))
    XCTAssertTrue(first.contains("a"))
    try second.clear()
    XCTAssertNil(try first.load("a", on: device))
    XCTAssertFalse(first.contains("a"))
    XCTAssertEqual([first.count, first.bytes], [0, 0])
  }

  func testAbandonedFilesGoAndOthersStay() throws {
    _ = try store()
    let old = folder.appendingPathComponent("a.1.part"), fresh = folder.appendingPathComponent("a.2.part"), other = folder.appendingPathComponent("notes.txt")
    for url in [old, fresh, other] { try Data([1]).write(to: url) }
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: old.path)
    let store = try store()
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["a.2.part", "notes.txt"])
    XCTAssertEqual(store.count, 0)
    store.save("a", try made(), info: Data())
    store.save("b", try made(), info: Data())
    try store.clear()
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["a.2.part", "notes.txt"])
    XCTAssertEqual([store.count, store.bytes], [0, 0])
    XCTAssertFalse(store.contains("a"))
  }

  func testEightThreadsAtOnce() throws {
    let store = try store(), volume = try made(fire: true, moves: true), device = try XCTUnwrap(device)
    DispatchQueue.concurrentPerform(iterations: 8) { thread in
      for i in 0..<6 {
        // Every other name is one that the others save too.
        let name = i % 2 == 0 ? "shared-\(i)" : "own-\(thread)-\(i)"
        store.save(name, volume, info: Data(name.utf8))
        XCTAssertTrue(store.contains(name))
        XCTAssertEqual((try? store.load(name, on: device))?.info, Data(name.utf8))
        XCTAssertEqual(store.info(name), Data(name.utf8))
      }
    }
    store.wait()
    XCTAssertNil(store.failure)
    XCTAssertEqual(store.count, 3 + 8 * 3)
    same(volume, try XCTUnwrap(store.load("own-7-5", on: device)).volume)
  }

  // MARK: as numbers

  /// The bricks in use, and all places. Where there are no flames, each place has a 0 for them.
  func testNumbersAreThoseOfTheTextures() throws {
    func list(_ data: Data) -> [UInt16] { data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) } }
    let brick = AirVolume.brick
    for fire in [false, true] {
      let volume = try made(fire: fire, moves: true), numbers = try volume.numbers()
      XCTAssertEqual(volume.count, 2)
      XCTAssertEqual(numbers.bricks.size, [2 * brick, brick, brick])
      XCTAssertEqual(list(numbers.bricks.bytes), texels(volume.bricks, 1, size: [2 * brick, brick, brick]))
      XCTAssertEqual([numbers.pages.size, numbers.most.size], [[3, 1, 1], [12, 4, 4]])
      for (grid, texture) in [(numbers.pages, volume.pages), (numbers.most, volume.most)] {
        XCTAssertEqual(list(grid.bytes), fire ? texels(texture, 2) : texels(texture, 1).flatMap { [$0, 0] })
      }
      XCTAssertEqual(numbers.fire.map { list($0.bytes) }, volume.fire.map { texels($0, 4, size: [volume.fires * brick, brick, brick]) })
    }
    XCTAssertNotEqual(try made().mark, try made().mark)
  }

  // MARK: how fast and how small

  func testHowSmallAndFastABurningBoxIs() throws {
    let air = try AirSolver(AirBox(size: [4, 3, 3], cell: 1.0 / 48), on: device)
    let sources = [SIMD3<Float>(-1.1, 0.15, -0.5), [0, 0.15, 0.3], [0.9, 0.15, -0.2]].map {
      AirSource(shape: .cylinder(radius: 0.35, half: 0.03), position: $0, smoke: 0.8, uneven: 0.5, fuel: 6)
    }
    for _ in 0..<240 {
      try air.step(weather: AirWeather(wind: [0.4, 0, 0.1], gusts: 0.3, turbulence: 1, swirl: 2), sources: sources,
                   obstacles: sources.map { $0.plate(cell: air.box.cell) }, fuel: .propane)
    }
    let volume = try air.volume(moves: true), store = try store(), names = (0..<4).map { "m\($0)" }
    try air.wait()
    // All channels of the bricks that are used: one of smoke and four of flames.
    let raw = Double(2 * 34 * 34 * 34 * (volume.count + 4 * volume.fires))
    var start = Date()
    for name in names { store.save(name, volume, info: Data()) }
    store.wait()
    let packing = -start.timeIntervalSinceNow
    start = Date()
    for name in names { try autoreleasepool { XCTAssertNotNil(try store.load(name, on: device)) } }
    let unpacking = -start.timeIntervalSinceNow, packed = Double(store.bytes) / 4
    note(String(format: "\(volume.count) bricks of smoke and \(volume.fires) of fire, %.1f MB raw, %.2f MB packed, %.0f MB/s packing, %.0f MB/s unpacking",
                raw / 1e6, packed / 1e6, 4 * raw / 1e6 / packing, 4 * raw / 1e6 / unpacking))
    XCTAssertLessThan(packed, raw / 3)
    // A busy machine is far from what it can do.
    XCTAssertGreaterThan(4 * raw / packing, 20e6)
    XCTAssertGreaterThan(4 * raw / unpacking, 20e6)
  }
}
