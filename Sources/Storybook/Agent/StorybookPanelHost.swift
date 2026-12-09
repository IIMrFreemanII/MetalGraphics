import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsLib

/// What the shared chat panel needs from the Storybook: how a chip looks (components, stories,
/// canvas nodes, args, goldens, parity, sources, boards), what clicking one opens, the outline a
/// hovered canvas chip draws, the @ items, and the empty state's wording. The panel runs on its
/// window's thread, so everything here reads the model and the catalog the way the other panels do.
final class StorybookPanelHost: AgentPanelHost, @unchecked Sendable {
  static let shared = StorybookPanelHost()

  var store: AgentChatStore { AgentChatStore.shared }
  @MainActor var session: AgentSession { StorybookAgent.shared.session }

  // MARK: - Chips

  func display(_ reference: AgentReference, chat: AgentChat?, sentLabel: String?) -> AgentChipDisplay {
    let kind = reference.kind
    let catalog = StoryRegistry.catalog()
    func shown(_ label: String) -> AgentChipDisplay {
      let state: AgentChipState = sentLabel.map { $0 != label && !$0.isEmpty ? .renamed(previous: $0) : .normal } ?? .normal
      return AgentChipDisplay(letter: kind.letter, hue: kind.hue, label: label, state: state)
    }
    func deleted(_ label: String, _ what: String) -> AgentChipDisplay {
      AgentChipDisplay(letter: kind.letter, hue: kind.hue, label: sentLabel ?? label,
                       state: .deleted(note: "\(what) is no longer in the Storybook", turn: nil))
    }
    let parts = reference.segments
    switch kind {
    case .component, .parity:
      guard catalog.component(reference.id) != nil else { return deleted(reference.id, "This component") }
      return shown(kind == .parity ? "Parity \(reference.id)" : reference.id)
    case .story:
      guard Self.story(reference, in: catalog) != nil else { return deleted(reference.id, "This story") }
      return shown(reference.id)
    case .canvas:
      guard Self.story(reference, in: catalog) != nil else { return deleted(Self.canvasLabel(reference, nil), "This story") }
      return shown(Self.canvasLabel(reference, Self.canvasNode(reference)))
    case .arg:
      guard parts.count == 3, let (component, _) = catalog.find(StoryID(component: parts[0], story: parts[1])) else {
        return deleted(parts.last ?? reference.id, "This story")
      }
      guard component.argTypes.contains(where: { $0.name == parts[2] }) else { return deleted(parts[2], "This arg") }
      return shown(parts[2])
    case .golden:
      guard parts.count == 3, catalog.find(StoryID(component: parts[0], story: parts[1])) != nil else {
        return deleted("Golden", "This story")
      }
      return shown("Golden \(parts[2])")
    case .source:
      let file = (reference.id as NSString).lastPathComponent
      guard let lines = reference.lines else { return shown(file) }
      return shown(lines.count == 1 ? "\(file):\(lines.lowerBound)" : "\(file):\(lines.lowerBound)-\(lines.upperBound)")
    case .board:
      return shown(parts.last ?? reference.id)
    case .check:
      return shown(sentLabel ?? "Check \(reference.turn ?? 0).\(reference.index ?? 0)")
    case .event:
      return shown(sentLabel ?? "Event \(reference.index ?? 0)")
    case .turn:
      return shown("Turn \(reference.turn ?? 0)")
    case .tool:
      let name = chat?.turn(reference.turn ?? 0)?.tools.first { $0.callID == reference.id }?.name
      return shown("\(name ?? "Tool") · turn \(reference.turn ?? 0)")
    case .image:
      return shown(sentLabel ?? "Image")
    default:
      return shown(sentLabel ?? reference.uri)
    }
  }

  /// The story a story, canvas, arg or golden reference names, when the catalog has it.
  static func storyID(_ reference: AgentReference) -> StoryID? {
    let parts = reference.segments
    switch reference.kind {
    case .story, .canvas, .arg, .golden:
      guard parts.count >= 2 else { return nil }
      return StoryID(component: parts[0], story: parts[1])
    default:
      return nil
    }
  }

  private static func story(_ reference: AgentReference, in catalog: StoryCatalog) -> (ComponentStories, Story)? {
    storyID(reference).flatMap { catalog.find($0) }
  }

  /// A canvas node's path from its reference: what follows the component and the story.
  static func canvasPath(_ reference: AgentReference) -> String? {
    guard reference.kind == .canvas else { return nil }
    let path = reference.segments.dropFirst(2).joined(separator: "/")
    return path.isEmpty ? nil : path
  }

  /// The node a canvas reference names, when its story is the one shown (on the window's thread).
  private static func canvasNode(_ reference: AgentReference) -> CanvasNode? {
    guard let id = storyID(reference), id == StorybookModel.shared.selection, let path = canvasPath(reference),
          let root = StoryFrame.shown, root.mounted, let element = StorybookCanvas.node(at: path, under: root),
          let canonical = StorybookCanvas.path(of: element, under: root) else { return nil }
    return StorybookCanvas.nodes(under: root, limit: 2_000).first { $0.path == canonical }
  }

  private static func canvasLabel(_ reference: AgentReference, _ node: CanvasNode?) -> String {
    if let node { return node.label ?? node.type }
    let last = reference.segments.last ?? reference.id
    return last.hasPrefix("label:") ? String(last.dropFirst(6)) : "Node " + reference.segments.dropFirst(2).joined(separator: "/")
  }

  // MARK: - Clicks and hovers

  func open(_ reference: AgentReference, chat: AgentChat?) {
    let catalog = StoryRegistry.catalog()
    let model = StorybookModel.shared
    func select(_ id: StoryID) { model.select(id, in: catalog) }
    switch reference.kind {
    case .component, .parity:
      if let component = catalog.component(reference.id), let first = component.stories.first {
        select(component.id(of: first))
      }
    case .story, .golden:
      if let id = Self.storyID(reference) { select(id) }
    case .canvas:
      guard let id = Self.storyID(reference) else { return }
      select(id)
      StorybookCanvasHighlight.shared.set(reference)
    case .arg:
      guard let id = Self.storyID(reference) else { return }
      select(id)
      StorybookDock.show(kind: "controls")
    case .source:
      StorybookDock.show(kind: "source")
    default:
      break
    }
  }

  func highlight(_ reference: AgentReference?) {
    StorybookCanvasHighlight.shared.set(reference?.kind == .canvas ? reference : nil)
  }

  // MARK: - The @ popup

  func referenceCandidates(query: String, chat: AgentChat) -> [AgentReferenceCandidate] {
    let catalog = StoryRegistry.catalog()
    let needle = query.lowercased()
    func matches(_ label: String) -> Bool {
      needle.isEmpty || label.lowercased().contains(needle) || Self.subsequence(needle, of: label.lowercased())
    }
    var result: [AgentReferenceCandidate] = []
    func add(_ reference: AgentReference, _ label: String, detail: String?) {
      guard matches(label), result.count < 60 else { return }
      result.append(AgentReferenceCandidate(
        item: MentionItem(id: reference.uri, group: reference.kind.groupTitle, letter: reference.kind.letter,
                          hue: reference.kind.hue, label: label, detail: detail),
        reference: reference))
    }
    let selection = StorybookModel.shared.selection
    if let (component, _) = catalog.find(selection) {
      for arg in component.argTypes {
        add(.arg(selection.component, selection.story, arg.name), arg.name, detail: "arg of \(selection.rawValue)")
      }
    }
    for component in catalog.components {
      add(.component(component.name), component.name, detail: component.group.rawValue)
    }
    for component in catalog.components {
      for story in component.stories {
        add(.story(component.name, story.name), "\(component.name)/\(story.name)", detail: "story")
      }
    }
    return result
  }

  private static func subsequence(_ needle: String, of text: String) -> Bool {
    var rest = needle[...]
    for character in text where character == rest.first { rest.removeFirst() }
    return rest.isEmpty
  }

  // MARK: - Empty state, picking

  func emptyContent() -> AgentEmptyContent {
    let id = StorybookModel.shared.selection
    let name = id.component.count > 24 ? String(id.component.prefix(23)) + "…" : id.component
    return AgentEmptyContent(
      title: "Build components with Claude",
      detail: "Review, fix and build components. Claude edits the sources; hot reload shows the change.",
      prompts: [
        "Does \(name) match its design board?",
        "Check \(name)'s spacing and alignment on the canvas",
        "Add a story for \(name) with a long label",
      ],
      caption: "Type @ to reference components, stories, args and canvas nodes · \(AgentMode.plan.title) mode asks before changing anything")
  }

  var pickHelp: String? { "Pick an element on the canvas" }

  func actionTitles(for references: [AgentReference]) -> [String] {
    StorybookActions.applicable(to: references).map(\.title)
  }

  func performAction(_ title: String, on references: [AgentReference]) {
    guard let action = StorybookActions.applicable(to: references).first(where: { $0.title == title }) else { return }
    Task { @MainActor in StorybookActions.run(action, on: references) }
  }
}
