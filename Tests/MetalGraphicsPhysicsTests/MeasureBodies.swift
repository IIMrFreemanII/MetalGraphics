#if !METAL_STAND_IN
import Metal
import XCTest
import simd

@testable import MetalGraphicsPhysics

/// Not kept: numbers for the plan. SCENE=tower|heavy|slope|heap …
final class MeasureBodies: XCTestCase {
  private static let environment = ProcessInfo.processInfo.environment
  private func number(_ name: String, _ other: Double) -> Double { Self.environment[name].flatMap(Double.init) ?? other }

  private func look(_ f: RigidFrame) -> String {
    let p = f.bodies.dropFirst().map(\.position), v = f.bodies.dropFirst().map { length($0.velocity) }.sorted(), n = Float(p.count)
    let wide = p.map { length(SIMD2($0.x, $0.z)) }.sorted()[Int(n * 0.9)], lost = p.filter { $0.y < -0.05 || !$0.y.isFinite }.count
    return String(format: "middle %.3f top %.3f wide %.2f | speed mean %.4f, 9 of 10 below %.4f, most %.3f | lost %d", p.reduce(0) { $0 + $1.y } / n, p.map(\.y).max()!, wide, v.reduce(0, +) / n, v[Int(n * 0.9)], v.last!, lost)
  }

  func testSeeds() throws {
    guard Self.environment["SEEDS"] != nil else { throw XCTSkip("Only by hand.") }
    let corners = (0..<8).map { V($0 & 1 == 0 ? -0.1 : 0.1, $0 & 2 == 0 ? -0.1 : 0.1, $0 & 4 == 0 ? -0.1 : 0.1) }
    for kind in ["boxes", "hulls", "mixed"] {
      let heights = try (1...8).map { seed -> Float in
        let boxes = Scenes.heap(600, side: 8, seed: UInt64(seed))
        let bodies = boxes.indices.map { k -> RigidBody in
          let b = boxes[k]
          return k == 0 || kind == "boxes" || (kind == "mixed" && k % 2 == 0) ? b : RigidBody(shape: .convex(corners), position: b.position, rotation: b.rotation, settings: b.settings)
        }
        let world = try world(bodies)
        return try world.evaluate(at: 600).bodies.map(\.position.y).reduce(0, +) / 600
      }
      print(kind, heights.map { String(format: "%.3f", $0) }.joined(separator: " "), String(format: "mean %.3f", heights.reduce(0, +) / 8))
    }
  }
  func testMeasure() throws {
    guard let scene = Self.environment["SCENE"] else { throw XCTSkip("Only by hand.") }
    let steps = Int(number("STEPS", 4)), ticks = Int(number("TICKS", 1200)), every = Int(number("EVERY", 120)), n = Int(number("N", 10))
    var gravity = V(0, -9.81, 0), bodies = [RigidBody]()
    switch scene {
    case "tower": bodies = Scenes.stack(n)
    case "heavy": bodies = Scenes.stack(n) { $0 == n - 1 ? Float(self.number("MASS", 800)) : 8 }
    case "slope":
      let a = Float(number("ANGLE", 35)) * .pi / 180
      gravity = [9.81 * sin(a), -9.81 * cos(a), 0]
      bodies = Scenes.stack(1, tilt: 0)
    case "thrown":
      // Crates pushed straight along x at an edge: nothing should make them go sideways.
      bodies = [RigidBody(shape: .plane, settings: RigidSettings(mass: 0))] + (0..<n).map { i in
        var one = RigidSettings(mass: 60)
        let lever = V(Float(i % 3 - 1) * 0.25, -0.15 + 0.1 * Float(i % 4), 0)
        one.impulses = [RigidImpulse(tick: 6, impulse: [60 * (1 + 0.5 * Float(i % 9)), 60 * 0.2 * Float(i % 5), 0], lever: lever)]
        return RigidBody(shape: .box(half: V(repeating: 0.25)), position: [0, 0.25, 3 * Float(i)], settings: one)
      }
    default: bodies = Scenes.heap(n, side: Int(number("SIDE", 16)))
    }
    let world = try BodyWorld(bodies, gravity: gravity, duration: ticks, steps: steps)
    var spent = 0.0
    for t in stride(from: every, through: ticks, by: every) {
      let start = Date()
      _ = try world.poseBuffer(at: t)
      let took = Date().timeIntervalSince(start) * 1000
      spent += took
      let f = try world.evaluate(at: t), s = world.numbers(at: t)
      print(String(format: "tick %4d %.2f ms (gpu %.2f) colours %d left %d levels %x pairs %d points %d known %d deepest %.2f mm sunk %d retries %d", t, took / Double(every), world.tickMilliseconds, s.colors, s.left, s.levels, f.pairs, f.points, s.known, f.penetration * 1000, s.sunk, world.retries), look(f))
      if scene == "thrown" {
        let side = f.bodies.indices.dropFirst().map { abs(f.bodies[$0].position.z - 3 * Float($0 - 1)) }
        let tilt = f.bodies.dropFirst().map { acos(min(1, abs($0.rotation.act([0, 0, 1]).z))) * 57.3 }
        if t == ticks {
          let order = tilt.indices.sorted { tilt[$0] > tilt[$1] }
          print("   worst:", order.prefix(8).map { String(format: "%d by %.1f", $0 + 1, tilt[$0]) }.joined(separator: ", "))
          let i = Int(number("WHICH", Double(order[0] + 1)))
          for k in [5, 7, 8, 48, 49, 50, 51, 52, 60] where k <= ticks {
            let b = try world.body(i, at: k), all = try world.evaluate(at: k)
            _ = all
            print(String(format: "   %d at %d: %.4f %.4f %.5f  speed %.3f %.3f %.4f  spin %.4f %.4f %.3f", i, k, b.position.x, b.position.y, b.position.z - 3 * Float(i - 1), b.velocity.x, b.velocity.y, b.velocity.z, b.angular.x, b.angular.y, b.angular.z))
          }
        }
        print(String(format: "   sideways: mean %.1f mm, most %.1f mm; tilted: mean %.2f, most %.2f degrees", side.reduce(0, +) / Float(n) * 1000, side.max()! * 1000, tilt.reduce(0, +) / Float(n), tilt.max()!))
      }
      if scene == "slope" { print(String(format: "   slid %.4f m, now %.4f m/s", f.bodies[1].position.x, f.bodies[1].velocity.x)) }
    }
    if Self.environment["FAST"] != nil {
      let last = try world.evaluate(at: ticks), i = last.bodies.indices.max { length(last.bodies[$0].velocity) < length(last.bodies[$1].velocity) }!
      for t in stride(from: 0, through: ticks, by: 20) {
        let b = try world.body(i, at: t)
        print(String(format: "  body %d tick %d at %.3f %.3f %.3f  speed %.2f %.2f %.2f  spin %.2f %.2f %.2f", i, t, b.position.x, b.position.y, b.position.z, b.velocity.x, b.velocity.y, b.velocity.z, b.angular.x, b.angular.y, b.angular.z))
      }
      print("fast:", last.bodies.filter { length($0.velocity) > 0.05 }.count)
    }
    print(String(format: "all %.2f s, %d MB, %d submissions, %d dispatches a tick", spent / 1000, world.allocatedBytes >> 20, world.submissions, world.dispatches / ticks))
  }
}
#endif
