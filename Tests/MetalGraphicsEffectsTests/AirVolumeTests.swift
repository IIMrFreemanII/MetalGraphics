#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// The smoke as a renderer gets it: bricks, pages and the densest of each few cells.
final class AirVolumeTests: XCTestCase {
  private var device: (any MTLDevice)!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }

  // MARK: Helpers

  private func note(_ line: String) { print("MEASURED \(name): \(line)") }

  private struct Texels<Value: Numeric> {
    var values: [Value]
    let width: Int, height: Int
    subscript(_ x: Int, _ y: Int, _ z: Int) -> Value { values[x + width * (y + height * z)] }
  }

  private func texels<Value: Numeric>(_ texture: any MTLTexture, _ type: Value.Type) -> Texels<Value> {
    let width = texture.width, height = texture.height, depth = texture.depth, row = width * MemoryLayout<Value>.stride
    var values = [Value](repeating: 0, count: width * height * depth)
    values.withUnsafeMutableBytes { bytes in
      texture.getBytes(bytes.baseAddress!, bytesPerRow: row, bytesPerImage: row * height,
                       from: MTLRegionMake3D(0, 0, 0, width, height, depth), mipmapLevel: 0, slice: 0)
    }
    return Texels(values: values, width: width, height: height)
  }

  private func waitFor(_ volume: AirVolume) {
    guard let ready = volume.ready else { return }
    XCTAssertTrue(ready.event.wait(untilSignaledValue: ready.value, timeoutMS: 10000), "the volume never became ready")
  }

  private struct Volume {
    let cells: SIMD3<Int>
    let pages: Texels<UInt16>
    let bricks: Texels<Float16>
    let most: Texels<Float16>
    var blocks: SIMD3<Int> { cells / 32 }

    /// The number of the block's brick from 1, or 0.
    func page(_ block: SIMD3<Int>) -> Int { Int(pages[block.x, block.y, block.z]) }

    /// The texel of a cell of the block, from -1 to 32 along each axis; the block must have a brick.
    func texel(_ block: SIMD3<Int>, _ cell: SIMD3<Int>) -> Float {
      let n = page(block) - 1
      let at = SIMD3(n % 8, n / 8 % 8, n / 64) &* 34 &+ cell &+ 1
      return Float(bricks[at.x, at.y, at.z])
    }
  }

  private func contents(_ volume: AirVolume) -> Volume {
    waitFor(volume)
    XCTAssertEqual(volume.pages.pixelFormat, .r16Uint)
    XCTAssertEqual(volume.bricks.pixelFormat, .r16Float)
    XCTAssertEqual(volume.most.pixelFormat, .r16Float)
    let blocks = volume.cells / 32, coarse = volume.cells / 8
    XCTAssertEqual([volume.pages.width, volume.pages.height, volume.pages.depth], [blocks.x, blocks.y, blocks.z])
    XCTAssertEqual([volume.most.width, volume.most.height, volume.most.depth], [coarse.x, coarse.y, coarse.z])
    return Volume(cells: volume.cells, pages: texels(volume.pages, UInt16.self), bricks: texels(volume.bricks, Float16.self),
                  most: texels(volume.most, Float16.self))
  }

  private func forEach(_ size: SIMD3<Int>, _ body: (SIMD3<Int>) -> Void) {
    for z in 0..<size.z {
      for y in 0..<size.y {
        for x in 0..<size.x { body([x, y, z]) }
      }
    }
  }

  private func inside(_ p: SIMD3<Int>, _ size: SIMD3<Int>) -> Bool { p.x >= 0 && p.y >= 0 && p.z >= 0 && p.x < size.x && p.y < size.y && p.z < size.z }

  /// What a picture's numbers may be off by: they keep 6 bits after the first, and next to nothing is nothing.
  private func close(_ a: Float, _ b: Float) -> Bool { abs(a - b) <= 0.0085 * abs(b) + 2.1e-5 }

  private func smoking() throws -> (AirBox, AirSolver) {
    let box = try AirBox(size: [4, 2, 2], cell: 2.0 / 64)
    let solver = try AirSolver(box, on: device)
    let source = AirSource(shape: .sphere(radius: 0.2), position: [-1, 0.4, 0], smoke: 1, heat: 3)
    for _ in 0..<150 { try solver.step(weather: AirWeather(wind: [0.6, 0, 0], turbulence: 1), sources: [source]) }
    return (box, solver)
  }

  /// Every brick's cells and the ring around them against the whole box of values.
  private func check(_ volume: Volume, against value: (SIMD3<Int>) -> Float) {
    var wrong = 0, ringWrong = 0, ringSeen = 0, lost: Float = 0, bricks = 0
    var first = ""
    forEach(volume.blocks) { block in
      guard volume.page(block) != 0 else {
        forEach([32, 32, 32]) { lost = max(lost, value(block &* 32 &+ $0)) }
        return
      }
      bricks += 1
      forEach([34, 34, 34]) { texel in
        let local = texel &- 1, global = block &* 32 &+ local
        let ring = local.min() < 0 || local.max() > 31
        if ring {
          guard inside(global, volume.cells), volume.page(global / 32) != 0 else { return }
          ringSeen += 1
        }
        let got = volume.texel(block, local), wanted = value(global)
        guard !close(got, wanted) else { return }
        if first.isEmpty { first = "cell \(global) of block \(block): \(got), wanted \(wanted)" }
        if ring { ringWrong += 1 } else { wrong += 1 }
      }
    }
    note("\(bricks) bricks, \(wrong) cells and \(ringWrong) of \(ringSeen) ring texels differ, densest cell without a brick \(lost) g/m³")
    XCTAssertGreaterThan(bricks, 0)
    XCTAssertGreaterThan(ringSeen, 0, "no two bricks are neighbours, so the ring was not checked")
    XCTAssertEqual(wrong, 0, first)
    XCTAssertEqual(ringWrong, 0, first)
    XCTAssertLessThan(lost, 0.001, "smoke of \(lost) g/m³ where there is no brick")
  }

  // MARK: Tests

  func testBricksAndPagesHoldTheSameSmokeAsRead() throws {
    let (box, solver) = try smoking()
    let made = try solver.volume()
    XCTAssertEqual(made.cells, box.cells)
    XCTAssertEqual(made.cell, box.cell)
    XCTAssertEqual(made.origin, box.origin)
    let volume = contents(made), cells = try solver.read()
    var used = 0
    forEach(volume.blocks) { if volume.page($0) != 0 { used += 1 } }
    XCTAssertEqual(made.count, used)
    XCTAssertLessThan(used, volume.blocks.x * volume.blocks.y * volume.blocks.z, "every block has a brick, so empty ones were not checked")
    check(volume) { cells.smoke[cells.index($0.x, $0.y, $0.z)] }
  }

  /// Before an open side smoke thins out over so many metres; on a floor it stays as it is.
  func testSmokeCanFadeBeforeOpenSides() throws {
    let (box, solver) = try smoking()
    let volume = contents(try solver.volume(fading: 40 * box.cell)), cells = try solver.read()
    var thinner = 0
    check(volume) { at in
      let p = SIMD3<Float>(at) + 0.5, size = SIMD3<Float>(box.cells)
      let near = simd_clamp(simd_min(SIMD3(p.x, .infinity, p.z), size - p) / 40, .zero, .one)
      let part = near * near * (3 - 2 * near), smoke = cells.smoke[cells.index(at.x, at.y, at.z)]
      if smoke > 0.01, part.x * part.y * part.z < 0.8 { thinner += 1 }
      return smoke * part.x * part.y * part.z
    }
    XCTAssertGreaterThan(thinner, 100, "no smoke was near a side, so nothing was checked")
  }

  func testMostIsAtLeastTheDensestOfItsCellsAndTheRingAroundThem() throws {
    let (_, solver) = try smoking()
    let volume = contents(try solver.volume()), cells = try solver.read()
    var below = 0, empty = 0, worst: Float = 0, seen = 0
    forEach(volume.cells / 8) { coarse in
      let block = coarse / 4, most = Float(volume.most[coarse.x, coarse.y, coarse.z])
      guard volume.page(block) != 0 else {
        if most != 0 { empty += 1 }
        return
      }
      var densest: Float = 0
      let low = (coarse % 4) &* 8
      // The 8³ cells and one more all around, as the renderer finds them in the brick.
      forEach([10, 10, 10]) { densest = max(densest, volume.texel(block, low &+ $0 &- 1)) }
      forEach([8, 8, 8]) {
        let p = coarse &* 8 &+ $0
        densest = max(densest, cells.smoke[cells.index(p.x, p.y, p.z)] * 0.9915 - 2.1e-5)
      }
      if densest > 0 { seen += 1 }
      if most < densest {
        below += 1
        worst = max(worst, densest - most)
      }
    }
    note("\(seen) groups with smoke, \(below) with most below their densest (by up to \(worst)), \(empty) not 0 without a brick")
    XCTAssertGreaterThan(seen, 0)
    XCTAssertEqual(below, 0, "most is below the densest cell by up to \(worst) g/m³")
    XCTAssertEqual(empty, 0, "most is not 0 where there is no brick")
  }

  /// The last bits are gone, so that it packs well.
  func testAPictureKeepsSixBits() throws {
    let volume = contents(try smoking().1.volume())
    let dense = volume.bricks.values.filter { $0 > 0.001 }
    XCTAssertGreaterThan(dense.count, 1000)
    XCTAssertTrue(dense.allSatisfy { $0.bitPattern & 0xF == 0 })
  }

  func testAVolumeFromAFunctionIsTheFunctionAtEachMiddle() throws {
    let box = try AirBox(size: [3, 1, 1], cell: 1.0 / 32)
    XCTAssertEqual(box.cells, [96, 32, 32])
    // On the face between the first two blocks, far from the third.
    let density = { (p: SIMD3<Float>) -> Float in max(0, 1 - simd_length_squared(p - [-0.5, 0.5, 0]) / (0.3 * 0.3)) * 3 }
    let made = try AirVolume(box, on: device, density: density)
    let volume = contents(made)
    XCTAssertEqual(made.count, 2)
    XCTAssertNotEqual(volume.page([0, 0, 0]), 0)
    XCTAssertNotEqual(volume.page([1, 0, 0]), 0)
    XCTAssertEqual(volume.page([2, 0, 0]), 0, "an empty block has a brick")
    check(volume) { density(box.origin + box.cell * (SIMD3<Float>($0) + 0.5)) }
  }

  func testDroppedVolumesGiveTheirTexturesToTheNextOnes() throws {
    let (_, solver) = try smoking()
    var seen = Set<ObjectIdentifier>()
    var early = 0
    for i in 0..<20 {
      try autoreleasepool {
        try solver.step()
        let volume = try solver.volume()
        waitFor(volume)
        seen.insert(ObjectIdentifier(volume.bricks as AnyObject))
      }
      try solver.wait()
      if i == 4 { early = device.currentAllocatedSize }
    }
    let grown = device.currentAllocatedSize - early
    note("\(seen.count) different brick textures in 20 volumes; memory grew by \(grown) bytes after the fifth")
    XCTAssertLessThanOrEqual(seen.count, 5, "\(seen.count) different brick textures")
    XCTAssertLessThan(grown, 4 << 20, "memory grew by \(grown) bytes from the fifth volume to the last")
  }
}
