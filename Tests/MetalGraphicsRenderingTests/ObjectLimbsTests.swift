import MetalGraphicsGeometry
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Figures and crowds as solid things meet them.
final class ObjectLimbsTests: XCTestCase {
  private typealias V = SIMD3<Float>

  /// How far the points that go with one joint alone are drawn from where its limb has them.
  private func off(_ limbs: ObjectLimbs, _ object: SceneObject) throws -> (most: Float, checked: Int) {
    let mesh = try XCTUnwrap(object.mesh), motion = try XCTUnwrap(object.deformation), (middles, turns) = limbs.places(object), each = limbs.form.count / motion.walkers
    XCTAssertEqual(middles.count, limbs.form.count)
    // The limbs come by the number of their joint, and their points in the order of the mesh.
    var own = [UInt32: [Int]]()
    for (i, w) in motion.weights.enumerated() {
      var best = 0
      for k in 1..<4 where w.factors[k] > w.factors[best] { best = k }
      own[w.joints[best], default: []].append(i)
    }
    let solid = LimbWays(mesh.positions, goes: motion.skin.joints, shares: motion.skin.shares).limbs.map(\.joint)
    XCTAssertEqual(solid.count, each)
    var most: Float = 0, checked = 0
    for walker in 0..<motion.walkers {
      for k in 0..<each {
        let n = walker * each + k, points = try XCTUnwrap(own[UInt32(solid[k])]), form = limbs.forms[limbs.form[n]]
        XCTAssertEqual(points.count, form.count)
        XCTAssertEqual(middles[n].w, 1)
        let q = simd_quatf(vector: turns[n]), at = V(middles[n].x, middles[n].y, middles[n].z)
        for (i, p) in zip(points, form) where motion.weights[i].factors.max() > 0.999 {
          let drawn = object.transform.matrix * SIMD4(motion.vertex(walker * mesh.positions.count + i, of: mesh).position, 1)
          most = max(most, distance(V(drawn.x, drawn.y, drawn.z), at + q.act(p)))
          checked += 1
        }
      }
    }
    return (most, checked)
  }

  func testTheLimbsOfAFigureGoAlong() throws {
    let (g, mesh) = try CrowdTrack.character.get()
    var person = SceneObject(shape: .mesh)
    person.mesh = mesh
    person.generator = g
    person.transform = SceneTransform(position: [1, 0.2, -2], rotation: [0, 40, 0], scale: [1.1, 1.1, 1.1])
    XCTAssertNil(ObjectLimbs(person), "It stands stiff.")
    let animator = try ModelAnimator(person)
    var shown = person
    try animator.apply(&shown, at: 0)
    let limbs = try XCTUnwrap(ObjectLimbs(shown))
    XCTAssertGreaterThan(limbs.form.count, 9)
    XCTAssertLessThan(limbs.form.count, 28)
    for tick in [0, 48, 204] {
      var now = person
      try animator.apply(&now, at: tick)
      let (most, checked) = try off(limbs, now)
      XCTAssertGreaterThan(checked, 1000)
      XCTAssertLessThan(most, 0.02, "Muscles swell, and no more than that.")
    }
    XCTAssertEqual(limbs.places(person).middles.map(\.w), limbs.form.map { _ in 0 }, "Where nothing bends it has none.")
  }

  func testACrowdSharesItsForms() throws {
    var root = SceneObject(shape: .cube, name: "Parade"), c = CrowdSettings()
    c.foreground = false
    c.count = 32
    root.rig = MotionRig(.crowd)
    root.rig?.crowd = c
    let track = try CrowdTrack(c), first = try track.objects(root, at: 0).filter { $0.deformation != nil }, limbs = try first.map { try XCTUnwrap(ObjectLimbs($0)) }
    XCTAssertEqual(limbs.map(\.form.count).reduce(0, +) % 32, 0)
    XCTAssertGreaterThan(limbs.map(\.form.count).reduce(0, +), 32 * 8)
    XCTAssertLessThan(limbs.map(\.forms.count).reduce(0, +), limbs.map(\.form.count).reduce(0, +), "People of one size share them.")
    for tick in [0, 120, 375] {
      let now = try track.objects(root, at: tick).filter { $0.deformation != nil }
      XCTAssertEqual(now.map(\.id), first.map(\.id), "They are found by their names at every tick.")
      for (limbs, object) in zip(limbs, now) {
        let (most, checked) = try off(limbs, object)
        XCTAssertGreaterThan(checked, 1000)
        XCTAssertLessThan(most, 0.02)
      }
    }
  }

  func testWhatHasNoLimbs() throws {
    var plain = SceneObject(shape: .mesh)
    plain.mesh = try SceneObject(shape: .cube).triangleMesh()
    XCTAssertNil(ObjectLimbs(plain))
    let mesh = try XCTUnwrap(plain.mesh)
    try plain.setPointSample(mesh.positions.map { $0 * 2 }, normals: mesh.normals)
    XCTAssertNil(ObjectLimbs(plain), "A cache of points moves each by itself.")
  }
}
