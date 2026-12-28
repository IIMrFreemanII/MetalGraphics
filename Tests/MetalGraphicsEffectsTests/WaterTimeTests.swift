#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// How long a million particles of water take. Nothing else may run beside these (`alone` in Tools/test.json).
final class WaterTimeTests: XCTestCase {
  func testAMillionParticlesInTime() throws {
    guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    let box = try WaterBox(size: [2.4, 1.2, 1.2], cell: 0.015, closed: .all)
    func median(_ times: [Double]) -> Double { times.sorted()[times.count / 2] }
    for spray in [nil, WaterSpray()] {
      let solver = try WaterSolver(box, spray: spray, on: device), surface = try WaterSurface(on: device)
      // A dam breaks, runs against the far wall and comes back.
      try solver.fill([WaterFill(shape: .box(half: [0.18, 0.5, 2]), position: box.origin + [0.18, 0.5, 0])])
      var steps = [Double](), surfaces = [Double](), count = 0, triangles = 0
      for step in 0..<120 {
        try solver.step()
        guard step % 4 == 3 else { continue }
        steps.append(try solver.state().milliseconds)
        let picture = try solver.picture(), mesh = try surface.make(picture)
        surfaces.append(surface.milliseconds)
        (count, triangles) = (picture.count, mesh.triangleCount)
      }
      let step = median(steps), made = median(surfaces)
      print("MEASURED \(count) particles\(spray == nil ? "" : " with spray"): a step \(step) ms (at most \(steps.max()!)), the surface of \(triangles) triangles \(made) ms")
      XCTAssertGreaterThan(count, 1_000_000)
      // On an M4 Max; the limits leave room for a machine that is busy. A rented RTX 4090 took 5 ms for the step and 19 ms for the surface.
      XCTAssertLessThan(step, 15)
      #if !METAL_STAND_IN
      XCTAssertLessThan(made, 15)
      #endif
    }
  }
}
