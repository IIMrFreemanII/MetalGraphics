import AppKit
import Foundation
import MetalGraphicsLib

/// A read-only view of the renderer's shader sources: where `mg://shader/…` chips open, with
/// their lines selected. Re-reads the file when the agent edits it. The header carries the
/// compile status and, while the chat has edited the shader, Revert; selecting lines shows a
/// footer that puts them in the chat composer as a chip.
final class ShaderPanel: SingleChildElement {
  private let document = TextDocument("")
  private let controller = EditorController()
  private var editor: TextEditor!
  private let picker: Picker
  private let empty = Text("Shader sources are available in Debug builds run from the source tree.")
    .font(.callout).foregroundColor(.secondaryLabel)
  private let body = SingleChildElement()
  private let footer = SingleChildElement()
  private let statusDot = Rectangle(.clear).frame(width: 6, height: 6).background(.success, in: .rect(cornerRadius: 3))
  private let statusText = Text("Compiled").font(.caption).foregroundColor(.secondaryLabel).lineLimit(1)
  private let revertSlot = SingleChildElement()
  private var header: PanelHeader!
  private var file = "Scene.metal"
  private var serial = -1
  private var errorCount = 0
  private var canRevert = false
  private var selectedLines: ClosedRange<Int>?
  private var revertTarget: (chat: UUID, turn: UUID, block: UUID)?
  private let store: AgentChatStore
  private weak var context: UIContext?

  convenience override init() { self.init(store: .shared) }

  init(store: AgentChatStore) {
    self.store = store
    let files = AgentShaderFiles.names
    picker = Picker("File", selection: "Scene.metal", content: { return files.map { Text($0).tag($0) as UIElement } })
    super.init()
    editor = TextEditor(document: document).styler(SwiftStyler()).lineNumbers(true).editable(false).controller(controller)
    editor.onSelectionChange = { [weak self] selection in self?.selectionChanged(selection) }
    picker.onSelectionChange = { [weak self] value in
      guard let self, let context, let name = value.base as? String else { return }
      picker.setSelection(name, context)
      load(name, lines: nil, context)
    }
    body.child = files.isEmpty ? empty : editor
    let revert = Button("Revert") { [weak self] in self?.revert() }.buttonStyle(.borderless)
    revertSlot.child = EmptyElement()
    revertButton = revert
    header = PanelHeader("Shader", detail: file, trailing: HStack(spacing: 10) {
      revertSlot
      HStack(spacing: 5) { statusDot; statusText }
    })
    footer.child = EmptyElement()
    child = VStack(alignment: .leading, spacing: 0) {
      header
      if files.count > 1 {
        HStack(spacing: 4) { picker; Spacer() }.padding(Inset(vertical: 4, horizontal: 10))
      }
      body.frame(maxWidth: .infinity, maxHeight: .infinity)
      footer
    }
  }

  private var revertButton: Button!

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
    AgentViewers.shared.changes.add(self, token: 0)
    store.changes.add(self, token: 1)
  }

  override func onMount(_ context: UIContext) {
    super.onMount(context)
    sync(context)
    updateStatus(context)
  }

  override func unmount(_ context: UIContext) {
    AgentViewers.shared.changes.remove(self)
    store.changes.remove(self)
    self.context = nil
    super.unmount(context)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    if token == 0 { sync(context) }
    updateStatus(context)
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
    header.setDetail(name, context)
    updateStatus(context)
    guard let url = AgentShaderFiles.url(name), let text = try? String(contentsOf: url, encoding: .utf8) else { return }
    if document.string != text { document.setText(text) }
    guard let lines else { return }
    let start = document.lineStart(max(0, min(lines.lowerBound - 1, document.lineCount - 1)))
    let endLine = max(0, min(lines.upperBound - 1, document.lineCount - 1))
    let end = document.lineRange(endLine).upperBound
    context.afterLayout { [controller] in controller.select(start..<end, reveal: .center) }
  }

  // MARK: Status and Revert

  /// "Compiled" or "n errors" from the last shader edit, and Revert while the selected chat's
  /// latest edit of this file is still in place. Cheap: it reads the chat's blocks, not the file.
  private func updateStatus(_ context: UIContext) {
    let errors = AgentShaderErrors.shared.errors(file).count
    errorCount = errors
    statusText.setText(errors == 0 ? "Compiled" : "\(errors) \(errors == 1 ? "error" : "errors")", context)
    statusDot.setColor(errors == 0 ? .success : .destructive, context)
    let chat = store.selectedChat
    var target: (UUID, UUID, UUID)?
    search: for turn in chat.turns.reversed() {
      for entry in turn.blocks.reversed() {
        if case .diff(let diff) = entry.block, diff.file == file {
          if !diff.reverted { target = (chat.id, turn.id, entry.id) }
          break search
        }
      }
    }
    let show = target != nil
    revertTarget = target.map { (chat: $0.0, turn: $0.1, block: $0.2) }
    if show != canRevert {
      canRevert = show
      revertSlot.setChild(show ? revertButton : EmptyElement(), context)
    }
  }

  private func revert() {
    guard let target = revertTarget else { return }
    Task { @MainActor in
      try? AgentChatController.shared.revertDiff(chat: target.chat, turn: target.turn, block: target.block)
    }
  }

  // MARK: Selection footer

  private func selectionChanged(_ selection: EditorSelection) {
    var lines: ClosedRange<Int>?
    if let range = selection.ranges.first(where: { !$0.isEmpty }) {
      let low = document.line(containing: range.lowerBound) + 1
      let high = document.line(containing: max(range.lowerBound, range.upperBound - 1)) + 1
      lines = low...max(low, high)
    }
    guard lines != selectedLines, let context else { return }
    selectedLines = lines
    guard let lines else {
      footer.setChild(EmptyElement(), context)
      return
    }
    let label = lines.count == 1 ? "\(file):\(lines.lowerBound)" : "\(file):\(lines.lowerBound)-\(lines.upperBound)"
    let name = file
    let add = Button(action: { AgentComposerInbox.shared.insert([.shader(name, lines: lines)]) }) { Image(icon: .plus) }
      .buttonStyle(.borderless)
    footer.setChild(VStack(alignment: .leading, spacing: 0) {
      Divider(thickness: 0.5)
      HStack(spacing: 8) {
        railLabel("Selected")
        ReferenceChip(letter: "M", hue: .purple, label: label)
        Spacer()
        add.help("Reference in Chat")
      }.padding(Inset(vertical: 8, horizontal: 10))
    }, context)
  }

  /// The lines the footer offers (for tests): nil without a selection.
  var footerLines: ClosedRange<Int>? { selectedLines }
  var editorController: EditorController { controller }
}

/// The Render rail panel of before the redesign, kept as a name: the Renders panel shows every
/// render of the chat and opens one large.
final class RenderPanel: SingleChildElement {
  override init() {
    super.init()
    child = RendersPanel()
  }
}
