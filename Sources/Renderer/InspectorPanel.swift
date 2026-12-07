import Foundation
import MetalGraphicsLib
import MetalGraphicsRendering

/// A local text draft lets the user type incomplete numbers such as "-" or "0.".
/// Valid edits reach the scene immediately. Return or leaving the field ends the edit.
final class EditField: SingleChildElement {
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
enum ObjectProperty: CaseIterable {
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
enum LightProperty: CaseIterable {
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

/// A scrubbable value: a label (dragged sideways to adjust) and a text field. `inline` puts the
/// label before the field, tinted, as the Transform rows do; otherwise it sits above it. `name`
/// names the field for automation ("Position X"), as its own text is the number.
final class AxisField: SingleChildElement {
  /// The width of an inline scrub label, so its one letter is still a target worth aiming at.
  static let minScrubWidth: Float = 12

  private var value: Float
  private let field: EditField

  init(label: String, name: String, speed: Float, range: ClosedRange<Float>?, value: Float, tint: float4? = nil,
       inline: Bool = false, write: @escaping (Float, UUID) -> Void) {
    self.value = value
    field = EditField(value: Self.format(value)) { draft, group in
      if let number = Float(draft) { write(number, group) }
    }
    _ = field.input.accessibilityLabel(name)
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
    var caption = Text(label).font(inline ? Theme.current.typography.monoSmall : .caption)
    caption = caption.foregroundColor(tint ?? .secondaryLabel)
    // Inline, the label is one letter: a column of its own keeps it a target worth aiming at.
    let target: UIElement = inline ? caption.frame(width: Self.minScrubWidth, alignment: .leading) : caption
    let scrub = target.gesture(drag).pointerStyle(.columnResize).help("Drag horizontally to adjust " + name)
    if inline {
      // The label's own column leaves the gap to the field.
      child = HStack(spacing: 0) {
        scrub
        field.frame(maxWidth: .infinity)
      }.frame(maxWidth: .infinity)
    } else {
      child = VStack(alignment: .leading, spacing: 2) {
        scrub.frame(maxWidth: .infinity, alignment: .leading)
        field.frame(maxWidth: .infinity)
      }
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

/// Starts a new undo group when a value has not changed for half a second: `Slider` and
/// `ColorPicker` report each value but not when a drag begins or ends, so one drag (values
/// arriving every frame) is one step, a later one another.
final class EditGrouper {
  private var group = UUID()
  private var last: TimeInterval = -.infinity
  func next() -> UUID {
    let now = ProcessInfo.processInfo.systemUptime
    if now - last > 0.5 { group = UUID() }
    last = now
    return group
  }
}

/// A `Slider` with its value to the right. `label` names the slider for automation; its caption
/// is the row's (`propertyRow`).
final class ValueSlider: SingleChildElement {
  let slider: Slider
  private let valueText: Text
  private let format: (Float) -> String
  private let grouper = EditGrouper()

  init(_ label: String, value: Float, range: ClosedRange<Float>, format: @escaping (Float) -> String,
       write: @escaping (Float, UUID) -> Void) {
    slider = Slider("", value: value, in: range).accessibilityLabel(label)
    valueText = Text(format(value)).font(.callout).lineLimit(1)
    self.format = format
    super.init()
    slider.onValueChange = { [weak self] new in
      guard let self, let context = self.slider.context else { return }
      let value = Float(new)
      self.slider.setValue(new, context)
      self.valueText.setText(self.format(value), context)
      write(value, self.grouper.next())
    }
    child = HStack(spacing: 8) {
      slider.frame(maxWidth: .infinity)
      valueText.frame(width: 54, alignment: .trailing)
    }
  }

  func sync(_ value: Float, _ context: UIContext) {
    slider.setValue(value, context)
    valueText.setText(format(value), context)
  }
}

/// A `ColorPicker` well (its popover picks), with the colour's hex beside it when asked. `label`
/// names the well for automation.
final class ColorField: SingleChildElement {
  let picker: ColorPicker
  private let hex: Text?
  private let grouper = EditGrouper()

  static func hexString(_ color: SIMD3<Float>) -> String {
    func byte(_ v: Float) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    return String(format: "%02X%02X%02X", byte(color.x), byte(color.y), byte(color.z))
  }

  init(_ label: String, color: SIMD3<Float>, showsHex: Bool, write: @escaping (SIMD3<Float>, UUID) -> Void) {
    picker = ColorPicker("", selection: SIMD4(color, 1), supportsOpacity: false).accessibilityLabel(label)
    hex = showsHex ? Text(Self.hexString(color)).font(Theme.current.typography.monoSmall).lineLimit(1) : nil
    super.init()
    picker.onSelectionChange = { [weak self] new in
      guard let self, let context = self.picker.context else { return }
      let rgb = SIMD3(new.x, new.y, new.z)
      self.picker.setSelection(SIMD4(rgb, 1), context)
      self.hex?.setText(Self.hexString(rgb), context)
      write(rgb, self.grouper.next())
    }
    child = HStack(spacing: 8) {
      picker
      if let hex { hex }
    }
  }

  func sync(_ color: SIMD3<Float>, _ context: UIContext) {
    picker.setSelection(SIMD4(color, 1), context)
    hex?.setText(Self.hexString(color), context)
  }
}

/// A label column and its control(s): `Roughness  [slider] 0.60`.
func propertyRow(_ label: String, _ content: UIElement) -> UIElement {
  HStack(spacing: 8) {
    railLabel(label).frame(width: 64, alignment: .leading)
    content.frame(maxWidth: .infinity, alignment: .leading)
  }.frame(maxWidth: .infinity, minHeight: 26)
}


/// An object's name field: the draft is local; Return or leaving the field renames it as one
/// undo step (`renameObject`), and a name that cannot be used (empty) reverts.
private final class NameField: SingleChildElement {
  let input: TextField
  private var canonical: String

  init(name: String, commit: @escaping (String) -> Void) {
    canonical = name
    input = TextField("", text: name)
    super.init()
    input.onTextChange = { [weak self] draft in
      guard let self, let context = self.input.context else { return }
      self.input.setText(draft, context)
    }
    input.onSubmit = { [weak self] in
      guard let self else { return }
      commit(self.input.text)
    }
    input.onEditingChanged = { [weak self] focused in
      guard !focused, let self, let context = self.input.context else { return }
      commit(self.input.text)
      self.input.setText(self.canonical, context)
    }
    child = input.frame(maxWidth: .infinity)
  }

  func sync(_ name: String, _ context: UIContext) {
    guard canonical != name else { return }
    canonical = name
    if context.focused == nil { input.setText(name, context) }
  }
}

/// What the Inspector rebuilds on.
private struct InspectorSignature: Equatable {
  var selection: UUID?
  var count: Int
  var objects: Int
  var lights: Int
  var shape: SceneShape?
}

/// The Inspector rail panel: the selected object's name, Transform and Material.
final class InspectorPanel: DocumentPanel {
  private var signature: InspectorSignature?
  private var name: NameField?
  private var axes: [ObjectProperty: [AxisField]] = [:]
  private var baseColor: ColorField?
  private var emission: ColorField?
  private var sliders: [ObjectProperty: ValueSlider] = [:]
  private let body = SingleChildElement()

  override init() {
    super.init()
    build()
  }

  override init(document: SceneDocument) {
    super.init(document: document)
    build()
  }

  private func build() {
    let state = document.snapshot
    body.child = content(state)
    child = VStack(alignment: .leading, spacing: 0) {
      PanelHeader("Inspector")
      ScrollView { body.padding(Inset(vertical: 10, horizontal: 10)) }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private static func signature(_ state: SceneDocument.State) -> InspectorSignature {
    InspectorSignature(selection: state.selection, count: state.selectedIDs.count, objects: state.scene.objects.count,
                       lights: state.scene.lights.count, shape: state.selectedObject?.shape)
  }

  override func refresh(_ state: SceneDocument.State, _ context: UIContext) {
    if signature != Self.signature(state) {
      body.setChild(content(state), context)
      return
    }
    guard let object = state.selectedObject else { return }
    name?.sync(object.name, context)
    for (property, fields) in axes {
      let vector = property.value(in: state)
      for (i, field) in fields.enumerated() { field.sync(vector[i], context) }
    }
    baseColor?.sync(object.material.baseColor, context)
    emission?.sync(object.material.emission, context)
    for (property, slider) in sliders { slider.sync(property.value(in: state).x, context) }
  }

  private func content(_ state: SceneDocument.State) -> UIElement {
    signature = Self.signature(state)
    axes.removeAll()
    sliders.removeAll()
    name = nil
    baseColor = nil
    emission = nil
    guard let object = state.selectedObject else {
      let objects = state.scene.objects.count, lights = state.scene.lights.count
      return VStack(alignment: .leading, spacing: 4) {
        Text("No selection").font(.headline)
        railLabel("\(objects) \(objects == 1 ? "object" : "objects") \u{00B7} \(lights) \(lights == 1 ? "light" : "lights")")
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    let transform = DisclosureGroup("Transform", isExpanded: Self.isOpen("inspector.transform.open"), content: {
      VStack(alignment: .leading, spacing: 6) {
        vector(.position, "Position", state)
        vector(.rotation, "Rotation", state)
        vector(.scale, "Scale", state)
      }.frame(maxWidth: .infinity, alignment: .leading)
    })
    let material = DisclosureGroup("Material", isExpanded: Self.isOpen("inspector.material.open"), content: {
      VStack(alignment: .leading, spacing: 4) {
        propertyRow("Color", baseColorField(object))
        propertyRow("Roughness", slider("Roughness", .roughness, 0...1, state, format: { String(format: "%.2f", Double($0)) }))
        propertyRow("Metallic", slider("Metallic", .metallic, 0...1, state, format: { String(format: "%.2f", Double($0)) }))
        propertyRow("Emission", emissionRow(object, state))
      }.frame(maxWidth: .infinity, alignment: .leading)
    })
    Self.remember(transform, "inspector.transform.open")
    Self.remember(material, "inspector.material.open")
    return VStack(alignment: .leading, spacing: 10) {
      objectHeader(object, state)
      transform
      material
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  enum Folded: String { case open, closed }
  private static func isOpen(_ key: String) -> Bool { UIStorage.value(key, default: Folded.open) == .open }

  /// The group reports a tap; the panel opens or closes it and remembers which are open.
  private static func remember(_ group: DisclosureGroup, _ key: String) {
    group.onIsExpandedChange = { [weak group] expanded in
      guard let group, let context = group.context else { return }
      group.setIsExpanded(expanded, context)
      UIStorage.set(expanded ? Folded.open : Folded.closed, for: key)
    }
  }

  private func objectHeader(_ object: SceneObject, _ state: SceneDocument.State) -> UIElement {
    let id = object.id
    let field = NameField(name: object.name) { [document] text in document.renameObject(id, to: text) }
    name = field
    let letter = String(object.shape.rawValue.prefix(1)).uppercased()
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        KindBadge(letter, color: SIMD4(object.color, 1))
        field
        railLabel(object.shape.rawValue.capitalized)
      }.frame(maxWidth: .infinity)
      if state.selectedIDs.count > 1 { railLabel("Primary of \(state.selectedIDs.count) selected") }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func vector(_ property: ObjectProperty, _ title: String, _ state: SceneDocument.State) -> UIElement {
    let value = property.value(in: state)
    let id = state.selection
    let tints: [float4] = [.hue(.red), .hue(.green), .hue(.blue)]
    let fields = property.axes.indices.map { axis in
      AxisField(label: property.axes[axis], name: "\(title) \(property.axes[axis])", speed: property.speed,
                range: property.range, value: value[axis], tint: tints[axis], inline: true) { [document] value, group in
        property.set(value, axis: axis, document: document, object: id, group: group)
      }
    }
    axes[property] = fields
    return VStack(alignment: .leading, spacing: 3) {
      railLabel(title)
      HStack(spacing: 4) { fields[0]; fields[1]; fields[2] }.frame(maxWidth: .infinity)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func slider(_ label: String, _ property: ObjectProperty, _ range: ClosedRange<Float>, _ state: SceneDocument.State,
                      format: @escaping (Float) -> String) -> UIElement {
    let id = state.selection
    let slider = ValueSlider(label, value: property.value(in: state).x, range: range, format: format) { [document] value, group in
      property.set(value, axis: 0, document: document, object: id, group: group)
    }
    sliders[property] = slider
    return slider
  }

  private func baseColorField(_ object: SceneObject) -> UIElement {
    let id = object.id
    let field = ColorField("Base color", color: object.material.baseColor, showsHex: true) { [document] color, group in
      document.editObject(id, group: group) { $0.material.baseColor = color }
    }
    baseColor = field
    return field
  }

  private func emissionRow(_ object: SceneObject, _ state: SceneDocument.State) -> UIElement {
    let id = object.id
    let well = ColorField("Emission color", color: object.material.emission, showsHex: false) { [document] color, group in
      document.editObject(id, group: group) { $0.material.emission = color }
    }
    emission = well
    let strength = slider("Emission strength", .emissionStrength, 0...100, state, format: { String(format: "%.0f", Double($0)) })
    return HStack(spacing: 8) { well; strength.frame(maxWidth: .infinity) }
  }
}
