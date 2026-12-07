import AppKit
import Foundation
import MetalGraphicsLib

/// The Renders rail panel: every render of the selected chat as a two-column grid of
/// thumbnails ("Turn n · title"); a click opens one large with Before / After and a back
/// button. Thumbnails drag into the composer as `mg://render` chips. Each image is decoded once
/// and kept.
final class RendersPanel: SingleChildElement {
  /// One render of the chat.
  struct Item: Equatable {
    var turn: Int
    var index: Int
    var title: String
    var image: String
    var before: String?
  }

  private let store: AgentChatStore
  private let header: PanelHeader
  private let content = SingleChildElement()
  private var items: [Item] = []
  private var chatID: UUID?
  private var opened: Item?
  private var handledPath: String?
  private var images: [String: NSImage] = [:]
  private weak var context: UIContext?

  convenience override init() { self.init(store: .shared) }

  init(store: AgentChatStore) {
    self.store = store
    let chat = store.selectedChat
    chatID = chat.id
    items = Self.items(of: chat)
    header = PanelHeader("Renders", detail: Self.count(items.count))
    super.init()
    child = VStack(alignment: .leading, spacing: 0) {
      header
      ScrollView { content.padding(Inset(vertical: 10, horizontal: 12)) }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    content.child = grid()
  }

  private static func count(_ n: Int) -> String { "\(n) \(n == 1 ? "render" : "renders")" }

  static func items(of chat: AgentChat) -> [Item] {
    chat.turns.flatMap { turn in
      turn.renders.map { Item(turn: turn.number, index: $0.index, title: $0.title, image: $0.image, before: $0.before) }
    }
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
    store.changes.add(self, token: 0)
    AgentViewers.shared.changes.add(self, token: 1)
  }

  override func onMount(_ context: UIContext) {
    super.onMount(context)
    reload(context)
    showRequested(context)
  }

  override func unmount(_ context: UIContext) {
    store.changes.remove(self)
    AgentViewers.shared.changes.remove(self)
    self.context = nil
    super.unmount(context)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    if token == 0 { reload(context) } else { showRequested(context) }
  }

  /// Picks up the chat's renders; the grid is rebuilt only when the list changed.
  private func reload(_ context: UIContext) {
    let chat = store.selectedChat
    let next = Self.items(of: chat)
    guard next != items || chat.id != chatID else { return }
    chatID = chat.id
    items = next
    header.setDetail(Self.count(next.count), context)
    if let opened, !next.contains(opened) { self.opened = nil }
    content.setChild(opened.map(large) ?? grid(), context)
  }

  /// A render opened from the chat (`AgentViewers.showRender`) shows large here.
  private func showRequested(_ context: UIContext) {
    guard let path = AgentViewers.shared.renderRequest.path, path != handledPath else { return }
    handledPath = path
    guard let chatID, let item = items.first(where: { store.fileURL(chat: chatID, name: $0.image).path == path }) else { return }
    open(item, context)
  }

  // MARK: Views

  private func image(_ name: String) -> NSImage? {
    if let cached = images[name] { return cached }
    guard let chatID, let image = NSImage(contentsOf: store.fileURL(chat: chatID, name: name)) else { return nil }
    images[name] = image
    return image
  }

  private func grid() -> UIElement {
    guard !items.isEmpty else {
      return Text("No renders yet").font(.callout).foregroundColor(.secondaryLabel).frame(maxWidth: .infinity, alignment: .leading)
    }
    var rows: [UIElement] = []
    var index = 0
    while index < items.count {
      let first = thumbnail(items[index])
      let second: UIElement = index + 1 < items.count ? thumbnail(items[index + 1]) : Spacer()
      rows.append(HStack(alignment: .top, spacing: 10) {
        first.frame(maxWidth: .infinity, alignment: .topLeading)
        second.frame(maxWidth: .infinity, alignment: .topLeading)
      }.frame(maxWidth: .infinity))
      index += 2
    }
    return VStack(alignment: .leading, spacing: 10) { return rows }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func caption(_ item: Item) -> String { "Turn \(item.turn) \u{00B7} \(item.title)" }

  private func thumbnail(_ item: Item) -> UIElement {
    let picture: UIElement
    if let image = image(item.image) {
      picture = Image(nsImage: image).resizable().scaledToFill()
        .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78).clipped().cornerRadius(Theme.current.radii.md)
    } else {
      picture = Rectangle(.separator).frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78).cornerRadius(Theme.current.radii.md)
    }
    let tile = VStack(alignment: .leading, spacing: 4) {
      picture
      railLabel(caption(item))
    }.onTap { [weak self] _ in
      guard let self, let context = self.context else { return }
      self.open(item, context)
    }
    return tile.draggable(AgentReference.render(turn: item.turn, index: item.index))
  }

  private func open(_ item: Item, _ context: UIContext) {
    opened = item
    content.setChild(large(item), context)
  }

  private func back(_ context: UIContext) {
    opened = nil
    content.setChild(grid(), context)
  }

  private func large(_ item: Item) -> UIElement {
    let back = Button(action: { [weak self] in
      guard let self, let context = self.context else { return }
      self.back(context)
    }) { Image(icon: .chevronLeft) }.buttonStyle(.borderless)
    var body: UIElement = Text("Render unavailable").font(.callout).foregroundColor(.secondaryLabel)
    if let after = image(item.image) {
      if let name = item.before, let before = image(name) {
        body = AgentPreviewComparison(before: before, after: after)
      } else {
        body = Image(nsImage: after).resizable().scaledToFit().frame(maxWidth: .infinity, alignment: .topLeading)
      }
    }
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        back.help("Back to all renders")
        Text("\(item.title) \u{00B7} \(item.turn).\(item.index)").font(.headline).lineLimit(1)
        Spacer()
      }
      body
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  /// What the panel shows (for tests): the open render, nil for the grid.
  var openedItem: Item? { opened }
  var renderCount: Int { items.count }
}
