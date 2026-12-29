// Without Metal there is no texture that somebody else could hand over.
#if canImport(Metal)
import Metal

/// A picture of the scene that somebody else has drawn, such as another machine. `SceneGPU.render` shows it in place of its own, under the outline of what is selected.
public struct ScenePicture: Equatable, @unchecked Sendable {
  /// Two-dimensional and readable by shaders, on the renderer's device, its colours as a display takes them. Of any size: it is stretched to that of the frame.
  public let texture: any MTLTexture
  /// Kept until the GPU is done with the texture, such as the memory it lies in.
  let owner: AnyObject?

  public init(_ texture: any MTLTexture, keeping owner: AnyObject? = nil) { (self.texture, self.owner) = (texture, owner) }
  public static func == (a: Self, b: Self) -> Bool { a.texture === b.texture }
}
#endif
