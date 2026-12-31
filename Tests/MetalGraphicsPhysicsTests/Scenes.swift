#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd

@testable import MetalGraphicsPhysics

typealias V = SIMD3<Float>

/// What the tests put into their worlds.
enum Scenes {
  static let floor = RigidBody(shape: .plane, settings: RigidSettings(mass: 0))
  static func body(_ shape: RigidShape, _ at: V, _ mass: Float = 1, turned: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), _ more: (inout RigidSettings) -> Void = { _ in }) -> RigidBody {
    var settings = RigidSettings(mass: mass)
    more(&settings)
    return RigidBody(shape: shape, position: at, rotation: turned, settings: settings)
  }
  /// Boxes with sides of 20 cm that fall in a pile, a little turned.
  static func heap(_ n: Int, side: Int, seed: UInt64 = 7) -> [RigidBody] {
    var r = seed
    func next() -> Float { r = r &* 6364136223846793005 &+ 1442695040888963407; return Float((r >> 33) & 0xffffff) / Float(0x1000000) }
    return [floor] + (0..<n).map { i in
      let x = i % side, z = i / side % side, y = i / side / side
      let place = V((Float(x) - Float(side) / 2) * 0.24 + (next() - 0.5) * 0.03, 0.2 + Float(y) * 0.27, (Float(z) - Float(side) / 2) * 0.24 + (next() - 0.5) * 0.03)
      let axis = normalize(V(next() - 0.5, next() - 0.5, next() - 0.5) + 1e-4)
      return body(.box(half: [0.1, 0.1, 0.1]), place, 8, turned: simd_quatf(angle: next() * 0.6, axis: axis))
    }
  }
  /// Boxes on top of each other, up to a centimetre crooked.
  static func stack(_ n: Int, tilt: Float = 1, _ masses: (Int) -> Float = { _ in 8 }) -> [RigidBody] {
    [floor] + (0..<n).map {
      body(.box(half: [0.1, 0.1, 0.1]), [tilt * Float(($0 * 7) % 5 - 2) * 0.005, 0.1 + 0.2 * Float($0), tilt * Float(($0 * 3) % 5 - 2) * 0.005], masses($0),
           turned: simd_quatf(angle: tilt * Float(($0 * 11) % 7 - 3) * 0.02, axis: [0, 1, 0]))
    }
  }
  /// Eight boxes that make up a larger one.
  static func eight(_ at: V, _ mass: Float = 0.5) -> [RigidBody] {
    (0..<8).map { k in body(.box(half: [0.1, 0.1, 0.1]), at + 0.1 * V(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1), mass) }
  }
  /// A door of 90 cm that opens by a quarter turn in a second, slowly at first and at the end, and a crate of 20 kg in its way.
  static let door = (door: body(.box(half: [0.45, 1, 0.02]), opens(0).position, 0), crate: body(.box(half: [0.2, 0.2, 0.2]), [0.65, 0.2, 0.32], 20))
  static func opens(_ tick: Int) -> BodyPlace {
    let t = min(1, Float(tick) / 120), turn = simd_quatf(angle: -0.5 * .pi * t * t * (3 - 2 * t), axis: [0, 1, 0])
    return BodyPlace(turn.act([0.45, 0, 0]) + [0, 1, 0], turn)
  }
  /// It rises by 40 cm in two seconds and turns.
  static func lift(_ tick: Int) -> BodyPlace {
    let t = min(1, Float(tick) / 240), s = t * t * (3 - 2 * t)
    return BodyPlace([3, 0.2 + 0.4 * s, 0], simd_quatf(angle: 1.5 * s, axis: [0, 1, 0]))
  }
  /// Holds boxes that are not turned together by all faces that they share, each of `strength` in Pa.
  static func ties(_ bodies: [RigidBody], _ strength: Float) -> [BodyTie] {
    var ties = [BodyTie]()
    for (i, a) in bodies.enumerated() {
      guard case .box(let p) = a.shape else { continue }
      for (j, b) in bodies.enumerated().dropFirst(i + 1) {
        guard case .box(let q) = b.shape, a.settings.mass + b.settings.mass > 0 else { continue }
        let low = simd_max(a.position - p, b.position - q), high = simd_min(a.position + p, b.position + q), size = high - low
        guard let k = (0..<3).first(where: { abs(size[$0]) < 1e-4 }), size[(k + 1) % 3] > 1e-3, size[(k + 2) % 3] > 1e-3 else { continue }
        var normal = V.zero, spread = V.zero
        normal[k] = b.position[k] > a.position[k] ? 1 : -1
        let u = size[(k + 1) % 3], v = size[(k + 2) % 3]
        (spread[(k + 1) % 3], spread[(k + 2) % 3]) = (u * u * u * v / 12, v * v * v * u / 12)
        ties.append(BodyTie(i, j, middle: (low + high) / 2, normal: normal, area: u * v, spread: spread, strength: strength))
      }
    }
    return ties
  }
  /// Cubes of 10 cm in a row, of 2 kg each. The first one stands.
  static func beam(_ n: Int, _ at: V = [0, 2, 0]) -> [RigidBody] { (0..<n).map { body(.box(half: [0.05, 0.05, 0.05]), at + [0.1 * Float($0), 0, 0], $0 == 0 ? 0 : 2) } }
  /// Bricks of 25 × 12 × 6.5 cm in rows, every second row by half a brick to the side, on something that stands: first that, then the bricks.
  static func wall(_ long: Int, _ high: Int, mass: Float = 3.9) -> [RigidBody] {
    let half = V(0.125, 0.0325, 0.06)
    var all = [body(.box(half: [0.125 * Float(long) + 0.25, 0.1, 0.3]), [0, -0.1, 0], 0)]
    for y in 0..<high { for x in 0..<long { all.append(body(.box(half: half), [(Float(x) - Float(long - 1) / 2 + (y % 2 == 0 ? -0.25 : 0.25)) * 0.25, 0.0325 + 0.065 * Float(y), 0], mass)) } }
    return all
  }
  static func held(_ bodies: [RigidBody], _ strength: Float) -> [RigidBody] {
    let group = UUID()
    return bodies.map { b in
      var b = b
      b.settings.bond = RigidBond(group: group, strength: strength)
      return b
    }
  }
}

extension XCTestCase {
  /// `ways` are those of the last bodies, which move by themselves.
  func world(_ bodies: [RigidBody], ties: [BodyTie] = [], gravity: V = [0, -9.81, 0], duration: Int = 720, steps: Int = 4, ways: [(Int) -> BodyPlace] = [], guests: [BodyGuest] = [], cloths: [BodyCloth] = [],
             linked: Bool = true) throws -> BodyWorld {
    guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    let world = try BodyWorld(bodies, ties: ties, gravity: gravity, duration: duration, steps: steps, driven: Array(bodies.indices.suffix(ways.count)), guests: guests, cloths: cloths, linked: linked, on: device)
    if !ways.isEmpty { world.places = { tick, _ in ways.map { $0(tick) } } }
    return world
  }
}
extension BodyWorld {
  /// All bits of a tick.
  func bits(at tick: Int) throws -> Data { Data(bytes: try poseBuffer(at: tick).memory.contents, count: slice) }
}

func XCTAssertEqual(_ a: V, _ b: V, accuracy: Float, file: StaticString = #filePath, line: UInt = #line) {
  XCTAssertLessThanOrEqual(simd_abs(a - b).max(), accuracy, "\(a) is not \(b)", file: file, line: line)
}
