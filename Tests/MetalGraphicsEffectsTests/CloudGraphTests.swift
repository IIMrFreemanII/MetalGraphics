import Foundation
@testable import MetalGraphicsEffects
import MetalGraphicsNodes
import simd
import XCTest

/// Effects that are clouds, from their nodes to their numbers: `CloudRecipe`, `CloudForm` and `CloudFiles`.
final class CloudGraphTests: XCTestCase {
  private func assertThrows(_ message: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
    XCTAssertThrowsError(try body(), file: file, line: line) { XCTAssertEqual(($0 as? any LocalizedError)?.errorDescription, message, "\($0)", file: file, line: line) }
  }
  private func form(_ recipe: CloudRecipe) throws -> CloudForm {
    guard case .made(let form) = recipe.source else { throw EffectError("It is from a file.") }
    return form
  }

  func testTheReadyOnes() throws {
    for graph in [EffectGraph.cloud, .fog, .cloud(file: "/clouds/heap.vdb")] {
      try graph.validate()
      XCTAssertEqual(try JSONDecoder().decode(EffectGraph.self, from: JSONEncoder().encode(graph)), graph)
      XCTAssertEqual(Set(graph.nodes.map { "\($0.position)" }).count, graph.nodes.count)
      XCTAssertTrue(graph.isCloud)
      XCTAssertFalse(graph.isRain || graph.isWater || graph.showsNothing)
      XCTAssertEqual(graph.pushes, [])
      assertThrows("This effect is a cloud, and has no air of its own.") { _ = try graph.recipe() }
    }
    assertThrows("This effect has no cloud.") { _ = try EffectGraph.smoke.clouded() }
    XCTAssertFalse(EffectGraph.smoke.isCloud)

    let cloud = try EffectGraph.cloud.clouded(), form = try form(cloud)
    XCTAssertEqual([form.size, form.drift], [[4, 2.6, 4], .zero])
    XCTAssertFalse(cloud.moves)
    // At the end of its sight a fiftieth of the light is left.
    XCTAssertEqual(exp(-8.7 * cloud.look.density * 0.2), 0.02, accuracy: 1e-3)
    XCTAssertEqual(cloud.look.onwards, 0.85)
    let fog = try EffectGraph.fog.clouded()
    XCTAssertTrue(fog.moves)
    XCTAssertEqual(try self.form(fog).drift, [0.15, 0, 0.05])
    let file = try EffectGraph.cloud(file: "/clouds/heap.vdb").clouded()
    XCTAssertEqual(file.source, .file(CloudFiles(path: "/clouds/heap.vdb")))
    XCTAssertEqual(8.7 * file.look.density, 1, accuracy: 1e-6)
  }

  func testWhatIsWiredUpCounts() throws {
    var graph = EffectGraph.fog
    try graph.disconnect(.init("wind", "out"), .init("cloud", "forces"))
    XCTAssertEqual(try form(graph.clouded()).drift, .zero)
    try graph.add(.turbulence)
    try graph.connect(.init("turbulence", "out"), .init("cloud", "forces"))
    assertThrows("Turbulence moves only air.") { _ = try graph.clouded() }
    try graph.disconnect(.init("smokeLook", "look"), .init("output", "looks"))
    XCTAssertTrue(graph.showsNothing)
    assertThrows("Nothing leads to \"Output\".") { _ = try graph.clouded() }
    assertThrows("Choose the file of the cloud.") { _ = try EffectGraph.cloud(file: "").clouded() }
    var file = EffectGraph.cloud(file: "/a.vdb")
    assertThrows("\"File\" takes the whole path of a file, or \"\".") { try file.set("cloud", "path", .text("clouds/a.vdb")) }
  }

  func testWhatFitsACloud() {
    XCTAssertEqual(EffectNodeKind.allCases.filter { $0.fits(.cloud) }, [.wind, .smokeLook, .output, .cloud])
    XCTAssertEqual(EffectNodeKind.allCases.filter { $0.fits(.cloudFile) }, [.smokeLook, .output, .cloudFile])
    for solver in [EffectNodeKind.air, .water, .rain] { XCTAssertFalse(EffectNodeKind.cloud.fits(solver) || EffectNodeKind.cloudFile.fits(solver)) }
    XCTAssertTrue(EffectNodeKind.kept.isSuperset(of: [.cloud, .cloudFile]))
  }

  func testAMadeCloud() throws {
    let form = CloudForm(size: [2, 1.4, 2], billows: 0.8, flat: 0.5, cell: 0.03), cloud = try form.bricks()
    XCTAssertEqual(try form.bricks(), cloud)
    XCTAssertNotEqual(try CloudForm(size: [2, 1.4, 2], billows: 0.8, flat: 0.5, seed: 2, cell: 0.03).bricks(), cloud)
    let bounds = try XCTUnwrap(cloud.bounds)
    // Inside its ball, and nothing below its foot.
    XCTAssertGreaterThan(bounds.low.x, -1.01)
    XCTAssertLessThan(bounds.high.x, 1.01)
    XCTAssertGreaterThan(bounds.low.y, 0.34)
    XCTAssertLessThan(bounds.high.y, 1.41)
    XCTAssertEqual(cloud.density(at: [0, 0.9, 0]), 1)
    XCTAssertEqual(cloud.values.max(), 1)
    XCTAssertEqual(cloud.values.min(), 0)
    // The same place says the same in the brick beside it, so no seam shows.
    let one = Float(CloudBricks.block) * cloud.cell
    for i in 1..<cloud.blocks.x {
      for j in 0..<20 {
        let p = cloud.origin + [Float(i) * one, 0.4 + 0.05 * Float(j), 0.7 * one * 2]
        XCTAssertEqual(cloud.density(at: p - [1e-5, 0, 0]), cloud.density(at: p + [1e-5, 0, 0]), accuracy: 2e-3)
      }
    }
  }

  func testLessOfItIsLess() throws {
    func much(_ change: (inout CloudForm) -> Void) throws -> Float {
      var form = CloudForm(shape: .box, size: [4, 1, 4], fill: 0.6, billows: 1, detail: 4, soft: 0.5, cell: 0.05)
      change(&form)
      return try form.bricks().values.reduce(0) { $0 + Float($1) }
    }
    let usual = try much { _ in }
    XCTAssertGreaterThan(usual, 1000)
    XCTAssertGreaterThan(try much { $0.fill = 0.8 }, 1.3 * usual)
    XCTAssertLessThan(try much { $0.fill = 0.4 }, 0.6 * usual)
    XCTAssertLessThan(try much { $0.settles = 1 }, 0.9 * usual)
    XCTAssertEqual(try much { $0.fill = 0 }, 0)
  }

  func testItGoesWithTheWindAndChanges() throws {
    // A wide bank, so that its middle knows nothing of its edges.
    var fog = CloudForm(shape: .box, size: [8, 1, 8], fill: 0.6, billows: 0.8, detail: 3, soft: 0.8, drift: [0.25, 0, 0], cell: 0.05)
    let first = try fog.bricks(at: 0), later = try fog.bricks(at: 2)
    var most: Float = 0, apart: Float = 0
    for i in 0..<400 {
      let p = SIMD3<Float>(-1.5 + 0.15 * Float(i % 20), 0.3, -1.5 + 0.15 * Float(i / 20))
      most = max(most, abs(first.density(at: p) - later.density(at: p + [0.5, 0, 0])))
      apart = max(apart, abs(first.density(at: p) - later.density(at: p)))
    }
    XCTAssertLessThan(most, 0.01)
    XCTAssertGreaterThan(apart, 0.3)
    (fog.drift, fog.pace) = (.zero, 6)
    let now = try fog.bricks(at: 3), soon = try fog.bricks(at: 3.02), then = try fog.bricks(at: 13)
    func between(_ a: CloudBricks, _ b: CloudBricks) -> Float {
      var most: Float = 0
      for i in 0..<400 {
        let p = SIMD3<Float>(-2 + 0.2 * Float(i % 20), 0.3, -2 + 0.2 * Float(i / 20))
        most = max(most, abs(a.density(at: p) - b.density(at: p)))
      }
      return most
    }
    XCTAssertLessThan(between(now, soon), 0.1)
    XCTAssertGreaterThan(between(now, soon), 0)
    // Once in ten seconds, at six times a minute.
    XCTAssertLessThan(between(now, then), 0.01)
  }

  func testTooFineGetsCoarser() throws {
    let cloud = try CloudForm(shape: .box, size: [40, 20, 40], fill: 1, billows: 10, detail: 2, soft: 0, cell: 0.02).bricks()
    XCTAssertLessThanOrEqual(cloud.count, CloudBricks.most)
    XCTAssertGreaterThan(cloud.cell, 0.05)
  }

  func testARowOfFiles() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clouds-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for name in ["puff_0007.vdb", "puff_0008.vdb", "puff_0010.vdb", "puff_11.vdb", "puff_0009.txt", "other_0009.vdb", "puff_.vdb"] { try Data().write(to: folder.appendingPathComponent(name)) }
    var files = CloudFiles(path: folder.appendingPathComponent("puff_0008.vdb").path)
    XCTAssertEqual(files.row().map { ($0 as NSString).lastPathComponent }, ["puff_0008.vdb"])
    files.rate = 10
    XCTAssertEqual(files.row().map { ($0 as NSString).lastPathComponent }, ["puff_0008.vdb", "puff_0010.vdb", "puff_11.vdb"])
    files.start = 1
    XCTAssertEqual([0, 1, 1.1, 1.15, 1.2, 9].map { files.picture(at: $0, of: 3) }, [0, 0, 1, 1, 2, 2])
    XCTAssertEqual(CloudFiles(path: "/none/of_3.vdb", rate: 5).row(), ["/none/of_3.vdb"])
  }
}
