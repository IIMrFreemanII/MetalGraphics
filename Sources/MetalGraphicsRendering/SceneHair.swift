import Foundation
import MetalGraphicsHair
import simd

/// Hair to be shown: the strands, how they look, and where their space is in the scene.
public struct SceneHair: Equatable, Sendable {
  /// The object it stands for.
  public var id: UUID
  public var strands: HairStrands
  public var look: HairLook
  /// Turns, moves and may scale evenly.
  public var place: simd_float4x4
  public init(id: UUID = UUID(), strands: HairStrands, look: HairLook = HairLook(), place: simd_float4x4 = matrix_identity_float4x4) {
    self.id = id
    self.strands = strands
    self.look = look
    self.place = place
  }
}
