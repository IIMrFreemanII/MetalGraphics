import XCTest
import simd

@testable import MetalGraphicsPhysics

/// What tests of joints that are solved at once put into their worlds.
extension Scenes {
  /// A capsule from one point to another.
  static func link(_ a: V, _ b: V, _ mass: Float, _ radius: Float = 0.01, _ more: (inout RigidSettings) -> Void = { _ in }) -> RigidBody {
    let l = distance(a, b)
    return body(.capsule(radius: radius, halfLength: l / 2), (a + b) / 2, mass, turned: simd_quatf(from: [0, 1, 0], to: (b - a) / l), more)
  }
  /// Where a place in the world is on a body.
  static func on(_ b: RigidBody, _ p: V) -> V { b.rotation.inverse.act(p - b.position) }
  /// Joins the first to the second at a place in the world.
  static func join(_ a: inout RigidBody, _ b: RigidBody, _ at: V, _ kind: RigidJointKind = .ball, _ axis: V = [0, 0, 1], _ more: (inout RigidJoint) -> Void = { _ in }) {
    var joint = RigidJoint(target: b.id, kind: kind, anchor: on(a, at), otherAnchor: on(b, at), axis: a.rotation.inverse.act(axis))
    more(&joint)
    a.settings.joints.append(joint)
  }
  /// Capsules along points, each joined to the one before it, and the first and the last to other things.
  static func rope(_ p: [V], _ mass: Float, radius: Float = 0.01, from: RigidBody? = nil, to: RigidBody? = nil, _ each: (inout RigidJoint) -> Void = { _ in }) -> [RigidBody] {
    var all = (0..<p.count - 1).map { link(p[$0], p[$0 + 1], mass, radius) }
    if let from { join(&all[0], from, p[0], .ball, [0, 0, 1], each) }
    for k in 1..<max(1, all.count) { join(&all[k], all[k - 1], p[k], .ball, [0, 0, 1], each) }
    if let to { join(&all[all.count - 1], to, p[p.count - 1], .ball, [0, 0, 1], each) }
    return all
  }
  static func post(_ at: V) -> RigidBody { body(.sphere(0.005), at, 0) { $0.mask = 0 } }
  /// Knots with ropes between them, `n` by `n` meshes, held at its four corners or all along two `sides`: what holds it comes first.
  static func net(_ n: Int, _ mesh: Float, _ mass: Float, sides: Bool = false) -> [RigidBody] {
    var bodies = [RigidBody](), posts = [RigidBody]()
    for i in 0...n { for k in 0...n { bodies.append(body(.sphere(0.012), [(Float(i) - Float(n) / 2) * mesh, 0, (Float(k) - Float(n) / 2) * mesh], mass)) } }
    func at(_ i: Int, _ k: Int) -> Int { i * (n + 1) + k }
    func tie(_ a: Int, _ b: Int) {
      var l = link(bodies[a].position, bodies[b].position, mass)
      for end in [a, b] { join(&l, bodies[end], bodies[end].position) }
      bodies.append(l)
    }
    for i in 0...n { for k in 0...n { if i < n { tie(at(i, k), at(i + 1, k)) }; if k < n { tie(at(i, k), at(i, k + 1)) } } }
    for i in 0...n { for k in 0...n where (sides ? i == 0 || i == n : (i == 0 || i == n) && (k == 0 || k == n)) {
      let post = post(bodies[at(i, k)].position)
      join(&bodies[at(i, k)], post, post.position)
      posts.append(post)
    } }
    return posts + bodies
  }
  /// Boards one behind the other, each joined at both ends to the next: two that stand come first, then `n` boards.
  static func bridge(_ n: Int, _ mass: Float, wide: Float, _ each: (Int, Float, inout RigidJoint) -> Void = { _, _, _ in }) -> [RigidBody] {
    let gap: Float = 0.2, d = gap * Float(n) * 0.97, L = gap * Float(n + 1), a = LinkTests.catenary(L, d).a
    let at = (0...n + 1).map { k -> V in
      let s = Double(gap) * Double(k) - Double(L) / 2, x = a * asinh(s / a)
      return [Float(x), Float(a * (cosh(x / a) - cosh(Double(d) / 2 / a))), 0]
    }
    let posts = [at[0], at[n + 1]].map { body(.box(half: [0.05, 0.05, 1]), $0 + ($0.x < 0 ? [-0.5, 0, 0] : [0.5, 0, 0]), 0) }
    var bodies = posts + (1...n).map { link(at[$0] - [0, 0, wide], at[$0] + [0, 0, wide], mass, 0.03) }
    for k in 0...n { for side in [-wide, wide] {
      let m = (at[k] + at[k + 1]) / 2 + [0, 0, side]
      if k == n { join(&bodies[1 + n], posts[1], m) { each(k, side, &$0) } } else { join(&bodies[2 + k], k == 0 ? posts[0] : bodies[1 + k], m) { each(k, side, &$0) } }
    } }
    return bodies
  }
  /// Fifteen bodies, about as a person of 74 kg is made, that stands with its arms out.
  static func doll(_ at: V, _ tilt: simd_quatf) -> [RigidBody] {
    let parts: [(V, V, Float, Float)] = [
      ([0, 1, 0], [0, 1.1, 0], 0.12, 12), ([0, 1.2, 0], [0, 1.3, 0], 0.12, 12), ([0, 1.4, 0], [0, 1.45, 0], 0.13, 14), ([0, 1.62, 0], [0, 1.7, 0], 0.09, 5),
      ([0.2, 1.45, 0], [0.45, 1.45, 0], 0.045, 2), ([0.5, 1.45, 0], [0.72, 1.45, 0], 0.04, 1.4), ([0.76, 1.45, 0], [0.86, 1.45, 0], 0.035, 0.5),
      ([-0.2, 1.45, 0], [-0.45, 1.45, 0], 0.045, 2), ([-0.5, 1.45, 0], [-0.72, 1.45, 0], 0.04, 1.4), ([-0.76, 1.45, 0], [-0.86, 1.45, 0], 0.035, 0.5),
      ([0.1, 0.9, 0], [0.1, 0.55, 0], 0.07, 8), ([0.1, 0.48, 0], [0.1, 0.12, 0], 0.05, 3.5), ([-0.1, 0.9, 0], [-0.1, 0.55, 0], 0.07, 8), ([-0.1, 0.48, 0], [-0.1, 0.12, 0], 0.05, 3.5), ([0, 1.52, 0], [0, 1.55, 0], 0.05, 1),
    ]
    var bodies = parts.map { link($0.0, $0.1, $0.3, $0.2) }
    func cone(_ a: Int, _ o: Int, _ p: V, _ axis: V, _ twist: Float, _ swing: Float) {
      join(&bodies[a], bodies[o], p, .cone, axis) { ($0.lower, $0.upper, $0.swing, $0.damping) = (-twist * .pi / 180, twist * .pi / 180, swing * .pi / 180, 1) }
    }
    func hinge(_ a: Int, _ o: Int, _ p: V, _ axis: V, _ low: Float, _ high: Float) {
      join(&bodies[a], bodies[o], p, .hinge, axis) { ($0.lower, $0.upper, $0.damping) = (low * .pi / 180, high * .pi / 180, 1) }
    }
    let x = V(1, 0, 0), y = V(0, 1, 0)
    cone(1, 0, [0, 1.15, 0], y, 20, 25); cone(2, 1, [0, 1.35, 0], y, 20, 25); cone(14, 2, [0, 1.5, 0], y, 30, 30); cone(3, 14, [0, 1.58, 0], y, 40, 30)
    cone(4, 2, [0.17, 1.45, 0], x, 60, 80); hinge(5, 4, [0.475, 1.45, 0], y, 0, 140); cone(6, 5, [0.74, 1.45, 0], x, 20, 50)
    cone(7, 2, [-0.17, 1.45, 0], -x, 60, 80); hinge(8, 7, [-0.475, 1.45, 0], y, -140, 0); cone(9, 8, [-0.74, 1.45, 0], -x, 20, 50)
    cone(10, 0, [0.1, 0.95, 0], -y, 30, 60); hinge(11, 10, [0.1, 0.515, 0], x, -140, 0); cone(12, 0, [-0.1, 0.95, 0], -y, 30, 60); hinge(13, 12, [-0.1, 0.515, 0], x, -140, 0)
    // Its own arms and legs do not touch what they hang on.
    return bodies.map { b in var b = b; (b.position, b.rotation) = (at + tilt.act(b.position), tilt * b.rotation); return b }
  }
}

/// Joints on the GPU, all that hang together at once (docs/Physics.md ▸ Joints, all at once).
final class LinkTests: XCTestCase {
  /// How far the joints of some bodies are off at most, by where their two points are.
  private func off(_ bodies: [RigidBody], _ frame: RigidFrame) -> Float {
    let ids = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($1.id, $0) })
    var most: Float = 0
    for (i, b) in bodies.enumerated() {
      for j in b.settings.joints where j.kind != .slider && j.kind != .distance && j.kind != .spring {
        let a = frame.bodies[i], o = frame.bodies[ids[j.target]!]
        most = max(most, distance(a.position + a.rotation.act(j.anchor), o.position + o.rotation.act(j.otherAnchor)))
      }
    }
    return most
  }
  private func energy(_ world: BodyWorld, _ f: RigidFrame) -> Float {
    f.bodies.enumerated().reduce(0) { sum, b in
      guard let (m, inertia) = world.weight(of: b.offset), m > 0 else { return sum }
      let own = b.element.rotation.inverse.act(b.element.angular)
      return sum + 0.5 * m * length_squared(b.element.velocity) + 0.5 * dot(own, inertia * own) + m * 9.81 * b.element.position.y
    }
  }
  private func all(_ world: BodyWorld, _ ticks: Int) throws -> [RigidFrame] { try (0...ticks).map { try world.evaluate(at: $0) } }

  // MARK: ropes

  /// 100 kg on twenty links of 100 g: they hang, swing from the side, and fall until they are taut, and get less than 1% longer.
  func testAChainBearsAThousandTimesWhatALinkWeighs() throws {
    for (mass, load, limits) in [(Float(0.1), Float(100), [Float(0.0003), 0.0007, 0.001]), (0.1, 1000, [0.0012, 0.004, 0.01]), (0.01, 100, [0.0012, 0.004, 0.01]), (0.1, 0, [0.0002, 0.006, 0.006])] {
      for (k, way) in ["hang", "swing", "fall"].enumerated() {
        let n = 20, len: Float = 0.05, s: Float = 0.1, top = Scenes.post(.zero)
        var corners = (0...n).map { way == "swing" ? V(len * Float($0), 0, 0) : V(0, -len * Float($0), 0) }
        // Folded like a paper fan, so that it falls by a good part of its length.
        if way == "fall" { corners = (0...n).map { V($0 % 2 == 0 ? 0 : 0.04, -0.03 * Float($0), 0) } }
        var bodies = [top] + Scenes.rope(corners, mass, from: top)
        if load > 0 {
          let d = normalize(corners[n] - corners[n - 1])
          var ball = Scenes.body(.sphere(s), corners[n] + d * s, load)
          Scenes.join(&ball, bodies[n], corners[n])
          bodies.append(ball)
        }
        let world = try world(bodies, duration: 1200)
        try world.prepare()
        var longest: Float = 0
        for t in stride(from: way == "fall" ? 60 : 2, through: 1200, by: 3) {
          let f = try world.evaluate(at: t)
          var from = V.zero, sum: Float = 0
          for i in 1...n { let p = f.bodies[i], end = p.position + p.rotation.act([0, len / 2, 0]); sum += distance(end, from); from = end }
          longest = max(longest, sum / (len * Float(n)) - 1)
        }
        XCTAssertLessThan(longest, limits[k], "\(load) on \(mass) \(way)")
      }
    }
  }
  /// How a line hangs that is `length` long between two posts `apart` from each other: its number in the formula, and how low its middle is.
  static func catenary(_ length: Float, _ apart: Float) -> (a: Double, sag: Double) {
    var low = 1e-3, high = 1e3
    let L = Double(length), d = Double(apart)
    for _ in 0..<200 { let a = (low + high) / 2; if 2 * a * sinh(d / 2 / a) > L { low = a } else { high = a } }
    let a = (low + high) / 2
    return (a, a * cosh(d / 2 / a) - a)
  }
  /// A line between two posts hangs in the line of its formula, within a hundredth of how far it sags.
  func testALineHangsAsItsFormulaSays() throws {
    for (n, mass, apart, isFolded) in [(40, Float(0.1), Float(1.5), true), (40, 0.01, 1.9, false), (100, 0.005, 3, false), (200, 0.003, 9.5, false)] {
      let len: Float = 0.05, L = len * Float(n), (a, sag) = Self.catenary(L, apart)
      func on(_ s: Double) -> V { let x = a * asinh(s / a); return [Float(x), Float(a * (cosh(x / a) - cosh(Double(apart) / 2 / a))), 0] }
      // The first begins as a V and falls into its line, the others begin in theirs.
      let depth = sqrt(L * L - apart * apart) / 2
      let points = (0...n).map { k -> V in
        let s = Float(k) / Float(n)
        return isFolded ? [apart * (s - 0.5), -depth * (1 - abs(2 * s - 1)), 0] : on(Double(L) * (Double(k) / Double(n) - 0.5))
      }
      let posts = [Scenes.post(points[0]), Scenes.post(points[n])], bodies = posts + Scenes.rope(points, mass, from: posts[0], to: posts[1]) { $0.damping = 60 * mass * len * len }
      let world = try world(bodies, duration: 1200), end = try world.evaluate(at: 1200)
      let joints = (0..<n).map { k -> V in let p = end.bodies[2 + k]; return p.position + p.rotation.act([0, len / 2, 0]) }
      let wrong = joints.map { abs(Double($0.y) - a * (cosh(Double($0.x) / a) - cosh(Double(apart) / 2 / a))) }.max()!
      XCTAssertLessThan(wrong, 0.01 * sag, "\(n) links over \(apart) m")
      XCTAssertLessThan(off(bodies, end), 5e-5)
    }
  }
  /// A rope over a round beam, a weight on each end: it holds as long as friction does (e to the power of friction times half a turn: 6.6 times as much for 0.6), and slides beyond that.
  func testARopeOverABeam() throws {
    for (mass, one, two, slides) in [(Float(0.1), Float(10), Float(10), Float(0)), (0.1, 100, 60, 0), (0.1, 100, 5, 0.47), (0.01, 10, 1, 0.277), (0.01, 10, 4, 0)] {
      let n = 40, len: Float = 0.05, R: Float = 0.1, way = R + 0.012, round = .pi * way, straight = (len * Float(n) - round) / 2
      func at(_ s: Float) -> V {
        if s < straight { return [-way, s - straight, 0] }
        if s < straight + round { let a = (s - straight) / way; return V(-cos(a), sin(a), 0) * way }
        return [way, straight + round - s, 0]
      }
      let corners = (0...n).map { at(len * Float($0)) }, s: Float = 0.09
      var bodies = [Scenes.body(.capsule(radius: R, halfLength: 0.5), .zero, 0, turned: simd_quatf(angle: .pi / 2, axis: [1, 0, 0]))] + Scenes.rope(corners, mass)
      for (end, link, load) in [(corners[0], 1, one), (corners[n], n, two)] {
        var ball = Scenes.body(.sphere(s), end - [0, s, 0], load)
        Scenes.join(&ball, bodies[link], end)
        bodies.append(ball)
      }
      let world = try world(bodies, duration: 480), name = "\(one) and \(two) kg on \(mass)", half = try world.evaluate(at: 60)
      XCTAssertEqual(bodies[n + 1].position.y - half.bodies[n + 1].position.y, slides, accuracy: 0.02 + 0.1 * slides, name)
      if slides == 0 { XCTAssertEqual(try world.evaluate(at: 480).bodies[n + 1].position.y, half.bodies[n + 1].position.y, accuracy: 0.0005, name) }
      let frames = try all(world, slides == 0 ? 480 : 60)
      XCTAssertLessThan(frames.map { off(bodies, $0) }.max()!, 0.001, name)
      XCTAssertLessThan(frames[10...].map(\.penetration).max()!, 0.003, name)
    }
  }
  /// A rope flies into something loose, without gravity: what both have together does not change, and nothing is won.
  func testARopeMeetsWhatIsLoose() throws {
    for mass in [Float(0.05), 0.5, 5] {
      var bodies = Scenes.rope((0...20).map { V((Float($0) - 10) * 0.05, 0.13, 0) }, 0.05)
      for i in bodies.indices { bodies[i].settings.velocity = [0, -3, 0] }
      bodies.append(Scenes.body(.sphere(0.1), [0.02, 0, 0], mass))
      let world = try world(bodies, gravity: .zero, duration: 240), all = try all(world, 240)
      func sum(_ f: RigidFrame) -> (V, V, Float) {
        var p = V.zero, l = V.zero, e: Float = 0
        for (i, b) in f.bodies.enumerated() {
          let (m, inertia) = world.weight(of: i)!, own = b.rotation.inverse.act(b.angular)
          p += m * b.velocity
          l += m * cross(b.position, b.velocity) + b.rotation.act(inertia * own)
          e += 0.5 * m * length_squared(b.velocity) + 0.5 * dot(own, inertia * own)
        }
        return (p, l, e)
      }
      let before = sum(all[0]), after = sum(all[240])
      // But for the last bits of how fast the ball is.
      XCTAssertEqual(after.0, before.0, accuracy: 2e-5 * max(1, mass))
      XCTAssertEqual(after.1, before.1, accuracy: 0.02)
      XCTAssertLessThan(after.2, before.2)
      XCTAssertGreaterThan(length(all[240].bodies[20].velocity), 0.5, "It takes the ball along.")
      XCTAssertLessThan(all.map { off(bodies, $0) }.max()!, 0.006)
      // In the hit itself a light rope goes into what is heavier.
      XCTAssertLessThan(all.map(\.penetration).max()!, 0.025)
    }
  }

  // MARK: kinds

  private func bar(_ to: V, _ mass: Float, from: V = .zero) -> RigidBody { Scenes.link(from, to, mass, 0.02) { $0.mask = 0 } }
  /// How far the second of two bodies is turned about the axis of its only joint, beside how it was.
  private func angle(_ bodies: [RigidBody], _ frame: RigidFrame, _ i: Int = 1) -> Float {
    let j = bodies[i].settings.joints[0], o = bodies.firstIndex { $0.id == j.target }!
    let rest = bodies[o].rotation.inverse * bodies[i].rotation, q = (frame.bodies[o].rotation * rest).inverse * frame.bodies[i].rotation
    return 2 * atan2(dot(q.imag, normalize(j.axis)) * (q.real < 0 ? -1 : 1), abs(q.real))
  }
  /// A limit holds, a motor speeds up as its force allows, and one that is too weak for its arm sinks as the equation of motion says.
  func testHinges() throws {
    let post = Scenes.post(.zero)
    var arm = bar([1, 0, 0], 2)
    Scenes.join(&arm, post, .zero, .hinge) { $0.lower = -.pi / 3; $0.upper = 0.1 }
    let falls = try all(try world([post, arm], duration: 600), 600).map { angle([post, arm], $0) }
    XCTAssertEqual(falls.min()!, -.pi / 3, accuracy: 1e-4)
    XCTAssertEqual(falls[600], -.pi / 3, accuracy: 1e-4)
    // A wheel of 0.1 kg m m, and a motor of 0.5 N m that wants to turn it with 20 rad/s.
    var wheel = Scenes.body(.sphere(0.5), .zero, 1) { $0.mask = 0 }
    Scenes.join(&wheel, post, .zero, .hinge) { $0.speed = 20; $0.effort = 0.5 }
    let turns = try world([post, wheel], duration: 720)
    for (t, speed) in [(120, Float(5)), (240, 10), (480, 20), (720, 20)] { XCTAssertEqual(try turns.evaluate(at: t).bodies[1].angular.z, speed, accuracy: 0.001) }
    for effort in [Double(12), 5] {
      var arm = bar([1, 0, 0], 2)
      Scenes.join(&arm, post, .zero, .hinge) { $0.speed = 0.5; $0.effort = Float(effort) }
      let world = try world([post, arm], duration: 360), inertia = Double(world.weight(of: 1)!.inertia.x) + 2 * 0.25
      var at = 0.0, speed = 0.0
      for t in 1...360 {
        for _ in 0..<200 {
          let pull = -2 * 9.81 * 0.5 * cos(at), dt = 1 / 24000.0
          speed += (pull + min(max(inertia * (0.5 - speed) / dt - pull, -effort), effort)) / inertia * dt
          at += speed * dt
        }
        guard [60, 120, 360].contains(t) else { continue }
        let f = try world.evaluate(at: t)
        XCTAssertEqual(angle([post, arm], f), Float(at), accuracy: 0.01, "\(effort) N m at \(t)")
        XCTAssertEqual(f.bodies[1].angular.z, Float(speed), accuracy: 0.02, "\(effort) N m at \(t)")
      }
    }
  }
  /// A lift beside its rail, a line that holds only when it is taut, a rod, and a winch.
  func testSlidersAndLines() throws {
    let post = Scenes.post(.zero)
    // 981 N hold it. With twice as much it goes with the speed of its motor after 0.1 s, with half as much it goes down, more slowly than it would fall.
    for (effort, places) in [(Float(2000), [Float(0.4509), 1.4509, 2, 2]), (500, [-0.6038, -3, -3, -3])] {
      var lift = Scenes.body(.box(half: [0.25, 0.25, 0.25]), [0.3, 0, 0], 100) { $0.mask = 0 }
      Scenes.join(&lift, post, .zero, .slider, [0, 1, 0]) { $0.speed = 1; $0.effort = effort; $0.lower = -3; $0.upper = 2 }
      let world = try world([post, lift], duration: 480)
      for (t, y) in zip([60, 180, 300, 480], places) {
        let b = try world.evaluate(at: t).bodies[1]
        XCTAssertEqual(b.position, [0.3, y, 0], accuracy: 0.002)
        XCTAssertLessThan(length(b.rotation.imag), 1e-4)
      }
    }
    func ball(_ at: V, _ more: (inout RigidJoint) -> Void) -> RigidBody {
      var b = Scenes.body(.sphere(0.05), at, 5) { $0.mask = 0 }
      var j = RigidJoint(target: post.id, kind: .distance)
      more(&j)
      b.settings.joints = [j]
      return b
    }
    let line = try all(try world([post, ball([0.6, 0.5, 0]) { $0.isSlack = true; $0.length = 1 }], duration: 1200), 1200).map { length($0.bodies[1].position) }
    XCTAssertLessThan(line.max()!, 1.0005)
    XCTAssertLessThan(line.min()!, 0.8)
    XCTAssertGreaterThan(line.max()!, 0.999)
    let rod = try world([post, ball([1, 0, 0]) { _ in }], duration: 1200), swings = try all(rod, 1200), start = energy(rod, swings[0])
    XCTAssertLessThan(swings.map { abs(length($0.bodies[1].position) - 1) }.max()!, 0.0005)
    // It falls by a metre, which is 49 J.
    XCTAssertLessThan(swings.map { abs(energy(rod, $0) - start) }.max()!, 0.3)
    let winch = try world([post, ball([0, -2, 0]) { $0.speed = -0.5; $0.effort = 80; $0.lower = -1.5; $0.upper = 7 }], duration: 600)
    for (t, long) in [(240, Float(1.0214)), (600, 0.5)] { XCTAssertEqual(length(try winch.evaluate(at: t).bodies[1].position), long, accuracy: 0.002) }
  }
  /// 2 kg on 200 N/m swing in 0.6283 s and hang 98.1 mm lower.
  func testSprings() throws {
    let post = Scenes.post(.zero)
    for damping in [Float(0), 4] {
      var b = Scenes.body(.sphere(0.05), [0, -0.5, 0], 2) { $0.mask = 0 }
      var j = RigidJoint(target: post.id, kind: .spring)
      (j.stiffness, j.damping) = (200, damping)
      b.settings.joints = [j]
      let all = try all(try world([post, b], duration: 1200), 1200).map { $0.bodies[1] }
      var lows = [Float]()
      for t in 1...1200 where all[t - 1].velocity.y < 0 && all[t].velocity.y >= 0 { lows.append(Float(t) - all[t].velocity.y / (all[t].velocity.y - all[t - 1].velocity.y)) }
      if damping == 0 { XCTAssertEqual((lows.last! - lows[0]) / Float(lows.count - 1) / 120, 2 * .pi / 10, accuracy: 0.001) } else { XCTAssertEqual(all[1200].position.y, -0.5981, accuracy: 0.0001) }
    }
  }
  /// A limb that stands on its joint and falls: it leans and turns as far as it may.
  func testCones() throws {
    let post = Scenes.post(.zero)
    for damping in [Float?.none, 0.2] {
      var limb = bar([0, 0.4, 0], 3)
      limb.settings.angular = [1, 4, 0.5]
      Scenes.join(&limb, post, .zero, .cone, [0, 1, 0]) { $0.swing = .pi / 4; $0.lower = -.pi / 6; $0.upper = .pi / 6; $0.damping = damping }
      let world = try world([post, limb], duration: 1200), all = try all(world, 1200), start = energy(world, all[0])
      let leans = all.map { acos(min(1, $0.bodies[1].rotation.act([0, 1, 0]).y)) }, turns = all.map { abs(angle([post, limb], $0)) }
      XCTAssertEqual(leans.max()!, .pi / 4, accuracy: 0.0005)
      XCTAssertEqual(leans[1200], .pi / 4, accuracy: 0.0005)
      if damping == nil { XCTAssertEqual(turns.max()!, .pi / 6, accuracy: 0.0005) } else { XCTAssertLessThan(turns.max()!, 0.02) }
      XCTAssertLessThan(all.map { energy(world, $0) - start }.max()!, 0.001)
      XCTAssertLessThan(length(all[1200].bodies[1].angular), 0.001)
    }
  }
  /// A door on two hinges, four bars in a ring, ten boards welded to each other, and a hub on twelve ropes: more holds them than there has to be.
  func testWhatIsHeldTwiceOver() throws {
    let frame = Scenes.post(.zero)
    var door = Scenes.body(.box(half: [0.45, 1, 0.025]), [0.45, 1, 0], 30) { $0.angular = [0, 2, 0]; $0.velocity = [0, 0, -0.9]; $0.mask = 0 }
    for y in [Float(0.2), 1.8] { Scenes.join(&door, frame, [0, y, 0], .hinge, [0, 1, 0]) }
    var frames = try all(try world([frame, door], duration: 1200), 1200)
    XCTAssertLessThan(frames.map { off([frame, door], $0) }.max()!, 5e-5)
    XCTAssertLessThan(frames.map { distance($0.bodies[1].rotation.act([0, 1, 0]), [0, 1, 0]) }.max()!, 1e-4)
    XCTAssertEqual(frames[1200].bodies[1].angular.y, 2, accuracy: 0.005, "Nothing brakes it.")

    let corners: [V] = [[0, 0, 0], [0, 0.4, 0], [1, 0.9, 0], [1, 0, 0]]
    var bars = [frame] + (0..<3).map { bar(corners[$0 + 1], 1, from: corners[$0]) }
    for (a, b, at) in [(1, 0, 0), (2, 1, 1), (3, 2, 2), (3, 0, 3)] { Scenes.join(&bars[a], bars[b], corners[at], .hinge) }
    let ring = try world(bars, duration: 1200)
    frames = try all(ring, 1200)
    let start = energy(ring, frames[0])
    XCTAssertLessThan(frames.map { off(bars, $0) }.max()!, 0.0008)
    XCTAssertLessThan(frames.map { $0.bodies.map { abs($0.position.z) }.max()! }.max()!, 1e-5)
    XCTAssertLessThan(frames.map { energy(ring, $0) - start }.max()!, 0.001)

    var boards = [frame]
    for k in 0..<10 {
      var b = bar([Float(k + 1) * 0.2, 0, 0], 2, from: [Float(k) * 0.2, 0, 0])
      Scenes.join(&b, boards[k], [Float(k) * 0.2, 0, 0], .fixed)
      boards.append(b)
    }
    let end = try world(boards, duration: 600).evaluate(at: 600).bodies[10]
    XCTAssertEqual(end.position.y, 0, accuracy: 0.0015, "Two metres of boards of 20 kg, held at one end.")
    XCTAssertLessThan(length(end.velocity), 1e-4)

    var hub = [Scenes.body(.sphere(0.2), .zero, 20) { $0.mask = 0 }]
    for k in 0..<12 {
      let a = Float(k) / 12 * 2 * .pi, d = V(cos(a), 0, sin(a)), points = (0...10).map { d * (0.2 + Float($0) * 0.1) + [0, Float($0) * 0.02, 0] }, post = Scenes.post(points[10])
      hub += [post] + Scenes.rope(points, 0.02, from: hub[0], to: post).map { var b = $0; b.settings.mask = 0; return b }
    }
    frames = try all(try world(hub, duration: 360), 360)
    XCTAssertLessThan(frames.map { off(hub, $0) }.max()!, 5e-5)
    XCTAssertEqual(frames[360].bodies[0].position, .zero, accuracy: 0.001)
  }

  // MARK: what hangs together

  /// What stands holds what is glued to it, whether something hangs on it or not.
  func testWhatStandsBearsTiesAndJoints() throws {
    for n in [2, 3] {
      var bodies = Scenes.beam(n)
      let ties = Scenes.ties(bodies, 5e6)
      var weight = Scenes.body(.sphere(0.05), [0, 1.5, 0], 3)
      Scenes.join(&weight, bodies[0], [0, 2, 0])
      bodies.append(weight)
      let world = try world(bodies, ties: ties), end = try world.evaluate(at: 240).bodies
      for i in 1..<n { XCTAssertEqual(end[i].position, bodies[i].position, accuracy: 0.002) }
      XCTAssertEqual(end[n].position, [0, 1.5, 0], accuracy: 1e-3)
    }
  }

  /// Boards that are held at their ends by the next ones carry balls of up to a hundred times what one weighs, and where a rope is too weak for them it snaps.
  func testABridge() throws {
    for (mass, load, snaps) in [(Float(5), Float(0), Float(0)), (5, 50, 0), (1, 100, 0), (5, 50, 3000)] {
      let n = 20
      var bodies = Scenes.bridge(n, mass, wide: 0.5) { k, side, joint in if snaps > 0, k == n / 2, side < 0 { joint.snapsAt = snaps } }
      let low = bodies[2..<2 + n].map(\.position.y).min()!
      if load > 0 { for k in 0..<3 { bodies.append(Scenes.body(.sphere(0.2), [0.7 * (Float(k) - 1), low + 0.8, Float(k - 1) * 0.15], load)) } }
      let world = try world(bodies, duration: 240), all = try all(world, 240), name = "\(load) kg on boards of \(mass) kg"
      XCTAssertEqual(world.parted.map(\.key), snaps > 0 ? [BodyJoint(2 + n / 2)] : [], name)
      if snaps == 0 { XCTAssertLessThan(all.map { off(bodies, $0) }.max()!, 0.0003, name) }
      XCTAssertLessThan(all.map(\.penetration).max()!, 0.0015, name)
      for ball in all[240].bodies[(2 + n)...] { XCTAssertEqual(ball.position.y, low + 0.2, accuracy: 0.15, name) }
    }
  }
  /// When one side of it snaps, what stood on the bridge falls.
  func testWhatStandsOnABridgeFallsWithIt() throws {
    let n = 12
    var bodies = Scenes.bridge(n, 5, wide: 0.5) { k, _, joint in if k == 6 { joint.snapsAt = 2500 } }
    for k in 0..<3 { bodies.append(Scenes.body(.box(half: [0.15, 0.15, 0.15]), [Float(k - 1) * 0.45, 0.2, 0], 40)) }
    let world = try world(bodies, duration: 360), end = try world.evaluate(at: 360)
    XCTAssertEqual(world.parted.count, 2)
    XCTAssertTrue(end.bodies[(2 + n)...].allSatisfy { $0.position.y < -3 }, "\(end.bodies[(2 + n)...].map(\.position.y))")
    // Both halves still hang from their ends.
    XCTAssertTrue(end.bodies[2..<2 + n].allSatisfy { abs($0.position.x) < 2 && $0.position.y > -2 })
  }
  /// A spring pulls harder and harder at a chain until one of its joints snaps, which it does at the force that it is for. What hung on it is gone at once.
  func testAJointSnaps() throws {
    for (n, mass) in [(1, Float(0.1)), (20, 0.1), (20, 0.005)] {
      let top = Scenes.post(.zero), end = V(0, -0.05 * Float(n), 0), hook = Scenes.body(.sphere(0.02), end - [0, 0.5, 0], 0) { $0.mask = 0 }
      var chain = Scenes.rope((0...n).map { V(0, -0.05 * Float($0), 0) }, mass, from: top)
      chain[n / 2].settings.joints[0].snapsAt = 1000
      var j = RigidJoint(target: hook.id, kind: .spring, anchor: Scenes.on(chain[n - 1], end))
      (j.stiffness, j.damping) = (2000, 5)
      chain[n - 1].settings.joints.append(j)
      // 0.25 m/s, so 500 N more each second.
      let world = try world([top] + chain + [hook], duration: 300, ways: [{ BodyPlace(end - [0, 0.5 + 0.25 * Float($0) / 120, 0]) }])
      var pull: Float = 0, at = 0
      for t in 1...300 {
        let f = try world.evaluate(at: t), b = f.bodies[n]
        if world.parted.isEmpty { pull = 2000 * (distance(b.position + b.rotation.act(j.anchor), f.bodies[n + 1].position) - 0.5) } else if at == 0 { at = t }
      }
      XCTAssertEqual(pull, 1000, accuracy: 50, "\(n) links of \(mass) kg")
      XCTAssertEqual(world.parted, [BodyJoint(1 + n / 2): at + 1])
      XCTAssertLessThan(try world.evaluate(at: at + 1).bodies[n].velocity.y, -5)
      XCTAssertEqual(try world.evaluate(at: 300).bodies[max(1, n / 2)].position.x, 0, accuracy: 0.02)
    }
  }
  /// Nets of ropes, held at their corners or along two sides, catch balls that weigh thousands of times what a knot does.
  func testNets() throws {
    for (n, mesh, mass, load, drops, sides) in [(6, Float(0.15), Float(0.02), Float(10), Float(0.5), false), (6, 0.15, 0.02, 100, 0.5, false), (10, 0.1, 0.01, 50, 1, false), (10, 0.1, 0.005, 200, 0.3, true)] {
      let bodies = Scenes.net(n, mesh, mass, sides: sides) + [Scenes.body(.sphere(0.18), [0.01, 0.2 + drops, 0.02], load)]
      let world = try world(bodies, duration: 240), all = try all(world, 240), ball = all[240].bodies[bodies.count - 1], name = "\(load) kg in a net of \(n)"
      XCTAssertLessThan(all.map { off(bodies, $0) }.max()!, 0.002, name)
      XCTAssertLessThan(all.map(\.penetration).max()!, 0.008, name)
      XCTAssertLessThan(length(ball.position), 0.2, name)
      XCTAssertLessThan(length(ball.velocity), 0.5, name)
    }
  }
  /// About as a person is made: falls on the floor and comes to rest.
  func testDolls() throws {
    for (k, tilt) in [simd_quatf(angle: 0.3, axis: [1, 0, 0]), simd_quatf(angle: 1.2, axis: normalize(V(1, 0.3, 0.6))), simd_quatf(angle: 2.9, axis: normalize(V(0.2, 0, 1)))].enumerated() {
      let bodies = [Scenes.floor] + Scenes.doll([0, k == 2 ? 2.6 : 1, 0], tilt), world = try world(bodies, duration: 960), all = try all(world, 960), start = energy(world, all[0])
      XCTAssertLessThan(all.map { off(bodies, $0) }.max()!, 0.001, "\(k)")
      XCTAssertLessThan(all.map(\.penetration).max()!, 0.005, "\(k)")
      XCTAssertLessThan(all[240...].map(\.penetration).max()!, 0.0005, "\(k)")
      XCTAssertLessThan(all.map { energy(world, $0) - start }.max()!, 0.01, "\(k)")
      XCTAssertLessThan(all[960].bodies.map { length($0.velocity) + length($0.angular) }.max()!, 0.05, "\(k)")
      XCTAssertLessThan(all[960].bodies.map(\.position.y).max()!, 0.6, "\(k) lies.")
    }
  }
  /// What lies in each other from the beginning on and hangs together does not push itself apart.
  func testWhatLiesInEachOther() throws {
    let a = Scenes.link([0, 0, 0], [0, 0.4, 0], 1, 0.1)
    var b = Scenes.link([0, 0.4, 0], [0, 0.5, 0], 1, 0.03), c = Scenes.link([0, 0.5, 0], [0, 0.9, 0], 1, 0.12)
    Scenes.join(&b, a, [0, 0.4, 0])
    Scenes.join(&c, b, [0, 0.5, 0])
    let f = try world([a, b, c], gravity: .zero, duration: 60).evaluate(at: 60)
    XCTAssertEqual(f.pairs, 0)
    XCTAssertEqual(f.bodies.map { length($0.velocity) }.max()!, 0)
  }
  /// The same comes out by playing, by jumping, after going back and in pieces, also when joints snap on the way.
  func testTheSameHoweverOneGetsThere() throws {
    let boards = 12
    var bodies = Scenes.bridge(boards, 5, wide: 0.5) { k, side, joint in if k == 5, side < 0 { joint.snapsAt = 2000 } else if k == 8, side > 0 { joint.snapsAt = 2500 } }
    for k in 0..<3 { bodies.append(Scenes.body(.sphere(0.2), [Float(k - 1) * 0.45, 0.6, Float(k - 1) * 0.15], 60)) }
    bodies += Scenes.doll([4, 1, 0], simd_quatf(angle: 0.6, axis: [0, 0, 1])) + [Scenes.body(.plane, [0, -2, 0], 0)]
    let played = try world(bodies, duration: 480), bits = try (0...480).map { try played.bits(at: $0) }, parted = played.parted
    XCTAssertEqual(Set(parted.keys), [BodyJoint(2 + 5, 0), BodyJoint(2 + 8, 1)])
    let jumped = try world(bodies, duration: 480)
    XCTAssertEqual(try jumped.bits(at: 480), bits[480])
    XCTAssertEqual(jumped.parted, parted)
    for tick in [77, 300, 13, 145, 479] { XCTAssertEqual(try jumped.bits(at: tick), bits[tick], "\(tick)") }
    // While it is drawn it goes on as far as there is time.
    let live = try world(bodies, duration: 480)
    var tick = 0
    while tick < 480 { tick = try live.advance(to: 480, within: 0.001) }
    XCTAssertEqual(try live.bits(at: 480), bits[480])
    XCTAssertEqual(live.parted, parted)
    // What is pushed another way before a joint gave way forgets that it did.
    let first = try XCTUnwrap(parted.values.min()) - 5
    try live.control(at: first, reading: []) { _ in [(body: 2 + boards, event: RigidImpulse(tick: first, impulse: [0, 0, 900]))] }
    XCTAssertTrue(live.parted.isEmpty)
    XCTAssertEqual(try live.bits(at: first), bits[first])
    XCTAssertNotEqual(try live.bits(at: 480), bits[480])
  }
  /// What a joint may not be, and what worlds from before there were such do not know.
  func testWhatIsNoJoint() throws {
    let post = Scenes.post(.zero)
    func isRefused(_ kind: RigidJointKind, linked: Bool = true, _ more: (inout RigidJoint) -> Void) -> Bool {
      var b = Scenes.body(.sphere(0.1), [1, 0, 0]), j = RigidJoint(target: post.id, kind: kind)
      more(&j)
      b.settings.joints = [j]
      return (try? BodyWorld.validate([post, b], linked: linked)) == nil
    }
    XCTAssertFalse(isRefused(.cone) { $0.swing = 1; $0.snapsAt = 100 })
    XCTAssertFalse(isRefused(.spring) { $0.stiffness = 10; $0.length = 0.5 })
    XCTAssertTrue(isRefused(.cone) { $0.swing = 0 })
    XCTAssertTrue(isRefused(.cone) { $0.swing = 4 })
    XCTAssertTrue(isRefused(.spring) { _ in }, "It pulls with nothing.")
    XCTAssertTrue(isRefused(.distance) { $0.isSlack = true; $0.effort = 5 }, "A line that is reeled in is a winch.")
    XCTAssertTrue(isRefused(.ball) { $0.snapsAt = 0 })
    XCTAssertTrue(isRefused(.ball) { $0.damping = .nan })
    XCTAssertTrue(isRefused(.ball) { $0.stretch = 2 })
    XCTAssertFalse(isRefused(.hinge, linked: false) { $0.speed = 1; $0.effort = 5 })
    for more: (inout RigidJoint) -> Void in [{ $0.snapsAt = 100 }, { $0.stiffness = 1 }, { $0.damping = 1 }, { $0.stretch = 0.1 }, { $0.length = 1 }] { XCTAssertTrue(isRefused(.distance, linked: false, more)) }
    XCTAssertTrue(isRefused(.cone, linked: false) { _ in })
  }
}
