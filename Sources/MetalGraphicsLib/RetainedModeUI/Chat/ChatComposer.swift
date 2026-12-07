import simd

/// A `ChatComposer`'s sizes and colours.
public enum ChatComposerMetrics {
  public static let padding: Float = 8
  public static let spacing: Float = 6
  public static let barHeight: Float = 28
  public static let borderWidth: Float = 0.5
  public static let targetedBorderWidth: Float = 1.5
  public static var radius: Float { Theme.current.radii.lg }
  public static var noticeFont: TextFont { Theme.current.typography.subheadline }
  public static let fill: float4 = .contentBackground
  public static let borderColor: float4 = .border
  public static let targetedColor: float4 = .accent
}

/// The box a message is typed in: an editor the app supplies, framed at a height it sets, with a
/// row for attachments above it, a notice, the app's accessories (a model picker) at the bottom
/// leading edge, and Send, or Stop and Send while the agent runs. Not in SwiftUI.
///
///     let composer = ChatComposer(editor: textEditor, onSend: { send() }, onStop: { stop() })
///     composer.setEditorHeight(editor.contentHeight, context)
///
/// It never changes its own state: the app says when it runs, can send, or is a drop target.
public final class ChatComposer : SingleChildElement {
  /// One body line and its insets.
  public static let minEditorHeight: Float = 20
  /// Past it the editor scrolls.
  public static let maxEditorHeight: Float = 160

  public private(set) var editorHeight: Float = ChatComposer.minEditorHeight
  public private(set) var isRunning = false
  public private(set) var canSend = false
  public private(set) var notice: String?
  public private(set) var isTargeted = false
  public var onSend: (() -> Void)?
  public var onStop: (() -> Void)?

  private let editorFrame: Frame
  private let noticeText = Text("").font(ChatComposerMetrics.noticeFont).foregroundColor(.secondaryLabel)
  private let attachments = HStack(spacing: 4)
  private var hasAttachments = false
  private let accessories = HStack(spacing: ChatComposerMetrics.spacing)
  private let trailing = HStack(spacing: ChatComposerMetrics.spacing)
  private let sendButton: Button
  private let stopButton: Button
  private let column = VStack(alignment: .leading, spacing: ChatComposerMetrics.spacing)
  private let border: BorderElement
  private var bar: UIElement!

  public init(
    editor: UIElement, accessories: [UIElement] = [], onSend: (() -> Void)? = nil, onStop: (() -> Void)? = nil
  ) {
    self.onSend = onSend
    self.onStop = onStop
    self.editorFrame = Frame(height: Self.minEditorHeight) { editor.frame(maxWidth: .infinity, alignment: .leading) }
    let send = Button("Send").buttonStyle(.borderedProminent).disabled(true)
    let stop = Button("Stop").buttonStyle(.bordered)
    self.sendButton = send
    self.stopButton = stop
    let shape = UIShape.rect(cornerRadius: ChatComposerMetrics.radius)
    let border = BorderElement(ChatComposerMetrics.borderColor, width: ChatComposerMetrics.borderWidth, in: shape)
    self.border = border
    super.init()
    send.action = { [unowned self] in self.onSend?() }
    stop.action = { [unowned self] in self.onStop?() }
    self.accessories.applyContent(accessories)
    self.trailing.applyContent([send])
    let bar = HStack(spacing: ChatComposerMetrics.spacing) {
      self.accessories
      Spacer()
      self.trailing
    }
    .frame(minHeight: ChatComposerMetrics.barHeight)
    self.bar = bar
    self.column.applyContent([self.editorFrame, bar])
    let body = self.column
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(ChatComposerMetrics.padding)
      .background(ChatComposerMetrics.fill, in: shape)
    border.applyContent([body])
    self.applyContent([border])
  }

  private func columnContent() -> [UIElement] {
    var children: [UIElement] = []
    if self.notice != nil { children.append(self.noticeText) }
    if self.hasAttachments { children.append(self.attachments) }
    children.append(self.editorFrame)
    children.append(self.bar)
    return children
  }

  public func setEditorHeight(_ height: Float, _ context: UIContext) {
    let clamped = min(max(height, Self.minEditorHeight), Self.maxEditorHeight)
    guard clamped != self.editorHeight else { return }
    self.editorHeight = clamped
    self.editorFrame.setHeight(clamped, context)
  }

  public func setRunning(_ running: Bool, _ context: UIContext) {
    guard running != self.isRunning else { return }
    self.isRunning = running
    self.trailing.replaceChildren(running ? [self.stopButton, self.sendButton] : [self.sendButton], context)
  }

  public func setCanSend(_ canSend: Bool, _ context: UIContext) {
    guard canSend != self.canSend else { return }
    self.canSend = canSend
    self.sendButton.setDisabled(!canSend, context)
  }

  /// A row above the editor: attachment chips. Hidden when empty.
  public func setAttachments(_ elements: [UIElement], _ context: UIContext) {
    let shown = !elements.isEmpty
    self.attachments.replaceChildren(elements, context)
    guard shown != self.hasAttachments else { return }
    self.hasAttachments = shown
    self.column.replaceChildren(self.columnContent(), context)
  }

  /// A line above the editor in the secondary colour; nil hides it.
  public func setNotice(_ text: String?, _ context: UIContext) {
    guard text != self.notice else { return }
    let had = self.notice != nil
    self.notice = text
    if let text { self.noticeText.setText(text, context) }
    guard had != (text != nil) else { return }
    self.column.replaceChildren(self.columnContent(), context)
  }

  /// The drop-target highlight: a 1.5 pt accent border.
  public func setTargeted(_ targeted: Bool, _ context: UIContext) {
    guard targeted != self.isTargeted else { return }
    self.isTargeted = targeted
    self.border.setColor(targeted ? ChatComposerMetrics.targetedColor : ChatComposerMetrics.borderColor, context)
    self.border.setLineWidth(targeted ? ChatComposerMetrics.targetedBorderWidth : ChatComposerMetrics.borderWidth, context)
  }

  public func setAccessories(_ elements: [UIElement], _ context: UIContext) {
    self.accessories.replaceChildren(elements, context)
  }
}
