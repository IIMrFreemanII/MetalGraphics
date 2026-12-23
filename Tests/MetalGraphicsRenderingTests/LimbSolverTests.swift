import XCTest
import simd

@testable import MetalGraphicsRendering

/// Limits linked to another control, and the solver that finds the values that bring a hand or a
/// foot to a place.
final class LimbSolverTests: XCTestCase {
  typealias V = SIMD3<Float>
  private static let swing = LinkedLimit("Raise", [[5, -3], [80, -44], [125, -20]])

  /// A figure's waist, arm and leg, with the Android's own lengths and limits, in metres.
  private static let recipe = Assembly("Limbs") {
    RigControl("Twist", 0, in: -35...35)
    RigControl("Raise", 0, in: -24...125)
    RigControl("Spread", 0, in: -50...75, lowest: swing)
    RigControl("Elbow", 0, in: 0...85)
    RigControl("Hip", 0, in: -20...75)
    RigControl("Knee", 0, in: 0...95)
    RigControl("Ankle", 0, in: -32...22)
    Joint("chest", at: [0, 1.14, 0.05], axis: [0, 1, 0], limits: -38...38, drive: Drive("Twist"))
    Joint("shoulder", parent: "chest", at: [0.18, 0.285, -0.058], axis: [-1, 0, 0], limits: -24...125, drive: Drive("Raise"))
    Joint("arm", parent: "shoulder", axis: [0, 0, 1], limits: -50...76, drive: Drive("Spread", offset: 0.9))
    Joint("elbow", parent: "arm", at: [0.056, -0.261, -0.014], axis: [-1, -0.16, 0], limits: -3...88, drive: Drive("Elbow"))
    Socket("palm", on: "elbow", at: [0.026, -0.314, 0.117])
    Joint("hip", at: [0.104, 0.956, 0.047], axis: [-1, 0, 0], limits: -20...75, drive: Drive("Hip"))
    Joint("knee", parent: "hip", at: [0.007, -0.383, -0.045], axis: [1, 0, 0], limits: 0...95, drive: Drive("Knee"))
    Joint("ankle", parent: "knee", at: [0.02, -0.451, -0.037], axis: [-1, 0, 0], limits: -32...22, drive: Drive("Ankle"))
    Part("hand", .sphere, on: "palm", size: [0.05, 0.05, 0.05])
  }
  private static let definition = try! AssemblyDefinition(source: "", recipe: recipe)
  private static let arm = ["Raise", "Spread", "Elbow"]

  private func instance(_ values: [String: Float]) throws -> AssemblyInstance { try AssemblyInstance(Self.definition, overrides: values) }
  private func frame(_ values: [String: Float], _ id: String) throws -> simd_float4x4 {
    var root = SceneObject(shape: .cube)
    root.assembly = try instance(values)
    let pose = try AssemblyPose(root.assembly!, root: root)
    pose.evaluate(root.transform, tick: 0)
    return try XCTUnwrap(pose.matrix(for: id))
  }
  private func place(_ values: [String: Float], _ id: String) throws -> V {
    let m = try frame(values, id).columns.3
    return V(m.x, m.y, m.z)
  }
  private func random(_ names: [String], _ rng: inout SplitMix) -> [String: Float] {
    var out = [String: Float]()
    for name in names {
      let c = Self.definition.controls.first { $0.id == name }!
      let least = c.lowest.map { max(c.min, $0.value(out[$0.control] ?? 0)) } ?? c.min
      out[name] = .random(in: least...c.max, using: &rng)
    }
    return out
  }

  func testALinkedLimitHoldsTheJointAndKeepsTheValue() throws {
    let hanging = try instance(["Spread": -40])
    let spread = Self.definition.controls.first { $0.id == "Spread" }!
    XCTAssertEqual(hanging.value(of: spread, at: 0), -3)
    XCTAssertEqual(hanging.overrides["Spread"], -40)
    XCTAssertEqual(try place(["Spread": -40], "palm"), try place(["Spread": -3], "palm"))
    // Raised, the arm has room: it takes the value it was given.
    let raised = try instance(["Spread": -40, "Raise": 80])
    XCTAssertEqual(raised.value(of: spread, at: 0), -40)
    XCTAssertEqual(raised.least(of: spread, at: 0), -44)
    XCTAssertGreaterThan(simd_distance(try place(["Spread": -40, "Raise": 80], "palm"), try place(["Spread": -3, "Raise": 80], "palm")), 0.2)
  }

  func testALinkedLimitFollowsAKeyedControl() throws {
    var root = SceneObject(shape: .cube)
    root.assembly = try AssemblyInstance(Self.definition, overrides: ["Spread": -40], keys: ["Raise": [RigKey(0, 0), RigKey(2, 80)]])
    for interacting in [false, true] {
      let pose = try AssemblyPose(root.assembly!, root: root, interacting: interacting)
      pose.evaluate(root.transform, tick: 0)
      let start = try XCTUnwrap(pose.matrix(for: "palm")).columns.3
      XCTAssertLessThan(simd_distance(V(start.x, start.y, start.z), try place(["Spread": -3], "palm")), 1e-5)
      pose.evaluate(root.transform, tick: 240)
      let end = try XCTUnwrap(pose.matrix(for: "palm")).columns.3
      XCTAssertLessThan(simd_distance(V(end.x, end.y, end.z), try place(["Spread": -40, "Raise": 80], "palm")), 1e-5)
    }
  }

  func testALinkedLimitIsCheckedAndSaved() throws {
    func message(_ controls: [RigControl]) -> String {
      let recipe = Assembly("Bad") {
        for c in controls { [AssemblyNode.control(c)] }
        Part("box", .box, on: "a")
        Joint("a")
      }
      do { _ = try AssemblyDefinition(source: "", recipe: recipe) } catch { return error.localizedDescription }
      return "no error"
    }
    XCTAssertTrue(message([RigControl("A", 0, in: -1...1, lowest: LinkedLimit("B", [[0, 0]]))]).contains("lowest value of A"))
    XCTAssertTrue(message([RigControl("A", 0, in: -1...1, lowest: LinkedLimit("A", [[0, 0]]))]).contains("lowest value of A"))
    let b = RigControl("B", 0, in: -1...1)
    XCTAssertTrue(message([b, RigControl("A", 0, in: -1...1, lowest: LinkedLimit("B", [[0, 0], [0, 1]]))]).contains("lowest value of A"))
    XCTAssertTrue(message([b, RigControl("A", 0, in: -1...1, lowest: LinkedLimit("B", [[0, -2]]))]).contains("lowest value of A"))
    XCTAssertEqual(message([b, RigControl("A", 0, in: -1...1, lowest: LinkedLimit("B", [[0, 0]]))]), "no error")
    let copy = try JSONDecoder().decode(AssemblyDefinition.self, from: JSONEncoder().encode(Self.definition))
    XCTAssertEqual(copy, Self.definition)
    // A control without one is written as before.
    XCTAssertFalse(String(decoding: try JSONEncoder().encode(b), as: UTF8.self).contains("lowest"))
  }

  func testSmallStepsOfADragAreMetWithinHalfAMillimetre() throws {
    var rng = SplitMix(state: 7)
    for (tip, names, level) in [("palm", Self.arm, nil), ("palm", ["Twist"] + Self.arm, nil), ("ankle", ["Hip", "Knee"], nil), ("ankle", ["Hip", "Knee"], "Ankle")] as [(String, [String], String?)] {
      var worst: Float = 0
      for _ in 0..<1500 {
        let goal = random(names, &rng)
        let target = try LimbSolver(instance(goal), tip: tip, controls: names, at: 0).reach(.zero, rounds: 0).point
        var near = [String: Float]()
        for name in names {
          let c = Self.definition.controls.first { $0.id == name }!
          let least = c.lowest.map { max(c.min, $0.value(near[$0.control] ?? 0)) } ?? c.min
          near[name] = min(c.max, max(least, goal[name]! + .random(in: -3...3, using: &rng)))
        }
        let got = try LimbSolver(instance(near), tip: tip, controls: names, level: level, at: 0).reach(target)
        worst = max(worst, got.miss)
        for (name, value) in got.values {
          let c = Self.definition.controls.first { $0.id == name }!
          XCTAssertTrue((c.min...c.max).contains(value), name)
          if let limit = c.lowest { XCTAssertGreaterThanOrEqual(value, limit.value(got.values[limit.control] ?? 0) - 1e-3) }
        }
      }
      XCTAssertLessThan(worst, 0.0005, "\(tip) with \(names)")
    }
  }

  func testTheAnswerIsThePoseItself() throws {
    let got = try LimbSolver(instance(["Raise": 30, "Elbow": 40]), tip: "palm", controls: Self.arm, at: 0).reach([0.1, 1.25, 0.4])
    let there = try place(got.values, "palm")
    XCTAssertLessThan(simd_distance(there, got.point), 1e-5)
    XCTAssertEqual(got.miss, simd_distance(there, [0.1, 1.25, 0.4]), accuracy: 1e-5)
  }

  func testOutOfReachEndsAtTheNearestPoint() throws {
    var rng = SplitMix(state: 11)
    // No worse than what twenty thousand random poses come nearest with. The last one lies along the
    // limit that Raise sets for Spread.
    for target in [V(1.2, 1.4, 0.3), V(0.3, 1.3, 1.4), V(0.4, 0.2, 0.1), V(0.5, 2.6, 0.2), V(-0.5, 1.5, 0.5)] {
      var nearest = Float.infinity
      for _ in 0..<20_000 {
        let p = try LimbSolver(instance(random(Self.arm, &rng)), tip: "palm", controls: Self.arm, at: 0).reach(.zero, rounds: 0).point
        nearest = min(nearest, simd_distance(p, target))
      }
      let got = try LimbSolver(instance(["Raise": 40, "Spread": 10, "Elbow": 40]), tip: "palm", controls: Self.arm, at: 0).reach(target)
      XCTAssertLessThan(got.miss, nearest + 0.001, "\(target)")
    }
  }

  /// A leg held straight cannot come nearer along itself: every joint only turns it aside. It bends.
  /// Asked for once, a place out of reach is met as near as from any pose the arm could have started
  /// in: from the hanging arm the way there ends at the limit of Spread.
  func testAskedForOnceItEndsAtTheNearestPointFromAnyPose() throws {
    var rng = SplitMix(state: 5)
    for place: V in [[0.05, 1.05, 0.32], [0, 1.05, 0.32], [0.05, 0.95, 0.25], [0.05, 1.05, 0.25], [0.1, 1.15, 0.32], [0, 1.3, 0.25]] {
      let once = try LimbSolver(instance([:]), tip: "palm", controls: Self.arm, at: 0).reach(place)
      for _ in 0..<30 {
        let other = try LimbSolver(instance(random(Self.arm, &rng)), tip: "palm", controls: Self.arm, at: 0).reach(place)
        XCTAssertLessThan(once.miss, other.miss + 0.001, "\(place)")
      }
    }
  }

  func testAStraightLegBendsWhenItIsPushedUp() throws {
    let start = try place([:], "ankle")
    // The hinges move it in one plane only.
    var hip = try place([:], "hip")
    hip.x = start.x
    for up: Float in [0.003, 0.01, 0.05, 0.15, 0.25] {
      let target = start + normalize(hip - start) * up
      let reach = try LimbSolver(instance([:]), tip: "ankle", controls: ["Hip", "Knee"], at: 0).reach(target)
      XCTAssertLessThan(reach.miss, 1e-3, "\(up)")
      XCTAssertGreaterThan(reach.values["Knee"]!, 5)
    }
    // In a drag, too: a millimetre at a time.
    var values: [String: Float] = [:]
    var last = start
    for i in 1...150 {
      let reach = try LimbSolver(instance(values), tip: "ankle", controls: ["Hip", "Knee"], at: 0)
        .reach(start + normalize(hip - start) * Float(i) * 0.001, moved: 0.001)
      values = reach.values
      XCTAssertLessThan(simd_distance(reach.point, last), 0.02)
      last = reach.point
    }
    XCTAssertLessThan(simd_distance(last, start + normalize(hip - start) * 0.15), 1e-3)
  }

  func testALimbNeverJumpsAlongAPath() throws {
    // In and out of reach, over the head, down past the hip and across the body.
    let stops = [V(0.29, 0.85, 0.1), V(0.3, 1.2, 0.5), V(-0.1, 1.3, 0.4), V(0.9, 1.5, 0.3), V(0.3, 2.1, 0.3), V(0.2, 1.4, 0.9), V(0.29, 0.6, 0.0), V(0.35, 1.0, 0.45)]
    for names in [Self.arm, ["Twist"] + Self.arm] {
      var values = ["Raise": Float(5), "Spread": 5, "Elbow": 10]
      var worst: Float = 0
      for (a, b) in zip(stops, stops.dropFirst()) {
        let steps = Int(simd_distance(a, b) / 0.005)
        for i in 0...steps {
          let got = try LimbSolver(instance(values), tip: "palm", controls: names, at: 0).reach(a + (b - a) * Float(i) / Float(steps), moved: 0.005)
          if i > 0 || a != stops[0] { for (k, v) in got.values { worst = max(worst, abs(v - (values[k] ?? 0))) } }
          values = got.values
        }
      }
      // Five millimetres of pointer: a few degrees, at most a dozen beside a fold or a full stretch.
      XCTAssertLessThan(worst, 12, "\(names)")
    }
  }

  func testAFootKeepsItsSoleWhileTheAnkleLetsIt() throws {
    let start: [String: Float] = ["Hip": 10, "Knee": 20, "Ankle": 5]
    let before = try frame(start, "ankle")
    let from = try place(start, "ankle")
    let got = try LimbSolver(instance(start), tip: "ankle", controls: ["Hip", "Knee"], level: "Ankle", at: 0).reach(from + [0, 0.03, 0.03])
    XCTAssertLessThan(got.miss, 0.0005)
    let after = try frame(got.values, "ankle")
    XCTAssertGreaterThan(simd_dot(before.columns.1, after.columns.1), 0.999_99)
    // Pulled far up, the ankle stops at its limit.
    let high = try LimbSolver(instance(start), tip: "ankle", controls: ["Hip", "Knee"], level: "Ankle", at: 0).reach(from + [0, 0.35, 0.1])
    XCTAssertEqual(high.values["Ankle"], 22)
  }

  func testAPullTakesMicroseconds() throws {
    let start = try instance(["Raise": 30, "Spread": 5, "Elbow": 40])
    let from = try place(["Raise": 30, "Spread": 5, "Elbow": 40], "palm")
    let clock = ContinuousClock()
    let time = try clock.measure {
      for i in 0..<200 { _ = try LimbSolver(start, tip: "palm", controls: ["Twist"] + Self.arm, at: 0).reach(from + [Float(i % 7) * 0.001, 0.003, 0]) }
    }
    // Unoptimised test builds are some fifty times slower than a release build.
    XCTAssertLessThan(time / 200, .milliseconds(3))
  }

  func testAnUnknownNameIsAnError() throws {
    XCTAssertThrowsError(try LimbSolver(instance([:]), tip: "nose", controls: Self.arm, at: 0))
    XCTAssertThrowsError(try LimbSolver(instance([:]), tip: "palm", controls: ["Nose"], at: 0))
    XCTAssertThrowsError(try LimbSolver(instance([:]), tip: "palm", controls: Self.arm, level: "Knee", at: 0))
  }
}

private struct SplitMix: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
