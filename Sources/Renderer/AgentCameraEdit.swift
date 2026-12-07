import Foundation
import MetalGraphicsAutomation
import MetalGraphicsRendering
import simd

enum AgentCameraEdit {
  static func apply(_ operation: AutomationValue, to camera: OrbitCamera, scene: RenderScene,
                    selectedIDs: [UUID]) throws -> OrbitCamera {
    try ScenePatch.validateKeys(operation, allowing: ["op", "target", "distance", "yaw", "pitch", "frame", "id"])
    let fields = operation.object ?? [:]
    guard fields.count > 1 else { throw RendererAutomation.invalid("A camera operation must change or frame the view.") }
    let framing = [fields["target"], fields["frame"], fields["id"]].compactMap { $0 }
    guard framing.count <= 1 else {
      throw RendererAutomation.invalid("Choose only one of target, frame, and id for a camera operation.")
    }

    var next = camera
    if let id = fields["id"] {
      let objectID = try RendererAutomation.requiredUUID(id, field: "id")
      let objects = scene.objects.filter { $0.id == objectID }
      next = try frame(objects, camera: next)
    } else if let frameMode = fields["frame"] {
      switch frameMode.string {
      case "selection":
        let selected = Set(selectedIDs)
        next = try frame(scene.objects.filter { selected.contains($0.id) }, camera: next)
      case "scene":
        let solidObjects = scene.objects.filter { $0.shape != .plane }
        next = try frame(solidObjects.isEmpty ? scene.objects : solidObjects, camera: next)
      default:
        throw RendererAutomation.invalid("frame must be selection or scene.")
      }
    }

    let target = try fields["target"].map { try RendererAutomation.vector($0, field: "target") } ?? next.target
    let distance = try fields["distance"].map { try RendererAutomation.scalar($0, field: "distance") } ?? next.distance
    let yaw = try fields["yaw"].map { try RendererAutomation.scalar($0, field: "yaw") } ?? next.yaw
    let pitch = try fields["pitch"].map { try RendererAutomation.scalar($0, field: "pitch") } ?? next.pitch
    guard (0.05...10_000).contains(distance), abs(yaw) <= 1_000_000, abs(pitch) <= .pi / 2 + 1e-5 else {
      throw RendererAutomation.invalid("Use distance 0.05...10000, yaw within ±1000000 and pitch within ±π/2 radians.")
    }
    next = OrbitCamera(target: target, distance: distance, yaw: yaw, pitch: pitch, projection: camera.projection)
    guard isFinite(next) else {
      throw RendererAutomation.invalid("Camera operation exceeds the finite coordinate range.")
    }
    return next
  }

  static func isFinite(_ camera: OrbitCamera) -> Bool {
    let eye = camera.position
    let target = camera.target
    return [target.x, target.y, target.z, camera.distance, camera.yaw, camera.pitch, eye.x, eye.y, eye.z]
      .allSatisfy(\.isFinite)
  }

  private static func frame(_ objects: [SceneObject], camera: OrbitCamera) throws -> OrbitCamera {
    guard !objects.isEmpty else { throw AutomationError("object_not_found", "No objects are available to frame.") }
    let spheres = objects.map { object -> (center: SIMD3<Double>, radius: Double) in
      let halfExtents = simd_abs(SIMD3<Double>(object.transform.scale)) * 0.5
      let radius: Double
      switch object.shape {
      case .sphere: radius = halfExtents.max()
      case .cube: radius = simd_length(halfExtents)
      case .plane: radius = simd_length(SIMD2(halfExtents.x, halfExtents.z))
      }
      return (SIMD3<Double>(object.transform.position), radius)
    }
    var lower = SIMD3<Double>(repeating: .infinity)
    var upper = SIMD3<Double>(repeating: -.infinity)
    for sphere in spheres {
      let extent = SIMD3<Double>(repeating: sphere.radius)
      lower = simd_min(lower, sphere.center - extent)
      upper = simd_max(upper, sphere.center + extent)
    }
    let target = (lower + upper) * 0.5
    let radius = spheres.map { simd_distance($0.center, target) + $0.radius }.max() ?? 0
    // The vertical field of view is 45° and a square viewport fits both axes.
    let distance = min(radius * 1.15 / sin(.pi / 8), 10_000)
    return OrbitCamera(target: SIMD3<Float>(target), distance: Float(distance), yaw: camera.yaw, pitch: camera.pitch,
                       projection: camera.projection)
  }
}
