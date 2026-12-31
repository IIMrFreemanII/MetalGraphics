@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

/// What is drawn of a surface that bends at every point: how it turns, how thick it is, and where it ends.
final class SurfaceWaysTests: XCTestCase {
  typealias V = SIMD3<Float>

  /// A sheet of uneven triangles, wide × long, and where `at` puts each of its places.
  private func laid(_ wide: Float, _ long: Float, _ edge: Double, _ at: (Float, Float) -> V = { [$0, 0, $1] }) throws -> (flat: [V], now: [V], triangles: [SIMD3<UInt32>]) {
    let mesh = PolyMesh(points: [[0, 0, 0], [0, 0, long], [wide, 0, long], [wide, 0, 0]], faces: [[0, 1, 2, 3]])
    let out = try mesh.inTriangles(input(.triangles, ["edge": .number(edge)], mesh))
    return (out.positions, out.positions.map { at($0.x, $0.z) }, (0..<out.faceCount).map { f in let c = out.face(f).map { UInt32(out.corners[$0]) }; return [c[0], c[1], c[2]] })
  }
  private func moved(_ m: simd_float4x4, _ p: V) -> V { let q = m.columns.0 * p.x + m.columns.1 * p.y + m.columns.2 * p.z + m.columns.3; return [q.x, q.y, q.z] }
  private func turned(_ m: simd_float4x4, _ n: V) -> V { let q = m.columns.0 * n.x + m.columns.1 * n.y + m.columns.2 * n.z; return [q.x, q.y, q.z] }
  private let still = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

  func testWhatHasNotMovedStaysAsItIs() throws {
    let (_, hill, triangles) = try laid(1, 0.8, 0.05) { [$0, 0.2 * sin(5 * $0) * cos(4 * $1), $1] }, ways = SurfaceWays(hill, triangles)
    for m in ways.joints(hill, from: .zero, still, .one) {
      for k in 0..<4 { XCTAssertLessThan(simd_abs(m[k] - (k < 3 ? matrix_identity_float4x4[k] : .zero)).max(), 1e-5) }
    }
  }
  /// The object may stand anywhere, be of any size and be a mirror: carried around and turned as a whole, all of it goes along.
  func testAWholeTurnsAsAWhole() throws {
    let (_, hill, triangles) = try laid(1, 0.8, 0.08) { [$0, 0.2 * sin(5 * $0) * cos(4 * $1), $1] }, ways = SurfaceWays(hill, triangles)
    let turn = simd_quatf(angle: 1.1, axis: normalize([1, 2, -0.5])), go = simd_quatf(angle: 2.5, axis: normalize([-1, 0.3, 0.8])), place = V(3, -1, 2)
    for scale in [V(1, 1, 1), [0.3, 0.3, 0.3], [-2, 2, 2], [-1, -1, -1]] {
      func world(_ p: V) -> V { go.act(place + turn.act(scale * p)) + [0.5, 4, 1] }
      let made = ways.joints(hill.map(world), from: place, turn, scale)
      for (i, m) in made.enumerated() {
        XCTAssertLessThan(distance(place + turn.act(scale * moved(m, hill[i])), world(hill[i])), 1e-5)
        for way in [V(1, 0, 0), [0, 1, 0], [0, 0, 1]] { XCTAssertLessThan(distance(turn.act(scale * turned(m, way)), go.act(turn.act(scale * way))), 2e-4) }
      }
    }
  }
  /// Rolled up, the way out of a sheet is that out of the roll, and pulled to one and a half times its length it does not turn.
  func testAFoldTurnsTheLight() throws {
    let r: Float = 0.2, (flat, roll, triangles) = try laid(1, 0.6, 0.03) { [r * sin($0 / r), r * (cos($0 / r) - 1), $1] }, ways = SurfaceWays(flat, triangles)
    let up: V = triangles.reduce(.zero) { $0 + cross(flat[Int($1.y)] - flat[Int($1.x)], flat[Int($1.z)] - flat[Int($1.x)]) }.y > 0 ? [0, 1, 0] : [0, -1, 0]
    for (i, m) in ways.joints(roll, from: .zero, still, .one).enumerated() {
      XCTAssertLessThan(distance(moved(m, flat[i]), roll[i]), 1e-6)
      // At its ends a point has neighbours on one side only: along the roll that turns it by half a triangle.
      let atItsEnd = min(flat[i].x, 1 - flat[i].x) < 0.001, atItsSide = min(flat[i].z, 0.6 - flat[i].z) < 0.001
      let out = normalize(V(roll[i].x, roll[i].y + r, 0)) * up.y, most: Float = atItsEnd ? 6 : atItsSide ? 3 : 1.5
      XCTAssertGreaterThan(dot(turned(m, up), out), cos(most * .pi / 180), "\(flat[i])")
    }
    for m in ways.joints(flat.map { $0 * [1.5, 1, 1] }, from: .zero, still, .one) { XCTAssertGreaterThan(turned(m, [1, 0, 0]).x, 0.99999) }
  }
  func testNothingIsLostWhereItIsCrushed() throws {
    let (flat, _, triangles) = try laid(0.5, 0.5, 0.05), ways = SurfaceWays(flat + [[9, 9, 9]], triangles)
    for crushed in [flat.map { _ in V(1, 2, 3) }, flat.map { V($0.x, 0, 0) }, flat.map { V($0.x, 1e-9 * $0.z, 0) }] {
      for m in ways.joints(crushed + [[9, 9, 9]], from: .zero, still, .one) { for k in 0..<4 { XCTAssertTrue(m[k].sum().isFinite) } }
    }
  }
  func testItIsQuick() throws {
    let (flat, now, triangles) = try laid(1, 1, 0.0107) { [$0, 0.05 * sin(20 * $0) * cos(20 * $1), $1] }, clock = ContinuousClock()
    var ways: SurfaceWays?
    let made = clock.measure { ways = SurfaceWays(flat, triangles) }
    var each = [Duration]()
    for _ in 0..<20 { each.append(clock.measure { _ = ways!.joints(now, from: .zero, still, .one) }) }
    print("\(flat.count) points: made in \(made), the matrices of a picture in \(each.min()!)")
    XCTAssertLessThan(each.min()!, .milliseconds(20))
  }

  // MARK: How thick it is

  private func triangles(_ mesh: DrawnMesh) -> [(at: [V], normals: [V])] {
    stride(from: 0, to: mesh.indices.count, by: 3).map { t in let v = (0..<3).map { Int(mesh.indices[t + $0]) }; return (v.map { mesh.positions[$0] }, v.map { mesh.normals[$0] }) }
  }
  /// It has a front, a back and a wall around, and closes up: the room between them is as large as it should be, and every side looks out.
  func testASheetGetsAThickness() throws {
    let mesh = PolyMesh(points: [[0, 0, 0], [0, 0, 0.8], [1, 0, 0.8], [1, 0, 0]], faces: [[0, 1, 2, 3]])
    let even = try mesh.inTriangles(input(.triangles, ["edge": .number(0.1)], mesh)), (drawn, points) = even.drawnFrom(), sheet = SheetMesh(drawn, points: points, thickness: 0.01)
    let whole = PolyMesh(sheet.mesh)
    XCTAssertTrue(PolyTopology(whole).isClosed)
    XCTAssertEqual(whole.volume, 0.008, accuracy: 1e-6)
    XCTAssertEqual(Array(sheet.points.prefix(points.count)), points)
    XCTAssertEqual(Array(sheet.mesh.indices.prefix(drawn.indices.count)), drawn.indices)
    XCTAssertEqual(sheet.points.count, sheet.mesh.positions.count)
    XCTAssertEqual(sheet.from.count, sheet.mesh.positions.count)
    for (v, p) in sheet.points.enumerated() {
      XCTAssertEqual(distance(sheet.mesh.positions[v], even.positions[Int(p)]), 0.005, accuracy: 1e-6)
      XCTAssertEqual(sheet.mesh.uv[v], drawn.uv[Int(sheet.from[v])])
    }
    for t in triangles(sheet.mesh) {
      let n = normalize(cross(t.at[1] - t.at[0], t.at[2] - t.at[0]))
      for own in t.normals { XCTAssertGreaterThan(dot(n, own), 0.7) }
    }
  }
  /// Over a hill of quads, whose diagonals the wireframe leaves out, on both sides and on the wall.
  func testASheetOfFacesKeepsThem() throws {
    var hill = sheet(8)
    for i in hill.positions.indices { hill.positions[i].y = 0.2 * sin(4 * hill.positions[i].x) }
    let (drawn, points) = hill.drawnFrom(), thick = SheetMesh(drawn, points: points, thickness: 0.02), whole = PolyMesh(thick.mesh)
    XCTAssertTrue(PolyTopology(whole).isClosed)
    XCTAssertEqual(whole.faceCount, 2 * 64 + 32)
    XCTAssertEqual(thick.mesh.inner.count, thick.mesh.indices.count / 3)
  }
  func testWhatIsClosedStaysAsItIs() throws {
    let cube = box(.one, 2), (drawn, points) = cube.drawnFrom(), same = SheetMesh(drawn, points: points, thickness: 0.1)
    XCTAssertEqual(same.mesh, drawn)
    XCTAssertEqual(same.points, points)
    // Beside a sheet only that gets a thickness.
    var both = cube
    let flat = sheet(2), first = Int32(cube.pointCount)
    both = PolyMesh(positions: cube.positions + flat.positions.map { $0 + [5, 0, 0] }, corners: cube.corners + flat.corners.map { $0 + first }, starts: cube.starts + flat.starts.dropFirst().map { $0 + cube.starts.last! })
    let (seen, of) = both.drawnFrom(), thick = SheetMesh(seen, points: of, thickness: 0.1)
    XCTAssertEqual(PolyMesh(thick.mesh).volume, cube.volume + 0.1 * Double(SurfaceGrain(flat.positions, corners(flat)).area), accuracy: 1e-4)
    for (v, p) in of.enumerated() where p < first { XCTAssertEqual(thick.mesh.positions[v], seen.positions[v]) }
  }

  // MARK: Where it ends, and how fine it is

  private func corners(_ mesh: PolyMesh) -> [SIMD3<UInt32>] {
    (0..<mesh.faceCount).flatMap { f in mesh.triangles(of: f).map { SIMD3(UInt32(mesh.corners[$0.x]), UInt32(mesh.corners[$0.y]), UInt32(mesh.corners[$0.z])) } }
  }
  func testItsRimAndItsCorners() throws {
    let (flat, _, triangles) = try laid(1, 0.6, 0.05), rim = SurfaceRim(flat, triangles)
    func isAtTheEnd(_ p: V) -> Bool { min(min(p.x, 1 - p.x), min(p.z, 0.6 - p.z)) < 1e-6 }
    XCTAssertEqual(rim.points, flat.indices.filter { isAtTheEnd(flat[$0]) })
    let ends: Set<V> = [V(0, 0, 0), V(0, 0, 0.6), V(1, 0, 0.6), V(1, 0, 0)]
    XCTAssertEqual(Set(rim.corners.map { flat[$0] }), ends)
    // A round one has a rim and no corners, a closed one has neither.
    let around = 40
    var disc = [V.zero], fan = [SIMD3<UInt32>]()
    for k in 0..<around {
      let turn = Float(k) / 20 * .pi
      disc.append([cos(turn), 0, sin(turn)])
      fan.append([0, UInt32(k + 1), UInt32((k + 1) % around + 1)])
    }
    let round = SurfaceRim(disc, fan)
    XCTAssertEqual(round.points, Array(1...around))
    XCTAssertEqual(round.corners, [])
    let cube = box(.one, 2)
    let none = SurfaceRim(cube.positions, corners(cube))
    XCTAssertTrue(none.points.isEmpty && none.corners.isEmpty)
  }
  func testWhetherItCanFold() throws {
    let (flat, _, triangles) = try laid(1, 1, 0.03), even = SurfaceGrain(flat, triangles)
    XCTAssertFalse(even.isCoarse)
    XCTAssertFalse(even.isUneven)
    XCTAssertEqual(even.area, 1, accuracy: 1e-4)
    XCTAssertEqual(even.points, flat.count)
    XCTAssertEqual(even.side, 0.03, accuracy: 0.004)
    let edge = even.side(for: 2500), again = try laid(1, 1, Double(edge))
    XCTAssertEqual(Double(again.flat.count), 2500, accuracy: 250)
    let few = sheet(4)
    XCTAssertTrue(SurfaceGrain(few.positions, corners(few)).isCoarse)
    // Long thin ones, as a face with many corners is cut into, and some that are much smaller than others.
    XCTAssertTrue(SurfaceGrain(flat.map { $0 * [1, 1, 0.1] }, triangles).isUneven)
    XCTAssertTrue(SurfaceGrain(flat.map { [$0.x * $0.x, 0, $0.z] }, triangles).isUneven)
  }
  func testWhatIsNearASurface() throws {
    let ball = try PolyMesh.made(.sphere), size = (ball.bounds.max.y - ball.bounds.min.y) / 2, drawn = ball.drawn()
    var places = [V](), slow = [Int]()
    for x in 0..<20 { for y in 0..<10 { for z in 0..<10 { places.append(V(Float(x), Float(y), Float(z)) * (0.2 * size)) } } }
    for (i, p) in places.enumerated() where NearestPlace(to: p, positions: drawn.positions, indices: drawn.indices, within: 0.1 * size) != nil { slow.append(i) }
    let near = NearestPlace.within(0.1 * size, of: [.init(positions: drawn.positions, indices: drawn.indices)], places)
    XCTAssertGreaterThan(near.count, 10)
    XCTAssertEqual(near, slow)
    // Two of them, each somewhere else, and one that is far from everything.
    let away = V(0.4, 0, 0), turn = simd_float4x4(simd_quatf(angle: 0.6, axis: [0, 1, 0]))
    func placed(_ to: V) -> simd_float4x4 {
      var matrix = turn
      matrix.columns.3 = SIMD4(to, 1)
      return matrix
    }
    func thing(_ to: V) -> NearestPlace.Thing { .init(positions: drawn.positions, indices: drawn.indices, place: placed(to)) }
    let moved = placed(away), there = places.map { (p: V) -> V in
      let q = moved * SIMD4(p, 1)
      return V(q.x, q.y, q.z)
    }
    XCTAssertEqual(NearestPlace.within(0.1 * size, of: [thing([50, 0, 0]), thing(away)], there), slow)
    XCTAssertEqual(NearestPlace.within(0.1 * size, of: [thing([50, 0, 0])], there), [])
  }
}
