@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

func moved(_ mesh: PolyMesh, _ by: SIMD3<Float>, _ turn: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), _ scale: Float = 1) -> PolyMesh {
  var out = mesh
  out.positions = mesh.positions.map { turn.act($0 * scale) + by }
  return out
}

final class BooleanTests: XCTestCase {
  private func made(_ kind: OperationKind, _ settings: [String: WiredValue] = [:]) throws -> PolyMesh { try kind.perform(input(kind, settings)) }
  private func assertClosed(_ mesh: PolyMesh, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) throws {
    try mesh.check()
    let topology = PolyTopology(mesh)
    XCTAssertTrue(topology.isClosed, "not closed \(what)", file: file, line: line)
    XCTAssertEqual(Set(mesh.pointIDs).count, mesh.pointCount, "two points with one identity \(what)", file: file, line: line)
    XCTAssertEqual(Set(mesh.faceIDs).count, mesh.faceCount, "two faces with one identity \(what)", file: file, line: line)
  }

  func testTwoCubesOneMovedByHalf() throws {
    let a = box([0.5, 0.5, 0.5]), b = moved(a, [0.5, 0, 0])
    let union = try a.boolean(.union, with: b), common = try a.boolean(.intersect, with: b), less = try a.boolean(.subtract, with: b)
    XCTAssertEqual(union.mesh.volume, 1.5, accuracy: 1e-6)
    XCTAssertEqual(common.mesh.volume, 0.5, accuracy: 1e-6)
    XCTAssertEqual(less.mesh.volume, 0.5, accuracy: 1e-6)
    for mesh in [union.mesh, common.mesh, less.mesh] { try assertSolid(mesh) }
    XCTAssertEqual(less.mesh.faceCount, 6)
    XCTAssertEqual(less.mesh.pointCount, 8)
    XCTAssertEqual(common.mesh.pointCount, 8)
    XCTAssertEqual(union.mesh.pointCount, 12, "the ends, and where they met")
  }

  func testTwoCubesOneMovedByHalfEveryWay() throws {
    let a = box([0.5, 0.5, 0.5]), b = moved(a, [0.5, 0.5, 0.5])
    XCTAssertEqual(try a.boolean(.union, with: b).mesh.volume, 1.875, accuracy: 1e-6)
    XCTAssertEqual(try a.boolean(.intersect, with: b).mesh.volume, 0.125, accuracy: 1e-6)
    let less = try a.boolean(.subtract, with: b).mesh
    XCTAssertEqual(less.volume, 0.875, accuracy: 1e-6)
    try assertSolid(less)
    XCTAssertEqual(less.faceCount, 9)
    XCTAssertEqual(less.pointCount, 14)
  }

  func testAHoleThroughAPlate() throws {
    let plate = box([1, 0.1, 1])
    let pin = try made(.cylinder, ["radius": .number(0.25), "height": .number(1), "segments": .number(32)])
    let out = try plate.boolean(.subtract, with: pin)
    try assertSolid(out.mesh, euler: 0)
    let circle = 32.0 / 2 * sin(2 * .pi / 32) * 0.0625
    XCTAssertEqual(out.mesh.volume, 0.8 - circle * 0.2, accuracy: 1e-5)
    XCTAssertEqual(out.mesh.faceCount, 4 + 32 + 4, "each side with the hole in two pieces")
    XCTAssertEqual(out.mesh.pointCount, 8 + 64)
    XCTAssertEqual(out.seam.count, 64)
  }

  /// Faces in one plane, edges on edges, corners on corners.
  func testWhatTouches() throws {
    let a = box([0.5, 0.5, 0.5], 2)
    XCTAssertTrue(try a.boolean(.subtract, with: a).mesh.isEmpty, "itself less itself")
    XCTAssertEqual(try a.boolean(.union, with: a).mesh.volume, 1, accuracy: 1e-6)
    XCTAssertEqual(try a.boolean(.intersect, with: a).mesh.volume, 1, accuracy: 1e-5)
    for (by, name) in [([1, 0, 0], "a face"), ([1, 0.5, 0], "half a face"), ([1, 0.3, 0.2], "a part of a face"), ([1, 1, 0], "an edge"), ([1, 1, 1], "a corner"),
                       ([1, 1, 0.5], "half an edge")] as [(SIMD3<Float>, String)] {
      let b = moved(a, by)
      let union = try a.boolean(.union, with: b).mesh, less = try a.boolean(.subtract, with: b).mesh, common = try a.boolean(.intersect, with: b).mesh
      try assertClosed(union, name); try assertClosed(less, name)
      XCTAssertEqual(union.volume, 2, accuracy: 1e-5, name)
      XCTAssertEqual(less.volume, 1, accuracy: 1e-5, name)
      XCTAssertEqual(less.faceCount, a.faceCount, name)
      XCTAssertTrue(common.isEmpty, name)
    }
    for (half, by) in [([0.25, 0.25, 0.25], [0.25, 0.25, 0.25]), ([0.25, 0.5, 0.25], [0, 0, 0]), ([0.25, 0.25, 0.25], [0.25, 0, 0]), ([0.25, 0.7, 0.5], [0, 0, 0]),
                       ([0.5, 0.25, 0.5], [0, 0, 0]), ([0.5, 0.25, 0.25], [0, 0.25, 0])] as [(SIMD3<Float>, SIMD3<Float>)] {
      for n in [1, 2, 3] {
        let b = moved(box(half, n), by), name = "\(half) \(by) \(n)"
        let union = try a.boolean(.union, with: b).mesh, less = try a.boolean(.subtract, with: b).mesh, common = try a.boolean(.intersect, with: b).mesh
        for mesh in [union, less, common] { try assertClosed(mesh, name) }
        XCTAssertEqual(union.volume + common.volume, a.volume + b.volume, accuracy: 1e-5, name)
        XCTAssertEqual(less.volume + common.volume, 1, accuracy: 1e-5, name)
        XCTAssertGreaterThan(common.volume, 0.1, name)
      }
    }
  }

  /// Every way of two shapes at once: closed, and the volumes fit together.
  private static func check(_ a: PolyMesh, _ b: PolyMesh, _ name: String, _ failures: Failures, by operation: UInt64 = 1, narrow: Bool = false) -> PolyMesh? {
    do {
      let union = try a.boolean(.union, with: b, by: operation).mesh, common = try a.boolean(.intersect, with: b, by: operation).mesh, less = try a.boolean(.subtract, with: b, by: operation).mesh
      for (mesh, way) in [(union, "union"), (common, "common"), (less, "less")] {
        try mesh.check()
        if !PolyTopology(mesh).isClosed { failures.add("\(name): \(way) is open") }
        if Set(mesh.pointIDs).count < mesh.pointCount || Set(mesh.faceIDs).count < mesh.faceCount { failures.add("\(name): \(way) has one identity twice") }
        if !narrow, (0..<mesh.faceCount).contains(where: { simd_length(mesh.areaVector($0)) < 1e-6 }) { failures.add("\(name): \(way) has a face without width") }
      }
      let sum = a.volume + b.volume
      if abs(union.volume + common.volume - sum) > 1e-5 * sum { failures.add("\(name): \(union.volume + common.volume) for \(sum)") }
      if abs(less.volume + common.volume - a.volume) > 1e-5 * sum { failures.add("\(name): less \(less.volume + common.volume) for \(a.volume)") }
      return less
    } catch {
      failures.add("\(name): \(error)")
      return nil
    }
  }

  func testAThousandPairsOfTurnedSolids() throws {
    let kinds: [PolyMesh] = [box([0.5, 0.4, 0.6], 2), try made(.sphere, ["segments": .number(16), "rings": .number(8)]),
                             try made(.cylinder, ["segments": .number(12), "rings": .number(2)]),
                             try made(.torus, ["segments": .number(16), "sides": .number(8)])]
    let failures = Failures()
    DispatchQueue.concurrentPerform(iterations: 1000) { i in
      var random = Numbers(state: UInt64(i) + 1)
      func one() -> PolyMesh {
        let turn = random.turn()
        return moved(kinds[Int(random.next(0...3.99))], [random.next(-0.4...0.4), random.next(-0.4...0.4), random.next(-0.4...0.4)], turn, random.next(0.6...1.4))
      }
      _ = Self.check(one(), one(), "\(i)", failures, narrow: true)
    }
    XCTAssertEqual(failures.list, [])
  }

  /// Solids turned by right angles and moved by quarters: nearly everything touches. A third one cuts what is left of the first. Then
  /// the same turned as a whole, so that what lay in one plane does so only nearly.
  func testAThousandPairsThatTouch() throws {
    let kinds: [PolyMesh] = [box([0.5, 0.5, 0.5], 2), box([0.25, 0.5, 0.75], 1), box([0.5, 0.25, 0.25], 4),
                             try made(.cylinder, ["segments": .number(8), "rings": .number(2)])]
    let failures = Failures()
    DispatchQueue.concurrentPerform(iterations: 1000) { i in
      var random = Numbers(state: UInt64(i) + 77_777)
      func one() -> PolyMesh {
        var mesh = kinds[Int(random.next(0...3.99))]
        let turns = Int(random.next(0...3.99)), axis = Int(random.next(0...2.99)), (u, v) = ((axis + 1) % 3, (axis + 2) % 3)
        let by = SIMD3<Float>(random.next(-3...3).rounded(), random.next(-3...3).rounded(), random.next(-3...3).rounded()) / 4
        mesh.positions = mesh.positions.map { p in
          var p = p
          for _ in 0..<turns { (p[u], p[v]) = (-p[v], p[u]) }
          return p + by
        }
        return mesh
      }
      let a = one(), b = one(), c = one(), turn = random.turn(), by = SIMD3<Float>(random.next(-1...1), 0.1, 0.3)
      if let less = Self.check(a, b, "\(i)", failures), !less.isEmpty { _ = Self.check(less, c, "\(i) then", failures, by: 2) }
      _ = Self.check(moved(a, by, turn), moved(b, by, turn), "\(i) turned", failures, narrow: true)
    }
    XCTAssertEqual(failures.list, [])
  }

  func testABallLessACylinder() throws {
    let ball = try made(.sphere, ["radius": .number(1), "segments": .number(142), "rings": .number(72)])
    XCTAssertGreaterThan(ball.triangleCount, 20_000)
    let pin = try made(.cylinder, ["radius": .number(0.4), "height": .number(3), "segments": .number(256)])
    let out = try ball.boolean(.subtract, with: pin).mesh
    try assertSolid(out, euler: 0)
    // What is left of a ball with a round hole through it depends on the hole's length alone.
    let half = (1 - 0.16).squareRoot()
    XCTAssertEqual(out.volume / (4.0 / 3 * .pi * half * half * half), 1, accuracy: 2e-3)
  }

  func testPartsThatOverlapBecomeOne() throws {
    let row = try OperationKind.array.perform(input(.array, ["count": .number(3), "step": .vector([0.6, 0, 0])], box([0.5, 0.5, 0.5])))
    let bar = moved(box([3, 0.1, 0.1]), [0.7, 0, 0])
    let less = try bar.boolean(.subtract, with: row).mesh
    try assertClosed(less)
    XCTAssertEqual(less.volume, 6 * 0.04 - 2.2 * 0.04, accuracy: 1e-5)
    let common = try row.boolean(.intersect, with: moved(box([0.05, 0.05, 0.05]), [0.3, 0, 0])).mesh
    XCTAssertEqual(common.volume, 0.001, accuracy: 1e-6)
  }

  func testWhatIsOpenIsRefused() throws {
    let open = try made(.cylinder, ["caps": .flag(false), "segments": .number(32)])
    XCTAssertEqual(fault { _ = try open.boolean(.subtract, with: box()) },
                   "The shape is not closed: 64 edges without a face on one side. Fill closes it.")
    XCTAssertEqual(fault { _ = try box().boolean(.subtract, with: open) },
                   "The other object is not closed: 64 edges without a face on one side. Fill closes it.")
  }

  func testIdentitiesAndPictureStay() throws {
    var a = box([0.5, 0.5, 0.5])
    a.columns[PolyMesh.uv] = PolyColumn(.corner, .pair, a.corners.flatMap { [a.positions[Int($0)].x, a.positions[Int($0)].y] })
    a.groups["all"] = PolyPick(.face, Array(repeating: true, count: 6))
    let pin = try made(.cylinder, ["radius": .number(0.2), "height": .number(3), "segments": .number(12)])
    let out = try a.boolean(.subtract, with: pin, by: 5).mesh, again = try a.boolean(.subtract, with: moved(pin, [0.05, 0, 0.02]), by: 5).mesh
    XCTAssertTrue(Set(out.faceIDs).isSuperset(of: a.faceIDs))
    XCTAssertTrue(Set(out.pointIDs).isSuperset(of: a.pointIDs))
    XCTAssertEqual(Set(out.faceIDs), Set(again.faceIDs), "moving the hole keeps who is who")
    let uv = out.columns[PolyMesh.uv]!.values, topology = PolyTopology(out)
    for c in out.corners.indices where out.groups["all"]!.members[Int(topology.faceOf[c])] {
      let p = out.positions[Int(out.corners[c])]
      XCTAssertEqual(uv[2 * c], p.x, accuracy: 1e-5)
      XCTAssertEqual(uv[2 * c + 1], p.y, accuracy: 1e-5)
    }
  }

  func testSpeed() throws {
    let a = try made(.sphere, ["segments": .number(224), "rings": .number(112)]), b = moved(a, [0.3, 0.1, 0.05])
    let clock = ContinuousClock(), time = try clock.measure { _ = try a.boolean(.subtract, with: b) }
    print("boolean of two with", a.triangleCount, "triangles:", time)
  }
}

private final class Failures: @unchecked Sendable {
  private let lock = NSLock()
  private(set) var list: [String] = []
  func add(_ text: String) { lock.withLock { list.append(text) } }
}

private struct Numbers {
  var state: UInt64
  mutating func turn() -> simd_quatf {
    let axis = simd_normalize(SIMD3<Float>(next(-1...1), next(-1...1), next(-1...1)) + [0.001, 0, 0])
    return simd_quatf(angle: next(0...6), axis: axis)
  }
  mutating func next(_ range: ClosedRange<Float>) -> Float {
    state = state &+ 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return range.lowerBound + Float((z ^ (z >> 31)) >> 40) / Float(1 << 24) * (range.upperBound - range.lowerBound)
  }
}

extension PolyMesh {
  var triangleCount: Int { corners.count - 2 * faceCount }
}
