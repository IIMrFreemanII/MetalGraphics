import Metal
import MetalGraphicsEffects
import MetalGraphicsPhysics
import XCTest
import simd
@testable import MetalGraphicsRendering

/// Bodies of a world that water carries: both are worked out together, tick by tick.
final class WaterBodiesTests: XCTestCase {
  private var device: (any MTLDevice)!
  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }

  private func crate(_ density: Float, _ position: SIMD3<Float>, half: SIMD3<Float> = SIMD3(repeating: 0.15), spin: SIMD3<Float> = .zero) -> RigidBody {
    var settings = RigidSettings(mass: density * 8 * half.x * half.y * half.z)
    settings.angular = spin
    return RigidBody(shape: .box(half: half), position: position, settings: settings)
  }
  private let floorBody = RigidBody(shape: .plane, settings: .init(mass: 0))
  private func shape(_ body: RigidBody) -> AirShape {
    guard case .box(let half) = body.shape else { return .sphere(radius: 0.1) }
    return .box(half: half)
  }
  private func track(_ size: SIMD3<Float>, _ cell: Float, depth: Float, _ bodies: [RigidBody]) throws -> WaterTrack {
    try WaterTrack(WaterBox(size: size, cell: cell, closed: .all), fills: [.init(shape: .box(half: [size.x, depth, size.z]))],
                   obstacles: bodies.map { AirObstacle(shape: shape($0), position: $0.position, rotation: $0.rotation) }, floats: [1], on: device)
  }

  /// One that is half as heavy as water swims half under it, a heavy one lies on the ground, and one that is dropped on another one lies on it.
  func testCratesFloatAndSinkAndMeet() throws { try floatAndSink { try RigidWorld($0, duration: 1200) } }
  func testTheyDoAmongManyBodies() throws { try floatAndSink { try BodyWorld($0, duration: 1200) } }
  private func floatAndSink(_ make: ([RigidBody]) throws -> any SolidWorld) throws {
    let crates = [crate(500, [-0.5, 0.55, 0]), crate(2000, [0.5, 0.6, 0.1]), crate(300, [0.5, 1.1, 0.1], half: SIMD3(repeating: 0.1), spin: [0.5, 0, 1])]
    // The sides of the tank, or the light one may drift out of it.
    let sides = [(SIMD3<Float>(1.1, 1, 0), SIMD3<Float>(0.1, 1, 0.8)), ([-1.1, 1, 0], [0.1, 1, 0.8]), ([0, 1, 0.7], [1, 1, 0.1]), ([0, 1, -0.7], [1, 1, 0.1])].map { at, half in
      RigidBody(shape: .box(half: half), position: at, settings: .init(mass: 0))
    }
    let world = try make(crates + [floorBody] + sides), water = try track([2, 1.2, 1.2], 0.04, depth: 0.5, crates)
    let floats = WaterFloats(world, crates.enumerated().map { ($0, shape($1)) } + [(3, .sphere(radius: 1))], name: [1])
    let still: WaterTrack.Input = { _ in WaterInput() }
    try water.go(to: 960, floats: floats, input: still)
    XCTAssertEqual(world.pushed, 959)
    // The water still rocks a little: over three seconds.
    let last = try stride(from: 600, through: 960, by: 5).map { try world.evaluate(at: $0).bodies }, high = (0..<3).map { i in last.reduce(0) { $0 + $1[i].position.y } / Float(last.count) }
    print("MEASURED \(name): \(high) m, \((0..<3).map { simd_length(last.last![$0].velocity) }) m/s")
    // What the first two are in at the start is no water, and what is under water of all three lifts it.
    let level = 0.5 + (0.5 * 0.027 + 0.027 + 0.3 * 0.008 - 0.1 * 0.09 - 0.05 * 0.09) / (2 * 1.2) as Float
    XCTAssertEqual(high[0], level, accuracy: 0.01)
    XCTAssertEqual(high[1], 0.15, accuracy: 0.002)
    // 30% of it is under water. A cube like that swims with an edge down, and its middle is (√½ − √0.3) of its side above the water.
    XCTAssertEqual(high[2], level + 0.2 * Float(0.5.squareRoot() - 0.3.squareRoot()), accuracy: 0.01)
    for i in 0..<3 { XCTAssertLessThan(simd_length(last.last![i].velocity), 0.15) }
  }

  /// A world with the same bodies takes what the water did to the first one, and they go the same way.
  func testAnotherWorldGoesTheSameWay() throws { try sameWay { try RigidWorld($0) } }
  func testAnotherOneOfManyBodiesDoes() throws { try sameWay { try BodyWorld($0) } }
  private func sameWay(_ make: ([RigidBody]) throws -> any SolidWorld) throws {
    let crates = [crate(400, [0, 0.7, 0], spin: [1, 0.5, 2])], water = try track([1, 0.9, 1], 0.04, depth: 0.4, crates), still: WaterTrack.Input = { _ in WaterInput() }
    func floats(_ world: any SolidWorld) -> WaterFloats { WaterFloats(world, [(0, shape(crates[0]))], name: [1]) }
    let first = try make(crates + [floorBody]), second = try make(crates + [floorBody])
    try water.go(to: 240, floats: floats(first), input: still)
    let steps = water.steps, end = try first.evaluate(at: 240).bodies[0]
    try water.go(to: 240, floats: floats(second), input: still)
    XCTAssertEqual(water.steps, steps)
    let same = try second.evaluate(at: 240).bodies[0]
    XCTAssertEqual(same.position, end.position)
    XCTAssertEqual(same.rotation, end.rotation)
    // It is not where it would be without water.
    let dry = try make(crates + [floorBody]).evaluate(at: 240).bodies[0]
    XCTAssertGreaterThan(simd_distance(dry.position, end.position), 0.1)
  }
}
