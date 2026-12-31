@testable import MetalGraphicsGeometry
import MetalGraphicsNodes
import simd
import XCTest

/// A surface that bends, drawn with four triangles in place of each.
final class FinerSurfaceTests: XCTestCase {
  typealias V = SIMD3<Float>
  private let still = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

  /// A sheet of uneven triangles.
  private func sheet(_ wide: Float, _ long: Float, _ edge: Double) throws -> SoftSurface {
    let mesh = PolyMesh(points: [[0, 0, 0], [0, 0, long], [wide, 0, long], [wide, 0, 0]], faces: [[0, 1, 2, 3]])
    return SoftSurface(try mesh.inTriangles(input(.triangles, ["edge": .number(edge)], mesh)))
  }
  /// Where every point of the finer surface is, with its way out, when the old ones are at `now`: as the graphics card works it out.
  private func placed(_ fine: FinerSurface, _ surface: SoftSurface, _ now: [V], lying: [SIMD4<Float>] = []) -> [(at: V, out: V)] {
    let joints = SurfaceWays(surface.points, surface.triangles).joints(now, lying: lying, from: .zero, still, .one)
    return fine.drawn.positions.indices.map { v in
      let p = Int(fine.of[v]), rest = fine.drawn.positions[v], normal = fine.drawn.normals[v]
      var at = V.zero, out = V.zero
      for k in 0..<4 where fine.shares[p][k] > 0 {
        let m = joints[Int(fine.joints[p][k])], x = m.columns.0 * rest.x + m.columns.1 * rest.y + m.columns.2 * rest.z + m.columns.3
        let n = m.columns.0 * normal.x + m.columns.1 * normal.y + m.columns.2 * normal.z
        at += (V(x.x, x.y, x.z) + V(m.columns.0.w, m.columns.1.w, m.columns.2.w) * fine.bulges[p]) * fine.shares[p][k]
        out += V(n.x, n.y, n.z) * fine.shares[p][k]
      }
      return (at, normalize(out))
    }
  }

  /// Four triangles for each, over the same places, with everything that vertices have, and each point with shares that make one.
  func testItIsTheSameSurface() throws {
    let flat = try sheet(1, 0.8, 0.08), hill = SoftSurface(PolyMesh(positions: flat.points.map { [$0.x, 0.2 * sin(5 * $0.x), $0.z] }, corners: flat.triangles.flatMap { [Int32($0.x), Int32($0.y), Int32($0.z)] },
                                                                      starts: (0...flat.triangles.count).map { Int32(3 * $0) }))
    for surface in [flat, hill, SoftSurface(try PolyMesh.made(.sphere)), SoftSurface(box(.one, 3))] {
      let fine = FinerSurface(surface), old = surface.drawn
      XCTAssertEqual(fine.drawn.indices.count, 4 * old.indices.count)
      XCTAssertEqual(Array(fine.drawn.positions.prefix(old.positions.count)), old.positions)
      XCTAssertEqual(Array(fine.of.prefix(old.positions.count)), surface.of)
      XCTAssertEqual(fine.drawn.inner.count, fine.drawn.indices.count / 3)
      XCTAssertTrue(fine.shares.allSatisfy { abs($0.sum() - 1) < 1e-6 && $0.min() >= 0 })
      XCTAssertTrue(fine.joints.allSatisfy { Int($0.max()) < surface.points.count })
      XCTAssertTrue(fine.bulges.prefix(surface.points.count).allSatisfy { $0 == 0 })
      XCTAssertTrue(fine.bulges.allSatisfy { (0...1).contains($0) })
      for (v, (at, out)) in placed(fine, surface, surface.points).enumerated() {
        XCTAssertLessThan(distance(at, fine.drawn.positions[v]), 1e-5)
        XCTAssertLessThan(distance(out, fine.drawn.normals[v]), 1e-3)
        XCTAssertLessThan(distance(fine.drawn.uv[v], (old.uv[Int(fine.between[v].x)] + old.uv[Int(fine.between[v].y)]) / 2), 1e-6)
      }
      // Each triangle lies in the one that it was cut from, and looks the same way.
      for t in 0..<fine.drawn.indices.count / 3 {
        let a = (0..<3).map { fine.drawn.positions[Int(fine.drawn.indices[3 * t + $0])] }, b = (0..<3).map { old.positions[Int(old.indices[3 * (t / 4) + $0])] }
        let small = cross(a[1] - a[0], a[2] - a[0]), large = cross(b[1] - b[0], b[2] - b[0])
        XCTAssertLessThan(distance(small * 4, large), 1e-5)
      }
    }
  }
  /// Rolled up or laid over hills and saddles it lies nearer to them than its triangles do by far, and its points stay where they are.
  func testFoldsAreRound() throws {
    let surface = try sheet(1, 0.8, 0.04), fine = FinerSurface(surface), rim = Set(SurfaceRim(surface.points, surface.triangles).points.map { Int32($0) })
    let r: Float = 0.12
    let shapes: [(name: String, at: (V) -> V, off: (V) -> Float)] = [
      ("a roll", { [r * sin($0.x / r), r * cos($0.x / r), $0.z] }, { length(SIMD2($0.x, $0.y)) - r }),
      ("a roll askew", { let u = ($0.x + $0.z) * 0.70711, w = ($0.x - $0.z) * 0.70711; return [r * sin(u / r), r * cos(u / r), w] }, { length(SIMD2($0.x, $0.y)) - r }),
      ("a hill", { [$0.x, 0.05 * sin(9 * $0.x) * cos(9 * $0.z), $0.z] }, { $0.y - 0.05 * sin(9 * $0.x) * cos(9 * $0.z) }),
    ]
    for shape in shapes {
      let now = surface.points.map(shape.at), all = placed(fine, surface, now)
      // Squares, on the average.
      var rough = [Float](), atPoints = [Float](), between = [Float](), hem = [Float](), roughHem = [Float](), byTheHem = [Float]()
      for (v, (at, _)) in all.enumerated() {
        let (a, b) = (surface.of[Int(fine.between[v].x)], surface.of[Int(fine.between[v].y)]), off = abs(shape.off(at)) * 1000
        let straight = abs(shape.off((now[Int(a)] + now[Int(b)]) / 2)) * 1000
        if a == b { atPoints.append(off) } else if rim.contains(a), rim.contains(b) {
          hem.append(off)
          roughHem.append(straight)
        } else {
          rough.append(straight)
          if rim.contains(a) || rim.contains(b) { byTheHem.append(off) } else { between.append(off) }
        }
      }
      func told(_ all: [Float]) -> (mean: Float, most: Float) { ((all.reduce(0) { $0 + $1 * $1 } / Float(all.count)).squareRoot(), all.max()!) }
      print("MEASURED \(shape.name), mm off it, the mean and the most: sides \(told(rough)), finer \(told(between)), those from its rim inwards \(told(byTheHem)), those of its rim \(told(hem)) of \(told(roughHem))")
      XCTAssertLessThan(told(between).mean, 0.2 * told(rough).mean, shape.name)
      XCTAssertLessThan(told(between).most, 0.4 * told(rough).most, shape.name)
      XCTAssertLessThan(told(atPoints).most, 0.001, shape.name)
      XCTAssertLessThan(told(byTheHem).mean, 0.6 * told(rough).mean, shape.name)
      XCTAssertLessThan(told(hem).mean, 0.4 * told(roughHem).mean, shape.name)
    }
  }
  /// The bottom of a fold that lies on the ground, and what is laid over a step, do not swing into these between their points, as they would by how they bend alone.
  func testItLiesOnWhatHoldsIt() throws {
    let surface = try sheet(1, 0.8, 0.04), fine = FinerSurface(surface)
    // Folds askew, each with a flat bottom and steep sides.
    func fold(_ p: V, _ by: Float) -> V {
      let s = p.x + 0.4 * p.z + by, k = (s / 0.25).rounded(), u = s - 0.25 * k, up = max(0, abs(u) - 0.035)
      return [0.25 * k + (u < 0 ? -1 : 1) * (min(abs(u), 0.035) + 0.6 * up), 0.8 * up, p.z]
    }
    var freely: Float = 0, held: Float = 0
    for by: Float in [0, 0.013, 0.031, 0.048] {
      let now = surface.points.map { fold($0, by) }, lying = now.map { SIMD4<Float>(0, 1, 0, 1 - min(1, $0.y / 0.0005)) }
      freely = min(freely, placed(fine, surface, now).map(\.at.y).min()!)
      let all = placed(fine, surface, now, lying: lying)
      held = min(held, all.map(\.at.y).min()!)
      // What does not lie on anything stays as it was, and so do all points themselves.
      for (v, (at, _)) in all.enumerated() where fine.between[v].x == fine.between[v].y { XCTAssertLessThan(distance(at, now[Int(fine.of[v])]), 1e-5) }
    }
    print("MEASURED between its points a fold comes \(-freely * 1000) mm deep into the ground, and \(-held * 1000) mm when they tell that they lie on it")
    XCTAssertLessThan(freely, -0.002)
    XCTAssertGreaterThan(held, -0.0002)
    // By a wall that is seen in a mirror, from an object that is turned, moved and smaller.
    let turn = simd_quatf(angle: 0.7, axis: normalize([1, 2, 3])), place = V(3, -1, 2), scale = V(-0.5, 0.5, 0.5), ways = SurfaceWays(surface.points, surface.triangles)
    let now = surface.points.map { fold($0, 0.013) }, lying = now.map { SIMD4<Float>(0, 1, 0, 1 - min(1, $0.y / 0.0005)) }
    let away = lying.map { lie in lie.w > 0 ? SIMD4(turn.act([0, 1, 0]), lie.w) : .zero }
    for (a, b) in zip(ways.joints(now, lying: lying, from: .zero, still, .one), ways.joints(now.map { place + turn.act($0 * scale) }, lying: away, from: place, turn, scale)) {
      for k in 0..<4 { XCTAssertLessThan(distance(a[k], b[k]), 2e-4) }
    }
  }
  /// What is only stretched, sheared and turned stays in one plane, and even in it.
  func testWhatIsStretchedStaysFlat() throws {
    let surface = try sheet(1, 0.8, 0.07), fine = FinerSurface(surface)
    func go(_ p: V) -> V { [1.3 * p.x + 0.2 * p.z, 0.4 * p.x - 0.1 * p.z + 2, 0.9 * p.z] }
    for (v, (at, _)) in placed(fine, surface, surface.points.map(go)).enumerated() { XCTAssertLessThan(distance(at, go(fine.drawn.positions[v])), 2e-5) }
  }
  /// The two sides of a seam and the wall around a sheet stay closed, however it is crumpled.
  func testItStaysClosed() throws {
    let surface = try sheet(0.6, 0.5, 0.05), fine = FinerSurface(surface), thick = SheetMesh(fine.drawn, points: fine.of, thickness: 0.004), whole = PolyMesh(thick.mesh)
    XCTAssertTrue(PolyTopology(whole).isClosed)
    XCTAssertEqual(whole.volume, 0.6 * 0.5 * 0.004, accuracy: 1e-6)
    // A box has three vertices at each corner and two along its edges: all of them go to one place.
    let cube = SoftSurface(box([0.5, 0.5, 0.5], 4)), cut = FinerSurface(cube)
    let crumpled = cube.points.enumerated().map { i, p in p + 0.05 * V(sin(Float(7 * i)), sin(Float(11 * i)), sin(Float(13 * i))) }
    var places = [Int32: V]()
    for (v, (at, _)) in placed(cut, cube, crumpled).enumerated() {
      if let one = places[cut.of[v]] { XCTAssertEqual(one, at) } else { places[cut.of[v]] = at }
    }
    XCTAssertEqual(places.count, cube.points.count + cube.triangles.count * 3 / 2)
  }
  func testItIsQuick() throws {
    let surface = try sheet(1, 1, 0.0107), clock = ContinuousClock()
    var fine: FinerSurface?
    let took = clock.measure { fine = FinerSurface(surface) }
    print("MEASURED \(surface.points.count) points in \(took), \(fine!.drawn.indices.count / 3) triangles")
    XCTAssertLessThan(took, .milliseconds(400))
  }
}
