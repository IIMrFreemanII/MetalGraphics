import XCTest
import simd
@testable import MetalGraphicsPhysics

/// Cloth over things of every form: it lies on them, and nothing of them comes out between its points.
final class ClothFormTests: XCTestCase {
  private static let fabric = ClothSettings(weight: 0.2, stretch: 5000, shear: 100, bend: 1e-5, thickness: 0.001)
  /// Lets a sheet with triangles of 2 cm fall over a body. The body never gets nearer to it than a twentieth of a millimetre, at its points and in the middle of its edges and triangles, and it never goes through
  /// itself. With `rests` nothing of it that lies on the body moves any more two seconds after that: what hangs down may still swing.
  private func cover(_ name: String, _ body: RigidBody, high: Float, rests: Bool = false, line: UInt = #line, _ distance: (RigidPose) -> (V) -> Float) throws {
    let sheet = Cloths.sheet(0.7, 0.7, 0.02) { [$0 + 0.013, high, -$1 + 0.007] }, cloth = Cloths.cloth(sheet, Self.fabric), world = try world([Scenes.floor, body], cloths: [cloth])
    for tick in [40, 80, 120, 180, 240] {
      let x = try world.points(of: 0, at: tick), far = distance(try world.body(1, at: tick))
      var places = x
      for t in sheet.triangles {
        let (a, b, c) = (x[Int(t.x)], x[Int(t.y)], x[Int(t.z)])
        places += [(a + b) / 2, (b + c) / 2, (c + a) / 2, (a + b + c) / 3]
      }
      let near = places.map(far).min()!
      XCTAssertGreaterThan(near, 0.00005, "\(name) at tick \(tick)", line: line)
      XCTAssertEqual(world.numbers(at: tick).tangles, 0, "\(name) at tick \(tick)", line: line)
      XCTAssertLessThan(near, 0.002, "\(name) at tick \(tick): it lies on it.", line: line)
    }
    guard rests else { return }
    let x = try world.points(of: 0, at: 480), v = try world.speeds(of: 0, at: 480), far = distance(try world.body(1, at: 480)), lies = x.indices.filter { far(x[$0]) < 0.003 }
    XCTAssertGreaterThan(lies.count, 3, name, line: line)
    XCTAssertLessThan(lies.map { length(v[$0]) }.max()!, 0.03, name, line: line)
  }
  /// How far a place is from the form of a body; what is more than a centimetre outside of all of it is not looked at closely.
  private static func form(_ form: Form, _ body: RigidBody) -> (RigidPose) -> (V) -> Float {
    { pose in
      let there = Form(positions: form.points(body, pose), indices: form.indices)
      var low = V(repeating: .infinity), high = -low
      for p in there.positions { low = simd_min(low, p); high = simd_max(high, p) }
      return { p in
        let off = length(simd_max(simd_max(low - p, p - high), .zero))
        return off > 0.01 ? off : there.distance(p)
      }
    }
  }

  func testBall() throws {
    for r in [Float(0.012), 0.05, 0.15] { try cover("ball \(r)", Scenes.body(.sphere(r), [0, 0.3, 0], 0), high: 0.32 + r) { _ in { length($0 - [0, 0.3, 0]) - r } } }
  }
  func testCapsule() throws {
    let turn = simd_quatf(angle: 0.5 * .pi, axis: [0, 0, 1])
    for r in [Float(0.006), 0.03] {
      try cover("capsule \(r)", Scenes.body(.capsule(radius: r, halfLength: 0.15), [0, 0.3, 0], 0, turned: turn), high: 0.32 + r) { _ in { p in length(p - [min(0.15, max(-0.15, p.x)), 0.3, 0]) - r } }
    }
  }
  func testBox() throws {
    for half in [V(0.1, 0.1, 0.1), V(0.15, 0.01, 0.1), V(0.004, 0.1, 0.15)] {
      try cover("box \(half)", Scenes.body(.box(half: half), [0, 0.3, 0], 0, turned: simd_quatf(angle: 0.3, axis: [0, 1, 0])), high: 0.32 + half.y) { pose in
        { p in let q = abs(pose.rotation.inverse.act(p - pose.position)) - half; return length(simd_max(q, .zero)) + min(0, q.max()) }
      }
    }
  }
  func testHull() throws {
    // Eight faces, on a corner.
    let r: Float = 0.12, points = [V(r, 0, 0), V(-r, 0, 0), V(0, r, 0), V(0, -r, 0), V(0, 0, r), V(0, 0, -r)]
    let form = Form(positions: points, indices: [0, 2, 4, 4, 2, 1, 1, 2, 5, 5, 2, 0, 4, 3, 0, 1, 3, 4, 5, 3, 1, 0, 3, 5])
    try cover("hull", Scenes.body(.convex(points), [0, 0.3, 0], 0), high: 0.44) { pose in
      let there = Form(positions: points.map { pose.position + pose.rotation.act($0) }, indices: form.indices)
      return { there.distance($0) }
    }
  }
  func testWhatStandsAsItIs() throws {
    let ring = Form.ring(0.12, 0.02, 24, 8), a = try ring.body([0, 0.3, 0])
    try cover("ring", a, high: 0.34, Self.form(ring, a))
    let stairs = Form.stairs(3, 0.08, 0.08, 0.3).moved([-0.12, 0.08, 0]), b = try stairs.body()
    try cover("stairs", b, high: 0.34, Self.form(stairs, b))
  }
  func testWhatIsLooseAsItIs() throws {
    let cup = Form.cup(0.06, 0.08, 0.16, 0.012, 24), a = try cup.body([0, 0.001, 0], 2)
    try cover("cup", a, high: 0.2, rests: true, Self.form(cup, a))
    guard !Cloths.isSlow else { return }
    let stairs = Form.stairs(3, 0.06, 0.06, 0.2).moved([-0.09, 0.06, 0]), b = try stairs.body([0, 0.001, 0], 2)
    try cover("loose stairs", b, high: 0.24, rests: true, Self.form(stairs, b))
  }
  /// A ball of few triangles and of many, with each of its six sides joined to the next or, by rounding, not quite: the cloth is on the side that it comes from, and comes to rest.
  func testABallOfTriangles() throws {
    for (many, isOpen) in Cloths.isSlow ? [(40, true)] : [(7, false), (7, true), (40, false), (40, true)] {
      let r: Float = 0.12, ball = Self.round(many, r, isOpen: isOpen)
      try cover("\(12 * many * many) triangles, \(isOpen ? "open" : "closed")", try ball.body([0, 0.001, 0], 2), high: 0.26, rests: true) { pose in
        // The middle of a triangle lies this much deeper than its corners.
        let deep = r * (1 - cos(.pi / 4 / Float(many)))
        return { p in length(p - pose.position) - r + 1.5 * deep }
      }
    }
  }
  /// A ball that all else meets as a hull with twelve corners: cloth lies on the ball itself, whether that stands or is loose, and nothing of it shows through.
  func testWhatOnlyStandsForAThing() throws {
    let r: Float = 0.12, ball = Self.round(12, r, isOpen: false), points = ball.positions.map { $0 - [0, r, 0] }, shape = RigidShape.convex(fitting: points, corners: 12)
    let one = BodyCover { (points, ball.indices) }, deep = r * (1 - cos(.pi / 48))
    for mass: Float in Cloths.isSlow ? [2] : [0, 2] {
      var body = Scenes.body(shape, [0, 0.12, 0], mass)
      body.cover = one
      try cover("a ball of \(mass) kg", body, high: 0.26, rests: mass > 0) { pose in { length($0 - pose.position) - r + 1.5 * deep } }
    }
    // With what cannot be met, and with nothing, cloth keeps to the hull: that lies far inside of the ball here and there.
    for cover in Cloths.isSlow ? [BodyCover { nil }] : [BodyCover { nil }, BodyCover { ([.zero], []) }] {
      var body = Scenes.body(shape, [0, 0.12, 0], 0)
      body.cover = cover
      let sheet = Cloths.sheet(0.7, 0.7, 0.02) { [$0 + 0.013, 0.26, -$1 + 0.007] }, world = try world([Scenes.floor, body], cloths: [Cloths.cloth(sheet, Self.fabric)])
      XCTAssertLessThan(try world.points(of: 0, at: 180).map { length($0 - [0, 0.12, 0]) - r }.min()!, -0.005)
    }
  }
  /// A ball out of a cube of squares.
  private static func round(_ many: Int, _ r: Float, isOpen: Bool) -> Form {
    var ball = Form()
    for f in 0..<6 {
      let first = ball.positions.count, k = f / 2, up: Float = f % 2 == 0 ? 1 : -1
      for j in 0...many {
        for i in 0...many {
          let u = tan((Float(i) / Float(many) - 0.5) * 0.5 * .pi), v = tan((Float(j) / Float(many) - 0.5) * 0.5 * .pi)
          var q = V.zero
          (q[k], q[(k + 1) % 3], q[(k + 2) % 3]) = (up, u, v * up)
          let at = normalize(q) * r + [0, r, 0]
          ball.positions.append(isOpen ? at + 3e-7 * V(Float(f), Float(f % 3), Float(f % 2)) : (at * 1e5).rounded(.toNearestOrAwayFromZero) / 1e5)
        }
      }
      for j in 0..<many { for i in 0..<many { let k = first + j * (many + 1) + i; ball.quad(k, k + 1, k + many + 2, k + many + 1) } }
    }
    return ball
  }
}
