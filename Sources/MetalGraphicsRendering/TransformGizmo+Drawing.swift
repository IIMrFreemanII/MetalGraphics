import MetalGraphicsLib
import simd

extension TransformGizmo {
  /// Draws the projected handles over a viewport. The origin is the viewport's top-left corner
  /// in window-centered Graphics2D points, with y increasing downward. Scale maps viewport-local
  /// points to drawing points. Pass the origin, scale and opacity supplied by RenderViewport.drawOverlay.
  public func draw(
    in renderer: Graphics2D, origin: SIMD2<Float>, scale: Float = 1, opacity: Float = 1,
    activeAxis: GizmoAxis? = nil
  ) {
    func drawPath(_ path: GizmoPath) {
      let color: SIMD4<Float>
      if activeAxis == path.axis {
        color = SIMD4(1, 0.88, 0.22, opacity)
      } else {
        switch path.axis {
        case .x: color = SIMD4(1, 0.32, 0.29, opacity)
        case .y: color = SIMD4(0.39, 0.94, 0.40, opacity)
        case .z: color = SIMD4(0.32, 0.63, 1, opacity)
        }
      }

      let width: Float = activeAxis == path.axis ? 3.5 : 2.5
      func stroke(_ color: SIMD4<Float>, width: Float, capSize: Float) {
        guard let first = path.points.first else { return }
        var end = origin + first * scale
        for vertex in path.points.dropFirst() {
          let next = origin + vertex * scale
          renderer.draw(stroke: end, to: next, width: width * scale, color: color)
          end = next
        }
        switch tool {
        case .move:
          let direction = end - (origin + first * scale)
          let length = simd_length(direction)
          guard length > 0 else { return }
          let unit = direction / length
          let base = end - unit * min(8 * scale, length * 0.5)
          let wing = SIMD2(-unit.y, unit.x) * min(4 * scale, length * 0.25)
          renderer.draw(stroke: base + wing, to: end, width: width * scale, color: color)
          renderer.draw(stroke: base - wing, to: end, width: width * scale, color: color)
        case .scale:
          let size = SIMD2<Float>(repeating: capSize * scale)
          renderer.draw(roundedRect: end - size * 0.5, size: size, radii: .zero, color: color)
        case .rotate: break
        }
      }
      stroke(SIMD4(0.045, 0.05, 0.065, opacity), width: width + 2, capSize: 9)
      stroke(color, width: width, capSize: 7)
    }

    for path in paths where path.axis != activeAxis { drawPath(path) }
    for path in paths where path.axis == activeAxis { drawPath(path) }
  }
}
