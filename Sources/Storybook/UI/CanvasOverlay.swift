import CoreGraphics
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsLib
import simd

/// The canvas node a chat chip names, outlined on the canvas while it is set: written by the chat
/// panel (a hovered or opened chip) and `storybook.highlight`, read by the canvas's overlay on its
/// window's thread. Nothing draws while it is nil.
final class StorybookCanvasHighlight: @unchecked Sendable {
  static let shared = StorybookCanvasHighlight()
  let changes = ModelObservers()
  private let lock = NSLock()
  private var current: AgentReference?

  /// The canvas reference outlined, or nil.
  var reference: AgentReference? { lock.withLock { current } }

  /// Outlines the node `reference` names (a `mg://canvas/…` item); nil clears.
  func set(_ reference: AgentReference?) {
    let value = reference?.kind == .canvas ? reference : nil
    let changed = lock.withLock { () -> Bool in
      guard current != value else { return false }
      current = value
      return true
    }
    if changed { changes.notify() }
  }

  /// The node path to outline in `story`, or nil when the highlight names another story.
  func path(in story: StoryID) -> String? {
    guard let reference, StorybookPanelHost.storyID(reference) == story else { return nil }
    return StorybookPanelHost.canvasPath(reference)
  }
}

/// A layer over the canvas that draws two things only while they are asked for: the 1.5 pt outline
/// of the highlighted node, and, while the chat composer's Pick is armed, a catcher that turns the
/// next click into a canvas reference in the composer instead of letting the story take it. It also
/// opens the context menu of the node under a right click. Idle, its child is empty: no hit view, no
/// drawing, no per-frame work; it recomputes after a layout when the highlight or the pick state changes.
final class CanvasOverlayLayer: SingleChildElement {
  static let outlineWidth: Float = 1.5
  static let layerID = "storybook.canvas.overlay"

  private unowned let area: UIElement
  private weak var context: UIContext?
  private var menuHost: ContextMenuElement?
  /// Where the outline is drawn, from the canvas area's top left corner; nil when none is.
  private(set) var outline: CGRect?
  private(set) var isPicking = false

  init(area: UIElement) {
    self.area = area
    super.init()
    self.child = EmptyElement()
  }

  override func mount(_ context: UIContext) {
    self.context = context
    StorybookCanvasHighlight.shared.changes.add(self, token: 0)
    AgentPicking.shared.changes.add(self, token: 1)
    StorybookModel.shared.__observers(named: "selection").add(self, token: 2)
    self.refresh(context)
  }

  override func unmount(_ context: UIContext) {
    StorybookCanvasHighlight.shared.changes.remove(self)
    AgentPicking.shared.changes.remove(self)
    StorybookModel.shared.__observers(named: "selection").remove(self)
    self.context = nil
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context = self.context else { return }
    self.refresh(context)
  }

  private func refresh(_ context: UIContext) {
    let picking = AgentPicking.shared.armed
    let wanted = StorybookCanvasHighlight.shared.path(in: StorybookModel.shared.selection) != nil
    if !picking && !wanted {
      if self.outline != nil || self.isPicking || self.menuHost != nil { self.clear(context) }
      return
    }
    context.afterLayout { [weak self] in
      guard let self, let context = self.context else { return }
      self.build(context)
    }
  }

  private func clear(_ context: UIContext) {
    self.outline = nil
    self.isPicking = false
    self.menuHost = nil
    self.setChild(EmptyElement(), context)
  }

  private var root: UIElement? {
    guard let root = StoryFrame.shown, root.mounted else { return nil }
    return root
  }

  /// The area's top left corner in the window.
  private var origin: float2 { ElementGeometry.ownRect(of: self.area)?.origin ?? .zero }

  private func build(_ context: UIContext) {
    let model = StorybookModel.shared
    var catcher: UIElement?
    var frame: UIElement?
    self.isPicking = AgentPicking.shared.armed
    if self.isPicking {
      catcher = Rectangle(.clear)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onTap { [weak self] input in self?.pick(at: input.mousePosition) }
    }
    self.outline = nil
    if let path = StorybookCanvasHighlight.shared.path(in: model.selection), let root = self.root,
       let element = StorybookCanvas.node(at: path, under: root), let rect = StorybookCanvas.bounds(of: element) {
      let at = rect.origin - self.origin
      self.outline = CGRect(x: CGFloat(at.x), y: CGFloat(at.y), width: CGFloat(rect.size.x), height: CGFloat(rect.size.y))
      frame = Rectangle(.clear)
        .border(.selection, width: Self.outlineWidth)
        .frame(width: max(rect.size.x, 2), height: max(rect.size.y, 2))
        .padding(Inset(left: at.x, top: at.y, right: 0, bottom: 0))
        .allowsHitTesting(false)
    }
    let stack = ZStack(alignment: .topLeading) {
      if let catcher { catcher }
      if let frame { frame }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    self.setChild(IDElement(Self.layerID) { stack }, context)
  }

  // MARK: - Picking and menus

  /// The deepest node under a window point, as a path, in the story shown.
  static func node(at point: float2, under root: UIElement) -> CanvasNode? {
    let origin = ElementGeometry.ownRect(of: root)?.origin ?? .zero
    let local = CGPoint(x: CGFloat(point.x - origin.x), y: CGFloat(point.y - origin.y))
    var best: CanvasNode?
    for node in StorybookCanvas.nodes(under: root, limit: 2_000) {
      guard let frame = node.frame, frame.contains(local) else { continue }
      if best == nil || node.depth >= best!.depth { best = node }
    }
    return best
  }

  static func reference(for node: CanvasNode, story: StoryID) -> AgentReference {
    .canvas(story.component, story.story, path: node.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init))
  }

  private func pick(at point: float2) {
    let story = StorybookModel.shared.selection
    if let root = self.root, let node = Self.node(at: point, under: root) {
      AgentPicking.shared.deliver(Self.reference(for: node, story: story))
    } else {
      AgentPicking.shared.setArmed(false)
    }
  }

  /// Opens the actions menu of the node under `point` (a right click).
  func openMenu(at point: float2) {
    guard let context = self.context, !self.isPicking, let root = self.root, let node = Self.node(at: point, under: root) else { return }
    let reference = Self.reference(for: node, story: StorybookModel.shared.selection)
    let at = point - self.origin
    let host = Rectangle(.clear).frame(width: 1, height: 1)
      .contextMenu { () -> [UIElement] in return StorybookActions.menuItems(for: [reference]) }
    self.menuHost = host
    let anchored = host.padding(Inset(left: at.x, top: at.y, right: 0, bottom: 0))
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    self.setChild(IDElement(Self.layerID) { anchored }, context)
    context.afterLayout { [weak self] in self?.menuHost?.open() }
  }
}
