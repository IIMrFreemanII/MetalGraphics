import simd

/// Centreline of three consecutive contact capsules, from base to fingertip.
/// All distances including the capsule radius are in metres.
public struct FingerChain: Equatable, Sendable {
  public let points: [SIMD3<Float>]
  public let radius: Float
}

/// A bind-space three-link chain. Both the contact capsules and the skin
/// palette follow the same forward kinematics. No per-frame vertex work.
struct FingerRig: Sendable {
  let guide: FingerAxis
  private let forward, hinge, lengths, firstPlane, secondPlane: V3
  private let first, second, third: simd_quatf

  init(_ guide: FingerAxis, arm: V3, side: Float, thumb: Bool) {
    self.guide = guide
    let normal = V3(arm.y * side, -arm.x * side, 0)
    let span = guide.tip - guide.base
    // Oppose across the palm from the radial edge. The thumb's flexion
    // plane is nearly perpendicular to those of the four fingers.
    let direction = thumb ? V3(0, 0, -1) + arm * 0.32 : span - normal * dot(normal, span)
    forward = normalize(direction)
    hinge = normalize(cross(forward, normal))
    let a = guide.proximal - guide.base
    let b = guide.distal - guide.proximal
    let c = guide.tip - guide.distal
    lengths = [length(a), length(b), length(c)]
    let u = normalize(a)
    let v = normalize(b)
    let w = normalize(c)
    firstPlane = normalize(u + v)
    secondPlane = normalize(v + w)
    first = simd_quatf(from: u, to: forward)
    second = simd_quatf(from: v, to: forward)
    third = simd_quatf(from: w, to: forward)
  }

  /// Preserve the subdivision stencil at the palm and distribute the
  /// remaining weight across the two adjacent bones at each knuckle.
  func weight(_ p: V3, palm: SkinWeight, offset: Int) -> SkinWeight {
    let width = min(guide.radius * 0.75, lengths.y * 0.45)
    let a = smoothStep(0.5 + dot(p - guide.proximal, firstPlane) / (2 * width))
    let b = min(a, smoothStep(0.5 + dot(p - guide.distal, secondPlane) / (2 * width)))
    var result = palm
    result.joints = [palm.joints.x, UInt32(offset), UInt32(offset + 1), UInt32(offset + 2)]
    result.factors = [
      1 - palm.factors.y, palm.factors.y * (1 - a), palm.factors.y * (a - b), palm.factors.y * b,
    ]
    return result
  }

  private struct Pose {
    let base, proximal, distal, tip: V3
    let a, b, c: simd_quatf
  }

  private func solve(_ hand: SkinMatrix, _ curl: V3) -> Pose {
    let limit = V3(1.65, 1.95, 1.35)
    let bend = curl.isFiniteVector ? simd_clamp(curl, .zero, limit) : .zero
    let a = simd_quatf(angle: bend.x, axis: hinge)
    let b = simd_quatf(angle: bend.x + bend.y, axis: hinge)
    let c = simd_quatf(angle: bend.sum(), axis: hinge)
    let start = hand.rotate(guide.base) + V3(hand.t.x, hand.t.y, hand.t.z)
    let p = start + hand.rotate(a.act(forward * lengths.x))
    let d = p + hand.rotate(b.act(forward * lengths.y))
    let end = d + hand.rotate(c.act(forward * lengths.z))
    return Pose(base: start, proximal: p, distal: d, tip: end, a: a, b: b, c: c)
  }

  func chain(_ hand: SkinMatrix, _ curl: V3, world: (V3) -> V3) -> FingerChain {
    let p = solve(hand, curl)
    return FingerChain(
      points: [world(p.base), world(p.proximal), world(p.distal), world(p.tip)],
      radius: guide.radius)
  }

  func append(_ hand: SkinMatrix, rotation: simd_quatf, curl: V3, to palette: inout [SkinMatrix]) {
    let p = solve(hand, curl)
    palette.append(skinPose(guide.base, p.base, rotation * p.a * first))
    palette.append(skinPose(guide.proximal, p.proximal, rotation * p.b * second))
    palette.append(skinPose(guide.distal, p.distal, rotation * p.c * third))
  }
}
