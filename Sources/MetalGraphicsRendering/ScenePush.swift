import Foundation
import MetalGraphicsEffects
import MetalGraphicsMachines
import MetalGraphicsPhysics
import simd

/// What the explosions of a scene do to its loose things: each burst with a Push throws them once, at its time.
public struct ScenePush: Equatable, Sendable {
  /// In the scene, with its time in seconds.
  public let burst: MachineBurst
  /// The tick of the timeline at which it goes off.
  public var tick: Int { Int((burst.time * 120).rounded()) }

  /// Those of all effects, in the order in which they go off. An effect that is larger throws farther, and no faster.
  public static func all(in objects: [SceneObject]) -> [ScenePush] {
    var all = [ScenePush]()
    // By place, for this runs at every picture and copying a whole object takes longer than all the rest.
    for i in objects.indices where objects[i].effect != nil {
      guard let pushes = objects[i].effect?.pushes, !pushes.isEmpty else { continue }
      let t = objects[i].transform, scale = simd_abs(t.scale), turn = rotation(t.rotation)
      for p in pushes {
        let place = t.position + turn.act(p.offset * scale), reach = p.reach * cbrt(scale.x * scale.y * scale.z)
        all.append(.init(burst: .init(time: Double(p.time), place: place.double, speed: Double(p.speed), reach: Double(reach))))
      }
    }
    return all.count < 2 ? all : all.enumerated().sorted { ($0.element.tick, $0.offset) < ($1.element.tick, $1.offset) }.map(\.element)
  }

  /// What a body gets that fits into a box, for a `SolidWorld`. Nil out of its reach.
  public func knock(mass: Float, at center: SIMD3<Float>, turn: simd_quatf, half: SIMD3<Float>, isRound: Bool) -> RigidImpulse? {
    guard let hit = burst.knock(mass: Double(mass), at: center.double, turn: turn.double, half: half.double, isRound: isRound) else { return nil }
    // More than a world takes is a whole house.
    let most = min(1, 9e5 / max(simd_length(hit.impulse), 1e-9))
    return RigidImpulse(tick: tick, impulse: SIMD3<Float>(most * hit.impulse), lever: SIMD3<Float>(hit.at - center.double))
  }
}
