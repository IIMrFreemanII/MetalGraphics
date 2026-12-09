import Foundation
import MetalGraphicsAgentUI
import MetalGraphicsAutomation
import MetalGraphicsLib
import MetalGraphicsRendering

/// What the shared chat panel needs from the Renderer: how a chip looks, what clicking one opens
/// (the viewport, the inspector, the Shader and Render panels), the @ items, the selection bar
/// and the scene's changes. Runs the agent through `AgentChatController`.
final class RendererPanelHost: @unchecked Sendable {
  let store: AgentChatStore
  let document: SceneDocument
  let cameras: RendererCameras
  private let controller: @MainActor @Sendable () -> AgentChatController
  private let resolver: AgentReferenceResolver

  init(store: AgentChatStore, controller: @escaping @MainActor @Sendable () -> AgentChatController,
       document: SceneDocument = .shared, cameras: RendererCameras = .shared) {
    self.store = store
    self.controller = controller
    self.document = document
    self.cameras = cameras
    resolver = AgentReferenceResolver(document: document, cameras: cameras, store: store)
  }

  /// The four starter prompts, naming `object` where one is given.
  static func prompts(object: String?) -> [String] {
    let name = object.map { $0.count > 24 ? String($0.prefix(23)) + "…" : $0 }
    return [
      name.map { "Make \($0) look like brushed metal" } ?? "Add a metal sphere on a plane",
      "Add a warm key light from the left",
      "Render the scene from above",
      name.map { "Explain how the shader lights \($0)" } ?? "Explain how the shader lights the scene",
    ]
  }
}

extension RendererPanelHost: AgentPanelHost {
  @MainActor var session: AgentSession { controller().session }

  func display(_ reference: AgentReference, chat: AgentChat?, sentLabel: String?) -> AgentChipDisplay {
    resolver.display(reference, chat: chat, sentLabel: sentLabel)
  }

  func highlight(_ reference: AgentReference?) {
    AgentHover.shared.set(reference.flatMap { $0.kind == .object ? $0.uuid : nil })
  }

  func referenceCandidates(query: String, chat: AgentChat) -> [AgentReferenceCandidate] {
    resolver.mentionItems(query, chat: chat).map { AgentReferenceCandidate(item: $0.item, reference: $0.reference) }
  }

  func makeSelectionBar(insert: @escaping @Sendable ([AgentReference]) -> Void) -> UIElement? {
    let bar = SelectionBar(document: document, cameras: cameras, store: store)
    bar.onReference = { [weak bar] in
      guard let bar else { return }
      insert(bar.selectedIDs.map { .object($0) })
    }
    return bar
  }

  var changes: ModelObservers? { document.changes }

  func emptyContent() -> AgentEmptyContent {
    AgentEmptyContent(
      title: "Build the scene with Claude",
      detail: "Ask for objects, lights, materials and shader changes; Claude edits the scene and renders to check.",
      prompts: Self.prompts(object: document.snapshot.scene.objects.first?.name),
      caption: "Type @ to reference objects, lights and renders · \(AgentMode.plan.title) mode asks before changing anything")
  }

  func canUndo(_ turn: AgentTurn) -> Bool {
    turn.status.isTerminal && !turn.undone && turn.undoGroup.map(document.agentGroupIsLatest) == true
  }

  var pickHelp: String? { "Click an object in a viewport to reference it" }

  func actionTitles(for references: [AgentReference]) -> [String] {
    RendererActions.titles(for: references)
  }

  func performAction(_ title: String, on references: [AgentReference]) {
    Task { @MainActor in RendererActions.run(title, on: references) }
  }

  /// What a click on a chip of the Renderer's kinds does.
  func open(_ reference: AgentReference, chat: AgentChat?) {
    let document = document
    switch reference.kind {
    case .object:
      guard let id = reference.uuid else { return }
      document.select(id)
      Task { @MainActor in
        let viewport = RendererCameras.shared.contextSnapshot["viewportID"]
        _ = try? await RendererCameras.shared.perform("frame", arguments: viewport == .null ? [:] : ["viewportID": viewport])
      }
    case .light:
      DispatchQueue.main.async { RendererDock.show(kind: "inspector", title: "Inspector") }
    case .viewport:
      let id = reference.id
      DispatchQueue.main.async { RendererDock.space.select(panel: id) }
    case .view:
      guard let camera = chat?.turn(reference.turn ?? 0)?.renders.first(where: { $0.index == reference.index })?.camera else { return }
      Task { @MainActor in
        var arguments = camera.object ?? [:]
        let viewport = RendererCameras.shared.contextSnapshot["viewportID"]
        if viewport != .null { arguments["viewportID"] = viewport }
        _ = try? await RendererCameras.shared.perform("set", arguments: .object(arguments))
      }
    case .shader:
      var lines = reference.lines
      if let index = reference.index {
        let error = AgentShaderErrors.shared.errors(reference.id)
        if error.indices.contains(index - 1),
           let match = error[index - 1].firstMatch(of: /line (\d+)/), let line = Int(match.1) { lines = line...line }
      }
      AgentViewers.shared.showShader(reference.id, lines: lines)
    case .render:
      guard let render = chat?.turn(reference.turn ?? 0)?.renders.first(where: { $0.index == reference.index }) else { return }
      AgentViewers.shared.showRender(path: store.fileURL(chat: chat!.id, name: render.image).path,
                                     title: "\(render.title) · \(reference.turn ?? 0).\(render.index)")
    case .image:
      AgentViewers.shared.showRender(path: store.fileURL(chat: chat?.id ?? store.selectedChatID, name: reference.id).path, title: "Image")
    default:
      // The panel handles turns and tools; the rest are not the Renderer's kinds.
      break
    }
  }
}

extension ChatPanel {
  /// The Chat panel over a store, a controller and a scene document (the shared ones by default).
  convenience init(store: AgentChatStore, controller: @escaping @MainActor @Sendable () -> AgentChatController,
                   document: SceneDocument = .shared, cameras: RendererCameras = .shared) {
    self.init(host: RendererPanelHost(store: store, controller: controller, document: document, cameras: cameras))
  }
}
