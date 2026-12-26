import Metal
import MetalGraphicsGeometry
import XCTest
@testable import MetalGraphicsRendering

/// OPERATION_BENCH=1, in a release build: what the plan of the operations promised (docs/Operations.md, Measured).
final class OperationBenchTests: XCTestCase {
  private let clock = ContinuousClock()

  /// The median of `times` runs in milliseconds.
  private func median(_ times: Int, _ work: (Int) throws -> Void) rethrows -> Double {
    var all = [Double]()
    for i in 0..<times {
      let took = try clock.measure { try work(i) }.components
      all.append(Double(took.seconds) * 1000 + Double(took.attoseconds) * 1e-15)
    }
    return all.sorted()[times / 2]
  }

  func testBench() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["OPERATION_BENCH"] != nil)
    let sheet = try PolyMesh.made(.grid, ["width": .number(4), "depth": .number(4), "columns": .number(224), "rows": .number(224)])
    XCTAssertEqual(sheet.faceCount, 50_176)
    var once = GeometryGraph.list()
    try once.insert(.subdivide)
    let subdivide = try median(15) { _ in _ = try GeometryCook().cook(once) { sheet } }
    print("BENCH subdivide 50,176 quads:", subdivide, "ms")
    XCTAssertLessThan(subdivide, 15)

    let balls = try [Float(0), 0.35].map { x in
      var ball = try PolyMesh.made(.sphere, ["segments": .number(224), "rings": .number(112)])
      for i in ball.positions.indices { ball.positions[i] += [x, x / 2, x / 3] }
      return ball
    }
    XCTAssertEqual(balls[0].drawn().indices.count / 3, 49_728)
    var cut = GeometryGraph.list()
    try cut.set(cut.insert(.subtract), "with", .text("other"))
    let boolean = try median(9) { _ in _ = try GeometryCook().cook(cut, other: { _ in OtherMesh(key: "other") { balls[1] } }) { balls[0] } }
    print("BENCH subtract, 49,728 triangles each:", boolean, "ms")
    XCTAssertLessThan(boolean, 100)

    // From the new number to the finished picture, with everything before the step kept.
    let box = try PolyMesh.made(.cube, ["size": .vector([2, 2, 2]), "segments": .vector([92, 92, 92])])
    XCTAssertEqual(box.faceCount, 50_784)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    try XCTSkipUnless(device.supportsFamily(.metal4) && device.supportsRaytracingFromRender)
    let gpu = try SceneGPU(device: device)
    var options = SceneDrawOptions(grid: false)
    options.studio.mode = .classic
    for (kind, name, value) in [(OperationKind.twist, "angle", 40.0), (.noise, "height", 0.1), (.bevel, "width", 0.01)] {
      var object = SceneObject(shape: .mesh, name: "Box"), graph = GeometryGraph.list()
      object.mesh = try SceneMesh(box)
      try graph.insert(.normals)
      let step = try graph.insert(kind), cook = GeometryCook()
      var faces = 0
      let took = try median(20) { i in
        try graph.set(step, name, .number(value * (1 + Double(i) / 50)))
        try object.setOperations(graph)
        faces = try object.workOut(cook)?.mesh.faceCount ?? 0
        let frame = try gpu.render(scene: RenderScene(objects: [object]), camera: OrbitCamera(target: .zero, distance: 6, yaw: 0.4, pitch: 0.6), selected: nil,
                                   options: options, pixelSize: [1920, 1080])
        XCTAssertTrue(try XCTUnwrap(frame.readyEvent).wait(untilSignaledValue: frame.readyValue, timeoutMS: 20000))
      }
      print("BENCH a new number for \(kind.rawValue), on screen:", took, "ms,", faces, "faces")
      XCTAssertLessThan(took, 50)
    }

    // The same steps in a recipe.
    let recipe = Geometry(.grid, ["width": 4, "depth": 4, "columns": 224, "rows": 224]).operations {
      MeshStep(.smooth)
      MeshStep(.twist, ["angle": .slider("Turn", 40, in: 0...90)])
    }
    let slider = try median(15) { i in _ = try recipe.mesh(overrides: ["Turn": 40 + Double(i)]) }
    print("BENCH a recipe's slider, its mesh:", slider, "ms")
  }
}
