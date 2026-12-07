import simd

/// What the user answered a request for permission.
public enum ApprovalDecision: Sendable, Equatable {
  case allowOnce, allowForTurn, deny
}

/// An `ApprovalCard`'s sizes, type and colours.
public enum ApprovalCardMetrics {
  public static let padding: Float = 10
  public static let spacing: Float = 8
  public static let buttonSpacing: Float = 6
  public static let borderWidth: Float = 1
  public static var radius: Float { Theme.current.radii.md }
  public static var titleFont: TextFont { Theme.current.typography.headline }
  public static var detailFont: TextFont { Theme.current.typography.callout }
  public static let fill: float4 = .card
  public static let borderColor: float4 = .warning
  public static let resolvedColor: float4 = .secondaryLabel

  /// What a resolved card says.
  public static func resolvedText(_ decision: ApprovalDecision) -> String {
    switch decision {
    case .allowOnce: "Allowed"
    case .allowForTurn: "Allowed for this turn"
    case .deny: "Denied"
    }
  }
}

/// A request for permission, with its three answers: a card with a warning border, a title and
/// what is asked for, and Allow, Allow for This Turn and Deny. Once answered, the buttons give
/// way to the answer. Not in SwiftUI.
///
///     ApprovalCard(title: "Run a shell command?", detail: "rm -rf build") { decision in
///       agent.answer(decision)
///     }
public final class ApprovalCard : SingleChildElement {
  public private(set) var title: String
  public private(set) var detail: String
  public private(set) var resolution: ApprovalDecision?
  /// What a click on one of the buttons reports.
  public var onDecision: ((ApprovalDecision) -> Void)?

  private let resolvedText = Text("").font(ApprovalCardMetrics.detailFont).foregroundColor(ApprovalCardMetrics.resolvedColor)
  private let buttons: HStack
  private let column = VStack(alignment: .leading, spacing: ApprovalCardMetrics.spacing)
  private let titleText: Text
  private let detailText: Text

  public init(title: String, detail: String, onDecision: ((ApprovalDecision) -> Void)? = nil) {
    self.title = title
    self.detail = detail
    self.onDecision = onDecision
    let titleText = Text(title).font(ApprovalCardMetrics.titleFont)
    let detailText = Text(detail).font(ApprovalCardMetrics.detailFont).foregroundColor(.secondaryLabel)
    self.titleText = titleText
    self.detailText = detailText
    self.buttons = HStack(spacing: ApprovalCardMetrics.buttonSpacing)
    super.init()
    let allow = Button("Allow") { [unowned self] in self.onDecision?(.allowOnce) }.buttonStyle(.borderedProminent)
    let allowForTurn = Button("Allow for This Turn") { [unowned self] in self.onDecision?(.allowForTurn) }.buttonStyle(.bordered)
    let deny = Button("Deny", role: .destructive) { [unowned self] in self.onDecision?(.deny) }.buttonStyle(.bordered)
    self.buttons.applyContent([allow, allowForTurn, deny, Spacer()])
    self.column.applyContent([titleText, detailText, self.buttons])
    let shape = UIShape.rect(cornerRadius: ApprovalCardMetrics.radius)
    self.applyContent([
      self.column
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(ApprovalCardMetrics.padding)
        .background(ApprovalCardMetrics.fill, in: shape)
        .border(ApprovalCardMetrics.borderColor, width: ApprovalCardMetrics.borderWidth, in: shape)
    ])
  }

  public func setTitle(_ title: String, _ context: UIContext) {
    guard title != self.title else { return }
    self.title = title
    self.titleText.setText(title, context)
  }

  public func setDetail(_ detail: String, _ context: UIContext) {
    guard detail != self.detail else { return }
    self.detail = detail
    self.detailText.setText(detail, context)
  }

  /// Shows the answer in place of the buttons; nil brings the buttons back.
  public func setResolved(_ decision: ApprovalDecision?, _ context: UIContext) {
    guard decision != self.resolution else { return }
    let had = self.resolution != nil
    self.resolution = decision
    if let decision { self.resolvedText.setText(ApprovalCardMetrics.resolvedText(decision), context) }
    guard had != (decision != nil) else { return }
    self.column.replaceChildren([self.titleText, self.detailText, decision == nil ? self.buttons : self.resolvedText], context)
  }
}
