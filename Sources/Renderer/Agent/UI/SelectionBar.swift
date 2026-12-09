import Foundation
import MetalGraphicsAgentUI
import MetalGraphicsLib

/// The bar above the composer that names the scene's selection: "Selection", the primary
/// object's chip (or "3 objects") and + Reference, which puts chips for every selected object in
/// the composer. Hidden while nothing is selected. The selection is never attached on its own.
final class SelectionBar: DocumentPanel {
  /// What the bar shows: the selected objects and how the primary one looks.
  struct Content: Equatable {
    var count: Int
    var letter: String
    var hue: ThemeHue
    var label: String
  }

  var onReference: (() -> Void)?
  private(set) var content: Content?
  private var shown: UIElement = EmptyElement()
  private let resolver: AgentReferenceResolver
  /// The selected objects, in selection order: what + Reference puts in the composer.
  private(set) var selectedIDs: [UUID] = []
  private var selectedName: String?

  init(document: SceneDocument, cameras: RendererCameras, store: AgentChatStore) {
    resolver = AgentReferenceResolver(document: document, cameras: cameras, store: store)
    super.init(document: document)
    child = shown
  }

  /// The bar follows the selected objects and their names, and nothing else.
  override func refresh(_ state: SceneDocument.State, _ context: UIContext) {
    let ids = state.selectedIDs
    let name = state.selectedObject?.name
    guard ids != selectedIDs || name != selectedName else { return }
    selectedIDs = ids
    selectedName = name
    guard let primary = state.selection, state.selectedObject != nil else {
      setContent(nil, context)
      return
    }
    let display = resolver.display(.object(primary), chat: nil)
    setContent(.init(count: ids.count, letter: display.letter, hue: display.hue, label: display.label), context)
  }

  /// Shows `content`, or hides the bar for nil. Does nothing when it is what is shown.
  func setContent(_ content: Content?, _ context: UIContext) {
    guard content != self.content else { return }
    self.content = content
    guard let content else {
      setChild(EmptyElement(), context)
      return
    }
    let spacing = Theme.current.spacing
    let what: UIElement = content.count > 1
      ? Text("\(content.count) objects").font(.callout)
      : ReferenceChip(letter: content.letter, hue: content.hue, label: content.label)
    setChild(VStack(alignment: .leading, spacing: 0) {
      Divider(thickness: 0.5)
      HStack(spacing: spacing.xs) {
        Text("Selection").font(.callout).foregroundColor(.secondaryLabel)
        what
        Spacer()
        Button("+ Reference") { [weak self] in self?.onReference?() }.buttonStyle(.borderless)
      }.padding(Inset(vertical: spacing.xxs, horizontal: spacing.md))
    }.frame(maxWidth: .infinity, alignment: .leading), context)
  }
}
