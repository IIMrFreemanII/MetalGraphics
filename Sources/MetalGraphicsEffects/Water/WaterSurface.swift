import Foundation
import MetalGraphicsSimulation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif
import os
import simd

/// Makes the surface of water out of its particles, on the GPU. How is in WaterSurface.metal. The same picture gives the same mesh, bit for bit.
///
/// Use it from one thread at a time.
public final class WaterSurface {
  private let device: any MTLDevice
  private let work: GPUWork
  private let pipelines: GPUPipelines
  private let frame: AirFrame
  private let spent = OSAllocatedUnfairLock(initialState: 0.0)
  /// Time on the GPU of the last `make`.
  var milliseconds: Double { spent.withLock { $0 } }
  /// Vertices and quads of the last mesh, from which the room for the next one is guessed.
  private var last = (vertices: 0, quads: 0)
  private var moves = false

  public init(on device: any MTLDevice) throws {
    self.device = device
    work = try GPUWork(on: device)
    pipelines = try airKernels.pipelines(on: device)
    frame = try AirFrame(device)
  }
  deinit { work.settle() }

  // As the shaders take it.
  private struct Grid { var box: SIMD4<Float>, walls, blocks: SIMD4<Int32>, cut: SIMD4<Float>, count: SIMD4<UInt32> }

  /// The surface of a picture, or as it is some seconds later when each particle just goes on. What is solid cuts it: it goes a millimetre or less into it and no farther.
  /// Particles on their own are small balls beside it, and so is each of the `beads`: a place and a radius, below 0 for a bubble in the water. Waits until the GPU has it.
  public func make(_ picture: WaterPicture, obstacles: [AirObstacle] = [], ahead: Float = 0, beads: [SIMD4<Float>] = []) throws -> WaterMesh {
    guard obstacles.count <= WaterSolver.mostSolids else { throw EffectError("Water meets at most \(WaterSolver.mostSolids) objects.") }
    try picture.finish()
    spent.withLock { $0 = 0 }
    let box = picture.box, n = box.blocks &* 2, all = n.x * n.y * n.z, particles = picture.count, slots = bound(picture, moves: ahead != 0)
    guard particles > 0, slots > 0 else { return try mesh(0, 0, 0, beads, 0) }
    var masks = [UInt32](repeating: 0, count: all)
    box.touch(obstacles, from: 0, side: 4, near: 1, &masks)
    let nodes = 512 * slots, rows = 64 * slots, groups = (particles + 63) / 64

    if ahead != 0 {
      _ = try room("moved", particles, of: SIMD4<UInt32>.self)
      try room("rate", 1, of: Float.self)[0] = ahead / box.cell
    }
    moves = ahead != 0
    let touch = try room("touch", all, of: UInt32.self)
    masks.withUnsafeBufferPointer { touch.update(from: $0.baseAddress!, count: all) }
    // Whole numbers that shaders are given: the axes, then how many blocks, rows and particles, and which of the counts each prefix sum gives.
    let numbers = try room("numbers", 16, of: UInt32.self)
    for (i, v) in [0, 1, 2, all, rows, 0, 1, 2, 3, 64 * groups].enumerated() { numbers[i] = UInt32(v) }
    let state = try room("state", 4, of: UInt32.self)
    state.update(repeating: 0, count: 4)
    for name in ["marks", "live", "blockStarts", "slots"] { _ = try room(name, all, of: UInt32.self) }
    _ = try room("tally", max(all / 64 + 1, slots, groups), of: UInt32.self)
    _ = try room("dropTally", groups, of: UInt32.self)
    _ = try room("list", slots, of: UInt32.self)
    _ = try room("near", 27 * slots, of: UInt32.self)
    _ = try room("solid", nodes, of: Float.self)
    _ = try room("blurred", 6 * nodes, of: Float.self)
    _ = try room("sums", 6 * nodes, of: Float.self)
    _ = try room("value", nodes, of: Float.self)
    _ = try room("vertexOf", nodes, of: UInt32.self)
    for name in ["rowVertices", "rowQuads", "vertexStarts", "quadStarts"] { _ = try room(name, rows, of: UInt32.self) }
    var vertexRoom = max(4096, particles / 4, last.vertices + last.vertices / 4), quadRoom = max(4096, particles / 4, last.quads + last.quads / 4)
    var dropRoom = 4096

    /// Room for what is written, and the numbers of the grid with it. Asked for anew each time: only so does a GPU with memory of its own get what has changed.
    func outputs() throws {
      let grid = try room("grid", 1, of: Grid.self)
      _ = try room("vertices", 8 * vertexRoom, of: Float.self)
      _ = try room("indices", 6 * quadRoom, of: UInt32.self)
      _ = try room("drops", dropRoom, of: SIMD4<Float>.self)
      grid[0] = Grid(box: SIMD4(box.corner, box.cell / 2), walls: SIMD4(SIMD3<Int32>(truncatingIfNeeded: (box.cells &+ 1) &* 2), Int32(box.closed.rawValue)),
                     blocks: SIMD4(SIMD3<Int32>(truncatingIfNeeded: n), Int32(all)), cut: [min(0.05 * box.cell, 0.001), 0, 0, 0],
                     count: [UInt32(particles), UInt32(slots), UInt32(vertexRoom), UInt32(quadRoom)])
    }
    try outputs()

    try run(picture, obstacles) { run in
      func fill(_ name: String, _ bytes: Int) { run.encoder.fill(buffer: self.frame.buffer(name), range: 0..<bytes, value: 0) }
      func number(_ i: Int, _ index: Int) { run.buffer("numbers", index, offset: 4 * i) }
      /// Where each of a row of `count` numbers begins, with their sum in the state.
      func count(_ each: String, _ starts: String, _ size: Int, numbered: Int, into which: Int) {
        run.buffer("state", 1)
        run.buffer(each, 3)
        run.buffer("tally", 4)
        run.buffer(starts, 6)
        number(numbered, 5)
        run.row("surfaceTally", (size + 63) / 64)
        run.barrier()
        number(which, 6)
        run.row("surfaceLine", 1)
        run.barrier()
        run.buffer(starts, 6)
        run.row("surfaceStarts", (size + 63) / 64)
        run.barrier()
      }
      fill("marks", 4 * all)
      fill("sums", 20 * nodes)
      run.encoder.barrier(afterEncoderStages: .blit, beforeEncoderStages: .dispatch)
      if self.moves {
        run.table.setAddress(picture.particles.gpuAddress, index: 1)
        run.buffer("moved", 2)
        run.buffer("rate", 5)
        run.row("surfaceAhead", particles)
        run.barrier()
      }
      run.buffer("grid", 0)
      self.particles(run, picture)
      run.buffer("marks", 2)
      run.row("surfaceMark", particles)
      run.barrier()
      run.buffer("live", 3)
      run.row("surfaceSpread", all)
      run.barrier()
      count("live", "blockStarts", all, numbered: 3, into: 5)
      run.buffer("list", 2)
      run.buffer("live", 3)
      run.buffer("blockStarts", 6)
      run.buffer("slots", 7)
      run.row("surfaceList", all)
      run.barrier()
      run.buffer("state", 1)
      run.buffer("near", 8)
      run.row("surfaceNear", 27 * slots)
      run.barrier()

      let cubes = SIMD3(8, 8, 8 * slots)
      self.particles(run, picture)
      run.buffer("sums", 9)
      run.row("surfaceSplat", particles)
      run.buffer("state", 1)
      run.buffer("solids", 3)
      run.buffer("touch", 4)
      run.buffer("solid", 5)
      run("surfaceSolid", cubes)
      run.barrier()
      run.buffer("blurred", 10)
      run("surfaceBlurFirst", cubes)
      run.barrier()
      for (axis, from, to) in [(1, "blurred", "sums"), (2, "sums", "blurred")] {
        number(axis, 6)
        run.buffer(from, 9)
        run.buffer(to, 10)
        run("surfaceBlur", cubes)
        run.barrier()
      }
      run.buffer("blurred", 9)
      run.buffer("value", 10)
      run.row("surfaceValue", nodes)
      run.barrier()

      run.buffer("value", 5)
      run.buffer("rowVertices", 9)
      run.buffer("rowQuads", 10)
      run.row("surfaceCount", rows)
      run.barrier()
      count("rowVertices", "vertexStarts", rows, numbered: 4, into: 6)
      count("rowQuads", "quadStarts", rows, numbered: 4, into: 7)
      // The drops.
      run.buffer("grid", 0)
      self.particles(run, picture)
      run.buffer("dropTally", 4)
      run.buffer("slots", 7)
      run.buffer("near", 8)
      run.buffer("blurred", 9)
      run.row("surfaceDropTally", groups)
      run.barrier()
      // The line takes the sum of every 64 numbers, and here each group of particles has its sum already.
      run.buffer("state", 1)
      number(9, 5)
      number(8, 6)
      run.row("surfaceLine", 1)
      run.barrier()
      self.write(run, picture, rows: rows, vertices: true, drops: 0)
    }

    guard Int(state[0]) <= slots else { throw EffectError("The picture of the water does not say right where its particles are.") }
    let vertices = Int(state[1]), quads = Int(state[2]), drops = Int(state[3])
    last = (vertices, quads)
    // The mesh again with more room, and the drops, which are not written before there is room for all.
    let fits = vertices <= vertexRoom && quads <= quadRoom
    if !fits || drops > 0 {
      (vertexRoom, quadRoom, dropRoom) = (max(vertexRoom, vertices), max(quadRoom, quads), max(dropRoom, drops))
      try outputs()
      try run(picture, obstacles) { run in self.write(run, picture, rows: rows, vertices: !fits, drops: drops > 0 ? groups : 0) }
    }
    return try mesh(vertices, 2 * quads, drops, beads, WaterSolver.dropRadius * box.cell)
  }

  private func particles(_ run: GPUPass, _ picture: WaterPicture) {
    if moves { run.buffer("moved", 1) } else { run.table.setAddress(picture.particles.gpuAddress, index: 1) }
  }
  /// The passes that write the mesh, and the drops of so many groups of particles.
  private func write(_ run: GPUPass, _ picture: WaterPicture, rows: Int, vertices: Bool, drops groups: Int) {
    run.buffer("grid", 0)
    run.buffer("state", 1)
    run.buffer("near", 8)
    if vertices {
      run.buffer("list", 2)
      run.buffer("solids", 3)
      run.buffer("touch", 4)
      run.buffer("value", 5)
      run.buffer("vertexStarts", 6)
      run.buffer("vertexOf", 7)
      run.buffer("vertices", 9)
      run.row("surfaceVertices", rows)
      run.barrier()
      run.buffer("quadStarts", 6)
      run.buffer("indices", 10)
      run.row("surfaceTriangles", rows)
    }
    if groups > 0 {
      run.barrier()
      self.particles(run, picture)
      run.buffer("dropTally", 4)
      run.buffer("slots", 7)
      run.buffer("blurred", 9)
      run.buffer("drops", 10)
      run.row("surfaceDropWrite", groups)
    }
  }

  /// One command buffer with these passes, and waits for it.
  private func run(_ picture: WaterPicture, _ obstacles: [AirObstacle], _ body: (GPUPass) -> Void) throws {
    frame.begin()
    var ended = false
    defer { if !ended { frame.command.endCommandBuffer() } }
    frame.residency.addAllocation(picture.particles)
    let solids = try room("solids", max(1, obstacles.count), of: AirSolver.Solid.self)
    for (i, o) in obstacles.enumerated() { solids[i] = try AirSolver.Solid(o.shape, o.position, o.rotation, speed: o.velocity, spin: o.spin, in: frame, device) }
    guard let encoder = frame.command.makeComputeCommandEncoder() else { throw EffectError("The GPU takes no more work.") }
    encoder.barrier(afterQueueStages: [.dispatch, .blit], beforeStages: [.dispatch, .blit], visibilityOptions: .device)
    body(GPUPass(encoder, frame, pipelines))
    encoder.endEncoding()
    frame.residency.commit()
    frame.command.endCommandBuffer()
    ended = true
    frame.value = work.commit(frame.command) { [frame, spent] feedback in
      withExtendedLifetime(frame) {}
      let time = (feedback.gpuEndTime - feedback.gpuStartTime) * 1000
      spent.withLock { $0 += time }
    }
    try work.wait(for: frame.value)
    if let reason = work.stopReason { throw EffectError(reason) }
  }

  private func room<T>(_ name: String, _ count: Int, of type: T.Type) throws -> UnsafeMutablePointer<T> { try frame.room(name, count, of: type, device) }

  /// A mesh of its own, copied out of what is worked with, with balls for the drops and beads.
  private func mesh(_ vertexCount: Int, _ triangleCount: Int, _ dropCount: Int, _ beads: [SIMD4<Float>], _ radius: Float) throws -> WaterMesh {
    func make(_ bytes: Int) throws -> any MTLBuffer {
      guard let made = device.makeBuffer(length: max(bytes, 16), options: .storageModeShared) else { throw EffectError("There is no memory for the surface of the water.") }
      return made
    }
    func copy(_ name: String, _ bytes: Int, to made: any MTLBuffer) { if bytes > 0 { made.contents().copyMemory(from: frame.buffer(name).contents(), byteCount: bytes) } }
    let drops = try make(16 * dropCount)
    copy("drops", 16 * dropCount, to: drops)
    let loose = UnsafeBufferPointer(start: drops.contents().assumingMemoryBound(to: SIMD4<Float>.self), count: dropCount), balls = dropCount + beads.count, ball = Ball.fitting(balls)
    let vertices = try make(32 * (vertexCount + balls * ball.points.count)), indices = try make(12 * (triangleCount + balls * ball.corners.count / 3))
    copy("vertices", 32 * vertexCount, to: vertices)
    copy("indices", 12 * triangleCount, to: indices)
    ball.write(balls, vertices, vertexCount, indices, triangleCount) { $0 < dropCount ? SIMD4(loose[$0].x, loose[$0].y, loose[$0].z, radius) : beads[$0 - dropCount] }
    return WaterMesh(vertices: vertices, vertexCount: vertexCount + balls * ball.points.count, indices: indices, triangleCount: triangleCount + balls * ball.corners.count / 3, drops: drops, dropCount: dropCount)
  }

  /// Nothing but balls, as foam is: a place and a radius each.
  public static func balls(_ beads: [SIMD4<Float>], on device: any MTLDevice) throws -> WaterMesh {
    let ball = Ball.fitting(beads.count)
    guard let vertices = device.makeBuffer(length: max(16, 32 * beads.count * ball.points.count), options: .storageModeShared),
      let indices = device.makeBuffer(length: max(16, 4 * beads.count * ball.corners.count), options: .storageModeShared), let drops = device.makeBuffer(length: 16, options: .storageModeShared)
    else { throw EffectError("There is no memory for the foam.") }
    ball.write(beads.count, vertices, 0, indices, 0) { beads[$0] }
    return WaterMesh(vertices: vertices, vertexCount: beads.count * ball.points.count, indices: indices, triangleCount: beads.count * ball.corners.count / 3, drops: drops, dropCount: 0)
  }
  /// A ball of few triangles, as large as a round one: 20 of them, or 8 where there are very many.
  struct Ball: Sendable {
    let points: [SIMD3<Float>], corners: [UInt32], scale: Float
    static func fitting(_ count: Int) -> Ball { count > 60_000 ? eight : twenty }
    static let eight = Ball([[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]], [2, 4, 0, 2, 0, 5, 2, 5, 1, 2, 1, 4, 3, 0, 4, 3, 5, 0, 3, 1, 5, 3, 4, 1])
    static let twenty: Ball = {
      let g = (1 + Float(5).squareRoot()) / 2
      return Ball([[-1, g, 0], [1, g, 0], [-1, -g, 0], [1, -g, 0], [0, -1, g], [0, 1, g], [0, -1, -g], [0, 1, -g], [g, 0, -1], [g, 0, 1], [-g, 0, -1], [-g, 0, 1]],
                  [0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11, 1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8, 3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9, 4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1])
    }()
    private init(_ all: [SIMD3<Float>], _ corners: [UInt32]) {
      let points = all.map(simd_normalize)
      let volume = stride(from: 0, to: corners.count, by: 3).reduce(Float(0)) { $0 + simd_dot(points[Int(corners[$1])], simd_cross(points[Int(corners[$1 + 1])], points[Int(corners[$1 + 2])])) / 6 }
      (self.points, self.corners, scale) = (points, corners, cbrt(4 / 3 * .pi / volume))
    }
    func write(_ count: Int, _ vertices: any MTLBuffer, _ firstVertex: Int, _ indices: any MTLBuffer, _ firstTriangle: Int, _ bead: (Int) -> SIMD4<Float>) {
      let v = vertices.contents().assumingMemoryBound(to: SIMD4<Float>.self) + 2 * firstVertex, t = indices.contents().assumingMemoryBound(to: UInt32.self) + 3 * firstTriangle
      for b in 0..<count {
        let bead = bead(b), size = abs(bead.w) * scale, first = b * points.count, corner = b * corners.count, base = UInt32(firstVertex + first)
        for (i, p) in points.enumerated() {
          v[2 * (first + i)] = SIMD4(SIMD3(bead.x, bead.y, bead.z) + size * p, 0)
          v[2 * (first + i) + 1] = SIMD4(bead.w < 0 ? -p : p, 0)
        }
        // A bubble is a hole in the water: its sides look in.
        for i in corners.indices { t[corner + i] = base + corners[bead.w < 0 ? i / 3 * 3 + 2 - i % 3 : i] }
      }
    }
  }

  /// At least as many blocks of 8 nodes as the GPU lists: those beside the blocks of 8 cells that have particles.
  private func bound(_ picture: WaterPicture, moves: Bool) -> Int {
    let more = moves ? 2 : 0, coarse = picture.box.blocks, n = coarse &* 2
    var marks = [Bool](repeating: false, count: n.x * n.y * n.z), count = 0
    for b in picture.blocks {
      let k = Int(b), at = SIMD3(k % coarse.x, k / coarse.x % coarse.y, k / (coarse.x * coarse.y)) &* 2
      let low = simd_max(at &- 1 &- more, .zero), high = simd_min(at &+ 2 &+ more, n &- 1)
      for z in low.z...high.z { for y in low.y...high.y { for x in low.x...high.x {
        let i = x + n.x * (y + n.y * z)
        if !marks[i] { marks[i] = true; count += 1 }
      } } }
    }
    return count
  }
}
