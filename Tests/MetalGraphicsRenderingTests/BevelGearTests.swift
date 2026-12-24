import XCTest
import simd

@testable import MetalGraphicsRendering

final class BevelGearTests: XCTestCase {
  private typealias D3 = SIMD3<Double>
  private func pair(_ a: Int, _ b: Int, shift: Float, backlash: Float) -> (BevelGear, BevelGear) {
    let far = 0.0045 / 2 * Float(a * a + b * b).squareRoot(), width = far * 0.28
    let one = BevelGear(teeth: a, partner: b, module: 0.0045, width: width, shift: shift, backlash: backlash, turn: 11)
    return (one, BevelGear(teeth: b, partner: a, module: 0.0045, width: width, bore: 0.05, back: 0.012, shift: -shift, backlash: backlash).meshed(with: one, at: 180, from: 0))
  }
  /// How far points on the ball are outside a gear's outline, at the least and in metres at its wide end: negative inside.
  private func gap(_ points: [D3], _ gear: BevelGear, turn: Double, partner: Double) -> Double {
    let far = gear.cone.distance
    var best = Double.infinity
    let own = near(gear, turn: turn, partner: partner, teeth: 4.5)
    for p in points {
      let a = acos(max(-1, min(1, p.z))), b = atan2(p.y, p.x), wide = sin(gear.cone.pitch)
      guard a < gear.cone.tip + 0.004, a > gear.cone.root - 0.05 else { continue }
      var inside = false, near = Double.infinity
      for i in own.indices.dropLast() {
        // Flat around the point, which is close enough for what touches.
        func flat(_ q: SIMD2<Double>) -> SIMD2<Double> {
          let d = q.y - b
          return [q.x - a, (d - (d / (2 * .pi)).rounded() * 2 * .pi) * sin(a)]
        }
        let u = flat(own[i]), v = flat(own[i + 1])
        guard abs(u.y) < 0.2 * wide + 0.1, abs(v.y) < 0.2 * wide + 0.1 else { continue }
        let t = max(0, min(1, simd_dot(-u, v - u) / max(1e-18, simd_length_squared(v - u))))
        near = min(near, simd_length(u + (v - u) * t))
        // The gear lies towards its axis from its outline.
        if (u.y > 0) != (v.y > 0), u.x + (v.x - u.x) * (0 - u.y) / (v.y - u.y) > 0 { inside.toggle() }
      }
      best = min(best, inside ? -near : near)
    }
    return best * far
  }
  /// The outline of the teeth around the one that points at the other gear, in one piece.
  private func near(_ g: BevelGear, turn: Double, partner: Double, teeth: Double) -> [SIMD2<Double>] {
    let line = g.outline(), step = 2 * .pi / Double(g.teeth), each = line.count / g.teeth
    let now = Double(g.turn) * .pi / 180 + turn, first = Int(((partner - now) / step - teeth).rounded(.up)), last = Int(((partner - now) / step + teeth).rounded(.down))
    return (first...last).flatMap { tooth in
      (0..<each).map { i in [line[i].x, line[i].y + Double(tooth) * step + now] }
    }
  }
  private func points(_ g: BevelGear, turn: Double, partner: Double, _ place: (D3) -> D3) -> [D3] {
    let line = near(g, turn: turn, partner: partner, teeth: 2.5)
    return line.indices.dropLast().flatMap { i in
      (0..<3).map { s -> D3 in
        let p = line[i] + (line[i + 1] - line[i]) * Double(s) / 3
        return place([sin(p.x) * cos(p.y), sin(p.x) * sin(p.y), cos(p.x)])
      }
    }
  }
  /// The first gear's z axis is the world's, the second's is the world's x axis.
  private func between(_ a: BevelGear, _ b: BevelGear, _ q: Double, lag: Double = 0) -> Double {
    let r = -q * Double(a.teeth) / Double(b.teeth) + lag
    func toSecond(_ p: D3) -> D3 { [-p.z, p.y, p.x] }
    func toFirst(_ p: D3) -> D3 { [p.z, p.y, -p.x] }
    return min(
      gap(points(a, turn: q, partner: 0, toSecond), b, turn: r, partner: .pi), gap(points(b, turn: r, partner: .pi, toFirst), a, turn: q, partner: 0))
  }

  func testTeethNeverCutAndTouchOnBothSides() throws {
    for (one, two, shift) in [(10, 41, 0.43), (16, 16, 0), (12, 25, 0.3)] as [(Int, Int, Float)] {
      let (a, b) = pair(one, two, shift: shift, backlash: 0.0001), contact = try a.contact(with: b)
      XCTAssertGreaterThan(contact.ratio, 1.2)
      XCTAssertEqual(contact.second / contact.first, Double(two) / Double(one), accuracy: 1e-9)
      let middle = Double(1 - a.width / 2 / a.distance)
      for i in 0..<6 {
        let q = Double(i) / 6 * 2 * .pi / Double(one)
        XCTAssertGreaterThan(between(a, b, q), 0.00003, "\(one) and \(two) teeth at \(i)")
        // Turned back and forth the second one touches, at the same place wherever the first one is.
        func reach(_ way: Double) -> Double {
          var low = 0.0, high = 4e-4 / Double(b.distance)
          for _ in 0..<10 {
            let m = (low + high) / 2
            if between(a, b, q, lag: way * m) > 0 { low = m } else { high = m }
          }
          return low * contact.second / middle
        }
        let play = (reach(1), reach(-1))
        XCTAssertEqual(play.0 + play.1, contact.backlash / middle, accuracy: 1.2e-5, "\(one) and \(two) teeth at \(i)")
        XCTAssertEqual(play.0, play.1, accuracy: 1.2e-5)
      }
    }
  }

  func testTheyAreClosedAndHaveTheirVolume() throws {
    let (a, b) = pair(10, 41, shift: 0.43, backlash: 0.0001)
    for g in [a, b] {
      _ = try g.geometry()
      let s = g.surface()
      var volume = 0.0, edges = [SIMD2<Int>: Int]()
      for f in s.primitives {
        for i in 1..<(f.count - 1) {
          let p = [f[0], f[i], f[i + 1]].map { D3(s.points[$0]) }
          volume += simd_dot(p[0], simd_cross(p[1], p[2])) / 6
        }
        for i in f.indices { edges[[f[i], f[(i + 1) % f.count]], default: 0] += 1 }
      }
      XCTAssertTrue(edges.allSatisfy { edges[[$0.key.y, $0.key.x]] == $0.value }, "\(g.teeth) teeth")
      // A cone's slice between its pitch circles, with its back.
      let far = Double(g.distance), near = far - Double(g.width), angle = Double(g.angle) * .pi / 180
      func slice(_ r: Double) -> Double { .pi / 3 * pow(r * sin(angle), 2) * r * cos(angle) }
      let teeth = slice(far) - slice(near)
      // The teeth are moved outwards, and their spaces are an eighth of a module deeper in the mean than they are high.
      let wide = 1 + 2 * (Double(g.shift) - 0.125) / (Double(g.teeth) / 2)
      if g.bore == 0 { XCTAssertEqual(volume, teeth * wide, accuracy: teeth * 0.02) } else { XCTAssertGreaterThan(volume, 0) }
    }
  }

  /// A shifted gear with many teeth, whose space ends in a point or almost: still no two points in one place.
  func testShiftedGearsAreMeshes() throws {
    for (teeth, partner, shift) in [(41, 10, -0.43), (41, 10, -0.6), (16, 10, -0.3), (10, 16, 0.3), (10, 41, 0.43), (45, 45, 0), (60, 12, 0.2)] as [(Int, Int, Float)] {
      let gear = BevelGear(teeth: teeth, partner: partner, module: 0.0045, width: 0.02, bore: 0.012, back: 0.01, shift: shift), rim = gear.outline()
      let near = rim.indices.map { i -> Double in let a = rim[i], b = rim[(i + 1) % rim.count]; return simd_length(SIMD2(b.x - a.x, (b.y - a.y).remainder(dividingBy: 2 * .pi) * sin(a.x))) }.min()!
      XCTAssertGreaterThan(near, 1e-5, "\(teeth) teeth, shift \(shift)")
      XCTAssertNoThrow(try gear.geometry().mesh(), "\(teeth) teeth, shift \(shift)")
    }
  }


  func testWrongPairsAreRefusedByName() {
    let (a, b) = pair(10, 41, shift: 0, backlash: 0)
    XCTAssertThrowsError(try a.contact(with: b)) { XCTAssertTrue("\($0.localizedDescription)".contains("outwards"), "\($0.localizedDescription)") }
    let (c, _) = pair(12, 25, shift: 0.3, backlash: 0)
    XCTAssertThrowsError(try a.contact(with: c))
  }

  // MARK: In a recipe

  /// A pinion along z on a ring along x, whose half shafts a differential turns, with a small gear between them.
  private func axle(_ pinion: BevelGear, _ ring: BevelGear, at second: SIMD3<Float> = .zero, lean: Float = 90, load: Float = 0) -> Assembly {
    Assembly("Axle") {
      Joint("pinion", axis: [0, 0, 1])
      Joint("ring", at: second, rotation: [0, lean, 0], axis: [0, 0, 1])
      Joint("left", rotation: [0, lean, 0], axis: [0, 0, 1])
      Joint("right", rotation: [0, lean, 0], axis: [0, 0, 1])
      Joint("planet", parent: "ring", at: [0, 0, 0.05], axis: [0, 0, 1])
      Part("pinion body", .box, on: "pinion", size: [0.03, 0.03, 0.03])
      Part("ring body", .box, on: "ring", size: [0.03, 0.03, 0.03])
      Part("left body", .box, on: "left", size: [0.03, 0.03, 0.03])
      Part("right body", .box, on: "right", size: [0.03, 0.03, 0.03])
      Part("planet body", .box, on: "planet", size: [0.01, 0.01, 0.01])
      Machine {
        Motor("pinion", torque: -50, rpm: -1000)
        Bevels("pinion", pinion, "ring", ring)
        Differential("ring", left: "left", right: "right")
        Friction("left", dry: 1 + load)
        Friction("right", dry: 1)
        Follow("planet", "left", ratio: 2, less: "ring")
        Weight("pinion", 1, inertia: 0.001)
        Weight("ring", 3, inertia: 0.01)
        Weight("left", 2, at: [0, 0, 0], size: [0.2, 0.2, 0.1])
        Weight("right", 1, inertia: 0.02)
      }
    }
  }
  private func gears() -> (BevelGear, BevelGear) {
    let one = BevelGear(teeth: 10, partner: 41, module: 0.0045, width: 0.027, shift: 0.43, turn: 11)
    return (one, BevelGear(teeth: 41, partner: 10, module: 0.0045, width: 0.027, bore: 0.05, back: 0.012, shift: -0.43).meshed(with: one, at: 180, from: 0))
  }

  func testTheyTurnADifferentialByTheirTeeth() throws {
    let (a, b) = gears()
    let definition = try AssemblyDefinition(source: "", recipe: axle(a, b))
    // A box of 2 kg, 0.2 m square across its axis.
    let left = try XCTUnwrap(definition.machine?.model.bodies.first { $0.name == "left" })
    XCTAssertEqual(left.inertia[2][2], 2 * (0.04 + 0.04) / 12, accuracy: 1e-7)
    XCTAssertEqual(left.inertia[0][0], 2 * (0.04 + 0.01) / 12, accuracy: 1e-7)
    let root = SceneObject(shape: .cube), pose = try AssemblyPose(AssemblyInstance(definition), root: root)
    pose.evaluate(root.transform, tick: 240)
    let state = try XCTUnwrap(pose.machineState), at = state.positions
    let pinion = try XCTUnwrap(at["pinion"]), ring = try XCTUnwrap(at["ring"]), one = try XCTUnwrap(at["left"]), two = try XCTUnwrap(at["right"])
    XCTAssertLessThan(pinion, -1000)
    // Both axes point away from where they cross, so the ring turns the other way.
    XCTAssertEqual(ring, -pinion * 10 / 41, accuracy: 0.3)
    XCTAssertEqual((one + two) / 2, ring, accuracy: 0.05)
    XCTAssertGreaterThan(one - ring, 10, "both turn alike")
    // The small gear goes by how far the left shaft is ahead of the ring it sits in.
    let planet = try XCTUnwrap(pose.matrix(for: "planet")), seat = try XCTUnwrap(pose.matrix(for: "ring"))
    let turned = Double(simd_quatf(seat.inverse * planet).angle * 180 / .pi), wanted = abs((2 * (one - ring)).remainder(dividingBy: 360))
    XCTAssertEqual(turned, wanted, accuracy: 0.05)
  }

  func testARecipeSaysWhatIsWrongWithThem() throws {
    let (a, b) = gears()
    func refused(_ expected: String, _ recipe: Assembly, line: UInt = #line) {
      XCTAssertThrowsError(try AssemblyDefinition(source: "", recipe: recipe), line: line) {
        XCTAssertTrue($0.localizedDescription.contains(expected), $0.localizedDescription, line: line)
      }
    }
    refused("not at a right angle", axle(a, b, lean: 80))
    refused("2.0 mm apart", axle(a, b, at: [0, 0.002, 0]))
    var off = b
    off.turn += 2
    refused("their teeth stand in each other", axle(a, off))
    let saved = try JSONDecoder().decode(Assembly.self, from: JSONEncoder().encode(axle(a, b)))
    XCTAssertEqual(saved, axle(a, b))
  }
}
