@testable import MetalGraphicsLib
import simd
import XCTest

/// `NodeWireRouter`, AIStudio's `WireRouter` in the library: each style forward and backward,
/// lanes, detours, and the route's walk and distance.
final class NodeWireRouterTests: XCTestCase {
  let a = SIMD2<Float>(250, 40)
  let source = NodeWireFrame(origin: SIMD2(0, 0), size: SIMD2(250, 84))

  func testCurvedForwardIsOneCubicReachingHalfTheGap() {
    let r = NodeWireRouter.route(from: a, to: SIMD2(400, 240), style: .curved)
    XCTAssertEqual(r.kind, .bezier)
    XCTAssertEqual(r.points, [a, SIMD2(325, 40), SIMD2(325, 240), SIMD2(400, 240)], "dx = max(gap / 2, …)")
    let close = NodeWireRouter.route(from: a, to: SIMD2(260, 140), style: .curved)
    XCTAssertEqual(close[1].x, 300, "close cards: min(50, max(dy / 2, 8))")
  }

  func testCurvedBackwardLoopsThroughTheGapOrUnderBoth() {
    let target = NodeWireFrame(origin: SIMD2(0, 200), size: SIMD2(250, 84))
    let r = NodeWireRouter.route(from: a, to: SIMD2(0, 240), style: .curved, sourceFrame: source, targetFrame: target)
    XCTAssertEqual(r.count, 10)
    XCTAssertEqual(r[3].y, 142, "in the gap: (84 + 200) / 2")
    XCTAssertEqual(r.end, SIMD2(0, 240))
    let beside = NodeWireFrame(origin: SIMD2(0, 50), size: SIMD2(250, 84))
    let under = NodeWireRouter.route(from: a, to: SIMD2(0, 90), style: .curved, sourceFrame: source, targetFrame: beside)
    XCTAssertEqual(under[3].y, 134 + 24, "no gap: below both, by the clearance")
    XCTAssertEqual(NodeWireRouter.route(from: a, to: SIMD2(0, 90), style: .curved).count, 4, "no frames: a plain cubic")
  }

  func testRightAngleRunsMoveByLaneAndStayInsideTheGap() {
    XCTAssertEqual(NodeWireRouter.route(from: a, to: SIMD2(400, 40), style: .rightAngle).points, [a, SIMD2(400, 40)])
    let r = NodeWireRouter.route(from: a, to: SIMD2(400, 240), style: .rightAngle, lane: 2)
    XCTAssertEqual(r.points, [a, SIMD2(337, 40), SIMD2(337, 240), SIMD2(400, 240)], "the middle, 2 lanes of 6 right")
    XCTAssertEqual(r.cornerRadius, 8)
    let pinned = NodeWireRouter.route(from: a, to: SIMD2(300, 240), style: .rightAngle, lane: 9)
    XCTAssertEqual(pinned[1].x, 276, "kept between the stubs and corners: 250 + 16 + 8 to 300 - 16 - 8")
    let back = NodeWireRouter.route(
      from: a, to: SIMD2(0, 240), style: .rightAngle, sourceFrame: source,
      targetFrame: NodeWireFrame(origin: SIMD2(0, 200), size: SIMD2(250, 84)), lane: 1
    )
    XCTAssertEqual(back.points, [a, SIMD2(272, 40), SIMD2(272, 148), SIMD2(-16, 148), SIMD2(-16, 240), SIMD2(0, 240)])
  }

  func testStraightHasStubsThatShrinkForCloseCards() {
    XCTAssertEqual(
      NodeWireRouter.route(from: a, to: SIMD2(400, 240), style: .straight).points,
      [a, SIMD2(266, 40), SIMD2(384, 240), SIMD2(400, 240)]
    )
    XCTAssertEqual(NodeWireRouter.route(from: a, to: SIMD2(280, 240), style: .straight)[1].x, 260, "a third of the gap")
  }

  func testTheWalkRoundsCornersAndTheDistanceFollowsIt() {
    let r = NodeWireRouter.route(from: a, to: SIMD2(400, 240), style: .rightAngle)
    var points: [SIMD2<Float>] = []
    r.walk { points.append($0) }
    XCTAssertEqual(points.count, 1 + 2 * 5 + 1, "the start, each corner's tangent point and four along it, the end")
    XCTAssertEqual(r.distance(to: SIMD2(325, 140)), 0, accuracy: 0.01, "on the vertical run")
    XCTAssertEqual(r.distance(to: SIMD2(335, 140)), 10, accuracy: 0.01)
    let box = r.bounds
    XCTAssertEqual(box.min, a)
    XCTAssertEqual(box.max, SIMD2(400, 240))
    XCTAssertEqual(r, NodeWireRouter.route(from: a, to: SIMD2(400, 240), style: .rightAngle))
    XCTAssertNotEqual(r, NodeWireRouter.route(from: a, to: SIMD2(400, 240), style: .straight))
  }
}
