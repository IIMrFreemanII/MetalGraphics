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
  func world(_ bodies: [RigidBody], gravity: V = [0, -9.81, 0], duration: Int = 720, steps: Int = 4) throws -> BodyWorld {
    guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    return try BodyWorld(bodies, gravity: gravity, duration: duration, steps: steps, on: device)
  }
}
extension BodyWorld {
  /// All bits of a tick.
  func bits(at tick: Int) throws -> Data { Data(bytes: try poseBuffer(at: tick).memory.contents, count: 64 * count) }
}
