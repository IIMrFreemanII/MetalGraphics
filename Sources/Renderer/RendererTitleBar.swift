import Foundation
import MetalGraphicsLib
import MetalGraphicsRendering
import simd

/// The scenes opened or saved lately, most recent first, kept in `UserDefaults`. Missing files
/// are dropped when the list is read.
enum RecentScenes {
  static let key = "renderer.recentScenes"
  static let limit = 10
  /// Swapped for a private suite by tests.
  nonisolated(unsafe) static var defaults: UserDefaults = UIStorage.defaults

  static func urls() -> [URL] {
    let paths = defaults.stringArray(forKey: key) ?? []
    return paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  static func push(_ url: URL) {
    let path = url.standardizedFileURL.path
    var paths = (defaults.stringArray(forKey: key) ?? []).filter { $0 != path }
    paths.insert(path, at: 0)
    defaults.set(Array(paths.prefix(limit)), forKey: key)
  }
}

/// Records where layout put its content: the title row's controls, so the gaps between them
/// can be reported as window drag regions.
final class TitleBarProbe: SingleChildElement {
  private(set) var origin = SIMD2<Float>.zero
  private(set) var extent = SIMD2<Float>.zero

  private let clearsTrafficLights: Bool

  /// `clearsTrafficLights`: placed no further left than the window keeps for them.
  init(_ content: UIElement, clearsTrafficLights: Bool = false) {
    self.clearsTrafficLights = clearsTrafficLights
    super.init()
    child = content
  }

  override func calcSize(_ proposal: ProposedSize) -> SIMD2<Float> {
    extent = super.calcSize(proposal)
    return extent
  }

  override func calcPosition(_ position: SIMD2<Float>) {
    var position = position
    if clearsTrafficLights { position.x = max(position.x, TitleBarInsets.current.leading) }
    origin = position
    super.calcPosition(position)
  }
}

/// The 52 pt row over the dock area: the scene's name and file menu, the tool picker and Add.
/// Its empty parts drag the window. Observes the document and the tool like a panel.
final class RendererTitleBar: DocumentPanel {
  static let height: Float = 52
  private static let hairline: Float = 0.5

  private let nameText = Text("Untitled Scene").font(.headline).lineLimit(1)
  private let editedText = Text("").font(.caption).foregroundColor(.secondaryLabel)
  private var picker: Picker!
  private var sceneProbe: TitleBarProbe!
  private var toolsProbe: TitleBarProbe!
  private var size = SIMD2<Float>.zero

  override init() {
    super.init()
    build()
  }

  override init(document: SceneDocument) {
    super.init(document: document)
    build()
  }

  private func build() {
    picker = Picker(
      "", selection: RendererTools.shared.tool,
      onSelectionChange: Picker.adapt { (tool: EditorTool) in RendererTools.shared.setTool(tool) }
    ) {
      Text("Select").tag(EditorTool.select)
      Text("Move").tag(EditorTool.move)
      Text("Rotate").tag(EditorTool.rotate)
      Text("Scale").tag(EditorTool.scale)
    }.pickerStyle(.segmented)
    let sceneMenu = LabelMenu(style: .plain, items: { [weak self] in self?.sceneMenuItems() ?? [] }) {
      nameText
      editedText
      Image(icon: .chevronDown).foregroundColor(.secondaryLabel)
    }
    let addMenu = LabelMenu(style: .bordered, items: { [weak self] in self?.addMenuItems() ?? [] }) {
      Image(icon: .plus)
      Text("Add")
    }
    sceneProbe = TitleBarProbe(sceneMenu, clearsTrafficLights: true)
    toolsProbe = TitleBarProbe(HStack(spacing: 12) { picker; addMenu })
    // The tools sit at the window's centre whatever the scene's name and state take: a stack
    // over the name row, not a spacer between them.
    let row = ZStack {
      HStack(spacing: 0) { sceneProbe; Spacer() }.frame(maxWidth: .infinity, maxHeight: .infinity)
      toolsProbe
    }
    child = VStack(spacing: 0) {
      row.frame(maxWidth: .infinity).frame(height: Self.height - Self.hairline)
      Rectangle(.separator).frame(height: Self.hairline)
    }.background(.barTint)
  }

  // MARK: Observing

  override func mount(_ context: UIContext) {
    super.mount(context)
    RendererTools.shared.changes.add(self, token: 1)
  }

  override func unmount(_ context: UIContext) {
    RendererTools.shared.changes.remove(self)
    super.unmount(context)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard token == 1 else { return super.__modelDidChange(token, animated) }
    guard let context else { return }
    picker.setSelection(RendererTools.shared.tool, context)
  }

  override func refresh(_ state: SceneDocument.State, _ context: UIContext) {
    nameText.setText(document.url?.deletingPathExtension().lastPathComponent ?? "Untitled Scene", context)
    editedText.setText(document.isEdited ? "Edited" : "", context)
  }

  // MARK: Drag regions

  override func calcSize(_ proposal: ProposedSize) -> SIMD2<Float> {
    size = super.calcSize(proposal)
    return size
  }

  override func calcPosition(_ position: SIMD2<Float>) {
    super.calcPosition(position)
    guard TitleBarInsets.current.top > 0 else { return }
    // Everything in the row but the two groups of controls drags the window.
    let end = position.x + size.x
    let gaps: [(Float, Float)] = [
      (position.x, sceneProbe.origin.x),
      (sceneProbe.origin.x + sceneProbe.extent.x, toolsProbe.origin.x),
      (toolsProbe.origin.x + toolsProbe.extent.x, end),
    ]
    for (from, to) in gaps {
      TitleBarInsets.addDragRegion(float4(from, position.y, max(to - from, 0), size.y))
    }
  }

  // MARK: Menus

  private func sceneMenuItems() -> [UIElement] {
    let canRevert = document.url != nil && document.isEdited
    var items: [UIElement] = [
      MenuItem("Rename…") { RendererFiles.onMain { RendererFiles.promptRename() } },
      MenuItem("Open…", shortcut: "⌘O") { RendererFiles.onMain { RendererFiles.open() } },
      MenuItem("Open Recent", disabled: true),
    ]
    let recent = RecentScenes.urls()
    if recent.isEmpty {
      items.append(MenuItem("   No Recent Scenes", disabled: true))
    }
    for url in recent {
      items.append(MenuItem("   " + url.deletingPathExtension().lastPathComponent) {
        RendererFiles.onMain { RendererFiles.open(url) }
      })
    }
    items.append(MenuSeparator())
    items.append(MenuItem("Save", shortcut: "⌘S") { RendererFiles.onMain { RendererFiles.save() } })
    items.append(MenuItem("Save As…", shortcut: "⇧⌘S") { RendererFiles.onMain { RendererFiles.save(as: true) } })
    items.append(MenuItem("Revert to Saved", disabled: !canRevert) { RendererFiles.onMain { RendererFiles.revert() } })
    return items
  }

  private func addMenuItems() -> [UIElement] {
    [
      MenuItem("Cube") { [weak self] in self?.addObject(.cube) },
      MenuItem("Sphere") { [weak self] in self?.addObject(.sphere) },
      MenuItem("Plane") { [weak self] in self?.addObject(.plane) },
      MenuSeparator(),
      MenuItem("Directional Light") { [weak self] in self?.addLight(.directional) },
      MenuItem("Point Light") { [weak self] in self?.addLight(.point) },
      MenuItem("Spot Light") { [weak self] in self?.addLight(.spot) },
    ]
  }

  /// Where the active viewport looks: new objects and lights land there.
  private var focus: SIMD3<Float> { RendererCameras.shared.activeCamera?.target ?? .zero }

  func addObject(_ shape: SceneShape) { document.add(shape, at: focus) }

  func addLight(_ kind: SceneLightKind) {
    document.addLight(kind, at: focus + SIMD3(0, 2.5, 0))
    RendererDock.show(kind: "lights", title: "Lights")
  }
}
