import MetalGraphicsPhysics
import XCTest
import simd

@testable import MetalGraphicsRendering

final class SecondaryMotionTests: XCTestCase {
  func testCableReactionAndRelease() throws {
    let track = try FlexTrack(FlexControls())
    let loaded = track.sample(340)
    XCTAssertGreaterThan(loaded.rotation, 0.6)
    XCTAssertGreaterThan(loaded.tension, 40)
    let settled = track.sample(720)
    XCTAssertLessThan(settled.displacement, loaded.displacement)
    XCTAssertLessThan(abs(settled.rotation), 0.002)
    XCTAssertLessThan(abs(settled.speed), 0.02)
    XCTAssertEqual(-2 * settled.reaction.y, 19.62, accuracy: 0.5)
    XCTAssertEqual(-2 * loaded.reaction.y, 39.62, accuracy: 1)
    var c = FlexControls()
    c.mass = 5
    let heavy = try FlexTrack(c)
    XCTAssertGreaterThan(heavy.sample(340).displacement, loaded.displacement)
    c.stiffness = 3
    let stiff = try FlexTrack(c)
    XCTAssertLessThan(stiff.sample(340).displacement, heavy.sample(340).displacement)
    XCTAssertEqual(track.sample(340).rotation, loaded.rotation)
    c.stiffness = 0
    XCTAssertThrowsError(try FlexTrack(c))
  }
  func testGrowthAndPreparedReplay() throws {
    var c = FlexControls()
    c.age = 1
    let a = try FlexTrack(c)
    let b = try FlexTrack(c)
    try b.prepareMetal()
    for tick in [0, 79, 217, 520, 720, 320, 79] {
      for k in 0..<16 {
        XCTAssertLessThan(distance(a.branch(k, tick), b.branch(k, tick)), 0.00001)
        if k < 12 {
          XCTAssertLessThan(distance(a.cable(k + 1, tick), b.cable(k + 1, tick)), 0.00001)
        }
      }
    }
    let gust = a.sample(217)
    XCTAssertGreaterThan(abs(gust.rootMoment), 0.1)
    XCTAssertLessThan(abs(a.sample(720).bend), abs(gust.bend) * 0.2)
    XCTAssertNotEqual(a.branches(at: 217)[0].twist, 0)
    c.wind = 0
    let still = try FlexTrack(c)
    XCTAssertEqual(a.branches(at: 217).map(\.rest), still.branches(at: 217).map(\.rest))
    XCTAssertNotEqual(a.branches(at: 217).map(\.tip), still.branches(at: 217).map(\.tip))
    c.seed += 1
    let other = try FlexTrack(c)
    XCTAssertNotEqual(other.branches(at: 0).map(\.rest), still.branches(at: 0).map(\.rest))
  }
  func testFaceNeutralAndControlBounds() throws {
    var c = SecondaryControls(.portrait)
    XCTAssertEqual(c.pose(72).blink, 1, accuracy: 0.00001)
    XCTAssertGreaterThan(c.pose(192).smile, 0.9)
    XCTAssertEqual(c.pose(470), c.pose(0))
    c.jaw = 0.7
    c.neutral()
    XCTAssertEqual(c.pose(192).jaw, 0)
    var g = GeneratorInstance(GeneratorDefinition(source: "Geometry.biped()", geometry: .biped()))
    g.secondary = c
    XCTAssertThrowsError(try g.validate())
    g.dynamics = BodyDynamics()
    try g.validate()
    g.secondary?.gazeX = 2
    XCTAssertThrowsError(try g.validate())
    g.secondary = SecondaryControls(.sleeve)
    XCTAssertThrowsError(try g.validate())
  }
}
