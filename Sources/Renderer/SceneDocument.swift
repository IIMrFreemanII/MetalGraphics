import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering

/// Shared by the main window, its detached panels and AppKit's file commands.
/// Notifications are sent after releasing the lock, on each reader's window executor.
final class SceneDocument: @unchecked Sendable {
  struct State: Equatable, Sendable {
    var scene: RenderScene
    fileprivate(set) var selectedIDs: [UUID]
    /// The light shown in the Lights panel's editor: separate from the object selection, so
    /// choosing a light keeps the objects selected.
    fileprivate(set) var selectedLightID: UUID?

    init(scene: RenderScene, selection: UUID?) {
      self.scene = scene
      selectedIDs = selection.map { [$0] } ?? []
    }

    var selection: UUID? {
      get { selectedIDs.last }
      set { selectedIDs = newValue.map { [$0] } ?? [] }
    }

    var selectedObject: SceneObject? { scene.objects.first { $0.id == selection } }
    var selectedLight: SceneLight? { scene.lights.first { $0.id == selectedLightID } }

    /// Drops selected IDs whose objects are gone.
    mutating func removeMissingSelection() {
      let present = Set(scene.objects.map(\.id))
      selectedIDs.removeAll { !present.contains($0) }
      if let id = selectedLightID, !scene.lights.contains(where: { $0.id == id }) { selectedLightID = nil }
    }
  }

  struct Capture: Sendable {
    let state: State
    let documentID: UUID
    let revision: Int
    let isEdited: Bool
    let url: URL?
    var camera: AutomationValue? = nil
  }

  private struct CameraRestore {
    let snapshot: AutomationValue
    let camera: OrbitCamera
    var expected: AutomationValue
  }

  private struct UndoEntry {
    let state: State
    var camera: CameraRestore?
    /// The chat turn whose changes this entry undoes.
    var agentGroup: UUID?
  }

  static let shared = SceneDocument()
  let changes = ModelObservers()
  private let lock = NSLock()
  private var state: State
  private var savedScene: RenderScene
  private var fileURL: URL?
  private var identity = UUID()
  private var revision = 0
  private var undos: [UndoEntry] = []
  private var redos: [UndoEntry] = []
  private let cameras: RendererCameras
  private var openGroup: UUID?
  private var openAgentPatchGroup: UUID?
  /// The chat turn whose changes the last undo entry collects, until another edit intervenes.
  private var openAgentTurnGroup: UUID?

  init(scene: RenderScene = .starter, cameras: RendererCameras = .shared) {
    self.cameras = cameras
    state = State(scene: scene, selection: scene.objects.first?.id)
    savedScene = scene
  }

  var snapshot: State { lock.withLock { state } }
  var capture: Capture {
    lock.withLock {
      patchCapture()
    }
  }
  var url: URL? { lock.withLock { fileURL } }
  var isEdited: Bool { lock.withLock { state.scene != savedScene } }

  func replace(with scene: RenderScene, url: URL? = nil) {
    lock.withLock {
      identity = UUID()
      revision = 0
      state = State(scene: scene, selection: scene.objects.first?.id)
      savedScene = scene
      fileURL = url
      undos.removeAll()
      redos.removeAll()
      openGroup = nil
      openAgentPatchGroup = nil
      openAgentTurnGroup = nil
    }
    changes.notify()
  }

  func open(_ url: URL) throws { replace(with: try .load(from: url), url: url) }

  func save(to url: URL) throws {
    let (scene, documentID) = lock.withLock { (state.scene, identity) }
    try scene.save(to: url)
    lock.withLock {
      // A slow write can finish after another document was opened.
      guard identity == documentID else { return }
      savedScene = scene
      fileURL = url
      openGroup = nil
    }
    changes.notify()
  }

  func select(_ id: UUID?, extending: Bool = false) {
    let changed = lock.withLock {
      if let id, !state.scene.objects.contains(where: { $0.id == id }) { return false }
      guard extending else { return setSelection(id.map { [$0] } ?? []) }
      guard let id else { return false }
      if state.selectedIDs.contains(id) { return setSelection(state.selectedIDs.filter { $0 != id }) }
      return setSelection(state.selectedIDs + [id])
    }
    if changed { changes.notify() }
  }

  func select(ids: [UUID]) throws {
    let changed = try lock.withLock {
      let existing = Set(state.scene.objects.map(\.id))
      guard ids.allSatisfy(existing.contains) else {
        throw AutomationError("object_not_found", "Choose existing object IDs.")
      }
      var seen: Set<UUID> = []
      return setSelection(ids.filter { seen.insert($0).inserted })
    }
    if changed { changes.notify() }
  }

  private func setSelection(_ ids: [UUID]) -> Bool {
    guard ids != state.selectedIDs else { return false }
    state.selectedIDs = ids
    openGroup = nil
    return true
  }

  /// Consecutive writes from the same gesture share its pre-edit snapshot.
  func edit(group: UUID? = nil, _ update: (inout State) -> Void) {
    let changed = lock.withLock {
      let old = state
      update(&state)
      guard old.scene != state.scene else {
        guard old.selectedIDs != state.selectedIDs || old.selectedLightID != state.selectedLightID else { return false }
        openGroup = nil
        return true
      }
      if group == nil || group != openGroup { undos.append(UndoEntry(state: old)) }
      openGroup = group
      openAgentPatchGroup = nil
      openAgentTurnGroup = nil
      redos.removeAll()
      revision += 1
      return true
    }
    if changed { changes.notify() }
  }

  func editObject(_ id: UUID, group: UUID? = nil, _ update: (inout SceneObject) -> Void) {
    edit(group: group) { state in
      guard let index = state.scene.objects.firstIndex(where: { $0.id == id }) else { return }
      update(&state.scene.objects[index])
    }
  }

  /// Adds an object and selects it: at `position` (a plane keeps y = 0, other shapes rest on
  /// the ground) or at the origin.
  /// Adds a `shape`, selected. `customize` adjusts the new object before it joins the scene
  /// (the `scene.add` command's name, transform and material).
  func add(_ shape: SceneShape, at position: SIMD3<Float>? = nil, customize: ((inout SceneObject) -> Void)? = nil) {
    edit { state in
      var object = SceneObject(shape: shape)
      object.name = Self.uniqueName(object.name, among: Set(state.scene.objects.map(\.name)))
      if let position { object.transform.position = [position.x, 0, position.z] }
      if shape != .plane { object.transform.position.y = 0.5 }
      customize?(&object)
      state.scene.objects.append(object)
      state.selection = object.id
    }
  }

  func duplicate() {
    edit { state in
      guard !state.selectedIDs.isEmpty else { return }
      let objects = Dictionary(state.scene.objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      var names = Set(state.scene.objects.map(\.name))
      var copyIDs: [UUID] = []
      for id in state.selectedIDs {
        guard var copy = objects[id] else { continue }
        copy.id = UUID()
        copy.name = Self.uniqueName(copy.name + " Copy", among: names)
        names.insert(copy.name)
        copy.transform.position.x += 0.5
        state.scene.objects.append(copy)
        copyIDs.append(copy.id)
      }
      state.selectedIDs = copyIDs
    }
  }

  func delete() {
    edit { state in
      guard let index = state.scene.objects.firstIndex(where: { $0.id == state.selection }) else { return }
      let selected = Set(state.selectedIDs)
      let nextIndex = state.scene.objects[..<index].count { !selected.contains($0.id) }
      state.scene.objects.removeAll { selected.contains($0.id) }
      state.selection = state.scene.objects.isEmpty ? nil : state.scene.objects[min(nextIndex, state.scene.objects.count - 1)].id
    }
  }

  @discardableResult
  func applyPatch(_ operations: [AutomationValue], documentID: UUID, expectedRevision: Int,
                  group: UUID? = nil, camera: AutomationValue? = nil) throws -> Capture {
    let result = try lock.withLock {
      try requireCurrentRevision(documentID: documentID, expectedRevision: expectedRevision)
      guard (1...256).contains(operations.count) else {
        throw RendererAutomation.invalid("A patch must contain 1 to 256 operations.")
      }

      var candidate = state
      let sceneOperations = operations.filter { $0["op"].string != "camera" }
      if !sceneOperations.isEmpty { try ScenePatch.apply(sceneOperations, to: &candidate.scene) }
      let objectIDs = Set(candidate.scene.objects.map(\.id))
      candidate.selectedIDs.removeAll { !objectIDs.contains($0) }

      let continuingGroup = group != nil && group == openAgentPatchGroup
      let priorRestore = continuingGroup ? undos.last?.camera : nil
      if let priorRestore, !cameras.isCurrent(priorRestore.expected) { throw Self.cameraConflict() }
      let cameraOperations = operations.enumerated().filter { $0.element["op"].string == "camera" }
      let cameraResult = try applyCamera(cameraOperations, to: candidate, supplied: camera, priorRestore: priorRestore)
      let didChange = candidate.scene != state.scene || cameraResult.restore != nil
      guard didChange else { return patchCapture(camera: cameraResult.snapshot) }

      if !continuingGroup { undos.append(UndoEntry(state: state)) }
      if let restore = cameraResult.restore, let last = undos.indices.last {
        if undos[last].camera != nil {
          undos[last].camera?.expected = restore.expected
        } else {
          undos[last].camera = restore
        }
      }
      redos.removeAll()
      openGroup = nil
      openAgentPatchGroup = group
      openAgentTurnGroup = nil
      state = candidate
      revision += 1
      return patchCapture(camera: cameraResult.snapshot)
    }
    if result.revision != expectedRevision { changes.notify() }
    return result
  }

  /// Validates every operation against an isolated candidate before committing the camera.
  private func applyCamera(
    _ operations: [(offset: Int, element: AutomationValue)], to state: State,
    supplied: AutomationValue?, priorRestore: CameraRestore?
  ) throws -> (snapshot: AutomationValue?, restore: CameraRestore?) {
    guard !operations.isEmpty else { return (nil, nil) }
    guard let supplied, supplied != .null else {
      throw RendererAutomation.invalid("Camera operations require a captured viewport camera.")
    }
    guard let original = cameras.camera(matching: supplied) else { throw Self.cameraConflict() }
    let selectedIDs: [UUID]
    if let selection = supplied.object?["selectedIDs"] {
      guard let ids = selection.array else { throw RendererAutomation.invalid("Camera selectedIDs must be an array.") }
      selectedIDs = try ids.map { try RendererAutomation.requiredUUID($0, field: "selectedIDs") }
    } else {
      selectedIDs = state.selectedIDs
    }
    var next = original
    for (index, operation) in operations {
      do {
        next = try AgentCameraEdit.apply(operation, to: next, scene: state.scene, selectedIDs: selectedIDs)
      } catch let error as AutomationError {
        throw AutomationError(error.code, "Operation \(index + 1): \(error.message)")
      }
    }
    // A grouped operation can only restore the original viewport for that group.
    if let priorRestore, priorRestore.expected["registrationID"] != supplied["registrationID"] {
      throw Self.cameraConflict()
    }
    let snapshot = try cameras.compareAndSet(expected: supplied, camera: next)
    let restore = next != original
      ? CameraRestore(snapshot: supplied, camera: original, expected: snapshot)
      : nil
    return (snapshot, restore)
  }

  private static func cameraConflict() -> AutomationError {
    AutomationError("camera_conflict", "The viewport camera changed or closed after it was captured.")
  }

  /// Runs a request-model state transition while the expected scene revision is protected.
  func withCurrentRevision<T>(_ capture: Capture, _ body: () throws -> T) throws -> T {
    try lock.withLock {
      try requireCurrentRevision(documentID: capture.documentID, expectedRevision: capture.revision)
      if let camera = capture.camera, !cameras.isCurrent(camera) { throw Self.cameraConflict() }
      return try body()
    }
  }

  private func requireCurrentRevision(documentID: UUID, expectedRevision: Int) throws {
    guard identity == documentID, revision == expectedRevision else {
      throw AutomationError("scene_conflict", "The scene changed after it was captured. Inspect it again before continuing.")
    }
  }

  private func patchCapture(camera: AutomationValue? = nil) -> Capture {
    Capture(state: state, documentID: identity, revision: revision, isEdited: state.scene != savedScene, url: fileURL, camera: camera)
  }

  func canUndo(documentID: UUID, expectedRevision: Int) -> Bool {
    lock.withLock {
      guard identity == documentID, revision == expectedRevision, let last = undos.last else { return false }
      return last.camera.map { cameras.isCurrent($0.expected) } ?? true
    }
  }

  func undo(documentID: UUID, expectedRevision: Int) -> Bool {
    let changed = lock.withLock {
      guard identity == documentID, revision == expectedRevision else { return false }
      return restoreLocked(redo: false)
    }
    if changed { changes.notify() }
    return changed
  }

  func undo() { restore(redo: false) }
  func redo() { restore(redo: true) }

  private func restore(redo: Bool) {
    let changed = lock.withLock { restoreLocked(redo: redo) }
    if changed { changes.notify() }
  }

  private func restoreLocked(redo: Bool) -> Bool {
    guard let entry = redo ? redos.last : undos.last else { return false }
    var inverse = UndoEntry(state: state)
    if let camera = entry.camera {
      guard let original = cameras.camera(matching: camera.expected),
            let snapshot = try? cameras.compareAndSet(expected: camera.expected, camera: camera.camera) else { return false }
      inverse.camera = CameraRestore(snapshot: camera.expected, camera: original, expected: snapshot)
      if redo {
        Self.rebasePreviousCamera(in: &redos, restored: camera.snapshot, as: snapshot)
      } else {
        Self.rebasePreviousCamera(in: &undos, restored: camera.snapshot, as: snapshot)
      }
    }
    if redo {
      redos.removeLast()
      undos.append(inverse)
    } else {
      undos.removeLast()
      redos.append(inverse)
    }
    state = entry.state
    openGroup = nil
    openAgentPatchGroup = nil
    openAgentTurnGroup = nil
    revision += 1
    return true
  }

  private static func rebasePreviousCamera(in entries: inout [UndoEntry], restored: AutomationValue,
                                           as snapshot: AutomationValue) {
    // Restoring an older camera value gives it a new generation. Carry that stamp to the
    // next restoration for this viewport only if it depended on the exact restored generation.
    let id = restored["viewportID"]
    guard let index = entries.indices.dropLast().last(where: { entries[$0].camera?.expected["viewportID"] == id }),
          let expected = entries[index].camera?.expected,
          expected["registrationID"] == restored["registrationID"],
          expected["cameraRevision"] == restored["cameraRevision"] else { return }
    entries[index].camera?.expected = snapshot
  }

  static func uniqueName(_ base: String, among names: Set<String>) -> String {
    guard names.contains(base) else { return base }
    var suffix = 2
    while names.contains("\(base) \(suffix)") { suffix += 1 }
    return "\(base) \(suffix)"
  }

  /// Adds a light and selects it in the Lights panel; a point or spot light goes at `position`.
  func addLight(_ kind: SceneLightKind, at position: SIMD3<Float>? = nil) {
    edit { state in
      guard state.scene.lights.count < RenderScene.maxLights else { return }
      var light = SceneLight(kind: kind)
      if kind == .spot { light.direction = [0, -1, 0] }
      if kind != .directional, let position { light.position = position }
      light.name = Self.uniqueName(light.name, among: Set(state.scene.lights.map(\.name)))
      state.scene.lights.append(light)
      state.selectedLightID = light.id
    }
  }

  func removeLight(_ id: UUID) {
    edit { state in
      state.scene.lights.removeAll { $0.id == id }
      if state.selectedLightID == id { state.selectedLightID = nil }
    }
  }

  /// Copies a light (named "<name> Copy", nudged 0.5 along x when it has a position), selects the
  /// copy in the Lights panel and returns its ID. One undo step; nil when the scene is full or
  /// the light is gone.
  @discardableResult
  func duplicateLight(_ id: UUID) -> UUID? {
    var copyID: UUID?
    edit { state in
      guard state.scene.lights.count < RenderScene.maxLights,
            var copy = state.scene.lights.first(where: { $0.id == id }) else { return }
      copy.id = UUID()
      copy.name = Self.uniqueName(copy.name + " Copy", among: Set(state.scene.lights.map(\.name)))
      if copy.kind != .directional { copy.position.x += 0.5 }
      state.scene.lights.append(copy)
      state.selectedLightID = copy.id
      copyID = copy.id
    }
    return copyID
  }

  /// Shows `id` in the Lights panel's editor; nil clears it. Not an undo step.
  func selectLight(_ id: UUID?) {
    edit { state in
      if let id, !state.scene.lights.contains(where: { $0.id == id }) { return }
      state.selectedLightID = id
    }
  }

  /// Renames an object as one undo step. An empty name changes nothing; a taken one gets a
  /// number (`uniqueName`).
  func renameObject(_ id: UUID, to name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    edit { state in
      guard let index = state.scene.objects.firstIndex(where: { $0.id == id }),
            state.scene.objects[index].name != trimmed else { return }
      let others = Set(state.scene.objects.enumerated().filter { $0.offset != index }.map(\.element.name))
      state.scene.objects[index].name = Self.uniqueName(trimmed, among: others)
    }
  }

  /// Renames a light as one undo step, like `renameObject`.
  func renameLight(_ id: UUID, to name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    edit { state in
      guard let index = state.scene.lights.firstIndex(where: { $0.id == id }),
            state.scene.lights[index].name != trimmed else { return }
      let others = Set(state.scene.lights.enumerated().filter { $0.offset != index }.map(\.element.name))
      state.scene.lights[index].name = Self.uniqueName(trimmed, among: others)
    }
  }

  /// After the file was moved or renamed on disk: the document now lives at `url`. Keeps the
  /// scene, its undo history and whether it is edited.
  func setFileURL(_ url: URL) {
    lock.withLock { fileURL = url }
    changes.notify()
  }

  func editLight(_ id: UUID, group: UUID? = nil, _ update: (inout SceneLight) -> Void) {
    edit(group: group) { state in
      guard let index = state.scene.lights.firstIndex(where: { $0.id == id }) else { return }
      update(&state.scene.lights[index])
    }
  }

  // MARK: - Agent turns

  /// A chat turn's change: every call with the same `group` lands in one undo entry, as long as
  /// no other edit came between them. Throws without changing anything if `update` throws.
  func agentEdit(group: UUID, _ update: (inout State) throws -> Void) throws {
    let changed = try lock.withLock { () -> Bool in
      var candidate = state
      try update(&candidate)
      guard candidate != state else { return false }
      if candidate.scene != state.scene {
        if !(openAgentTurnGroup == group && undos.last?.agentGroup == group) {
          undos.append(UndoEntry(state: state, agentGroup: group))
        }
        redos.removeAll()
        openAgentTurnGroup = group
        revision += 1
      }
      openGroup = nil
      openAgentPatchGroup = nil
      state = candidate
      return true
    }
    if changed { changes.notify() }
  }

  /// Whether the last undo entry is the turn's: Undo would revert exactly its changes.
  func agentGroupIsLatest(_ group: UUID) -> Bool {
    lock.withLock { undos.last?.agentGroup == group }
  }

  /// Whether the turn changed the scene at all (and that change is still in the history).
  func agentGroupExists(_ group: UUID) -> Bool {
    lock.withLock { undos.contains { $0.agentGroup == group } }
  }

  /// Undoes the turn's changes if they are the latest; false otherwise.
  func undoAgentGroup(_ group: UUID) -> Bool {
    let changed = lock.withLock { () -> Bool in
      guard undos.last?.agentGroup == group else { return false }
      return restoreLocked(redo: false)
    }
    if changed { changes.notify() }
    return changed
  }
}
