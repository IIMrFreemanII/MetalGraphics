@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

final class CurveTests: XCTestCase {
  private func curve(_ places: [SIMD3<Double>], closed: Bool = false, smooth: Bool = false, segments: Int = 12, id: String = "curve") throws -> PolyMesh {
    try PolyMesh.curve(input(.curve, ["points": .numbers(places.flatMap { [$0.x, $0.y, $0.z] }), "closed": .flag(closed), "way": .text(smooth ? "smooth" : "straight"), "segments": .number(Double(segments))], id: id))
  }
  private func ring(_ radius: Double, _ y: Double, _ n: Int = 24, id: String = "ring") throws -> PolyMesh {
    try curve((0..<n).map { let a = Double($0) / Double(n) * 2 * .pi; return [cos(a) * radius, y, -sin(a) * radius] }, closed: true, id: id)
  }
  private func input2(_ kind: OperationKind, _ settings: [String: WiredValue] = [:], _ mesh: PolyMesh, other: PolyMesh? = nil, note: @escaping (String) -> Void = { _ in }) -> OperationInput {
    OperationInput(GeometryNode(id: kind.rawValue, kind: kind, settings: settings), mesh, other: other, note: note)
  }

  func testACurveGoesThroughItsPoints() throws {
    let places: [SIMD3<Double>] = [[0, 0, 0], [1, 1, 0], [2, 0, 1], [3, 0, 0]]
    let line = try curve(places, smooth: true, segments: 10)
    try line.check()
    XCTAssertTrue(line.isCurve)
    XCTAssertEqual(line.pointCount, 31)
    for (i, p) in places.enumerated() { XCTAssertLessThan(simd_distance(SIMD3<Double>(line.positions[i * 10]), p), 1e-6) }
    XCTAssertEqual(try curve(places, closed: true, smooth: true, segments: 10).pointCount, 40)
    XCTAssertEqual(try curve(places).pointCount, 4)
    // A point more leaves the identities of those before it.
    let longer = try curve(places + [[4, 0, 0]], smooth: true, segments: 10)
    XCTAssertEqual(Array(longer.pointIDs[..<31]), line.pointIDs)
    XCTAssertNotNil(fault { _ = try self.curve([[0, 0, 0], [1, 0, 0]], closed: true) })
  }

  func testPointsAreChecked() throws {
    var graph = GeometryGraph.list()
    try graph.start(from: .curve)
    let id = try XCTUnwrap(graph.rows.first?.id)
    try graph.set(id, "points", .numbers([0, 0, 0, 1, 0, 0]))
    XCTAssertEqual(fault { try graph.set(id, "points", .numbers([0, 0, 0, 1])) }, "\"Points\" takes x, y and z of 2 to 1000 points, −10000 to 10000 m.")
    XCTAssertNotNil(fault { try graph.set(id, "points", .vector([0, 0, 0])) })
  }

  func testATubeAlongALine() throws {
    let line = try curve([[0, 0, 0], [0, 2, 0]]), tube = try line.swept(input(.sweep, ["radius": .number(0.5), "sides": .number(64)], line))
    try assertSolid(tube)
    XCTAssertEqual(tube.volume, .pi * 0.25 * 2, accuracy: 0.005)
    XCTAssertEqual([tube.pointCount, tube.faceCount], [128, 66])
    let uv = try XCTUnwrap(tube.columns[PolyMesh.uv])
    XCTAssertEqual(uv.count, tube.corners.count)
    let open = try line.swept(input(.sweep, ["caps": .flag(false)], line))
    XCTAssertFalse(PolyTopology(open).isClosed)
  }

  func testACableBendsWithoutTurning() throws {
    let line = try curve([[-1, 0, 0], [-0.3, 0.5, 0.4], [0.3, 0, -0.5], [1, 0.5, 0]], smooth: true, segments: 24)
    let cable = try line.swept(input(.sweep, ["radius": .number(0.04), "sides": .number(12)], line))
    try assertSolid(cable)
    // Every ring is as far from the line as the radius says, and the rows of points do not wind around it.
    for i in 0..<line.pointCount { for k in 0..<12 {
      let far = simd_distance(cable.positions[i * 12 + k], line.positions[i])
      XCTAssertEqual(far, 0.04, accuracy: 0.001)
    } }
    for i in 0..<line.pointCount - 1 {
      let a = cable.positions[i * 12] - line.positions[i], b = cable.positions[i * 12 + 12] - line.positions[i + 1]
      XCTAssertGreaterThan(dot(normalize(a), normalize(b)), 0.9)
    }
  }

  func testCornersAreMitred() throws {
    let line = try curve([[0, 0, 0], [1, 0, 0], [1, 1, 0]])
    let bar = try line.swept(input(.sweep, ["profile": .text("box"), "width": .number(0.2), "height": .number(0.2)], line))
    try assertSolid(bar)
    XCTAssertEqual(bar.volume, 2 * 0.04, accuracy: 1e-5, "as much as two bars that meet at 45°")
    XCTAssertEqual(bar.bounds.max.x, 1.1, accuracy: 1e-5)
    XCTAssertEqual(PolyTopology(bar).edges.count, 12 + 8)
    XCTAssertEqual(bar.columns[PolyMesh.hard]!.values.filter { $0 > 0 }.count, 20, "every edge of it shows")
  }

  func testAClosedCurveMeetsItself() throws {
    var notes = [String]()
    let line = try ring(1, 0, 48)
    let torus = try line.swept(input2(.sweep, ["radius": .number(0.2), "sides": .number(32)], line))
    try assertSolid(torus, euler: 0)
    XCTAssertEqual(torus.volume, 2 * .pi * .pi * 0.04, accuracy: 0.02)
    let twisted = try line.swept(input2(.sweep, ["profile": .text("box"), "twist": .number(100)], line, note: { notes.append($0) }))
    try assertSolid(twisted, euler: 0)
    XCTAssertEqual(notes, ["Twist is 180°, so that the ends meet."])
    // One that leaves its plane comes back turned by some angle: that is spread out too.
    let bent = try curve([[1, 0, 0], [0, 0.6, 1], [-1, 0, 0], [0, -0.3, -1]], closed: true, smooth: true)
    let tube = try bent.swept(input2(.sweep, ["profile": .text("box")], bent))
    try assertSolid(tube, euler: 0)
    for i in 0..<bent.pointCount { for k in 0..<4 {
      let a = tube.positions[i * 4 + k] - bent.positions[i], b = tube.positions[(i + 1) % bent.pointCount * 4 + k] - bent.positions[(i + 1) % bent.pointCount]
      XCTAssertGreaterThan(dot(normalize(a), normalize(b)), 0.8, "point \(i)")
    } }
  }

  func testAProfileOfOnesOwnAndItsSize() throws {
    let line = try curve([[0, 0, 0], [0, 0, 1], [0, 0, 2]]), star = try curve([[-0.1, 0, -0.1], [0.1, 0, -0.1], [0, 0, 0.1]], closed: true, id: "star")
    let out = try line.swept(input2(.sweep, ["profile": .text("own"), "scale": .number(2), "end": .number(0.5)], line, other: star))
    try assertSolid(out)
    XCTAssertEqual(out.pointCount, 9)
    XCTAssertEqual(out.bounds.max.x - out.bounds.min.x, 0.4, accuracy: 1e-5)
    let far = out.positions.filter { $0.z > 1.9 }.map(\.x)
    XCTAssertEqual(far.max()! - far.min()!, 0.2, accuracy: 1e-5)
    // An open profile gives a ribbon.
    let ribbon = try line.swept(input2(.sweep, ["profile": .text("own")], line, other: try curve([[-0.1, 0, 0], [0.1, 0, 0]], id: "p")))
    XCTAssertEqual(ribbon.faceCount, 2)
    XCTAssertNotNil(fault { _ = try line.swept(self.input2(.sweep, ["profile": .text("own")], line, other: box())) })
  }

  func testTightTurnsAreSaid() throws {
    var note = ""
    let line = try curve([[0, 0, 0], [1, 0, 0], [1, 0.05, 0], [0, 0.05, 0]])
    _ = try line.swept(input2(.sweep, ["radius": .number(0.2)], line, note: { note = $0 }))
    XCTAssertEqual(note, "The curve turns more tightly than the profile is wide: it folds there.")
  }

  func testPickedEdgesAreACurve() throws {
    let cube = box(), topology = PolyTopology(cube)
    let top = PolyPick(.edge, topology.edges.map { cube.positions[Int($0.x)].y > 0 && cube.positions[Int($0.y)].y > 0 })
    let x = OperationInput(GeometryNode(id: "s", kind: .sweep, settings: ["radius": .number(0.1)]), cube, picks: ["only": top])
    let out = try cube.swept(x)
    try out.check()
    XCTAssertEqual(PolyTopology(out).euler(out), 2 + 0, "the box and a ring on it")
    XCTAssertGreaterThan(out.faceCount, 6)
  }

  func testRevolving() throws {
    // A half circle gives a ball, with one point at either end.
    let arc = try curve((0...32).map { let a = Double($0) / 32 * .pi; return [sin(a), -cos(a), 0] })
    let ball = try arc.revolved(input(.revolve, ["segments": .number(64)], arc))
    try assertSolid(ball)
    XCTAssertEqual(ball.volume, 4 / 3 * .pi, accuracy: 0.05)
    XCTAssertEqual(ball.pointCount, 31 * 64 + 2)
    // An open line away from the axis: caps close it, a part of the way round has two ends.
    let line = try curve([[1, 0, 0], [1, 1, 0]])
    let drum = try line.revolved(input(.revolve, ["segments": .number(64)], line))
    try assertSolid(drum)
    XCTAssertEqual(drum.volume, .pi, accuracy: 0.01)
    for angle in [90.0, -90, 270] {
      let slice = try line.revolved(input(.revolve, ["segments": .number(48), "angle": .number(angle)], line))
      try assertSolid(slice)
      XCTAssertEqual(slice.volume, Double.pi * abs(angle) / 360, accuracy: 0.02)
    }
    // Drawn downwards, and a closed one beside the axis.
    try assertSolid(curve([[1, 1, 0], [1, 0, 0]]).revolved(input(.revolve, [:], curve([[1, 1, 0], [1, 0, 0]]))))
    for places in [[[1, 0, 0], [2, 0, 0], [2, 1, 0], [1, 1, 0]], [[1, 1, 0], [2, 1, 0], [2, 0, 0], [1, 0, 0]]] as [[SIMD3<Double>]] {
      let loop = try curve(places, closed: true)
      let tyre = try loop.revolved(input(.revolve, ["segments": .number(64)], loop))
      try assertSolid(tyre, euler: 0)
      XCTAssertEqual(tyre.volume, 3 * .pi, accuracy: 0.02)
      try assertSolid(loop.revolved(input(.revolve, ["angle": .number(120)], loop)))
    }
    let vase = try line.revolved(input(.revolve, ["caps": .flag(false)], line))
    XCTAssertFalse(PolyTopology(vase).isClosed)
    let axis = try curve([[0, 0, 0], [0, 1, 0]])
    XCTAssertEqual(fault { _ = try axis.revolved(input(.revolve, [:], axis)) }, "The curve lies on the axis: there is nothing to turn.")
  }

  func testLofting() throws {
    let low = try ring(1, 0), high = try ring(1, 2, id: "high")
    let drum = try low.lofted(input2(.loft, ["with": .text("high")], low, other: high))
    try assertSolid(drum)
    XCTAssertEqual(drum.volume, 2 * .pi, accuracy: 0.1)
    // A square to a circle, drawn the other way round and from another point.
    let square = try curve([[1, 2, 1], [1, 2, -1], [-1, 2, -1], [-1, 2, 1]].reversed(), closed: true, id: "square")
    let shape = try low.lofted(input2(.loft, ["with": .text("square"), "segments": .number(4)], low, other: square))
    try assertSolid(shape)
    XCTAssertEqual(shape.pointCount, 5 * 24)
    for corner in square.positions { XCTAssertTrue(shape.positions.contains { distance($0, corner) < 1e-5 }, "its corners stay") }
    // Three of them, round through the middle one.
    let three = try low.beside(ring(2, 1, id: "b")).beside(ring(1, 2, id: "c"))
    XCTAssertEqual(three.lines.count, 3)
    let barrel = try three.lofted(input(.loft, [:], three))
    try assertSolid(barrel)
    XCTAssertEqual(barrel.bounds.max.x, 2, accuracy: 0.02)
    let cone = try three.lofted(input(.loft, ["way": .text("straight")], three))
    XCTAssertGreaterThan(barrel.volume, cone.volume)
    try assertSolid(three.lofted(input(.loft, ["loop": .flag(true)], three)), euler: 0)
    // Open ones give a sheet.
    let a = try curve([[0, 0, 0], [1, 0, 0]]), b = try curve([[1, 0, 1], [0, 0, 1]], id: "b")
    let sheet = try a.lofted(input2(.loft, ["with": .text("b"), "segments": .number(2)], a, other: b))
    XCTAssertEqual(sheet.faceCount, 2)
    XCTAssertEqual(fault { _ = try low.lofted(input(.loft, [:], low)) }, "Loft needs two curves. Choose another object with a curve, or put Array or Merge before it.")
    XCTAssertEqual(fault { _ = try low.lofted(self.input2(.loft, ["with": .text("b")], low, other: a)) }, "Loft needs curves that are all closed or all open.")
  }

  func testFillingACurve() throws {
    let outer = try curve([[-1, 0, -1], [1, 0, -1], [1, 0, 1], [-1, 0, 1]], closed: true), hole = try curve([[-0.5, 0, -0.5], [0.5, 0, -0.5], [0, 0, 0.5]], closed: true, id: "hole")
    let one = try outer.filled(input(.fill, [:], outer))
    XCTAssertEqual(one.faceCount, 1)
    XCTAssertGreaterThan(one.areaVector(0).y, 0, "up")
    let both = outer.beside(hole), plate = try both.filled(input(.fill, [:], both))
    try plate.check()
    XCTAssertEqual((0..<plate.faceCount).reduce(0) { $0 + plate.areaVector($1).y / 2 }, 4 - 0.5, accuracy: 1e-5)
    let open = try curve([[0, 0, 0], [1, 0, 0]])
    XCTAssertEqual(fault { _ = try open.filled(input(.fill, [:], open)) }, "The curve is open. Turn on Closed, then it can be filled.")
  }

  func testCurvesInAList() throws {
    var graph = GeometryGraph.list()
    try graph.start(from: .curve)
    let array = try graph.insert(.array)
    try graph.set(array, "count", .number(3))
    try graph.set(array, "step", .vector([0, 0, 1]))
    let start = { PolyMesh(points: [], faces: []) }
    XCTAssertEqual(try GeometryCook().cook(graph, start: start).mesh.lines.count, 3)
    let bevel = try graph.insert(.bevel)
    XCTAssertThrowsError(try GeometryCook().cook(graph, start: start)) {
      XCTAssertTrue($0.localizedDescription.contains("This is still a curve. Put Sweep, Revolve, Loft or Fill before it."), $0.localizedDescription)
    }
    try graph.take(bevel)
    let sweep = try graph.insert(.sweep), noise = try graph.insert(.noise, after: array)
    let made = try GeometryCook().cook(graph, start: start).mesh
    XCTAssertTrue(made.lines.isEmpty)
    XCTAssertEqual(PolyTopology(made).euler(made), 6, "three cables")
    XCTAssertEqual(made, try GeometryCook().cook(graph, start: start).mesh)
    XCTAssertEqual(graph.rows.map(\.id).suffix(2), [noise, sweep])
    // Without a profile of its own Sweep asks for no object, and without a choice neither does Loft.
    XCTAssertEqual(graph.node(sweep)!.asks, [])
    try graph.set(sweep, "profile", .text("own"))
    XCTAssertEqual(graph.node(sweep)!.asks, ["with"])
  }
}
