import MetalGraphicsNodes
import XCTest
import simd

@testable import MetalGraphicsGeometry

/// What each copy is called stays with it, so that what goes by the name does not move to another one.
final class CopyNamesTests: XCTestCase {
  private func input(_ kind: OperationKind, _ settings: [String: WiredValue], _ mesh: PolyMesh, picks: [String: PolyPick] = [:], id: String? = nil) throws -> OperationInput {
    let cube = try PolyMesh.made(.cube)
    let model = CopyModel(key: "stone", turn: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) { cube }
    // A second thing to copy only where its share is given.
    let two = settings["secondShare"] != nil
    let things: [String: WiredValue] = two ? ["with": .text("a"), "second": .text("b")] : ["with": .text("a")]
    let node = GeometryNode(id: id ?? kind.rawValue, kind: kind, settings: things.merging(settings) { $1 })
    return OperationInput(node, mesh, picks: picks, models: two ? ["with": model, "second": model] : ["with": model], frame: GeometryFrame(), note: { _ in })
  }

  private func grid() throws -> PolyMesh {
    try .made(.grid, ["width": .number(10), "depth": .number(10), "columns": .number(10), "rows": .number(10)])
  }

  private func scattered(_ settings: [String: WiredValue], id: String? = nil) throws -> [CopyPlaces] {
    try input(.scatter, settings, grid(), id: id).scattered().map(\.places)
  }

  /// Name by the place, which is another one for every copy.
  private func byPlace(_ places: CopyPlaces) -> [SIMD3<Float>: UInt32] {
    Dictionary(uniqueKeysWithValues: (0..<places.count).map { (places.positions[$0], places.name($0)) })
  }

  private func assertSameWhereBoth(_ a: CopyPlaces, _ b: CopyPlaces, atLeast: Int, file: StaticString = #filePath, line: UInt = #line) {
    let first = byPlace(a), second = byPlace(b), both = first.keys.filter { second[$0] != nil }
    XCTAssertGreaterThanOrEqual(both.count, atLeast, file: file, line: line)
    for place in both { XCTAssertEqual(first[place], second[place], file: file, line: line) }
  }

  func testMoreCopiesAndAnotherDistanceLeaveTheNames() throws {
    let few = try scattered(["number": .number(500)])[0], more = try scattered(["number": .number(900)])[0]
    XCTAssertEqual(few.names.count, 500)
    assertSameWhereBoth(few, more, atLeast: 500)
    let near = try scattered(["number": .number(500), "distance": .number(0.1)])[0]
    let far = try scattered(["number": .number(500), "distance": .number(0.3)])[0]
    XCTAssertNotEqual(near.positions, far.positions)
    assertSameWhereBoth(near, far, atLeast: 100)
  }

  func testNoNameIsThereTwice() throws {
    let kinds = try scattered(["number": .number(800), "secondShare": .number(1)])
    XCTAssertEqual(kinds.count, 2)
    XCTAssertEqual(Set(kinds.flatMap(\.names)).count, 800)
    let one = try scattered(["number": .number(800)], id: "one")[0], two = try scattered(["number": .number(800)], id: "two")[0]
    XCTAssertEqual(one.positions, two.positions, "the same settings give the same places")
    XCTAssertTrue(Set(one.names).isDisjoint(with: two.names))
  }

  func testAFaceKeepsItsName() throws {
    let grid = try grid()
    let all = try input(.copy, ["at": .text("faces")], grid).copied()[0].places
    let some = PolyPick(.face, (0..<grid.faceCount).map { $0 % 3 == 1 })
    let picked = try input(.copy, ["at": .text("faces")], grid, picks: ["only": some]).copied()[0].places
    XCTAssertEqual(all.count, 100)
    XCTAssertEqual(picked.count, 33, "faces 1, 4, … 97")
    assertSameWhereBoth(all, picked, atLeast: 33)
  }

  /// The number is from the code before copies had names: an FNV-1a hash over the bits of positions and turns.
  func testThePlacesAreWhatTheyWere() throws {
    var all = try scattered(["number": .number(700), "distance": .number(0.2), "tilt": .number(20), "secondShare": .number(1)], id: "x")
    all += try input(.copy, ["at": .text("faces")], grid(), id: "x").copied().map(\.places)
    XCTAssertEqual(all.map(\.count), [326, 374, 100])
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for places in all {
      for i in 0..<places.count {
        for v in [places.positions[i].x, places.positions[i].y, places.positions[i].z, places.turns[i].x, places.turns[i].y, places.turns[i].z, places.turns[i].w] {
          hash = (hash ^ UInt64(v.bitPattern)) &* 0x100_0000_01b3
        }
      }
    }
    XCTAssertEqual(hash, 8154186476937577336)
  }

  func testNamesInAFile() throws {
    let named = try scattered(["number": .number(50)])[0]
    let plain = CopyPlaces(positions: named.positions, turns: named.turns)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let written = try encoder.encode(named), without = try encoder.encode(plain)
    XCTAssertEqual(try JSONDecoder().decode(CopyPlaces.self, from: written).names, named.names)
    XCTAssertEqual(named, plain, "they stand at the same places")
    XCTAssertFalse(try XCTUnwrap(String(data: without, encoding: .utf8)).contains("names"))
    let leaving = JSONEncoder()
    leaving.outputFormatting = .sortedKeys
    leaving.userInfo[CopyPlaces.leavesNamesOut] = true
    XCTAssertEqual(try leaving.encode(named), without)
    // An old file: called by order.
    let old = try JSONDecoder().decode(CopyPlaces.self, from: without)
    XCTAssertEqual(old.names, [])
    XCTAssertEqual((0..<old.count).map(old.name), Array(0..<50))
    // Four bytes for one copy, little-endian; three are too few.
    let one = CopyPlaces(positions: [.zero], turns: [[0, 0, 0, 1]], names: [0x0403_0201])
    let text = try XCTUnwrap(String(data: encoder.encode(one), encoding: .utf8))
    XCTAssertTrue(text.contains(#""names":"AQIDBA==""#), text)
    let short = text.replacingOccurrences(of: "AQIDBA==", with: "AQID")
    XCTAssertThrowsError(try JSONDecoder().decode(CopyPlaces.self, from: Data(short.utf8)))
  }

  func testRenamedTwiceIsAsBefore() throws {
    let named = try scattered(["number": .number(50)])[0]
    let once = named.renamed(by: 0xdead_beef)
    XCTAssertEqual(once.names, named.names.map { $0 ^ 0xdead_beef })
    XCTAssertEqual(once.renamed(by: 0xdead_beef).names, named.names)
    var plain = CopyPlaces()
    for _ in 0..<3 { plain.add(.zero, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size: 1) }
    XCTAssertEqual(plain.renamed(by: 5).names, [5, 4, 7], "0, 1 and 2 with the bits of 5 turned over")
    XCTAssertEqual(plain.renamed(by: 5).positions, plain.positions)
  }
}
