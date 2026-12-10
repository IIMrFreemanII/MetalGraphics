import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsLib

/// The Storybook's inline actions (docs/AgentModulePlan.md, "Inline actions"): what a right click on a
/// canvas node, an Inspector row, a Controls row, a failed check or the Source panel offers, and what
/// the Story menu's Claude submenu lists for the shown story. Choosing one continues the chat with the
/// item attached (`AgentActions.perform`), in the action's mode.
enum StorybookActions {
  static let canvasKinds: Set<AgentReferenceKind> = [.canvas]
  static let sourceKinds: Set<AgentReferenceKind> = [.source]

  private static func links(_ refs: [AgentReference]) -> String {
    refs.map { AgentAction.link($0) }.joined(separator: ", ")
  }

  /// Every action, in the order menus list them.
  static let all: [AgentAction] = {
    return [
      AgentAction("Why is this misaligned?", kinds: canvasKinds, mode: .ask) { refs in
        "Why is \(links(refs)) misaligned? Inspect the canvas tree and the frames of its neighbours, "
          + "check the layout code that places it, and explain the cause. Do not change anything."
      },
      AgentAction("Match the design board", kinds: canvasKinds, mode: .auto) { refs in
        "Make \(links(refs)) match its design board: call design_reference for the component, then board_capture of its board "
          + "(the section that shows it, light and dark) and canvas_capture of the story, compare them, and fix the source so it "
          + "uses the theme's roles, sizes and fonts. Verify with golden_compare."
      },
      AgentAction("Compare with Immediate", kinds: canvasKinds, mode: .ask) { refs in
        "Compare the shown story with its Immediate version: call parity_compare for the story of \(links(refs)) "
          + "and report where the two draw differently."
      },
      AgentAction("Explain how this is drawn", kinds: canvasKinds, mode: .ask) { refs in
        "Explain how \(links(refs)) is drawn: which elements, modifiers, theme roles and layout produce it, "
          + "and where in the sources."
      },
      AgentAction("Edit in place", kinds: canvasKinds.union(sourceKinds), inline: true),
      AgentAction("Find values that break this", kinds: [.arg], mode: .ask) { refs in
        "Find values of \(links(refs)) that break the component: try empty, very long, extreme and unusual "
          + "values with story_set_args, look at the canvas, and report what overflows, clips or misaligns. Put the args back afterwards."
      },
      AgentAction("Make a story of this state", kinds: [.arg], mode: .auto) { refs in
        "Add a story to the component's stories that shows the current state of \(links(refs)) "
          + "and its other args as they are now. Follow the existing stories' shape, keep the Storybook's parity and golden tests in step."
      },
      AgentAction("Fix with Claude", kinds: [.check], mode: .ask) { refs in
        "\(links(refs)) failed. Find the cause, propose the fix and explain it."
      },
      AgentAction("Explain", kinds: sourceKinds, mode: .ask) { refs in
        "Explain \(links(refs)): what it does and how it fits the component."
      },
      AgentAction("Build from the design board", kinds: [.board, .component], mode: .auto) { refs in
        "Build \(links(refs)) from its design board, following your steps for building from the design: read the board "
          + "(draw it first if it is missing), then the retained component, its story, its immediate widget and story, "
          + "and its web version, so both ParityTests pass. Check with canvas_capture and parity_compare."
      },
    ]
  }()

  /// Registers the actions and the hooks that show the chat, into `actions`.
  @MainActor static func install(_ actions: AgentActions) {
    for action in all { actions.register(action) }
    actions.showChat = { StorybookDock.showChat() }
    actions.openInline = { reference in openInlinePrompt(on: reference) }
  }

  /// Opens the inline prompt over the canvas on the item (an edit in place).
  @MainActor static func openInlinePrompt(on reference: AgentReference) {
    StorybookInlineEdit.shared.open(reference)
  }

  // MARK: - Menus

  /// Runs the action titled `title` on `references`, as its menu item does.
  @MainActor static func run(_ action: AgentAction, on references: [AgentReference]) {
    let agent = StorybookAgent.shared
    Task { @MainActor in
      do {
        try await agent.actions.perform(action, on: references, session: agent.session)
      } catch {
        agent.store.setStatus("\(action.title): \(error)")
      }
    }
  }

  /// The actions that apply to `references` (all of them must be of a kind the action takes).
  static func applicable(to references: [AgentReference]) -> [AgentAction] {
    guard !references.isEmpty else { return [] }
    return all.filter { action in references.allSatisfy { action.kinds.contains($0.kind) } }
  }

  /// The menu items for `references`: one per applicable action, labelled with its title. Built on
  /// the window's thread; choosing one runs the action on the main actor.
  static func menuItems(for references: [AgentReference]) -> [UIElement] {
    applicable(to: references).map { action in
      MenuItem(action.title) { Task { @MainActor in run(action, on: references) } } as UIElement
    }
  }

  /// The root of the shown story's canvas, which the Story menu's Claude submenu acts on.
  static func storyRoot() -> AgentReference {
    let id = StorybookModel.shared.selection
    return .canvas(id.component, id.story, path: ["root"])
  }
}
