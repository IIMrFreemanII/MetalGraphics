import MetalGraphicsRendering
import simd

/// Drawing and pointer hits share one projection in viewport-local points.
struct GizmoOverlay {
  private struct Projection: Equatable {
    let tool: TransformTool
    let transform: SceneTransform
    let camera: OrbitCamera
    let size: SIMD2<Float>
  }

  private var projection: Projection?
  private var gizmo: TransformGizmo?

  mutating func geometry(
    tool: TransformTool, transform: SceneTransform, camera: OrbitCamera, size: SIMD2<Float>
  ) -> TransformGizmo? {
    let next = Projection(tool: tool, transform: transform, camera: camera, size: size)
    if projection != next {
      gizmo = TransformGizmo(tool: tool, transform: transform, camera: camera, viewportSize: size)
      projection = next
    }
    return gizmo
  }
}
