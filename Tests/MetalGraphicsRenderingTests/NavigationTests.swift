import XCTest
import simd

@testable import MetalGraphicsRendering

final class NavigationTests: XCTestCase {
  func testGapBetweenMeshesAndOverheadClearance() throws {
    let surface = try CrowdSurface(
      mesh: SceneMesh(
        positions: [
          [-2, 0, -1], [-2, 0, 1], [-0.3, 0, 1], [-0.3, 0, -1],
          [2, 0, -1], [2, 0, 1], [0.3, 0, 1], [0.3, 0, -1],
        ], indices: [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7]), matrix: matrix_identity_float4x4)
    func walk(_ floor: CrowdSurface?, overhead: Float) -> WalkPath? {
      var o = SceneObject(shape: .cube)
      o.transform.position.y = overhead
      return WalkNavigation(
        blocks: [.init(o, matrix_identity_float4x4)],
        floor: WalkerFloor(shape: .flat, relief: 0, surface: floor), radius: 0.3, scale: 1,
        missing: false
      )
      .plan([-1, 0], [1, 0], [1, 0], custom: false)
    }
    XCTAssertNil(walk(nil, overhead: 3))
    XCTAssertTrue(try XCTUnwrap(walk(surface, overhead: 3)).blocked)
    let detour = try XCTUnwrap(walk(nil, overhead: 1))
    XCTAssertGreaterThan(detour.nodes.count, 2)
    XCTAssertEqual(detour.position(6), [1, 0])
    XCTAssertEqual(detour.nodes, walk(nil, overhead: 1)?.nodes)
  }

  func testFingertipContactReachesSkin() throws {
    let (g, mesh) = try CrowdTrack.character.get()
    var o = SceneObject(shape: .mesh)
    o.mesh = mesh
    o.generator = g
    let model = try ModelAnimator(o)
    let other = try ModelAnimator(o)
    XCTAssertEqual(model.fingers.count, 10)
    let digit = try XCTUnwrap(model.fingers.first)
    let t = 48
    let pose = model.inspect(at: t)
    func transform(_ m: SkinMatrix, _ p: V3) -> V3 { m.rotate(p) + V3(m.t.x, m.t.y, m.t.z) }
    let palm = pose.palette[3]
    let axis = normalize(palm.rotate(digit.tip - digit.base))
    let side = normalize(cross(axis, abs(axis.x) < 0.8 ? V3(1, 0, 0) : V3(0, 1, 0)))
    var offset = o.transform
    let head = try XCTUnwrap(other.inspect(at: t).sockets["head"])
    offset.position = transform(palm, digit.tip) + axis * 0.084 + side * 0.054 - head
    var contacts = LimbContacts()
    contacts.begin(t)
    contacts.add(model, o.transform)
    contacts.add(other, offset)
    contacts.solve()
    XCTAssertTrue(model.limbReport(at: t).fingers.contains("leftArm.Index"))
    try model.apply(&o, at: t)
    let skin = try XCTUnwrap(o.deformation)
    XCTAssertEqual(skin.matrices.count, 27)
    let finger = try XCTUnwrap(skin.matrices.dropFirst(17).first)
    XCTAssertTrue(skin.weights.contains { $0.joints.y == 17 && $0.factors.y > 0.9 })
    let pivot = transform(finger, digit.base)
    XCTAssertLessThan(distance(pivot, transform(skin.matrices[3], digit.base)), 0.0001)
    let tip = transform(finger, digit.tip)
    XCTAssertEqual(distance(pivot, tip), distance(digit.base, digit.tip), accuracy: 0.0001)
    XCTAssertGreaterThan(distance(tip, transform(skin.matrices[3], digit.tip)), 0.0001)
  }
}
