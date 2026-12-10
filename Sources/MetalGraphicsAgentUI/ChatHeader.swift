import Foundation
import MetalGraphicsLib

/// The Chat column's header, 44 pt: the chat's title with a chevron that unfolds the chat list,
/// the model and effort pickers and + New Chat. The title gives way first when the column is narrow. It is the panel's bar (the dock shows none for it), so it
/// sits above a hairline. Built once; the panel sets the title and the chevron's state.
public final class ChatHeader: SingleChildElement {
  public static let height: Float = 44

  private let titleText = Text("New Chat").font(.headline).lineLimit(1)
  private let chevron = SingleChildElement()
  private let meterText = Text("0%").font(.caption).foregroundColor(.secondaryLabel)
  private var meterButton: Button!
  private var meterHelp: HelpElement!
  private let meterSlot = SingleChildElement()
  private var meterShown = false
  private let jumpSlot = SingleChildElement()
  private var jumpMenu: UIElement!
  private var jumpShown = false
  private var turns: [(number: Int, title: String)] = []
  private let onJump: (Int) -> Void
  /// From this share of the window the meter warns and offers to summarize.
  public static let contextWarning = 0.8

  /// - Parameters:
  ///   - modelPicker: the panel's model `Picker`.
  ///   - effortPicker: the panel's effort `Picker`, after the model's; none for no effort choice.
  ///   - onToggleList: the title button: unfold or fold the chat list.
  ///   - onNewChat: the + button.
  ///   - onSummarize: the context meter, from 80 %: summarize the chat and continue in a new one.
  ///   - onJump: the turn index: scroll to the turn with this number.
  public init(modelPicker: UIElement, effortPicker: UIElement? = nil, onToggleList: @escaping () -> Void, onNewChat: @escaping () -> Void,
              onSummarize: @escaping () -> Void = {}, onJump: @escaping (Int) -> Void = { _ in }) {
    self.onJump = onJump
    super.init()
    let spacing = Theme.current.spacing
    chevron.child = Image(icon: .chevronDown).foregroundColor(.secondaryLabel)
    let titleButton = Button(action: onToggleList) {
      HStack(spacing: spacing.xxs) {
        titleText
        chevron
      }
    }.buttonStyle(.plain).help("Chats")
    meterButton = Button(action: onSummarize) { meterText.padding(Inset(left: spacing.xs)) }.buttonStyle(.plain)
    meterButton.disabled(true)
    meterHelp = meterButton.help("")
    meterSlot.child = EmptyElement()
    // The index: a button that opens a menu of the turns, made afresh each time it opens, so
    // `setTurns` only keeps the list.
    let jumpButton = Button(label: { Image(icon: .ellipsis).frame(width: 24, height: 24) }).buttonStyle(.borderless)
    let jumpPopup = jumpButton.contextMenu { [weak self] in
      guard let self else { return [] }
      return self.turns.map { turn in
        MenuItem("Turn \(turn.number) · \(turn.title)") { [weak self] in self?.onJump(turn.number) } as UIElement
      }
    }
    jumpButton.action = { [unowned jumpPopup] in jumpPopup.open() }
    jumpMenu = jumpPopup.help("Jump to a turn").padding(Inset(left: spacing.xs))
    jumpSlot.child = EmptyElement()
    let newChat = Button(action: onNewChat) {
      Image(icon: .plus).frame(width: 24, height: 24)
    }.buttonStyle(.borderless).help("New Chat")
    child = VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: spacing.xs) {
        titleButton.frame(maxWidth: .infinity, alignment: .leading)
        modelPicker
        // The meter shares the effort picker's group, so an empty slot adds no gap before +.
        if let effortPicker {
          HStack(spacing: 0) {
            effortPicker
            meterSlot
            jumpSlot
          }
        } else {
          HStack(spacing: 0) {
            meterSlot
            jumpSlot
          }
        }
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

extension ChatHeader {
  /// The turn index: one menu item per turn ("Turn 3 · first line"); hidden with no turns. The list
  /// is read when the menu opens.
  public func setTurns(_ turns: [(number: Int, title: String)], _ context: UIContext) {
    self.turns = turns
    let shown = !turns.isEmpty
    guard shown != jumpShown else { return }
    jumpShown = shown
    jumpSlot.setChild(shown ? jumpMenu : EmptyElement(), context)
  }

  /// The context meter: how full the chat's session is; nothing when the chat has no usage yet.
  public func setContext(_ usage: (used: Int, window: Int)?, _ context: UIContext) {
    guard let usage, usage.window > 0 else {
      if meterShown {
        meterShown = false
        meterSlot.setChild(EmptyElement(), context)
      }
      return
    }
    let fraction = Double(usage.used) / Double(usage.window)
    let percent = Int((fraction * 100).rounded())
    let warn = fraction >= Self.contextWarning
    meterText.setText("\(percent)%", context)
    meterText.setForegroundColor(warn ? .warning : .secondaryLabel, context)
    var help = "Context: \(ChatTurnView.tokens(usage.used)) of \(ChatTurnView.tokens(usage.window)) tokens"
    if warn { help += ". Click to summarize this chat and continue in a new one" }
    meterHelp.setText(help, context)
    meterButton.setDisabled(!warn, context)
    if !meterShown {
      meterShown = true
      meterSlot.setChild(meterHelp, context)
    }
  }
}
