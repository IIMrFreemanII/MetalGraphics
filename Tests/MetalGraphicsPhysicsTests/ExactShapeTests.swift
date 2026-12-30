import Foundation
import MetalGraphicsSimulation
import XCTest
import simd

@testable import MetalGraphicsPhysics

private struct SIMD6: Hashable {
  let a, b: V
  init(_ a: V, _ b: V) { (self.a, self.b) = (a, b) }
}

/// How things with holes and hollows are kept for the shaders (docs/Physics.md ▸ Exact shapes).
final class ExactShapeTests: XCTestCase {
  private func bits(_ row: R4) -> U4 { U4(row.x.bitPattern, row.y.bitPattern, row.z.bitPattern, row.w.bitPattern) }
  /// As Exact.h reads it.
  private func opened(_ b: UInt32) -> V {
    var a = SIMD2<Float>(Float(b & 0xffff) - 1, Float(b >> 16) - 1) / 32767 - 1
    let up = 1 - abs(a.x) - abs(a.y)
    if up < 0 { a = [(1 - abs(a.y)) * (a.x < 0 ? -1 : 1), (1 - abs(a.x)) * (a.y < 0 ? -1 : 1)] }
    return normalize(V(a.x, a.y, up))
  }

  func testAWayFitsInto32Bits() {
    var worst: Float = 0
    for i in 0..<5000 {
      let z = 1 - 2 * (Float(i) + 0.5) / 5000, a = Float(i) * 2.399963, r = (1 - z * z).squareRoot(), n = V(r * cos(a), r * sin(a), z), b = packed(n)
      XCTAssertNotEqual(b, 0)
      worst = max(worst, distance(opened(b), n))
    }
    for n in [V(1, 0, 0), V(-1, 0, 0), V(0, 1, 0), V(0, -1, 0), V(0, 0, 1), V(0, 0, -1)] { XCTAssertLessThan(distance(opened(packed(n)), n), 1e-6, "\(n)") }
    XCTAssertLessThan(worst, 7e-5)
  }

  /// The middle of its mass, its axes and what it has against being turned, against what formulas say.
  func testHowItIsWeighed() throws {
    let half = V(0.3, 0.1, 0.2), box = try ExactShape(loose: Form.box(half).moved([1, 2, 3]).positions, Form.box(half).indices)
    XCTAssertEqual(box.center, [1, 2, 3], accuracy: 1e-4)
    XCTAssertEqual(box.reach, length(half), accuracy: 1e-4)
    // Its axes are those of the box in some order, and so are its sizes.
    let square = half * half, know = (V(repeating: square.sum()) - square) / 3
    for k in 0..<3 {
      let axis = box.turn.act(V(k == 0 ? 1 : 0, k == 1 ? 1 : 0, k == 2 ? 1 : 0)), own = (0..<3).max { abs(axis[$0]) < abs(axis[$1]) }!
      XCTAssertGreaterThan(abs(axis[own]), 0.9999)
      XCTAssertEqual(box.inertia[k], know[own], accuracy: 0.01 * know[own])
      XCTAssertEqual(box.half[k], half[own], accuracy: 1e-3)
    }
    // Turned, the same.
    let turn = simd_quatf(angle: 0.7, axis: normalize([1, 2, -1])), other = try ExactShape(loose: Form.box(half).moved(.zero, turned: turn).positions, Form.box(half).indices)
    XCTAssertEqual(other.inertia.x + other.inertia.y + other.inertia.z, know.sum(), accuracy: 0.01 * know.sum())
    // A ring: 3/4 r² + R² around its axis, 5/8 r² + R²/2 across it.
    let ring = Form.ring(0.1, 0.02, 96, 32), shape = try ExactShape(loose: ring.positions, ring.indices)
    let sorted = [shape.inertia.x, shape.inertia.y, shape.inertia.z].sorted()
    XCTAssertEqual(sorted[2], 0.75 * 0.0004 + 0.01, accuracy: 2e-4)
    XCTAssertEqual(sorted[0], 0.625 * 0.0004 + 0.005, accuracy: 1e-4)
    XCTAssertEqual(shape.center, .zero, accuracy: 1e-4)
  }

  func testFromTheThingToItsBodyAndBack() throws {
    let form = Form.stairs(3, 0.3, 0.2, 1), shape = try ExactShape(loose: form.positions, form.indices), turn = simd_quatf(angle: 1.1, axis: normalize([1, -2, 0.5]))
    let body = shape.body([4, 5, 6], turn), back = shape.thing(body.position, body.rotation)
    XCTAssertEqual(back.position, [4, 5, 6], accuracy: 1e-5)
    XCTAssertGreaterThan(abs(dot(back.rotation, turn)), 0.999999)
    // The box around the body holds all of it, seen from its middle along its axes.
    var most = V.zero
    for p in form.positions { most = simd_max(most, simd_abs(body.rotation.inverse.act(turn.act(p) + [4, 5, 6] - body.position))) }
    XCTAssertEqual(most, shape.half, accuracy: 1e-4)
  }

  /// Each triangle is in the tree once, each box holds all that is said to be in it, and each edge knows how the surface goes on.
  func testTheTree() throws {
    for form in [Form.box([0.3, 0.1, 0.2]), .bowl(0.2, 0.01), .ring(0.1, 0.02), .sheet(2, 20) { 0.1 * sin(5 * $0) * cos(4 * $1) }, .stairs(5, 0.3, 0.2, 1)] {
      let shape = try ExactShape(standing: form.positions, form.indices), rows = shape.rows, head = bits(rows[0]), boxes = Int(head.x), many = Int(head.y)
      XCTAssertEqual(shape.turn.vector, [0, 0, 0, 1])
      XCTAssertEqual(head.z == 1, form.positions.count != 441, "Only the sheet is open.")
      var seen = [Int](repeating: 0, count: many)
      func face(_ t: Int) -> [R4] { Array(rows[1 + 2 * boxes + 4 * t..<1 + 2 * boxes + 4 * t + 4]) }
      func xyz(_ r: R4) -> V { [r.x, r.y, r.z] }
      /// Goes through what the box at `k` holds, and says which one comes after it.
      func check(_ k: Int) -> (next: Int, faces: Range<Int>) {
        let low = rows[1 + 2 * k], high = rows[2 + 2 * k], leaf = Int(high.w.bitPattern), next = Int(low.w.bitPattern)
        var faces = leaf >> 3..<(leaf >> 3) + (leaf & 7)
        if leaf == 0 {
          let first = check(k + 1), second = check(first.next)
          XCTAssertEqual(second.next, next)
          faces = first.faces.lowerBound..<second.faces.upperBound
        } else {
          XCTAssertEqual(next, k + 1)
          for t in faces { seen[t] += 1 }
        }
        for t in faces { for c in face(t)[..<3] { XCTAssertTrue(all(xyz(c) .>= xyz(low)) && all(xyz(c) .<= xyz(high))) } }
        return (next, faces)
      }
      XCTAssertEqual(check(0).next, boxes)
      XCTAssertTrue(seen.allSatisfy { $0 == 1 })
      // Its neighbours, found the slow way.
      let faces = (0..<many).map(face), looks = faces.map { normalize(cross(xyz($0[1]) - xyz($0[0]), xyz($0[2]) - xyz($0[0]))) }
      var edges = [SIMD8<Float>: Int]()
      func key(_ a: R4, _ b: R4) -> SIMD8<Float> { SIMD8(a.x, a.y, a.z, b.x, b.y, b.z, 0, 0) }
      for (t, f) in faces.enumerated() { for k in 0..<3 { edges[key(f[k], f[(k + 1) % 3])] = t } }
      for (t, f) in faces.enumerated() {
        for k in 0..<3 {
          let isOpen = bits(f[3]).w >> UInt32(k) & 1 == 1, side = opened(f[k].w.bitPattern)
          if let other = edges[key(f[(k + 1) % 3], f[k])] {
            XCTAssertFalse(isOpen)
            XCTAssertLessThan(distance(side, looks[other]), 1e-3)
          } else {
            XCTAssertTrue(isOpen)
            XCTAssertLessThan(distance(side, normalize(cross(xyz(f[(k + 1) % 3]) - xyz(f[k]), looks[t]))), 1e-3)
          }
          // Its corner knows both edges of this triangle there.
          let list = bits(f[3])[k], ways = (0..<Int(list & 15)).flatMap { i in (0..<4).map { opened(bits(rows[Int(list >> 4) + i])[$0]) } }
          for end in [(k + 1) % 3, (k + 2) % 3] { XCTAssertTrue(ways.contains { distance($0, normalize(xyz(f[end]) - xyz(f[k]))) < 1e-3 }) }
        }
      }
    }
  }

  /// The distances and places of what is loose, as the shaders read them.
  func testThePlaces() throws {
    let form = Form.bowl(0.2, 0.03), shape = try ExactShape(loose: form.positions, form.indices), rows = shape.rows, head = bits(rows[0]), points = Int(head.x), bunches = Int(head.y), lists = Int(head.z)
    XCTAssertEqual(points, 32 * bunches)
    XCTAssertEqual(points, shape.detail)
    XCTAssertGreaterThanOrEqual(points, 256)
    var farthest: Float = 0
    for k in 0..<points {
      let row = rows[4 + bunches + k], place = V(row.x, row.y, row.z), bunch = rows[4 + k / 32]
      XCTAssertLessThan(distance(place, [bunch.x, bunch.y, bunch.z]), bunch.w + 1e-6)
      farthest = max(farthest, abs(form.distance(place + shape.center)))
    }
    XCTAssertLessThan(farthest, 1e-5, "All lie on its surface.")
    let origin = V(rows[2].x, rows[2].y, rows[2].z), cell = rows[2].w, count = SIMD3<Int>(truncatingIfNeeded: SIMD3<UInt32>(bits(rows[3]).x, bits(rows[3]).y, bits(rows[3]).z)), step = rows[3].w
    XCTAssertEqual(cell, shape.cell)
    var seen = SIMD2<Int>.zero
    for k in stride(from: 0, to: count.x * count.y * count.z, by: 2003) {
      let p = V(Float(k % count.x), Float(k / count.x % count.y), Float(k / count.x / count.y)), two = bits(rows[4 + bunches + points + lists + k / 8])[k % 8 / 2]
      let value = Float(Int16(bitPattern: UInt16(truncatingIfNeeded: k % 2 == 0 ? two : two >> 16))) * step
      let far = form.distance(origin + cell * p + shape.center)
      // Beside the surface to a twentieth of a cell. Farther away somewhat too long: whoever goes by them has to know how much.
      if abs(far) < 1.5 * cell { XCTAssertEqual(value, far, accuracy: 0.05 * cell); seen.x += 1 } else { XCTAssertTrue((0.99...1.055).contains(value / far), "\(value) for \(far)"); seen.y += 1 }
    }
    XCTAssertTrue(seen.x > 10 && seen.y > 100, "\(seen)")
    // Each cell knows whether a sharp edge goes through it or through one beside it: here the two around the rim, and the two of the fine hole that turning it leaves around its axis.
    var edges = [SIMD6: V](), sharp = [(V, V)]()
    for t in stride(from: 0, to: form.indices.count, by: 3) {
      let c = (0..<3).map { form.positions[Int(form.indices[t + $0])] - shape.center }, l = cross(c[1] - c[0], c[2] - c[0])
      guard length(l) > 1e-9 else { continue }
      for k in 0..<3 {
        let (a, b) = (c[k], c[(k + 1) % 3])
        if let other = edges[SIMD6(b, a)] { if dot(other, normalize(l)) < 0.9 { sharp.append((a, b)) } } else { edges[SIMD6(a, b)] = normalize(l) }
      }
    }
    XCTAssertEqual(sharp.count, 4 * 48)
    let first = 4 + bunches + points + lists + (count.x * count.y * count.z + 7) / 8
    var known = SIMD2<Int>.zero
    for k in stride(from: 0, to: count.x * count.y * count.z, by: 17) {
      let p = SIMD3<Int>(k % count.x, k / count.x % count.y, k / count.x / count.y), middle = origin + cell * (V(Float(p.x), Float(p.y), Float(p.z)) + 0.5)
      guard p.x < count.x - 1, p.y < count.y - 1, p.z < count.z - 1 else { continue }
      let far = sharp.map { a, b in length(middle - a - (b - a) * simd_clamp(dot(middle - a, b - a) / dot(b - a, b - a), 0, 1)) }.min()! / cell
      let isNear = bits(rows[first + k / 128])[k % 128 / 32] >> UInt32(k % 32) & 1 == 1
      if far < 0.5 { XCTAssertTrue(isNear, "\(p) is \(far) cells from a sharp edge."); known.x += 1 } else if far > 3.2 { XCTAssertFalse(isNear, "\(p) is \(far) cells from a sharp edge."); known.y += 1 }
    }
    XCTAssertTrue(known.x > 20 && known.y > 100, "\(known)")
    // Sharp corners are among them.
    let box = Form.box([0.3, 0.1, 0.2]), exact = try ExactShape(loose: box.positions, box.indices), many = Int(bits(exact.rows[0]).x), begin = 4 + many / 32
    for c in box.positions { XCTAssertTrue((0..<many).contains { distance(V(exact.rows[begin + $0].x, exact.rows[begin + $0].y, exact.rows[begin + $0].z), c) < 1e-5 }) }
  }

  func testWhatIsRefused() throws {
    func refusal(_ make: () throws -> ExactShape) -> String { do { _ = try make(); return "" } catch { return (error as? SimulationError)?.localizedDescription ?? "\(error)" } }
    let sheet = Form.sheet(1, 4), box = Form.box([0.1, 0.1, 0.1])
    XCTAssertTrue(refusal { try ExactShape(loose: sheet.positions, sheet.indices) }.contains("holes"), refusal { try ExactShape(loose: sheet.positions, sheet.indices) })
    XCTAssertFalse(refusal { try ExactShape(loose: [], []) }.isEmpty)
    XCTAssertFalse(refusal { try ExactShape(standing: [[0, 0, 0], [1, 0, 0], [2, 0, 0]], [0, 1, 2]) }.isEmpty)
    let thin = Form.box([0.5, 0.5, 0.001])
    XCTAssertTrue(refusal { try ExactShape(loose: thin.positions, thin.indices) }.contains("thin"))
    // What has a mass has to be closed; the solver of before knows none of them.
    var floor = try sheet.body()
    let cube = try box.body(.zero, 1)
    XCTAssertNoThrow(try BodyInput([floor]))
    floor.settings.mass = 1
    XCTAssertThrowsError(try BodyInput([floor]))
    XCTAssertThrowsError(try RigidInput([cube]))
    XCTAssertEqual(try BodyInput([cube]).tags[0].x, 6)
    // The same shape twice lies there once.
    XCTAssertEqual(try BodyInput([cube, try box.body([1, 0, 0], 2)]).geometry.count, try BodyInput([cube]).geometry.count)
    XCTAssertEqual(try ExactShape(standing: box.positions, box.indices), try ExactShape(standing: box.positions, box.indices))
    XCTAssertNotEqual(try ExactShape(standing: box.positions, box.indices), try ExactShape(standing: box.positions.map { 1.1 * $0 }, box.indices))
    // One that looks inward is turned round.
    XCTAssertEqual(box.volume, 0.008, accuracy: 1e-6)
    var inward = box
    for t in stride(from: 0, to: inward.indices.count, by: 3) { inward.indices.swapAt(t, t + 1) }
    let shape = try ExactShape(standing: inward.positions, inward.indices), at = 1 + 2 * Int(bits(shape.rows[0]).x), c = (0..<3).map { V(shape.rows[at + $0].x, shape.rows[at + $0].y, shape.rows[at + $0].z) }
    XCTAssertGreaterThan(dot(cross(c[1] - c[0], c[2] - c[0]), c[0]), 0)
  }

  /// What stands or moves by itself is a hull when that is as good as it is, else its triangles: a frame stays open.
  func testWhatStandsIsAsSimpleAsItCanBe() throws {
    func corners(_ form: Form) throws -> Int? {
      let (shape, center) = try RigidShape.standing(form.positions, form.indices)
      switch shape {
      case .convex(let points):
        for p in points { XCTAssertTrue(form.positions.contains { distance($0, p + center) < 1e-6 }, "A corner is one of its points.") }
        return points.count
      case .exact(let exact):
        XCTAssertEqual(exact.center, center)
        return nil
      default: XCTFail("Another shape."); return nil
      }
    }
    let leaf = Form.box([0.45, 1, 0.02]).moved([3, 1, -2], turned: simd_quatf(angle: 0.4, axis: normalize([1, 2, 3])))
    XCTAssertEqual(try corners(leaf), 8)
    XCTAssertEqual(try RigidHull(Form.box([0.45, 1, 0.02]).positions).volume, 8 * 0.45 * 0.02, accuracy: 1e-5)
    XCTAssertEqual(try corners(leaf + Form.box([0.06, 0.01, 0.03]).moved([3.2, 1, -1.9])), nil, "With a handle.")
    XCTAssertEqual(try corners(Form.box([0.5, 0.05, 0.05]).moved([0, 2, 0]) + Form.box([0.05, 1, 0.05]).moved([-0.6, 1, 0]) + Form.box([0.05, 1, 0.05]).moved([0.6, 1, 0])), nil, "A frame.")
    XCTAssertEqual(try corners(.stairs(3, 0.3, 0.2, 1)), nil)
    XCTAssertEqual(try corners(.bowl(0.2, 0.01)), nil)
    XCTAssertEqual(try corners(.sheet(2, 1)), nil, "A sheet has no inside.")
    XCTAssertEqual(try corners(.turned([[1e-4, 0], [0.5, 0], [0.5, 1], [1e-4, 1]], 12)), 24, "A hole that nothing fits into does not count.")
    XCTAssertEqual(try corners(.turned([[0.1, 0], [0.5, 0], [0.5, 1], [0.1, 1]], 12)), nil, "One for an axle does.")
    // Seen from inside it is the same.
    var inside = leaf
    for t in stride(from: 0, to: inside.indices.count, by: 3) { inside.indices.swapAt(t, t + 1) }
    XCTAssertEqual(try corners(inside), 8)
    XCTAssertThrowsError(try RigidShape.standing([.zero, .one], [0, 1, 1]))
  }
}
