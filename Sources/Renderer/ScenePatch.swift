import Foundation
import MetalGraphicsAutomation
import MetalGraphicsRendering

enum ScenePatch {
  private static let objectFields: Set<String> = [
    "name", "position", "rotation", "scale", "color", "baseColor", "roughness", "metallic", "emission", "emissionStrength",
  ]
  private static let lightFields: Set<String> = [
    "kind", "name", "direction", "position", "color", "intensity", "range", "spotAngle", "castsShadows",
  ]

  static func apply(_ operations: [AutomationValue], to scene: inout RenderScene) throws {
    guard (1...256).contains(operations.count) else {
      throw RendererAutomation.invalid("A patch must contain 1 to 256 operations.")
    }
    for (index, operation) in operations.enumerated() {
      do {
        try apply(operation, to: &scene)
      } catch let error as AutomationError {
        throw AutomationError(error.code, "Operation \(index + 1): \(error.message)")
      }
    }
  }

  private static func apply(_ operation: AutomationValue, to scene: inout RenderScene) throws {
    switch operation["op"].string {
    case "transform":
      try validateKeys(operation, allowing: objectFields.union(["op", "id"]))
      let index = try objectIndex(operation, in: scene)
      try RendererAutomation.update(&scene.objects[index], arguments: operation)
    case "add":
      try validateKeys(operation, allowing: objectFields.union(["op", "id", "shape"]))
      let id = try operation.object?["id"].map { try RendererAutomation.requiredUUID($0, field: "id") } ?? UUID()
      guard !scene.objects.contains(where: { $0.id == id }) else {
        throw RendererAutomation.invalid("id must be unique within the scene.")
      }
      scene.objects.append(try RendererAutomation.makeObject(arguments: operation, id: id))
    case "delete":
      try validateKeys(operation, allowing: ["op", "id"])
      scene.objects.remove(at: try objectIndex(operation, in: scene))
    case "light":
      try validateKeys(operation, allowing: ["op", "direction"])
      scene.lightDirection = try RendererAutomation.lightDirection(operation)
    case "shadows":
      try validateKeys(operation, allowing: ["op", "enabled"])
      scene.shadowsEnabled = try RendererAutomation.shadowsEnabled(operation)
    case "addLight":
      try validateKeys(operation, allowing: lightFields.union(["op", "id"]))
      let id = try operation.object?["id"].map { try RendererAutomation.requiredUUID($0, field: "id") } ?? UUID()
      guard !scene.lights.contains(where: { $0.id == id }) else {
        throw RendererAutomation.invalid("id must be unique within the scene.")
      }
      guard scene.lights.count < RenderScene.maxLights else {
        throw RendererAutomation.invalid("A scene holds at most 8 lights.")
      }
      scene.lights.append(try RendererAutomation.makeLight(arguments: operation, id: id))
    case "updateLight":
      try validateKeys(operation, allowing: lightFields.union(["op", "id"]))
      let index = try lightIndex(operation, in: scene)
      try RendererAutomation.updateLight(&scene.lights[index], arguments: operation)
    case "removeLight":
      try validateKeys(operation, allowing: ["op", "id"])
      scene.lights.remove(at: try lightIndex(operation, in: scene))
    default:
      throw RendererAutomation.invalid(
        "op must be transform, add, delete, light, shadows, addLight, updateLight, or removeLight.")
    }
  }

  static func validateKeys(_ value: AutomationValue, allowing keys: Set<String>) throws {
    guard let fields = value.object else { throw RendererAutomation.invalid("Expected an object.") }
    if let unknown = Set(fields.keys).subtracting(keys).sorted().first {
      throw RendererAutomation.invalid("Unknown field \(unknown).")
    }
  }

  private static func objectIndex(_ operation: AutomationValue, in scene: RenderScene) throws -> Int {
    let id = try RendererAutomation.requiredUUID(operation["id"], field: "id")
    guard let index = scene.objects.firstIndex(where: { $0.id == id }) else {
      throw AutomationError("object_not_found", "Choose an existing object id.")
    }
    return index
  }

  private static func lightIndex(_ operation: AutomationValue, in scene: RenderScene) throws -> Int {
    let id = try RendererAutomation.requiredUUID(operation["id"], field: "id")
    guard let index = scene.lights.firstIndex(where: { $0.id == id }) else {
      throw AutomationError("light_not_found", "Choose an existing light id.")
    }
    return index
  }
}
