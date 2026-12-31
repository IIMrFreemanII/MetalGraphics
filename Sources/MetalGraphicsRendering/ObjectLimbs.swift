import MetalGraphicsGeometry
import simd

/// An object that bends by its joints, as a figure and a crowd do, as solid things meet it: every limb is a body of its own that goes where its joint takes it.
public struct ObjectLimbs: Sendable {
  /// The forms that its limbs have, in metres, seen from the middle of a limb and before that is turned, and which of them each limb has.
  public let forms: [[SIMD3<Float>]], form: [Int]
  private let ways: LimbWays

  /// The limbs as they are now. Nil for what does not bend, and where no joint has points enough to be one: a cache of points moves each point by itself.
  public init?(_ object: SceneObject) {
    guard let mesh = object.mesh, let motion = object.deformation, motion.weights.count == mesh.positions.count else { return nil }
    let skin = motion.skin
    let ways = LimbWays(mesh.positions, goes: skin.joints, shares: skin.shares, walkers: motion.walkers)
    guard ways.count > 0 else { return nil }
    (forms, form) = motion.matrices.withUnsafeBytes { ways.forms($0.bindMemory(to: simd_float4x4.self), of: motion.walkers, object.transform.scale) }
    self.ways = ways
  }

  /// Where the middle of each limb is as the object is now, and how the limb is turned, both in the world. The last number of a middle is 1, or 0 when that limb is not there now.
  public func places(_ object: SceneObject) -> (middles: [SIMD4<Float>], turns: [SIMD4<Float>]) {
    let t = object.transform, motion = object.deformation
    return (motion?.matrices ?? []).withUnsafeBytes { ways.places($0.bindMemory(to: simd_float4x4.self), of: motion?.walkers ?? 0, from: t.position, t.turn, t.scale) }
  }
}
