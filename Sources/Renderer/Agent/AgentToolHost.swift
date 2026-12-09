import AppGraph
import Foundation
import Metal
import MetalGraphicsAutomation
import MetalGraphicsRendering
import simd

/// What a tool does to the app, which decides how each mode treats it.
enum AgentToolEffect: Sendable {
  /// Reads only (renders offscreen too).
  case readOnly
  /// Changes the scene document.
  case scene
  /// Moves a viewport's camera.
  case view
  /// Writes files: scene files or shader sources.
  case files
}

struct AgentToolDefinition: Sendable {
  let name: String
  let description: String
  let schema: AutomationValue
  let effect: AgentToolEffect
}

/// What one call needs to know about its turn.
struct AgentToolContext: Sendable {
  let chatID: UUID
  let turnNumber: Int
  /// Every change of the turn goes into this undo group: one Command-Z for the turn.
  let undoGroup: UUID
  /// The viewport the user last used when they sent the message.
  let viewportID: String?
  /// The turn's next render number.
  let nextRender: @Sendable () -> Int
  /// The scene as the turn began, for Before / After.
  let checkpointScene: @Sendable () -> RenderScene?
  /// The references of the turn's messages, for `ref_read`'s "what changed since".
  let sentReferences: [AgentReferenceSnapshot]
  /// Called before a shader file is first written in this turn, with its old text.
  let willEditShader: @Sendable (_ file: String, _ oldText: String) -> Void
}

/// The result of one call: MCP content for the agent, plus what the chat shows.
struct AgentToolOutcome: Sendable {
  var content: [AutomationValue]
  var isError = false
  var summary: String?
  var touched: [AgentReference] = []
  var render: (png: Data, before: Data?, title: String, camera: AutomationValue, index: Int)?
  var diff: (file: String, old: String, new: String)?
  var plan: [AgentPlanStep]?
  var proposal: AgentPlanProposal?

  static func text(_ text: String, isError: Bool = false) -> Self {
    Self(content: [["type": "text", "text": .string(text)]], isError: isError)
  }

  static func json(_ value: AutomationValue) -> Self {
    .text(AgentPrompts.encode(value) ?? "{}")
  }

  /// The result as the chat records it (text only, at most 4 KB).
  var recordText: String {
    let text = content.compactMap { $0["type"].string == "text" ? $0["text"].string : nil }.joined(separator: "\n")
    return text.count > 4_096 ? String(text.prefix(4_095)) + "…" : text
  }
}

/// The renderer tools the agent calls. Runs on the main actor; scene changes go through
/// `SceneDocument` under the turn's undo group, cameras through `RendererCameras`.
@MainActor
final class AgentToolHost {
  let document: SceneDocument
  let cameras: RendererCameras
  let store: AgentChatStore
  /// The live app graph the graph_* tools query.
  let graph: AppGraphSession
  /// Renders a scene from a camera to a 640 × 400 PNG. Injectable for tests.
  var renderPNG: @Sendable (RenderScene, AutomationValue) async throws -> Data = AgentScenePreview.render
  /// Folders the agent may open and save scenes in: the document's and those the user chose.
  var allowedFolders: () -> [URL] = { RendererFiles.allowedFolders }
  /// Shader texts as they were when the app first read them: what `shader_revert` to launch restores.
  private var launchShaders: [String: String] = [:]

  init(document: SceneDocument = .shared, cameras: RendererCameras = .shared, store: AgentChatStore = .shared,
       graph: AppGraphSession? = nil) {
    self.document = document
    self.cameras = cameras
    self.store = store
    self.graph = graph ?? (document === SceneDocument.shared && store === AgentChatStore.shared
      ? RendererGraph.shared : RendererGraph.make(document: document, cameras: cameras, store: store))
  }

  // MARK: - Definitions

  nonisolated static func definition(_ name: String) -> AgentToolDefinition? { definitions.first { $0.name == name } }
  nonisolated static var names: [String] { definitions.map(\.name) }

  nonisolated static var mcpTools: [AutomationValue] {
    definitions.map { ["name": .string($0.name), "description": .string($0.description), "inputSchema": $0.schema] }
  }

  nonisolated private static let string: AutomationValue = ["type": "string"]
  nonisolated private static let number: AutomationValue = ["type": "number"]
  nonisolated private static let boolean: AutomationValue = ["type": "boolean"]
  nonisolated private static let vector: AutomationValue = ["type": "array", "items": ["type": "number"], "minItems": 3, "maxItems": 3]
  nonisolated private static let ids: AutomationValue = ["type": "array", "items": ["type": "string"]]

  nonisolated private static func object(_ properties: [String: AutomationValue], required: [String] = []) -> AutomationValue {
    ["type": "object", "properties": .object(properties), "required": .array(required.map { .string($0) }),
     "additionalProperties": false]
  }

  nonisolated private static var materialFields: [String: AutomationValue] {
    ["name": string, "position": vector, "rotation": vector, "scale": vector, "baseColor": vector,
     "roughness": number, "metallic": number, "emission": vector, "emissionStrength": number]
  }

  nonisolated private static var lightFields: [String: AutomationValue] {
    ["kind": ["type": "string", "enum": ["directional", "point", "spot"]], "name": string, "direction": vector,
     "position": vector, "color": vector, "intensity": number, "range": number, "spotAngle": number,
     "castsShadows": boolean]
  }

  nonisolated static let definitions: [AgentToolDefinition] = [
    .init(name: "graph_query",
          description: "Search the live app graph — the scene's objects, materials, lights, selection, viewports and cameras, shader files and errors, this chat's turns, tool calls, renders and views, the windows, dock panels and their controls, and frame stats — by words or an mg:// id. Returns the best matches and their neighbours within depth links as NODE / EDGE lines with full mg:// ids, cut at budget tokens. kinds limits the matches (object, material, light, viewport, shader, turn, tool, render, panel, element, window, perf…).",
          schema: object(["query": string, "depth": ["type": "integer", "minimum": 1, "maximum": 3],
                          "budget": ["type": "integer", "minimum": 300, "maximum": 6000],
                          "kinds": ["type": "array", "items": ["type": "string"]]], required: ["query"]),
          effect: .readOnly),
    .init(name: "graph_explain",
          description: "One item of the app graph (an mg:// id, or words naming it) with all its attributes and every link it has, by relation.",
          schema: object(["id": string], required: ["id"]), effect: .readOnly),
    .init(name: "graph_path",
          description: "How two items of the app graph are connected: the shortest chain of links between them (mg:// ids or words).",
          schema: object(["from": string, "to": string], required: ["from", "to"]), effect: .readOnly),
    .init(name: "graph_report",
          description: "An overview of the app graph: counts by kind, the summary lines, the most connected items, groups, the items that tie groups together, and what changed since your last turn (since: last_turn, the default) or since this turn began (turn_start).",
          schema: object(["since": ["type": "string", "enum": ["last_turn", "turn_start"]],
                          "budget": ["type": "integer", "minimum": 300, "maximum": 6000]]), effect: .readOnly),
    .init(name: "scene_inspect",
          description: "The live scene: objects (id, name, shape, transform, material), lights, the global shadows switch, the user's current selection, the document revision, and the mounted viewports with their cameras. Pass ids to list only those objects.",
          schema: object(["ids": ids]), effect: .readOnly),
    .init(name: "select", description: "Select objects in the editor (replaces the selection; [] clears it). Not an undoable change.",
          schema: object(["ids": ids], required: ["ids"]), effect: .readOnly),
    .init(name: "add_objects",
          description: "Add 1–64 objects. Each needs shape (cube, sphere, plane); optional name, position, rotation (degrees), scale, baseColor (sRGB 0…1), roughness, metallic, emission, emissionStrength. New non-plane objects default to resting on y = 0.5. Returns their ids.",
          schema: object(["objects": ["type": "array", "minItems": 1, "maxItems": 64, "items": object(
            materialFields.merging(["shape": ["type": "string", "enum": ["cube", "sphere", "plane"]]]) { $1 }, required: ["shape"])]],
                         required: ["objects"]), effect: .scene),
    .init(name: "update_objects",
          description: "Change 1–256 objects at once: each update has id and any of name, position, rotation, scale, baseColor, roughness, metallic, emission, emissionStrength. All or nothing: one invalid update rejects the call.",
          schema: object(["updates": ["type": "array", "minItems": 1, "maxItems": 256,
                                      "items": object(materialFields.merging(["id": string]) { $1 }, required: ["id"])]],
                         required: ["updates"]), effect: .scene),
    .init(name: "delete_objects", description: "Delete objects by id.",
          schema: object(["ids": ids], required: ["ids"]), effect: .scene),
    .init(name: "duplicate_objects", description: "Duplicate objects by id; each copy moves by offset (default [0.5, 0, 0]). Returns the new ids.",
          schema: object(["ids": ids, "offset": vector], required: ["ids"]), effect: .scene),
    .init(name: "add_light",
          description: "Add a light (at most 8). kind is directional (direction toward the light), point (position, range) or spot (position, direction it shines, spotAngle half-angle in degrees). Optional color, intensity (directional ≈1, point/spot ≈20), castsShadows.",
          schema: object(lightFields, required: ["kind"]), effect: .scene),
    .init(name: "update_light", description: "Change a light by id: any light field, including kind.",
          schema: object(lightFields.merging(["id": string]) { $1 }, required: ["id"]), effect: .scene),
    .init(name: "remove_light", description: "Remove a light by id.",
          schema: object(["id": string], required: ["id"]), effect: .scene),
    .init(name: "set_shadows", description: "Turn ray-traced shadows on or off for every light.",
          schema: object(["enabled": boolean], required: ["enabled"]), effect: .scene),
    .init(name: "camera_inspect", description: "A viewport's camera: target, distance, yaw, pitch (radians), eye position. Defaults to the viewport the user last used.",
          schema: object(["viewportID": string]), effect: .readOnly),
    .init(name: "camera_set",
          description: "Move a viewport's camera: any of target, distance (0.05…10000), yaw, pitch (±π/2) — or view, an mg://view/<turn>/<n> URI to return to a saved view.",
          schema: object(["viewportID": string, "target": vector, "distance": number, "yaw": number, "pitch": number, "view": string]),
          effect: .view),
    .init(name: "camera_frame",
          description: "Frame objects in a viewport: target is \"scene\", \"selection\", or an array of object ids. Optional distance, yaw, pitch override the result.",
          schema: object(["viewportID": string, "target": ["anyOf": [["type": "string", "enum": ["scene", "selection"]], ids]],
                          "distance": number, "yaw": number, "pitch": number], required: ["target"]), effect: .view),
    .init(name: "render_view",
          description: "Render the scene offscreen (640 × 400) and return the image; the user sees it in the chat. view: primary (the viewport's camera, default), right, rear, top or front (orbits around its target), or give camera {target, distance, yaw, pitch}. shading: lit (default), unlit, normals, wireframe or clay: clay and normals show form without materials. Does not move the viewport. Returns mg://render and mg://view URIs for it.",
          schema: object(["viewportID": string, "view": ["type": "string", "enum": ["primary", "right", "rear", "top", "front"]],
                          "camera": object(["target": vector, "distance": number, "yaw": number, "pitch": number]),
                          "shading": ["type": "string", "enum": ["lit", "unlit", "normals", "wireframe", "clay"]],
                          "title": string]), effect: .readOnly),
    .init(name: "ref_read",
          description: "Read what an mg:// reference names now: objects and lights with changedSinceSend relative to the user's message, renders and images as images, turns and tool results in full, shader line ranges as text.",
          schema: object(["uri": string], required: ["uri"]), effect: .readOnly),
    .init(name: "update_plan",
          description: "Show or update your plan in the chat: 3–7 short steps, each pending, in_progress or completed. Send the whole list each time.",
          schema: object(["items": ["type": "array", "items": object(["text": string, "status": ["type": "string", "enum": ["pending", "in_progress", "completed"]]], required: ["text", "status"])]],
                         required: ["items"]), effect: .readOnly),
    .init(name: "propose_plan",
          description: "Plan mode only: present your plan (summary and steps) for the user to approve, then end your turn. The user runs it with one click.",
          schema: object(["summary": string, "steps": ["type": "array", "items": string, "minItems": 1]], required: ["summary", "steps"]),
          effect: .readOnly),
    .init(name: "scene_save", description: "Save the scene to its file. Fails for an untitled scene; use scene_save_as.",
          schema: object([:]), effect: .files),
    .init(name: "scene_save_as",
          description: "Save the scene as a .json file. The path must be absolute and inside a folder the user already opened or saved a scene in.",
          schema: object(["path": string], required: ["path"]), effect: .files),
    .init(name: "scene_open",
          description: "Open a scene file (absolute path, inside a folder the user already opened or saved a scene in). Refused while the current scene has unsaved changes.",
          schema: object(["path": string], required: ["path"]), effect: .files),
    .init(name: "shader_list", description: "The renderer's Metal shader files with their line counts. Scene.metal shades the viewport.",
          schema: object([:]), effect: .readOnly),
    .init(name: "shader_read", description: "Read a shader file with line numbers, optionally lines startLine…endLine (at most 400 lines per call).",
          schema: object(["file": string, "startLine": ["type": "integer"], "endLine": ["type": "integer"]], required: ["file"]),
          effect: .readOnly),
    .init(name: "shader_edit",
          description: "Edit Scene.metal: replace old_string (must occur exactly once unless replace_all) with new_string. The result is compiled first; only if it compiles is it saved and hot-reloaded into every viewport. Otherwise nothing changes and you get the compiler errors.",
          schema: object(["file": string, "old_string": string, "new_string": string, "replace_all": boolean],
                         required: ["file", "old_string", "new_string"]), effect: .files),
    .init(name: "shader_revert",
          description: "Restore a shader file to how it was when this turn started (to: turn_start) or when the app launched (to: launch), and reload it.",
          schema: object(["file": string, "to": ["type": "string", "enum": ["turn_start", "launch"]]], required: ["file", "to"]),
          effect: .files),
  ]

  // MARK: - Summaries

  /// A one-line description of a call for its card, before it runs.
  func summary(_ name: String, _ a: AutomationValue) -> String {
    let state = document.snapshot
    func objectName(_ id: AutomationValue) -> String {
      guard let uuid = id.string.flatMap(UUID.init(uuidString:)) else { return id.string ?? "?" }
      return state.scene.objects.first { $0.id == uuid }?.name ?? state.scene.lights.first { $0.id == uuid }?.name ?? "deleted item"
    }
    func list(_ values: [AutomationValue]?) -> String {
      let names = (values ?? []).prefix(4).map(objectName)
      let extra = (values?.count ?? 0) > 4 ? " +\((values?.count ?? 0) - 4)" : ""
      return names.joined(separator: ", ") + extra
    }
    switch name {
    case "scene_inspect": return a["ids"].array.map { "\($0.count) objects" } ?? "whole scene"
    case "select": return a["ids"].array?.isEmpty == false ? list(a["ids"].array) : "clear selection"
    case "add_objects":
      let objects = a["objects"].array ?? []
      return objects.prefix(3).map { $0["name"].string ?? $0["shape"].string ?? "object" }.joined(separator: ", ")
        + (objects.count > 3 ? " +\(objects.count - 3)" : "")
    case "update_objects":
      let updates = a["updates"].array ?? []
      let fields = Set(updates.flatMap { ($0.object ?? [:]).keys.filter { $0 != "id" } }).sorted()
      return list(updates.map { $0["id"] }) + (fields.isEmpty ? "" : " → " + fields.joined(separator: ", "))
    case "delete_objects", "duplicate_objects": return list(a["ids"].array)
    case "add_light": return (a["name"].string ?? a["kind"].string ?? "light")
    case "update_light", "remove_light": return objectName(a["id"])
    case "set_shadows": return a["enabled"].bool == false ? "off" : "on"
    case "camera_inspect": return a["viewportID"].string ?? "current viewport"
    case "camera_set": return a["view"].string ?? "move camera"
    case "camera_frame":
      if let target = a["target"].string { return target }
      return list(a["target"].array)
    case "render_view": return a["title"].string ?? a["view"].string ?? (a["camera"] != .null ? "custom camera" : "primary view")
    case "ref_read": return a["uri"].string ?? ""
    case "graph_query": return a["query"].string.map { String($0.prefix(80)) } ?? ""
    case "graph_explain": return a["id"].string ?? ""
    case "graph_path": return "\(a["from"].string ?? "?") → \(a["to"].string ?? "?")"
    case "graph_report": return a["since"].string == "turn_start" ? "since turn start" : "overview"
    case "update_plan": return "\(a["items"].array?.count ?? 0) steps"
    case "propose_plan": return a["summary"].string.map { String($0.prefix(80)) } ?? "plan"
    case "scene_save": return document.url?.lastPathComponent ?? "untitled"
    case "scene_save_as", "scene_open": return a["path"].string.map { ($0 as NSString).lastPathComponent } ?? ""
    case "shader_read":
      let file = a["file"].string ?? ""
      if let start = a["startLine"].number { return "\(file):\(Int(start))-\(Int(a["endLine"].number ?? start + 400))" }
      return file
    case "shader_edit", "shader_revert": return a["file"].string ?? ""
    default: return ""
    }
  }

  // MARK: - Calls

  func call(_ name: String, arguments a: AutomationValue, context: AgentToolContext) async -> AgentToolOutcome {
    do {
      guard a == .null || a.object != nil else { throw RendererAutomation.invalid("Arguments must be an object.") }
      switch name {
      case "scene_inspect": return try inspect(a)
      case "select": return try select(a)
      case "add_objects": return try addObjects(a, context)
      case "update_objects": return try updateObjects(a, context)
      case "delete_objects": return try deleteObjects(a, context)
      case "duplicate_objects": return try duplicateObjects(a, context)
      case "add_light", "update_light", "remove_light", "set_shadows": return try lights(name, a, context)
      case "camera_inspect": return try .json(cameraSnapshot(viewport(a, context)))
      case "camera_set", "camera_frame": return try moveCamera(name, a, context)
      case "render_view": return try await render(a, context)
      case "ref_read": return try await readReference(a, context)
      case "graph_query", "graph_explain", "graph_path", "graph_report": return try await graphTool(name, a, context)
      case "update_plan": return try updatePlan(a)
      case "propose_plan": return try proposePlan(a)
      case "scene_save", "scene_save_as", "scene_open": return try files(name, a)
      case "shader_list": return shaderList()
      case "shader_read": return try shaderRead(a)
      case "shader_edit": return try shaderEdit(a, context)
      case "shader_revert": return try shaderRevert(a, context)
      default: throw AutomationError("unknown_tool", "Unknown tool \(name).")
      }
    } catch {
      let message = (error as? AutomationError)?.message ?? error.localizedDescription
      return .text(message, isError: true)
    }
  }

  // MARK: Graph

  private func graphTool(_ name: String, _ a: AutomationValue, _ context: AgentToolContext) async throws -> AgentToolOutcome {
    func integer(_ key: String, _ range: ClosedRange<Int>) throws -> Int? {
      guard a[key] != .null else { return nil }
      guard let value = a[key].number, value.isFinite, range.contains(Int(value)) else {
        throw RendererAutomation.invalid("\(key) must be an integer in \(range.lowerBound)…\(range.upperBound).")
      }
      return Int(value)
    }
    switch name {
    case "graph_query":
      guard let query = a["query"].string, !query.trimmingCharacters(in: .whitespaces).isEmpty else {
        throw RendererAutomation.invalid("query must be a non-empty string.")
      }
      let kinds = Set((a["kinds"].array ?? []).compactMap(\.string))
      let result = await graph.query(query, depth: try integer("depth", 1...3) ?? 2, budget: try integer("budget", 300...6000) ?? 1500,
                                     kinds: kinds)
      return .text(result.text)
    case "graph_explain":
      guard let id = a["id"].string, !id.isEmpty else { throw RendererAutomation.invalid("id must be a string.") }
      return .text(await graph.explain(id).text)
    case "graph_path":
      guard let from = a["from"].string, let to = a["to"].string else { throw RendererAutomation.invalid("from and to must be strings.") }
      return .text(await graph.path(from: from, to: to).text)
    default:
      let start = a["since"].string == "turn_start"
      let key = start ? RendererGraph.startKey(context.chatID) : RendererGraph.endKey(context.chatID)
      let text = await graph.report(since: key, label: start ? "this turn began" : "your last turn",
                                    budget: try integer("budget", 300...6000) ?? 1500)
      return .text(text)
    }
  }

  // MARK: Scene

  private func inspect(_ a: AutomationValue) throws -> AgentToolOutcome {
    let capture = document.capture
    let state = capture.state
    var objects = state.scene.objects
    if let filter = a["ids"].array {
      let wanted = Set(try filter.map { try RendererAutomation.requiredUUID($0, field: "ids") })
      objects = objects.filter { wanted.contains($0.id) }
    }
    let viewports: [AutomationValue] = cameras.ids.compactMap { id in
      guard var snapshot = cameras.snapshot(id: id)?.object else { return nil }
      snapshot.removeValue(forKey: "registrationID")
      snapshot.removeValue(forKey: "cameraRevision")
      snapshot["uri"] = .string(AgentReference.viewport(id).uri)
      return .object(snapshot)
    }
    let value: AutomationValue = [
      "documentID": .string(capture.documentID.uuidString), "revision": .number(Double(capture.revision)),
      "file": capture.url.map { .string($0.path) } ?? .null, "edited": .bool(capture.isEdited),
      "objects": .array(objects.map(Self.objectValue)),
      "lights": .array(state.scene.lights.map(Self.lightValue)),
      "shadowsEnabled": .bool(state.scene.shadowsEnabled),
      "selectedIDs": .array(state.selectedIDs.map { .string($0.uuidString) }),
      "viewports": .array(viewports),
    ]
    return .json(value)
  }

  nonisolated static func objectValue(_ object: SceneObject) -> AutomationValue {
    var value = RendererAutomation.objectValue(object).object ?? [:]
    value["uri"] = .string(AgentReference.object(object.id).uri)
    return .object(value)
  }

  nonisolated static func lightValue(_ light: SceneLight) -> AutomationValue {
    var value = RendererAutomation.lightValue(light).object ?? [:]
    value["uri"] = .string(AgentReference.light(light.id).uri)
    return .object(value)
  }

  private func select(_ a: AutomationValue) throws -> AgentToolOutcome {
    guard let values = a["ids"].array else { throw RendererAutomation.invalid("ids must be an array.") }
    let ids = try values.map { try RendererAutomation.requiredUUID($0, field: "ids") }
    if ids.isEmpty { document.select(nil) } else { try document.select(ids: ids) }
    return .text(ids.isEmpty ? "Selection cleared." : "Selected \(ids.count) object\(ids.count == 1 ? "" : "s").")
  }

  /// Applies a validated change to the scene in the turn's undo group and reports the revision.
  private func change(_ context: AgentToolContext, _ body: (inout SceneDocument.State) throws -> Void) throws -> Int {
    try document.agentEdit(group: context.undoGroup, body)
    return document.capture.revision
  }

  private func addObjects(_ a: AutomationValue, _ context: AgentToolContext) throws -> AgentToolOutcome {
    guard let specs = a["objects"].array, (1...64).contains(specs.count) else {
      throw RendererAutomation.invalid("objects must be an array of 1 to 64 objects.")
    }
    var created: [SceneObject] = []
    let revision = try change(context) { state in
      var names = Set(state.scene.objects.map(\.name))
      for spec in specs {
        var fields = spec.object ?? [:]
        if let color = fields.removeValue(forKey: "baseColor") { fields["baseColor"] = color }
        var object = try RendererAutomation.makeObject(arguments: .object(fields))
        if fields["name"] == nil { object.name = SceneDocument.uniqueName(object.name, among: names) }
        names.insert(object.name)
        created.append(object)
      }
      state.scene.objects += created
    }
    var outcome = AgentToolOutcome.json(["revision": .number(Double(revision)),
                                         "created": .array(created.map(Self.objectValue))])
    outcome.touched = created.map { .object($0.id) }
    outcome.summary = created.prefix(3).map(\.name).joined(separator: ", ") + (created.count > 3 ? " +\(created.count - 3)" : "")
    return outcome
  }

  private func updateObjects(_ a: AutomationValue, _ context: AgentToolContext) throws -> AgentToolOutcome {
    guard let updates = a["updates"].array, (1...256).contains(updates.count) else {
      throw RendererAutomation.invalid("updates must be an array of 1 to 256 updates.")
    }
    var touched: [UUID] = []
    var results: [AutomationValue] = []
    let revision = try change(context) { state in
      for (position, update) in updates.enumerated() {
        do {
          let id = try RendererAutomation.requiredUUID(update["id"], field: "id")
          guard let index = state.scene.objects.firstIndex(where: { $0.id == id }) else {
            throw AutomationError("object_not_found", "No object has id \(id.uuidString).")
          }
          var fields = update.object ?? [:]
          fields.removeValue(forKey: "id")
          var candidate = state.scene.objects[index]
          try RendererAutomation.update(&candidate, arguments: .object(fields))
          state.scene.objects[index] = candidate
          touched.append(id)
          results.append(Self.objectValue(candidate))
        } catch let error as AutomationError {
          throw AutomationError(error.code, "Update \(position + 1): \(error.message) Nothing was changed.")
        }
      }
    }
    var outcome = AgentToolOutcome.json(["revision": .number(Double(revision)), "updated": .array(results)])
    outcome.touched = touched.map { .object($0) }
    return outcome
  }

  private func deleteObjects(_ a: AutomationValue, _ context: AgentToolContext) throws -> AgentToolOutcome {
    guard let values = a["ids"].array, !values.isEmpty else { throw RendererAutomation.invalid("ids must list at least one object.") }
    let ids = try values.map { try RendererAutomation.requiredUUID($0, field: "ids") }
    var names: [String] = []
    let revision = try change(context) { state in
      for id in ids {
        guard let object = state.scene.objects.first(where: { $0.id == id }) else {
          throw AutomationError("object_not_found", "No object has id \(id.uuidString). Nothing was deleted.")
        }
        names.append(object.name)
      }
      let doomed = Set(ids)
      state.scene.objects.removeAll { doomed.contains($0.id) }
      state.removeMissingSelection()
    }
    var outcome = AgentToolOutcome.json(["revision": .number(Double(revision)), "deleted": .array(names.map { .string($0) })])
    outcome.touched = ids.map { .object($0) }
    outcome.summary = names.prefix(4).joined(separator: ", ") + (names.count > 4 ? " +\(names.count - 4)" : "")
    return outcome
  }

  private func duplicateObjects(_ a: AutomationValue, _ context: AgentToolContext) throws -> AgentToolOutcome {
    guard let values = a["ids"].array, !values.isEmpty else { throw RendererAutomation.invalid("ids must list at least one object.") }
    let ids = try values.map { try RendererAutomation.requiredUUID($0, field: "ids") }
    let offset = a["offset"] == .null ? SIMD3<Float>(0.5, 0, 0) : try RendererAutomation.vector(a["offset"], field: "offset")
    var copies: [SceneObject] = []
    let revision = try change(context) { state in
      var names = Set(state.scene.objects.map(\.name))
      for id in ids {
        guard var copy = state.scene.objects.first(where: { $0.id == id }) else {
          throw AutomationError("object_not_found", "No object has id \(id.uuidString). Nothing was duplicated.")
        }
        copy.id = UUID()
        copy.name = SceneDocument.uniqueName(copy.name + " Copy", among: names)
        names.insert(copy.name)
        copy.transform.position += offset
        copies.append(copy)
      }
      state.scene.objects += copies
    }
    var outcome = AgentToolOutcome.json(["revision": .number(Double(revision)), "created": .array(copies.map(Self.objectValue))])
    outcome.touched = copies.map { .object($0.id) }
    return outcome
  }

  private func lights(_ name: String, _ a: AutomationValue, _ context: AgentToolContext) throws -> AgentToolOutcome {
    var touched: [AgentReference] = []
    var result: AutomationValue = .null
    var fields = a.object ?? [:]
    let revision = try change(context) { state in
      switch name {
      case "add_light":
        guard state.scene.lights.count < RenderScene.maxLights else {
          throw RendererAutomation.invalid("A scene holds at most \(RenderScene.maxLights) lights.")
        }
        var light = try RendererAutomation.makeLight(arguments: a)
        if fields["name"] == nil { light.name = SceneDocument.uniqueName(light.name, among: Set(state.scene.lights.map(\.name))) }
        state.scene.lights.append(light)
        touched = [.light(light.id)]
        result = Self.lightValue(light)
      case "update_light", "remove_light":
        let id = try RendererAutomation.requiredUUID(a["id"], field: "id")
        guard let index = state.scene.lights.firstIndex(where: { $0.id == id }) else {
          throw AutomationError("light_not_found", "No light has id \(id.uuidString).")
        }
        touched = [.light(id)]
        if name == "remove_light" {
          result = ["removed": .string(state.scene.lights[index].name)]
          state.scene.lights.remove(at: index)
        } else {
          fields.removeValue(forKey: "id")
          var candidate = state.scene.lights[index]
          try RendererAutomation.updateLight(&candidate, arguments: .object(fields))
          state.scene.lights[index] = candidate
          result = Self.lightValue(candidate)
        }
      default:
        state.scene.shadowsEnabled = try RendererAutomation.shadowsEnabled(a)
        result = ["shadowsEnabled": .bool(state.scene.shadowsEnabled)]
      }
    }
    var outcome = AgentToolOutcome.json(["revision": .number(Double(revision)), "result": result])
    outcome.touched = touched
    return outcome
  }

  // MARK: Cameras

  private func viewport(_ a: AutomationValue, _ context: AgentToolContext) throws -> String {
    let mounted = cameras.ids
    if let requested = a["viewportID"].string {
      guard mounted.contains(requested) else {
        throw AutomationError("viewport_not_found", "No open viewport has id \(requested). Open viewports: \(mounted.joined(separator: ", ")).")
      }
      return requested
    }
    if let id = context.viewportID, mounted.contains(id) { return id }
    if let active = cameras.contextSnapshot["viewportID"].string { return active }
    guard let first = mounted.first else { throw AutomationError("viewport_unavailable", "No viewport is open.") }
    return first
  }

  private func cameraSnapshot(_ id: String) throws -> AutomationValue {
    guard var snapshot = cameras.snapshot(id: id)?.object else {
      throw AutomationError("viewport_unavailable", "The viewport closed.")
    }
    snapshot.removeValue(forKey: "registrationID")
    snapshot.removeValue(forKey: "cameraRevision")
    snapshot["uri"] = .string(AgentReference.viewport(id).uri)
    return .object(snapshot)
  }

  private func moveCamera(_ name: String, _ a: AutomationValue, _ context: AgentToolContext) throws -> AgentToolOutcome {
    let id = try viewport(a, context)
    guard let current = cameras.snapshot(id: id), let camera = cameras.camera(id: id) else {
      throw AutomationError("viewport_unavailable", "The viewport closed.")
    }
    var operation: [String: AutomationValue] = ["op": "camera"]
    for key in ["target", "distance", "yaw", "pitch"] where a.object?[key] != nil { operation[key] = a[key] }
    var selectedIDs = document.snapshot.selectedIDs
    if name == "camera_set", let view = a["view"].string {
      guard let reference = AgentReference.parse(view), reference.kind == .view,
            let saved = savedView(reference, chat: context.chatID) else {
        throw RendererAutomation.invalid("view must be an mg://view/<turn>/<n> URI from a render in this chat.")
      }
      for key in ["target", "distance", "yaw", "pitch"] where operation[key] == nil { operation[key] = saved[key] }
    } else if name == "camera_frame" {
      switch a["target"] {
      case .string("scene"): operation["frame"] = "scene"
      case .string("selection"): operation["frame"] = "selection"
      case .array(let values):
        selectedIDs = try values.map { try RendererAutomation.requiredUUID($0, field: "target") }
        operation["frame"] = "selection"
      default: throw RendererAutomation.invalid("target must be \"scene\", \"selection\" or an array of object ids.")
      }
    }
    let next = try AgentCameraEdit.apply(.object(operation), to: camera, scene: document.snapshot.scene, selectedIDs: selectedIDs)
    _ = try cameras.compareAndSet(expected: current, camera: next)
    var outcome = try AgentToolOutcome.json(cameraSnapshot(id))
    outcome.touched = [.viewport(id)]
    return outcome
  }

  private func savedView(_ reference: AgentReference, chat: UUID) -> AutomationValue? {
    guard let turn = store.chat(chat)?.turn(reference.turn ?? 0),
          let render = turn.renders.first(where: { $0.index == reference.index }) else { return nil }
    return render.camera
  }

  // MARK: Rendering

  nonisolated private static let orbitViews: [String: (yaw: Float, pitch: Float?)] = [
    "right": (.pi / 2, nil), "rear": (.pi, 0.8), "top": (0, 1.45), "front": (0, 0.2),
  ]

  private func render(_ a: AutomationValue, _ context: AgentToolContext) async throws -> AgentToolOutcome {
    let id = try viewport(a, context)
    guard let base = cameras.camera(id: id) else { throw AutomationError("viewport_unavailable", "The viewport closed.") }
    var camera = base
    let viewName = a["view"].string ?? (a["camera"] == .null ? "primary" : "custom")
    if a["camera"] != .null {
      camera = try AgentCameraEdit.apply(.object((a["camera"].object ?? [:]).merging(["op": "camera"]) { $1 }),
                                         to: base, scene: document.snapshot.scene, selectedIDs: [])
    } else if let orbit = Self.orbitViews[viewName] {
      let pitch = orbit.pitch.map { viewName == "rear" ? max(base.pitch, $0) : $0 } ?? base.pitch
      camera = OrbitCamera(target: base.target, distance: base.distance,
                           yaw: viewName == "top" || viewName == "front" ? base.yaw : base.yaw + orbit.yaw, pitch: pitch)
    }
    var shading = SceneShading.lit
    if a.object?["shading"] != nil { shading = try RendererAutomation.shading(a["shading"]) }
    let cameraValue: AutomationValue = ["target": RendererAutomation.value(camera.target),
                                        "distance": .number(Double(camera.distance)),
                                        "yaw": .number(Double(camera.yaw)), "pitch": .number(Double(camera.pitch)),
                                        "projection": .string(camera.projection.rawValue),
                                        "shading": .string(shading.rawValue)]
    let scene = document.snapshot.scene
    let png = try await renderPNG(scene, cameraValue)
    // Before / After: the same view of the scene as the turn found it, once the turn changed it.
    var before: Data?
    if let original = context.checkpointScene(), original != scene {
      before = try? await renderPNG(original, cameraValue)
    }
    let index = context.nextRender()
    let title = a["title"].string ?? (viewName.prefix(1).uppercased() + viewName.dropFirst() + " view")
    let render = AgentReference.render(turn: context.turnNumber, index: index)
    let view = AgentReference.view(turn: context.turnNumber, index: index)
    var outcome = AgentToolOutcome(content: [
      ["type": "text", "text": .string("Rendered \(title) as \(render.uri) (camera saved as \(view.uri)).")],
      ["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"],
    ])
    outcome.render = (png, before, title, cameraValue, index)
    outcome.touched = [render]
    return outcome
  }

  // MARK: References

  private func readReference(_ a: AutomationValue, _ context: AgentToolContext) async throws -> AgentToolOutcome {
    guard let uri = a["uri"].string, let reference = AgentReference.parse(uri) else {
      // Graph-only items (panels, windows, controls, materials, frame stats) read as the graph explains them.
      if let uri = a["uri"].string, uri.hasPrefix("mg://"), await graph.current().node(uri) != nil {
        return .text(await graph.explain(uri).text)
      }
      throw RendererAutomation.invalid("uri must be an mg:// reference.")
    }
    let resolver = AgentReferenceResolver(document: document, cameras: cameras, store: store)
    let sent = context.sentReferences.last { $0.reference == reference }
    let read = try await resolver.read(reference, chat: context.chatID, sent: sent?.snapshot)
    var content: [AutomationValue] = [["type": "text", "text": .string(AgentPrompts.encode(read.value) ?? "{}")]]
    for image in read.images {
      content.append(["type": "image", "data": .string(image.base64EncodedString()), "mimeType": "image/png"])
    }
    return AgentToolOutcome(content: content)
  }

  // MARK: Plans

  private func updatePlan(_ a: AutomationValue) throws -> AgentToolOutcome {
    guard let items = a["items"].array, items.count <= 20 else { throw RendererAutomation.invalid("items must be an array of at most 20 steps.") }
    let steps = try items.map { item -> AgentPlanStep in
      guard let text = item["text"].string, !text.isEmpty,
            let status = item["status"].string.flatMap(AgentPlanStep.Status.init(rawValue:)) else {
        throw RendererAutomation.invalid("Each step needs text and a status of pending, in_progress or completed.")
      }
      return AgentPlanStep(text: String(text.prefix(200)), status: status)
    }
    var outcome = AgentToolOutcome.text("Plan updated.")
    outcome.plan = steps
    outcome.summary = "\(steps.filter { $0.status == .completed }.count) of \(steps.count) done"
    return outcome
  }

  private func proposePlan(_ a: AutomationValue) throws -> AgentToolOutcome {
    guard let summary = a["summary"].string, let steps = a["steps"].array?.compactMap(\.string), !steps.isEmpty else {
      throw RendererAutomation.invalid("propose_plan needs a summary and at least one step.")
    }
    var outcome = AgentToolOutcome.text("The plan is shown to the user with a Run Plan button. End your turn now; the user will approve or reply.")
    outcome.proposal = AgentPlanProposal(summary: summary, steps: steps.map { String($0.prefix(300)) })
    outcome.plan = steps.map { AgentPlanStep(text: String($0.prefix(200)), status: .pending) }
    return outcome
  }

  // MARK: Scene files

  private func files(_ name: String, _ a: AutomationValue) throws -> AgentToolOutcome {
    if name == "scene_save" {
      guard let url = document.url else {
        throw AutomationError("untitled", "The scene has never been saved. Use scene_save_as with a path in an allowed folder, or ask the user to save it.")
      }
      try document.save(to: url)
      return .text("Saved \(url.lastPathComponent).")
    }
    guard let path = a["path"].string, path.hasPrefix("/"), !path.contains("\0"), path.hasSuffix(".json") else {
      throw RendererAutomation.invalid("path must be an absolute path to a .json scene file.")
    }
    let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
    let folders = allowedFolders().map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
    guard folders.contains(url.deletingLastPathComponent().path) else {
      let list = folders.isEmpty ? "none yet — ask the user to open or save a scene first" : folders.joined(separator: ", ")
      throw AutomationError("folder_not_allowed", "Scenes can only be opened or saved in folders the user chose: \(list).")
    }
    if name == "scene_open" {
      guard !document.isEdited else {
        throw AutomationError("unsaved_changes", "The current scene has unsaved changes. Ask the user to save or discard them first.")
      }
      try document.open(url)
      return .text("Opened \(url.lastPathComponent). Its objects have new ids; call scene_inspect.")
    }
    try document.save(to: url)
    return .text("Saved as \(url.path).")
  }

  // MARK: Shaders

  /// The current text of an allowed shader file, remembering its first-seen text.
  func shaderText(_ file: String) throws -> String {
    guard let url = AgentShaderFiles.url(file) else {
      throw AutomationError("shader_unavailable", AgentShaderFiles.directory == nil
        ? "Shader sources are available only in Debug builds run from the source tree."
        : "Unknown shader \(file). Files: \(AgentShaderFiles.names.joined(separator: ", ")).")
    }
    let text = try String(contentsOf: url, encoding: .utf8)
    if launchShaders[file] == nil { launchShaders[file] = text }
    return text
  }

  private func shaderList() -> AgentToolOutcome {
    let files: [AutomationValue] = AgentShaderFiles.names.map { name in
      let lines = (try? shaderText(name))?.split(separator: "\n", omittingEmptySubsequences: false).count ?? 0
      return ["file": .string(name), "lines": .number(Double(lines)), "editable": .bool(name == "Scene.metal"),
              "uri": .string(AgentReference.shader(name).uri)]
    }
    if files.isEmpty { return .text("Shader sources are available only in Debug builds run from the source tree.", isError: true) }
    return .json(["files": .array(files)])
  }

  private func shaderRead(_ a: AutomationValue) throws -> AgentToolOutcome {
    guard let file = a["file"].string else { throw RendererAutomation.invalid("file is required.") }
    let lines = try shaderText(file).components(separatedBy: "\n")
    let start = max(1, Int(a["startLine"].number ?? 1))
    let end = min(lines.count, Int(a["endLine"].number ?? Double(start + 399)), start + 399)
    guard start <= end else { return .text("The file has \(lines.count) lines.") }
    let width = String(end).count
    let body = (start...end).map { number in
      String(repeating: " ", count: width - String(number).count) + "\(number)\t" + lines[number - 1]
    }.joined(separator: "\n")
    var outcome = AgentToolOutcome.text("\(file) lines \(start)-\(end) of \(lines.count):\n" + body)
    outcome.touched = []
    return outcome
  }

  private func shaderEdit(_ a: AutomationValue, _ context: AgentToolContext) throws -> AgentToolOutcome {
    guard let file = a["file"].string, let old = a["old_string"].string, let new = a["new_string"].string else {
      throw RendererAutomation.invalid("file, old_string and new_string are required.")
    }
    guard file == "Scene.metal" else { throw AutomationError("read_only", "Only Scene.metal can be edited; it is the shader the viewport uses.") }
    guard !old.isEmpty, old != new else { throw RendererAutomation.invalid("old_string must be non-empty and differ from new_string.") }
    let text = try shaderText(file)
    let count = text.components(separatedBy: old).count - 1
    guard count > 0 else { throw AutomationError("no_match", "old_string does not occur in \(file). Read the file again; it may have changed.") }
    guard count == 1 || a["replace_all"].bool == true else {
      throw AutomationError("ambiguous", "old_string occurs \(count) times. Include more surrounding text, or pass replace_all.")
    }
    let updated = a["replace_all"].bool == true ? text.replacingOccurrences(of: old, with: new)
      : text.replacingCharacters(in: text.range(of: old)!, with: new)
    try apply(shader: file, text: updated, previous: text, context)
    var outcome = AgentToolOutcome.text("Compiled, saved and reloaded \(file).")
    outcome.diff = (file, text, updated)
    if let range = Self.changedLines(old: text, new: updated) { outcome.touched = [.shader(file, lines: range)] }
    return outcome
  }

  private func shaderRevert(_ a: AutomationValue, _ context: AgentToolContext) throws -> AgentToolOutcome {
    guard let file = a["file"].string, file == "Scene.metal" else { throw AutomationError("read_only", "Only Scene.metal can be reverted.") }
    let current = try shaderText(file)
    let target: String
    switch a["to"].string {
    case "launch": target = launchShaders[file] ?? current
    case "turn_start":
      target = store.chat(context.chatID)?.turn(context.turnNumber)?.checkpoint?.shaders[file] ?? current
    default: throw RendererAutomation.invalid("to must be turn_start or launch.")
    }
    guard target != current else { return .text("\(file) already matches; nothing to revert.") }
    try apply(shader: file, text: target, previous: current, context)
    var outcome = AgentToolOutcome.text("Reverted and reloaded \(file).")
    outcome.diff = (file, current, target)
    return outcome
  }

  /// Compiles `text`; only if it compiles, writes it and makes every viewport use it.
  private func apply(shader file: String, text: String, previous: String, _ context: AgentToolContext) throws {
    guard let url = AgentShaderFiles.url(file), let device = MTLCreateSystemDefaultDevice() else {
      throw AutomationError("shader_unavailable", "Metal or the shader source is unavailable.")
    }
    do {
      try SceneShaderLibrary.shared.load(source: text, device: device)
      AgentShaderErrors.shared.set(file, nil)
    } catch {
      let message = (error as? SceneShaderError)?.message ?? error.localizedDescription
      let errors = Self.compileErrors(message)
      AgentShaderErrors.shared.set(file, errors)
      let listed = errors.enumerated().map { "\(AgentReference.shaderError(file, index: $0.offset + 1).uri): \($0.element)" }
      throw AutomationError("compile_failed", "The edit does not compile; nothing was saved.\n" + (listed.isEmpty ? message : listed.joined(separator: "\n")))
    }
    context.willEditShader(file, previous)
    try text.write(to: url, atomically: true, encoding: .utf8)
    AgentViewers.shared.shaderChanged()
  }

  nonisolated static func compileErrors(_ message: String) -> [String] {
    let lines = message.split(separator: "\n").map(String.init).filter { $0.contains("error:") }
    return Array((lines.isEmpty ? [message] : lines).prefix(20)).map { line in
      // "program_source:12:5: error: …" → "line 12:5: …"
      line.replacingOccurrences(of: #"^.*?program_source:(\d+):(\d+): error: "#, with: "line $1:$2: ", options: .regularExpression)
    }
  }

  nonisolated static func changedLines(old: String, new: String) -> ClosedRange<Int>? {
    let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
    var start = 0
    while start < min(a.count, b.count), a[start] == b[start] { start += 1 }
    var endA = a.count - 1, endB = b.count - 1
    while endA >= start, endB >= start, a[endA] == b[endB] { endA -= 1; endB -= 1 }
    guard start < b.count || endB >= start else { return nil }
    let last = max(start, endB)
    return (start + 1)...(min(last, b.count - 1) + 1)
  }
}

/// The compile errors of the last failed shader edit per file, `mg://shader/<file>/error/<n>`.
/// Read by chips on window threads, written by the tool host on the main actor.
final class AgentShaderErrors: @unchecked Sendable {
  static let shared = AgentShaderErrors()
  private let lock = NSLock()
  private var errors: [String: [String]] = [:]

  func errors(_ file: String) -> [String] { lock.withLock { errors[file] ?? [] } }
  /// Every file's errors, for the app graph.
  var all: [String: [String]] { lock.withLock { errors } }
  func set(_ file: String, _ value: [String]?) { lock.withLock { errors[file] = value } }
}
