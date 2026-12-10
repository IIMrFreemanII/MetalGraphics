import Foundation
import MetalGraphicsAgent
import MetalGraphicsAgentUI
import MetalGraphicsLib

/// What the shared chat panel needs from the Profiler: how a chip looks and the empty state's
/// wording. The panel runs on its window's thread, so everything here answers from thread-safe state.
final class ProfilerPanelHost: AgentPanelHost, @unchecked Sendable {
  static let shared = ProfilerPanelHost()

  var store: AgentChatStore { AgentChatStore.shared }
  @MainActor var session: AgentSession { ProfilerAgent.shared.session }

  func display(_ reference: AgentReference, chat: AgentChat?, sentLabel: String?) -> AgentChipDisplay {
    let kind = reference.kind
    let label: String
    switch kind {
    case .turn: label = "Turn \(reference.turn ?? 0)"
    case .event: label = sentLabel ?? "Event \(reference.index ?? 0)"
    case .tool:
      let name = chat?.turn(reference.turn ?? 0)?.tools.first { $0.callID == reference.id }?.name
      label = "\(name ?? "Tool") · turn \(reference.turn ?? 0)"
    default: label = sentLabel ?? reference.id
    }
    return AgentChipDisplay(letter: kind.letter, hue: kind.hue, label: label)
  }

  func emptyContent() -> AgentEmptyContent {
    let s = ProfilerSession.shared
    let hasFrames = s.withLock { !s.capture.frames.isEmpty }
    return AgentEmptyContent(
      title: "Ask Claude about this capture",
      detail: "Claude reads the frames, zones, redraws and allocations, and points you at what it finds.",
      prompts: hasFrames
        ? ["Why is the slowest frame slow?", "Which elements redraw the most, and why?", "What allocates the most per frame?"]
        : ["How do I record a capture?", "Profile this app for two seconds"],
      caption: "Claude selects frames and zones in the Profiler as it explains · \(AgentMode.plan.title) mode asks before changing anything")
  }
}
