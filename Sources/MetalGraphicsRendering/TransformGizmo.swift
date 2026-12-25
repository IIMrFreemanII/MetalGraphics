import Foundation
import simd

public enum TransformTool: String, CaseIterable, Sendable {
  case move, rotate, scale
}

public enum GizmoAxis: Int, CaseIterable, Sendable {
  case x, y, z

  fileprivate var unit: SIMD3<Float> {
    var vector = SIMD3<Float>.zero
    vector[rawValue] = 1
    return vector
  }
}

/// Viewport-local points measured from the top left. Rotation rings repeat the first point.
public struct GizmoPath: Sendable {
  public let axis: GizmoAxis
  public let points: [SIMD2<Float>]
}

/// A snapshot of the handles at pointer-down. Use the same snapshot throughout a drag.
public struct TransformGizmo: Sendable {
  public let paths: [GizmoPath]
  public let tool: TransformTool
  private let original: SceneTransform
  private let orientation: simd_quatf
  private let center: SIMD2<Float>
  private let worldRadius: Float
  private let viewToCamera: SIMD3<Float>
  private let projectedAxes: [SIMD2<Float>]
  private static let radius: Float = 72
  private static let ringSegments = 64

  public init?(tool: TransformTool, transform: SceneTransform, camera: OrbitCamera, viewportSize: SIMD2<Float>) {
    guard viewportSize.x.isFinite, viewportSize.y.isFinite, viewportSize.min() > 0,
          transform.position.isFiniteVector, transform.rotation.isFiniteVector, transform.scale.isFiniteVector else { return nil }
    let projection = camera.viewProjection(aspect: viewportSize.x / viewportSize.y)
    let clip = projection * SIMD4(transform.position, 1)
    guard clip.w > 0, clip.z > 0, clip.z < clip.w else { return nil }
    let ndc = SIMD2(clip.x, clip.y) / clip.w
    let screen = viewportSize * SIMD2<Float>(0.5, -0.5)
    let center = viewportSize / 2 + ndc * screen
    // Allow a handle to extend into the viewport while its pivot is just outside it.
    let margin = Self.radius + 7
    guard center.x >= -margin, center.x <= viewportSize.x + margin,
          center.y >= -margin, center.y <= viewportSize.y + margin else { return nil }
    let vertical = SIMD3(projection.columns.0.y, projection.columns.1.y, projection.columns.2.y)
    let worldRadius = Self.radius * (clip.w / simd_length(vertical)) / (viewportSize.y / 2)
    guard worldRadius.isFinite, worldRadius > 0 else { return nil }

    let orientation = simd_quatf(SceneTransform(rotation: transform.rotation).matrix)
    // The differential of the perspective projection at the pivot keeps the screen-space
    // handles centered and accounts for the viewing direction when the pivot is off-center.
    let axes = GizmoAxis.allCases.map { axis in
      let direction = tool == .move ? axis.unit : orientation.act(axis.unit)
      let delta = projection * SIMD4(direction, 0)
      return (SIMD2(delta.x, delta.y) - ndc * delta.w) * (worldRadius / clip.w) * screen
    }
    guard axes.allSatisfy({ simd_length_squared($0).isFinite }) else { return nil }
    self.tool = tool
    original = transform
    self.orientation = orientation
    self.center = center
    self.worldRadius = worldRadius
    viewToCamera = camera.position - transform.position
    projectedAxes = axes

    paths = GizmoAxis.allCases.compactMap { axis in
      let index = axis.rawValue
      if tool == .rotate {
        let u = axes[(index + 1) % 3], v = axes[(index + 2) % 3]
        var points = (0..<Self.ringSegments).map { segment in
          let angle = 2 * Float.pi * Float(segment) / Float(Self.ringSegments)
          return center + u * cos(angle) + v * sin(angle)
        }
        points.append(points[0])
        return GizmoPath(axis: axis, points: points)
      }
      // A handle aimed directly into the camera has no reliable screen direction.
      guard simd_length(axes[index]) >= 12 else { return nil }
      return GizmoPath(axis: axis, points: [center, center + axes[index]])
    }
  }

  public func hitTest(_ point: SIMD2<Float>) -> GizmoAxis? {
    guard tool == .rotate || simd_distance_squared(center, point) > 8 * 8 else { return nil }
    var bestDistance: Float = 7 * 7
    var hit: GizmoAxis?
    for path in paths {
      for (a, b) in zip(path.points, path.points.dropFirst()) {
        let line = b - a
        let squared = simd_length_squared(line)
        guard squared > 0 else { continue }
        let t = min(max(simd_dot(point - a, line) / squared, 0), 1)
        let distance = simd_distance_squared(point, a + t * line)
        if distance < bestDistance {
          bestDistance = distance
          hit = path.axis
        }
      }
    }
    return hit
  }

  public func transform(dragging axis: GizmoAxis, from start: SIMD2<Float>, to point: SIMD2<Float>) -> SceneTransform {
    guard start != point, start.x.isFinite, start.y.isFinite, point.x.isFinite, point.y.isFinite,
          paths.contains(where: { $0.axis == axis }) else { return original }
    var result = original
    let index = axis.rawValue
    if tool == .rotate {
      let angle = rotationAngle(axis: axis, from: start, to: point)
      guard angle.isFinite, angle != 0 else { return original }
      let rotation = orientation * simd_quatf(angle: angle, axis: axis.unit)
      result.rotation = Self.eulerDegrees(rotation, near: original.rotation)
      guard result.rotation.isFiniteVector else { return original }
    } else {
      let extent = projectedAxes[index]
      let fraction = simd_dot(point - start, extent) / simd_length_squared(extent)
      if tool == .move {
        result.position[index] += fraction * worldRadius
        guard result.position[index].isFinite else { return original }
      } else {
        let scale = original.scale[index]
        let minimum = min(abs(scale), 0.001)
        let magnitude = max(abs(scale) * (1 + fraction), max(minimum, Float.leastNormalMagnitude))
        result.scale[index] = scale.sign == .minus ? -magnitude : magnitude
        guard result.scale[index].isFinite else { return original }
      }
    }
    return result
  }

  private func rotationAngle(axis: GizmoAxis, from start: SIMD2<Float>, to point: SIMD2<Float>) -> Float {
    let u = projectedAxes[(axis.rawValue + 1) % 3], v = projectedAxes[(axis.rawValue + 2) % 3]
    let determinant = u.x * v.y - u.y * v.x
    if abs(determinant) > 0.12 * max(simd_length_squared(u), simd_length_squared(v)) {
      // Undo the ellipse projection to measure signed angle in the actual ring plane.
      func ringVector(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let d = p - center
        return SIMD2(d.x * v.y - d.y * v.x, u.x * d.y - u.y * d.x) / determinant
      }
      let a = ringVector(start), b = ringVector(point)
      guard simd_length_squared(a) > 1e-6, simd_length_squared(b) > 1e-6 else { return 0 }
      return atan2(a.x * b.y - a.y * b.x, simd_dot(a, b))
    }

    // Near edge-on, the far and near halves nearly overlap. Use the near half's
    // tangent so a drag along the visible line still makes a controlled turn.
    let normal = orientation.act(axis.unit)
    let uWorld = orientation.act(GizmoAxis.allCases[(axis.rawValue + 1) % 3].unit)
    let vWorld = simd_cross(normal, uWorld)
    let line = simd_length_squared(u) >= simd_length_squared(v) ? u : v
    let screenDirection = simd_normalize(line)
    let alongU = simd_dot(u, screenDirection), alongV = simd_dot(v, screenDirection)
    let tangentSign: Float = simd_dot(-alongV * uWorld + alongU * vWorld, viewToCamera) > 0 ? -1 : 1
    return tangentSign * simd_dot(point - start, screenDirection) / Self.radius
  }

  /// The angles of a rotation as `SceneTransform` holds them: of all that say the same, those nearest to `original`.
  public static func eulerDegrees(_ quaternion: simd_quatf, near original: SIMD3<Float>) -> SIMD3<Float> {
    let m = simd_float3x3(quaternion.normalized)
    let toDegrees: Float = 180 / .pi
    let cosY = hypot(m.columns.0.x, m.columns.0.y)
    let y = atan2(-m.columns.0.z, cosY) * toDegrees
    func nearOriginal(_ angles: SIMD3<Float>) -> SIMD3<Float> {
      var adjusted = angles
      for i in 0..<3 {
        adjusted[i] += 360 * ((original[i] - angles[i]) / 360).rounded()
      }
      return adjusted
    }
    if cosY < 1e-5 {
      // At gimbal lock only X minus/plus Z can be recovered. Keep the previous Z.
      let x = atan2(-m.columns.2.y, m.columns.1.y) * toDegrees
      return nearOriginal([x + (y > 0 ? original.z : -original.z), y, original.z])
    }
    let x = atan2(m.columns.1.z, m.columns.2.z) * toDegrees
    let z = atan2(m.columns.0.y, m.columns.0.x) * toDegrees
    let first = nearOriginal([x, y, z]), second = nearOriginal([x + 180, 180 - y, z + 180])
    return simd_distance_squared(first, original) <= simd_distance_squared(second, original) ? first : second
  }
}
