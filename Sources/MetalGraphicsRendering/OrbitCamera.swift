import Foundation
import simd

public enum CameraProjection: String, Codable, Sendable { case perspective, orthographic }

public enum CameraAxis: String, CaseIterable, Codable, Sendable {
  case positiveX, negativeX, positiveY, negativeY, positiveZ, negativeZ
}

/// A perspective or orthographic camera in a right-handed, Y-up scene. Input deltas and viewport sizes use points.
public struct OrbitCamera: Equatable, Sendable {
  public private(set) var target: SIMD3<Float>
  public private(set) var distance: Float
  public private(set) var yaw: Float
  public private(set) var pitch: Float
  public var projection: CameraProjection
  private let fov: Float = .pi / 4
  private static let pitchLimit: Float = .pi / 2

  public init(target: SIMD3<Float> = [0, 0.6, 0], distance: Float = 7.5, yaw: Float = 0.44, pitch: Float = 0.40,
              projection: CameraProjection = .perspective) {
    self.projection = projection
    self.target = target
    self.distance = min(max(distance, 0.05), 10000)
    self.yaw = yaw
    self.pitch = min(max(pitch, -Self.pitchLimit), Self.pitchLimit)
  }

  private var backward: SIMD3<Float> { [cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw)] }
  private var right: SIMD3<Float> { [cos(yaw), 0, -sin(yaw)] }
  private var up: SIMD3<Float> { simd_cross(backward, right) }
  public var position: SIMD3<Float> { target + distance * backward }

  public mutating func toggleProjection() {
    projection = projection == .perspective ? .orthographic : .perspective
  }

  /// The yaw and pitch of a camera that sits on `axis`'s side of the target and looks at it.
  public static func angles(lookingFrom axis: CameraAxis) -> (yaw: Float, pitch: Float) {
    switch axis {
    case .positiveX: return (.pi / 2, 0)
    case .negativeX: return (-.pi / 2, 0)
    case .positiveY: return (0, .pi / 2)
    case .negativeY: return (0, -.pi / 2)
    case .positiveZ: return (0, 0)
    case .negativeZ: return (.pi, 0)
    }
  }

  public mutating func setAngles(yaw: Float, pitch: Float) {
    guard yaw.isFinite, pitch.isFinite else { return }
    self.yaw = yaw.truncatingRemainder(dividingBy: 2 * .pi)
    self.pitch = min(max(pitch, -Self.pitchLimit), Self.pitchLimit)
  }

  public mutating func orbit(delta: SIMD2<Float>) {
    yaw = (yaw - delta.x * 0.008).truncatingRemainder(dividingBy: 2 * .pi)
    pitch = min(max(pitch + delta.y * 0.008, -Self.pitchLimit), Self.pitchLimit)
  }

  /// Rotates the view in place, keeping the camera's position and orbit distance.
  public mutating func look(delta: SIMD2<Float>) {
    guard delta.x.isFinite, delta.y.isFinite, delta != .zero else { return }
    let eye = self.position
    self.orbit(delta: delta)
    self.target = eye - self.distance * self.backward
  }

  /// Moves in world units per second along screen right, world up and view forward.
  public mutating func fly(local: SIMD3<Float>, deltaTime: Float, speed: Float = 3) {
    guard deltaTime.isFinite, deltaTime > 0, speed.isFinite, speed > 0,
          local.x.isFinite, local.y.isFinite, local.z.isFinite else { return }
    let direction = local / max(1, simd_abs(local).max())
    let world = self.right * direction.x + SIMD3(0, direction.y, 0) - self.backward * direction.z
    let length = simd_length(world)
    guard length > 0 else { return }
    let throttle = min(1, simd_length(direction))
    self.target += (world / length) * (throttle * min(deltaTime, 0.1) * speed)
  }

  public mutating func pan(delta: SIMD2<Float>, viewportHeight: Float) {
    guard viewportHeight > 0 else { return }
    let unitsPerPoint = 2 * distance * tan(fov * 0.5) / viewportHeight
    target += (up * delta.y - right * delta.x) * unitsPerPoint
  }

  /// Positive scroll amounts move closer to the target.
  public mutating func zoom(by amount: Float) {
    distance = min(max(distance * exp(-amount * 0.035), 0.05), 10000)
  }

  public mutating func frame(_ object: SceneObject, aspect: Float = 1) {
    if let bounds = object.rig?.workcellBounds ?? object.rig?.crowdInput?.shotBounds ?? object.mesh?.bounds ?? object.assembly?.bounds {
      let mid = (bounds.min + bounds.max) * 0.5
      let center = object.transform.matrix * SIMD4(mid, 1)
      target = [center.x,center.y,center.z]
      let radius = length((bounds.max - bounds.min) * object.transform.scale) * 0.5
      distance = min(max(1.15 * radius / sin(atan(tan(fov/2)*min(max(aspect,0.001),1))),0.05),10000)
      return
    }
    let extents = simd_abs(object.transform.scale) * 0.5
    let radius: Float
    switch object.shape {
    case .sphere: radius = extents.max()
    case .mesh, .cube: radius = simd_length(extents)
    case .plane: radius = simd_length(SIMD2(extents.x, extents.z))
    }
    let angle = atan(tan(fov / 2) * min(max(aspect, 0.001), 1))
    target = object.transform.position
    distance = min(max(radius * 1.15 / sin(angle), 0.05), 10000)
  }

  public func viewProjection(aspect: Float) -> simd_float4x4 {
    let p = position, x = right, y = up, z = backward
    let view = simd_float4x4(columns: (
      [x.x, y.x, z.x, 0], [x.y, y.y, z.y, 0], [x.z, y.z, z.z, 0],
      [-simd_dot(p, x), -simd_dot(p, y), -simd_dot(p, z), 1]
    ))
    if projection == .orthographic {
      let halfHeight = distance * tan(fov * 0.5)
      let far = max(distance * 100, 1000), near = -far
      let ortho = simd_float4x4(columns: (
        [1 / (halfHeight * max(aspect, 0.001)), 0, 0, 0], [0, 1 / halfHeight, 0, 0],
        [0, 0, -1 / (far - near), 0], [0, 0, -near / (far - near), 1]
      ))
      return ortho * view
    }
    let sy = 1 / tan(fov * 0.5)
    let near = max(distance * 0.001, 0.001)
    let far = max(distance * 100, 1000)
    let depth = far / (near - far)
    let projection = simd_float4x4(columns: (
      [sy / max(aspect, 0.001), 0, 0, 0], [0, sy, 0, 0], [0, 0, depth, -1], [0, 0, depth * near, 0]
    ))
    return projection * view
  }

  /// Picks the nearest primitive under a point in the viewport's top-left coordinate system.
  public func pick(at point: SIMD2<Float>, viewportSize: SIMD2<Float>, scene: RenderScene) -> UUID? {
    guard viewportSize.min() > 0, point.min() >= 0,
          point.x < viewportSize.x, point.y < viewportSize.y else { return nil }
    let ndc = 2 * point / viewportSize - 1
    let slope = tan(fov * 0.5)
    let aspect = viewportSize.x / viewportSize.y
    let ray: SIMD3<Float>, origin: SIMD3<Float>
    if projection == .orthographic {
      let halfHeight = distance * slope
      ray = -backward
      origin = position + right * (ndc.x * halfHeight * aspect) - up * (ndc.y * halfHeight)
    } else {
      ray = simd_normalize(-backward + right * (ndc.x * slope * aspect) - up * ndc.y * slope)
      origin = position
    }
    var nearest: Float = .infinity
    var picked: UUID?
    for object in scene.objects {
      let inverse = object.transform.matrix.inverse
      let o = inverse * SIMD4(origin, 1)
      let d = inverse * SIMD4(ray, 0)
      // Preserve ray length through the inverse transform so distances compare in world space.
      if let hit = Self.hit(object, SIMD3(o.x, o.y, o.z), SIMD3(d.x, d.y, d.z)), hit < nearest {
        nearest = hit
        picked = object.id
      }
    }
    return picked
  }

  private static func hit(_ object: SceneObject, _ origin: SIMD3<Float>, _ direction: SIMD3<Float>) -> Float? {
    switch object.shape {
    case .mesh:
      if let d=object.deformation,let count=d.walkerCount,let mesh=object.mesh {
        return d.walkerHit(mesh,count:count,origin:origin,direction:direction)
      }
      return object.mesh?.hit(origin, direction)
    case .sphere:
      let a = simd_dot(direction, direction), b = simd_dot(origin, direction)
      let discriminant = b * b - a * (simd_dot(origin, origin) - 0.25)
      guard discriminant >= 0, a > 0 else { return nil }
      let root = sqrt(discriminant)
      let entry = (-b - root) / a, exit = (-b + root) / a
      return entry >= 0 ? entry : (exit >= 0 ? exit : nil)
    case .plane:
      guard abs(direction.y) > 1e-8 else { return nil }
      let t = -origin.y / direction.y
      let point = origin + t * direction
      return t >= 0 && abs(point.x) <= 0.5 && abs(point.z) <= 0.5 ? t : nil
    case .cube:
      var entry: Float = -.infinity, exit: Float = .infinity
      for axis in 0..<3 {
        if abs(direction[axis]) < 1e-8 {
          if abs(origin[axis]) > 0.5 { return nil }
          continue
        }
        let a = (-0.5 - origin[axis]) / direction[axis], b = (0.5 - origin[axis]) / direction[axis]
        entry = max(entry, min(a, b))
        exit = min(exit, max(a, b))
      }
      guard exit >= max(entry, 0) else { return nil }
      return entry >= 0 ? entry : exit
    }
  }
}
