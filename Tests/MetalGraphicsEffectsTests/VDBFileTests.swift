import Compression
import Foundation
@testable import MetalGraphicsEffects
import simd
import Synchronization
import XCTest

/// Files of OpenVDB: `VDBFile`. The small files are written by `Tools/cloud-files.py` with openvdb itself.
final class VDBFileTests: XCTestCase {
  private var folder: URL!
  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("vdb-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDown() { try? FileManager.default.removeItem(at: folder) }

  private typealias Fixture = (count: Int, text: String)
  private static func bytes(_ fixture: Fixture) -> Data {
    let packed = Data(base64Encoded: fixture.text, options: .ignoreUnknownCharacters)!
    var data = Data(count: fixture.count)
    let made = data.withUnsafeMutableBytes { out in
      packed.withUnsafeBytes { packed in
        compression_decode_buffer(out.baseAddress!.assumingMemoryBound(to: UInt8.self), fixture.count, packed.baseAddress!.assumingMemoryBound(to: UInt8.self), packed.count, nil, COMPRESSION_ZLIB)
      }
    }
    precondition(made == fixture.count)
    return data
  }
  private func url(_ data: Data, _ name: String = "cloud.vdb") throws -> URL {
    let url = folder.appendingPathComponent(name)
    try data.write(to: url)
    return url
  }
  private func open(_ fixture: Fixture) throws -> VDBFile { try VDBFile(url(Self.bytes(fixture))) }

  private static func speckle(_ i: Int, _ j: Int, _ k: Int) -> Float { Float((((i + 2 * j + 3 * k) % 7 + 7) % 7) + 1) / 8 }
  /// What the grid "density" of the speckled files has at a voxel.
  private static func speckled(_ i: Int, _ j: Int, _ k: Int) -> Float {
    if (i, j, k) == (3, 7, 4) { return 0.625 }
    if (i, j, k) == (4, 7, 4) { return 0 }
    return (-10..<10).contains(i) && (-3..<6).contains(j) && (2..<14).contains(k) ? speckle(i, j, k) : 0
  }
  /// Each voxel of the speckled files and of some around them, where `place` puts it.
  private func checkSpeckles(_ cloud: CloudBricks, _ place: (SIMD3<Float>) -> SIMD3<Float>, file: StaticString = #filePath, line: UInt = #line) {
    var wrong = 0
    for i in -13..<13 {
      for j in -6..<10 {
        for k in -1..<17 where abs(cloud.density(at: place(SIMD3(Float(i), Float(j), Float(k)))) - Self.speckled(i, j, k)) > 1e-4 { wrong += 1 }
      }
    }
    XCTAssertEqual(wrong, 0, file: file, line: line)
  }
  private static func moved(_ p: SIMD3<Float>) -> SIMD3<Float> { 0.25 * p + [1, 2, 3] }
  private static func upright(_ p: SIMD3<Float>) -> SIMD3<Float> {
    let q = moved(p)
    return [q.x, q.z, -q.y]
  }

  func testItSaysWhatItHas() throws {
    let file = try open(VDBFileFixtures.speckle)
    XCTAssertEqual(file.grids.map(\.name), ["v", "surface", "density", "copy"])
    XCTAssertEqual(file.grids.map(\.type), ["vec3s", "float", "float", "float"])
    XCTAssertEqual(file.grids.map(\.isCloud), [false, false, true, true])
    XCTAssertEqual(file.grids[0].cells, 1)
    XCTAssertEqual(file.grids[2].cells, 20 * 9 * 12 + 1)
    XCTAssertEqual(file.writer, "")
    XCTAssertEqual(try open(VDBFileFixtures.upright).writer, "Blender/OpenVDB")
    XCTAssertEqual(try open(VDBFileFixtures.doubles).grids, [VDBFile.Grid(name: "density", type: "double", cells: 2161, isCloud: true)])
    XCTAssertEqual(try open(VDBFileFixtures.nothing).grids, [])
  }

  func testItsVoxelsAreWhereTheFileHasThem() throws {
    for fixture in [VDBFileFixtures.speckle, VDBFileFixtures.halves, VDBFileFixtures.doubles] {
      let (cloud, halvings) = try open(fixture).cloud()
      XCTAssertEqual(halvings, 0)
      XCTAssertEqual(cloud.cell, 0.25)
      checkSpeckles(cloud, Self.moved)
      let between = (Self.speckled(0, 0, 5) + Self.speckled(1, 0, 5)) / 2
      XCTAssertEqual(cloud.density(at: Self.moved([0.5, 0, 5])), between, accuracy: 1e-4)
    }
  }

  func testTheSecondGridOfATreeHasItsOwnPlace() throws {
    checkSpeckles(try open(VDBFileFixtures.speckle).cloud("copy").cloud) { 0.5 * $0 }
  }

  func testAFileOfBlenderStandsUpright() throws {
    let file = try open(VDBFileFixtures.upright), (cloud, _) = try file.cloud()
    checkSpeckles(cloud, Self.upright)
    checkSpeckles(try file.cloud(up: .y).cloud, Self.moved)
    checkSpeckles(try open(VDBFileFixtures.speckle).cloud(up: .z).cloud, Self.upright)
  }

  func testRegionsOfOneValueFillTheirVoxels() throws {
    let (cloud, halvings) = try open(VDBFileFixtures.tiles).cloud()
    XCTAssertEqual(halvings, 0)
    for x in [-18, -17, -16, -12, -9, -8, -1, 0, 1, 31, 32, 63, 64, 127, 128, 140] {
      for y in [-1, 0, 7, 8, 33, 127, 128] {
        for z in [-1, 0, 15, 16, 96, 127, 128] {
          let large = (0..<128).contains(x) && (0..<128).contains(y) && (0..<128).contains(z), small = (-16 ... -9).contains(x) && (0..<8).contains(y) && (0..<16).contains(z)
          XCTAssertEqual(cloud.density(at: SIMD3(Float(x), Float(y), Float(z))), large ? 0.5 : small ? 0.25 : 0, accuracy: 1e-5, "\(x) \(y) \(z)")
        }
      }
    }
  }

  /// The average of the eight voxels of the file that a cell twice as large covers.
  private static func wide(_ i: Int, _ j: Int, _ k: Int) -> Float {
    var sum: Float = 0
    for n in 0..<8 {
      let (x, y, z) = (i + (n & 1), j + (n >> 1 & 1), k + (n >> 2))
      if (9..<73).contains(x), (9..<21).contains(y), (9..<21).contains(z) { sum += speckle(x, y, z) }
    }
    return sum / 8
  }

  func testTooManyBricksMakeTheCellsLarger() throws {
    let file = try open(VDBFileFixtures.wide)
    XCTAssertEqual(try file.cloud(most: 3).halvings, 0)
    XCTAssertEqual(try file.cloud(most: 1).halvings, 2)
    let (cloud, halvings) = try file.cloud(most: 2), (turned, _) = try file.cloud(up: .z, most: 2)
    XCTAssertEqual(halvings, 1)
    XCTAssertEqual(cloud.cell, 2)
    XCTAssertLessThanOrEqual(cloud.count, 2)
    for i in stride(from: 6, to: 76, by: 2) {
      for j in stride(from: 6, to: 24, by: 2) {
        for k in stride(from: 6, to: 24, by: 2) {
          // The middle of the cell that covers i and i + 1: half a voxel up from i.
          let p = SIMD3(Float(i), Float(j), Float(k)) + 0.5, expected = Self.wide(i, j, k)
          XCTAssertEqual(cloud.density(at: p), expected, accuracy: 1e-4)
          XCTAssertEqual(turned.density(at: [p.x, p.z, -p.y]), expected, accuracy: 1e-4)
        }
      }
    }
    let tiles = try open(VDBFileFixtures.tiles)
    XCTAssertEqual(try tiles.cloud(most: 100).halvings, 1)
    XCTAssertEqual(try tiles.cloud(most: 30).halvings, 2)
    XCTAssertEqual(try tiles.cloud(most: 8).halvings, 3)
    XCTAssertEqual(try tiles.cloud(most: 8).cloud.density(at: [60, 60, 60]), 0.5, accuracy: 1e-5)
    assert(try tiles.cloud(most: 7), says: "The cloud in cloud.vdb is too large.")
  }

  func testOtherMapsPutItAsPlacingWould() throws {
    // The speckles as the file numbers them.
    let index = try open(VDBFileFixtures.speckle).cloud().cloud.placed(simd_float4x4([4, 0, 0, 0], [0, 4, 0, 0], [0, 0, 4, 0], [-4, -8, -12, 1]))
    XCTAssertEqual(index.cell, 1)
    let uneven = simd_float4x4([0.25, 0, 0, 0], [0, 0.5, 0, 0], [0, 0, 0.25, 0], [1, 2, 3, 1])
    let turn = simd_float4x4([0, 0.25, 0, 0], [-0.25, 0, 0, 0], [0, 0, 0.25, 0], [1, 2, 3, 1])
    let up = simd_float4x4([1, 0, 0, 0], [0, 0, -1, 0], [0, 1, 0, 0], [0, 0, 0, 1])
    for (fixture, way, matrix) in [(VDBFileFixtures.uneven, VDBFile.Up.y, uneven), (VDBFileFixtures.turned, .y, turn), (VDBFileFixtures.turned, .z, up * turn)] {
      let (cloud, halvings) = try open(fixture).cloud(up: way), expected = try index.placed(matrix)
      XCTAssertEqual(halvings, 0)
      XCTAssertFalse(cloud.isEmpty)
      XCTAssertEqual(cloud, expected)
      // The speckles are around 0.5 all over, so a place well inside has about that.
      let middle = matrix * SIMD4<Float>(0, 1, 7, 1)
      XCTAssertEqual(cloud.density(at: [middle.x, middle.y, middle.z]), 0.5, accuracy: 0.4)
    }
  }

  func testBlendersSmokeIsRead() throws {
    let smoke = (VDBFileFixtures.smokeSize, VDBFileFixtures.smokeSum, VDBFileFixtures.smokeVoxels), blosc = (VDBFileFixtures.bloscSize, VDBFileFixtures.bloscSum, VDBFileFixtures.bloscVoxels)
    for (fixture, (size, total, voxels)) in [(VDBFileFixtures.smoke, smoke), (VDBFileFixtures.zipped, smoke), (VDBFileFixtures.blosc, blosc)] {
      let file = try open(fixture), cloud = try file.cloud(up: .y).cloud, upright = try file.cloud().cloud
      XCTAssertEqual(file.writer, "Blender")
      XCTAssertGreaterThan(voxels.count, 20)
      for (i, j, k, value) in voxels {
        let p = size * SIMD3(Float(i), Float(j), Float(k))
        XCTAssertEqual(cloud.density(at: p), value, accuracy: value / 1000 + 1e-6)
        XCTAssertEqual(upright.density(at: [p.x, p.z, -p.y]), value, accuracy: value / 1000 + 1e-6)
      }
      var sum: Float = 0
      for (i, v) in cloud.values.enumerated() {
        let at = SIMD3(i % 34, i / 34 % 34, i / (34 * 34) % 34)
        if at.min() > 0, at.max() < 33 { sum += Float(v) }
      }
      XCTAssertEqual(sum, total, accuracy: total / 1000)
    }
    XCTAssertEqual(try open(VDBFileFixtures.zipped).cloud().cloud, try open(VDBFileFixtures.smoke).cloud().cloud)
  }

  func testAnEmptyGridIsAnEmptyCloud() throws {
    let cloud = try open(VDBFileFixtures.empty).cloud().cloud
    XCTAssertTrue(cloud.isEmpty)
    XCTAssertEqual(cloud.blocks, .one)
  }

  private func assert<T>(_ expression: @autoclosure () throws -> T, says words: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertThrowsError(try expression(), file: file, line: line) { XCTAssertEqual(($0 as? EffectError)?.message, words, file: file, line: line) }
  }

  func testWhatCannotBeReadIsSaidInWords() throws {
    let speckle = Self.bytes(VDBFileFixtures.speckle)
    assert(try VDBFile(url(Data("Some notes.".utf8), "notes.txt")), says: "notes.txt is not a file of OpenVDB.")
    assert(try VDBFile(url(Data(), "none.vdb")), says: "none.vdb is not a file of OpenVDB.")
    var old = speckle
    old[8] = 200
    assert(try VDBFile(url(old, "old.vdb")), says: "old.vdb was written by a version of OpenVDB that cannot be read (200).")
    old[8] = 222
    XCTAssertEqual(try VDBFile(url(old)).grids.count, 4)
    var stream = speckle
    stream[20] = 0
    assert(try VDBFile(url(stream)), says: "cloud.vdb is written in a way that cannot be read (written as a stream).")
    assert(try VDBFile(url(speckle.prefix(speckle.count / 2))), says: "cloud.vdb is damaged.")
    let file = try VDBFile(url(speckle))
    assert(try file.cloud("smoke"), says: "cloud.vdb has no grid \"smoke\". It has \"v\", \"surface\", \"density\" and \"copy\".")
    assert(try file.cloud("surface"), says: "The grid \"surface\" of cloud.vdb is a surface, not a cloud.")
    assert(try file.cloud("v"), says: "The grid \"v\" of cloud.vdb has no single number for each place.")
    assert(try open(VDBFileFixtures.others).cloud(), says: "cloud.vdb has no cloud in it. It has \"v\" and \"surface\".")
    assert(try open(VDBFileFixtures.nothing).cloud(), says: "cloud.vdb has no grid.")
    assert(try open(VDBFileFixtures.huge).cloud(), says: "The cloud in cloud.vdb is too large.")
    var map = Self.bytes(VDBFileFixtures.halves)
    let name = try XCTUnwrap(map.range(of: Data("UniformScaleTranslateMap".utf8)))
    map.replaceSubrange(name, with: Data("UniformScaleTranslateMop".utf8))
    assert(try VDBFile(url(map)).cloud(), says: "cloud.vdb is written in a way that cannot be read (UniformScaleTranslateMop).")
  }

  func testBrokenFilesAreRefusedAndNothingWorse() throws {
    let all = [VDBFileFixtures.speckle, VDBFileFixtures.halves, VDBFileFixtures.doubles, VDBFileFixtures.upright, VDBFileFixtures.others, VDBFileFixtures.nothing, VDBFileFixtures.empty,
               VDBFileFixtures.uneven, VDBFileFixtures.turned, VDBFileFixtures.wide, VDBFileFixtures.huge, VDBFileFixtures.tiles, VDBFileFixtures.smoke, VDBFileFixtures.zipped, VDBFileFixtures.blosc]
    let files = all.map(Self.bytes), folder = folder!, slow = Mutex<[Data]>([]), workers = 4
    func peak() -> Int {
      var usage = rusage()
      #if os(Linux)
      getrusage(__rusage_who_t(RUSAGE_SELF.rawValue), &usage)
      return usage.ru_maxrss << 10
      #else
      getrusage(RUSAGE_SELF, &usage)
      return usage.ru_maxrss
      #endif
    }
    @Sendable func took(_ url: URL) -> Double {
      let start = Date()
      do { _ = try VDBFile(url).cloud() } catch {}
      return -start.timeIntervalSinceNow
    }
    let before = peak()
    DispatchQueue.concurrentPerform(iterations: workers) { worker in
      let url = folder.appendingPathComponent("broken-\(worker).vdb")
      var state: UInt64 = 0
      /// The same numbers on every run.
      func random(_ below: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ z >> 31) % UInt64(below))
      }
      func read(_ data: Data) {
        try? data.write(to: url)
        if took(url) > 0.5 { slow.withLock { $0.append(data) } }
      }
      for (n, data) in files.enumerated() {
        for cut in stride(from: worker, to: 200, by: workers) { read(data.prefix(data.count * cut / 200)) }
        for change in stride(from: worker, to: 2000, by: workers) {
          state = UInt64(n << 32 | change)
          var broken = data
          // Half of them near the beginning, where the file says what it is, and near the end, where the values are.
          let edge = min(data.count, 1200), at = change % 4 == 0 ? random(edge) : change % 4 == 1 ? data.count - 1 - random(edge) : random(data.count)
          for i in at..<min(data.count, at + 1 + random(4) * random(3)) { broken[i] = random(3) == 0 ? 255 : UInt8(random(256)) }
          read(broken)
        }
      }
    }
    // All of them together did not take much room, so no one of them did.
    XCTAssertLessThan(peak() - before, 2 << 30)
    // Those that were slow while others were being read are read again by themselves.
    let url = folder.appendingPathComponent("slow.vdb")
    for data in slow.withLock({ $0 }) {
      try? data.write(to: url)
      XCTAssertLessThan(took(url), 1)
    }
  }
}
