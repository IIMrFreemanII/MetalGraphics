import XCTest
import simd

@testable import MetalGraphicsGeometry

/// What bends, taken apart into limbs that keep their form.
final class LimbWaysTests: XCTestCase {
  private typealias V = SIMD3<Float>

  private func corners(_ at: V, _ half: V) -> [V] { (0..<8).map { at + half * V($0 & 1 == 0 ? -1 : 1, $0 & 2 == 0 ? -1 : 1, $0 & 4 == 0 ? -1 : 1) } }
  private func matrix(_ turn: simd_quatf, _ to: V, _ size: V = .one) -> simd_float4x4 {
    let m = simd_float3x3(turn) * simd_float3x3(diagonal: size)
    // What stands in the last row is something else's.
    return simd_float4x4(SIMD4(m.columns.0, 3), SIMD4(m.columns.1, -2), SIMD4(m.columns.2, 7), SIMD4(to, 0.4))
  }
  private func point(_ m: simd_float4x4, _ p: V) -> V {
    let q = simd_float4x4(SIMD4(m.columns.0.x, m.columns.0.y, m.columns.0.z, 0), SIMD4(m.columns.1.x, m.columns.1.y, m.columns.1.z, 0), SIMD4(m.columns.2.x, m.columns.2.y, m.columns.2.z, 0),
                              SIMD4(m.columns.3.x, m.columns.3.y, m.columns.3.z, 1)) * SIMD4(p, 1)
    return [q.x, q.y, q.z]
  }

  /// An upper arm, a forearm, a joint with nothing, a flat one and one with two points.
  private func arm() -> (points: [V], goes: [SIMD4<UInt32>], shares: [SIMD4<Float>]) {
    let upper = corners([0.25, 0, 0], [0.25, 0.05, 0.06]), fore = corners([0.75, 0, 0], [0.25, 0.04, 0.04]), flat = [V(0, 1, 0), [1, 1, 0], [1, 1, 1], [0, 1, 1]], few = [V(2, 0, 0), [2, 1, 0]]
    var goes = [SIMD4<UInt32>](), shares = [SIMD4<Float>]()
    // At the elbow both joints have a share: the larger one says where a point belongs.
    for p in upper { goes.append([3, 0, 0, 0]); shares.append(p.x > 0.4 ? [0.4, 0.6, 0, 0] : [0, 1, 0, 0]) }
    for p in fore { goes.append([3, 0, 0, 0]); shares.append(p.x < 0.6 ? [0.6, 0.4, 0, 0] : [1, 0, 0, 0]) }
    for _ in flat { goes.append([1, 0, 0, 0]); shares.append([1, 0, 0, 0]) }
    for _ in few { goes.append([4, 0, 0, 0]); shares.append([1, 0, 0, 0]) }
    return (upper + fore + flat + few, goes, shares)
  }

  func testWhatGoesWithAJointIsALimb() {
    let (points, goes, shares) = arm(), ways = LimbWays(points, goes: goes, shares: shares)
    XCTAssertEqual(ways.limbs.map(\.joint), [0, 3], "A joint without points, with too few or with flat ones is none.")
    XCTAssertEqual(ways.count, 2)
    XCTAssertEqual(ways.limbs[0].middle, [0.25, 0, 0])
    XCTAssertEqual(ways.limbs[1].middle, [0.75, 0, 0])
    XCTAssertEqual(ways.limbs[1].points, corners(.zero, [0.25, 0.04, 0.04]).map { ($0 + [0.75, 0, 0]) - [0.75, 0, 0] })
    XCTAssertEqual(LimbWays([], goes: [], shares: []).count, 0)
    // A cache of points has a joint for each: nothing keeps its form there.
    XCTAssertEqual(LimbWays(points, goes: points.indices.map { SIMD4(UInt32($0), 0, 0, 0) }, shares: points.map { _ in [1, 0, 0, 0] }).count, 0)
  }

  func testLimbsAreWhereTheirPointsAre() {
    let (points, goes, shares) = arm(), ways = LimbWays(points, goes: goes, shares: shares, walkers: 2)
    let bent = simd_quatf(angle: 1.2, axis: normalize([0.2, 1, 0.3])), other = simd_quatf(angle: -2.5, axis: normalize([1, 0.1, -0.6]))
    var joints = [simd_float4x4]()
    for walker in 0..<2 {
      let there = V(Float(walker) * 3, 0.5, -1)
      for j in 0..<5 { joints.append(j == 0 ? matrix(bent, there, .init(repeating: 1.1)) : j == 3 ? matrix(other * bent, there + [0.4, 0.2, 0], [1.25, 0.75, 1]) : matrix(bent, there)) }
    }
    let place = V(5, -2, 1), turn = simd_quatf(angle: 0.7, axis: normalize([1, 2, -1]))
    for scale in [V.one, [2, 2, 2], [-1, 1, 1], [1.5, 0.5, 1]] {
      let (forms, of) = joints.withUnsafeBufferPointer { ways.forms($0, of: 2, scale) }, at = joints.withUnsafeBufferPointer { ways.places($0, of: 2, from: place, turn, scale) }
      XCTAssertEqual(of, [0, 1, 0, 1], "Two that are alike have the same form, wherever they are.")
      XCTAssertEqual(forms.count, 2)
      for walker in 0..<2 {
        for (k, limb) in ways.limbs.enumerated() {
          let n = walker * 2 + k, q = simd_quatf(vector: at.turns[n])
          XCTAssertEqual(at.middles[n].w, 1)
          XCTAssertEqual(length(at.turns[n]), 1, accuracy: 1e-5)
          for (p, own) in zip(limb.points, forms[of[n]]) {
            let drawn = place + turn.act(scale * point(joints[walker * 5 + limb.joint], limb.middle + p)), met = SIMD3(at.middles[n].x, at.middles[n].y, at.middles[n].z) + q.act(own)
            XCTAssertLessThan(distance(drawn, met), 0.004, "Its form is rounded a little.")
          }
        }
      }
    }
  }

  func testALimbThatIsNotThereSaysSo() {
    let (points, goes, shares) = arm(), ways = LimbWays(points, goes: goes, shares: shares, walkers: 2)
    var joints = [simd_float4x4](repeating: matrix(simd_quatf(angle: 0.3, axis: [0, 1, 0]), [1, 0, 0]), count: 10)
    joints[3] = matrix(simd_quatf(angle: 0, axis: [0, 1, 0]), .zero, .zero)
    func there(_ joints: [simd_float4x4], of now: Int) -> [Float] { joints.withUnsafeBufferPointer { ways.places($0, of: now, from: .zero, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), .one) }.middles.map(\.w) }
    XCTAssertEqual(there(joints, of: 2), [1, 0, 1, 1], "One that is made as small as nothing.")
    XCTAssertEqual(there(Array(joints[..<5]), of: 1), [1, 0, 0, 0], "One that walks no longer.")
    XCTAssertEqual(there(Array(joints[4..<6]), of: 2), [1, 0, 1, 0], "Fewer joints.")
    XCTAssertEqual(there([], of: 0), [0, 0, 0, 0])
  }
}
