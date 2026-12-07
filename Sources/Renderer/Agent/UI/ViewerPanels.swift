import AppKit
import Foundation
import MetalGraphicsLib

/// A read-only view of the renderer's shader sources: where `mg://shader/…` chips open, with
/// their lines selected. Re-reads the file when the agent edits it.
final class ShaderPanel: SingleChildElement {
  private let document = TextDocument("")
  private let controller = EditorController()
  private var editor: TextEditor!
  private let picker: Picker
  private let empty = Text("Shader sources are available in Debug builds run from the source tree.")
    .font(.callout).foregroundColor(.secondaryLabel)
  private let body = SingleChildElement()
  private var file = "Scene.metal"
  private var serial = -1
  private weak var context: UIContext?

  override init() {
    let files = AgentShaderFiles.names
    picker = Picker("File", selection: "Scene.metal", content: { return files.map { Text($0).tag($0) as UIElement } })
    super.init()
    editor = TextEditor(document: document).styler(SwiftStyler()).lineNumbers(true).editable(false).controller(controller)
    picker.onSelectionChange = { [weak self] value in
      guard let self, let context, let name = value.base as? String else { return }
      picker.setSelection(name, context)
      load(name, lines: nil, context)
    }
    body.child = files.isEmpty ? empty : editor
    let spacing = Theme.current.spacing
    child = VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: spacing.xs) { picker; Spacer() }.padding(spacing.xs)
      Divider()
      body.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
    AgentViewers.shared.changes.add(self, token: 0)
  }

  override func onMount(_ context: UIContext) {
    super.onMount(context)
    sync(context)
  }

  override func unmount(_ context: UIContext) {
    AgentViewers.shared.changes.remove(self)
    self.context = nil
    super.unmount(context)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    if let context { sync(context) }
  }

  private func sync(_ context: UIContext) {
    let request = AgentViewers.shared.shaderRequest
    guard request.serial != serial else { return }
    serial = request.serial
    picker.setSelection(request.file, context)
    load(request.file, lines: request.lines, context)
  }

  private func load(_ name: String, lines: ClosedRange<Int>?, _ context: UIContext) {
    file = name
    guard let url = AgentShaderFiles.url(name), let text = try? String(contentsOf: url, encoding: .utf8) else { return }
    if document.string != text { document.setText(text) }
    guard let lines else { return }
    let start = document.lineStart(max(0, min(lines.lowerBound - 1, document.lineCount - 1)))
    let endLine = max(0, min(lines.upperBound - 1, document.lineCount - 1))
    let end = document.lineRange(endLine).upperBound
    context.afterLayout { [controller] in controller.select(start..<end, reveal: .center) }
  }
}

/// A render or image from the chat at a readable size.
final class RenderPanel: SingleChildElement {
  private let title = Text("").font(.headline)
  private let body = SingleChildElement()
  private var path: String?
  private weak var context: UIContext?

  override init() {
    super.init()
    let spacing = Theme.current.spacing
    body.child = Text("Click a render in the chat to show it here.").font(.callout).foregroundColor(.secondaryLabel)
    child = VStack(alignment: .leading, spacing: spacing.xs) {
      title
      body.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }.padding(spacing.sm)
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
    AgentViewers.shared.changes.add(self, token: 0)
  }

  override func onMount(_ context: UIContext) {
    super.onMount(context)
    sync(context)
  }

  override func unmount(_ context: UIContext) {
    AgentViewers.shared.changes.remove(self)
    self.context = nil
    super.unmount(context)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    if let context { sync(context) }
  }

  private func sync(_ context: UIContext) {
    let request = AgentViewers.shared.renderRequest
    guard let path = request.path, path != self.path else { return }
    self.path = path
    title.setText(request.title, context)
    if let image = NSImage(contentsOfFile: path) {
      body.setChild(Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading), context)
    }
  }
}
