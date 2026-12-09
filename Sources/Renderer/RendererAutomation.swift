import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering
import simd

/// App-owned commands use the same document and undo history as the visible editor.
enum RendererAutomation {
  @MainActor static var commands: [String: @MainActor (AutomationValue) async throws -> AutomationValue] {
    var commands: [String: @MainActor (AutomationValue) async throws -> AutomationValue] = [:]
    for name in ["inspect", "select", "add", "transform", "light", "shadows", "applyPatch", "undo", "redo", "save", "open", "duplicate", "delete", "addLight", "updateLight", "removeLight"] {
      commands["scene." + name] = { try perform(name, arguments: $0, document: .shared) }
    }
    for name in ["inspect", "set", "orbit", "look", "fly", "pan", "zoom", "frame"] {
      commands["camera." + name] = { try await RendererCameras.shared.perform(name, arguments: $0) }
    }
    commands["scene.new"] = { try newScene($0, document: .shared) }
    commands["scene.renameObject"] = { try perform("renameObject", arguments: $0, document: .shared) }
    for (command, name) in [("viewport.setShading", "setShading"), ("viewport.setProjection", "setProjection"),
                            ("viewport.setOverlays", "setOverlays"), ("view.snap", "snap")] {
      commands[command] = { try await RendererCameras.shared.perform(name, arguments: $0) }
    }
    return commands
  }

  static func perform(_ name: String, arguments a: AutomationValue, document: SceneDocument) throws -> AutomationValue {
    guard a == .null || a.object != nil else { throw invalid("Arguments must be an object.") }
    switch name {
    case "inspect": break
    case "select":
      if let ids = a.object?["ids"] {
        guard a.object?["id"] == nil, a.object?["extending"] == nil, let values = ids.array else {
          throw invalid("ids must be an array of UUID strings supplied without id or extending.")
        }
        try document.select(ids: values.map { try requiredUUID($0, field: "ids") })
      } else {
        var extending = false
        if let argument = a.object?["extending"] {
          guard let mode = argument.bool else { throw invalid("extending must be a boolean.") }
          extending = mode
        }
        let id = a["id"] == .null ? nil : try objectID(a, document)
        document.select(id, extending: extending)
      }
    case "applyPatch":
      try ScenePatch.validateKeys(a, allowing: ["documentID", "expectedRevision", "operations"])
      let id = try requiredUUID(a["documentID"], field: "documentID")
      guard let value = a["expectedRevision"].number, let revision = Int(exactly: value), revision >= 0 else {
        throw invalid("expectedRevision must be a nonnegative integer.")
      }
      guard let operations = a["operations"].array else { throw invalid("operations must be an array.") }
      try document.applyPatch(operations, documentID: id, expectedRevision: revision)
    case "add":
      // The menu's path (`SceneDocument.add`: unique name, selected); the arguments are checked first.
      let template = try makeObject(arguments: a)
      let named = a.object?["name"] != nil
      document.add(template.shape) { object in
        object.transform = template.transform
        object.material = template.material
        if named { object.name = template.name }
      }
    case "transform":
      let id = try objectID(a, document)
      let group = try optionalUUID(a["group"], field: "group")
      var failure: Error?
      document.editObject(id, group: group) { object in
        var candidate = object
        do { try update(&candidate, arguments: a); object = candidate }
        catch { failure = error }
      }
      if let failure { throw failure }
    case "light":
      let direction = try lightDirection(a)
      document.edit { $0.scene.lightDirection = direction }
    case "shadows":
      let enabled = try shadowsEnabled(a)
      document.edit { $0.scene.shadowsEnabled = enabled }
    case "addLight":
      let id = try optionalUUID(a["id"], field: "id") ?? UUID()
      let light = try makeLight(arguments: a, id: id)
      var failure: Error?
      document.edit { state in
        guard !state.scene.lights.contains(where: { $0.id == id }) else {
          failure = invalid("id must be unique within the scene.")
          return
        }
        guard state.scene.lights.count < RenderScene.maxLights else {
          failure = invalid("A scene holds at most 8 lights.")
          return
        }
        state.scene.lights.append(light)
      }
      if let failure { throw failure }
    case "updateLight":
      let id = try requiredUUID(a["id"], field: "id")
      let group = try optionalUUID(a["group"], field: "group")
      var failure: Error?
      document.edit(group: group) { state in
        guard let index = state.scene.lights.firstIndex(where: { $0.id == id }) else {
          failure = AutomationError("light_not_found", "Choose an existing light id.")
          return
        }
        var candidate = state.scene.lights[index]
        do { try updateLight(&candidate, arguments: a); state.scene.lights[index] = candidate }
        catch { failure = error }
      }
      if let failure { throw failure }
    case "removeLight":
      let id = try requiredUUID(a["id"], field: "id")
      var found = false
      document.edit { state in
        found = state.scene.lights.contains { $0.id == id }
        state.scene.lights.removeAll { $0.id == id }
      }
      if !found { throw AutomationError("light_not_found", "Choose an existing light id.") }
    case "renameObject":
      let id = try objectID(a, document)
      guard let name = a["name"].string, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw invalid("name must be a nonempty string.")
      }
      document.renameObject(id, to: name)
    case "undo": document.undo()
    case "redo": document.redo()
    case "duplicate": document.duplicate()
    case "delete": document.delete()
    case "save": try document.save(to: fileURL(a))
    case "open": try document.open(fileURL(a))
    default: throw AutomationError("unknown_command", "Unknown Renderer command: \(name).")
    }
    return inspect(document)
  }

  /// File > New Scene. The menu asks about unsaved changes in a modal; a command cannot, so it
  /// refuses with `unsaved_changes` unless `discard` is true (or `save` first).
  @MainActor static func newScene(_ a: AutomationValue, document: SceneDocument) throws -> AutomationValue {
    guard a == .null || a.object != nil else { throw invalid("Arguments must be an object.") }
    var discard = false
    if let argument = a.object?["discard"] {
      guard let flag = argument.bool else { throw invalid("discard must be a boolean.") }
      discard = flag
    }
    if document.isEdited, !discard {
      throw AutomationError("unsaved_changes", "The scene has unsaved changes: scene.save first, or pass discard: true.")
    }
    RendererFiles.newScene()
    return inspect(document)
  }

  static func inspect(_ document: SceneDocument) -> AutomationValue {
    inspect(document.capture)
  }

  static func inspect(_ capture: SceneDocument.Capture) -> AutomationValue {
    let state = capture.state
    return ["objects": .array(state.scene.objects.map(objectValue)),
      "lights": .array(state.scene.lights.map(lightValue)),
      "selection": state.selection.map { .string($0.uuidString) } ?? .null,
      "selectedIDs": .array(state.selectedIDs.map { .string($0.uuidString) }),
      "documentID": .string(capture.documentID.uuidString), "revision": .number(Double(capture.revision)),
      "lightDirection": value(state.scene.lightDirection), "shadowsEnabled": .bool(state.scene.shadowsEnabled),
      "edited": .bool(capture.isEdited), "path": capture.url.map { .string($0.path) } ?? .null,
      "viewports": .array(RendererCameras.shared.ids.map { .string($0) }),
      "viewportOptions": RendererCameras.shared.optionsSnapshot]
  }

  static func objectValue(_ object: SceneObject) -> AutomationValue {
    let material = object.material
    return ["id": .string(object.id.uuidString), "name": .string(object.name), "shape": .string(object.shape.rawValue),
            "position": value(object.transform.position), "rotation": value(object.transform.rotation),
            "scale": value(object.transform.scale), "color": value(material.baseColor),
            "material": ["baseColor": value(material.baseColor), "roughness": .number(Double(material.roughness)),
                         "metallic": .number(Double(material.metallic)), "emission": value(material.emission),
                         "emissionStrength": .number(Double(material.emissionStrength))]]
  }

  static func lightValue(_ light: SceneLight) -> AutomationValue {
    ["id": .string(light.id.uuidString), "name": .string(light.name), "kind": .string(light.kind.rawValue),
     "direction": value(light.direction), "position": value(light.position), "color": value(light.color),
     "intensity": .number(Double(light.intensity)), "range": .number(Double(light.range)),
     "spotAngle": .number(Double(light.spotAngle)), "castsShadows": .bool(light.castsShadows)]
  }

  static func makeLight(arguments a: AutomationValue, id: UUID = UUID()) throws -> SceneLight {
    guard let raw = a["kind"].string, let kind = SceneLightKind(rawValue: raw) else {
      throw invalid("kind must be directional, point, or spot.")
    }
    var light = SceneLight(kind: kind, id: id)
    // A spot shines along `direction`: default it downward, not toward the Sun.
    if kind == .spot { light.direction = [0, -1, 0] }
    try updateLight(&light, arguments: a)
    return light
  }

  static func updateLight(_ light: inout SceneLight, arguments a: AutomationValue) throws {
    if a.object?["kind"] != nil {
      guard let raw = a["kind"].string, let kind = SceneLightKind(rawValue: raw) else {
        throw invalid("kind must be directional, point, or spot.")
      }
      light.kind = kind
    }
    if a.object?["name"] != nil {
      guard let name = a["name"].string, !name.isEmpty else { throw invalid("name must be a nonempty string.") }
      light.name = name
    }
    if a.object?["direction"] != nil { light.direction = try lightDirection(a) }
    if a.object?["position"] != nil { light.position = try vector(a["position"], field: "position") }
    if a.object?["color"] != nil { light.color = try unitVector(a["color"], field: "color") }
    if a.object?["intensity"] != nil { light.intensity = try ranged(a["intensity"], field: "intensity", 0...10000) }
    if a.object?["range"] != nil { light.range = try ranged(a["range"], field: "range", 0.01...10000) }
    if a.object?["spotAngle"] != nil { light.spotAngle = try ranged(a["spotAngle"], field: "spotAngle", 1...89) }
    if a.object?["castsShadows"] != nil {
      guard let casts = a["castsShadows"].bool else { throw invalid("castsShadows must be a boolean.") }
      light.castsShadows = casts
    }
  }

  private static func ranged(_ value: AutomationValue, field: String, _ range: ClosedRange<Float>) throws -> Float {
    let number = try scalar(value, field: field)
    guard range.contains(number) else { throw invalid("\(field) must be in \(range.lowerBound)...\(range.upperBound).") }
    return number
  }

  private static func unitVector(_ value: AutomationValue, field: String) throws -> SIMD3<Float> {
    let result = try vector(value, field: field)
    guard result.min() >= 0, result.max() <= 1 else { throw invalid("\(field) components must be in 0...1.") }
    return result
  }

  static func makeObject(arguments a: AutomationValue, id: UUID = UUID()) throws -> SceneObject {
    guard let raw = a["shape"].string, let shape = SceneShape(rawValue: raw) else {
      throw invalid("shape must be cube, sphere, or plane.")
    }
    var object = SceneObject(shape: shape, id: id)
    if shape != .plane { object.transform.position.y = 0.5 }
    try update(&object, arguments: a)
    return object
  }

  static func lightDirection(_ a: AutomationValue) throws -> SIMD3<Float> {
    let direction = try vector(a["direction"], field: "direction")
    let length = simd_length_squared(direction)
    guard length.isFinite, length > 0 else { throw invalid("direction must have finite, nonzero length.") }
    return direction
  }

  static func shadowsEnabled(_ a: AutomationValue) throws -> Bool {
    guard let enabled = a["enabled"].bool else { throw invalid("enabled must be a boolean.") }
    return enabled
  }

  static func update(_ object: inout SceneObject, arguments a: AutomationValue) throws {
    if a.object?["name"] != nil {
      guard let name = a["name"].string, !name.isEmpty else { throw invalid("name must be a nonempty string.") }
      object.name = name
    }
    if a.object?["position"] != nil { object.transform.position = try vector(a["position"], field: "position") }
    if a.object?["rotation"] != nil { object.transform.rotation = try vector(a["rotation"], field: "rotation") }
    if a.object?["scale"] != nil { object.transform.scale = try vector(a["scale"], field: "scale") }
    if a.object?["color"] != nil { object.material.baseColor = try unitVector(a["color"], field: "color") }
    if a.object?["baseColor"] != nil { object.material.baseColor = try unitVector(a["baseColor"], field: "baseColor") }
    if a.object?["roughness"] != nil { object.material.roughness = try ranged(a["roughness"], field: "roughness", 0...1) }
    if a.object?["metallic"] != nil { object.material.metallic = try ranged(a["metallic"], field: "metallic", 0...1) }
    if a.object?["emission"] != nil { object.material.emission = try unitVector(a["emission"], field: "emission") }
    if a.object?["emissionStrength"] != nil {
      object.material.emissionStrength = try ranged(a["emissionStrength"], field: "emissionStrength", 0...100)
    }
    let matrix = object.transform.matrix
    let determinant = simd_determinant(matrix)
    guard determinant.isFinite, determinant != 0,
          (0..<4).allSatisfy({ column in (0..<4).allSatisfy { row in matrix.inverse[column][row].isFinite } }) else {
      throw invalid("Transform must be finite and invertible.")
    }
  }

  private static func objectID(_ a: AutomationValue, _ document: SceneDocument) throws -> UUID {
    let state = document.snapshot
    let id = try optionalUUID(a["id"], field: "id") ?? state.selection
    guard let id, state.scene.objects.contains(where: { $0.id == id }) else {
      throw AutomationError("object_not_found", "Choose an existing object id or select an object first.")
    }
    return id
  }

  private static func optionalUUID(_ value: AutomationValue, field: String) throws -> UUID? {
    if value == .null { return nil }
    return try requiredUUID(value, field: field)
  }

  static func requiredUUID(_ value: AutomationValue, field: String) throws -> UUID {
    guard let raw = value.string, let id = UUID(uuidString: raw) else { throw invalid("\(field) must be a UUID string.") }
    return id
  }

  private static func fileURL(_ a: AutomationValue) throws -> URL {
    guard let path = a["path"].string, path.hasPrefix("/"), !path.contains("\0") else {
      throw invalid("path must be an explicit absolute file path.")
    }
    return URL(fileURLWithPath: path).standardizedFileURL
  }

  static func scalar(_ value: AutomationValue, field: String) throws -> Float {
    guard let number = value.number, number.isFinite, Float(number).isFinite else {
      throw invalid("\(field) must be a finite number representable as Float.")
    }
    return Float(number)
  }

  static func vector(_ value: AutomationValue, field: String) throws -> SIMD3<Float> {
    guard let values = value.array, values.count == 3 else { throw invalid("\(field) must have three components.") }
    return try SIMD3(scalar(values[0], field: field), scalar(values[1], field: field), scalar(values[2], field: field))
  }

  static func delta(_ value: AutomationValue) throws -> SIMD2<Float> {
    guard let values = value.array, values.count == 2 else { throw invalid("delta must have two components.") }
    return try SIMD2(scalar(values[0], field: "delta"), scalar(values[1], field: "delta"))
  }

  static func shading(_ value: AutomationValue) throws -> SceneShading {
    guard let raw = value.string, let shading = SceneShading(rawValue: raw) else {
      throw invalid("shading must be lit, unlit, normals, wireframe or clay.")
    }
    return shading
  }

  static func projection(_ value: AutomationValue) throws -> CameraProjection {
    guard let raw = value.string, let projection = CameraProjection(rawValue: raw) else {
      throw invalid("projection must be perspective or orthographic.")
    }
    return projection
  }

  /// "+x", "-y"…: the side of the target the camera looks from.
  static func axis(_ value: AutomationValue) throws -> CameraAxis {
    switch value.string {
    case "+x": return .positiveX
    case "-x": return .negativeX
    case "+y": return .positiveY
    case "-y": return .negativeY
    case "+z": return .positiveZ
    case "-z": return .negativeZ
    default: throw invalid("axis must be +x, -x, +y, -y, +z or -z.")
    }
  }

  static func value(_ vector: SIMD3<Float>) -> AutomationValue { .array([vector.x, vector.y, vector.z].map { .number(Double($0)) }) }
  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_arguments", message) }
}

/// Each registration belongs to a mounted panel, not the global document. Live work runs on
/// that panel's executor; headless panels are already on the main thread. A closed window
/// cannot strand a command's continuation indefinitely.
final class RendererCameras: @unchecked Sendable {
  static let shared = RendererCameras()
  private struct Entry: Sendable {
    let token: UUID
    let registrationID: UUID
    let executor: ThreadExecutor
    let onMainThread: Bool
    let perform: @Sendable (String, AutomationValue) throws -> AutomationValue
    var camera: OrbitCamera
    var revision = 0
    var options = ViewportOptions()
    var gpu: GPUTimeReader?

    func snapshot(id: String) -> AutomationValue {
      ["viewportID": .string(id), "registrationID": .string(registrationID.uuidString),
       "cameraRevision": .number(Double(revision)), "target": RendererAutomation.value(camera.target),
       "position": RendererAutomation.value(camera.position), "distance": .number(Double(camera.distance)),
       "yaw": .number(Double(camera.yaw)), "pitch": .number(Double(camera.pitch)),
       "projection": .string(camera.projection.rawValue)]
    }
  }

  private let lock = NSLock()
  private var entries: [String: Entry] = [:]
  private var activeID: String?
  var ids: [String] { lock.withLock { entries.keys.sorted() } }
  var contextSnapshot: AutomationValue {
    lock.withLock {
      guard let activeID else { return .null }
      return entries[activeID]?.snapshot(id: activeID) ?? .null
    }
  }

  /// The viewport the user used last, or the only one.
  var activeViewportID: String? {
    lock.withLock { activeID.flatMap { entries[$0] == nil ? nil : $0 } ?? (entries.count == 1 ? entries.keys.first : nil) }
  }

  /// The camera of the viewport the user used last, if any is mounted.
  var activeCamera: OrbitCamera? {
    lock.withLock { activeID.flatMap { entries[$0]?.camera } }
  }

  /// Each mounted viewport's shading, projection and overlay flags, by viewport id.
  var optionsSnapshot: AutomationValue {
    lock.withLock {
      .object(entries.mapValues { entry in
        var values = entry.options.automationValue.object ?? [:]
        values["projection"] = .string(entry.camera.projection.rawValue)
        return .object(values)
      })
    }
  }

  func options(id: String) -> ViewportOptions? { lock.withLock { entries[id]?.options } }

  /// A mounted viewport, as the app graph shows it.
  struct Viewport: Sendable {
    let id: String
    let camera: OrbitCamera
    let revision: Int
    let options: ViewportOptions
    let isActive: Bool
    let gpu: GPUTimeReader?
  }

  /// Every mounted viewport, by id. The GPU time is read by the caller, outside the lock.
  var viewports: [Viewport] {
    lock.withLock {
      let active = activeID.flatMap { entries[$0] == nil ? nil : $0 } ?? (entries.count == 1 ? entries.keys.first : nil)
      return entries.keys.sorted().map { id in
        let entry = entries[id]!
        return Viewport(id: id, camera: entry.camera, revision: entry.revision, options: entry.options, isActive: id == active, gpu: entry.gpu)
      }
    }
  }

  func updateOptions(id: String, options: ViewportOptions, token: UUID) {
    lock.withLock {
      guard var entry = entries[id], entry.token == token else { return }
      entry.options = options
      entries[id] = entry
    }
  }

  func camera(id: String, token: UUID? = nil) -> OrbitCamera? {
    lock.withLock {
      guard let entry = entries[id], token == nil || token == entry.token else { return nil }
      return entry.camera
    }
  }

  func snapshot(id: String, token: UUID? = nil) -> AutomationValue? {
    lock.withLock {
      guard let entry = entries[id], token == nil || token == entry.token else { return nil }
      return entry.snapshot(id: id)
    }
  }

  func isCurrent(_ expected: AutomationValue) -> Bool { camera(matching: expected) != nil }

  func camera(matching expected: AutomationValue) -> OrbitCamera? {
    lock.withLock {
      guard let id = expected["viewportID"].string, let entry = matchingEntry(id: id, expected: expected) else { return nil }
      return entry.camera
    }
  }

  private func matchingEntry(id: String, expected: AutomationValue) -> Entry? {
    guard let entry = entries[id], let values = entry.snapshot(id: id).object,
          values.allSatisfy({ expected[$0.key] == $0.value }) else { return nil }
    return entry
  }

  @discardableResult
  func compareAndSet(expected: AutomationValue, camera: OrbitCamera) throws -> AutomationValue {
    guard AgentCameraEdit.isFinite(camera) else {
      throw RendererAutomation.invalid("Camera operation exceeds the finite coordinate range.")
    }
    let result = try lock.withLock {
      guard let id = expected["viewportID"].string, var entry = matchingEntry(id: id, expected: expected) else {
        throw AutomationError("camera_conflict", "The viewport camera changed or closed after it was captured.")
      }
      if entry.camera == camera { return (entry.snapshot(id: id), nil as Entry?) }
      entry.camera = camera
      entry.revision += 1
      entries[id] = entry
      return (entry.snapshot(id: id), entry)
    }
    if let entry = result.1, let id = result.0["viewportID"].string {
      entry.executor.post { [weak self] in
        guard self?.isRegistered(id: id, registrationID: entry.registrationID) == true else { return }
        _ = try? entry.perform("_refresh", .null)
      }
    }
    return result.0
  }

  func register(id: String, token: UUID, camera: OrbitCamera = .init(), options: ViewportOptions = .init(),
                gpu: GPUTimeReader? = nil,
                perform: @escaping @Sendable (String, AutomationValue) throws -> AutomationValue) {
    let executor = ThreadState.current.executor
    let onMainThread = Thread.isMainThread
    lock.withLock {
      let previous = entries[id]
      let sameRegistration = previous?.token == token ? previous : nil
      entries[id] = Entry(token: token, registrationID: sameRegistration?.registrationID ?? UUID(),
                          executor: executor, onMainThread: onMainThread, perform: perform,
                          camera: sameRegistration?.camera ?? camera, revision: sameRegistration?.revision ?? 0,
                          options: sameRegistration?.options ?? options, gpu: gpu)
      activeID = id
    }
  }

  func updateContext(id: String, camera: OrbitCamera, token: UUID? = nil) {
    lock.withLock {
      guard var entry = entries[id], token == nil || token == entry.token else { return }
      if entry.camera != camera {
        entry.camera = camera
        entry.revision += 1
        entries[id] = entry
      }
      activeID = id
    }
  }

  func activate(id: String, token: UUID) {
    lock.withLock {
      if entries[id]?.token == token { activeID = id }
    }
  }

  @discardableResult
  func remove(id: String, token: UUID) -> OrbitCamera? {
    lock.withLock {
      guard entries[id]?.token == token else { return nil }
      let camera = entries.removeValue(forKey: id)?.camera
      if activeID == id { activeID = entries.keys.min() }
      return camera
    }
  }

  private func isRegistered(id: String, registrationID: UUID) -> Bool {
    lock.withLock { entries[id]?.registrationID == registrationID }
  }

  @MainActor func perform(_ command: String, arguments: AutomationValue) async throws -> AutomationValue {
    guard arguments == .null || arguments.object != nil else { throw RendererAutomation.invalid("Arguments must be an object.") }
    if arguments.object?["viewportID"] != nil, arguments["viewportID"].string == nil {
      throw RendererAutomation.invalid("viewportID must be a string.")
    }
    let (id, entry): (String, Entry) = try lock.withLock {
      if let id = arguments["viewportID"].string {
        guard let entry = entries[id] else { throw AutomationError("viewport_not_found", "No mounted viewport has id \(id).") }
        return (id, entry)
      }
      guard entries.count == 1, let item = entries.first else {
        throw AutomationError("viewport_required", "Specify viewportID from scene.inspect when multiple viewports are mounted.")
      }
      return (item.key, item.value)
    }
    if command == "inspect" { return entry.snapshot(id: id) }
    if entry.onMainThread { return try entry.perform(command, arguments) }
    return try await withCheckedThrowingContinuation { continuation in
      let pending = Pending(continuation)
      entry.executor.post {
        guard pending.isPending else { return }
        pending.finish(Result {
          guard self.isRegistered(id: id, registrationID: entry.registrationID) else {
            throw AutomationError("viewport_unavailable", "The viewport closed before performing the command.")
          }
          return try entry.perform(command, arguments)
        })
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
        pending.finish(.failure(AutomationError("viewport_unavailable", "The viewport stopped responding or closed.")))
      }
    }
  }

  private final class Pending: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AutomationValue, Error>?
    init(_ continuation: CheckedContinuation<AutomationValue, Error>) { self.continuation = continuation }
    var isPending: Bool { lock.withLock { continuation != nil } }
    func finish(_ result: Result<AutomationValue, Error>) {
      let continuation = lock.withLock { let value = self.continuation; self.continuation = nil; return value }
      continuation?.resume(with: result)
    }
  }
}

/// Reads a viewport's last GPU frame time when asked (the app graph), so nothing is written per
/// frame. `SceneGPU` keeps the time under its own lock.
final class GPUTimeReader: @unchecked Sendable {
  weak var engine: SceneGPU?
  var milliseconds: Double? { engine?.lastGPUTimeMilliseconds }
}
