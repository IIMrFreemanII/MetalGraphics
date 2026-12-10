import Foundation
import MetalGraphicsLib

/// The Chat column's header, 44 pt: the chat's title with a chevron that unfolds the chat list,
/// the model and effort pickers and + New Chat. The title gives way first when the column is narrow. It is the panel's bar (the dock shows none for it), so it
/// sits above a hairline. Built once; the panel sets the title and the chevron's state.
public final class ChatHeader: SingleChildElement {
  public static let height: Float = 44

  private let titleText = Text("New Chat").font(.headline).lineLimit(1)
  private let chevron = SingleChildElement()

  /// - Parameters:
  ///   - modelPicker: the panel's model `Picker`.
  ///   - effortPicker: the panel's effort `Picker`, after the model's; none for no effort choice.
  ///   - onToggleList: the title button: unfold or fold the chat list.
  ///   - onNewChat: the + button.
  public init(modelPicker: UIElement, effortPicker: UIElement? = nil, onToggleList: @escaping () -> Void, onNewChat: @escaping () -> Void) {
    super.init()
    let spacing = Theme.current.spacing
    chevron.child = Image(icon: .chevronDown).foregroundColor(.secondaryLabel)
    let titleButton = Button(action: onToggleList) {
      HStack(spacing: spacing.xxs) {
        titleText
        chevron
      }
    }.buttonStyle(.plain).help("Chats")
    let newChat = Button(action: onNewChat) {
      Image(icon: .plus).frame(width: 24, height: 24)
    }.buttonStyle(.borderless).help("New Chat")
    child = VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: spacing.xs) {
        titleButton.frame(maxWidth: .infinity, alignment: .leading)
        modelPicker
        if let effortPicker { effortPicker }
        newChat
      }
      .padding(Inset(horizontal: spacing.md))
      .frame(height: Self.height)
      Divider(thickness: 0.5)
    }
  }

  public func setTitle(_ title: String, _ context: UIContext) {
    titleText.setText(title, context)
  }
}
