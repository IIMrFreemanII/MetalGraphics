#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import XCTest
import simd
@testable import MetalGraphicsEffects

/// The surface of water against shapes whose volume, area and place are known.
final class WaterSurfaceTests: XCTestCase {
  private var device: (any MTLDevice)!

  override func setUpWithError() throws {
    guard let found = MTLCreateSystemDefaultDevice(), found.supportsFamily(.metal4) else { throw XCTSkip("Needs a GPU with Metal 4.") }
    device = found
  }

  // MARK: Helpers

  private func note(_ line: String) { print("MEASURED \(name): \(line)") }

  /// Chance that is the same each time.
  private struct Chance: RandomNumberGenerator {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }
  /// Eight particles a cell, where `isIn` says that water is, each in the middle of an eighth of a cell and a little beside it, as `WaterSolver.fill` puts them.
  private func particles(_ box: WaterBox, _ isIn: (SIMD3<Float>) -> Bool) -> [SIMD3<Float>] {
    var chance = Chance(), spots = [SIMD3<Float>]()
    let h = box.cell / 2, n = box.cells &* 2
    for z in 0..<n.z { for y in 0..<n.y { for x in 0..<n.x {
      let jitter = SIMD3<Float>(.random(in: -0.2...0.2, using: &chance), .random(in: -0.2...0.2, using: &chance), .random(in: -0.2...0.2, using: &chance))
      let p = box.origin + h * (SIMD3(Float(x), Float(y), Float(z)) + 0.5 + jitter)
      if isIn(p) { spots.append(p) }
    } } }
    return spots
  }
  private func make(_ box: WaterBox, _ spots: [SIMD3<Float>], obstacles: [AirObstacle] = [], with surface: WaterSurface? = nil) throws -> WaterMesh {
    try (surface ?? WaterSurface(on: device)).make(WaterPicture(box, positions: spots, on: device), obstacles: obstacles)
  }

  private struct Read {
    var places, normals: [SIMD3<Float>], triangles: [SIMD3<Int>]
    var volume: Float {
      Float(triangles.reduce(0.0) { sum, t in
        let a = SIMD3<Double>(places[t.x]), b = SIMD3<Double>(places[t.y]), c = SIMD3<Double>(places[t.z])
        return sum + simd_dot(a, simd_cross(b, c)) / 6
      })
    }
    var area: Float { triangles.reduce(0) { $0 + simd_length(simd_cross(places[$1.y] - places[$1.x], places[$1.z] - places[$1.x])) / 2 } }
  }
  private func read(_ mesh: WaterMesh) -> Read {
    let v = mesh.vertices.contents().assumingMemoryBound(to: SIMD4<Float>.self), i = mesh.indices.contents().assumingMemoryBound(to: UInt32.self)
    return Read(places: (0..<mesh.vertexCount).map { SIMD3(v[2 * $0].x, v[2 * $0].y, v[2 * $0].z) },
                normals: (0..<mesh.vertexCount).map { SIMD3(v[2 * $0 + 1].x, v[2 * $0 + 1].y, v[2 * $0 + 1].z) },
                triangles: (0..<mesh.triangleCount).map { SIMD3(Int(i[3 * $0]), Int(i[3 * $0 + 1]), Int(i[3 * $0 + 2])) })
  }
  /// The volume of what is inside the closed room. The mesh itself goes a little into the walls.
  private func within(_ box: WaterBox, _ mesh: Read) -> Float {
    var inside = mesh
    inside.places = mesh.places.map { simd_clamp($0, box.origin, box.origin + box.size) }
    return inside.volume
  }
  private func drops(_ mesh: WaterMesh) -> [SIMD3<Float>] {
    let d = mesh.drops.contents().assumingMemoryBound(to: SIMD4<Float>.self)
    return (0..<mesh.dropCount).map { SIMD3(d[$0].x, d[$0].y, d[$0].z) }
  }
  private func bytes(_ mesh: WaterMesh) -> [Data] {
    [Data(bytes: mesh.vertices.contents(), count: 32 * mesh.vertexCount), Data(bytes: mesh.indices.contents(), count: 12 * mesh.triangleCount),
     Data(bytes: mesh.drops.contents(), count: 16 * mesh.dropCount)]
  }
  /// Every edge belongs to two triangles that go along it in opposite directions, or to four where a cube has two sheets. Returns how many are of four, and the edges in all.
  @discardableResult
  private func closed(_ mesh: Read, file: StaticString = #filePath, line: UInt = #line) -> (four: Int, edges: Int) {
    var edges = [SIMD2<Int>: SIMD2<Int>]()
    for t in mesh.triangles {
      for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
        XCTAssertNotEqual(a, b, file: file, line: line)
        edges[SIMD2(min(a, b), max(a, b)), default: .zero][a < b ? 0 : 1] += 1
      }
    }
    let wrong = edges.values.filter { $0.x != $0.y || $0.x < 1 || $0.x > 2 }.count
    XCTAssertEqual(wrong, 0, "edges that leave a crack", file: file, line: line)
    return (edges.values.filter { $0.x == 2 }.count, edges.count)
  }
  /// How many surfaces the mesh falls into.
  private func pieces(_ mesh: Read) -> Int {
    var parent = Array(mesh.places.indices)
    func top(_ i: Int) -> Int {
      var i = i
      while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
      return i
    }
    for t in mesh.triangles { for other in [t.y, t.z] { parent[top(other)] = top(t.x) } }
    return Set(parent.indices.map(top)).count
  }
  private func ball(cells: Float = 8) throws -> (box: WaterBox, spots: [SIMD3<Float>], middle: SIMD3<Float>, radius: Float) {
    let box = try WaterBox(size: [0.48, 0.48, 0.48], cell: 0.02), middle = SIMD3<Float>(0.003, 0.241, -0.002), radius = cells * box.cell
    return (box, particles(box) { simd_distance($0, middle) < radius }, middle, radius)
  }

  // MARK: Shapes

  func testABallOfWaterIsASphere() throws {
    let b = try ball(), mesh = read(try make(b.box, b.spots))
    let volume = 4 / 3 * Float.pi * pow(b.radius, 3), area = 4 * Float.pi * b.radius * b.radius
    let far = mesh.places.map { abs(simd_distance($0, b.middle) - b.radius) / b.box.cell }.max()!
    note("\(mesh.places.count) vertices, \(mesh.triangles.count) triangles, "
         + "volume \(mesh.volume / volume) of the sphere's (particles \(Float(b.spots.count) * pow(b.box.cell, 3) / 8 / volume)), area \(mesh.area / area), farthest \(far) cells")
    // What blurs the particles pulls a round surface in by about the blur's variance over the radius: 1.7 % of this ball's volume, 0.8 % at 12 cells, nothing of flat water.
    XCTAssertEqual(mesh.volume, volume, accuracy: 0.02 * volume)
    XCTAssertEqual(mesh.area, area, accuracy: 0.04 * area)
    XCTAssertLessThan(far, 0.35)
    XCTAssertGreaterThan(zip(mesh.places, mesh.normals).map { simd_dot(simd_normalize($0 - b.middle), $1) }.min()!, 0.8)
    let edges = closed(mesh)
    note("\(edges.four) of \(edges.edges) edges are of four triangles")
  }

  func testFlatWaterInABoxIsFlat() throws {
    let box = try WaterBox(size: [0.4, 0.4, 0.32], cell: 0.02, closed: .all), depth: Float = 0.15
    let spots = particles(box) { $0.y < box.origin.y + depth }, mesh = read(try make(box, spots))
    let water = box.size.x * depth * box.size.z, low = box.origin, high = box.origin + box.size, overlap = min(0.05 * box.cell, 0.001)
    let top = mesh.places.filter { $0.y > depth / 2 && $0.x > low.x + 3 * box.cell && $0.x < high.x - 3 * box.cell && $0.z > low.z + 3 * box.cell && $0.z < high.z - 3 * box.cell }
    let heights = top.map { Double(($0.y - low.y - depth) / box.cell) }, mean = heights.reduce(0, +) / Double(heights.count)
    let spread = (heights.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(heights.count)).squareRoot()
    let deepest = mesh.places.map { max((low - $0).max(), ($0 - high).max()) }.max()!, bottom = mesh.places.map(\.y).min()!
    let inside = within(box, mesh), shell = overlap * (box.size.x * box.size.z + 2 * depth * (box.size.x + box.size.z))
    note("volume \(inside / water) of the water's in the room, \(mesh.volume / water) with what is in the walls, "
         + "top \(mean) ± \(spread) cells from the height, deepest \(deepest * 1000) mm in a wall, bottom \((bottom - low.y) * 1000) mm")
    XCTAssertEqual(inside, water, accuracy: 0.01 * water)
    XCTAssertEqual(mesh.volume, water + shell, accuracy: 0.01 * water)
    XCTAssertEqual(mean, 0, accuracy: 0.05)
    XCTAssertLessThan(spread, 0.06)
    XCTAssertLessThanOrEqual(deepest, overlap + 1e-5)
    XCTAssertLessThanOrEqual(bottom, low.y + 1e-6)
    XCTAssertGreaterThanOrEqual(bottom, low.y - overlap - 1e-5)
    let edges = closed(mesh)
    note("\(edges.four) of \(edges.edges) edges are of four triangles")
  }

  func testASplashLeavesNoCracks() throws {
    let box = try WaterBox(size: [0.64, 0.48, 0.32], cell: 0.02, closed: .all), solver = try WaterSolver(box, on: device)
    try solver.fill([WaterFill(shape: .box(half: [0.16, 0.3, 0.2]), position: box.origin + [0.16, 0.3, 0.16])])
    for _ in 0..<60 { try solver.step() }
    let surface = try WaterSurface(on: device), picture = try solver.picture(), made = try surface.make(picture), mesh = read(made)
    let edges = closed(mesh)
    note("\(picture.count) particles, \(made.vertexCount) vertices, \(made.triangleCount) triangles, "
         + "\(made.dropCount) drops, \(edges.four) of \(edges.edges) edges are of four triangles")
    XCTAssertGreaterThan(made.triangleCount, 1000)
    XCTAssertGreaterThan(mesh.volume, 0)
  }

  func testASheetOfSingleParticlesIsThere() throws {
    let box = try WaterBox(size: [0.48, 0.32, 0.48], cell: 0.02), h = box.cell / 2
    var chance = Chance(), spots = [SIMD3<Float>]()
    for z in 0..<32 { for x in 0..<32 {
      let jitter = SIMD3<Float>(.random(in: -0.2...0.2, using: &chance), .random(in: -0.2...0.2, using: &chance), .random(in: -0.2...0.2, using: &chance))
      spots.append(box.origin + h * (SIMD3(Float(x + 8), 12, Float(z + 8)) + 0.5 + jitter))
    } }
    let made = try make(box, spots), mesh = read(made), water = Float(spots.count) * pow(box.cell, 3) / 8
    let edges = closed(mesh), characteristic = mesh.places.count - edges.edges + mesh.triangles.count
    note("volume \(mesh.volume / water) of the particles', Euler characteristic \(characteristic), \(made.dropCount) drops, \(edges.four) edges of four")
    XCTAssertEqual(mesh.volume, water, accuracy: 0.35 * water)
    XCTAssertEqual(characteristic, 2)
    XCTAssertEqual(pieces(mesh), 1)
    XCTAssertEqual(made.dropCount, 0)
  }

  func testNoWebGrowsInAGap() throws {
    let box = try WaterBox(size: [0.4, 0.4, 0.4], cell: 0.02), middle: Float = 0.2, gap = 1.5 * box.cell
    let spots = particles(box) { p in
      let off = abs(p.y - middle)
      return abs(p.x) < 0.12 && abs(p.z) < 0.12 && off > gap / 2 && off < gap / 2 + 4 * box.cell
    }
    let mesh = read(try make(box, spots))
    let nearest = mesh.places.filter { abs($0.x) < 0.08 && abs($0.z) < 0.08 }.map { abs($0.y - middle) / box.cell }.min()!
    note("nearest \(nearest) cells from the middle of the gap")
    XCTAssertGreaterThan(nearest, 0.4)
    closed(mesh)
  }

  func testLonersAreDrops() throws {
    let box = try WaterBox(size: [0.8, 0.48, 0.48], cell: 0.02)
    var loners = [SIMD3<Float>]()
    for k in 0..<12 { loners.append(box.origin + [0.05 + 0.011 * Float(k % 3), 0.06 + 0.1 * Float(k % 4), 0.07 + 0.1 * Float(k / 4) + 0.0031 * Float(k)]) }
    let alone = try make(box, loners)
    XCTAssertEqual(alone.triangleCount, 20 * loners.count)
    XCTAssertEqual(alone.dropCount, loners.count)
    XCTAssertEqual(read(alone).volume, Float(loners.count) * pow(box.cell, 3) / 8, accuracy: 0.001 * Float(loners.count) * pow(box.cell, 3) / 8)
    closed(read(alone))
    for (a, b) in zip(drops(alone), loners) { XCTAssertLessThan(simd_distance(a, b), box.cell / 1000) }

    let middle = SIMD3<Float>(0.15, 0.24, 0), water = particles(box) { simd_distance($0, middle) < 0.1 }
    let both = try make(box, loners + water), found = drops(both)
    XCTAssertGreaterThan(both.triangleCount, 1000)
    XCTAssertEqual(found.count, loners.count)
    for (a, b) in zip(found, loners) { XCTAssertLessThan(simd_distance(a, b), box.cell / 1000) }
    note("\(found.count) drops beside \(both.triangleCount) triangles")
  }

  func testSolidThingsCutTheWater() throws {
    let box = try WaterBox(size: [0.4, 0.4, 0.4], cell: 0.02, closed: .all), depth: Float = 0.16, radius: Float = 0.08, middle = SIMD3<Float>(0.004, depth, -0.003)
    let spots = particles(box) { $0.y < depth && simd_distance($0, middle) > radius + 0.1 * box.cell }
    let mesh = read(try make(box, spots, obstacles: [AirObstacle(shape: .sphere(radius: radius), position: middle)]))
    let water = Float(spots.count) * pow(box.cell, 3) / 8, overlap = min(0.05 * box.cell, 0.001)
    let deepest = mesh.places.map { radius - simd_distance($0, middle) }.max()!
    let inside = within(box, mesh)
    note("volume \(inside / water) of the water's in the room, \(mesh.volume / water) with what is in the walls, deepest \(deepest * 1000) mm in the ball")
    XCTAssertEqual(inside, water, accuracy: 0.015 * water)
    XCTAssertLessThanOrEqual(deepest, overlap + 1e-5)
    closed(mesh)
  }

  func testBeadsAreBallsAndBubblesAreHoles() throws {
    let box = try WaterBox(size: [0.4, 0.4, 0.4], cell: 0.02, closed: .all), spots = particles(box) { $0.y < 0.3 }, picture = try WaterPicture(box, positions: spots, on: device)
    let surface = try WaterSurface(on: device), plain = read(try surface.make(picture)).volume, r: Float = 0.03, ball = 4 / 3 * Float.pi * r * r * r
    let with = read(try surface.make(picture, beads: [[0.05, 0.36, 0, r]])), hollow = read(try surface.make(picture, beads: [[0.05, 0.15, 0, -r]]))
    XCTAssertEqual(with.volume - plain, ball, accuracy: 0.01 * ball)
    XCTAssertEqual(hollow.volume - plain, -ball, accuracy: 0.01 * ball)
    closed(hollow)
    let many = read(try WaterSurface.balls((0..<61_000).map { [Float($0 % 100), Float($0 / 100), 0, 0.1] }, on: device))
    XCTAssertEqual(many.triangles.count, 8 * 61_000)
    XCTAssertEqual(many.normals[0].x, 1)
  }

  /// A moment later each particle has gone on: what the shutter of a camera sees.
  func testItGoesOnWithItsSpeed() throws {
    let b = try ball(cells: 5), speed = SIMD3<Float>(1.5, 0, -0.5), later: Float = 1 / 60
    let picture = try WaterPicture(b.box, positions: b.spots, velocities: b.spots.map { _ in speed }, on: device), surface = try WaterSurface(on: device)
    func middle(_ m: Read) -> SIMD3<Float> {
      m.triangles.reduce(.zero) { sum, t in
        let (a, b, c) = (m.places[t.x], m.places[t.y], m.places[t.z])
        return sum + simd_dot(a, simd_cross(b, c)) / 24 * (a + b + c)
      } / m.volume
    }
    let now = read(try surface.make(picture)), then = read(try surface.make(picture, ahead: later))
    XCTAssertLessThan(simd_distance(middle(then) - middle(now), later * speed), 0.0005)
    XCTAssertEqual(then.volume, now.volume, accuracy: 0.01 * now.volume)
    closed(then)
  }

  // MARK: The same, and room

  func testTheSamePictureGivesTheSameBytes() throws {
    let b = try ball(cells: 6), surface = try WaterSurface(on: device), picture = try WaterPicture(b.box, positions: b.spots, on: device)
    let one = bytes(try surface.make(picture))
    XCTAssertEqual(bytes(try surface.make(picture)), one)
    XCTAssertEqual(bytes(try WaterSurface(on: device).make(picture)), one)
    var chance = Chance()
    XCTAssertEqual(bytes(try make(b.box, b.spots.shuffled(using: &chance), with: surface)), one)
  }

  func testNothingAndThenMuch() throws {
    let box = try WaterBox(size: [0.96, 0.64, 0.96], cell: 0.02, closed: .all), surface = try WaterSurface(on: device)
    let empty = try make(box, [], with: surface)
    XCTAssertEqual([empty.vertexCount, empty.triangleCount, empty.dropCount], [0, 0, 0])
    let tiny = try make(box, [[0, 0.3, 0]], with: surface)
    XCTAssertEqual([tiny.vertexCount, tiny.triangleCount, tiny.dropCount], [12, 20, 1])
    // Sheets apart from each other have far more surface than the room that is guessed for them.
    let spots = particles(box) { Int(($0.y - box.origin.y) / (box.cell / 2)) % 8 == 2 }
    let large = try make(box, spots, with: surface), fresh = try make(box, spots)
    note("\(spots.count) particles, \(large.vertexCount) vertices, \(large.triangleCount) triangles")
    XCTAssertGreaterThan(large.vertexCount, spots.count / 2)
    XCTAssertEqual(bytes(large), bytes(fresh))
    closed(read(large))
  }

  func testAMillionParticlesInTime() throws {
    let box = try WaterBox(size: [2.4, 1.2, 1.2], cell: 0.015, closed: .all), solver = try WaterSolver(box, on: device)
    try solver.fill([WaterFill(shape: .box(half: [0.18, 0.5, 2]), position: box.origin + [0.18, 0.5, 0])])
    for _ in 0..<60 { try solver.step() }
    let picture = try solver.picture(), surface = try WaterSurface(on: device)
    var times = [Double](), made: WaterMesh?
    for call in 0..<9 {
      made = try surface.make(picture)
      if call >= 3 { times.append(surface.milliseconds) }
    }
    let median = times.sorted()[times.count / 2], mesh = made!
    note("\(picture.count) particles, \(mesh.vertexCount) vertices, \(mesh.triangleCount) triangles, \(mesh.dropCount) drops, "
         + "fourth call \(times[0]) ms, median \(median) ms of \(times)")
    XCTAssertLessThan(median, 30)
    closed(read(mesh))
  }
}
