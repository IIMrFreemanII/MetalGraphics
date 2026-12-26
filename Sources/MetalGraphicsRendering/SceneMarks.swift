import MetalGraphicsGeometry
import simd

/// The edges of a mesh that is worked on, what is picked of it and what the pointer is at, drawn over the finished frame in every
/// shading. The mesh itself hides what lies behind it; other objects do not.
public struct SceneMarks: Equatable, Sendable {
  public struct Element: Equatable, Sendable {
    public var domain: PolyDomain
    public var index: Int
    public init(_ domain: PolyDomain, _ index: Int) { (self.domain, self.index) = (domain, index) }
  }
  /// Display sRGB with an opacity, and widths in pixels of the frame.
  public struct Style: Equatable, Sendable {
    public var edge: SIMD4<Float> = [1, 1, 1, 0.55]
    public var point: SIMD4<Float> = [1, 1, 1, 1]
    public var picked: SIMD4<Float> = [0.04, 0.52, 1, 1]
    public var hover: SIMD4<Float> = [0.04, 0.52, 1, 0.55]
    public var preview: SIMD4<Float> = [1, 0.8, 0.1, 1]
    /// How strongly a picked face takes the colour of the pick.
    public var tint: Float = 0.38
    /// The line round a point, and round a picked one.
    public var pointRim: SIMD4<Float> = [0.1, 0.1, 0.12, 0.8]
    public var pickedRim: SIMD4<Float> = [1, 1, 1, 1]
    public var edgeWidth: Float = 2
    public var pickedWidth: Float = 5
    public var pointSize: Float = 9
    /// How strongly the edges behind the mesh show when it is seen through.
    public var hidden: Float = 0.3
    public init() {}
  }
  public var mesh: EditedMesh
  public var transform: simd_float4x4
  public var pick: PolyPick?
  public var hovered: Element?
  public var showsPoints = false
  /// Lines that are not there yet, two ends each, in the mesh's own space.
  public var preview: [SIMD3<Float>] = []
  public var seesThrough = false
  public var style = Style()
  public init(_ mesh: EditedMesh, transform: simd_float4x4) {
    (self.mesh, self.transform) = (mesh, transform)
  }
}

/// `SceneMarks.metal`'s uniforms, one set for each draw.
