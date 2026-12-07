import Foundation
import MetalGraphicsLib
import MetalGraphicsRendering
import simd

/// What the light editor rebuilds on: another light, or another kind of it.
private struct LightEditorSignature: Equatable {
  var id: UUID?
  var kind: SceneLightKind?
}

/// The fields of the light being edited, kept to sync their values without rebuilding.
private struct LightControls {
  var axes: [LightProperty: [AxisField]] = [:]
  var color: ColorField?
  var intensity: ValueSlider?
  var range: ValueSlider?
  var angle: ValueSlider?
  var casts: Toggle?
}

/// The Lights rail panel: the scene's lights, the shadows switch and the selected light's
/// editor.
final class LightsPanel: DocumentPanel {
  private var rows: [UUID: NamedRow] = [:]
  private var list: VList<SceneLight>!
  private var header: PanelHeader!
  private var shadows: Toggle!
  private var shownIDs: [UUID] = []
  private var editorSignature = LightEditorSignature()
  private var controls = LightControls()
  private let editor = SingleChildElement()

  override init() {
    super.init()
    build()
  }

  override init(document: SceneDocument) {
    super.init(document: document)
    build()
  }

  private static func detail(_ kind: SceneLightKind) -> String {
    switch kind {
    case .directional: "Directional"
    case .point: "Point"
    case .spot: "Spot"
    }
  }

  private static func letter(_ kind: SceneLightKind) -> String {
    switch kind {
    case .directional: "D"
    case .point: "P"
    case .spot: "S"
    }
  }

  private static func count(_ n: Int) -> String { "\(n) of \(RenderScene.maxLights)" }

  private func build() {
    let state = document.snapshot
    shownIDs = state.scene.lights.map(\.id)
    header = PanelHeader("Lights", detail: Self.count(state.scene.lights.count), trailing: IconMenuButton(help: "Add light") { [document] in
      // Made afresh on every open, so the limit is read when the menu shows.
      let full = document.snapshot.scene.lights.count >= RenderScene.maxLights
      MenuItem("Directional", disabled: full) { document.addLight(.directional) }
      MenuItem("Point", disabled: full) { document.addLight(.point) }
      MenuItem("Spot", disabled: full) { document.addLight(.spot) }
    })
    shadows = Toggle("Ray-traced shadows", isOn: state.scene.shadowsEnabled) { [document] enabled in
      document.edit { $0.scene.shadowsEnabled = enabled }
    }
    list = VList(alignment: .leading, spacing: 0, items: state.scene.lights) { [weak self] light in
      guard let self else { return EmptyElement() }
      return self.makeRow(light)
    }
    editor.child = makeEditor(state)
    child = VStack(alignment: .leading, spacing: 0) {
      header
      shadows.padding(Inset(vertical: 8, horizontal: 14))
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          list
          editor
        }.padding(Inset(vertical: 0, horizontal: 4))
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func makeRow(_ light: SceneLight) -> UIElement {
    let id = light.id
    let row = NamedRow(
      id: id, name: light.name, letter: Self.letter(light.kind), color: .hue(.yellow), detail: Self.detail(light.kind),
      selected: document.snapshot.selectedLightID == id, reference: .light(id),
      menu: { [weak self] in self?.menuItems(for: id) ?? [] })
    row.onActivate = { [weak self] input in
      guard let self else { return }
      self.document.selectLight(id)
      if input.clickCount == 2 { row.beginRename() }
    }
    row.onRename = { [weak self] text in self?.document.renameLight(id, to: text) }
    rows[id] = row
    return row
  }

  private func menuItems(for id: UUID) -> [UIElement] {
    [
      MenuItem("Rename", shortcut: "\u{21A9}") { [weak self] in
        guard let self else { return }
        self.document.selectLight(id)
        self.rows[id]?.beginRename()
      },
      MenuItem("Duplicate") { [weak self] in self?.document.duplicateLight(id) },
      MenuItem("Reference in Chat") { AgentComposerInbox.shared.insert([.light(id)]) },
      MenuSeparator(),
      MenuItem("Delete", role: .destructive) { [weak self] in self?.document.removeLight(id) },
    ]
  }

  override func refresh(_ state: SceneDocument.State, _ context: UIContext) {
    let lights = state.scene.lights
    header.setDetail(Self.count(lights.count), context)
    shadows.setIsOn(state.scene.shadowsEnabled, context)
    let ids = lights.map(\.id)
    if shownIDs != ids {
      let present = Set(ids)
      rows = rows.filter { present.contains($0.key) }
      list.setItems(lights, context)
      shownIDs = ids
    }
    for light in lights {
      guard let row = rows[light.id] else { continue }
      row.setSelected(state.selectedLightID == light.id, context)
      row.setName(light.name, context)
      row.setDetail(Self.detail(light.kind), context)
      row.setBadge(letter: Self.letter(light.kind), color: .hue(.yellow), context)
    }
    let signature = LightEditorSignature(id: state.selectedLight?.id, kind: state.selectedLight?.kind)
    if signature != editorSignature {
      editor.setChild(makeEditor(state), context)
      return
    }
    guard let light = state.selectedLight else { return }
    for (property, fields) in controls.axes {
      let vector = property.value(of: light)
      for (i, field) in fields.enumerated() { field.sync(vector[i], context) }
    }
    controls.color?.sync(light.color, context)
    controls.intensity?.sync(light.intensity, context)
    controls.range?.sync(light.range, context)
    controls.angle?.sync(light.spotAngle, context)
    controls.casts?.setIsOn(light.castsShadows, context)
  }

  // MARK: Editor

  private func makeEditor(_ state: SceneDocument.State) -> UIElement {
    controls = LightControls()
    guard let light = state.selectedLight else {
      editorSignature = LightEditorSignature()
      return railLabel("Select a light to edit it.").padding(Inset(vertical: 8, horizontal: 10))
    }
    editorSignature = LightEditorSignature(id: light.id, kind: light.kind)
    let id = light.id
    let kind = Picker("", selection: light.kind, onSelectionChange: { [document] tag in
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
    let color = ColorField("Light color", color: light.color, showsHex: true) { [document] color, group in
      document.editLight(id, group: group) { $0.color = color }
    }
    controls.color = color
    let intensity = ValueSlider("Intensity", value: light.intensity, range: 0...(light.kind == .directional ? max(10, light.intensity) : max(100, light.intensity)), format: { String(format: "%.1f", Double($0)) }) {
      [document] value, group in document.editLight(id, group: group) { $0.intensity = value }
    }
    controls.intensity = intensity
    let casts = Toggle("Casts shadows", isOn: light.castsShadows) { [document] enabled in
      document.editLight(id) { $0.castsShadows = enabled }
    }
    controls.casts = casts
    let position: UIElement? = light.kind != .directional ? vector(light, .position, "Position", name: "Position") : nil
    let direction: UIElement? = light.kind != .point
      ? vector(light, .direction, light.kind == .spot ? "Direction (shines toward)" : "Direction toward light", name: "Direction") : nil
    var range: UIElement?
    if light.kind != .directional {
      let slider = ValueSlider("Range", value: light.range, range: 0.1...50, format: { String(format: "%.1f m", Double($0)) }) {
        [document] value, group in document.editLight(id, group: group) { $0.range = value }
      }
      controls.range = slider
      range = propertyRow("Range", slider)
    }
    var angle: UIElement?
    if light.kind == .spot {
      let slider = ValueSlider("Outer angle", value: light.spotAngle, range: 1...89, format: { String(format: "%.0f\u{00B0}", Double($0)) }) {
        [document] value, group in document.editLight(id, group: group) { $0.spotAngle = value }
      }
      controls.angle = slider
      angle = propertyRow("Outer angle", slider)
    }
    return VStack(alignment: .leading, spacing: 4) {
      Divider(thickness: 0.5)
      Text(light.name).font(.headline).lineLimit(1).padding(Inset(vertical: 4, horizontal: 0))
      propertyRow("Kind", kind)
      propertyRow("Color", color)
      propertyRow("Intensity", intensity)
      if let position { position }
      if let direction { direction }
      if let range { range }
      if let angle { angle }
      propertyRow("Shadows", HStack(spacing: 8) { casts })
    }.frame(maxWidth: .infinity, alignment: .leading).padding(Inset(vertical: 0, horizontal: 6))
  }

  /// `name` names its fields for automation: "Direction X".
  private func vector(_ light: SceneLight, _ property: LightProperty, _ title: String, name: String) -> UIElement {
    let value = property.value(of: light)
    let id = light.id
    let tints: [float4] = [.hue(.red), .hue(.green), .hue(.blue)]
    let fields = property.axes.indices.map { axis in
      AxisField(label: property.axes[axis], name: "\(name) \(property.axes[axis])", speed: property.speed,
                range: property.range, value: value[axis], tint: tints[axis], inline: true) { [document] value, group in
        document.editLight(id, group: group) { property.set(value, axis: axis, in: &$0) }
      }
    }
    controls.axes[property] = fields
    return VStack(alignment: .leading, spacing: 3) {
      railLabel(title)
      HStack(spacing: 4) { fields[0]; fields[1]; fields[2] }.frame(maxWidth: .infinity)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
