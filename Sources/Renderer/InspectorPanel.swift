import Foundation
import MetalGraphicsLib
import MetalGraphicsRendering

/// A local text draft lets the user type incomplete numbers such as "-" or "0.".
/// Valid edits reach the scene immediately. Return or leaving the field ends the edit.
private final class EditField: SingleChildElement {
  let input: TextField
  private let change: (String, UUID) -> Void
  private var group = UUID()
  private var reporting = false
  private var canonical: String

  init(label: String = "", value: String, change: @escaping (String, UUID) -> Void) {
    canonical = value
    input = TextField(label, text: value)
    self.change = change
    super.init()
    child = input
    input.onTextChange = { [weak self] draft in
      guard let self, let context = self.input.context else { return }
      self.input.setText(draft, context)
      self.reporting = true
      self.change(draft, self.group)
      self.reporting = false
    }
    input.onEditingChanged = { [weak self] focused in
      if !focused { self?.finish() }
    }
    input.onSubmit = { [weak self] in self?.finish() }
  }

  func sync(_ value: String, _ context: UIContext) {
    guard canonical != value else { return }
    canonical = value
    if !reporting { input.setText(value, context) }
  }

  private func finish() {
    guard let context = input.context else { return }
    input.setText(canonical, context)
    group = UUID()
  }
}

/// An object property edited by one or three axis fields. Scalars use the x component.
private enum ObjectProperty: CaseIterable {
  case position, rotation, scale, color, emission, roughness, metallic, emissionStrength

  var axes: [String] {
    switch self {
    case .color, .emission: return ["R", "G", "B"]
    case .roughness: return ["Roughness"]
    case .metallic: return ["Metallic"]
    case .emissionStrength: return ["Strength"]
    default: return ["X", "Y", "Z"]
    }
  }
  var speed: Float {
    switch self {
    case .rotation: return 0.5
    case .color, .emission, .roughness, .metallic: return 0.004
    case .emissionStrength: return 0.05
    default: return 0.02
    }
  }
  var range: ClosedRange<Float>? {
    switch self {
    case .color, .emission, .roughness, .metallic: return 0...1
    case .emissionStrength: return 0...100
    default: return nil
    }
  }

  func value(in state: SceneDocument.State) -> SIMD3<Float> {
    guard let object = state.selectedObject else { return self == .scale ? .one : .zero }
    switch self {
    case .position: return object.transform.position
    case .rotation: return object.transform.rotation
    case .scale: return object.transform.scale
    case .color: return object.material.baseColor
    case .emission: return object.material.emission
    case .roughness: return [object.material.roughness, 0, 0]
    case .metallic: return [object.material.metallic, 0, 0]
    case .emissionStrength: return [object.material.emissionStrength, 0, 0]
    }
  }

  func set(_ value: Float, axis: Int, document: SceneDocument, object: UUID?, group: UUID) {
    guard value.isFinite, range?.contains(value) ?? true, let object else { return }
    document.editObject(object, group: group) { selected in
      switch self {
      case .position: selected.transform.position[axis] = value
      case .rotation: selected.transform.rotation[axis] = value
      case .scale: if value != 0 { selected.transform.scale[axis] = value }
      case .color: selected.material.baseColor[axis] = value
      case .emission: selected.material.emission[axis] = value
      case .roughness: selected.material.roughness = value
      case .metallic: selected.material.metallic = value
      case .emissionStrength: selected.material.emissionStrength = value
      }
    }
  }
}

/// A light property edited by one or three axis fields. Scalars use the x component.
private enum LightProperty: CaseIterable {
  case direction, position, color, intensity, range, spotAngle

  var axes: [String] {
    switch self {
    case .color: return ["R", "G", "B"]
    case .intensity: return ["Intensity"]
    case .range: return ["Range"]
    case .spotAngle: return ["Degrees"]
    default: return ["X", "Y", "Z"]
    }
  }
  var speed: Float {
    switch self {
    case .color: return 0.004
    case .spotAngle: return 0.2
    case .intensity, .range: return 0.05
    default: return 0.02
    }
  }
  var range: ClosedRange<Float>? {
    switch self {
    case .color: return 0...1
    case .intensity: return 0...10000
    case .range: return 0.01...10000
    case .spotAngle: return 1...89
    default: return nil
    }
  }

  func value(of light: SceneLight) -> SIMD3<Float> {
    switch self {
    case .direction: return light.direction
    case .position: return light.position
    case .color: return light.color
    case .intensity: return [light.intensity, 0, 0]
    case .range: return [light.range, 0, 0]
    case .spotAngle: return [light.spotAngle, 0, 0]
    }
  }

  func set(_ value: Float, axis: Int, in light: inout SceneLight) {
    guard value.isFinite, range?.contains(value) ?? true else { return }
    switch self {
    case .direction:
      var direction = light.direction
      direction[axis] = value
      if direction != .zero { light.direction = direction }
    case .position: light.position[axis] = value
    case .color: light.color[axis] = value
    case .intensity: light.intensity = value
    case .range: light.range = value
    case .spotAngle: light.spotAngle = value
    }
  }
}

private final class AxisField: SingleChildElement {
  private var value: Float
  private let field: EditField

  init(label: String, speed: Float, range: ClosedRange<Float>?, value: Float, write: @escaping (Float, UUID) -> Void) {
    self.value = value
    field = EditField(value: Self.format(value)) { draft, group in
      if let number = Float(draft) { write(number, group) }
    }
    super.init()
    var dragStart: Float?
    var dragID = UUID()
    let drag = DragGesture(minimumDistance: 1).onChanged { [weak self] gesture in
      guard let self else { return }
      if dragStart == nil { dragStart = self.value; dragID = UUID() }
      if let dragStart {
        var next = dragStart + gesture.translation.x * speed
        if let range { next = min(max(next, range.lowerBound), range.upperBound) }
        write(next, dragID)
      }
    }.onEnded { _ in dragStart = nil }
    child = VStack(alignment: .leading, spacing: 2) {
      Text(label).font(.caption).foregroundColor(.secondaryLabel)
        .frame(maxWidth: .infinity, alignment: .leading)
        .gesture(drag).pointerStyle(.columnResize)
        .help("Drag horizontally to adjust " + label)
      field.frame(maxWidth: .infinity)
    }
  }

  func sync(_ value: Float, _ context: UIContext) {
    guard self.value != value else { return }
    self.value = value
    field.sync(Self.format(value), context)
  }

  private static func format(_ value: Float) -> String {
    String(format: "%.5g", Double(value))
  }
}

private struct LightSignature: Equatable {
  var id: UUID
  var kind: SceneLightKind
}

/// The fields of one light, kept to sync their values without rebuilding.
private struct LightControls {
  var name: EditField?
  var axes: [LightProperty: [AxisField]] = [:]
  var casts: Toggle?
}

final class InspectorPanel: DocumentPanel {
  private var selection: UUID?
  private var selectionCount = 0
  private var lightSignature: [LightSignature] = []
  private var expandedLights: Set<UUID> = []
  private var name: EditField?
  private var axes: [ObjectProperty: [AxisField]] = [:]
  private var lightControls: [UUID: LightControls] = [:]
  private var shadows: Toggle!

  override init() {
    super.init()
    child = build(document.snapshot)
  }

  override func refresh(_ state: SceneDocument.State, _ context: UIContext) {
    let signature = state.scene.lights.map { LightSignature(id: $0.id, kind: $0.kind) }
    if selection != state.selection || selectionCount != state.selectedIDs.count || lightSignature != signature {
      setChild(build(state), context)
      return
    }
    if let object = state.selectedObject { name?.sync(object.name, context) }
    for (property, fields) in axes {
      let vector = property.value(in: state)
      for (i, field) in fields.enumerated() { field.sync(vector[i], context) }
    }
    for light in state.scene.lights {
      guard let controls = lightControls[light.id] else { continue }
      controls.name?.sync(light.name, context)
      for (property, fields) in controls.axes {
        let vector = property.value(of: light)
        for (i, field) in fields.enumerated() { field.sync(vector[i], context) }
      }
      controls.casts?.setIsOn(light.castsShadows, context)
    }
    shadows.setIsOn(state.scene.shadowsEnabled, context)
  }

  private func build(_ state: SceneDocument.State) -> UIElement {
    selection = state.selection
    selectionCount = state.selectedIDs.count
    lightSignature = state.scene.lights.map { LightSignature(id: $0.id, kind: $0.kind) }
    expandedLights.formIntersection(Set(lightSignature.map(\.id)))
    axes.removeAll()
    lightControls.removeAll()
    name = nil
    shadows = Toggle("Ray-traced shadows", isOn: state.scene.shadowsEnabled) { [document] enabled in
      document.edit { $0.scene.shadowsEnabled = enabled }
    }
    let lights = VList(alignment: .leading, spacing: 8, items: state.scene.lights) { [unowned self] light in
      self.lightGroup(light)
    }
    return Form {
      if let object = state.selectedObject {
        Section(state.selectedIDs.count > 1 ? "Primary object · \(state.selectedIDs.count) selected" : "Object") {
          objectName(object)
        }
        Section("Transform", footer: "Drag an axis label to adjust its value.") {
          vector(.position, "Position", state)
          vector(.rotation, "Rotation (degrees)", state)
          vector(.scale, "Scale", state)
        }
        Section("Material") {
          vector(.color, "Base color (sRGB)", state)
          vector(.roughness, "Roughness", state)
          vector(.metallic, "Metallic", state)
          vector(.emission, "Emission color (sRGB)", state)
          vector(.emissionStrength, "Emission strength", state)
        }
      } else {
        Section("Object") { Text("Select an object to edit its properties.").font(.subheadline) }
      }
      Section("Lights") {
        shadows
        lights
        Menu("Add Light") { [document] in
          // Made afresh on every open, so the limit is read when the menu shows.
          let full = document.snapshot.scene.lights.count >= RenderScene.maxLights
          MenuItem("Directional", disabled: full) { document.addLight(.directional) }
          MenuItem("Point", disabled: full) { document.addLight(.point) }
          MenuItem("Spot", disabled: full) { document.addLight(.spot) }
        }
      }
    }
  }

  private func objectName(_ object: SceneObject) -> UIElement {
    let field = EditField(label: "Name", value: object.name) { [document] value, group in
      guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
      document.editObject(object.id, group: group) { $0.name = value }
    }
    name = field
    return field
  }

  private func vector(_ property: ObjectProperty, _ title: String, _ state: SceneDocument.State) -> UIElement {
    let value = property.value(in: state)
    let id = state.selection
    let fields = property.axes.indices.map { axis in
      AxisField(label: property.axes[axis], speed: property.speed, range: property.range, value: value[axis]) {
        [document] value, group in
        property.set(value, axis: axis, document: document, object: id, group: group)
      }
    }
    axes[property] = fields
    return fieldRow(title, fields)
  }

  private func fieldRow(_ title: String, _ fields: [AxisField]) -> UIElement {
    // A scalar's own caption names it, so only vectors get a title above their fields.
    if fields.count == 1 { return fields[0].frame(maxWidth: .infinity, alignment: .leading) }
    return VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.subheadline)
      HStack(spacing: 6) { fields[0]; fields[1]; fields[2] }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func lightField(_ light: SceneLight, _ property: LightProperty, _ title: String,
                          _ controls: inout LightControls) -> UIElement {
    let value = property.value(of: light)
    let id = light.id
    let fields = property.axes.indices.map { axis in
      AxisField(label: property.axes[axis], speed: property.speed, range: property.range, value: value[axis]) {
        [document] value, group in
        document.editLight(id, group: group) { property.set(value, axis: axis, in: &$0) }
      }
    }
    controls.axes[property] = fields
    return fieldRow(title, fields)
  }

  private func lightGroup(_ light: SceneLight) -> UIElement {
    let id = light.id
    var controls = LightControls()
    let kind = Picker("Kind", selection: light.kind, onSelectionChange: { [document] tag in
      guard let kind = tag.base as? SceneLightKind else { return }
      document.editLight(id) { light in
        // Directional lights point toward the light, spots the way they shine: keep the beam's way.
        if (light.kind == .directional && kind == .spot) || (light.kind == .spot && kind == .directional) {
          light.direction = -light.direction
        }
        light.kind = kind
      }
    }) {
      Text("Directional").tag(SceneLightKind.directional)
      Text("Point").tag(SceneLightKind.point)
      Text("Spot").tag(SceneLightKind.spot)
    }
    let nameField = EditField(label: "Name", value: light.name) { [document] value, group in
      guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
      document.editLight(id, group: group) { $0.name = value }
    }
    controls.name = nameField
    let casts = Toggle("Casts shadows", isOn: light.castsShadows) { [document] enabled in
      document.editLight(id) { $0.castsShadows = enabled }
    }
    controls.casts = casts
    let direction: UIElement? = light.kind != .point
      ? lightField(light, .direction, light.kind == .spot ? "Direction (shines toward)" : "Direction toward light", &controls)
      : nil
    let position: UIElement? = light.kind != .directional ? lightField(light, .position, "Position", &controls) : nil
    let color = lightField(light, .color, "Color (sRGB)", &controls)
    let intensity = lightField(light, .intensity, "Intensity", &controls)
    let range: UIElement? = light.kind != .directional ? lightField(light, .range, "Range", &controls) : nil
    let spotAngle: UIElement? = light.kind == .spot ? lightField(light, .spotAngle, "Spot angle", &controls) : nil
    lightControls[id] = controls
    let group = DisclosureGroup(light.name, isExpanded: expandedLights.contains(id), onIsExpandedChange: nil) {
      kind
      nameField
      if let direction { direction }
      if let position { position }
      color
      intensity
      if let range { range }
      if let spotAngle { spotAngle }
      casts
      Button("Remove Light", role: .destructive) { [document] in document.removeLight(id) }.buttonStyle(.bordered)
    }
    // The group reports a tap; the panel opens or closes it and remembers which are open.
    group.onIsExpandedChange = { [weak self, weak group] (expanded: Bool) in
      guard let self, let group, let context = self.context else { return }
      if expanded { expandedLights.insert(id) } else { expandedLights.remove(id) }
      group.setIsExpanded(expanded, context)
    }
    return group
  }
}
