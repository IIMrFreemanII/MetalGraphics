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
  /// The angle from the lower to the upper edge of a picture, in radians, whatever the picture's shape.
  public private(set) var fieldOfView: Float
  /// How far the camera leans to its right, in radians. What stands upright leans to the left in its picture then.
  public private(set) var roll: Float
  /// How far the lens is moved to the right and up, in half heights of the picture. The picture shows more of that side, and the camera does
  /// not turn: what is parallel to it stays so.
  public private(set) var shift: SIMD2<Float>

  public static let usualFieldOfView: Float = .pi / 4
  private static let pitchLimit: Float = .pi / 2

  public init(target: SIMD3<Float> = [0, 0.6, 0], distance: Float = 7.5, yaw: Float = 0.44, pitch: Float = 0.40,
              projection: CameraProjection = .perspective, fieldOfView: Float = Self.usualFieldOfView, roll: Float = 0, shift: SIMD2<Float> = .zero) {
    self.projection = projection
    self.target = target
    self.distance = Self.limited(distance: distance)
    self.yaw = yaw
    self.pitch = Self.limited(pitch: pitch)
    (self.fieldOfView, self.roll, self.shift) = (Self.usualFieldOfView, 0, .zero)
    setFieldOfView(fieldOfView)
    setRoll(roll)
    setShift(shift)
  }

  private static func limited(distance: Float) -> Float { min(max(distance, 0.05), 10000) }
  private static func limited(pitch: Float) -> Float { min(max(pitch, -pitchLimit), pitchLimit) }

  private var backward: SIMD3<Float> { [cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw)] }
  /// To the right and up as of a camera that does not lean.
  private var levelRight: SIMD3<Float> { [cos(yaw), 0, -sin(yaw)] }
  private var levelUp: SIMD3<Float> { simd_cross(backward, levelRight) }
  /// To the right and up in the picture.
  private var right: SIMD3<Float> { roll == 0 ? levelRight : levelRight * cos(roll) - levelUp * sin(roll) }
  private var up: SIMD3<Float> { roll == 0 ? levelUp : levelUp * cos(roll) + levelRight * sin(roll) }
  public var position: SIMD3<Float> { target + distance * backward }

  /// Moves the camera and leaves its lens, its lean and its projection. What is nil stays as it is.
  public mutating func place(target: SIMD3<Float>? = nil, distance: Float? = nil, yaw: Float? = nil, pitch: Float? = nil) {
    if let target, target.x.isFinite, target.y.isFinite, target.z.isFinite { self.target = target }
    if let distance, distance.isFinite { self.distance = Self.limited(distance: distance) }
    if let yaw, yaw.isFinite { self.yaw = yaw }
    if let pitch, pitch.isFinite { self.pitch = Self.limited(pitch: pitch) }
  }

  /// Another lens. With `keepingSize` the camera goes back or comes closer, so that what it circles stays as large in the picture.
  public mutating func setFieldOfView(_ angle: Float, keepingSize: Bool = false) {
    guard angle.isFinite else { return }
    let next = min(max(angle, 0.01), 2.6)
    if keepingSize, next != fieldOfView { distance = Self.limited(distance: distance * tan(fieldOfView / 2) / tan(next / 2)) }
    fieldOfView = next
  }

  public mutating func setRoll(_ angle: Float) {
    guard angle.isFinite else { return }
    roll = abs(angle) <= .pi ? angle : atan2(sin(angle), cos(angle))
  }

  public mutating func setShift(_ shift: SIMD2<Float>) {
    guard shift.x.isFinite, shift.y.isFinite else { return }
    self.shift = simd_min(simd_max(shift, SIMD2(repeating: -100)), SIMD2(repeating: 100))
  }

  /// Turns the camera level and moves its lens instead, so that the middle of the picture shows what it did and walls stay upright. The camera stays where it is.
  /// False, and nothing is changed, where it looks up or down too steeply for that, or has no perspective.
  @discardableResult public mutating func setLevel() -> Bool {
    guard projection == .perspective, abs(pitch) <= 80 * .pi / 180 else { return false }
    guard pitch != 0 else { return true }
    let eye = position, slope = tan(fieldOfView / 2)
    // What the middle of the picture shows, on the plane through the target that faces the camera.
    let seen = target + (right * shift.x + up * shift.y) * (distance * slope)
    var level = self
    level.pitch = 0
    let back = level.backward, depth = simd_dot(eye - seen, back)
    guard depth > 0.05, depth <= 10000 else { return false }
    level.distance = depth
    level.target = eye - depth * back
    let aside = seen - level.target
    let moved = SIMD2(simd_dot(aside, level.right), simd_dot(aside, level.up)) / (depth * slope)
    guard simd_abs(moved).max() <= 100 else { return false }
    level.shift = moved
    self = level
    return true
  }

  /// How far ahead of the camera a point is, along the way it looks.
  public func depth(of point: SIMD3<Float>) -> Float { simd_dot(position - point, backward) }

  /// The radius in metres of a lens for 35 mm film that sees as much as this camera and is opened to `fStop`. Of the film's 36 x 24 mm a picture of another shape has what fits.
  public func lensRadius(fStop: Float, viewportSize: SIMD2<Float>) -> Float {
    let focal = focalLength(aspect: viewportSize.x / viewportSize.y)
    return focal / fStop / 2 / 1000
  }

  /// How much of the 36 x 24 mm of a full-frame camera's film a picture of this shape has, from bottom to top, in millimetres.
  public static func filmHeight(aspect: Float) -> Float {
    let long = min(36, 24 * max(aspect, 1 / aspect))
    return aspect > 1 ? long / aspect : long
  }

  /// What a lens of so many millimetres sees from bottom to top in a picture of this shape.
  public static func fieldOfView(focalLength: Float, aspect: Float = 16 / 9) -> Float {
    2 * atan(filmHeight(aspect: aspect) / 2 / focalLength)
  }

  /// The focal length in millimetres that a full-frame camera needs to see as much from bottom to top in a picture of this shape.
  public func focalLength(aspect: Float = 16 / 9) -> Float {
    Self.filmHeight(aspect: aspect) / 2 / tan(fieldOfView / 2)
  }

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
    self.pitch = Self.limited(pitch: pitch)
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
    let world = self.levelRight * direction.x + SIMD3(0, direction.y, 0) - self.backward * direction.z
    let length = simd_length(world)
    guard length > 0 else { return }
    let throttle = min(1, simd_length(direction))
    self.target += (world / length) * (throttle * min(deltaTime, 0.1) * speed)
  }

  public mutating func pan(delta: SIMD2<Float>, viewportHeight: Float) {
    guard viewportHeight > 0 else { return }
    let unitsPerPoint = 2 * distance * tan(fieldOfView * 0.5) / viewportHeight
    target += (up * delta.y - right * delta.x) * unitsPerPoint
  }

  /// Positive scroll amounts move closer to the target.
  public mutating func zoom(by amount: Float) {
    distance = min(max(distance * exp(-amount * 0.035), 0.05), 10000)
  }

  /// Zooms with `anchor`, a world point, staying where it is on screen: the target moves toward
  /// it going in and away from it going out.
  public mutating func zoom(by amount: Float, toward anchor: SIMD3<Float>) {
    let before = distance
    zoom(by: amount)
    let next = anchor + (target - anchor) * (distance / before)
    if next.x.isFinite, next.y.isFinite, next.z.isFinite { target = next }
  }

  /// Centres on a world point and orbits it from here on, without turning. What is there keeps
  /// its size on screen: in perspective the camera stays as far from it as it was.
  public mutating func focus(on point: SIMD3<Float>) {
    guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { return }
    if projection == .perspective {
      distance = Self.limited(distance: simd_dot(position - point, backward))
    }
    centre(on: point)
  }

  /// Puts a point in the middle of the picture, `distance` ahead: with a shifted lens that is beside the target.
  private mutating func centre(on point: SIMD3<Float>) {
    guard shift != .zero else {
      target = point
      return
    }
    target = point - (right * shift.x + up * shift.y) * (distance * tan(fieldOfView * 0.5))
  }

  /// Turns to the nearest straight view: front, side, top and the ones between, every 45°. A straight view does not lean.
  public mutating func snapAngles() {
    let step: Float = .pi / 4
    roll = 0
    setAngles(yaw: (yaw / step).rounded() * step, pitch: (pitch / step).rounded() * step)
  }

  /// The camera `t` (0...1) of the way to `end`: by the shorter way round, and by ratio in
  /// distance, so an approach looks even; a lens by ratio in the tangent of half what it sees, for the same reason.
  public func interpolated(to end: OrbitCamera, _ t: Float) -> OrbitCamera {
    guard t < 1 else { return end }
    let turn = atan2(sin(end.yaw - yaw), cos(end.yaw - yaw))
    var camera = end
    camera.target = target + (end.target - target) * t
    camera.distance = distance * pow(end.distance / distance, t)
    camera.setAngles(yaw: yaw + turn * t, pitch: pitch + (end.pitch - pitch) * t)
    // What both ends share is left as `end` has it, to the bit.
    if fieldOfView != end.fieldOfView {
      let from = tan(fieldOfView / 2)
      camera.setFieldOfView(2 * atan(from * pow(tan(end.fieldOfView / 2) / from, t)))
    }
    if roll != end.roll { camera.setRoll(roll + atan2(sin(end.roll - roll), cos(end.roll - roll)) * t) }
    if shift != end.shift { camera.setShift(shift + (end.shift - shift) * t) }
    return camera
  }

  /// Frames everything in `objects`. Planes are left out, being grounds and backdrops, unless
  /// there is nothing else.
  public mutating func frame(_ objects: [SceneObject], aspect: Float = 1) {
    let solid = objects.filter { $0.shape != .plane }
    var low = SIMD3<Float>(repeating: .infinity), high = -low
    for object in solid.isEmpty ? objects : solid {
      let (center, half) = Self.box(object)
      low = simd_min(low, center - half)
      high = simd_max(high, center + half)
    }
    guard low.x <= high.x else { return }
    fit(radius: simd_length(high - low) * 0.5, aspect: aspect)
    centre(on: (low + high) * 0.5)
  }

  /// The middle and half extents of an object's box along the world's axes.
  static func middle(_ object: SceneObject) -> SIMD3<Float> { box(object).center }
  private static func box(_ object: SceneObject) -> (center: SIMD3<Float>, half: SIMD3<Float>) {
    let local = localBounds(object)
      ?? (min: [-0.5, object.shape == .plane ? 0 : -0.5, -0.5], max: [0.5, object.shape == .plane ? 0 : 0.5, 0.5])
    let m = object.transform.matrix
    let center = m * SIMD4((local.min + local.max) * 0.5, 1)
    let half = (local.max - local.min) * 0.5
    let x = simd_abs(m.columns.0) * half.x, y = simd_abs(m.columns.1) * half.y, z = simd_abs(m.columns.2) * half.z
    let extent = x + y + z
    return ([center.x, center.y, center.z], [extent.x, extent.y, extent.z])
  }

  private static func localBounds(_ object: SceneObject) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
    object.rig?.workcellBounds ?? object.rig?.crowdInput?.shotBounds ?? object.mesh?.bounds ?? object.assembly?.bounds
  }

  /// Backs away until a ball of `radius` round the target fits the narrower way, with a margin.
  private mutating func fit(radius: Float, aspect: Float) {
    let angle = atan(tan(fieldOfView / 2) * min(max(aspect, 0.001), 1))
    distance = Self.limited(distance: radius * 1.15 / sin(angle))
  }

  public mutating func frame(_ object: SceneObject, aspect: Float = 1) {
    if let bounds = Self.localBounds(object) {
      let mid = (bounds.min + bounds.max) * 0.5
      let center = object.transform.matrix * SIMD4(mid, 1)
      fit(radius: length((bounds.max - bounds.min) * object.transform.scale) * 0.5, aspect: aspect)
      centre(on: [center.x, center.y, center.z])
      return
    }
    let extents = simd_abs(object.transform.scale) * 0.5
    let radius: Float
    switch object.shape {
    case .sphere: radius = extents.max()
    case .mesh, .cube: radius = simd_length(extents)
    case .plane: radius = simd_length(SIMD2(extents.x, extents.z))
    }
    fit(radius: radius, aspect: aspect)
    centre(on: object.transform.position)
  }

  public func viewProjection(aspect: Float) -> simd_float4x4 {
    let p = position, x = right, y = up, z = backward
    let view = simd_float4x4(columns: (
      [x.x, y.x, z.x, 0], [x.y, y.y, z.y, 0], [x.z, y.z, z.z, 0],
      [-simd_dot(p, x), -simd_dot(p, y), -simd_dot(p, z), 1]
    ))
    if projection == .orthographic {
      let halfHeight = distance * tan(fieldOfView * 0.5)
      let far = max(distance * 100, 1000), near = -far
      // Taken from zero, so that a lens that is not shifted has no -0 here.
      let ortho = simd_float4x4(columns: (
        [1 / (halfHeight * max(aspect, 0.001)), 0, 0, 0], [0, 1 / halfHeight, 0, 0],
        [0, 0, -1 / (far - near), 0], [0 - shift.x / max(aspect, 0.001), 0 - shift.y, -near / (far - near), 1]
      ))
      return ortho * view
    }
    let sy = 1 / tan(fieldOfView * 0.5)
    let near = max(distance * 0.001, 0.001)
    let far = max(distance * 100, 1000)
    let depth = far / (near - far)
    let projection = simd_float4x4(columns: (
      [sy / max(aspect, 0.001), 0, 0, 0], [0, sy, 0, 0], [shift.x / max(aspect, 0.001), shift.y, depth, -1], [0, 0, depth * near, 0]
    ))
    return projection * view
  }

  /// From clip space to the world as seen from the camera, whose place the shaders add last. The whole
  /// inverse divides that place by the near plane's distance: far from the origin nothing of the ray is left.
  func sightlines(aspect: Float) -> simd_float4x4 {
    var here = self
    here.target = -distance * backward
    return here.viewProjection(aspect: aspect).inverse
  }

  /// Picks the nearest primitive under a point in the viewport's top-left coordinate system.
  /// Objects that a viewport hides (`SceneDrawOptions.hidden`) are picked through.
  public func pick(at point: SIMD2<Float>, viewportSize: SIMD2<Float>, scene: RenderScene, hiding hidden: Set<UUID> = []) -> UUID? {
    hit(at: point, viewportSize: viewportSize, scene: scene, hiding: hidden)?.id
  }

  /// The world point under a point of the viewport, in the plane through the target that faces
  /// the camera: where to zoom to with nothing there.
  public func focalPoint(at point: SIMD2<Float>, viewportSize: SIMD2<Float>) -> SIMD3<Float> {
    guard viewportSize.min() > 0 else { return target }
    let ndc = 2 * point / viewportSize - 1
    let half = distance * tan(fieldOfView * 0.5)
    var found = target + right * (ndc.x * half * viewportSize.x / viewportSize.y) - up * (ndc.y * half)
    if shift != .zero { found += (right * shift.x + up * shift.y) * half }
    return found
  }

  /// From where, and which way, one looks at a point of the viewport, counted from its top left.
  public func ray(at point: SIMD2<Float>, viewportSize: SIMD2<Float>) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
    let ndc = 2 * point / viewportSize - 1, slope = tan(fieldOfView * 0.5), aspect = viewportSize.x / viewportSize.y
    if projection == .orthographic {
      let halfHeight = distance * slope
      var origin = position + right * (ndc.x * halfHeight * aspect) - up * (ndc.y * halfHeight)
      if shift != .zero { origin += (right * shift.x + up * shift.y) * halfHeight }
      return (origin, -backward)
    }
    var way = -backward + right * (ndc.x * slope * aspect) - up * ndc.y * slope
    if shift != .zero { way += (right * shift.x + up * shift.y) * slope }
    return (position, simd_normalize(way))
  }

  /// The nearest primitive under a point in the viewport's top-left coordinate system, and the
  /// world point of its surface there. Objects that stand for an effect or for hair have no surface.
  public func hit(at point: SIMD2<Float>, viewportSize: SIMD2<Float>,
                  scene: RenderScene, hiding hidden: Set<UUID> = []) -> (id: UUID, point: SIMD3<Float>)? {
    guard viewportSize.min() > 0, point.min() >= 0,
          point.x < viewportSize.x, point.y < viewportSize.y else { return nil }
    let (origin, ray) = self.ray(at: point, viewportSize: viewportSize)
    return hit(from: origin, along: ray, scene: scene, hiding: hidden)
  }

  /// The same along any ray, whose direction is 1 long.
  func hit(from origin: SIMD3<Float>, along ray: SIMD3<Float>, scene: RenderScene, hiding hidden: Set<UUID>) -> (id: UUID, point: SIMD3<Float>)? {
    var nearest: Float = .infinity
    var picked: UUID?
    var hidden = hidden.union(scene.hiddenByOperations)
    let (scene, owners) = scene.withCopies()
    for (id, owner) in owners where hidden.contains(owner) { hidden.insert(id) }
    for object in scene.objects where !object.isStandIn && !hidden.contains(object.id) {
      let inverse = object.transform.matrix.inverse
      let o = inverse * SIMD4(origin, 1)
      let d = inverse * SIMD4(ray, 0)
      // Preserve ray length through the inverse transform so distances compare in world space.
      if let hit = Self.hit(object, SIMD3(o.x, o.y, o.z), SIMD3(d.x, d.y, d.z)), hit < nearest {
        nearest = hit
        picked = owners[object.id] ?? object.id
      }
    }
    return picked.map { ($0, origin + ray * nearest) }
  }

  private static func hit(_ object: SceneObject, _ origin: SIMD3<Float>, _ direction: SIMD3<Float>) -> Float? {
    switch object.shape {
    case .mesh:
      if let d=object.deformation,let count=d.walkerCount,let mesh=object.mesh {
        return d.walkerHit(mesh,count:count,origin:origin,direction:direction)
      }
      if let motion = object.deformation { return object.mesh?.hit(origin, direction, moved: motion) }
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
