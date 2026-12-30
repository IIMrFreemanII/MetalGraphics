import Foundation
@testable import MetalGraphicsEffects
import simd
import XCTest

/// Files of OpenVDB as they are written: `VDBFile.data`. With `VDB_KEEP` set to a folder they are left there, for openvdb itself to read.
final class VDBWriterTests: XCTestCase {
  private var folder: URL!
  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("vdb-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDown() { try? FileManager.default.removeItem(at: folder) }

  private func open(_ data: Data, _ name: String) throws -> VDBFile {
    if let keep = ProcessInfo.processInfo.environment["VDB_KEEP"] { try data.write(to: URL(fileURLWithPath: keep).appendingPathComponent(name)) }
    let url = folder.appendingPathComponent(name)
    try data.write(to: url)
    return try VDBFile(url)
  }

  private static let origin = SIMD3<Float>(-10.5, -3, 2.25), cell: Float = 0.25, blocks = SIMD3(5, 2, 3)

  /// A number for the cell at `c`, counted from the corner. Blocks 1 to 3 along x stay empty, and so do some cells of the others.
  private static func formula(_ c: SIMD3<Int>) -> Float {
    let n = blocks &* 32
    guard c.min() >= 0, c.x < n.x, c.y < n.y, c.z < n.z, !(1...3).contains(c.x / 32), (c.x + 2 * c.y + 3 * c.z) % 11 != 0 else { return 0 }
    return Float(1 + (3 * c.x + 5 * c.y + 7 * c.z) % 64) / 8
  }
  private static func cloud() throws -> CloudBricks {
    try CloudBricks(origin: origin, cell: cell, blocks: blocks) { block, values in
      for i in values.indices { values[i] = Float16(formula(32 &* block &+ SIMD3(i % 34, i / 34 % 34, i / 1156) &- 1)) }
    }
  }

  /// The grid of so many bricks, as `AirVolume.numbers` crops it.
  private static func size(_ count: Int) -> SIMD3<Int> {
    let count = max(1, count), rows = (count + 7) / 8
    return 34 &* SIMD3(min(count, 8), min(rows, 8), (rows + 7) / 8)
  }
  /// A grid with these bricks, `each` numbers for each cell.
  private static func grid(_ bricks: [[Float16]], _ each: Int) -> AirNumbers.Grid {
    let size = size(bricks.count)
    var all = [Float16](repeating: 0, count: each * size.x * size.y * size.z)
    for (b, brick) in bricks.enumerated() {
      let at = 34 &* SIMD3(b % 8, b / 8 % 8, b / 64)
      for z in 0..<34 {
        for y in 0..<34 {
          let to = each * (at.x + size.x * (at.y + y + size.y * (at.z + z))), from = each * 34 * (y + 34 * z)
          all.replaceSubrange(to..<to + each * 34, with: brick[from..<from + each * 34])
        }
      }
    }
    return .init(size: size, bytes: all.withUnsafeBytes { Data($0) })
  }
  private static func pages(_ smoke: [UInt16], _ fire: [UInt16], _ blocks: SIMD3<Int>) -> AirNumbers.Grid {
    .init(size: blocks, bytes: zip(smoke, fire).flatMap { [$0, $1] }.withUnsafeBytes { Data($0) })
  }
  private static func numbers(_ cloud: CloudBricks) -> AirNumbers {
    let bricks = (0..<cloud.count).map { Array(cloud.values[$0 * CloudBricks.size..<($0 + 1) * CloudBricks.size]) }
    let pages = pages(cloud.pages, cloud.pages.map { _ in 0 }, cloud.blocks)
    return AirNumbers(bricks: grid(bricks, 1), pages: pages, most: pages)
  }

  func testACloudComesBackAsItWas() throws {
    let cloud = try Self.cloud()
    // The bricks of blocks 1 and 3 reach into their neighbours, so those are kept with nothing of their own.
    XCTAssertEqual(cloud.count, 24)
    let file = try open(VDBFile.data(Self.numbers(cloud), origin: cloud.origin, cell: cloud.cell, cells: cloud.cells), "cloud.vdb")
    XCTAssertEqual(file.grids.map(\.name), ["density"])
    XCTAssertEqual(file.writer, "MetalGraphics")
    let n = cloud.cells
    XCTAssertEqual(file.grids[0].cells, (0..<n.x * n.y * n.z).reduce(0) { $0 + (Self.formula(SIMD3($1 % n.x, $1 / n.x % n.y, $1 / (n.x * n.y))) > 0 ? 1 : 0) })
    let (back, halvings) = try file.cloud()
    XCTAssertEqual(halvings, 0)
    XCTAssertEqual(back.cell, cloud.cell)
    XCTAssertEqual(back.bounds?.low, cloud.bounds?.low)
    XCTAssertEqual(back.bounds?.high, cloud.bounds?.high)
    var wrong = 0
    for z in -1...n.z {
      for y in -1...n.y {
        for x in -1...n.x {
          let c = SIMD3(x, y, z), place = cloud.origin + cloud.cell * (SIMD3<Float>(c) + 0.5)
          if abs(back.density(at: place) - Self.formula(c)) > 1e-3 { wrong += 1 }
        }
      }
    }
    XCTAssertEqual(wrong, 0)
  }

  func testTheSameCloudGivesTheSameFileAndItsDensityIsTakenTimesANumber() throws {
    let cloud = try Self.cloud(), numbers = Self.numbers(cloud)
    func data(_ density: Float) throws -> Data { try VDBFile.data(numbers, origin: cloud.origin, cell: cloud.cell, cells: cloud.cells, density: density) }
    let one = try data(1), three = try data(3)
    XCTAssertEqual(one, try data(1))
    // The word by which others tell files apart, after the magic number, the versions and a flag.
    let names = [one, three].map { String(decoding: $0[21..<57], as: UTF8.self) }
    XCTAssertNotNil(UUID(uuidString: names[0]))
    XCTAssertNotNil(UUID(uuidString: names[1]))
    XCTAssertNotEqual(names[0], names[1])
    let back = try open(three, "three.vdb").cloud().cloud
    for c in [SIMD3(0, 0, 0), SIMD3(5, 9, 12), SIMD3(140, 60, 90)] {
      XCTAssertEqual(back.density(at: cloud.origin + cloud.cell * (SIMD3<Float>(c) + 0.5)), 3 * Self.formula(c), accuracy: 1e-2)
    }
    for density in [0, -1, Float.nan, .infinity] { XCTAssertThrowsError(try data(density)) { XCTAssertTrue($0 is EffectError) } }
  }

  /// Two blocks of smoke and two of flames, one of them with both. The flames of block `b` at the cell `c` of the box.
  private static func flames() -> AirNumbers {
    let blocks = SIMD3(3, 1, 1)
    func brick(_ block: Int, _ each: Int, _ value: (SIMD3<Int>) -> [Float]) -> [Float16] {
      (0..<CloudBricks.size).flatMap { i in value(SIMD3(32 * block, 0, 0) &+ SIMD3(i % 34, i / 34 % 34, i / 1156) &- 1).prefix(each).map { Float16($0) } }
    }
    let smoke = [0, 1].map { b in brick(b, 1) { c in [Float((c.x + c.y + c.z) & 7) / 4] } }
    let fire = [1, 2].map { b in
      brick(b, 4) { c in
        let soot = Float((c.x + 2 * c.y + c.z) & 3) / 2, thousands = 1 + Float((c.x + c.y) & 15) / 16
        return [soot * thousands, soot, Float((c.y + c.z) & 7) / 8, 16]
      }
    }
    let pages = pages([1, 2, 0], [0, 1, 2], blocks)
    return AirNumbers(bricks: grid(smoke, 1), pages: pages, most: pages, fire: grid(fire, 4))
  }

  func testSmokeWithFlamesHasThreeGrids() throws {
    let file = try open(VDBFile.data(Self.flames(), origin: Self.origin, cell: Self.cell, cells: [96, 32, 32]), "flames.vdb")
    XCTAssertEqual(file.grids.map(\.name), ["density", "temperature", "flame"])
    XCTAssertEqual(file.grids.map(\.isCloud), [true, true, true])
    let density = try file.cloud("density").cloud, temperature = try file.cloud("temperature").cloud, flame = try file.cloud("flame").cloud
    var wrong = 0
    for z in 0..<32 {
      for y in 0..<32 {
        for x in 0..<96 {
          let place = Self.origin + Self.cell * (SIMD3(Float(x), Float(y), Float(z)) + 0.5)
          let soot = x >= 32 ? Float((x + 2 * y + z) & 3) / 2 : 0
          if abs(density.density(at: place) - (x < 64 ? Float((x + y + z) & 7) / 4 : 0)) > 1e-4 { wrong += 1 }
          if abs(temperature.density(at: place) - (soot > 0 ? 1000 + 62.5 * Float((x + y) & 15) : 0)) > 1.5 { wrong += 1 }
          if abs(flame.density(at: place) - (x >= 32 ? Float((y + z) & 7) / 8 : 0)) > 1e-4 { wrong += 1 }
        }
      }
    }
    XCTAssertEqual(wrong, 0)
  }

  func testAnEmptyOneIsAnEmptyCloud() throws {
    let pages = Self.pages([0], [0], .one), fire = Self.grid([], 4)
    let numbers = AirNumbers(bricks: Self.grid([], 1), pages: pages, most: pages, fire: fire)
    let file = try open(VDBFile.data(numbers, origin: .zero, cell: 0.5, cells: [32, 32, 32]), "empty.vdb")
    XCTAssertEqual(file.grids.map(\.name), ["density"])
    XCTAssertEqual(file.grids[0].cells, 0)
    XCTAssertTrue(try file.cloud().cloud.isEmpty)
  }

  func testBrokenInputThrows() {
    let good = Self.flames()
    func assert(_ numbers: AirNumbers, _ cell: Float = 0.25, _ cells: SIMD3<Int> = [96, 32, 32], line: UInt = #line) {
      XCTAssertThrowsError(try VDBFile.data(numbers, origin: .zero, cell: cell, cells: cells), line: line) { XCTAssertTrue($0 is EffectError, line: line) }
    }
    XCTAssertNoThrow(try VDBFile.data(good, origin: .zero, cell: 0.25, cells: [96, 32, 32]))
    assert(good, 0.25, [95, 32, 32])
    assert(good, 0.25, [0, 32, 32])
    assert(good, 0)
    assert(good, -1)
    assert(good, .nan)
    assert(good, 0.25, [128, 32, 32])
    var short = good
    short.bricks.bytes = short.bricks.bytes.dropLast(2)
    assert(short)
    short = good
    short.fire?.bytes.removeLast()
    assert(short)
    // A block whose brick is not in the grid.
    short = good
    short.pages = Self.pages([1, 2, 9], [0, 1, 2], [3, 1, 1])
    assert(short)
    short = good
    short.pages = Self.pages([1, 2, 0], [0, 1, 3], [3, 1, 1])
    assert(short)
  }

  /// Blocks far apart, so that they lie in nodes of their own along every axis, and in two children of the root.
  func testBlocksFarApartKeepTheirPlaces() throws {
    let blocks = SIMD3(130, 5, 5), at = [SIMD3(0, 0, 0), SIMD3(0, 0, 4), SIMD3(0, 4, 0), SIMD3(4, 0, 0), SIMD3(129, 1, 1)]
    var smoke = [UInt16](repeating: 0, count: blocks.x * blocks.y * blocks.z)
    for (i, b) in at.enumerated() { smoke[b.x + blocks.x * (b.y + blocks.y * b.z)] = UInt16(i + 1) }
    let bricks = at.indices.map { [Float16](repeating: Float16($0 + 1), count: CloudBricks.size) }
    let pages = Self.pages(smoke, smoke.map { _ in 0 }, blocks)
    let file = try open(VDBFile.data(AirNumbers(bricks: Self.grid(bricks, 1), pages: pages, most: pages), origin: .zero, cell: 1, cells: 32 &* blocks), "far.vdb")
    XCTAssertEqual(file.grids[0].cells, 5 * 32768)
    let cloud = try file.cloud().cloud
    for (i, b) in at.enumerated() {
      XCTAssertEqual(cloud.density(at: SIMD3<Float>(32 &* b) + 16.5), Float(i + 1))
    }
  }

  func testALargeCloudIsWrittenInTime() throws {
    let blocks = SIMD3(16, 16, 15), count = 3840, size = Self.size(count)
    XCTAssertEqual(size, [272, 272, 2040])
    // Every cell has something: the most there is to write.
    let row = [Float16](repeating: 0.5, count: size.x).withUnsafeBytes { Data($0) }
    var bytes = Data(capacity: row.count * size.y * size.z)
    for _ in 0..<size.y * size.z { bytes.append(row) }
    let pages = Self.pages((1...count).map { UInt16($0) }, [UInt16](repeating: 0, count: count), blocks)
    let numbers = AirNumbers(bricks: .init(size: size, bytes: bytes), pages: pages, most: pages)
    let start = Date()
    let data = try VDBFile.data(numbers, origin: .zero, cell: 0.1, cells: 32 &* blocks)
    let seconds = -start.timeIntervalSinceNow
    print("The large cloud took \(seconds) s for \(data.count) bytes.")
    XCTAssertLessThan(seconds, 10)
    XCTAssertGreaterThan(data.count, 2 * count * 32768)
  }
}
