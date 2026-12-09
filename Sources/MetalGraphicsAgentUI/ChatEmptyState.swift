import Foundation
import MetalGraphicsAgent
import MetalGraphicsLib

/// What an empty chat shows in place of the transcript: a sparkle, what the agent can do, starter
/// prompts and a hint. A prompt fills the composer; it never sends. The app supplies the words
/// (`AgentPanelHost.emptyContent`) and may change them as its state changes.
public final class ChatEmptyState: SingleChildElement {
  /// A starter prompt was chosen.
  public var onChoose: ((String) -> Void)?
  public private(set) var prompts: [String] = []
  private var promptStack: VStack!

  public init(content: AgentEmptyContent = .generic) {
    super.init()
    let spacing = Theme.current.spacing
    prompts = content.prompts
    promptStack = VStack(alignment: .leading, spacing: spacing.xs) { return buttons() }
    child = VStack(alignment: .leading, spacing: spacing.md) {
      Spacer()
      Image(icon: .sparkle).foregroundColor(.accent)
      Text(content.title).font(.title3)
      Text(content.detail)
        .font(.callout).foregroundColor(.secondaryLabel)
      promptStack
      Text(content.caption).font(.caption).foregroundColor(.secondaryLabel)
      Spacer()
    }
    .padding(Inset(horizontal: spacing.xl))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }

  private func buttons() -> [UIElement] {
    prompts.map { prompt in
      Button(prompt) { [weak self] in self?.onChoose?(prompt) }.buttonStyle(.bordered)
    }
  }

  /// Shows other starter prompts. A rebuild only when they change.
  public func setPrompts(_ next: [String], _ context: UIContext) {
    guard next != prompts else { return }
    prompts = next
    promptStack.replaceChildren(buttons(), context)
  }
}
