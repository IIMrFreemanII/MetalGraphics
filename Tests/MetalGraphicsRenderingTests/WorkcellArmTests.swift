import XCTest
import simd

@testable import MetalGraphicsRendering

final class WorkcellArmTests: XCTestCase {
  func testLoadedHandoffAndReplay() throws {
    let arm = try WorkcellArm()
    let pickup: SIMD3<Float> = [-0.78, 0.79, 0]
    let handoff: SIMD3<Float> = [0.18, 1.13, 0]
    XCTAssertLessThan(distance(arm.center(110), pickup), 0.001)
    XCTAssertGreaterThan(arm.center(211).y, 1.24)
    for tick in [290, 330, 359] {
      XCTAssertLessThan(distance(arm.center(tick), handoff), 0.001)
    }
    var forces = [SIMD3<Float>](repeating: .zero, count: 721)
    for i in 120..<360 { forces[i].y = -9.81 }
    let loaded = try WorkcellArm(reaction: forces)
    XCTAssertEqual(loaded.center(110), arm.center(110))
    let deflection = arm.center(350).y - loaded.center(350).y
    XCTAssertGreaterThan(deflection, 0.003)
    XCTAssertLessThan(deflection, 0.012)
    XCTAssertLessThan(distance(loaded.center(720), arm.center(720)), 0.0001)
    XCTAssertThrowsError(try WorkcellArm(reaction: [.zero]))
    forces[300].z = .nan
    XCTAssertThrowsError(try WorkcellArm(reaction: forces))
    let root = SceneObject(shape: .cube)
    let parts = loaded.parts(root, at: 350, gripping: true)
    let back = arm.parts(root, at: 0, gripping: false)
    XCTAssertEqual(parts.map(\.id), back.map(\.id))
    XCTAssertEqual(Set(parts.map(\.id)).count, parts.count)
    XCTAssertEqual(parts.map { $0.mesh?.id }, back.map { $0.mesh?.id })
    XCTAssertEqual(parts, loaded.parts(root, at: 350, gripping: true))
    let edge = try XCTUnwrap(parts.first { $0.name.hasSuffix("Front jaw graphite") })
    XCTAssertEqual(edge.transform.position.z, 0.09, accuracy: 0.0001)
  }

  func testJawStrokeAndContactLocations() {
    let r = WorkcellArm.padRadius
    for width: Float in [0.045, 0.067, 0.09] {
      let size = SIMD3<Float>(0.045, 0.045, width)
      func gap(_ t: Int) -> Float { WorkcellArm.jawGap(at: t, halfWidth: width) }
      XCTAssertGreaterThan(gap(0), width)
      XCTAssertEqual(gap(720), gap(0))
      for tick in 87...110 { XCTAssertLessThan(gap(tick), gap(tick - 1)) }
      for tick in 110...359 {
        XCTAssertEqual(width - gap(tick), 0.003, accuracy: 1e-6)
      }
      for tick in 360...375 { XCTAssertGreaterThan(gap(tick), gap(tick - 1)) }
      for tick in [0, 96, 110, 359, 365, 720] {
        let pads = WorkcellArm.pads(at: tick, halfSize: size)
        XCTAssertEqual(Set(pads).count, 8)
        for i in 0..<4 {
          let p = pads[i]
          XCTAssertLessThan(abs(p.x) + r, size.x)
          XCTAssertLessThan(abs(p.y) + r, size.y)
          XCTAssertEqual(-p.z - r, gap(tick), accuracy: 1e-6)
          XCTAssertEqual(pads[i + 4], SIMD3(p.x, p.y, -p.z))
        }
      }
    }
  }

  func testSmallestPickupUnderLoad() throws {
    let size = SIMD3<Float>(repeating: 0.045)
    let pickup = SIMD3<Float>(-0.78, 0.79, 0)
    for mass: Float in [0.1, 1, 2.2] {
      var forces = [SIMD3<Float>](repeating: .zero, count: 721)
      // Preload the servos before closure, through the start of the lift.
      for t in 96...120 { forces[t].y = -9.81 * mass }
      let arm = try WorkcellArm(reaction: forces)
      for t in 110...120 {
        for pad in WorkcellArm.pads(at: t, halfSize: size) {
          let relative = arm.center(t) - pickup + pad
          XCTAssertLessThan(abs(relative.x), size.x)
          XCTAssertLessThan(abs(relative.y), size.y)
          XCTAssertLessThan(abs(relative.z) - WorkcellArm.padRadius, size.z)
        }
      }
    }
  }

  func testRenderedPadFacesMatchContactSpheres() throws {
    let arm = try WorkcellArm()
    let root = SceneObject(shape: .cube)
    let prototype = arm.parts(root, at: 0, gripping: false)
    for width: Float in [0.045, 0.09] {
      for tick in [0, 101, 110, 359, 364, 720] {
        let parts = arm.parts(root, at: tick, gripping: tick == 110, halfWidth: width)
        XCTAssertEqual(parts.map { $0.mesh?.id }, prototype.map { $0.mesh?.id })
        let pads = WorkcellArm.pads(at: tick, halfSize: SIMD3(repeating: width))
        for pad in pads {
          let front = pad.z > 0
          let suffix = front ? "Front jaw graphite" : "Back jaw graphite"
          let jaw = try XCTUnwrap(parts.first { $0.name.hasSuffix(suffix) })
          let mesh = try XCTUnwrap(jaw.mesh)
          let p = arm.center(tick) + pad - jaw.transform.position
          let r = WorkcellArm.padRadius
          let face = p.z + (front ? -r : r)
          XCTAssertTrue(
            mesh.positions.contains { v in
              abs(v.z - face) < 1e-6 && abs(v.x - p.x) < r && abs(v.y - p.y) < r
            })
        }
      }
    }
  }
}
