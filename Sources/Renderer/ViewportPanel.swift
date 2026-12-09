import Foundation
import MetalGraphicsLib
import MetalGraphicsRendering
import MetalGraphicsAutomation
import GameController
import simd

final class ViewportPanel: DocumentPanel, @unchecked Sendable {
  let automationID: String
  private let automationToken = UUID()
  private let storage: UISceneStorage?
  private static let optionsKey = "viewport.options"
  /// What this viewport draws besides the scene; saved in the panel's storage.
  private(set) var options: ViewportOptions

  override func mount(_ context: UIContext) {
    super.mount(context)
    AgentHover.shared.changes.add(self, token: 1)
    RendererTools.shared.changes.add(self, token: 2)
    RendererCameras.shared.register(id: automationID, token: automationToken, camera: storedCamera, options: options,
                                    gpu: gpuReader) { [weak self] name, arguments in
      guard let self, self.context != nil else { throw AutomationError("viewport_unavailable", "Viewport is no longer mounted.") }
      return try self.automateCamera(name, arguments: arguments)
    }
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    if token == 2 {
      // The title row's tool changed: a drag with the old handles ends, the gizmo is redrawn.
      endManipulation()
      viewport?.requestOverlayRedraw()
      return
    }
    guard token == 1 else { return super.__modelDidChange(token, animated) }
    // A chat chip under the pointer outlines its object.
    let hovered = AgentHover.shared.objectID
    guard hovered != lastHovered else { return }
    lastHovered = hovered
    if options.hover { viewport?.requestRedraw() }
  }

  override func unmount(_ context: UIContext) {
    AgentHover.shared.changes.remove(self)
    RendererTools.shared.changes.remove(self)
    storedCamera = RendererCameras.shared.remove(id: automationID, token: automationToken) ?? storedCamera
    super.unmount(context)
  }

  private func automateCamera(_ name: String, arguments a: AutomationValue) throws -> AutomationValue {
    var next = camera
    switch name {
    case "inspect": return try cameraSnapshot()
    case "_refresh":
      endManipulation()
      gizmo?.setCamera(camera)
      viewport?.requestRedraw()
      return try cameraSnapshot()
    case "setShading":
      var next = options
      next.shading = try RendererAutomation.shading(a["shading"])
      setOptions(next)
      return try viewportSnapshot()
    case "setOverlays":
      var next = options
      for key in ["grid", "gizmos", "hover"] where a.object?[key] != nil {
        guard let value = a[key].bool else { throw RendererAutomation.invalid("\(key) must be a boolean.") }
        switch key {
        case "grid": next.grid = value
        case "gizmos": next.gizmos = value
        default: next.hover = value
        }
      }
      setOptions(next)
      return try viewportSnapshot()
    case "setProjection":
      next.projection = try RendererAutomation.projection(a["projection"])
    case "snap":
      let angles = OrbitCamera.angles(lookingFrom: try RendererAutomation.axis(a["axis"]))
      next.setAngles(yaw: angles.yaw, pitch: angles.pitch)
    case "set":
      let target = a.object?["target"] == nil ? camera.target : try RendererAutomation.vector(a["target"], field: "target")
      let distance = a.object?["distance"] == nil ? camera.distance : try RendererAutomation.scalar(a["distance"], field: "distance")
      let yaw = a.object?["yaw"] == nil ? camera.yaw : try RendererAutomation.scalar(a["yaw"], field: "yaw")
      let pitch = a.object?["pitch"] == nil ? camera.pitch : try RendererAutomation.scalar(a["pitch"], field: "pitch")
      guard distance >= 0.05, distance <= 10000, abs(pitch) <= .pi / 2 + 1e-5 else {
        throw RendererAutomation.invalid("distance must be 0.05...10000; pitch must be within ±π/2 radians.")
      }
      let projection = a.object?["projection"] == nil ? camera.projection : try RendererAutomation.projection(a["projection"])
      next = OrbitCamera(target: target, distance: distance, yaw: yaw, pitch: pitch, projection: projection)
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

  /// The camera's snapshot with the viewport's shading and overlay flags.
  private func viewportSnapshot() throws -> AutomationValue {
    var values = try cameraSnapshot().object ?? [:]
    values.merge(options.automationValue.object ?? [:]) { $1 }
    return .object(values)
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
        gizmo?.setCamera(newValue)
        viewport?.requestRedraw()
      }
    }
  }
  /// The handles the title row's tool shows, if any: none for Select or with Gizmos off.
  private var gizmoTool: TransformTool? { options.gizmos ? RendererTools.shared.tool.transform : nil }
  private var overlay = GizmoOverlay()
  private var drag: HandleDrag?
  private var viewport: RenderViewport?
  private var gizmo: ViewGizmo?
  private var lastState: SceneDocument.State?
  private var selectedIDs: Set<UUID> = []
  private var lastHovered: UUID?

  // The glass overlays: built once, changed only by the setters below.
  private let shadingText: Text
  private let statsText = Text("GPU — · 0 objects · 0 lights").font(.caption).foregroundColor(.secondaryLabel)
  private var gridChip: ToggleChip!
  private var gizmosChip: ToggleChip!
  private var shadowsChip: ToggleChip!
  private var hoverChip: ToggleChip!
  /// The overlays' fade while the camera is being moved.
  private var fades: [EffectElement] = []
  private var gpuMilliseconds: Double?
  /// The engine's GPU time, for the app graph.
  private let gpuReader = GPUTimeReader()
  private var problem = ""
  private var counts = (objects: 0, lights: 0)

  init(automationID: String = UUID().uuidString, storage: UISceneStorage? = nil) {
    self.automationID = automationID
    self.storage = storage
    self.options = storage?.value(Self.optionsKey, default: ViewportOptions())
      ?? UIStorage.value("viewport.\(automationID).options", default: ViewportOptions())
    self.shadingText = Text(options.shading.title)
    super.init()
    do {
      let engine = try SceneGPU(device: GPUDevice.main)
      gpuReader.engine = engine
      let viewport = RenderViewport { [weak self] size in
        guard let self else { throw CancellationError() }
        let state = self.document.snapshot
        let options = self.options
        let frame = try engine.render(scene: state.scene, camera: self.camera, selected: state.selection,
                                      selectedIDs: self.selectedIDs, hovered: options.hover ? self.lastHovered : nil,
                                      options: SceneDrawOptions(shading: options.shading, grid: options.grid),
                                      pixelSize: size)
        if !self.problem.isEmpty { self.problem = ""; self.updateStats() }
        return frame
      }
      self.viewport = viewport
      viewport.drawOverlay = { [weak self] renderer, origin, size, scale, opacity in
        guard let self, let tool = self.gizmoTool, let transform = self.lastState?.selectedObject?.transform,
              let gizmo = self.overlay.geometry(tool: tool, transform: transform, camera: self.camera, size: size)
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
      viewport.onKey = { [weak self] press in self?.handleKey(press) ?? false }
      viewport.onNavigatingChanged = { [weak self] navigating in self?.setNavigating(navigating) }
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
        guard let self else { return }
        self.problem = error.localizedDescription
        self.updateStats()
      }
      let executor = ThreadState.current.executor
      engine.onGPUTime = { [weak self] milliseconds in
        executor.post { [weak self] in
          guard let self, self.context != nil else { return }
          self.gpuMilliseconds = milliseconds
          self.updateStats()
        }
      }
      child = buildOverlays(over: viewport)
    } catch {
      child = Text(error.localizedDescription).foregroundColor(.destructive).padding(16)
    }
  }

  // MARK: Overlays

  private static let inset: Float = 10

  private func fading(_ element: UIElement) -> EffectElement {
    let effect = EffectElement { element }
    fades.append(effect)
    return effect
  }

  private func buildOverlays(over viewport: RenderViewport) -> UIElement {
    let radii = Theme.current.radii
    let shading = LabelMenu(style: .plain, items: { [weak self] in self?.shadingItems() ?? [] }) {
      Image(icon: .shading).foregroundColor(.secondaryLabel)
      shadingText
      Image(icon: .chevronDown).foregroundColor(.secondaryLabel)
    }
    let shadingPill = shading.padding(Inset(vertical: 2, horizontal: 6))
      .glass(.popover, in: .rect(cornerRadius: radii.md))

    let gizmo = ViewGizmo(camera: storedCamera)
    gizmo.onAngles = { [weak self] yaw, pitch in
      guard let self else { return }
      var next = self.camera
      next.setAngles(yaw: yaw, pitch: pitch)
      self.camera = next
    }
    gizmo.onToggleProjection = { [weak self] in
      guard let self else { return }
      var next = self.camera
      next.toggleProjection()
      self.camera = next
    }
    self.gizmo = gizmo
    let gizmoHit = gizmo
      .onContinuousHover { [weak gizmo] phase in
        switch phase {
        case .active(let point): gizmo?.setHover(gizmo?.hit(at: point))
        case .ended: gizmo?.setHover(nil)
        }
      }
      .onTapGesture(coordinateSpace: .local) { [weak gizmo] point in gizmo?.tap(at: point) }
    let gizmoPill = gizmoHit.glass(.popover, in: .rect(cornerRadius: radii.lg))
      .help("Click an axis to look along it · the centre switches perspective and orthographic")

    let statsPill = statsText.padding(Inset(vertical: 5, horizontal: 10))
      .glass(.popover, in: .rect(cornerRadius: radii.md))
      .help("RMB + WASD/QE fly · Shift faster · ⌘-click select · F frame · Alt-drag orbit · Q W E R tools · ⌥1-5 shading")

    gridChip = ToggleChip("Grid", isOn: options.grid) { [weak self] on in self?.update { $0.grid = on } }
    gizmosChip = ToggleChip("Gizmos", isOn: options.gizmos) { [weak self] on in self?.update { $0.gizmos = on } }
    shadowsChip = ToggleChip("Shadows", isOn: document.snapshot.scene.shadowsEnabled) { [weak self] on in
      self?.document.edit { $0.scene.shadowsEnabled = on }
    }
    hoverChip = ToggleChip("Hover", isOn: options.hover) { [weak self] on in self?.update { $0.hover = on } }
    let chipsPill = HStack(spacing: 2) { gridChip; gizmosChip; shadowsChip; hoverChip }
      .padding(3).glass(.popover, in: .rect(cornerRadius: radii.md))

    let inset = Self.inset
    return viewport.clipped().frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay(alignment: .topLeading) { fading(shadingPill).padding(inset) }
      .overlay(alignment: .topTrailing) { fading(gizmoPill).padding(inset) }
      .overlay(alignment: .bottomLeading) { fading(statsPill).padding(inset) }
      .overlay(alignment: .bottomTrailing) { fading(chipsPill).padding(inset) }
  }

  private func shadingItems() -> [UIElement] {
    SceneShading.allCases.enumerated().map { index, mode in
      MenuItem(mode.title, checked: mode == options.shading, shortcut: "⌥\(index + 1)") { [weak self] in
        self?.update { $0.shading = mode }
      }
    }
  }

  /// Changes the viewport's options; a no-op for no change.
  private func update(_ change: (inout ViewportOptions) -> Void) {
    var next = options
    change(&next)
    setOptions(next)
  }

  func setOptions(_ next: ViewportOptions) {
    guard next != options else { return }
    let previous = options
    options = next
    if let storage { storage.set(next, for: Self.optionsKey) }
    else { UIStorage.set(next, for: "viewport.\(automationID).options") }
    RendererCameras.shared.updateOptions(id: automationID, options: next, token: automationToken)
    if let context {
      shadingText.setText(next.shading.title, context)
      gridChip.setIsOn(next.grid, context)
      gizmosChip.setIsOn(next.gizmos, context)
      hoverChip.setIsOn(next.hover, context)
    }
    endManipulation()
    // The scene is drawn again for what it shows; the handles alone repaint the overlay.
    if previous.shading != next.shading || previous.grid != next.grid || previous.hover != next.hover {
      viewport?.requestRedraw()
    } else {
      viewport?.requestOverlayRedraw()
    }
  }

  private func updateStats() {
    guard let context else { return }
    let gpu = gpuMilliseconds.map { String(format: "GPU %.2f ms", $0) } ?? "GPU —"
    var text = "\(gpu) · \(counts.objects) \(counts.objects == 1 ? "object" : "objects")"
      + " · \(counts.lights) \(counts.lights == 1 ? "light" : "lights")"
    if !problem.isEmpty { text += " · " + problem }
    statsText.setText(text, context)
  }

  /// The overlays dim while the camera moves, and come back after.
  private func setNavigating(_ navigating: Bool) {
    guard let context else { return }
    for fade in fades { fade.setOpacity(navigating ? 0.3 : 1, context, animation: Theme.current.motion.hover) }
  }

  /// Q W E R pick the tool, ⌥1…⌥5 this viewport's shading. Flying is not offered keys: there
  /// Q and E move.
  private func handleKey(_ press: KeyPress) -> Bool {
    RendererKeys.handle(press) { [weak self] mode in self?.update { $0.shading = mode } }
  }

  override func refresh(_ state: SceneDocument.State, _ context: UIContext) {
    guard let viewport, state != lastState else { return }
    if let drag, state != drag.expected { endManipulation() }
    if lastState?.selectedIDs != state.selectedIDs { selectedIDs = Set(state.selectedIDs) }
    lastState = state
    let next = (state.scene.objects.count, state.scene.lights.count)
    if next != counts { counts = next; updateStats() }
    shadowsChip.setIsOn(state.scene.shadowsEnabled, context)
    viewport.requestRedraw()
  }

  private func beginManipulation(at point: SIMD2<Float>, size: SIMD2<Float>) -> Bool {
    let state = document.snapshot
    guard let tool = gizmoTool, let object = state.selectedObject,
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

/// The studio's keys, wherever the focus is: Q W E R pick the title row's tool and ⌥1…⌥5 the
/// shading. A text field takes its typed letters first, so they reach this only when nothing
/// else used them.
enum RendererKeys {
  static func handle(_ press: KeyPress, shading: (SceneShading) -> Void) -> Bool {
    let held = press.modifiers.intersection([.command, .control, .option, .shift, .function])
    if held == .option {
      let digits: [GCKeyCode] = [.one, .two, .three, .four, .five]
      guard let index = press.keyCode.flatMap({ digits.firstIndex(of: $0) }) else { return false }
      shading(SceneShading.allCases[index])
      return true
    }
    guard held.isEmpty else { return false }
    switch press.keyCode {
    case .keyQ: RendererTools.shared.setTool(.select)
    case .keyW: RendererTools.shared.setTool(.move)
    case .keyE: RendererTools.shared.setTool(.rotate)
    case .keyR: RendererTools.shared.setTool(.scale)
    default: return false
    }
    return true
  }

  /// For a press no viewport took: the shading goes to the viewport used last.
  static func handleInWindow(_ press: KeyPress) -> KeyPress.Result {
    let handled = handle(press) { mode in
      guard let id = RendererCameras.shared.activeViewportID else { return }
      Task { @MainActor in
        _ = try? await RendererCameras.shared.perform(
          "setShading", arguments: ["viewportID": .string(id), "shading": .string(mode.rawValue)])
      }
    }
    return handled ? .handled : .ignored
  }
}
