import MetalGraphicsPhysics
import XCTest

@testable import MetalGraphicsRendering

final class KernelTests: XCTestCase {
  func testSchemaAndCornerSeams() throws {
    let surface = PolygonSurface(
      points: [[0, 0, 0], [0, 1, 0], [1, 1, 0], [1, 0, 0]], primitives: [[0, 1, 2], [0, 2, 3]])
    let topology = try PolygonTopology(surface)
    XCTAssertEqual(topology.offsets, [0, 3, 6])
    XCTAssertEqual(topology.adjacency().offsets, [0, 3, 5, 8, 10])
    var c = Attributes<CornerDomain>(count: 6)
    XCTAssertThrowsError(try c.resolve(.uv))
    XCTAssertThrowsError(try c.bind(.uv, []))
    try c.bind(.uv, [[0, 0], [0, 1], [1, 1], [0.5, 0], [1, 1], [1, 0]])
    let uv = try c.resolve(.uv)
    XCTAssertNotEqual(uv[0], uv[3])
    XCTAssertThrowsError(try c.resolve(AttributeKey<CornerDomain, Float>("corner.uv")))
    XCTAssertEqual(try c.resolve(AttributeKey<CornerDomain, Float>("mask", default: 1))[0], 1)
  }
  func testKernelParity() throws {
    let program = bulgeKernel()
    let u = KernelControls(amount: 0.375)
    XCTAssertEqual(MemoryLayout<SIMD4<Float>>.stride, 16)
    for count in [0, 1, 257, 1_000_000] {
      let p = (0..<count).map { SIMD3<Float>(Float($0 % 11), 2, 3) }
      let n = [SIMD3<Float>](repeating: [0, 0.25, -1], count: count)
      let m = (0..<count).map { Float($0 % 7) / 8 }
      let cpu = try program.run(p, normals: n, activation: m, controls: u, backend: .cpu)
      let gpu = try program.run(p, normals: n, activation: m, controls: u, backend: .metal)
      XCTAssertEqual(cpu.positions, gpu.positions)
      if count == 0 { continue }
      let other = try program.run(
        p, normals: n, activation: m, controls: .init(amount: 0), backend: .metal)
      XCTAssertTrue(other.cacheHit)
      XCTAssertEqual(other.allocations, 0)
      XCTAssertEqual(other.positions, p)
      let hand = try BatchCompute.shared.run(
        source: """
          #include <metal_stdlib>
          using namespace metal;
          kernel void evaluate(device const float4 *p [[buffer(0)]],device const float4 *n [[buffer(1)]],
            device const float *a [[buffer(2)]],constant float4 &u [[buffer(3)]],device float4 *out [[buffer(4)]],
            uint i [[thread_position_in_grid]]) {if(i<uint(u.z))out[i]=p[i]+n[i]*(a[i]*u.x);}
          """, vectors: [p.map { SIMD4($0, 0) }, n.map { SIMD4($0, 0) }], scalars: m,
        controls: [u.amount, 0, Float(count), 0], count: count)
      XCTAssertTrue(
        p.indices.allSatisfy { i in
          var point = KernelPoint(p[i], n[i], m[i])
          bulge(&point, u)
          return point.position == gpu.positions[i] && SIMD4(point.position, 0) == hand.values[i]
        })
    }
    XCTAssertThrowsError(try program.run([.zero], normals: [.one], activation: [.nan], controls: u))
    XCTAssertThrowsError(try program.run([.zero], normals: [.one], activation: [], controls: u))
    XCTAssertThrowsError(
      try JSONDecoder().decode(
        PointProgram.self, from: Data(#"{"version":1,"ops":[{"multiply":{}}]}"#.utf8)
      ).metalSource())
  }
  func testLoadedHinges() throws {
    let states = [SIMD4<Float>](repeating: [0.2, 0, -1, 1], count: 513)
    let angles = states.indices.map { Float($0 % 21) * 0.15 - 1.5 }
    let cpu = try HingeSolver.solve(states, targets: angles, load: 5, ticks: 240, metal: false)
    let gpu = try HingeSolver.solve(states, targets: angles, load: 5, ticks: 240, metal: true)
    for (a, b) in zip(cpu, gpu) {
      XCTAssertEqual(a.x, b.x, accuracy: 0.0001)
      XCTAssertEqual(a.y, b.y, accuracy: 0.0001)
    }
    XCTAssertEqual(gpu[0].x, -1)
    XCTAssertEqual(gpu[20].x, 1)
  }
}

extension KernelTests {
  func testPointBenchmark() throws {
    guard ProcessInfo.processInfo.environment["POINT_BENCHMARK"] == "1" else { return }
    let program = bulgeKernel()
    for n in [1000, 16384, 100000, 1_000_000] {
      let p = [SIMD3<Float>](repeating: [1, 2, 3], count: n)
      let normals = [SIMD3<Float>](repeating: [0, 1, 0], count: n)
      let mask = (0..<n).map { Float($0 % 9) * 0.125 }
      for backend: KernelBackend in [.cpu, .metal] {
        var times = [Double]()
        for i in 0...20 {
          let start = DispatchTime.now().uptimeNanoseconds
          let report = try program.run(
            p, normals: normals, activation: mask, controls: .init(amount: Float(i) / 32),
            backend: backend)
          let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
          XCTAssertEqual(report.positions[1].y, 2 + Float(i) / 256)
          if i > 0 {
            times.append(ms)
            XCTAssertEqual(report.allocations, 0)
          }
        }
        times.sort()
        print("POINT_BENCH", n, backend, "median", times[10], "p95", times[18])
      }
    }
  }
}

extension KernelTests {
  func testStackSettlesAndRestarts() throws {
    let heights = (0..<257).map { 0.1 + Float($0 % 6) * 0.1 }
    let bodies = heights.map { SIMD4<Float>($0 + 0.35, 3 * $0 + 1.7, -0.2, 0.1) }
    let cpu = try StackSolver.settle(bodies, halfHeights: heights, ticks: 480, metal: false)
    let gpu = try StackSolver.settle(bodies, halfHeights: heights, ticks: 480, metal: true)
    let checkpoint = try StackSolver.settle(bodies, halfHeights: heights, ticks: 47, metal: true)
    let resumed = try StackSolver.settle(checkpoint, halfHeights: heights, ticks: 433, metal: true)
    XCTAssertEqual(gpu, resumed)
    for i in heights.indices {
      XCTAssertEqual(cpu[i].x, heights[i], accuracy: 0.00001)
      XCTAssertEqual(cpu[i].y, 3 * heights[i], accuracy: 0.00001)
      for j in 0..<4 { XCTAssertEqual(cpu[i][j], gpu[i][j], accuracy: 0.0001) }
      XCTAssertEqual(gpu[i].z, 0, accuracy: 0.0001)
      XCTAssertEqual(gpu[i].w, 0, accuracy: 0.0001)
    }
    XCTAssertThrowsError(try StackSolver.settle(bodies, halfHeights: [], ticks: 1, metal: true))
  }
}

extension KernelTests {
  func testSparseAndNeighborhood() throws {
    let p = [SIMD3<Float>](repeating: .zero, count: 10000)
    let n = [SIMD3<Float>](repeating: [0, 1, 0], count: p.count)
    let mask = [Float](repeating: 1, count: p.count)
    var columns = Attributes<PointDomain>(count: p.count)
    try columns.bind(.restPosition, p)
    try columns.bind(.restNormal, n)
    try columns.bind(.activation, mask)
    var destination = p
    let changed = IndexSet(stride(from: 0, to: p.count, by: 100))
    try bulgeKernel().update(
      &destination, from: columns, changed: changed, controls: .init(amount: 0.75), backend: .metal)
    XCTAssertTrue(p.indices.allSatisfy { destination[$0].y == (changed.contains($0) ? 0.75 : 0) })
    XCTAssertThrowsError(
      try bulgeKernel().update(
        &destination, from: columns, changed: IndexSet(integer: p.count), controls: .init(amount: 0)
      ))
    XCTAssertEqual(destination[0].y, 0.75)
    let surface = PolygonSurface(
      points: [[0, 0, 0], [0, 1, 0], [1, 1, 0], [1, 0, 0]], primitives: [[0, 1, 2], [0, 2, 3]])
    let graph = try PointNeighborhood(PolygonTopology(surface))
    var result: [Float] = [0, 0, 0, 0]
    let affected = try graph.smooth([0, 1, 0, 0], changed: IndexSet(integer: 1), into: &result)
    XCTAssertEqual(affected, IndexSet([0, 1, 2]))
    XCTAssertEqual(result, [0.25, 1 / 3, 0.25, 0])
  }
}
