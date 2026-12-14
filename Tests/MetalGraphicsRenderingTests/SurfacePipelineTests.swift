import MetalGraphicsRendering
import XCTest
import simd

@GeometryKernel(.edge)
private func edgeField(_ e: inout KernelPoint, _ u: KernelControls) {
  e.position = e.restPosition + e.restNormal * (e.activation * u.amount)
}
@GeometryKernel(.corner)
private func cornerField(_ e: inout KernelPoint, _ u: KernelControls) {
  e.position = e.restPosition + e.restNormal * wave(e.activation * u.amount)
}
@GeometryKernel(.face)
private func faceField(_ e: inout KernelPoint, _ u: KernelControls) {
  e.position = e.restPosition + e.restNormal * (e.activation * u.amount)
}
final class SurfacePipelineTests: XCTestCase {
  func testConnectedArmCorrespondence() throws {
    let g = Geometry.arm()
    for level in [0, 1, 2] {
      let a = try g.buildModel(overrides: ["Bend": 0, "Subdivision": Double(level)])
      let b = try g.buildModel(overrides: [
        "Bend": 130, "Upper": 1.2, "Forearm": 0.8, "Load": 1, "Twist": 145, "Grip": 0.8,
        "Subdivision": Double(level),
      ])
      let shape = b.surface
      XCTAssertTrue(try shape.halfEdges().allSatisfy { $0.twin != nil })
      XCTAssertEqual(shape.points.count - b.edges().count + shape.primitives.count, 2)
      XCTAssertTrue(shape.primitives.allSatisfy { $0.count == 4 })
      XCTAssertTrue(try b.values(.area).allSatisfy { $0 > 1e-10 })
      for domain in SurfaceDomain.allCases {
        XCTAssertEqual(a.setOfIDs(domain), b.setOfIDs(domain))
      }
      XCTAssertEqual(a.data.cornerUV, b.data.cornerUV)
      XCTAssertEqual(a.data.groups, b.data.groups)
      XCTAssertEqual(try a.values(.elbowWeight), try b.values(.elbowWeight))
      XCTAssertNotEqual(a.surface.points, b.surface.points)
      if level <= 1 {
        XCTAssertEqual(try SurfaceIndex(a.surface).crossings(), 0)
        XCTAssertEqual(try SurfaceIndex(b.surface).crossings(), 0)
      }
    }
  }
  func testDomains() throws {
    var model = try Geometry.arm().buildModel(overrides: ["Subdivision": 0])
    func compare<D: SurfaceElement>(_ f: ElementProgram<D>, _ key: AttributeKey<D, Float>) throws {
      let a = try model.evaluate(f, mask: key, controls: .init(amount: 0.55), backend: .cpu)
      let b = try model.evaluate(f, mask: key, controls: .init(amount: 0.55), backend: .metal)
      XCTAssertEqual(b.backend, .metal)
      XCTAssertEqual(b.positions.count, model.elementCount(D.domain))
      XCTAssertLessThan(zip(a.positions, b.positions).map { distance($0, $1) }.max()!, 0.00001)
    }
    try compare(edgeFieldKernel(), .strain)
    try compare(faceFieldKernel(), .area)
    try compare(cornerFieldKernel(), .seam)
    try model.map(
      .area, to: AttributeKey<PrimitiveDomain, Float>("face.x"), controls: .init(amount: 2),
      backend: .metal
    ) { $0 * $1.amount }
    XCTAssertEqual(
      try model.values(AttributeKey<PrimitiveDomain, Float>("face.x")),
      try model.values(.area).map { 2 * $0 })
    XCTAssertThrowsError(try model.set(.crease, [1]))
    XCTAssertThrowsError(try model.values(AttributeKey<CornerDomain, Float>("face.area")))
  }
  func testLoopAndLandmarks() throws {
    let guide = ProfileGuide([
      GuideSection([0, 0, 0], [0.2, 0.2]), GuideSection([0, 1, 0], [0.2, 0.2]),
    ])
    var cylinder = try SurfaceModel.sweep(guide.resample(4), sides: 8, steps: 1, capped: false)
    try cylinder.set(.crease, cylinder.edges().map { _ in Float(1) })
    try cylinder.set(.region, cylinder.surface.primitives.map { _ in Float(3) })
    try cylinder.set(.activation, cylinder.surface.points.map { $0.y })
    let ids = try cylinder.cutLoop(ModelEdge(8, 16), at: 0.4)
    XCTAssertEqual(ids.count, 8)
    try cylinder.slideLoop(ids, fraction: 0.25)
    XCTAssertEqual(cylinder.surface.primitives.count, 32)
    XCTAssertTrue(try cylinder.values(.region).allSatisfy { $0 == 3 })
    try cylinder.subdivide(1)
    _ = try cylinder.geometry()
    let ramp = try FalloffRamp([[0, 1], [1, 0]])
    XCTAssertEqual(ramp(0.5), 0.5, accuracy: 1e-6)
    var patch = try SurfaceModel(
      .init(points: [[0, 0, 0], [0.2, 0.35, 0], [0.2, 0.4, 0.01]], primitives: [[0, 1, 2]]))
    let failed = try patch.transfer(from: cylinder, landmarks: [0: 0], within: 0.08, project: true)
    XCTAssertTrue(failed.isEmpty)
    XCTAssertEqual(patch.surface.points[0], cylinder.surface.points[0])
    XCTAssertEqual(try patch.values(.activation).count, 3)
    var shape = try Geometry.arm().buildModel(overrides: ["Subdivision": 0])
    try shape.set(
      AttributeKey<PointDomain, SIMD3<Float>>("delta"),
      shape.surface.points.map { _ in [0, 0.1, 0] })
    try shape.corrective(.init("delta"), weight: 0.5)
    try shape.smoothWeights(.elbowWeight)
    _ = try shape.geometry()
  }
  func testVolumeAndAtlas() throws {
    for d in [16, 32, 47] {
      let model = try Geometry.organic().buildModel(overrides: ["Resolution": Double(d)])
      XCTAssertTrue(try model.surface.halfEdges().allSatisfy { $0.twin != nil })
      XCTAssertTrue(try model.values(.uv).allSatisfy { $0.min() >= 0 && $0.max() <= 1 })
      _ = try model.geometry().mesh()
    }
    let ball = try SignedVolume.sphere(.zero, radius: 0.73).remesh(
      minimum: -.one, maximum: .one, resolution: 10)
    let field = try SignedVolume(closed: ball.surface)
    XCTAssertLessThan(field.sample(.zero), -0.6)
    XCTAssertGreaterThan(field.sample([0.94, 0, 0]), 0.1)
    let a = try Geometry.arm().buildModel(overrides: ["Detail": 0])
    let b = try Geometry.arm().buildModel()
    let texture = try a.bakeNormals(detail: b, size: 256)
    XCTAssertGreaterThan(Set(texture.pixels).count, 10)
    XCTAssertThrowsError(try Geometry.arm().buildModel(overrides: ["Subdivision": 3]))
  }
}
