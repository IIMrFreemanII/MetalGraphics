@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class MeshPiecesTests: XCTestCase {
  private func pieces(_ mesh: PolyMesh) -> MeshPieces {
    let drawn = mesh.drawn()
    return MeshPieces(positions: drawn.positions, indices: drawn.indices)
  }

  /// Bricks of 2 × 1 × 1 in rows that lie right against each other, every other row moved by half a brick.
  private func wall(_ long: Int, _ high: Int) -> DrawnMesh {
    let brick = box([1, 0.5, 0.5]).drawn()
    var out = DrawnMesh()
    for y in 0..<high { for x in 0..<long {
      let at = SIMD3<Float>(2 * Float(x) + (y % 2 == 0 ? 0 : 1), Float(y), 0), first = UInt32(out.positions.count)
      out.positions += brick.positions.map { $0 + at }
      out.indices += brick.indices.map { $0 + first }
    } }
    return out
  }

  func testABoxIsOneThing() {
    let all = pieces(box([1, 2, 3], 3))
    XCTAssertEqual(all.count, 1)
    XCTAssertEqual(all.list[0].positions.count, 56)
    XCTAssertEqual(all.list[0].volume, 48, accuracy: 1e-3)
    XCTAssertEqual(Set(all.ofVertex), [0])
    XCTAssertTrue(all.doubled.isEmpty)
    XCTAssertEqual(MeshPieces(positions: [], indices: []).count, 0)
  }

  func testBricksWithTheSameCornersStayApart() {
    let drawn = wall(6, 5), all = MeshPieces(positions: drawn.positions, indices: drawn.indices)
    XCTAssertEqual(all.count, 30)
    XCTAssertTrue(all.doubled.isEmpty)
    XCTAssertEqual(all.indices, drawn.indices)
    for (k, piece) in all.list.enumerated() {
      XCTAssertEqual(piece.volume, 2, accuracy: 1e-4)
      XCTAssertEqual(piece.positions.count, 8)
      XCTAssertEqual(piece.indices.count, 36)
      let box = piece.box
      XCTAssertEqual(box?.half, [1, 0.5, 0.5])
      XCTAssertEqual(box?.middle, [2 * Float(k % 6) + (k / 6 % 2 == 0 ? 0 : 1), Float(k / 6), 0])
      XCTAssertEqual(box?.turn.vector, [0, 0, 0, 1])
    }
    // In the order in which they were put there.
    XCTAssertEqual(all.ofVertex, (0..<UInt32(30)).flatMap { Array(repeating: $0, count: drawn.positions.count / 30) })
  }

  func testCornersThatWereJoinedAreDoubled() {
    let drawn = wall(3, 3)
    // The same bricks with every place there once: a vertex is in up to four of them.
    var number = [SIMD3<Float>: UInt32](), positions = [SIMD3<Float>]()
    let indices = drawn.indices.map { i -> UInt32 in
      let p = drawn.positions[Int(i)] + 0
      if let old = number[p] { return old }
      number[p] = UInt32(positions.count)
      positions.append(p)
      return number[p]!
    }
    let all = MeshPieces(positions: positions, indices: indices)
    XCTAssertEqual(all.count, 9)
    XCTAssertEqual(positions.count + all.doubled.count, 72)
    let places = positions + all.doubled.map { positions[Int($0)] }
    XCTAssertEqual(all.ofVertex.count, places.count)
    XCTAssertEqual(all.indices.map { places[Int($0)] }, indices.map { positions[Int($0)] })
    for f in 0..<all.indices.count / 3 { XCTAssertEqual(Set((0..<3).map { all.ofVertex[Int(all.indices[3 * f + $0])] }).count, 1) }
    XCTAssertEqual(all.list.map(\.volume).reduce(0, +), 18, accuracy: 1e-3)
  }

  func testTwoBoxesThatTouchAtALineAreTwo() {
    var both = box().drawn()
    let other = box().drawn(), first = UInt32(both.positions.count)
    both.positions += other.positions.map { $0 + [2, 2, 0] }
    both.indices += other.indices.map { $0 + first }
    XCTAssertEqual(MeshPieces(positions: both.positions, indices: both.indices).list.map(\.volume), [8, 8])
  }

  func testBrokenThings() throws {
    let whole = box([1, 1, 1], 2)
    let broken = try whole.fractured(input(.fracture, ["pieces": .number(24)], whole))
    let all = pieces(broken)
    XCTAssertEqual(all.count, broken.pieceCount)
    XCTAssertEqual(all.list.map(\.volume).reduce(0, +), 8, accuracy: 1e-3)
    XCTAssertTrue(all.list.allSatisfy { $0.volume > 0 })
    // The same pieces as those that Fracture numbers.
    let known = broken.pieces().map { Float($0.volume) }.sorted(), found = all.list.map(\.volume).sorted()
    for (a, b) in zip(known, found) { XCTAssertEqual(a, b, accuracy: 1e-4) }
  }

  func testRoughWallsKeepThePiecesApart() throws {
    for (whole, rough) in [(box([2, 1.5, 0.1]), 0.0), (box([2, 1.5, 0.1]), 0.3), (box([1, 1, 1], 2), 1.0)] {
      let broken = try whole.fractured(input(.fracture, ["pieces": .number(80), "rough": .number(rough), "seed": .number(3)], whole))
      let drawn = broken.drawn(), all = MeshPieces(positions: drawn.positions, indices: drawn.indices), numbers = broken.columns[PolyMesh.piece]!.values
      XCTAssertEqual(all.count, broken.pieceCount)
      // Every triangle is in the piece that Fracture put it in.
      var found = [Float: Set<UInt32>](), t = 0
      for f in 0..<broken.faceCount { for _ in 0..<broken.face(f).count - 2 {
        found[numbers[f], default: []].insert(all.ofVertex[Int(all.indices[3 * t])])
        t += 1
      } }
      XCTAssertTrue(found.values.allSatisfy { $0.count == 1 })
    }
  }

  func testAHollowThingIsOne() {
    var shell = box([1, 1, 1]).drawn()
    let inner = box([0.5, 0.5, 0.5]).drawn(), first = UInt32(shell.positions.count)
    shell.positions += inner.positions
    for f in 0..<inner.indices.count / 3 { shell.indices += [inner.indices[3 * f] + first, inner.indices[3 * f + 2] + first, inner.indices[3 * f + 1] + first] }
    let all = MeshPieces(positions: shell.positions, indices: shell.indices)
    XCTAssertEqual(all.list.map(\.volume), [7])
    XCTAssertNil(all.list[0].box)
  }

  func testAnOpenSheetIsOne() {
    let all = pieces(sheet(4))
    XCTAssertEqual(all.count, 1)
    XCTAssertEqual(all.list[0].volume, 0)
    XCTAssertNil(all.list[0].box)
  }

  func testTurnedBoxesAreKnown() throws {
    let turn = simd_quatf(angle: 0.7, axis: normalize([1, 2, 3])), half = SIMD3<Float>(0.3, 0.1, 0.2)
    var mesh = box(half, 2)
    mesh.positions = mesh.positions.map { turn.act($0) + [4, 5, 6] }
    let piece = pieces(mesh).list[0], found = try XCTUnwrap(piece.box)
    XCTAssertLessThan(simd_distance(found.middle, [4, 5, 6]), 1e-5)
    let sides = [found.half.x, found.half.y, found.half.z].sorted(), wanted: [Float] = [0.1, 0.2, 0.3]
    for (a, b) in zip(sides, wanted) { XCTAssertEqual(a, b, accuracy: 1e-5) }
    // Every corner of the one is a corner of the other.
    for k in 0..<8 {
      let sign = SIMD3<Float>(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1), corner = found.middle + found.turn.act(sign * found.half)
      XCTAssertLessThan(mesh.positions.map { simd_distance($0, corner) }.min()!, 1e-5)
    }
    // As large as a box, but none.
    var wedge = box()
    for i in wedge.positions.indices where wedge.positions[i].y > 0 { wedge.positions[i].x += 0.4 }
    XCTAssertNil(pieces(wedge).list[0].box)
  }

  func testManyBricksAreQuick() {
    let drawn = wall(100, 100), start = ContinuousClock.now
    let all = MeshPieces(positions: drawn.positions, indices: drawn.indices)
    print("10,000 bricks", ContinuousClock.now - start)
    XCTAssertEqual(all.count, 10_000)
  }
}
