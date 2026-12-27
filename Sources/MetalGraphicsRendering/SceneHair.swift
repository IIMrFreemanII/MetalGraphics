import Foundation
import MetalGraphicsHair
import simd

/// Hair to be shown: the strands, how they look, and where their space is in the scene.
public struct SceneHair: Equatable, Sendable {
  /// The object it stands for.
  public var id: UUID
  /// 0 for the hair of that object, and from 1 on for what holds it together: `Groomed.bands`.
  public var part = 0
  public var strands: HairStrands
  public var look: HairLook
  /// Turns, moves and may scale evenly.
  public var place: simd_float4x4
  public init(id: UUID = UUID(), part: Int = 0, strands: HairStrands, look: HairLook = HairLook(), place: simd_float4x4 = matrix_identity_float4x4) {
    self.id = id
    self.part = part
    self.strands = strands
    self.look = look
    self.place = place
  }
  /// Whether it is the same hair at another moment.
  public func isSame(as other: SceneHair) -> Bool { id == other.id && part == other.part }
}
