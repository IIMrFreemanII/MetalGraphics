import AppGraph
import Foundation
import MetalGraphicsRendering
import simd

/// The app graph's scene: the scene, its objects and their materials, lights, the selection,
/// the mounted viewports with their cameras, and the shader files with their compile errors.
/// Read again only when the document's revision, the selection, a camera, a shader or a
/// viewport's GPU time moved.
@MainActor final class SceneGraphProvider: AppGraphProvider {
  let key = "scene"
  private let document: SceneDocument
  private let cameras: RendererCameras
  /// Shader file names, re-listed when a shader changes.
  private var shaderNames: (serial: Int, names: [String])?

  init(document: SceneDocument, cameras: RendererCameras) {
    self.document = document
    self.cameras = cameras
  }

  func stamp() async -> AppGraphStamp? {
    let capture = document.capture
    var stamp = AppGraphStamp(capture.documentID, capture.revision, capture.state.selectedIDs, capture.state.selectedLightID,
                              capture.isEdited, capture.url, AgentViewers.shared.shaderRequest.serial)
    for viewport in cameras.viewports {
      stamp.add(viewport.id); stamp.add(viewport.revision); stamp.add(viewport.options.rawValue)
      stamp.add(viewport.camera.projection.rawValue); stamp.add(viewport.isActive)
      stamp.add(viewport.gpu?.milliseconds.map { Int($0 * 10) } ?? -1)
    }
    for (file, errors) in AgentShaderErrors.shared.all.sorted(by: { $0.key < $1.key }) { stamp.add(file); stamp.add(errors) }
    return stamp
  }

  func contribute(into builder: inout AppGraphBuilder) async {
    let capture = document.capture
    let state = capture.state
    let scene = state.scene
    let sceneName = capture.url?.deletingPathExtension().lastPathComponent ?? "Untitled"
    builder.node("mg://scene", kind: "scene", label: sceneName, group: "scene", attributes: [
      ("objects", "\(scene.objects.count)"), ("lights", "\(scene.lights.count)"), ("shadows", scene.shadowsEnabled ? "on" : "off"),
      ("revision", "\(capture.revision)"), ("edited", capture.isEdited ? "true" : ""), ("file", capture.url?.path ?? ""),
    ], volatile: ["revision", "edited"])

    let selected = Set(state.selectedIDs)
    for object in scene.objects {
      let id = AgentReference.object(object.id).uri
      let t = object.transform
      builder.node(id, kind: "object", label: object.name, group: "scene", attributes: [
        ("shape", object.shape.rawValue), ("position", Self.vector(t.position)),
        ("rotation", t.rotation == .zero ? "" : Self.vector(t.rotation)), ("scale", t.scale == .one ? "" : Self.vector(t.scale)),
        ("color", Self.hex(object.material.baseColor)), ("selected", selected.contains(object.id) ? "true" : ""),
      ])
      builder.edge("mg://scene", id, "contains")
      let m = object.material
      let material = "mg://material/" + object.id.uuidString
      builder.node(material, kind: "material", label: object.name + " material", group: "scene", attributes: [
        ("baseColor", Self.hex(m.baseColor)), ("roughness", Self.number(m.roughness)), ("metallic", Self.number(m.metallic)),
        ("emission", m.emissionStrength > 0 ? Self.hex(m.emission) : ""),
        ("emissionStrength", m.emissionStrength > 0 ? Self.number(m.emissionStrength) : ""),
      ])
      builder.edge(id, material, "has_material")
    }

    for light in scene.lights {
      let id = AgentReference.light(light.id).uri
      let directional = light.kind == .directional
      builder.node(id, kind: "light", label: light.name, group: "lights", attributes: [
        ("kind", light.kind.rawValue), ("position", directional ? "" : Self.vector(light.position)),
        ("direction", light.kind == .point ? "" : Self.vector(light.direction)), ("color", Self.hex(light.color)),
        ("intensity", Self.number(light.intensity)), ("range", light.kind == .point || light.kind == .spot ? Self.number(light.range) : ""),
        ("spotAngle", light.kind == .spot ? Self.number(light.spotAngle) : ""), ("castsShadows", light.castsShadows ? "true" : "false"),
        ("editing", state.selectedLightID == light.id ? "true" : ""),
      ])
      builder.edge("mg://scene", id, "lit_by")
    }

    let selectionNames = scene.objects.filter { selected.contains($0.id) }.map(\.name)
    builder.node("mg://selection", kind: "selection", label: "Selection", group: "scene", attributes: [
      ("count", "\(state.selectedIDs.count)"), ("primary", state.selectedObject?.name ?? ""),
    ])
    for id in state.selectedIDs { builder.edge("mg://selection", AgentReference.object(id).uri, "selects") }
    if let light = state.selectedLightID { builder.edge("mg://selection", AgentReference.light(light).uri, "edits_light") }

    // Shaders, and the errors of the last failed edit of each.
    let serial = AgentViewers.shared.shaderRequest.serial
    if shaderNames?.serial != serial { shaderNames = (serial, AgentShaderFiles.names) }
    let errors = AgentShaderErrors.shared.all
    var shaderFiles = shaderNames?.names ?? []
    for file in errors.keys where !shaderFiles.contains(file) { shaderFiles.append(file) }
    var shaderLine: [String] = []
    for file in shaderFiles.sorted() {
      let id = AgentReference.shader(file).uri
      let fileErrors = errors[file] ?? []
      builder.node(id, kind: "shader", label: file, group: "shaders", attributes: [
        ("errors", fileErrors.isEmpty ? "" : "\(fileErrors.count)"), ("viewport", file == "Scene.metal" ? "true" : ""),
      ])
      for (index, error) in fileErrors.enumerated() {
        let errorID = AgentReference.shaderError(file, index: index + 1).uri
        builder.node(errorID, kind: "shader_error", label: error, group: "shaders")
        builder.edge(errorID, id, "error_in")
      }
      if !fileErrors.isEmpty { shaderLine.append("\(file) (\(fileErrors.count) error\(fileErrors.count == 1 ? "" : "s"))") }
    }

    var viewportLine: [String] = []
    for viewport in cameras.viewports {
      let id = AgentReference.viewport(viewport.id).uri
      let camera = viewport.camera
      let gpu = viewport.gpu?.milliseconds
      builder.node(id, kind: "viewport", label: "Viewport", group: "panel:" + viewport.id, attributes: [
        ("shading", viewport.options.shading.rawValue), ("projection", camera.projection.rawValue),
        ("camera", "target " + Self.vector(camera.target) + " distance " + Self.number(camera.distance)),
        ("yawPitch", Self.number(camera.yaw) + "," + Self.number(camera.pitch)),
        ("grid", viewport.options.grid ? "" : "off"), ("gizmos", viewport.options.gizmos ? "" : "off"),
        ("active", viewport.isActive ? "true" : ""), ("gpuMs", gpu.map(Self.number) ?? ""),
      ], volatile: ["gpuMs", "active"])
      builder.edge(id, "mg://scene", "renders")
      builder.edge(id, "mg://panel/" + viewport.id, "in")
      builder.edge(id, AgentReference.shader("Scene.metal").uri, "uses")
      let short = String(viewport.id.prefix(8))
      viewportLine.append("\(short) \(viewport.options.shading.rawValue) \(camera.projection.rawValue)"
                          + (gpu.map { " gpu \(Self.number($0))ms" } ?? "") + (viewport.isActive ? " (active)" : ""))
    }

    var line = "scene \(AppGraphText.quote(sceneName)) rev \(capture.revision)\(capture.isEdited ? " edited" : "") · \(scene.objects.count) objects · \(scene.lights.count) lights · shadows \(scene.shadowsEnabled ? "on" : "off")"
    if !selectionNames.isEmpty { line += " · selected: " + selectionNames.prefix(4).joined(separator: ", ") + (selectionNames.count > 4 ? " +\(selectionNames.count - 4)" : "") }
    builder.summary(line)
    if !viewportLine.isEmpty { builder.summary("viewports: " + viewportLine.joined(separator: " · ")) }
    if !shaderLine.isEmpty { builder.summary("shader errors: " + shaderLine.joined(separator: ", ")) }
  }

  nonisolated static func number(_ value: Float) -> String {
    let rounded = (value * 100).rounded() / 100
    if rounded == rounded.rounded() { return String(Int(rounded)) }
    var text = String(format: "%.2f", rounded)
    while text.hasSuffix("0") { text.removeLast() }
    return text
  }

  nonisolated static func number(_ value: Double) -> String { number(Float(value)) }

  nonisolated static func vector(_ v: SIMD3<Float>) -> String { "\(number(v.x)),\(number(v.y)),\(number(v.z))" }

  /// A display sRGB colour as #RRGGBB.
  nonisolated static func hex(_ c: SIMD3<Float>) -> String {
    let v = simd_clamp(c, .zero, .one) * 255
    return String(format: "#%02X%02X%02X", Int(v.x.rounded()), Int(v.y.rounded()), Int(v.z.rounded()))
  }
}
