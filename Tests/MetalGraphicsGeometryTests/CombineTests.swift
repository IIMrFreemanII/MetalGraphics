@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class CombineTests: XCTestCase {
  private let cube = box([0.5, 0.5, 0.5])

  /// A list with one step on a cube, that uses `other`.
  private func done(_ kind: OperationKind, _ settings: [String: WiredValue] = [:], _ mesh: PolyMesh? = nil, with other: PolyMesh? = nil) throws -> PolyMesh {
    try kind.perform(OperationInput(GeometryNode(id: "step", kind: kind, settings: settings), mesh ?? cube, other: other))
  }

  func testSubtractWithARoundedEdge() throws {
    let pin = try OperationKind.cylinder.perform(input(.cylinder, ["radius": .number(0.2), "height": .number(3)]))
    let sharp = try done(.subtract, with: pin), round = try done(.subtract, ["bevel": .number(0.05)], with: pin)
    try assertSolid(sharp, euler: 0)
    try assertSolid(round, euler: 0)
    XCTAssertLessThan(round.volume, sharp.volume)
    XCTAssertEqual(fault { _ = try self.done(.union) }, "Choose the other object.")
  }

  /// The lines that part a face with several holes do not get in the way of the rounding, and one hole's stops before the next one's.
  func testManyRoundedHolesInOneFace() throws {
    func plate(_ apart: Float, _ width: Double) throws -> (PolyMesh, [String]) {
      var plate = box([0.8, 0.1, 0.5]), notes = [String]()
      let pin = try OperationKind.cylinder.perform(input(.cylinder, ["radius": .number(0.065), "height": .number(1), "segments": .number(32)]))
      for (i, side) in [SIMD2<Float>(-1, -1), [1, -1], [1, 1], [-1, 1], [0, 0], [0.4, 0.1]].enumerated() {
        let node = GeometryNode(id: "hole\(i)", kind: .subtract, settings: ["with": .text("x"), "bevel": .number(width), "segments": .number(3)])
        let other = moved(pin, [side.x * apart, 0, side.y * 0.3])
        plate = try plate.combined(OperationInput(node, plate, other: other, note: { notes.append($0) }), .subtract)
        try assertSolid(plate, euler: 2 - 2 * (i + 1))
      }
      return (plate, notes)
    }
    let (round, none) = try plate(0.6, 0.015)
    XCTAssertEqual(none, [])
    let sharp = try plate(0.6, 0).0
    // Six holes, two rims each: what a quarter round in three straight pieces takes away.
    let rim = 2 * Double.pi * 0.0683 * (1 - 1.5 * sin(.pi / 6)) * 0.015 * 0.015
    XCTAssertEqual((sharp.volume - round.volume) / (12 * rim), 1, accuracy: 0.02)
    XCTAssertEqual(try plate(0.6, 0.06).1.isEmpty, false, "the last two are 0.24 apart, with 0.11 between them")
  }

  func testMergeLeavesBothAsTheyAre() throws {
    let out = try done(.merge, with: moved(cube, [0.2, 0, 0]))
    XCTAssertEqual(out.volume, 2, accuracy: 1e-6)
    XCTAssertEqual(out.pointCount, 16)
    try out.check()
  }

  func testClip() throws {
    let low = try done(.clip, ["at": .number(0.2)])
    try assertSolid(low)
    XCTAssertEqual(low.volume, 0.7, accuracy: 1e-6)
    XCTAssertEqual(low.faceCount, 6)
    XCTAssertEqual(try done(.clip, ["at": .number(0.2), "keep": .text("positive"), "axis": .text("x")]).volume, 0.3, accuracy: 1e-6)
    XCTAssertFalse(PolyTopology(try done(.clip, ["fill": .flag(false)])).isClosed)
    // A pipe: the cut is a ring.
    let pipe = try cube.boolean(.subtract, with: moved(box([0.2, 2, 0.2]), [0.1, 0, 0])).mesh
    let ring = try done(.clip, [:], pipe)
    try assertSolid(ring, euler: 0)
    XCTAssertEqual(ring.volume, 0.5 * (1 - 0.16), accuracy: 1e-6)
    // Through a row of points, and along a face.
    let fine = box([0.5, 0.5, 0.5], 2)
    XCTAssertEqual(try done(.clip, [:], fine).volume, 0.5, accuracy: 1e-6)
    try assertSolid(done(.clip, [:], fine))
    try assertSolid(done(.clip, ["at": .number(0.5)], fine))
    XCTAssertEqual(fault { _ = try self.done(.clip, ["at": .number(-1)]) }, "Nothing is left on this side.")
  }

  func testBlendFlowsTogether() throws {
    let ball = try OperationKind.sphere.perform(input(.sphere, ["radius": .number(0.5)]))
    let apart = moved(ball, [0.8, 0, 0])
    let sharp = try done(.blend, ["radius": .number(0), "cell": .number(0.02)], ball, with: apart)
    try assertSolid(sharp)
    let union = try ball.boolean(.union, with: apart).mesh
    XCTAssertEqual(sharp.volume / union.volume, 1, accuracy: 0.005)
    let soft = try done(.blend, ["radius": .number(0.3), "cell": .number(0.02)], ball, with: apart)
    try assertSolid(soft)
    XCTAssertGreaterThan(soft.volume, union.volume * 1.005)
    let far = soft.positions.filter { $0.x < -0.2 }.map { abs(simd_length($0) - 0.5) }.max()!
    XCTAssertLessThan(far, 0.003, "away from the seam nothing changes")
    XCTAssertEqual(fault { _ = try self.done(.blend, ["cell": .number(0.0001)], ball, with: apart) }, "The cells are too small for a shape of this size. Make them larger.")
    let time = try ContinuousClock().measure { _ = try done(.blend, ["radius": .number(0.2)], ball, with: apart) }
    print("triangles: blend at its standard", time)
  }

  /// The other object is part of what a result depends on.
  func testTheCookAsksForTheOther() throws {
    let cook = GeometryCook(), cube = cube
    var graph = GeometryGraph.list()
    let cut = try graph.insert(.subtract)
    try graph.set(cut, "with", .text("pin"))
    func result(_ key: String, _ by: Float) throws -> GeometryResult {
      try cook.cook(graph, startKey: "cube", other: { name in
        XCTAssertEqual(name, "pin")
        return OtherMesh(key: key) { moved(cube, [by, 0, 0]) }
      }, start: { cube })
    }
    let first = try result("a", 0.5)
    XCTAssertEqual(first.mesh.volume, 0.5, accuracy: 1e-6)
    XCTAssertEqual(try result("a", 0.5).worked, 0)
    let later = try result("b", 0.75)
    XCTAssertEqual(later.worked, 1)
    XCTAssertEqual(later.mesh.volume, 0.75, accuracy: 1e-6)
    XCTAssertEqual(fault { _ = try cook.cook(graph, startKey: "cube", start: { cube }) }, "Subtract: No other object can be used here.")
    var empty = graph
    try empty.set(cut, "with", .text(""))
    XCTAssertEqual(fault { _ = try cook.cook(empty, startKey: "cube", start: { cube }) }, "Subtract: Choose the other object.")
  }

  func testTheCookPassesOnWhatAStepSays() throws {
    let cube = cube
    var graph = GeometryGraph.list()
    let bevel = try graph.insert(.bevel)
    try graph.set(bevel, "width", .number(4))
    let result = try GeometryCook().cook(graph, start: { cube })
    XCTAssertEqual(result.steps[bevel]?.note, "Stops at 0.5 m, before edges cross.")
  }

  func testOutline() throws {
    XCTAssertEqual(PolyOutline(cube).lines(from: [3, 4, 5]).count, 12)
    let pin = PolyOutline(try OperationKind.cylinder.perform(input(.cylinder)))
    let lines = pin.lines(from: [0, 0, 5])
    XCTAssertEqual(lines.count, 4, "two circles and two sides")
    XCTAssertEqual(lines.count { $0.first == $0.last }, 2)
    let ball = PolyOutline(try OperationKind.sphere.perform(input(.sphere))).lines(from: [1, 2, 3], isDirection: true)
    XCTAssertEqual(ball.count, 1)
    XCTAssertEqual(ball[0].first, ball[0].last)
  }

  func testAnOpenEndSaysWhere() throws {
    let open = cube.only([0, 1, 2, 3, 4])
    do {
      _ = try done(.subtract, with: open)
      XCTFail("no error")
    } catch let fault as GeometryFault {
      XCTAssertEqual(fault.open.count, 8)
      XCTAssertTrue(fault.isOther)
    }
  }
}
