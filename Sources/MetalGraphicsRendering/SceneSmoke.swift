import Foundation
import MetalGraphicsEffects
import simd

/// The smoke and the flames of an effect as they stand now: what a scene shows of it. An effect that plays gives a scene a new one for every picture.
public struct SceneSmoke: Equatable, Sendable {
  /// The object it stands for, which is hidden with it.
  public var id: UUID
  public var volume: AirVolume
  public var look: SmokeLook
  /// How the flames look, where the volume has any. They light the scene.
  public var fire: FireLook
  /// The things that burn in it, in the order that `volume.skins` has them. The object with the `id` of one shows how it chars and glows, where `skin` lies on it as it is
  /// with its scale, but without its place and turn.
  public var burning: [AirBurning]

  public init(id: UUID, volume: AirVolume, look: SmokeLook = SmokeLook(), fire: FireLook = FireLook(), burning: [AirBurning] = []) {
    self.id = id
    self.volume = volume
    self.look = look
    self.fire = fire
    self.burning = burning
  }
}
