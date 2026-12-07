import Foundation
import MetalGraphicsLib

/// What an empty chat shows in place of the transcript: a sparkle, what Claude can do, four
/// starter prompts and a line on @ references and the modes. A prompt fills the composer; it
/// never sends. Prompts that name an object use the scene's first object.
final class ChatEmptyState: SingleChildElement {
  /// A starter prompt was chosen.
  var onChoose: ((String) -> Void)?
  private(set) var prompts: [String] = []
  private var promptStack: VStack!

  override init() {
    super.init()
    let spacing = Theme.current.spacing
    let caption = "Type @ to reference objects, lights and renders · \(AgentMode.plan.title) mode asks before changing anything"
    prompts = Self.prompts(object: nil)
    promptStack = VStack(alignment: .leading, spacing: spacing.xs) { return buttons() }
    child = VStack(alignment: .leading, spacing: spacing.md) {
      Spacer()
      Image(icon: .sparkle).foregroundColor(.accent)
      Text("Build the scene with Claude").font(.title3)
      Text("Ask for objects, lights, materials and shader changes; Claude edits the scene and renders to check.")
        .font(.callout).foregroundColor(.secondaryLabel)
      promptStack
      Text(caption).font(.caption).foregroundColor(.secondaryLabel)
      Spacer()
    }
    .padding(Inset(horizontal: spacing.xl))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }

  /// The four prompts, naming `object` where one is given.
  static func prompts(object: String?) -> [String] {
    let name = object.map { $0.count > 24 ? String($0.prefix(23)) + "…" : $0 }
    return [
      name.map { "Make \($0) look like brushed metal" } ?? "Add a metal sphere on a plane",
      "Add a warm key light from the left",
      "Render the scene from above",
      name.map { "Explain how the shader lights \($0)" } ?? "Explain how the shader lights the scene",
    ]
  }

  private func buttons() -> [UIElement] {
    prompts.map { prompt in
      Button(prompt) { [weak self] in self?.onChoose?(prompt) }.buttonStyle(.bordered)
    }
  }

  /// Names the scene's first object in the prompts. A rebuild only when the prompts change.
  func setObjectName(_ name: String?, _ context: UIContext) {
    let next = Self.prompts(object: name)
    guard next != prompts else { return }
    prompts = next
    promptStack.replaceChildren(buttons(), context)
  }
}
