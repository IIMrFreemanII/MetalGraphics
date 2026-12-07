import Foundation
import MetalGraphicsLib
import MetalGraphicsRendering
import MetalGraphicsAutomation
import simd

/// ModelObservers delivers changes to each panel on the thread where it mounted.
class DocumentPanel: SingleChildElement {
  let document: SceneDocument
  private(set) weak var context: UIContext?

  override init() {
    document = .shared
    super.init()
  }

  /// A panel over another document, for tests.
  init(document: SceneDocument) {
    self.document = document
    super.init()
  }

  override func mount(_ context: UIContext) {
    self.context = context
    document.changes.add(self, token: 0)
  }

  override func onMount(_ context: UIContext) { refresh(document.snapshot, context) }

  override func unmount(_ context: UIContext) {
    document.changes.remove(self)
    self.context = nil
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    refresh(document.snapshot, context)
  }

  func refresh(_ state: SceneDocument.State, _ context: UIContext) {}
}

final class ObjectPanel: DocumentPanel {
  private struct Row {
    let row: ListRow
    let badge: KindBadge
  }

  private var rows: [UUID: Row] = [:]
  private var list: VList<SceneObject>!
  private let title = Text("")
  private let detail = Text("")
  private var previousIDs: [UUID] = []
  private var duplicate: Button!
  private var delete: Button!

  override init() {
    super.init()
    let state = document.snapshot
    previousIDs = state.scene.objects.map(\.id)
    list = VList(alignment: .leading, spacing: 2, items: state.scene.objects) { [weak self] object in
      let badge = KindBadge(String(object.shape.rawValue.prefix(1)).uppercased(), color: SIMD4(object.color, 1))
      let row = ListRow(
        object.name, height: 32, spacing: 8, action: { [weak self] in self?.document.select(object.id) },
        content: { badge }
      )
      row.onActivate = { [weak self] input in self?.document.select(object.id, extending: input.commandPressed) }
      self?.rows[object.id] = Row(row: row, badge: badge)
      // Drag a row into the chat to reference the object.
      return row.draggable(AgentReference.object(object.id))
    }
    duplicate = Button("Duplicate") { [weak self] in self?.document.duplicate() }.buttonStyle(.bordered)
    delete = Button("Delete", role: .destructive) { [weak self] in self?.document.delete() }.buttonStyle(.bordered)
    child = VStack(alignment: .leading) {
      VStack(alignment: .leading, spacing: 4) {
        title.font(.headline).lineLimit(1)
        detail.font(.caption).foregroundColor(.secondaryLabel)
      }.padding(12)
      Menu("Add Object") { [document] in
        MenuItem("Cube") { document.add(.cube) }
        MenuItem("Sphere") { document.add(.sphere) }
        MenuItem("Plane") { document.add(.plane) }
      }.padding(Inset(horizontal: 12))
      ScrollView { list.padding(6) }.frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      HStack(spacing: 6) { duplicate; delete }.padding(8)
    }
  }

  override func refresh(_ state: SceneDocument.State, _ context: UIContext) {
    title.setText(document.url?.deletingPathExtension().lastPathComponent ?? "Untitled Scene", context)
    let count = state.scene.objects.count
    detail.setText("\(count) \(count == 1 ? "object" : "objects") · \(state.selectedIDs.count) selected" + (document.isEdited ? " · Edited" : ""), context)
    let ids = state.scene.objects.map(\.id)
    if previousIDs != ids {
      let present = Set(ids)
      rows = rows.filter { present.contains($0.key) }
      list.setItems(state.scene.objects, context)
      previousIDs = ids
    }
    for object in state.scene.objects {
      guard let entry = rows[object.id] else { continue }
      entry.row.setSelected(state.selectedIDs.contains(object.id), context)
      entry.row.setLabel(object.name, context)
      entry.badge.setColor(SIMD4(object.color, 1), context)
    }
    duplicate.setDisabled(state.selection == nil, context)
    delete.setDisabled(state.selection == nil, context)
  }
}

final class ViewportPanel: DocumentPanel, @unchecked Sendable {
  let automationID: String
  private let automationToken = UUID()

  override func mount(_ context: UIContext) {
    super.mount(context)
    AgentHover.shared.changes.add(self, token: 1)
    RendererCameras.shared.register(id: automationID, token: automationToken, camera: storedCamera) { [weak self] name, arguments in
      guard let self, self.context != nil else { throw AutomationError("viewport_unavailable", "Viewport is no longer mounted.") }
      return try self.automateCamera(name, arguments: arguments)
    }
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard token == 1 else { return super.__modelDidChange(token, animated) }
    // A chat chip under the pointer outlines its object.
    let hovered = AgentHover.shared.objectID
    guard hovered != lastHovered else { return }
    lastHovered = hovered
    viewport?.requestRedraw()
  }

  override func unmount(_ context: UIContext) {
    AgentHover.shared.changes.remove(self)
    storedCamera = RendererCameras.shared.remove(id: automationID, token: automationToken) ?? storedCamera
    super.unmount(context)
  }

  private func automateCamera(_ name: String, arguments a: AutomationValue) throws -> AutomationValue {
    var next = camera
    switch name {
    case "inspect": return try cameraSnapshot()
    case "_refresh":
      endManipulation()
      viewport?.requestRedraw()
      return try cameraSnapshot()
    case "set":
      let target = a.object?["target"] == nil ? camera.target : try RendererAutomation.vector(a["target"], field: "target")
      let distance = a.object?["distance"] == nil ? camera.distance : try RendererAutomation.scalar(a["distance"], field: "distance")
      let yaw = a.object?["yaw"] == nil ? camera.yaw : try RendererAutomation.scalar(a["yaw"], field: "yaw")
      let pitch = a.object?["pitch"] == nil ? camera.pitch : try RendererAutomation.scalar(a["pitch"], field: "pitch")
      guard distance >= 0.05, distance <= 10000, abs(pitch) <= .pi * 0.49 else {
        throw RendererAutomation.invalid("distance must be 0.05...10000; pitch must be within ±0.49π radians.")
      }
      next = OrbitCamera(target: target, distance: distance, yaw: yaw, pitch: pitch)
    case "orbit": next.orbit(delta: try RendererAutomation.delta(a["delta"]))
    case "look": next.look(delta: try RendererAutomation.delta(a["delta"]))
    case "fly":
      let local = try RendererAutomation.vector(a["local"], field: "local")
      let dt = try RendererAutomation.scalar(a["dt"], field: "dt")
      let speed = a.object?["speed"] == nil ? 3 : try RendererAutomation.scalar(a["speed"], field: "speed")
      guard dt >= 0, dt <= 0.1, speed > 0, speed <= 1000 else {
        throw RendererAutomation.invalid("dt must be 0...0.1 seconds and speed must be greater than 0 and at most 1000.")
      }
      next.fly(local: local, deltaTime: dt, speed: speed)
    case "pan": next.pan(delta: try RendererAutomation.delta(a["delta"]), viewportHeight: viewport?.getSize().y ?? 0)
    case "zoom": next.zoom(by: try RendererAutomation.scalar(a["amount"], field: "amount"))
    case "frame":
      guard let object = document.snapshot.selectedObject else { throw AutomationError("object_not_found", "Select an object to frame.") }
      let size = viewport?.getSize() ?? SIMD2(1, 1)
      next.frame(object, aspect: size.x / max(size.y, 1))
    default: throw AutomationError("unknown_command", "Unknown camera command.")
    }
    guard AgentCameraEdit.isFinite(next) else {
      throw RendererAutomation.invalid("Camera operation exceeds the finite coordinate range.")
    }
    camera = next
    return try cameraSnapshot()
  }

  private func cameraSnapshot() throws -> AutomationValue {
    guard let snapshot = RendererCameras.shared.snapshot(id: automationID, token: automationToken) else {
      throw AutomationError("viewport_unavailable", "Viewport is no longer mounted.")
    }
    return snapshot
  }

  private struct HandleDrag {
    let geometry: TransformGizmo
    let axis: GizmoAxis
    let start: SIMD2<Float>
    let size: SIMD2<Float>
    let objectID: UUID
    let group = UUID()
    var expected: SceneDocument.State
  }

  private var storedCamera = OrbitCamera()
  private var camera: OrbitCamera {
    get { RendererCameras.shared.camera(id: automationID, token: automationToken) ?? storedCamera }
    set {
      let previous = camera
      storedCamera = newValue
      RendererCameras.shared.updateContext(id: automationID, camera: newValue, token: automationToken)
      if previous != newValue {
        endManipulation()
        viewport?.requestRedraw()
      }
    }
  }
  private var tool = TransformTool.move
  private var overlay = GizmoOverlay()
  private var drag: HandleDrag?
  private var viewport: RenderViewport?
  private var lastState: SceneDocument.State?
  private var selectedIDs: Set<UUID> = []
  private var lastHovered: UUID?
  private let status = StatusBar(position: "Perspective", file: "GPU —")
  private var frameButton: Button!

  init(automationID: String = UUID().uuidString) {
    self.automationID = automationID
    super.init()
    do {
      let engine = try SceneGPU(device: GPUDevice.main)
      let viewport = RenderViewport { [weak self] size in
        guard let self else { throw CancellationError() }
        let state = self.document.snapshot
        let frame = try engine.render(scene: state.scene, camera: self.camera, selected: state.selection,
                                      selectedIDs: self.selectedIDs, hovered: self.lastHovered, pixelSize: size)
        if let context = self.context { self.status.setProblem("", context) }
        return frame
      }
      self.viewport = viewport
      viewport.drawOverlay = { [weak self] renderer, origin, size, scale, opacity in
        guard let self, let transform = self.lastState?.selectedObject?.transform,
              let gizmo = self.overlay.geometry(tool: self.tool, transform: transform, camera: self.camera, size: size)
        else { return }
        gizmo.draw(in: renderer, origin: origin, scale: scale, opacity: opacity, activeAxis: self.drag?.axis)
      }
      viewport.onBeginManipulation = { [weak self] point, size in
        self?.beginManipulation(at: point, size: size) ?? false
      }
      viewport.onManipulate = { [weak self] point in self?.manipulate(to: point) }
      viewport.onEndManipulation = { [weak self] in self?.endManipulation() }
      viewport.onPickModified = { [weak self] point, size, extending in
        guard let self else { return }
        RendererCameras.shared.activate(id: self.automationID, token: self.automationToken)
        let picked = self.camera.pick(at: point, viewportSize: size, scene: self.document.snapshot.scene)
        // Armed from the chat composer: the click names the object there instead of selecting it.
        if AgentPicking.shared.armed {
          if let picked { AgentPicking.shared.deliver(.object(picked)) } else { AgentPicking.shared.setArmed(false) }
          return
        }
        self.document.select(picked, extending: extending)
      }
      viewport.onLook = { [weak self] delta in self?.camera.look(delta: delta) }
      viewport.onFly = { [weak self] local, dt, fast in
        self?.camera.fly(local: local, deltaTime: dt, speed: fast ? 12 : 3)
      }
      viewport.onFrameSelection = { [weak self] in self?.frameSelection() }
      viewport.onOrbit = { [weak self] delta in
        self?.camera.orbit(delta: delta)
      }
      viewport.onPan = { [weak self] delta in
        guard let self, let viewport = self.viewport else { return }
        self.camera.pan(delta: delta, viewportHeight: viewport.getSize().y)
      }
      viewport.onZoom = { [weak self] amount in
        self?.camera.zoom(by: amount)
      }
      viewport.onError = { [weak self] error in
        guard let self, let context = self.context else { return }
        self.status.setProblem(error.localizedDescription, context)
      }
      let executor = ThreadState.current.executor
      engine.onGPUTime = { [weak self] milliseconds in
        executor.post { [weak self] in
          guard let self, let context = self.context else { return }
          self.status.setFile(String(format: "GPU %.2f ms", milliseconds), context)
        }
      }
      frameButton = Button("Frame Selection") { [weak self] in self?.frameSelection() }
      let toolSelection = Binding(get: { [weak self] in self?.tool ?? .move }, set: { [weak self] tool in
        guard let self else { return }
        self.endManipulation()
        self.tool = tool
        self.viewport?.requestOverlayRedraw()
      })
      child = VStack {
        HStack(spacing: 8) {
          Picker("", selection: toolSelection) {
            Text("Move").tag(TransformTool.move)
            Text("Rotate").tag(TransformTool.rotate)
            Text("Scale").tag(TransformTool.scale)
          }.pickerStyle(.segmented)
          Spacer()
          Button("Open Chat") { RendererDock.showAgent() }.help("Chat with Claude about this scene")
          frameButton
        }.padding(Inset(vertical: 6, horizontal: 12))
        viewport.clipped().frame(maxWidth: .infinity, maxHeight: .infinity)
        status
      }
    } catch {
      child = Text(error.localizedDescription).foregroundColor(.destructive).padding(16)
    }
  }

  override func refresh(_ state: SceneDocument.State, _ context: UIContext) {
    guard let viewport, state != lastState else { return }
    if let drag, state != drag.expected { endManipulation() }
    if lastState?.selectedIDs != state.selectedIDs { selectedIDs = Set(state.selectedIDs) }
    lastState = state
    status.setPosition("RMB + WASD/QE fly · Shift faster · ⌘-click select · F frame", context)
    frameButton.setDisabled(state.selection == nil, context)
    viewport.requestRedraw()
  }

  private func beginManipulation(at point: SIMD2<Float>, size: SIMD2<Float>) -> Bool {
    let state = document.snapshot
    guard let object = state.selectedObject,
          let geometry = overlay.geometry(tool: tool, transform: object.transform, camera: camera, size: size),
          let axis = geometry.hitTest(point) else { return false }
    drag = HandleDrag(geometry: geometry, axis: axis, start: point, size: size, objectID: object.id, expected: state)
    viewport?.requestOverlayRedraw()
    return true
  }

  private func manipulate(to point: SIMD2<Float>) {
    guard let drag else { return }
    guard viewport?.getSize() == drag.size else { endManipulation(); return }
    let transform = drag.geometry.transform(dragging: drag.axis, from: drag.start, to: point)
    var accepted = false
    document.edit(group: drag.group) { state in
      // A detached panel can edit, delete or replace the selection before its notification arrives.
      guard state == drag.expected,
            let index = state.scene.objects.firstIndex(where: { $0.id == drag.objectID }) else { return }
      accepted = true
      if state.scene.objects[index].transform == transform { return }
      state.scene.objects[index].transform = transform
      // Local panel observers run synchronously as soon as edit releases the lock.
      self.drag?.expected = state
    }
    if !accepted { endManipulation() }
  }

  private func endManipulation() {
    guard drag != nil else { return }
    drag = nil
    viewport?.requestOverlayRedraw()
  }

  private func frameSelection() {
    guard let object = document.snapshot.selectedObject, let viewport else { return }
    let size = viewport.getSize()
    camera.frame(object, aspect: size.x / max(size.y, 1))
  }
}
