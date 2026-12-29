import Foundation
import simd

public enum SceneShading: String, CaseIterable, Codable, Sendable { case lit, unlit, normals, wireframe, clay, solid, xray, meshlets, zebra, meanCurvature, gaussian, continuity

  var inspection: Bool { self == .solid || self == .wireframe || self == .xray || self == .meshlets || self == .zebra || self == .meanCurvature || self == .gaussian || self == .continuity }
}

/// The outline drawn around the selected objects and the one under the pointer, over the
/// finished frame of every backend that traces the scene (not the inspection shadings, which
/// mark them in their own colours). Colours are display sRGB with an opacity; widths are pixels
/// of the frame. Where another object hides an outlined one, its line is `hiddenOpacity` as opaque.
public struct SceneSelectionStyle: Equatable, Sendable {
  /// The primary selection: the object the gizmo and the Inspector edit, and its parts.
  public var primary: SIMD4<Float>
  /// The rest of the selection.
  public var others: SIMD4<Float>
  public var hover: SIMD4<Float>
  public var width: Float
  public var hoverWidth: Float
  public var hiddenOpacity: Float

  public init(primary: SIMD4<Float> = [0.04, 0.52, 1, 1], others: SIMD4<Float>? = nil, hover: SIMD4<Float>? = nil,
              width: Float = 4, hoverWidth: Float = 2, hiddenOpacity: Float = 0.35) {
    self.primary = primary
    self.others = others ?? SIMD4(primary.x * 0.62, primary.y * 0.62, primary.z * 0.62, primary.w)
    self.hover = hover ?? SIMD4(primary.x, primary.y, primary.z, primary.w * 0.55)
    self.width = width
    self.hoverWidth = hoverWidth
    self.hiddenOpacity = hiddenOpacity
  }
}

public struct SceneDrawOptions: Equatable, Sendable {
  public var shading: SceneShading
  public var studio = StudioSettings()
  public var grid: Bool
  /// nil draws no outline.
  public var selection: SceneSelectionStyle? = SceneSelectionStyle()
  /// The mesh that is worked on by hand: its edges and what is picked of it.
  public var marks: SceneMarks?
  #if canImport(Metal)
  /// Shown in place of what the renderer would draw, under the outline. Not for the inspection shadings, and no marks are drawn over it, as it has no depth.
  public var picture: ScenePicture?
  #endif
  /// Objects that are not drawn and cast no shadow or reflection. They stay in the scene, so hiding and
  /// showing them prepares no geometry again.
  public var hidden: Set<UUID> = []
  /// Whether a path-traced sample is added to the ones before it although the objects or the camera have moved: how
  /// a picture is taken while its shutter is open. Objects that bend, and other objects, begin it again.
  public var blends = false
  public init(shading: SceneShading = .lit, grid: Bool = true) {
    self.shading = shading
    self.grid = grid
  }
}
