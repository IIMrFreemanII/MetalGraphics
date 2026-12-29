import MetalGraphicsNodes
import XCTest
import simd

@testable import MetalGraphicsGeometry

final class ScatterTests: XCTestCase {
  private func model(_ key: String = "stone", height: Float = 1, faces: OperationKind = .cube) throws -> CopyModel {
    let mesh = try PolyMesh.made(faces).placed(by: simd_float4x4(diagonal: [1, height, 1, 1]))
    return CopyModel(key: key, turn: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)) { mesh }
  }

  private func input(_ kind: OperationKind, _ settings: [String: WiredValue], _ mesh: PolyMesh, picks: [String: PolyPick] = [:], frame: GeometryFrame = GeometryFrame(),
                     models: [String: CopyModel]? = nil, note: @escaping (String) -> Void = { _ in }) throws -> OperationInput {
    let node = GeometryNode(id: kind.rawValue, kind: kind, settings: ["with": .text("a"), "second": .text("b"), "third": .text("c")].filter { kind.others.contains($0.key) }
      .merging(settings) { $1 })
    return OperationInput(node, mesh, picks: picks, models: try models ?? ["with": model()], frame: frame, note: note)
  }

  private func grid(_ columns: Int = 10, _ size: Float = 10) throws -> PolyMesh {
    try .made(.grid, ["width": .number(Double(size)), "depth": .number(Double(size)), "columns": .number(Double(columns)), "rows": .number(Double(columns))])
  }

  private func fault(_ body: () throws -> Void) -> String {
    do { try body() } catch { return (error as? StepFault)?.errorDescription ?? (error as? GeometryFault)?.message ?? "\(error)" }
    return "no error"
  }

  func testTheNumberIsExactAndTheSameEveryTime() throws {
    let grid = try grid()
    for number in [0, 1, 200, 12_345] {
      let made = try input(.scatter, ["number": .number(Double(number))], grid).scattered()
      XCTAssertEqual(made.reduce(0) { $0 + $1.places.count }, number)
      XCTAssertEqual(made, try input(.scatter, ["number": .number(Double(number))], grid).scattered())
      XCTAssertTrue(made.allSatisfy(\.places.isFinite))
    }
    // By density, in metres however the object is scaled.
    let scaled = GeometryFrame(scale: [2, 1, 3])
    XCTAssertEqual(try input(.scatter, ["by": .text("density"), "density": .number(5)], grid, frame: scaled).scattered()[0].places.count, 3000)
    let few = try input(.scatter, ["number": .number(100)], grid).scattered()[0].places
    let more = try input(.scatter, ["number": .number(150)], grid).scattered()[0].places
    XCTAssertEqual(few.positions, Array(more.positions.prefix(100)), "more only adds")
    XCTAssertEqual(few.turns, Array(more.turns.prefix(100)))
    XCTAssertNotEqual(few, try input(.scatter, ["number": .number(100), "seed": .number(1)], grid).scattered()[0].places)
  }

  /// Chi-squared over fields of one area, though the faces are of very different size.
  func testEvenByArea() throws {
    var mesh = try grid(4)
    for i in mesh.positions.indices where abs(mesh.positions[i].x) < 3 { mesh.positions[i].x = mesh.positions[i].x * 1.9 + 0.1 }
    for seed in 0..<5 {
      let places = try input(.scatter, ["number": .number(40_000), "seed": .number(Double(seed))], mesh).scattered()[0].places
      var fields = [Double](repeating: 0, count: 100)
      for p in places.positions { fields[min(9, Int(p.x + 5)) + 10 * min(9, Int(p.z + 5))] += 1 }
      let chi = fields.reduce(0) { $0 + ($1 - 400) * ($1 - 400) / 400 }
      XCTAssertLessThan(chi, 134.6, "99 degrees of freedom, 1 %")
      XCTAssertGreaterThan(chi, 60, "and not placed in rows")
    }
  }

  func testLeastDistance() throws {
    var said: String?
    let grid = try grid()
    let settings: [String: WiredValue] = ["number": .number(2000), "distance": .number(0.15)]
    let places = try input(.scatter, settings, grid, note: { said = $0 }).scattered()[0].places
    XCTAssertEqual(places.count, 2000)
    XCTAssertNil(said)
    func least(_ p: [SIMD3<Float>]) -> Float {
      var least = Float.infinity
      for i in p.indices { for j in p.indices where j > i { least = min(least, distance(p[i], p[j])) } }
      return least
    }
    // The foot of a cube is half its height under it.
    let feet = places.positions.indices.map { places.positions[$0] - [0, 0.5 * places.size($0), 0] }
    XCTAssertGreaterThanOrEqual(least(feet), 0.15 - 1e-5)
    // Too many for the room there is.
    let full = try input(.scatter, ["number": .number(1_000_000), "distance": .number(0.5)], grid, note: { said = $0 }).scattered()[0].places
    XCTAssertGreaterThan(full.count, 250)
    XCTAssertLessThan(full.count, 462, "as many as could ever lie there")
    XCTAssertEqual(said, "Room for \(full.count) of 1,000,000 at this distance.")
  }

  func testOnlyOnThePickAndByShare() throws {
    let grid = try grid()
    let left = PolyPick(.face, (0..<grid.faceCount).map { grid.center($0).x < -2 })
    let made = try input(.scatter, ["number": .number(3000), "share": .number(1), "secondShare": .number(2), "thirdShare": .number(0)], grid, picks: ["only": left],
                         models: ["with": model("a"), "second": model("b"), "third": model("c")]).scattered()
    XCTAssertEqual(made.map(\.of), ["a", "b"])
    XCTAssertEqual(made.reduce(0) { $0 + $1.places.count }, 3000)
    XCTAssertEqual(Double(made[1].places.count) / 3000, 2.0 / 3, accuracy: 0.03)
    XCTAssertTrue(made.allSatisfy { $0.places.positions.allSatisfy { $0.x <= -2 + 1e-5 } })
    XCTAssertEqual(fault { _ = try self.input(.scatter, [:], grid, picks: ["only": PolyPick(.face, Array(repeating: false, count: grid.faceCount))]).scattered() },
                   "The pick has no faces.")
  }

  func testTheyStandOnTheSurface() throws {
    let slope = try grid().placed(by: simd_float4x4(simd_quatf(angle: 0.5, axis: [0, 0, 1])))
    let normal = simd_quatf(angle: 0.5, axis: [0, 0, 1]).act([0, 1, 0]), stone = try model(height: 2)
    for (align, up) in [(1.0, normal), (0, [0, 1, 0])] as [(Double, SIMD3<Float>)] {
      let places = try input(.scatter, ["align": .number(align)], slope, models: ["with": stone]).scattered()[0].places
      for i in 0..<places.count {
        XCTAssertLessThan(distance(places.turn(i).act([0, 1, 0]), up), 1e-4)
        let m = places.matrix(i), foot = m * SIMD4<Float>(0, -1, 0, 1)
        XCTAssertEqual(dot(SIMD3(foot.x, foot.y, foot.z), normal), 0, accuracy: 2e-5, "the foot is on the slope")
        XCTAssertGreaterThanOrEqual(places.size(i), 0.7 - 1e-5)
        XCTAssertLessThanOrEqual(places.size(i), 1.3 + 1e-5)
      }
    }
    // An object that is turned itself: upright is what the scene calls upright.
    let turn = simd_quatf(angle: 1, axis: normalize([1, 0.2, 0.3]))
    let turned = try input(.scatter, ["align": .number(0)], slope, frame: GeometryFrame(turn: turn)).scattered()[0].places
    for i in 0..<turned.count { XCTAssertLessThan(distance(turn.act(turned.turn(i).act([0, 1, 0])), [0, 1, 0]), 1e-4) }
    // A mirrored one has its outside outside still.
    let mirrored = try input(.scatter, [:], try grid(), frame: GeometryFrame(scale: [-1, 1, 1])).scattered()[0].places
    XCTAssertGreaterThan(mirrored.turn(0).act([0, 1, 0]).y, 0.99)
    let half = try input(.scatter, ["sink": .number(0.5), "smallest": .number(1), "largest": .number(1)], try grid()).scattered()[0].places
    XCTAssertEqual(half.positions[0].y, 0, accuracy: 1e-5)
    let leaning = try input(.scatter, ["tilt": .number(20)], try grid()).scattered()[0].places
    let leans = (0..<leaning.count).map { acos(min(1, leaning.turn($0).act([0, 1, 0]).y)) * 180 / .pi }
    XCTAssertLessThan(leans.max()!, 20.1)
    XCTAssertGreaterThan(leans.max()!, 15)
  }

  func testOneAtEachPlace() throws {
    let cube = try PolyMesh.made(.cube)
    for (at, count, far) in [("points", 8, 0.75 as Float), ("edges", 12, 0.5), ("faces", 6, 0.25)] {
      let places = try input(.copy, ["at": .text(at), "sink": .number(0.5)], cube).copied()[0].places
      XCTAssertEqual(places.count, count)
      for (i, p) in places.positions.enumerated() {
        XCTAssertEqual(length_squared(p), far, accuracy: 1e-5)
        XCTAssertLessThan(distance(places.turn(i).act([0, 1, 0]), normalize(p)), 1e-3, "straight out")
        XCTAssertEqual(places.size(i), 1, accuracy: 1e-5)
      }
      if at == "edges" {
        for i in 0..<count { XCTAssertEqual(simd_abs(places.turn(i).act([1, 0, 0])).max(), 1, accuracy: 1e-4, "along the edge") }
      }
    }
    let top = PolyPick(.face, (0..<6).map { cube.center($0).y > 0.4 })
    XCTAssertEqual(try input(.copy, [:], cube, picks: ["only": top]).copied()[0].places.count, 4)
  }

  func testWhatIsTooMuch() throws {
    let grid = try grid()
    XCTAssertTrue(fault { _ = try self.input(.scatter, ["by": .text("density"), "density": .number(1_000_000)], grid).scattered() }
      .hasSuffix("copies; the most is 1,000,000."))
    // Each copy brings what stands on it.
    let tree = CopyModel(key: "tree", turn: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), extent: { CopyExtent(low: [0, -1, 0], high: [1, 1, 1], things: 1001) })
    XCTAssertEqual(fault { _ = try self.input(.scatter, ["number": .number(1000)], grid, models: ["with": tree]).scattered() },
                   "That would be 1,001,000 things with those that stand on the copies; the most is 1,000,000.")
    XCTAssertEqual(try input(.scatter, ["number": .number(999)], grid, models: ["with": tree]).scattered()[0].places.count, 999)
    XCTAssertEqual(fault { _ = try self.input(.scatter, ["share": .number(0)], grid).scattered() }, "Every share is 0.")
  }

  func testTheCookKeepsCopies() throws {
    let cook = GeometryCook(), ground = try grid()
    var graph = GeometryGraph.list()
    let step = try graph.insert(.scatter)
    XCTAssertEqual(fault { _ = try cook.cook(graph, start: { ground }) }, "Scatter: Choose the object to copy.")
    try graph.set(step, "with", .text("stone"))
    func result(_ key: String = "a", _ frame: GeometryFrame = GeometryFrame()) throws -> GeometryResult {
      try cook.cook(graph, startKey: "ground", model: { _ in try self.model(key) }, frame: frame, start: { ground })
    }
    let first = try result()
    XCTAssertEqual(first.copies.map(\.places.count), [200])
    XCTAssertEqual(first.mesh, ground)
    XCTAssertEqual(try result().worked, 0)
    XCTAssertEqual(try result().copies, first.copies)
    XCTAssertEqual(try result("b").worked, 1)
    XCTAssertEqual(try result("a", GeometryFrame(scale: [1, 1, 2])).worked, 1)
    // Two steps add up, and what comes after moves none.
    let more = try graph.insert(.copy)
    try graph.set(more, "with", .text("pin"))
    let bend = try graph.insert(.transform)
    let both = try result()
    XCTAssertEqual(both.copies.map(\.of), ["stone", "pin"])
    XCTAssertEqual(both.steps[bend]?.note, "Copies stay where they were. Put this before what sets them.")
    try graph.turn(step, on: false)
    XCTAssertEqual(try result().copies.map(\.of), ["pin"])
    XCTAssertEqual(fault { _ = try cook.cook(graph, start: { ground }) }, "Copy: No other object can be used here.")
  }

  func testPlacesAreKeptInAFile() throws {
    let places = try input(.scatter, ["number": .number(500)], try grid()).scattered()[0].places
    let data = try JSONEncoder().encode(places)
    XCTAssertEqual(try JSONDecoder().decode(CopyPlaces.self, from: data), places)
    XCTAssertLessThan(data.count, 500 * 45)
    XCTAssertThrowsError(try JSONDecoder().decode(CopyPlaces.self, from: Data(#"{"count":2,"data":"AAAA"}"#.utf8)))
  }

  func testTime() throws {
    let hill = try grid(200, 100)
    for settings in [["number": .number(100_000)], ["number": .number(100_000), "distance": .number(0.2)]] as [[String: WiredValue]] {
      var made: [PlacedCopies] = []
      let time = try ContinuousClock().measure { made = try input(.scatter, settings, hill).scattered() }
      print("scatter: \(made[0].places.count) copies", settings["distance"] == nil ? "anywhere" : "apart", time)
    }
  }
}
