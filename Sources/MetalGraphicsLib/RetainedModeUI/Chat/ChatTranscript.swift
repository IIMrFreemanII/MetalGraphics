import Foundation
import simd

/// A `ChatTranscript`'s sizes.
public enum ChatTranscriptMetrics {
  /// Between rows.
  public static var rowSpacing: Float { Theme.current.spacing.lg }
  /// Above the first row and below the last.
  public static var contentInset: Float { Theme.current.spacing.lg }
  /// How near the bottom counts as at it: a scroll that ends within this pins the transcript.
  public static let bottomSlack: Float = 24
  /// The Jump to latest button's distance from the bottom edge.
  public static let jumpInset: Float = 12
  public static let jumpTitle = "Jump to latest"
  /// The button's chevron, and its padding inside its glass capsule.
  public static let jumpIconSide: Float = 9
  public static let jumpPadding = float2(12, 6)
}

/// Where a row a transcript scrolls to sits in the view.
public enum ChatTranscriptAnchor: Sendable {
  /// Its top at the view's top.
  case top
  /// Its middle at the view's middle.
  case center
  /// Its bottom at the view's bottom.
  case bottom
}

/// What every `ChatTranscript` is, whatever its rows: what automation and the registry see.
/// Use `ChatTranscript`.
public class AnyChatTranscript : SingleChildElement {
  /// The transcripts mounted, by label: what the `transcript.*` commands find.
  public static let registry = ElementRegistry<AnyChatTranscript>()

  /// What automation finds it by.
  public private(set) var label: String
  /// Whether it follows the bottom: true while the user is at the bottom, so a row that grows
  /// (a streaming reply) or one appended stays in view; false once they scroll up.
  public internal(set) var isPinnedToBottom = true
  /// Told when `isPinnedToBottom` changes.
  public var onPinnedChange: ((Bool) -> Void)?
  /// Keeps the first row in view still when rows above it change height, while it is not
  /// pinned: the scroll offset moves by what they grew. On by default.
  public var keepsVisibleRowStill = true

  let scrollView: ScrollView
  private let jumpSlot = ZStack()
  private let jumpButton: UIElement
  private var showsJump = false
  /// A row the view was sent to, or the one in view when rows went in or out above it, held at
  /// its place while the rows around it are built and measured: the index, and how far its top
  /// is below the view's top, or where in the view it goes.
  private var pendingAnchor: (index: Int, delta: Float)?
  private var pendingPlacement: ChatTranscriptAnchor?
  package weak var context: UIContext?

  /// The rows' geometry: the lazy stack's.
  var rows: any LazyRowGeometry { fatalError("ChatTranscript provides it") }

  init(label: String, content: UIElement, selection: TextSelectability) {
    self.label = label
    let inset = ChatTranscriptMetrics.contentInset
    let padded = content.padding(Inset(top: inset, bottom: inset)).frame(maxWidth: .infinity)
    let scrollView = ScrollView(.vertical) { padded.textSelection(selection) }
    self.scrollView = scrollView
    let button = Button(action: nil) {
      Image(icon: .chevronDown).resizable().frame(width: ChatTranscriptMetrics.jumpIconSide, height: ChatTranscriptMetrics.jumpIconSide)
      Text(ChatTranscriptMetrics.jumpTitle)
    }
    .buttonStyle(.plain)
    let shadow = Theme.current.shadows.popover
    self.jumpButton = button
      .padding(Inset(vertical: ChatTranscriptMetrics.jumpPadding.y, horizontal: ChatTranscriptMetrics.jumpPadding.x))
      .glass(.popover, in: .capsule)
      .shadow(color: shadow.color, radius: shadow.radius, x: shadow.x, y: shadow.y)
    super.init()
    let jump = self.jumpSlot.padding(Inset(bottom: ChatTranscriptMetrics.jumpInset))
    self.applyContent([ZStack(alignment: .bottom) { scrollView; jump }])
    button.action = { [unowned self] in
      guard let context = self.context else { return }
      self.scrollToBottom(context, animation: Theme.current.motion.interaction)
    }
    scrollView.onWheel = { [unowned self] in self.userScrolled() }
  }

  public override func mount(_ context: UIContext) {
    self.context = context
    Self.registry.register(self, label: self.label)
  }

  public override func unmount(_ context: UIContext) {
    Self.registry.unregister(self)
    self.context = nil
  }

  public func setLabel(_ label: String, _ context: UIContext) {
    guard label != self.label else { return }
    self.label = label
    if self.mounted { Self.registry.register(self, label: label) }
  }

  // MARK: - Where it is

  /// How far the content is scrolled from its top, and how far it can scroll.
  public var offset: Float { self.scrollView.offset.y }
  public var scrollableHeight: Float { self.scrollView.scrollableSize.y }
  /// How many rows it has, and which are built (mounted).
  public var rowCount: Int { self.rows.rowCount }
  public var builtRows: Range<Int> { self.rows.builtRange }
  /// The id of row `index`, as text: what automation names rows by.
  public func rowIDString(at index: Int) -> String { self.rows.rowIDString(at: index) }

  /// Whether the view is within `bottomSlack` of the bottom.
  public var isAtBottom: Bool { self.scrollableHeight - self.offset <= ChatTranscriptMetrics.bottomSlack }

  /// The first row whose bottom is below the view's top, and how far its top is above it.
  public var firstVisibleRow: (index: Int, delta: Float)? {
    let count = self.rows.rowCount
    guard count > 0 else { return nil }
    let top = self.offset - ChatTranscriptMetrics.contentInset
    let index = min(self.rows.rowIndex(endingAfter: top), count - 1)
    return (index, self.rows.rowStart(index) - top)
  }

  // MARK: - Scrolling

  /// Scrolls to the bottom and pins there.
  public func scrollToBottom(_ context: UIContext, animation: UIAnimation? = nil) {
    self.pendingAnchor = nil
    self.pendingPlacement = nil
    self.setPinned(true)
    self.scrollView.scrollTo(offset: float2(0, .infinity), context, animation: animation)
    context.invalidateLayout(of: self)
  }

  /// Scrolls so row `index` sits at `anchor`, built or not: unbuilt rows are placed by the
  /// rows measured so far, and the row is held there while it and its neighbours are built and
  /// measured. Unpins, unless it is the last row at the bottom.
  public func scrollToRow(at index: Int, anchor: ChatTranscriptAnchor = .top, _ context: UIContext) {
    let count = self.rows.rowCount
    guard count > 0 else { return }
    let index = min(max(index, 0), count - 1)
    let delta = self.delta(placing: index, at: anchor)
    let target = self.rows.rowStart(index) + ChatTranscriptMetrics.contentInset - delta
    self.setPinned(index == count - 1 && anchor == .bottom)
    self.pendingAnchor = self.isPinnedToBottom ? nil : (index, delta)
    self.pendingPlacement = self.isPinnedToBottom ? nil : anchor
    self.scrollView.scrollTo(offset: float2(0, target), context)
    context.invalidateLayout(of: self)
  }

  /// How far below the view's top row `index`'s top goes to sit at `anchor`, by its length now
  /// (an estimate until it is built).
  private func delta(placing index: Int, at anchor: ChatTranscriptAnchor) -> Float {
    let viewport = self.scrollView.size.y
    let spacing = index + 1 < self.rows.rowCount ? self.rowSpacing : 0
    let length = self.rows.rowStart(index + 1) - self.rows.rowStart(index) - spacing
    return switch anchor {
    case .top: 0
    case .center: (viewport - length) * 0.5
    case .bottom: viewport - length
    }
  }

  /// The space between rows.
  var rowSpacing: Float { 0 }

  /// Scrolls by `delta` points (positive goes down the transcript), as the wheel does.
  public func scroll(by delta: Float, _ context: UIContext) {
    _ = self.scrollView.scroll(by: float2(0, -delta), context)
    self.userScrolled()
  }

  /// Holds the view's top row by its item, not its place, while rows go in or out before it.
  func rowsWillChange(inserting index: Int? = nil, removing removed: Int? = nil) {
    guard !self.isPinnedToBottom, self.keepsVisibleRowStill, let anchor = self.pendingAnchor ?? self.firstVisibleRow else { return }
    var row = anchor.index
    if let index, index <= row { row += 1 }
    if let removed, removed < row { row -= 1 }
    self.pendingAnchor = (max(row, 0), anchor.delta)
    self.pendingPlacement = nil
  }

  private func userScrolled() {
    self.pendingAnchor = nil
    self.pendingPlacement = nil
    self.setPinned(self.isAtBottom)
  }

  private func setPinned(_ pinned: Bool) {
    guard pinned != self.isPinnedToBottom else { return }
    self.isPinnedToBottom = pinned
    self.updateJump()
    self.onPinnedChange?(pinned)
  }

  private func updateJump() {
    let shows = !self.isPinnedToBottom && self.scrollableHeight > 0
    guard shows != self.showsJump else { return }
    self.showsJump = shows
    if let context = self.context {
      self.jumpSlot.replaceChildren(shows ? [self.jumpButton] : [], context)
    } else {
      self.jumpSlot.applyContent(shows ? [self.jumpButton] : [])
    }
  }

  // MARK: - Layout

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    // Where the view's top row was, by the lengths as they were: kept there once rows above
    // it are measured again.
    let anchor = self.isPinnedToBottom ? nil : (self.pendingAnchor ?? (self.keepsVisibleRowStill ? self.firstVisibleRow : nil))
    let size = self.child?.layoutSize(proposal) ?? .zero
    if self.isPinnedToBottom {
      self.scrollView.setOffsetInLayout(float2(0, self.scrollView.scrollableSize.y))
    } else if var anchor {
      // A row sent to the middle or the bottom goes there by its measured length.
      if let placement = self.pendingPlacement, let pending = self.pendingAnchor {
        anchor = (pending.index, self.delta(placing: pending.index, at: placement))
        self.pendingAnchor = anchor
      }
      let target = self.rows.rowStart(anchor.index) + ChatTranscriptMetrics.contentInset - anchor.delta
      self.scrollView.setOffsetInLayout(float2(0, target))
    }
    // The button comes or goes once this pass is over: the tree is not changed inside it.
    let shows = !self.isPinnedToBottom && self.scrollView.scrollableSize.y > 0
    if shows != self.showsJump, let context = self.context {
      context.afterLayout { [weak self] in self?.updateJump() }
    }
    return size
  }
}

/// A transcript: rows of `items`, top to bottom, over a `LazyVStack` (built only near what
/// shows, each its own height), that follows the bottom while the user is at it. Not in SwiftUI.
///
///     ChatTranscript(items: self.turns) { turn in
///       ChatMessage(role: turn.role, title: turn.title) { MarkdownText(turn.text) }
///     }
///
/// - **Pinned to the bottom** while the user is there (`isPinnedToBottom`): a row that grows (a
///   reply streaming in) or one appended stays in view. A scroll up unpins it; a scroll back to
///   the bottom, or `scrollToBottom`, pins it again.
/// - **Jump to latest**, a button at the bottom edge, shows while it is not pinned.
/// - **The visible row stays still** when rows above it change height (an image loading, a
///   card opening): `keepsVisibleRowStill`.
/// - **`scrollTo(id:anchor:)` reaches rows not built yet**: find, jump-to-turn.
/// - **Row edits** go through the incremental paths, `insertRow`, `removeRow`, `moveRows` (a
///   `@State` array's mutations in a body), not a rebuild.
/// - **Text selection** runs across the rows built (`.textSelection(.enabled)` around them, on by
///   default): a row recycled away drops out of it.
///
/// Automation: the `transcript.*` commands (`TranscriptAutomation`) find it by `label`.
///
/// Cost, measured by `TranscriptMeasureTests` (2,000 turns of Markdown and tool cards, 720 × 900
/// at 2×, release, 2026-12-21): built and drawn at the bottom in about 11 ms with 28 rows made; a
/// page scrolled in about 9 ms with the rows coming into view made and shaped; a token streamed
/// into the last row in about 1 ms (`setMarkdown` and three frames), only its last block made
/// again and 37 elements sized (the streaming row and its containers); idle at rest. Scrolling
/// 60 long replies (3 kB each: lists, a 22-line code block, a table) 120 pt a step: a step that
/// builds a reply's row shapes about 47 texts, each once, in about 7 ms with the frame drawn.
public final class ChatTranscript<T: Identifiable> : AnyChatTranscript {
  public let list: LazyVStack<T>

  public init(
    _ label: String = "Transcript", items: [T], spacing: Float? = nil, textSelection: TextSelectability = .enabled,
    onCreate: @escaping (T) -> UIElement
  ) {
    let list = LazyVStack(alignment: .leading, spacing: spacing ?? ChatTranscriptMetrics.rowSpacing, items: items, onCreate: onCreate)
    self.list = list
    super.init(label: label, content: list, selection: textSelection)
  }

  override var rows: any LazyRowGeometry { self.list }
  override var rowSpacing: Float { self.list.spacing }

  public var items: [T] { self.list.items }

  /// How many rows scrolled away are kept, unmounted, before the oldest are dropped.
  public var retainedRowLimit: Int {
    get { self.list.retainedRowLimit }
    set { self.list.retainedRowLimit = newValue }
  }

  public func setItems(_ items: [T], _ context: UIContext, animation: UIAnimation? = nil) {
    self.list.setItems(items, context, animation: animation)
  }

  public func insertRow(_ item: T, at index: Int, _ context: UIContext, animation: UIAnimation? = nil) {
    self.rowsWillChange(inserting: index)
    self.list.insertRow(item, at: index, context, animation: animation)
  }

  public func removeRow(_ item: T, at index: Int, _ context: UIContext, animation: UIAnimation? = nil) {
    self.rowsWillChange(removing: index)
    self.list.removeRow(item, at: index, context, animation: animation)
  }

  public func moveRows(fromOffsets source: IndexSet, toOffset destination: Int, _ context: UIContext, animation: UIAnimation? = nil) {
    self.list.moveRows(fromOffsets: source, toOffset: destination, context, animation: animation)
  }

  /// The row of item `id`'s element, when it is built.
  public func element(for id: T.ID) -> UIElement? { self.list.builtElement(for: id) }

  /// Scrolls so the row of item `id` sits at `anchor`, built or not. False when no item has it.
  @discardableResult
  public func scrollTo(id: T.ID, anchor: ChatTranscriptAnchor = .top, _ context: UIContext) -> Bool {
    guard let index = self.list.items.firstIndex(where: { $0.id == id }) else { return false }
    self.scrollToRow(at: index, anchor: anchor, context)
    return true
  }
}
