import MetalGraphicsGeometry
import MetalGraphicsNodes
import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

/// Objects that are ropes: what is drawn of them, and how they are laid from what they are tied to.
final class ObjectRopeTests: XCTestCase {
  typealias V = SIMD3<Float>

  /// A curve through places with a round surface, 2 cm thick.
  private func cable(_ points: [V] = [[-1, 0, 0], [-0.35, 0.5, 0.2], [0.35, 0, 0], [1, 0.5, 0]], _ transform: SceneTransform = .init(), closed: Bool = false, _ more: (inout RigidRope) -> Void = { _ in }) throws -> SceneObject {
    var object = SceneObject(shape: .cube, transform: transform)
    object.name = "Cable"
    var graph = GeometryGraph.list(from: .curve)
    try graph.set("curve", "points", .numbers(points.flatMap { [Double($0.x), Double($0.y), Double($0.z)] }))
    try graph.set("curve", "closed", .flag(closed))
    let sweep = try graph.insert(.sweep)
    try graph.set(sweep, "radius", .number(0.01))
    try object.setOperations(graph)
    try object.workOut()
    var settings = RigidSettings(mass: 1), rope = RigidRope()
    more(&rope)
    settings.rope = rope
    object.physics = settings
    return object
  }
  /// Where all points of an object are in the world, and its triangles.
  private func points(_ object: SceneObject) throws -> (at: [V], normals: [V], indices: [UInt32]) {
    var object = object
    try object.freezeDeformation()
    let mesh = try XCTUnwrap(object.mesh), m = object.transform.matrix, up = m.inverse.transpose
    return (mesh.positions.map { let q = m * SIMD4($0, 1); return [q.x, q.y, q.z] }, mesh.normals.map { let q = up * SIMD4($0, 0); return normalize([q.x, q.y, q.z]) }, mesh.indices)
  }
  private func rows(_ rope: BodyRope, _ move: (Int, inout RigidBody) -> Void = { _, _ in }) -> (at: [SIMD4<Float>], turns: [SIMD4<Float>]) {
    var bodies = rope.bodies
    for i in bodies.indices { move(i, &bodies[i]) }
    return (bodies.map { SIMD4($0.position, 0) }, bodies.map(\.rotation.vector))
  }
  private let scales: [V] = [.one, [0.8, 0.8, 0.8], [1.5, 0.7, 1.1], [-1, 1, 1], [1.2, -0.8, 1]]

  /// Where nothing has moved yet, the rope lies as the object does, however that stands and whatever its size is.
  func testAtTheBeginningItIsTheObject() throws {
    for scale in scales {
      for closed in [false, true] {
        let object = try cable(closed ? [[1, 0, 0], [0, 0, 1], [-1, 0, 0], [0, 0, -1]] : [[-1, 0, 0], [-0.35, 0.5, 0.2], [0.35, 0, 0], [1, 0.5, 0]], .init(position: [0.3, 1, -0.2], rotation: [20, 35, -10], scale: scale), closed: closed)
        let made = try ObjectRope(object), rope = made.links(of: object), (at, turns) = rows(rope)
        XCTAssertEqual(made.isClosed, closed)
        XCTAssertEqual(rope.bodies.count, made.joints.count - (closed ? 0 : 1))
        XCTAssertEqual(made.radius, 0.01 * simd_abs(scale).sum() / 3, accuracy: 1e-6)
        var shown = object
        made.show(on: &shown, rope, at, turns)
        let now = try points(shown)
        shown.deformation = nil
        let still = try points(shown)
        XCTAssertLessThan(zip(now.at, still.at).map { distance($0, $1) }.max()!, 2e-6)
        // The surface lies about the joints, and looks out.
        for joint in rope.joints { XCTAssertLessThan(now.at.map { distance($0, joint) }.min()!, 0.02) }
        // A mirrored object has its triangles the other way round.
        let side: Float = scale.x * scale.y * scale.z < 0 ? -1 : 1
        let least = stride(from: 0, to: now.indices.count, by: 3).map { t -> Float in
          let v = (0..<3).map { Int(now.indices[t + $0]) }, n = normalize(cross(now.at[v[1]] - now.at[v[0]], now.at[v[2]] - now.at[v[0]])) * side
          return v.map { dot(n, now.normals[$0]) }.min()!
        }.min()!
        XCTAssertGreaterThan(least, 0.5, "scale \(scale), closed \(closed)")
        // It is the surface of the object itself, but for how many pieces that has along its curve.
        let old = try points(object).at, far = old.map { p in now.at.map { distance($0, p) }.min()! }.max()!
        XCTAssertLessThan(far, 0.03)
      }
    }
  }

  /// Links that turn against each other bend the surface between them, round and as thick as it was.
  func testItBendsWithItsLinks() throws {
    let object = try cable([[0, 2, 0], [0, 1, 0]], .init(position: [0.3, 0, 0.1], rotation: [0, 40, 0], scale: [0.5, 1, 0.5])) { $0.links = 12 }, made = try ObjectRope(object), rope = made.links(of: object)
    XCTAssertEqual(made.joints.count, 13)
    // Once around: the links are the sides of a figure with twelve corners.
    let side: Float = 1.0 / 12, wide = side / 2 / sin(.pi / 12), middle = V(1, 1, 1), step = 2 * Float.pi / 12
    func corner(_ i: Int) -> V { let a = step * (Float(i) - 0.5); return middle + V(cos(a), sin(a), 0) * wide }
    let (at, turns) = rows(rope) { i, b in
      b.position = (corner(i) + corner(i + 1)) / 2
      b.rotation = simd_quatf(from: normalize(rope.joints[1] - rope.joints[0]), to: normalize(corner(i + 1) - corner(i))) * b.rotation
    }
    var shown = object
    made.show(on: &shown, rope, at, turns)
    let now = try points(shown).at, thick = made.radius
    // The circle through its corners. Both ends are loose, and bend less.
    let far = now.compactMap { p -> Float? in
      let q = p - middle, out = length(SIMD2(q.x, q.y)) - wide, round = atan2(q.y, q.x) / step + 0.5
      guard round > 1.01 || round < -1.01 else { return nil }
      return (out * out + q.z * q.z).squareRoot()
    }
    XCTAssertEqual(thick, 0.01 * 2 / 3, accuracy: 1e-6)
    // The surface was 5 mm thick across, and 10 mm along the axis that has no scale of its own.
    XCTAssertGreaterThan(far.count, 100)
    XCTAssertGreaterThan(far.min()!, 0.7 * thick)
    XCTAssertLessThan(far.max()!, 1.01 * 0.005 + 1e-4)
    XCTAssertTrue(now.allSatisfy { $0.x.isFinite })
  }

  /// One that can tear is closed where it has torn, and none of it stays between both ends.
  func testItTears() throws {
    let object = try cable([[0, 2, 0], [0, 1, 0]]) { $0.links = 10; $0.snapsAt = 100 }, made = try ObjectRope(object), rope = made.links(of: object)
    let (at, turns) = rows(rope) { i, b in if i >= 4 { b.position.y -= 1 } }
    var shown = object, whole = object
    made.show(on: &shown, rope, at, turns, parted: [4])
    let now = try points(shown), high = now.at.filter { $0.y > 1.3 }, low = now.at.filter { $0.y <= 1.3 }
    XCTAssertEqual(high.map(\.y).min()!, 1.6, accuracy: 1e-5)
    XCTAssertEqual(low.map(\.y).max()!, 0.6, accuracy: 1e-5)
    for t in stride(from: 0, to: now.indices.count, by: 3) { XCTAssertLessThan((0..<3).map { now.at[Int(now.indices[t + $0])].y }.max()! - (0..<3).map { now.at[Int(now.indices[t + $0])].y }.min()!, 0.1) }
    // The mesh stays the same one: a moment with another tear has as many points.
    made.show(on: &whole, rope, rows(rope).at, turns)
    XCTAssertEqual(whole.mesh?.id, shown.mesh?.id)
    XCTAssertEqual(whole.deformation?.count, shown.deformation?.count)
  }

  func testWhatIsNoRope() throws {
    func refusal(_ object: SceneObject) -> String? {
      do { _ = try ObjectRope(object); return nil } catch { return error.localizedDescription }
    }
    var cube = SceneObject(shape: .cube)
    cube.name = "Cube"
    XCTAssertEqual(refusal(cube), "Cube has no curve with a surface along it, so it is no rope.")
    var steps = GeometryGraph.list()
    try steps.insert(.subdivide)
    try cube.setOperations(steps)
    XCTAssertEqual(refusal(cube), "Cube has no curve with a surface along it, so it is no rope.")
    XCTAssertNil(refusal(try cable()))
    // Steps after the surface work on it as before, also the ones that a rope is made of.
    var thick = try cable()
    try thick.changeOperations { try $0.graph.insert(.subdivide) }
    XCTAssertNil(refusal(thick))
  }

  /// One with a length hangs between what it is tied to, and is laid again when that has moved; of one that somebody drew only the ends move.
  func testItIsLaidWhereItIsTiedTo() throws {
    var post = SceneObject(shape: .cube, transform: .init(position: [-1, 2, 0], scale: [0.1, 0.1, 0.1])), other = SceneObject(shape: .cube, transform: .init(position: [1, 2, 0], rotation: [0, 0, 90]))
    func world(_ o: SceneObject, _ p: V) -> V { let q = o.transform.matrix * SIMD4(p, 1); return [q.x, q.y, q.z] }
    for length in [Float(3), nil] {
      var rope = try cable([[-1, 0, 0], [0, -1, 0], [1, 0, 0]], .init(position: [0, 2, 0], rotation: [0, 180, 0], scale: [2, 2, 2])) {
        $0.first = .init(target: post.id, at: [0.5, 0, 0])
        $0.last = .init(target: other.id, at: [0, 0.5, 0])
        $0.length = length
      }
      let drawn = rope.curvePoints!, word = rope.links(among: [post, other, rope])
      XCTAssertNotNil(word)
      XCTAssertNil(rope.links(among: [rope]), "Neither is there.")
      XCTAssertTrue(rope.layRope(among: [post, other, rope]))
      func check() throws {
        let places = rope.curvePoints!.map { world(rope, $0) }
        XCTAssertLessThan(distance(places.first!, world(post, [0.5, 0, 0])), 1e-5)
        XCTAssertLessThan(distance(places.last!, world(other, [0, 0.5, 0])), 1e-5)
        if let length {
          XCTAssertEqual(places.count, 9)
          let joints = try ObjectRope(rope).links(of: rope).joints, whole = (1..<joints.count).map { distance(joints[$0], joints[$0 - 1]) }.reduce(0, +)
          // Links cut the corners of the curve that they lie along.
          XCTAssertEqual(whole, length, accuracy: 0.001 * length)
        } else {
          XCTAssertEqual(rope.curvePoints![1], drawn[1])
        }
        XCTAssertFalse(rope.layRope(among: [post, other, rope]), "It lies as it should.")
      }
      try check()
      let now = rope.links(among: [post, other, rope])
      XCTAssertEqual(now, word, "How it lies is no matter of where its ends are.")
      other.transform.position += [0.2, 0.5, 0.3]
      XCTAssertNotEqual(rope.links(among: [post, other, rope]), now)
      let mesh = rope.mesh?.id
      try rope.workOut(among: [post, other, rope])
      XCTAssertNotEqual(rope.mesh?.id, mesh)
      try check()
      other.transform.position -= [0.2, 0.5, 0.3]
    }
    // With a loose end it lies straight out from the other one when it is to be longer or shorter, the way that it did.
    var line = try cable([[0, 0, 0], [0, -1, 0]], .init(position: [0.5, 2, 0], scale: [2, 2, 2])) {
      $0.first = .init(target: post.id, at: [0, -0.5, 0])
      $0.last = nil
      $0.length = 1.5
    }
    post.transform.position = [0.5, 2.05, 0]
    XCTAssertTrue(line.layRope(among: [post, line]))
    XCTAssertEqual(line.curvePoints!.count, 2)
    XCTAssertLessThan(distance(world(line, line.curvePoints![1]), [0.5, 0.5, 0]), 1e-5)
    XCTAssertFalse(line.layRope(among: [post, line]))
    (line.physics!.rope!.first, line.physics!.rope!.last) = (nil, RigidRope.End())
    line.physics!.rope!.length = 1
    XCTAssertTrue(line.layRope(among: [post, line]))
    XCTAssertLessThan(distance(world(line, line.curvePoints![0]), [0.5, 1.5, 0]), 1e-5)
    XCTAssertLessThan(distance(world(line, line.curvePoints![1]), [0.5, 0.5, 0]), 1e-5)
  }

  /// One that is nearly straight hangs by the little that it is longer than the way.
  func testATautOne() throws {
    for (length, apart) in [(Float(2.02), Float(2)), (2.002, 2), (5, 2), (2, 2.5)] {
      var rope = try cable([[0, 1, 0], [1, 1, 0]]) { $0.length = length }
      try rope.changeOperations { try $0.graph.set("curve", "points", .numbers([0, 1, 0, Double(apart), 1, 0])) }
      XCTAssertTrue(rope.layRope(among: [rope]))
      XCTAssertFalse(rope.layRope(among: [rope]))
      try rope.workOut(among: [rope])
      let deep = 1 - rope.curvePoints!.map(\.y).min()!, formula = RopeLine.hanging(from: [0, 1, 0], to: [apart, 1, 0], length: length, places: 101).map { 1 - $0.y }.max()!
      XCTAssertEqual(deep, formula, accuracy: 0.004 * formula + 1e-5, "\(length) m over \(apart) m")
      let joints = try ObjectRope(rope).links(of: rope).joints
      XCTAssertEqual((1..<joints.count).reduce(0) { $0 + distance(joints[$1], joints[$1 - 1]) }, max(length, apart), accuracy: 0.001 * length)
    }
  }

  /// With a loose end it goes along with what holds the other one, as it lies.
  func testALooseEnd() throws {
    var hand = SceneObject(shape: .cube, transform: .init(position: [-1, 2, 0]))
    let drawn: [V] = [[-1, 2, 0], [-0.3, 1.4, 0.2], [0.5, 1.6, 0], [1, 1, 0]]
    for (isLast, hasLength) in [(false, false), (true, false), (false, true), (true, true)] {
      let points = isLast ? Array(drawn.reversed()) : drawn
      var whip = try cable(points)
      let long = try ObjectRope(whip).links(of: whip).joints, length = (1..<long.count).reduce(0) { $0 + distance(long[$1], long[$1 - 1]) }
      let end = RigidRope.End(target: hand.id, at: .zero)
      (whip.physics!.rope!.first, whip.physics!.rope!.last) = isLast ? (nil, end) : (end, nil)
      if hasLength { whip.physics!.rope!.length = length }
      XCTAssertFalse(whip.layRope(among: [hand, whip]), "It lies where it is held, and is as long as it should be.")
      hand.transform.position += [0.5, 0.3, -1]
      XCTAssertTrue(whip.layRope(among: [hand, whip]))
      XCTAssertLessThan(zip(whip.curvePoints!, points).map { distance($0, $1 + [0.5, 0.3, -1]) }.max()!, 1e-5)
      hand.transform.position -= [0.5, 0.3, -1]
    }
  }

  /// It goes with the object, whose place is no matter of its mesh.
  func testItIsMovedAsItIs() throws {
    var object = try cable([[0, 2, 0], [0.3, 1, 0], [1, 1, 0]], .init(rotation: [0, 30, 0]))
    let made = try ObjectRope(object), before = made.links(of: object)
    XCTAssertEqual(before.bodies.reduce(0) { $0 + $1.settings.mass }, BodyRope.weight(radius: 0.01) * (1..<before.joints.count).reduce(0) { $0 + distance(before.joints[$1], before.joints[$1 - 1]) }, accuracy: 1e-4)
    object.transform.position += [1, 0, 2]
    object.transform.rotation = [10, 50, 5]
    object.physics?.rope?.weight = 2
    let after = made.links(of: object), turn = object.transform.turn * simd_quatf(angle: -.pi / 6, axis: [0, 1, 0])
    for (a, b) in zip(before.joints, after.joints) { XCTAssertLessThan(distance(turn.act(a) + object.transform.position, b), 1e-5) }
    XCTAssertGreaterThan(after.bodies[0].settings.mass, 5 * before.bodies[0].settings.mass)
  }

  /// What an app from before would not know is in a file of a version that it does not read.
  func testFiles() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), url = folder.appendingPathComponent("a.scene")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    struct Header: Decodable { let version: Int }
    func version(_ scene: RenderScene) throws -> Int {
      try scene.save(to: url)
      XCTAssertEqual(try RenderScene.load(from: url).objects.map(\.physics), scene.objects.map(\.physics))
      return try JSONDecoder().decode(Header.self, from: Data(contentsOf: url)).version
    }
    var post = SceneObject(shape: .cube), ball = SceneObject(shape: .sphere, transform: .init(position: [0, -2, 0]))
    (post.physics, ball.physics) = (RigidSettings(mass: 0), RigidSettings(mass: 1))
    var scene = RenderScene(objects: [post, ball], lights: [], shadowsEnabled: true)
    scene.bodies = BodySettings()
    XCTAssertEqual(try version(scene), 20)
    scene.objects[1].physics?.joints = [RigidJoint(target: post.id, kind: .ball)]
    XCTAssertEqual(try version(scene), 22)
    // Joints of before stay what they were.
    scene.bodies = BodySettings(linked: nil)
    XCTAssertEqual(try version(scene), 20)
    XCTAssertNil(try RenderScene.load(from: url).bodies?.linked)
    scene.objects[1].physics?.joints[0].snapsAt = 50
    XCTAssertEqual(try version(scene), 22)
    scene.objects[1].physics?.joints = []
    scene.objects.append(try cable { $0.first = .init(target: post.id, at: [0, -0.5, 0]) })
    XCTAssertEqual(try version(scene), 22)
    scene.objects[2].physics?.rope?.last?.target = UUID()
    XCTAssertThrowsError(try scene.validate()) { XCTAssertTrue($0.localizedDescription.contains("tied to something that is not there")) }
    let own = scene.objects[2].id
    scene.objects[2].physics?.rope?.last?.target = own
    XCTAssertThrowsError(try scene.validate())
  }
}
