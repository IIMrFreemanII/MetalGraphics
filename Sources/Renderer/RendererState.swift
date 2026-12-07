import Foundation
import MetalGraphicsAutomation
import MetalGraphicsRendering

/// The Renderer's part of an automation session's saved state (`state save`, `state restore`,
/// and so a `relaunch` after a rebuild): the scene and the file it came from, the selection,
/// and each viewport's camera. Windows, the dock layout and viewport options are kept by the
/// library with the preferences. The undo history is not kept, and a restored scene counts as
/// saved.
enum RendererState {
  @MainActor static var commands: [String: AutomationHost.Command] {
    ["state.save": { try await save($0) }, "state.restore": { try await restore($0) }]
  }

  @MainActor static func save(_ a: AutomationValue) async throws -> AutomationValue {
    guard let folder = a["directory"].string, folder.hasPrefix("/") else {
      throw RendererAutomation.invalid("state.save needs an absolute directory.")
    }
    let document = SceneDocument.shared
    let state = document.capture.state
    let url = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("scene.json")
    try state.scene.save(to: url)
    var cameras: [AutomationValue] = []
    for id in RendererCameras.shared.ids {
      if let camera = try? await RendererCameras.shared.perform("inspect", arguments: ["viewportID": .string(id)]) {
        cameras.append(camera)
      }
    }
    return ["scene": .string(url.path), "file": document.url.map { .string($0.path) } ?? .null,
            "selectedIDs": .array(state.selectedIDs.map { .string($0.uuidString) }), "cameras": .array(cameras)]
  }

  @MainActor static func restore(_ a: AutomationValue) async throws -> AutomationValue {
    guard let path = a["scene"].string else { throw RendererAutomation.invalid("state.restore needs the scene state.save wrote.") }
    let document = SceneDocument.shared
    document.replace(with: try RenderScene.load(from: URL(fileURLWithPath: path)), url: a["file"].string.map { URL(fileURLWithPath: $0) })
    if let ids = a["selectedIDs"].array, !ids.isEmpty {
      _ = try RendererAutomation.perform("select", arguments: ["ids": .array(ids)], document: document)
    }
    var cameras = 0
    for camera in a["cameras"].array ?? [] {
      var fields: [String: AutomationValue] = [:]
      for key in ["viewportID", "target", "distance", "yaw", "pitch", "projection"] { fields[key] = camera[key] }
      // A viewport the restored layout no longer has is skipped.
      if (try? await RendererCameras.shared.perform("set", arguments: .object(fields))) != nil { cameras += 1 }
    }
    var result = RendererAutomation.inspect(document).object ?? [:]
    result["cameras"] = .number(Double(cameras))
    return .object(result)
  }
}
