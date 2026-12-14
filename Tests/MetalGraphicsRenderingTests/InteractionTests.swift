import XCTest
import simd

@testable import MetalGraphicsRendering

final class InteractionTests: XCTestCase {
  func testTissueUnderRepeatedContraction() {
    var tissue = MuscleVolume()
    for i in 0..<300 {
      let f = Float(i % 60) / 60
      tissue.step(lengthRatio: 1 - f * 0.17, activation: f, velocity: f)
      XCTAssertLessThan(tissue.volumeError, 0.005)
    }
    XCTAssertGreaterThan(tissue.expansion, 0.1)
  }
  func testFoldedClothSeparatesWithoutMovingPins() {
    let pattern = ClothPattern("test", 0, 0, [0, 2, 0], 1, 1, 6, 6, 0, false)
    let sheet = SheetSolver(pattern)
    let roots = Array(sheet.x.prefix(6))
    sheet.x[35] = sheet.x[0]
    sheet.x[32] = sheet.x[7]
    let midpoint = sheet.x[7]
    XCTAssertEqual(sheet.separate(), 2)
    XCTAssertEqual(roots, Array(sheet.x.prefix(6)))
    XCTAssertEqual(distance(sheet.x[0], sheet.x[35]), pattern.thickness, accuracy: 1e-6)
    XCTAssertEqual(distance(sheet.x[7], sheet.x[32]), pattern.thickness, accuracy: 1e-6)
    XCTAssertLessThan(distance(midpoint, (sheet.x[7] + sheet.x[32]) / 2), 1e-6)
    sheet.x[13] = sheet.x[7]
    sheet.x[32] = pattern.rest[32]
    sheet.x[35] = pattern.rest[35]
    XCTAssertEqual(sheet.separate(), 0)
  }

  private func actor(_ x: Float, _ radius: Float = 0.22) throws -> SceneObject {
    let definition = try AssemblyDefinition(
      source: "",
      recipe: Assembly("Walker") {
        RigControl("push", 0, in: -100...100)
        Joint("base", at: [0, 1, 0])
        Joint("face", parent: "base", at: [0, 0.6, 0])
        Joint("left", parent: "base", at: [-0.1, -0.9, 0])
        Joint("right", parent: "base", at: [0.1, -0.9, 0])
        Part("head", .sphere, on: "face")
        RigOperator.collider(joint: "face", radius: radius)
        RigOperator.balance(hips: "base", feet: ["left", "right"], push: "push", mass: 25)
      })
    var result = SceneObject(shape: .cube)
    result.transform.position.x = x
    result.assembly = try AssemblyInstance(definition)
    return result
  }
  func testSharedWorldRewindPreparationAndObstacles() throws {
    XCTAssertThrowsError(try actor(0, -1))
    let l = try actor(-0.29)
    let c = try actor(0)
    let r = try actor(0.29)
    let actors = [l, c, r]
    let world = try AssemblyWorld(actors)
    world.evaluate(at: 0)
    XCTAssertEqual(world.pose(c.id)?.diagnostics?.actorContacts, 2)
    XCTAssertLessThan(try XCTUnwrap(world.pose(l.id)?.diagnostics).center.x, 0)
    XCTAssertGreaterThan(try XCTUnwrap(world.pose(r.id)?.diagnostics).center.x, 0)
    world.evaluate(at: 16)
    let saved = try XCTUnwrap(world.pose(l.id)?.objects)
    world.evaluate(at: 42)
    world.evaluate(at: 16)
    XCTAssertEqual(world.pose(l.id)?.objects, saved)
    let cache = try AssemblyWorld(actors)
    XCTAssertTrue(try cache.prepareMetal())
    cache.evaluate(at: 16)
    XCTAssertEqual(cache.pose(l.id)?.objects.first?.transform, saved.first?.transform)
    for shape: SceneShape in [.sphere, .cube, .plane] {
      var prop = SceneObject(shape: shape)
      prop.transform = SceneTransform(
        position: shape == .plane ? [0, 1.51, 0] : [0.31, 1.6, 0], scale: [0.3, 0.3, 0.3])
      let test = try AssemblyWorld([c, prop])
      test.evaluate(at: 0)
      XCTAssertGreaterThan(try XCTUnwrap(test.pose(c.id)?.diagnostics).contacts, 0)
    }
  }
}
