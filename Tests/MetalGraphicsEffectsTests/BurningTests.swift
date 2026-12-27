#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// Things that catch fire: their form as the air sees it, and wood that heats up, chars and glows as measured.
final class BurningTests: XCTestCase {
  private var device: (any MTLDevice)!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }
  private func note(_ line: String) { print("MEASURED \(name): \(line)") }

  // MARK: forms

  func testAFieldKnowsHowFarTheSurfaceIs() throws {
    let ball = Form.ball(0.1, at: [0.3, 0, 0])
    let start = Date()
    let field = try SolidField(positions: ball.positions, indices: ball.indices, cell: 0.004)
    note("a ball of \(ball.indices.count / 3) triangles on \(field.count) places took \(Int(-start.timeIntervalSinceNow * 1000)) ms")
    XCTAssertEqual(field.volume, 4 / 3 * .pi * 0.001, accuracy: 0.03 * 0.0042)
    XCTAssertEqual(field.reach, 0.4, accuracy: 0.001)
    var worst: Float = 0
    for p in [SIMD3<Float>(0.3, 0, 0), [0.35, 0.02, 0], [0.3, 0.09, 0.01], [0.42, 0, 0], [0.3, -0.11, 0.05]] {
      worst = max(worst, abs(field.distance(p) - (simd_distance(p, [0.3, 0, 0]) - 0.1)))
    }
    note("furthest off by \(worst * 1000) mm")
    XCTAssertLessThan(worst, 0.003)
    XCTAssertGreaterThan(simd_dot(field.normal([0.3, 0.1, 0]), [0, 1, 0]), 0.99)
  }
  func testPiecesMayLieInEachOtherButHaveNoHoles() throws {
    let a = Form.box([0.1, 0.02, 0.02]), b = Form.box([0.02, 0.1, 0.02])
    let field = try SolidField(positions: a.positions + b.positions, indices: a.indices + b.indices.map { $0 + UInt32(a.positions.count) }, cell: 0.005)
    for p in [SIMD3<Float>.zero, [0.08, 0, 0], [0, -0.08, 0]] { XCTAssertLessThan(field.distance(p), -0.01) }
    XCTAssertGreaterThan(field.distance([0.08, 0.08, 0]), 0.05)
    XCTAssertThrowsError(try SolidField(positions: a.positions, indices: Array(a.indices.dropLast(6)), cell: 0.005))
    XCTAssertEqual(field, try SolidField(positions: a.positions + b.positions, indices: a.indices + b.indices.map { $0 + UInt32(a.positions.count) }, cell: 0.005))
    XCTAssertNotEqual(field, try SolidField(positions: a.positions, indices: a.indices, cell: 0.005))
  }
  func testSkinHasPointsAllOver() throws {
    let log = Form.log(radius: 0.04, half: 0.2)
    let skin = try BurningSkin(SolidField(positions: log.positions, indices: log.indices, cell: 0.006))
    let area: Float = 2 * .pi * 0.04 * 0.4 + 2 * .pi * 0.0016
    note("\(skin.points.count) points on \(skin.area) m², which is \(area)")
    XCTAssertEqual(skin.area, area, accuracy: 0.03 * area)
    for p in skin.points where abs(p.place.x) < 0.15 {
      XCTAssertEqual(simd_length(SIMD2(p.place.y, p.place.z)), 0.04, accuracy: 0.0015)
      XCTAssertEqual(p.depth, 0.02, accuracy: 0.006)
    }
    let k = try XCTUnwrap(skin.point(at: [0.05, 0.04, 0]))
    XCTAssertLessThan(simd_distance(skin.points[k].place, [0.05, 0.04, 0]), 0.007)
  }

  // MARK: wood
  /// A plate of wood in still air, warmed from above, and what was left of it after each second of its own time.
  private func warm(_ kilowatts: Float, minutes: Float, pace: Float = 60, moisture: Float = 0.12) throws -> [AirSolver.State] {
    let plate = Form.box([0.05, 0.02, 0.05]), skin = try BurningSkin(SolidField(positions: plate.positions, indices: plate.indices, cell: 0.005))
    let air = try AirSolver(AirBox(size: [0.6, 0.6, 0.6], cell: 0.6 / 32), on: device)
    let body = AirBurning(id: UUID(), skin: skin, position: [0, 0.2, 0], moisture: moisture, pace: pace, warmed: kilowatts)
    var states = [AirSolver.State]()
    for _ in 0..<Int(minutes * 60 * 120 / pace) {
      try air.step(fuel: .wood, burning: [body])
      states += air.takeStates()
    }
    try air.wait()
    return states + air.takeStates()
  }
  /// Softwood chars by 0.65 mm in a minute (Eurocode 5), and faster in the first minutes, before char keeps the heat out.
  func testWoodCharsAsMeasured() throws {
    for flux in [Float(25), 50, 75] {
      let states = try warm(flux, minutes: 12)
      // The plate burns from both sides, and has 14.3 mm of wood for each side by its volume and skin.
      let depth: Float = 0.0004 / (2 * 0.01 + 4 * 0.004) * 1000
      func left(_ minute: Float) -> Float { states[min(Int(minute * 60 * 2), states.count) - 1].wood }
      let line = [1, 2, 4, 6, 8, 10, 12].map { String(format: "%.0f min %.2f", $0, left($0)) }.joined(separator: ", ")
      let rate = (left(2) - left(8)) * depth / 6
      note("\(flux) kW/m²: \(line); \(rate) mm a minute; skin \(Int(states.map(\.hottestSkin).max()!)) K, gas \(states.map(\.gas).max()!) g/s")
      XCTAssert((0.6...1.15).contains(rate), "\(rate) mm a minute")
      XCTAssert((900...1350).contains(states.map(\.hottestSkin).max()!))
    }
  }
  /// With a flame beside it, wood catches fire from 12 kW/m², give or take 2. Its skin is 573 to 640 K hot then (Babrauskas); here it takes some 70 K more.
  func testWoodCatchesFireFromSoMuchHeat() throws {
    var last = Float.infinity
    for flux in [Float(9), 14, 20, 30] {
      let states = try warm(flux, minutes: flux < 10 ? 15 : 6)
      // The place that is alight first is the hottest, just before its own flame heats it.
      let first = states.firstIndex { $0.burning > 0.01 }.map { (after: Float($0) / 2, at: states[max(0, $0 - 1)].hottestSkin) }
      note("\(flux) kW/m²: " + (first.map { String(format: "burns after %.0f s at %.0f K", $0.after, $0.at) } ?? "never burns, \(states.last!.hottestSkin) K"))
      if flux < 10 { XCTAssertNil(first) } else {
        let first = try XCTUnwrap(first)
        XCTAssertLessThan(first.after, last)
        XCTAssert((573...740).contains(first.at), "\(first.at) K")
        last = first.after
      }
    }
  }
}

extension BurningTests {
  // MARK: a campfire

  /// Six logs that lean on each other over a heap of sticks.
  static func pile(cell: Float) throws -> BurningSkin {
    var all: Form.Mesh = ([], [])
    func add(_ log: Form.Mesh, _ turn: simd_quatf, _ at: SIMD3<Float>) {
      all.indices += log.indices.map { $0 + UInt32(all.positions.count) }
      all.positions += log.positions.map { turn.act($0) + at }
    }
    for k in 0..<6 {
      let around = simd_quatf(angle: Float(k) * .pi / 3 + 0.2, axis: [0, 1, 0]), lean: Float = k % 2 == 0 ? 0.62 : 0.5
      add(Form.log(radius: 0.04, half: 0.2), around * simd_quatf(angle: lean, axis: [0, 0, 1]), around.act([-0.165, 0.04 + 0.2 * sin(lean), 0.01]))
    }
    for k in 0..<22 {
      func any(_ n: Int) -> Float { let x = sin(Float(k * 7 + n) * 12.9898) * 43758.547; return x - x.rounded(.down) }
      let turn = simd_quatf(angle: any(1) * .pi, axis: [0, 1, 0]) * simd_quatf(angle: (any(2) - 0.5) * 0.7, axis: [0, 0, 1])
      add(Form.log(radius: 0.007 + 0.006 * any(3), half: 0.05 + 0.04 * any(4)), turn, [0.2 * (any(5) - 0.5), 0.015 + 0.07 * any(6), 0.2 * (any(7) - 0.5)])
    }
    return try BurningSkin(SolidField(positions: all.positions, indices: all.indices, cell: cell))
  }
  /// A small flame at one corner sets it alight. It burns for a while by itself, and then its coals glow on.
  func testAPileBurnsDown() throws {
    let skin = try Self.pile(cell: 0.006)
    let air = try AirSolver(AirBox(size: [1.4, 1.9, 1.4], cell: 0.015), on: device)
    let body = AirBurning(id: UUID(), skin: skin, pace: 30)
    let lighter = AirSource(shape: .cylinder(radius: 0.04, half: 0.01), position: [0.09, 0.02, 0.03], fuel: 6 / 14)
    var seconds = [(power: Float, embers: Int, pops: Int, state: AirSolver.State)]()
    for second in 0..<32 {
      for _ in 0..<120 { try air.step(weather: AirWeather(turbulence: 0.5), sources: second < 6 ? [lighter] : [], fuel: .wood, burning: [body]) }
      let last = try air.state(), all = air.takeStates()
      seconds.append((Float(all.map(\.burning).reduce(0, +)) / Float(max(1, all.count)), all.map(\.embers).max() ?? 0, all.filter { $0.crackle > 0 }.count, last))
      if second % 4 == 3 {
        note(String(format: "%2d s: %.1f kW, wood %.2f, %.2f g/s, %.3f m² glow, %.0f K, %d embers, %d pops, %.2f ms a step", second + 1, seconds[second].power, last.wood, last.gas,
                    last.glowing, last.hottestSkin, seconds[second].embers, seconds[second].pops, last.milliseconds))
      }
    }
    let most = seconds.map(\.power).max()!, highest = seconds.firstIndex { $0.power == most }!
    XCTAssertGreaterThan(most, 12)
    XCTAssertGreaterThan(seconds[8].power, 8, "It burns on without the lighter.")
    XCTAssertGreaterThan(seconds[highest].embers, 20)
    XCTAssertGreaterThan(seconds[highest].pops, 5)
    let coals = try XCTUnwrap(seconds[highest...].first { $0.power < 1.5 }).state
    XCTAssertGreaterThan(coals.glowing, 0.03)
    XCTAssert((950...1400).contains(coals.hottestSkin), "\(coals.hottestSkin) K")
    XCTAssertLessThan(coals.wood, 0.85)
    XCTAssert(zip(seconds, seconds.dropFirst()).allSatisfy { $0.state.wood >= $1.state.wood })
  }
  /// What is worked out in fine air for a film goes as it went in the coarse air of the viewport.
  func testFineAirBurnsAsCoarseAirDoes() throws {
    let skin = try Self.pile(cell: 0.006), lighter = AirSource(shape: .cylinder(radius: 0.04, half: 0.01), position: [0.09, 0.02, 0.03], fuel: 6 / 14)
    let left = try [0.02, 0.015, 0.01].map { cell -> Float in
      let air = try AirSolver(AirBox(size: [1.2, 1.5, 1.2], cell: Float(cell)), on: device), body = AirBurning(id: UUID(), skin: skin, pace: 30, strength: 2)
      for _ in 0..<720 { try air.step(weather: AirWeather(turbulence: 0.5), sources: [lighter], fuel: .wood, burning: [body]) }
      let state = try air.state()
      note("cells of \(cell) m: wood \(state.wood), glow \(state.glowing) m²")
      return state.wood
    }
    XCTAssertLessThan(left[1], 0.92)
    for some in left { XCTAssertEqual(1 - some, 1 - left[1], accuracy: 0.3 * (1 - left[1])) }
  }
  /// More gas from the same skin makes a larger fire, and the lighter alone leaves wet wood cold.
  func testStrengthAndMoisture() throws {
    let skin = try Self.pile(cell: 0.012), lighter = AirSource(shape: .cylinder(radius: 0.04, half: 0.01), position: [0.09, 0.02, 0.03], fuel: 6 / 14)
    func power(_ strength: Float, _ moisture: Float) throws -> Double {
      let air = try AirSolver(AirBox(size: [1.2, 1.5, 1.2], cell: 0.02), on: device), body = AirBurning(id: UUID(), skin: skin, moisture: moisture, pace: 30, strength: strength)
      for _ in 0..<600 { try air.step(weather: AirWeather(turbulence: 0.5), sources: [lighter], fuel: .wood, burning: [body]) }
      _ = try air.state()
      return air.takeStates().suffix(120).map(\.burning).reduce(0, +) / 120
    }
    let (usual, strong, wet) = (try power(1, 0.12), try power(2, 0.12), try power(1, 1))
    note("5 s: \(usual) kW, with twice the gas \(strong), wet \(wet)")
    XCTAssertGreaterThan(strong, 1.8 * usual)
    XCTAssertLessThan(wet, 0.8 * usual)
    let air = try AirSolver(AirBox(size: [1.2, 1.5, 1.2], cell: 0.03), on: device)
    XCTAssertThrowsError(try air.step(sources: [lighter], fuel: .petrol, burning: [AirBurning(id: UUID(), skin: skin)]))
  }
  /// Air flows around the field of a ball as around the ball.
  func testAFieldStirsAsItsShapeDoes() throws {
    let ball = Form.ball(0.2), field = try SolidField(positions: ball.positions, indices: ball.indices, cell: 0.02)
    let moved = try [AirShape.sphere(radius: 0.2), .field(field)].map { shape -> Double in
      let air = try AirSolver(AirBox(size: [2, 2, 2], cell: 1 / 32), on: device, all: true)
      for t in 1...120 { try air.step(obstacles: [AirObstacle(shape: shape, position: [Float(t) / 120 - 0.5, 1, 0], velocity: [1, 0, 0])]) }
      return try air.state().motion
    }
    note("motion \(moved[0]) J by the ball, \(moved[1]) by its field")
    XCTAssertEqual(moved[1] / moved[0], 1, accuracy: 0.05)
  }
  /// What burns goes on from a moment that was kept exactly as if nothing had been, embers and all.
  func testAMomentKeepsWhatBurns() throws {
    let skin = try Self.pile(cell: 0.012), body = AirBurning(id: UUID(), skin: skin, pace: 30)
    let lighter = AirSource(shape: .cylinder(radius: 0.04, half: 0.01), position: [0.09, 0.02, 0.03], fuel: 6 / 14)
    func on(_ air: AirSolver, _ steps: Int) throws { for _ in 0..<steps { try air.step(sources: [lighter], fuel: .wood, burning: [body]) } }
    let air = try AirSolver(AirBox(size: [0.96, 0.96, 0.96], cell: 0.03), on: device)
    try on(air, 200)
    let kept = try air.save()
    try on(air, 60)
    let a = try air.state()
    XCTAssertGreaterThan(a.embers, 0)
    let other = try AirSolver(AirBox(size: [0.96, 0.96, 0.96], cell: 0.03), on: device)
    try other.restore(kept)
    try on(other, 60)
    let b = try other.state()
    XCTAssertEqual([a.wood, a.gas, a.glowing, a.hottestSkin], [b.wood, b.gas, b.glowing, b.hottestSkin])
    XCTAssertEqual(a.embers, b.embers)
    XCTAssertEqual(a.burning, b.burning)
    // Also where no step follows.
    XCTAssertEqual(try bytes(air.volume(moves: true)), try bytes(other.volume(moves: true)))
  }

  // MARK: pictures

  private func bytes(_ volume: AirVolume) throws -> [Data] {
    if let ready = volume.ready { XCTAssert(ready.event.wait(untilSignaledValue: ready.value, timeoutMS: 10_000)) }
    let heads = try XCTUnwrap(volume.heads)
    var links = Data(count: 2 * heads.width * heads.height * heads.depth)
    links.withUnsafeMutableBytes {
      heads.getBytes($0.baseAddress!, bytesPerRow: 2 * heads.width, bytesPerImage: 2 * heads.width * heads.height,
                     from: MTLRegionMake3D(0, 0, 0, heads.width, heads.height, heads.depth), mipmapLevel: 0, slice: 0)
    }
    return try [XCTUnwrap(volume.skins), XCTUnwrap(volume.embers)].map { Data(bytes: $0.contents(), count: $0.length) } + [links]
  }
  private typealias Seen = (at: SIMD3<Float>, heat: Float, speed: SIMD3<Float>)
  private func embers(_ data: Data) -> [Seen] {
    data.withUnsafeBytes { all in
      (0..<Int(all.load(fromByteOffset: 32, as: UInt32.self))).map { i in
        let at = all.load(fromByteOffset: AirVolume.Embers.head + 32 * i, as: SIMD4<Float>.self), speed = all.load(fromByteOffset: AirVolume.Embers.head + 32 * i + 16, as: SIMD4<Float>.self)
        return ([at.x, at.y, at.z], at.w, [speed.x, speed.y, speed.z])
      }
    }
  }
  /// The embers that a ray finds in a group of 8 cells.
  private func found(_ volume: AirVolume, _ data: [Data], _ group: SIMD3<Int>) -> Set<Int> {
    let n = volume.cells / 8, first = AirVolume.Embers.head + AirVolume.Embers.most * AirVolume.Embers.stride
    var link = Int(data[2].withUnsafeBytes { $0.load(fromByteOffset: 2 * (group.x + n.x * (group.y + n.y * group.z)), as: UInt16.self) }), all = Set<Int>()
    while link > 0 {
      let k = data[1].withUnsafeBytes { $0.load(fromByteOffset: first + 4 * (link - 1), as: UInt32.self) }
      all.insert(Int(k & 0xffff))
      link = Int(k >> 16)
    }
    return all
  }
  /// A picture says how the skin is and where embers fly, each to be found where it is. It comes back from a file as it was.
  func testAPictureShowsWhatBurns() throws {
    let skin = try Self.pile(cell: 0.012), body = AirBurning(id: UUID(), skin: skin, pace: 30, embers: 4)
    let lighter = AirSource(shape: .cylinder(radius: 0.08, half: 0.01), position: [0.05, 0.02, 0.03], fuel: 1)
    let air = try AirSolver(AirBox(size: [0.96, 0.96, 0.96], cell: 0.03), on: device)
    for _ in 0..<480 { try air.step(sources: [lighter], fuel: .wood, burning: [body]) }
    let state = try air.state(), volume = try air.volume(moves: true), data = try bytes(volume), all = embers(data[1])
    XCTAssertEqual(volume.points, skin.points.count)
    XCTAssertEqual(all.count, state.embers)
    XCTAssertGreaterThan(all.count, 10)
    let points = data[0].withUnsafeBytes { Array($0.bindMemory(to: SIMD4<Float16>.self)) }
    let hottest = Float(points.map(\.x).max()!) * 1000
    XCTAssertEqual(hottest, state.hottestSkin, accuracy: 0.003 * hottest)
    XCTAssert(points.allSatisfy { (0...1).contains($0.y) && $0.z >= 0 && (0...1).contains($0.w) })
    XCTAssertGreaterThan(points.map(\.y).max()!, 0.9, "Some of it is char.")

    func check(_ volume: AirVolume, _ data: [Data], _ all: [Seen]) {
      for (i, e) in all.enumerated() {
        for end in [-0.5, 0, 0.5] as [Float] {
          let p = (e.at + end * AirVolume.Embers.streak * e.speed - volume.origin) / (8 * volume.cell)
          guard p.min() >= 0, p.x < Float(volume.cells.x / 8), p.y < Float(volume.cells.y / 8), p.z < Float(volume.cells.z / 8) else { continue }
          XCTAssert(found(volume, data, SIMD3<Int>(p)).contains(i), "Ember \(i) is not where it is.")
        }
      }
    }
    check(volume, data, all)
    let packed = try XCTUnwrap(try AirPacking.unpack(AirPacking.pack(volume), from: VolumePool(), on: device))
    XCTAssertEqual(try bytes(packed), data)
    XCTAssertEqual(packed.points, volume.points)

    // A moment later the embers are further on their way, and the skin is as it was.
    let later = try AirMover(on: device).moved(volume, by: 0.004), moved = try bytes(later), on = embers(moved[1])
    XCTAssertEqual(moved[0], data[0])
    XCTAssertEqual(on.count, all.count)
    for (a, b) in zip(all, on) { XCTAssertLessThan(simd_distance(a.at + 0.004 * a.speed, b.at), 1e-5) }
    check(later, moved, on)
    XCTAssertNotNil(later.lightness)

    // One that is made by hand is linked in the same way.
    let hand = try AirVolume(air.box, on: device, density: { _ in 0 }, skins: points.map { SIMD4<Float>($0) }, embers: all), made = try bytes(hand)
    XCTAssertEqual(made[0], data[0])
    check(hand, made, all)
  }
}

/// Closed forms made of triangles.
enum Form {
  typealias Mesh = (positions: [SIMD3<Float>], indices: [UInt32])
  static func box(_ half: SIMD3<Float>) -> Mesh {
    let p = (0..<8).map { half * SIMD3($0 & 1 == 0 ? -1 : 1, $0 & 2 == 0 ? -1 : 1, $0 & 4 == 0 ? -1 : 1) }
    let faces: [[UInt32]] = [[0, 4, 6, 2], [1, 3, 7, 5], [0, 1, 5, 4], [2, 6, 7, 3], [0, 2, 3, 1], [4, 5, 7, 6]]
    return (p, faces.flatMap { [$0[0], $0[1], $0[2], $0[0], $0[2], $0[3]] })
  }
  /// Turned around an axis along x: the radius at each place along it.
  static func turned(_ profile: [(x: Float, r: Float)], around n: Int = 48) -> Mesh {
    var p = [SIMD3<Float>](), t = [UInt32]()
    for q in profile { for k in 0..<n { let a = 2 * Float.pi * Float(k) / Float(n); p.append([q.x, q.r * cos(a), q.r * sin(a)]) } }
    for i in 0..<profile.count - 1 { for k in 0..<n {
      let a = UInt32(i * n + k), b = UInt32(i * n + (k + 1) % n), c = a + UInt32(n), d = b + UInt32(n)
      t += [a, b, d, a, d, c]
    } }
    let first = UInt32(p.count)
    p += [[profile.first!.x, 0, 0], [profile.last!.x, 0, 0]]
    for k in 0..<n {
      let last = UInt32((profile.count - 1) * n)
      t += [first, UInt32((k + 1) % n), UInt32(k), first + 1, last + UInt32(k), last + UInt32((k + 1) % n)]
    }
    return (p, t)
  }
  static func log(radius: Float, half: Float) -> Mesh { turned((0...40).map { (half * (Float($0) / 20 - 1), radius) }) }
  static func ball(_ r: Float, at middle: SIMD3<Float> = .zero) -> Mesh {
    let m = turned((0...48).map { let a = Float.pi * (Float($0) + 0.02) / 48.04; return (-r * cos(a), r * sin(a)) }, around: 96)
    return (m.positions.map { $0 + middle }, m.indices)
  }
}
